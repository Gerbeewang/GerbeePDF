// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace GerbeePDF.Core;

/// <summary>本地大模型推理服务（Windows）：通过 LLMHelper.exe（llama.cpp + 标准输入/输出 JSON 行）调用 GGUF。
/// 独立子进程，空闲自动退出释放内存；同一时刻只处理一个推理请求。</summary>
public sealed class AiLocalLlmService : IDisposable
{
    public static AiLocalLlmService Shared { get; } = new();

    public sealed class Settings
    {
        public int ContextLength { get; set; } = 8192;
        public double Temperature { get; set; } = 0.2;
        public double TopP { get; set; } = 0.9;
        public int TopK { get; set; } = 40;
        public int MaxTokens { get; set; } = 2048;
        public int GpuLayers { get; set; } = 0; // Windows CPU 版 llama.cpp 不支持 Metal，默认 0 层 GPU
        public double IdleTimeoutSeconds { get; set; } = 120;
    }

    private Settings _settings = new();
    private Process? _process;
    private StreamWriter? _stdin;
    private StreamReader? _stdout;
    private readonly object _lock = new();
    private readonly SemaphoreSlim _requestGate = new(1, 1);
    private string? _loadedConfig;
    private System.Threading.Timer? _idleTimer;
    private bool _disposed;

    public Settings CurrentSettings
    {
        get { lock (_lock) return CloneSettings(_settings); }
        set { lock (_lock) _settings = CloneSettings(value); }
    }

    public string LastBackend { get; private set; } = "";
    public int LastPromptTokens { get; private set; }
    public int LastGenTokens { get; private set; }
    public int LastTtftMs { get; private set; }
    public int LastTotalMs { get; private set; }

    public string StateDescription
    {
        get
        {
            lock (_lock)
            {
                if (_process is { HasExited: false }) return "就绪";
                return "未运行（内存已释放）";
            }
        }
    }

    public bool IsRunning
    {
        get { lock (_lock) return _process is { HasExited: false }; }
    }

    private static Settings CloneSettings(Settings s) => new()
    {
        ContextLength = s.ContextLength, Temperature = s.Temperature, TopP = s.TopP,
        TopK = s.TopK, MaxTokens = s.MaxTokens, GpuLayers = s.GpuLayers,
        IdleTimeoutSeconds = s.IdleTimeoutSeconds
    };

    public async Task<string> GenerateAsync(string system, string user, string? modelId = null,
        int? maxOutputTokens = null, double? temperatureOverride = null, CancellationToken ct = default)
    {
        var registry = AiLocalModelRegistry.Shared;
        var selected = modelId is not null
            ? registry.Models.FirstOrDefault(m => m.Id == modelId && m.Exists())
            : registry.SelectedModel;
        if (selected is null)
            throw new PdfEngineException("尚未安装本地模型。请先在 AI 助手中下载或导入 GGUF 模型（或在 AI 设置中安装）。");

        var settings = CurrentSettings;
        // 用户在「推理参数」里设定的 MaxTokens 为上限，请求自带值不得超过它（R6-05 / R7-02）。
        var nPredict = Math.Max(32, maxOutputTokens.HasValue ? Math.Min(maxOutputTokens.Value, settings.MaxTokens) : settings.MaxTokens);
        var loadRequest = JsonSerializer.Serialize(new
        {
            cmd = "load",
            model = selected.Path,
            n_ctx = Math.Max(1024, settings.ContextLength),
            n_gpu_layers = settings.GpuLayers,
        });
        var payload = JsonSerializer.Serialize(new
        {
            cmd = "generate",
            system,
            user,
            n_predict = nPredict,
            temperature = temperatureOverride ?? settings.Temperature,
            top_p = settings.TopP,
            top_k = settings.TopK,
            disable_thinking = true,
        });

        await _requestGate.WaitAsync(ct);
        try
        {
            var resp = await Task.Run(() => SendRequest(payload, loadRequest, TimeSpan.FromSeconds(300), ct), ct);
            if (resp.TryGetProperty("error", out var err) && err.ValueKind == JsonValueKind.String)
                throw new PdfEngineException(err.GetString() ?? "本地模型推理失败");
            if (resp.TryGetProperty("backend", out var b) && b.ValueKind == JsonValueKind.String)
                LastBackend = b.GetString() ?? "";
            LastPromptTokens = TryInt(resp, "prompt_tokens");
            LastGenTokens = TryInt(resp, "gen_tokens");
            LastTtftMs = TryInt(resp, "ttft_ms");
            LastTotalMs = TryInt(resp, "total_ms");
            var text = resp.TryGetProperty("text", out var t) ? t.GetString() ?? "" : "";
            text = text.Trim();
            if (text.Length == 0) throw new PdfEngineException("本地模型返回了空内容");
            if (resp.TryGetProperty("truncated", out var tr) && tr.ValueKind == JsonValueKind.True)
                throw new PdfEngineException($"输出因上下文长度不足被截断（已生成 {LastGenTokens} tokens）。请在「AI 设置 → 推理参数」中调大上下文长度后重试。");
            return text;
        }
        finally
        {
            _requestGate.Release();
            RestartIdleTimer();
        }
    }

