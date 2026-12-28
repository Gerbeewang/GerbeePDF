// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace GerbeePDF.Core;

/// <summary>
/// LLMHelper：独立推理进程（stdin/stdout 行分隔 JSON 协议，不开放网络端口），后台托管 llama.cpp 的 llama-server.exe，
/// 主程序通过它按需加载 GGUF 并生成文本；空闲退出/退出命令时释放内存（与 macOS LLMHelper 对齐）。
/// 协议：
///   {"cmd":"load","model":"path.gguf","n_ctx":8192,"n_gpu_layers":0}
///   {"cmd":"generate","system":"...","user":"...","n_predict":512,"temperature":0.2,"top_p":0.9,"top_k":40,"disable_thinking":true}
///   {"cmd":"status"} / {"cmd":"quit"}
/// </summary>
public static class LLMHelperProgram
{
    /// <summary>
    /// 杀死即关闭的 Job Object：懒初始化且容错（受限环境下创建失败不应让 Helper 在 Main 前直接崩溃）。
    /// </summary>
    private static readonly Lazy<JobObject?> KillOnCloseJob = new(() =>
    {
        try { return JobObject.CreateKillOnClose(); }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[warn] Job Object 创建失败，llama-server 强杀后可能残留: {ex.Message}");
            return null;
        }
    });

    private static int _serverPort;
    private static Process? _server;
    private static string _loadedModel = "";
    private static int _loadedCtx;
    private static int _loadedGpu;
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(10) };
    /// <summary>
    /// 本次进程内随机生成的 llama-server 访问密钥。
    /// llama-server 会同时暴露 Web UI 与 /v1/chat/completions，且不校验 Origin；
    /// 不加鉴权时本机任意进程与浏览器里的恶意页面都能驱动模型推理、读取模型信息。
    /// </summary>
    private static string? _serverApiKey;

    private static void AddAuthHeader(HttpRequestMessage req)
    {
        if (!string.IsNullOrEmpty(_serverApiKey))
            req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", _serverApiKey);
    }

    public static int Main(string[] args)
    {
        try { Console.OutputEncoding = Encoding.UTF8; } catch { }
        try { Console.InputEncoding = Encoding.UTF8; } catch { }
        AppDomain.CurrentDomain.ProcessExit += (_, _) => StopServer();
        string? line;
        while ((line = Console.ReadLine()) is not null)
        {
            if (line.Length == 0) continue;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var root = doc.RootElement;
                var cmd = root.TryGetProperty("cmd", out var c) ? c.GetString() ?? "" : "";
                switch (cmd)
                {
                    case "load":
                        HandleLoad(root);
                        break;
                    case "generate":
                        HandleGenerate(root).GetAwaiter().GetResult();
                        break;
                    case "status":
                        Emit(new { ok = true, loaded = _server is { HasExited: false }, backend = "CPU" });
                        break;
                    case "quit":
                        Emit(new { ok = true });
                        StopServer();
                        return 0;
                    default:
                        Emit(new { error = $"未知命令: {cmd}" });
                        break;
                }
            }
            catch (Exception ex)
            {
                Emit(new { error = ex.Message });
            }
        }
        StopServer();
        return 0;
    }

    private static string? HelperDir => Path.GetDirectoryName(Environment.ProcessPath ?? "") ?? AppContext.BaseDirectory;

    private static string? FindServerExe()
    {
        var dir = HelperDir ?? "";
        // 不再包含开发机硬编码路径：正式包带着 C:\Work\... 既是死代码，
        // 也让任何能创建该目录的低权限进程可以劫持 llama-server.exe / DLL。
        var candidates = new List<string>
        {
            Path.Combine(dir, "llama-server.exe"),
            Path.Combine(dir, "llm", "llama-server.exe"),
            Path.Combine(dir, "..", "llm", "llama-server.exe"),
            Path.Combine(AppContext.BaseDirectory, "llama-server.exe"),
        };
        return candidates.Where(c => File.Exists(c)).Select(Path.GetFullPath).FirstOrDefault();
    }

    private static int PickFreePort()
    {
        var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        listener.Start();
        var port = ((System.Net.IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }

    private static void HandleLoad(JsonElement root)
    {
        var model = root.TryGetProperty("model", out var m) ? m.GetString() ?? "" : "";
        var nCtx = root.TryGetProperty("n_ctx", out var c) ? c.GetInt32() : 8192;
        var nGpu = root.TryGetProperty("n_gpu_layers", out var g) ? g.GetInt32() : 0;
        if (model.Length == 0) { Emit(new { error = "缺少 model 参数" }); return; }
        if (!File.Exists(model)) { Emit(new { error = $"模型文件不存在: {model}" }); return; }
        if (_server is { HasExited: false } && _loadedModel == model && _loadedCtx == nCtx && _loadedGpu == nGpu)
        {
            Emit(new { ok = true, backend = "CPU", load_ms = 0, n_ctx = _loadedCtx });
            return;
        }
        StopServer();
        var serverExe = FindServerExe();
        if (serverExe is null) { Emit(new { error = "找不到 llama-server.exe（本地大模型运行库）" }); return; }
        _serverPort = PickFreePort();
        _serverApiKey = Convert.ToBase64String(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        var psi = new ProcessStartInfo
        {
            FileName = serverExe,
            WorkingDirectory = Path.GetDirectoryName(serverExe)!,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
        };
        psi.ArgumentList.Add("-m");
        psi.ArgumentList.Add(model);
        psi.ArgumentList.Add("--host");
        psi.ArgumentList.Add("127.0.0.1");
        psi.ArgumentList.Add("--port");
        psi.ArgumentList.Add(_serverPort.ToString());
        // 鉴权：仅持有本次随机密钥的本进程可调用推理接口。
        psi.ArgumentList.Add("--api-key");
        psi.ArgumentList.Add(_serverApiKey);
        psi.ArgumentList.Add("-c");
        psi.ArgumentList.Add(Math.Max(1024, nCtx).ToString());
        psi.ArgumentList.Add("-ngl");
        psi.ArgumentList.Add(Math.Max(0, nGpu).ToString());
        var sw = Stopwatch.StartNew();
        _server = Process.Start(psi) ?? throw new InvalidOperationException("无法启动 llama-server.exe");
        // 作业分配失败必须可见：此前静默 catch 会让「强杀后 llama-server 变孤儿」的问题
        // 看起来已修而实际未修。失败时记日志（仍有 ProcessExit 兜底正常退出路径）。
        try { KillOnCloseJob.Value?.Assign(_server); }
        catch (Exception ex) { Console.Error.WriteLine($"[warn] Job Object 分配失败，llama-server 强杀后可能残留: {ex.Message}"); }
        _ = _server.StandardOutput.ReadToEndAsync();
        _ = _server.StandardError.ReadToEndAsync();
        var deadline = DateTime.UtcNow.AddSeconds(180);
        var ready = false;
        while (DateTime.UtcNow < deadline)
        {
            if (_server.HasExited)
                throw new InvalidOperationException($"llama-server 提前退出（code {_server.ExitCode}）");
            try
            {
                using var healthReq = new HttpRequestMessage(HttpMethod.Get, $"http://127.0.0.1:{_serverPort}/health");
                AddAuthHeader(healthReq);
                using var resp = Http.SendAsync(healthReq).GetAwaiter().GetResult();
                if (resp.IsSuccessStatusCode)
                {
                    var body = resp.Content.ReadAsStringAsync().GetAwaiter().GetResult();
                    if (body.Contains("\"ok\"", StringComparison.OrdinalIgnoreCase) || body.Contains("ready", StringComparison.OrdinalIgnoreCase))
                    {
                        ready = true;
                        break;
                    }
                }
            }
            catch { }
            Thread.Sleep(250);
        }
        sw.Stop();
        // 超时但进程仍存活时不得谎报加载成功：否则后续推理才失败，报错信息会误导为「推理失败」。
        if (!ready)
        {
            StopServer();
            Emit(new { error = "llama-server 在 180 秒内未就绪（模型文件可能损坏或磁盘过慢）" });
            return;
        }
        _loadedModel = model;
        _loadedCtx = nCtx;
        _loadedGpu = nGpu;
        Emit(new { ok = true, backend = "CPU", load_ms = sw.ElapsedMilliseconds, n_ctx = _loadedCtx });
    }

    private static async Task HandleGenerate(JsonElement root)
    {
        if (_server is not { HasExited: false }) { Emit(new { error = "模型未加载" }); return; }
        var system = root.TryGetProperty("system", out var s) ? s.GetString() ?? "" : "";
        var user = root.TryGetProperty("user", out var u) ? u.GetString() ?? "" : "";
        var nPredict = root.TryGetProperty("n_predict", out var np) ? np.GetInt32() : 512;
        var temp = root.TryGetProperty("temperature", out var t) ? t.GetDouble() : 0.2;
        var topP = root.TryGetProperty("top_p", out var tp) ? tp.GetDouble() : 0.9;
        var topK = root.TryGetProperty("top_k", out var tk) ? tk.GetInt32() : 40;
        var disableThinking = !root.TryGetProperty("disable_thinking", out var dt) || dt.GetBoolean();
        var content = disableThinking ? (user + "\n\n<think>\n\n</think>\n\n") : user;
        var body = JsonSerializer.Serialize(new
        {
            model = "local",
            messages = new[]
            {
                new { role = "system", content = system },
                new { role = "user", content }
            },
            max_tokens = Math.Max(16, nPredict),
            temperature = temp,
            top_p = topP,
            top_k = topK,
            stream = false,
            chat_template_kwargs = new { enable_thinking = !disableThinking }
        });
        var sw = Stopwatch.StartNew();
        using var req = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{_serverPort}/v1/chat/completions");
        AddAuthHeader(req);
        req.Content = new StringContent(body, Encoding.UTF8, "application/json");
        using var resp = await Http.SendAsync(req);
        var respText = await resp.Content.ReadAsStringAsync();
        if (!resp.IsSuccessStatusCode)
        {
            Emit(new { error = $"llama-server HTTP {(int)resp.StatusCode}: {(respText.Length > 300 ? respText[..300] : respText)}" });
            return;
        }
        var reply = AiEngineRouter.ParseChatContent(respText);
        if (reply is null) { Emit(new { error = "llama-server 返回空内容" }); return; }
        reply = reply.Trim();
        sw.Stop();
        var promptTokens = 0;
        var genTokens = 0;
        var truncated = false;
        try
        {
            using var doc = JsonDocument.Parse(respText);
            if (doc.RootElement.TryGetProperty("usage", out var usage))
            {
                if (usage.TryGetProperty("prompt_tokens", out var pt)) promptTokens = pt.GetInt32();
                if (usage.TryGetProperty("completion_tokens", out var ct)) genTokens = ct.GetInt32();
            }
            if (doc.RootElement.TryGetProperty("choices", out var choices) && choices.ValueKind == JsonValueKind.Array && choices.GetArrayLength() > 0)
            {
                var first = choices[0];
                if (first.TryGetProperty("finish_reason", out var fr) && fr.ValueKind == JsonValueKind.String
                    && string.Equals(fr.GetString(), "length", StringComparison.OrdinalIgnoreCase))
                {
                    truncated = true;
                }
            }
        }
        catch { }
        // 去除可能残留的思考块
        reply = System.Text.RegularExpressions.Regex.Replace(reply, @"<think>[\s\S]*?</think>\s*", "").Trim();
        Emit(new { ok = true, text = reply, prompt_tokens = promptTokens, gen_tokens = genTokens, ttft_ms = 0, total_ms = (int)sw.ElapsedMilliseconds, truncated });
    }

    private static void StopServer()
    {
        try
        {
            if (_server is { HasExited: false })
            {
                _server.Kill(entireProcessTree: true);
                _server.WaitForExit(1500);
            }
        }
        catch { }
        try { _server?.Dispose(); } catch { }
        _server = null;
        _serverApiKey = null;
        _loadedModel = "";
    }

    private static void Emit(object obj)
    {
        Console.WriteLine(JsonSerializer.Serialize(obj));
        Console.Out.Flush();
    }
}
