// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace GerbeePDF.Core;

/// <summary>AI 引擎选择（用户可见只有本地模型 / 在线 API 两种；抽取式为内部兜底）。</summary>
public enum AiPreference
{
    Local,
    Api
}

public enum AiEngineKindWin
{
    LocalLlm,
    ExternalApi,
    Extractive
}

/// <summary>主流 OpenAI 兼容服务商预设（与 macOS AIProviderPresets 对齐，Windows 端保持同一份清单）。</summary>
public sealed record AiProviderPreset(
    string Name,
    string BaseUrl,
    string DefaultModel,
    IReadOnlyList<string> SuggestedModels,
    string Note,
    bool RequiresApiKey = true);

public static class AiProviderPresets
{
    public static readonly IReadOnlyList<AiProviderPreset> All =
    [
        new("OpenAI", "https://api.openai.com/v1", "gpt-4o-mini",
            ["gpt-4o-mini", "gpt-4o", "gpt-4.1", "gpt-4.1-mini", "o4-mini"],
            "需要海外网络环境与 OpenAI API Key。"),
        new("DeepSeek", "https://api.deepseek.com/v1", "deepseek-chat",
            ["deepseek-chat", "deepseek-reasoner"],
            "国内直连，性价比高；深度思考模型可能较慢。"),
        new("通义千问（阿里云百炼）", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus",
            ["qwen-plus", "qwen-max", "qwen-turbo", "qwen-long"],
            "阿里云百炼 DashScope 兼容模式。"),
        new("硅基流动 SiliconFlow", "https://api.siliconflow.cn/v1", "deepseek-ai/DeepSeek-V3",
            ["deepseek-ai/DeepSeek-V3", "Qwen/Qwen2.5-72B-Instruct", "Qwen/Qwen2.5-7B-Instruct"],
            "国内聚合平台，模型选择多。"),
        new("智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "glm-4-flash",
            ["glm-4-flash", "glm-4-plus", "glm-4-long"],
            "智谱开放平台，glm-4-flash 有免费额度。"),
        new("Kimi（月之暗面）", "https://api.moonshot.cn/v1", "moonshot-v1-8k",
            ["moonshot-v1-8k", "moonshot-v1-32k", "moonshot-v1-128k", "kimi-latest"],
            "长上下文友好，适合长文档总结。"),
        new("OpenRouter", "https://openrouter.ai/api/v1", "openai/gpt-4o-mini",
            ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "google/gemini-flash-1.5", "deepseek/deepseek-chat"],
            "一个 Key 可调用多家模型（聚合网关）。"),
        new("MiniMax", "https://api.minimax.chat/v1", "MiniMax-Text-01",
            ["MiniMax-Text-01", "abab6.5s-chat"],
            "MiniMax 开放平台。"),
        new("本地 Ollama", "http://localhost:11434/v1", "qwen2.5:7b",
            ["qwen2.5:7b", "qwen2.5:14b", "llama3.1:8b", "deepseek-r1:8b"],
            "本机运行的 Ollama 服务（无需 API Key；需先安装 Ollama 并 pull 模型）。", false),
    ];
}

/// <summary>一条在线 API 配置；API Key 使用本机 AES-GCM 加密（与旧版 ai-config 一致）独立保存。</summary>
public sealed class AiApiProvider
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public string BaseUrl { get; set; } = "";
    public string ModelId { get; set; } = "";
    public double Temperature { get; set; } = 0.2;
    public int MaxTokens { get; set; } = 4096;

    public string Endpoint()
    {
        var b = BaseUrl.Trim();
        if (b.Length == 0) return "";
        if (b.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)) return b;
        return b.TrimEnd('/') + "/chat/completions";
    }

    public string ModelsEndpoint()
    {
        var b = BaseUrl.Trim();
        if (b.Length == 0) return "";
        if (b.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase))
            b = b[..^"/chat/completions".Length];
        return b.TrimEnd('/') + "/models";
    }

    public bool IsKeyOptional()
    {
        var preset = AiProviderPresets.All.FirstOrDefault(p => string.Equals(p.BaseUrl, BaseUrl.Trim(), StringComparison.OrdinalIgnoreCase));
        if (preset is not null && !preset.RequiresApiKey) return true;
        if (Uri.TryCreate(BaseUrl.Trim(), UriKind.Absolute, out var uri))
        {
            // Uri.Host 对 IPv6 字面量返回带方括号的 "[::1]"，必须先剥掉，
            // 否则本机服务会被误判为「未配置 Key」。
            var host = uri.Host.ToLowerInvariant().Trim('[', ']');
            if (host is "localhost" or "127.0.0.1" or "::1") return true;
            if (System.Net.IPAddress.TryParse(host, out var ip) && System.Net.IPAddress.IsLoopback(ip)) return true;
        }
        return false;
    }
}