    public static int TryInt(JsonElement el, string name) =>
        el.TryGetProperty(name, out var v) && v.TryGetInt32(out var n) ? n : 0;

    private JsonElement SendRequest(string payload, string loadRequest, TimeSpan timeout, CancellationToken ct)
    {
        // 字段保护锁只在读写进程句柄时短暂持有，绝不能在锁内做阻塞 I/O：
        // 否则 UI 线程调用 StateDescription / CurrentSettings / ReleaseMemory 会卡到推理结束（最长 300 秒）。
        bool needLoad;
        lock (_lock)
        {
            needLoad = _process is null || _process.HasExited || _loadedConfig != loadRequest;
            if (needLoad)
            {
                TerminateLocked();
                StartProcessLocked();
                _loadedConfig = null; // 加载成功后才回填
            }
        }
        if (needLoad)
        {
            // 父进程超时必须大于子进程（LLMHelperMain）自身的 180 秒健康检查上限，否则慢盘/大模型
            // 会形成「父进程先超时杀进程 → 下次又从零加载 → 永远失败」的死循环。
            var loaded = Exchange(loadRequest, TimeSpan.FromSeconds(240), ct);
            if (loaded.TryGetProperty("error", out var le) && le.ValueKind == JsonValueKind.String)
            {
                lock (_lock) TerminateLocked();
                throw new PdfEngineException($"模型加载失败：{le.GetString()}");
            }
            lock (_lock) _loadedConfig = loadRequest;
        }
        var response = Exchange(payload, timeout, ct);
        if (response.TryGetProperty("error", out var re) && re.ValueKind == JsonValueKind.String)
        {
            lock (_lock) TerminateLocked();
            throw new PdfEngineException($"本地模型推理失败：{re.GetString()}");
        }
        return response;
    }

    private void StartProcessLocked()
    {
        var helper = AiPaths.FindLlmHelper();
        if (helper is null) throw new PdfEngineException("找不到本地推理组件 LLMHelper.exe，请重新安装应用或构建 LLMHelper。");
        var runtime = AiPaths.FindLlmRuntimeDir();
        var psi = new ProcessStartInfo
        {
            FileName = helper,
            WorkingDirectory = runtime ?? Path.GetDirectoryName(helper)!,
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        if (runtime is not null)
            psi.Environment["PATH"] = runtime + Path.PathSeparator + (Environment.GetEnvironmentVariable("PATH") ?? "");
        var proc = new Process { StartInfo = psi };
        proc.Start();
        _process = proc;
        _stdin = proc.StandardInput;
        _stdout = proc.StandardOutput;
        // 丢弃 stderr 日志，避免管道写满阻塞
        _ = proc.StandardError.ReadToEndAsync();
        AiPaths.Log($"LLMHelper launched pid={proc.Id}");
    }

    private JsonElement Exchange(string json, TimeSpan timeout, CancellationToken ct)
    {
        // 快照管道句柄：Exchange 全程不持锁（否则 UI 线程会被阻塞到推理结束），
        // 并发 ReleaseMemory 置空字段时也不会 NullReference。
        StreamWriter stdin;
        StreamReader stdout;
        lock (_lock)
        {
            if (_stdin is null || _stdout is null) throw new PdfEngineException("推理进程未运行");
            stdin = _stdin;
            stdout = _stdout;
        }

        stdin.Write(json);
        stdin.Write('\n');
        stdin.Flush();

        // 注意：StreamReader 不支持并发 ReadLineAsync（会抛 "stream is currently in use"）；
        // 这里在同步读取专用线程上阻塞读一行，并通过等待任务支持取消与超时。
        var deadline = DateTime.UtcNow + timeout;
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            var remaining = deadline - DateTime.UtcNow;
            if (remaining <= TimeSpan.Zero) throw new PdfEngineException($"推理超时（{(int)timeout.TotalSeconds} 秒）");

            var readTask = Task.Run(() => stdout.ReadLine());
            while (!readTask.Wait(150))
            {
                if (ct.IsCancellationRequested)
                {
                    TerminateSafe();
                    ct.ThrowIfCancellationRequested();
                }
                if (DateTime.UtcNow > deadline)
                {
                    TerminateSafe();
                    throw new PdfEngineException($"推理超时（{(int)timeout.TotalSeconds} 秒）");
                }
            }
            var line = readTask.Result;
            if (line is null) throw new PdfEngineException("推理组件意外退出");
            if (line.Length == 0) continue;
            try
            {
                using var doc = JsonDocument.Parse(line);
                return doc.RootElement.Clone();
            }
            catch (JsonException)
            {
                throw new PdfEngineException("推理组件返回了无法解析的内容");
            }
        }
    }

