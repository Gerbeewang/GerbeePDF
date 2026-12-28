// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;

namespace GerbeePDF.Core;

/// <summary>AI 助手本地目录与路径解析（与 macOS GerbeeAIPaths 对齐）。</summary>
public static class AiPaths
{
    public static string AppSupport => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GerbeePDF");

    public static string LlmModels => Path.Combine(AppSupport, "LLMModels");
    public static string Config => Path.Combine(AppSupport, "Config");
    public static string Logs => Path.Combine(AppSupport, "Logs");
    public static string LlmRegistryPath => Path.Combine(Config, "llm-models.json");

    public static void EnsureDirectories()
    {
        Directory.CreateDirectory(LlmModels);
        Directory.CreateDirectory(Config);
        Directory.CreateDirectory(Logs);
    }

    private static readonly object LogLock = new();

    private static bool _dirsReady;

    public static void Log(string message)
    {
        try
        {
            // 目录只建一次（此前每条日志都做 3 次 CreateDirectory 系统调用）
            if (!_dirsReady) { EnsureDirectories(); _dirsReady = true; }
            lock (LogLock)
            {
                var path = Path.Combine(Logs, "ai.log");
                // 超过 2MB 轮转：此前无上限，长期运行日志会无限增长。
                var fi = new FileInfo(path);
                if (fi.Exists && fi.Length > 2 * 1024 * 1024)
                {
                    var bak = Path.Combine(Logs, "ai.log.1");
                    if (File.Exists(bak)) File.Delete(bak);
                    File.Move(path, bak);
                }
                File.AppendAllText(path,
                    $"[{DateTimeOffset.Now:O}] {message}{Environment.NewLine}", Encoding.UTF8);
            }
        }
        catch { }
    }

    /// <summary>LLMHelper.exe 所在目录（随发布包放在应用目录下）。</summary>
    public static string? FindLlmHelper()
    {
        var candidates = new List<string>
        {
            Path.Combine(AppContext.BaseDirectory, "LLMHelper.exe"),
            Path.Combine(AppContext.BaseDirectory, "Helpers", "LLMHelper.exe"),
            Path.Combine(AppContext.BaseDirectory, "llm", "LLMHelper.exe"),
        };
        // 开发期：仓库根目录 build/helpers/LLMHelper.exe
        try
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            for (var i = 0; i < 8 && dir is not null; i++, dir = dir.Parent)
            {
                candidates.Add(Path.Combine(dir.FullName, "build", "helpers", "LLMHelper.exe"));
                candidates.Add(Path.Combine(dir.FullName, "apps", "windows-app", "src", "LLMHelper", "bin", "Release", "net8.0", "win-x64", "LLMHelper.exe"));
            }
        }
        catch { }
        // 只接受依赖齐全的副本：LLMHelper.exe 是 apphost，缺少 LLMHelper.dll / GerbeePDF.Core.dll
        // 时启动即报错（"推理组件意外退出"），宁可继续找下一个候选也不能命中残缺副本。
        return candidates.FirstOrDefault(c => File.Exists(c) && HasHelperDependencies(c));
    }

    private static bool HasHelperDependencies(string helperExe)
    {
        try
        {
            var dir = Path.GetDirectoryName(helperExe);
            if (dir is null) return false;
            return File.Exists(Path.Combine(dir, "LLMHelper.dll"))
                && File.Exists(Path.Combine(dir, "GerbeePDF.Core.dll"));
        }
        catch { return false; }
    }

    /// <summary>LLMHelper 同目录的 llama.cpp 运行库目录（DLL 需在 Helper 旁或工作目录）。</summary>
    public static string? FindLlmRuntimeDir()
    {
        var helper = FindLlmHelper();
        if (helper is not null)
        {
            var dir = Path.GetDirectoryName(helper)!;
            if (Directory.GetFiles(dir, "llama*.dll").Length > 0) return dir;
        }
        var candidates = new List<string>
        {
            Path.Combine(AppContext.BaseDirectory, "llm"),
            Path.Combine(AppContext.BaseDirectory, "runtimes", "win-x64", "native", "llm"),
        };
        // 不再包含开发机硬编码的 C:\Work\... 路径：正式包里它既永远匹配不上，
        // 又会让任何能创建该目录的低权限进程可以劫持运行库 DLL。
        try
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            for (var i = 0; i < 8 && dir is not null; i++, dir = dir.Parent)
            {
                candidates.Add(Path.Combine(dir.FullName, "build", "llm-win", "runtime"));
                candidates.Add(Path.Combine(dir.FullName, "Vendor", "llm-win", "win-cpu-x64"));
            }
        }
        catch { }
        return candidates.FirstOrDefault(d => Directory.Exists(d) && Directory.GetFiles(d, "llama*.dll").Length > 0);
    }
}