/// <summary>多 API 配置 + Key 加密存储 + 首次上传确认（与 macOS AIProviderStore 对齐）。</summary>
public sealed class AiProviderStore
{
    public static AiProviderStore Shared { get; } = new();

    public sealed class StoreState
    {
        public List<AiApiProvider> Providers { get; set; } = [];
        public Guid? DefaultProviderId { get; set; }
        public bool UploadConfirmed { get; set; }
        /// <summary>按服务商 ID 隔离的上传确认集合（新增第三方服务商必须重新确认）。</summary>
        public List<string> ConfirmedProviderIds { get; set; } = [];
        public Dictionary<string, string> EncryptedKeys { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public bool OnboardingDone { get; set; }
        public string EnginePreference { get; set; } = "local";
        /// <summary>在线 API 模式下默认直接上传 PDF 原件给服务商阅读（无需本地 OCR）。</summary>
        public bool UploadRawPdfToApi { get; set; } = true;
    }

    private readonly string _path;
    private StoreState _state = new();
    private readonly object _lock = new();

    private readonly bool _migrateLegacy;

    public AiProviderStore(string? path = null, bool migrateLegacy = true)
    {
        _migrateLegacy = migrateLegacy && path is null;
        _path = path ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "GerbeePDF", "ai-providers.json");
        Load();
    }

    public StoreState State { get { lock (_lock) return Clone(_state); } }

    private static StoreState Clone(StoreState s) => new()
    {
        Providers = s.Providers.Select(CloneProvider).ToList(),
        DefaultProviderId = s.DefaultProviderId,
        UploadConfirmed = s.UploadConfirmed,
        ConfirmedProviderIds = (s.ConfirmedProviderIds ?? []).ToList(),
        EncryptedKeys = new Dictionary<string, string>(s.EncryptedKeys, StringComparer.OrdinalIgnoreCase),
        OnboardingDone = s.OnboardingDone,
        EnginePreference = s.EnginePreference,
        UploadRawPdfToApi = s.UploadRawPdfToApi
    };

    private static AiApiProvider CloneProvider(AiApiProvider p) => new()
    {
        Id = p.Id, Name = p.Name, BaseUrl = p.BaseUrl, ModelId = p.ModelId,
        Temperature = p.Temperature, MaxTokens = p.MaxTokens
    };

    public void Load()
    {
        lock (_lock)
        {
            if (File.Exists(_path))
            {
                try
                {
                    var loaded = JsonSerializer.Deserialize<StoreState>(File.ReadAllText(_path, Encoding.UTF8));
                    if (loaded is not null)
                    {
                        loaded.Providers ??= [];
                        loaded.ConfirmedProviderIds ??= [];
                        loaded.EncryptedKeys = new Dictionary<string, string>(loaded.EncryptedKeys ?? [], StringComparer.OrdinalIgnoreCase);
                        // 一次性迁移旧版全局确认标记：仅赋给当时的默认服务商，绝不放开全部新增服务商。
                        if (loaded.UploadConfirmed && loaded.ConfirmedProviderIds.Count == 0 && loaded.Providers.Count > 0)
                        {
                            var defId = loaded.DefaultProviderId ?? loaded.Providers[0].Id;
                            loaded.ConfirmedProviderIds.Add(defId.ToString("N"));
                            loaded.UploadConfirmed = false;
                        }
                        _state = loaded;
                        return;
                    }
                }
                catch (Exception ex)
                {
                    // 配置损坏时不能静默清空：所有 API 配置与加密 Key 会永久丢失（Key 无法恢复）。
                    // 先备份损坏文件供排查，再回退空配置。
                    try { File.Copy(_path, _path + ".corrupt", overwrite: true); } catch { }
                    AiPaths.Log($"ai-providers.json 解析失败，已备份为 .corrupt：{ex.Message}");
                }
            }
            _state = new StoreState();
            // 兼容旧版单配置 ai-config.json（若存在则迁移为第一条 provider）
            if (!_migrateLegacy) return;
            var legacy = PdfAIAssistantService.LoadConfig();
            if (!string.IsNullOrWhiteSpace(legacy.BaseUrl) && !string.IsNullOrWhiteSpace(legacy.Model))
            {
                var p = new AiApiProvider { Name = "OpenAI", BaseUrl = legacy.BaseUrl, ModelId = legacy.Model };
                _state.Providers.Add(p);
                _state.DefaultProviderId = p.Id;
                _state.UploadConfirmed = legacy.UploadConsentGranted;
                if (!string.IsNullOrWhiteSpace(legacy.EncryptedApiKey))
                    _state.EncryptedKeys[p.Id.ToString("N")] = legacy.EncryptedApiKey;
                _state.EnginePreference = legacy.Enabled ? "api" : "local";
                SaveLocked();
            }
        }
    }