    /// <summary>加锁终止（供不持锁的调用方使用）。</summary>
    private void TerminateSafe()
    {
        lock (_lock) TerminateLocked();
    }

    private void RestartIdleTimer()
    {
        lock (_lock)
        {
            _idleTimer?.Dispose();
            var seconds = Math.Max(10, _settings.IdleTimeoutSeconds);
            _idleTimer = new System.Threading.Timer(_ =>
            {
                lock (_lock)
                {
                    if (_requestGate.Wait(0))
                    {
                        try { TerminateLocked(); }
                        finally { _requestGate.Release(); }
                    }
                }
            }, null, TimeSpan.FromSeconds(seconds), Timeout.InfiniteTimeSpan);
        }
    }

    private void TerminateLocked()
    {
        _idleTimer?.Dispose();
        _idleTimer = null;
        try
        {
            if (_stdin is not null && _process is { HasExited: false })
            {
                _stdin.Write("{\"cmd\":\"quit\"}\n");
                _stdin.Flush();
            }
        }
        catch { }
        try
        {
            if (_process is { HasExited: false })
            {
                if (!_process.WaitForExit(1500)) _process.Kill(entireProcessTree: true);
            }
        }
        catch { }
        try { _process?.Dispose(); } catch { }
        _process = null;
        _stdin = null;
        _stdout = null;
        _loadedConfig = null;
        LastBackend = "";
        AiPaths.Log("LLMHelper terminated; memory released");
    }

    /// <summary>
    /// 立即释放内存（终止推理进程）。
    /// UI 线程绝不能阻塞在 WaitForExit / Kill 上（最长 1.5 秒），因此有在途推理时
    /// 改为后台线程终止：先杀掉进程让在途 Exchange 立即失败返回，再回收句柄。
    /// </summary>
    public void ReleaseMemory()
    {
        Process? proc;
        lock (_lock)
        {
            proc = _process;
        }
        if (proc is { HasExited: false })
        {
            // 立即杀进程树：正在阻塞读的 Exchange 会立刻拿到 EOF 并抛错，不会挂到超时。
            try { proc.Kill(entireProcessTree: true); } catch { }
        }
        // 句柄回收与状态清理放到后台，UI 线程立即返回。
        _ = Task.Run(() =>
        {
            if (!_requestGate.Wait(TimeSpan.FromSeconds(10))) return;
            try { lock (_lock) TerminateLocked(); }
            finally { _requestGate.Release(); }
        });
    }

    public void Restart() => ReleaseMemory();

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        // 同步终止（应用退出路径不能等后台线程），不经过 ReleaseMemory 的异步分支。
        Process? proc;
        lock (_lock) proc = _process;
        if (proc is { HasExited: false })
        {
            try { proc.Kill(entireProcessTree: true); } catch { }
        }
        lock (_lock) TerminateLocked();
        // 推理可能仍在等待 gate：不 Dispose gate，避免后台线程访问已释放对象。
        _idleTimer?.Dispose();
        _idleTimer = null;
    }
}

/// <summary>模型下载管理（支持进度/取消/校验大小与 SHA-256，与 macOS LLMDownloadManager 对齐）。</summary>
public sealed class AiModelDownloadManager
{
    public static AiModelDownloadManager Shared { get; } = new();

    public sealed class DownloadTaskState
    {
        public Guid Id { get; } = Guid.NewGuid();
        public string ModelId { get; set; } = "";
        public string FileLabel { get; set; } = "";
        public string Destination { get; set; } = "";
        public long TotalBytes { get; set; }
        public long DownloadedBytes { get; set; }
        public double Progress => TotalBytes > 0 ? Math.Min(1, (double)DownloadedBytes / TotalBytes) : 0;
        public string State { get; set; } = "waiting";
        public string? Error { get; set; }
        public bool IsActive => State is "waiting" or "downloading" or "verifying";
    }