/// <summary>本地 GGUF 模型注册表（扫描 LLMModels 目录、导入、删除、选中）。</summary>
public sealed class AiLocalModelRegistry
{
    public static AiLocalModelRegistry Shared { get; } = new();

    public sealed class State
    {
        public List<InstalledAiModel> Models { get; set; } = [];
        public string SelectedModelId { get; set; } = "";
    }

    private readonly string _path;
    private State _state = new();
    private readonly object _lock = new();

    public AiLocalModelRegistry(string? path = null)
    {
        _path = path ?? AiPaths.LlmRegistryPath;
        Load();
    }

    public IReadOnlyList<InstalledAiModel> Models { get { lock (_lock) return _state.Models.Select(Clone).ToList(); } }

    public string SelectedModelId
    {
        get { lock (_lock) return _state.SelectedModelId; }
        set { lock (_lock) { _state.SelectedModelId = value; SaveLocked(); } }
    }

    public InstalledAiModel? SelectedModel
    {
        get { lock (_lock) return _state.Models.FirstOrDefault(m => m.Id == _state.SelectedModelId && m.Exists()); }
    }

    public bool IsInstalled(AiCatalogModel catalog)
    {
        var file = catalog.Files.FirstOrDefault();
        if (file is null) return false;
        lock (_lock)
        {
            return _state.Models.Any(m => m.SizeBytes == file.Size
                && string.Equals(Path.GetFileName(m.Path), file.Filename, StringComparison.OrdinalIgnoreCase)
                && m.Exists());
        }
    }

    private static InstalledAiModel Clone(InstalledAiModel m) => new()
    {
        Id = m.Id, Name = m.Name, Path = m.Path, SizeBytes = m.SizeBytes,
        Quantization = m.Quantization, ParameterCount = m.ParameterCount, ContextLength = m.ContextLength
    };

    public void Load()
    {
        AiPaths.EnsureDirectories();
        State loaded = new();
        if (File.Exists(_path))
        {
            try
            {
                loaded = JsonSerializer.Deserialize<State>(File.ReadAllText(_path, Encoding.UTF8)) ?? new State();
            }
            catch (Exception ex)
            {
                // 损坏时备份原文件，避免静默清空已登记模型（模型文件本身仍在磁盘，可重新扫描恢复）。
                try { File.Copy(_path, _path + ".corrupt", overwrite: true); } catch { }
                AiPaths.Log($"llm-models.json 解析失败，已备份为 .corrupt：{ex.Message}");
                loaded = new State();
            }
        }
        lock (_lock)
        {
            _state = loaded;
            // Models 为 null 时会 NRE；这里是 static Shared 的字段初始化路径，
            // NRE 会变成 TypeInitializationException 导致该类型永久不可用。
            _state.Models = (_state.Models ?? []).Where(m => m.Exists()).ToList();
        }
        ScanDisk();
    }

    private void SaveLocked()
    {
        try
        {
            AiPaths.EnsureDirectories();
            // 原子写：先写临时文件再替换，避免中途崩溃导致文件截断、已登记模型丢失。
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_state, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
            File.Move(tmp, _path, overwrite: true);
        }
        catch { }
    }