    public void Save()
    {
        lock (_lock) SaveLocked();
    }

    private void SaveLocked()
    {
        var dir = Path.GetDirectoryName(_path)!;
        Directory.CreateDirectory(dir);
        // 原子写：先写临时文件再替换，避免中途崩溃/断电导致文件截断、
        // 下次启动静默清空全部 API 配置与加密 Key。
        var tmp = _path + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(_state, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
        File.Move(tmp, _path, overwrite: true);
    }

    public IReadOnlyList<AiApiProvider> Providers => State.Providers;

    public AiApiProvider? DefaultProvider
    {
        get
        {
            var s = State;
            return s.Providers.FirstOrDefault(p => p.Id == s.DefaultProviderId) ?? s.Providers.FirstOrDefault();
        }
    }

    public AiApiProvider? FindProvider(Guid id) => State.Providers.FirstOrDefault(p => p.Id == id);

    public void SetDefaultProvider(Guid id)
    {
        lock (_lock)
        {
            if (!_state.Providers.Any(p => p.Id == id)) return;
            _state.DefaultProviderId = id;
            SaveLocked();
        }
    }

    public void UpsertProvider(AiApiProvider provider, string? apiKey)
    {
        lock (_lock)
        {
            var idx = _state.Providers.FindIndex(p => p.Id == provider.Id);
            var endpointChanged = false;
            if (idx >= 0)
            {
                endpointChanged = !string.Equals(_state.Providers[idx].Endpoint(), provider.Endpoint(), StringComparison.OrdinalIgnoreCase);
                _state.Providers[idx] = CloneProvider(provider);
            }
            else
            {
                _state.Providers.Add(CloneProvider(provider));
            }
            if (_state.DefaultProviderId is null) _state.DefaultProviderId = provider.Id;
            var key = apiKey?.Trim() ?? "";
            if (key.Length > 0)
            {
                _state.EncryptedKeys[provider.Id.ToString("N")] = PdfAIAssistantService.EncryptSecret(key);
            }
            else if (endpointChanged)
            {
                // 服务地址变更且未提供新 Key：必须清除旧 Key，防止把旧服务商 Key 发到新地址（R6-03 / R7-01）。
                _state.EncryptedKeys.Remove(provider.Id.ToString("N"));
            }
            if (endpointChanged)
            {
                _state.ConfirmedProviderIds.RemoveAll(x => string.Equals(x, provider.Id.ToString("N"), StringComparison.OrdinalIgnoreCase));
            }
            SaveLocked();
        }
    }

    public void DeleteProvider(Guid id)
    {
        lock (_lock)
        {
            _state.Providers.RemoveAll(p => p.Id == id);
            _state.EncryptedKeys.Remove(id.ToString("N"));
            _state.ConfirmedProviderIds.RemoveAll(x => string.Equals(x, id.ToString("N"), StringComparison.OrdinalIgnoreCase));
            if (_state.DefaultProviderId == id) _state.DefaultProviderId = _state.Providers.FirstOrDefault()?.Id;
            SaveLocked();
        }
    }

    public string GetApiKey(Guid id)
    {
        var s = State;
        return s.EncryptedKeys.TryGetValue(id.ToString("N"), out var enc)
            ? PdfAIAssistantService.DecryptSecret(enc) : "";
    }

    public bool HasApiKey(Guid id) => !string.IsNullOrWhiteSpace(GetApiKey(id));

    public void SetApiKey(Guid id, string key)
    {
        lock (_lock)
        {
            if (string.IsNullOrWhiteSpace(key)) _state.EncryptedKeys.Remove(id.ToString("N"));
            else _state.EncryptedKeys[id.ToString("N")] = PdfAIAssistantService.EncryptSecret(key.Trim());
            SaveLocked();
        }
    }

    public bool IsReady(AiApiProvider p) =>
        p.Endpoint().Length > 0 && !string.IsNullOrWhiteSpace(p.ModelId) && (p.IsKeyOptional() || HasApiKey(p.Id));

    public bool IsUploadConfirmed(Guid providerId)
    {
        lock (_lock)
        {
            return _state.ConfirmedProviderIds.Any(x => string.Equals(x, providerId.ToString("N"), StringComparison.OrdinalIgnoreCase));
        }
    }

    public void ConfirmUpload(Guid providerId)
    {
        lock (_lock)
        {
            var key = providerId.ToString("N");
            if (!_state.ConfirmedProviderIds.Any(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase)))
                _state.ConfirmedProviderIds.Add(key);
            SaveLocked();
        }
    }