    private readonly object _lock = new();
    private readonly Dictionary<string, DownloadTaskState> _active = new();
    private readonly Dictionary<string, CancellationTokenSource> _cts = new();
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromHours(2) };

    public IReadOnlyList<DownloadTaskState> Tasks
    {
        get { lock (_lock) return _active.Values.ToList(); }
    }

    public bool IsDownloading(string modelId)
    {
        lock (_lock) return _active.TryGetValue(modelId, out var t) && t.IsActive;
    }

    public DownloadTaskState? TaskFor(string modelId)
    {
        lock (_lock) return _active.TryGetValue(modelId, out var t) ? t : null;
    }

    public void Cancel(string modelId)
    {
        lock (_lock)
        {
            if (_cts.TryGetValue(modelId, out var cts)) cts.Cancel();
        }
    }

    /// <summary>下载并校验模型；按顺序下载每个文件，校验 SHA-256，通过后登记到模型注册表。</summary>
    public async Task<bool> DownloadAsync(AiCatalogModel model, Action<DownloadTaskState>? onUpdate = null,
        CancellationToken ct = default)
    {
        var file = model.Files.FirstOrDefault();
        if (file is null) return false;
        lock (_lock)
        {
            if (_active.TryGetValue(model.Id, out var existing) && existing.IsActive) return false;
            _cts[model.Id] = CancellationTokenSource.CreateLinkedTokenSource(ct);
        }
        var linked = _cts[model.Id].Token;
        var task = new DownloadTaskState
        {
            ModelId = model.Id,
            FileLabel = $"{model.Name} (1/{Math.Max(1, model.Files.Count)})",
            Destination = Path.Combine(AiPaths.LlmModels, model.DirectoryName, file.Filename),
            TotalBytes = file.Size,
            State = "downloading",
        };
        lock (_lock) _active[model.Id] = task;

        // 临时文件名带随机 GUID，若失败/取消后不清理，每次重试都会留下一个 0~3GB 的垃圾文件。
        var dir = Path.GetDirectoryName(task.Destination)!;
        var partial = Path.Combine(dir, $".{task.Id:N}.partial");

        try
        {
            AiPaths.EnsureDirectories();
            Directory.CreateDirectory(dir);
            bool valid = false;
            if (File.Exists(task.Destination))
            {
                task.State = "verifying";
                valid = VerifyFile(task.Destination, file);
            }
            if (!valid)
            {
                task.State = "downloading";
                using (var req = new HttpRequestMessage(HttpMethod.Get, file.Url))
                using (var resp = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, linked))
                {
                    resp.EnsureSuccessStatusCode();
                    await using var src = await resp.Content.ReadAsStreamAsync(linked);
                    await using var dst = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None, 81920, true);
                    var buffer = new byte[81920];
                    long total = 0;
                    while (true)
                    {
                        var n = await src.ReadAsync(buffer, linked);
                        if (n <= 0) break;
                        await dst.WriteAsync(buffer.AsMemory(0, n), linked);
                        total += n;
                        task.DownloadedBytes = total;
                        onUpdate?.Invoke(task);
                    }
                }
                task.State = "verifying";
                if (!VerifyFile(partial, file)) throw new PdfEngineException("模型文件大小或 SHA256 校验失败，请重试。");
                if (File.Exists(task.Destination)) File.Delete(task.Destination);
                File.Move(partial, task.Destination);
            }
            task.DownloadedBytes = file.Size;
            task.State = "completed";
            onUpdate?.Invoke(task);
            AiLocalModelRegistry.Shared.ScanDisk();
            return true;
        }
        catch (OperationCanceledException)
        {
            task.State = "cancelled";
            onUpdate?.Invoke(task);
            return false;
        }
        catch (Exception ex)
        {
            task.State = "failed";
            task.Error = ex.Message;
            onUpdate?.Invoke(task);
            return false;
        }
        finally
        {
            lock (_lock)
            {
                _cts.Remove(model.Id);
            }
            // 无论成功/失败/取消都清理临时文件（成功后已 Move 走，删除会静默失败）。
            // 与 macOS LLMDownloadTask 的 defer { removeItem } 对齐，避免 GB 级磁盘泄漏。
            try { if (File.Exists(partial)) File.Delete(partial); } catch { }
        }
    }

    public static bool VerifyFile(string path, AiCatalogFile file)
    {
        try
        {
            var fi = new FileInfo(path);
            if (!fi.Exists || fi.Length != file.Size) return false;
            using var fs = File.OpenRead(path);
            var hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(fs)).ToLowerInvariant();
            return string.Equals(hash, file.Sha256, StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }
}