    public void ScanDisk()
    {
        AiPaths.EnsureDirectories();
        var found = new List<string>();
        try
        {
            foreach (var f in Directory.EnumerateFiles(AiPaths.LlmModels, "*.gguf", SearchOption.AllDirectories))
            {
                var n = Path.GetFileName(f).ToLowerInvariant();
                if (n.StartsWith("mmproj") || n.StartsWith("mtp-")) continue;
                found.Add(f);
            }
        }
        catch { }
        lock (_lock)
        {
            var before = _state.Models.Count;
            _state.Models.RemoveAll(m => !m.Exists());
            var changed = _state.Models.Count != before;
            foreach (var path in found)
            {
                if (_state.Models.Any(m => string.Equals(m.Path, path, StringComparison.OrdinalIgnoreCase))) continue;
                var m = Inspect(path);
                if (m is not null)
                {
                    _state.Models.Add(m);
                    changed = true;
                }
            }
            _state.Models.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));
            if (_state.Models.All(m => m.Id != _state.SelectedModelId))
                _state.SelectedModelId = _state.Models.FirstOrDefault(m => m.Exists())?.Id ?? "";
            if (changed) SaveLocked();
        }
    }

    public static InstalledAiModel? Inspect(string path)
    {
        try
        {
            var fi = new FileInfo(path);
            if (!fi.Exists) return null;
            var meta = GgufHeaderReader.Read(path);
            var name = meta?.Name;
            if (string.IsNullOrWhiteSpace(name))
                name = Path.GetFileNameWithoutExtension(path);
            return new InstalledAiModel
            {
                Id = path,
                Name = name,
                Path = path,
                SizeBytes = fi.Length,
                Quantization = meta?.Quantization ?? GgufHeaderReader.InferQuant(path),
                ParameterCount = meta?.ParameterCount ?? GgufHeaderReader.InferParams(name),
                ContextLength = meta?.ContextLength ?? 4096,
            };
        }
        catch { return null; }
    }

    public void Register(InstalledAiModel model)
    {
        lock (_lock)
        {
            _state.Models.RemoveAll(m => string.Equals(m.Path, model.Path, StringComparison.OrdinalIgnoreCase));
            _state.Models.Add(Clone(model));
            _state.Models.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));
            if (_state.Models.All(m => m.Id != _state.SelectedModelId)) _state.SelectedModelId = model.Id;
            SaveLocked();
        }
    }

    public void SetSelected(string id)
    {
        lock (_lock)
        {
            _state.SelectedModelId = id;
            SaveLocked();
        }
    }

    public void Delete(InstalledAiModel model)
    {
        try { if (File.Exists(model.Path)) File.Delete(model.Path); } catch { }
        try
        {
            var parent = Path.GetDirectoryName(model.Path);
            if (parent is not null && parent.StartsWith(AiPaths.LlmModels, StringComparison.OrdinalIgnoreCase)
                && Directory.Exists(parent) && !Directory.EnumerateFileSystemEntries(parent).Any())
                Directory.Delete(parent);
        }
        catch { }
        lock (_lock)
        {
            _state.Models.RemoveAll(m => m.Id == model.Id);
            if (_state.SelectedModelId == model.Id)
                _state.SelectedModelId = _state.Models.FirstOrDefault(m => m.Exists())?.Id ?? "";
            SaveLocked();
        }
    }

    public InstalledAiModel Import(string sourcePath)
    {
        if (!sourcePath.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase))
            throw new PdfEngineException("只支持 .gguf 格式的模型文件");
        AiPaths.EnsureDirectories();
        var folder = Path.GetFileName(Path.GetDirectoryName(sourcePath) ?? "");
        var destDir = (folder.Length == 0 || folder.Equals("LLMModels", StringComparison.OrdinalIgnoreCase) || folder.Equals("Custom", StringComparison.OrdinalIgnoreCase))
            ? Path.Combine(AiPaths.LlmModels, "Custom")
            : Path.Combine(AiPaths.LlmModels, folder);
        Directory.CreateDirectory(destDir);
        var dest = Path.Combine(destDir, Path.GetFileName(sourcePath));
        if (File.Exists(dest)) throw new PdfEngineException($"同名模型文件已存在：{Path.GetFileName(sourcePath)}");
        File.Copy(sourcePath, dest);
        var m = Inspect(dest) ?? throw new PdfEngineException("无法读取 GGUF 模型信息");
        Register(m);
        return m;
    }
}