    public void ResetUploadConfirmation(Guid? providerId = null)
    {
        lock (_lock)
        {
            if (providerId.HasValue)
                _state.ConfirmedProviderIds.RemoveAll(x => string.Equals(x, providerId.Value.ToString("N"), StringComparison.OrdinalIgnoreCase));
            else
                _state.ConfirmedProviderIds.Clear();
            _state.UploadConfirmed = false;
            SaveLocked();
        }
    }

    public bool UploadConfirmed
    {
        get => State.UploadConfirmed || (DefaultProvider is { } d && IsUploadConfirmed(d.Id));
        set
        {
            lock (_lock)
            {
                _state.UploadConfirmed = false;
                if (value)
                {
                    var defId = _state.DefaultProviderId ?? _state.Providers.FirstOrDefault()?.Id;
                    if (defId.HasValue)
                    {
                        var key = defId.Value.ToString("N");
                        if (!_state.ConfirmedProviderIds.Any(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase)))
                            _state.ConfirmedProviderIds.Add(key);
                    }
                    else
                    {
                        _state.UploadConfirmed = true;
                    }
                }
                else
                {
                    _state.ConfirmedProviderIds.Clear();
                }
                SaveLocked();
            }
        }
    }

    public bool OnboardingDone
    {
        get => State.OnboardingDone;
        set { lock (_lock) { _state.OnboardingDone = value; SaveLocked(); } }
    }

    public string EnginePreference
    {
        get => State.EnginePreference;
        set { lock (_lock) { _state.EnginePreference = value == "api" ? "api" : "local"; SaveLocked(); } }
    }

    public bool UploadRawPdfToApi
    {
        get => State.UploadRawPdfToApi;
        set { lock (_lock) { _state.UploadRawPdfToApi = value; SaveLocked(); } }
    }
}

/// <summary>本地上 GGUF 模型目录（与 macOS LLMCatalog 对齐，固定 HF 链接 + SHA-256）。</summary>
public sealed record AiCatalogFile(string Filename, string Url, long Size, string Sha256);

public sealed record AiCatalogModel(
    string Id,
    string Name,
    string Summary,
    string License,
    string SourceRepo,
    IReadOnlyList<AiCatalogFile> Files,
    bool Recommended)
{
    public long TotalBytes => Files.Sum(f => f.Size);
    public string DirectoryName => Name.Split(' ')[0];
}

public static class AiLlmCatalog
{
    public static readonly IReadOnlyList<AiCatalogModel> Models =
    [
        new("qwen3.5-4b-q4km", "Qwen3.5-4B (Q4_K_M)",
            "推荐入门模型。约 3GB，速度快，适合日常文档总结与问答。", "Apache-2.0", "ggml-org/Qwen3.5-4B-GGUF",
            [new AiCatalogFile("Qwen3.5-4B-Q4_K_M.gguf",
                "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/8d43d974efc48399cb58957ad49c8b26bf5a109c/Qwen3.5-4B-Q4_K_M.gguf",
                3032091584, "217002fa8008ef4fc6d548353a3aebef055a96e6ff8e0e2c0953ef8254a89c14")], true),
        new("qwen3.5-4b-q8", "Qwen3.5-4B (Q8_0)",
            "4B 高精度量化。质量更好，体积约 4.5GB。", "Apache-2.0", "ggml-org/Qwen3.5-4B-GGUF",
            [new AiCatalogFile("Qwen3.5-4B-Q8_0.gguf",
                "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/8d43d974efc48399cb58957ad49c8b26bf5a109c/Qwen3.5-4B-Q8_0.gguf",
                4482403264, "1b19cef95f45262988c3a82319cc0018022ef4a930ee11182425023587cd2ca5")], false),
        new("qwen3.5-9b-q4km", "Qwen3.5-9B (Q4_K_M)",
            "更大模型。总结质量更好，需要约 6GB 内存，24GB 设备可流畅运行。", "Apache-2.0", "unsloth/Qwen3.5-9B-GGUF",
            [new AiCatalogFile("Qwen3.5-9B-Q4_K_M.gguf",
                "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/3885219b6810b007914f3a7950a8d1b469d598a5/Qwen3.5-9B-Q4_K_M.gguf",
                5680522464, "03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8")], false),
        new("qwen3-4b-instruct-q4km", "Qwen3-4B-Instruct-2507 (Q4_K_M)",
            "非思考模式指令模型，响应直接，适合总结与问答。", "Apache-2.0", "unsloth/Qwen3-4B-Instruct-2507-GGUF",
            [new AiCatalogFile("Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
                "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
                2497281120, "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597")], false),
    ];

    public static readonly AiCatalogModel Recommended = Models[0];
}

/// <summary>已安装的 GGUF 模型信息（GGUF 头部元数据解析，不加载权重）。</summary>
public sealed class InstalledAiModel
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Path { get; set; } = "";
    public long SizeBytes { get; set; }
    public string Quantization { get; set; } = "未知";
    public string ParameterCount { get; set; } = "未知";
    public int ContextLength { get; set; } = 4096;

    public bool Exists()
    {
        try
        {
            var fi = new FileInfo(Path);
            return fi.Exists && fi.Length == SizeBytes;
        }
        catch { return false; }
    }
}

/// <summary>GGUF 头部读取器（与 macOS LLMGGUFReader 同逻辑，仅读元数据与张量目录）。</summary>
public static class GgufHeaderReader
{
    public sealed record Meta(string? Name, string? Quantization, string? ParameterCount, int? ContextLength);

    public static Meta? Read(string path)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            using var br = new BinaryReader(fs);
            var magic = Encoding.ASCII.GetString(br.ReadBytes(4));
            if (magic != "GGUF") return null;
            var version = br.ReadUInt32();
            if (version != 2 && version != 3) return null;
            var tensorCount = br.ReadUInt64();
            var kvCount = br.ReadUInt64();
            if (tensorCount == 0) return null;

            string? name = null, sizeLabel = null;
            int? ctx = null;
            ulong alignment = 32;
            for (ulong k = 0; k < kvCount; k++)
            {
                var key = ReadString(br);
                var type = br.ReadUInt32();
                switch (type)
                {
                    case 4:
                    case 5:
                        var v = br.ReadUInt32();
                        if (key.EndsWith(".context_length", StringComparison.Ordinal)) ctx = (int)v;
                        if (key == "general.alignment") alignment = v;
                        break;
                    case 8 when key == "general.name":
                        name = ReadString(br);
                        break;
                    case 8 when key == "general.size_label":
                        sizeLabel = ReadString(br);
                        break;
                    case 9:
                        var elemType = br.ReadUInt32();
                        var count = br.ReadUInt64();
                        SkipValues(br, elemType, count);
                        break;
                    default:
                        SkipValues(br, type, 1);
                        break;
                }
            }
            // 不校验全部张量偏移（大文件可能跨 GB），只读取头部元数据即可。
            _ = tensorCount;
            return new Meta(name, InferQuant(path), sizeLabel, ctx);
        }
        catch { return null; }
    }

    private static string ReadString(BinaryReader br)
    {
        var len = br.ReadUInt64();
        if (len > 1 << 20) throw new InvalidDataException();
        var bytes = br.ReadBytes((int)len);
        return Encoding.UTF8.GetString(bytes);
    }

    private static void SkipValues(BinaryReader br, uint type, ulong count)
    {
        if (type == 8)
        {
            for (ulong i = 0; i < count; i++)
            {
                var len = br.ReadUInt64();
                br.BaseStream.Seek((long)len, SeekOrigin.Current);
            }
            return;
        }
        int width = type switch { 0 or 1 or 7 => 1, 2 or 3 => 2, 4 or 5 or 6 => 4, 10 or 11 or 12 => 8, _ => throw new InvalidDataException() };
        br.BaseStream.Seek((long)(count * (ulong)width), SeekOrigin.Current);
    }

    public static string InferQuant(string filename)
    {
        var upper = Path.GetFileName(filename).ToUpperInvariant();
        foreach (var q in new[] { "IQ1_S", "IQ1_M", "IQ2_XXS", "IQ2_XS", "IQ2_M", "IQ3_XXS", "IQ3_XS", "IQ3_M", "IQ4_NL", "IQ4_XS",
                     "Q2_K", "Q3_K_S", "Q3_K_M", "Q3_K_L", "Q4_0", "Q4_1", "Q4_K_S", "Q4_K_M", "Q5_0", "Q5_1", "Q5_K_S", "Q5_K_M", "Q6_K", "Q8_0", "BF16", "F16", "F32" })
        {
            if (upper.Contains(q)) return q;
        }
        return "未知";
    }

    public static string InferParams(string name)
    {
        var m = System.Text.RegularExpressions.Regex.Match(name.ToLowerInvariant(), @"[0-9]+(?:\.[0-9]+)?b\b");
        return m.Success ? m.Value.ToUpperInvariant() : "未知";
    }
}
