// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

/// <summary>统一生成请求 / 结果（与 macOS AIEngineRouter 对齐，支持多模态 JPEG 图片直传视觉 API）。</summary>
public sealed record AiGenerateRequest(
    string System,
    string User,
    double Temperature = 0.2,
    int MaxTokens = 2048,
    Guid? ProviderId = null,
    IReadOnlyList<byte[]>? Images = null);

public sealed record AiGenerateResult(string Text, AiEngineKindWin Engine);

public class AiEngineException : PdfEngineException
{
    public AiEngineException(string message) : base(message) { }
}

public sealed class AiVisionUnsupportedException : AiEngineException
{
    public AiVisionUnsupportedException(string message) : base(message) { }
}

public static class AiEngineRouter
{
    // 单次超时由 CallOpenAiCompatibleAsync 内按请求规模与图片数量自适应（60~600s）
    private static readonly HttpClient Http = new() { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>按用户偏好解析实际可尝试的引擎（首选在前；未安装/未配置/未确认上传的不会进入）。</summary>
    public static IReadOnlyList<AiEngineKindWin> ResolutionOrder(AiPreference preference, Guid? providerId = null)
    {
        var localReady = AiLocalModelRegistry.Shared.SelectedModel is not null;
        var store = AiProviderStore.Shared;
        var provider = providerId.HasValue ? store.FindProvider(providerId.Value) : store.DefaultProvider;
        var apiReady = provider is not null && store.IsUploadConfirmed(provider.Id) && store.IsReady(provider);
        return preference switch
        {
            AiPreference.Local => localReady ? [AiEngineKindWin.LocalLlm] : [],
            AiPreference.Api => apiReady ? [AiEngineKindWin.ExternalApi] : [],
            _ => []
        };
    }

    /// <summary>统一生成入口：按偏好顺序尝试引擎，失败收集错误后抛出，由上层决定是否降级抽取式。</summary>
    public static async Task<AiGenerateResult> GenerateAsync(AiGenerateRequest request, AiPreference preference,
        Guid? providerId = null, Action<string>? onError = null, CancellationToken ct = default)
    {
        var order = ResolutionOrder(preference, providerId);
        if (order.Count == 0)
        {
            var store = AiProviderStore.Shared;
            if (preference == AiPreference.Local)
            {
                if (AiLocalModelRegistry.Shared.SelectedModel is null)
                    throw new AiEngineException("尚未安装本地模型。请在 AI 助手中点击「下载本地模型」安装（或导入 GGUF 文件），也可以切换到「在线 API」。");
            }
            else
            {
                var p = providerId.HasValue ? store.FindProvider(providerId.Value) : store.DefaultProvider;
                if (p is null) throw new AiEngineException("尚未配置在线 API。请在 AI 设置中添加 API 配置（Base URL / 模型 / API Key）。");
                if (!store.IsUploadConfirmed(p.Id)) throw new AiEngineException("首次使用该在线 API 服务商需要确认：文档文本或扫描页图片会发送到外部服务。请在 AI 助手中确认后再试。");
                throw new AiEngineException("在线 API 配置未就绪（请检查 Base URL / 模型 / API Key）。");
            }
            throw new AiEngineException("没有可用的 AI 引擎");
        }
        var errors = new List<string>();
        foreach (var engine in order)
        {
            try
            {
                if (engine == AiEngineKindWin.LocalLlm)
                {
                    // R7-02：本地推理使用用户在「推理参数」里设定的温度，请求 MaxTokens 仅作上限。
                    var text = await AiLocalLlmService.Shared.GenerateAsync(
                        request.System, request.User, null, request.MaxTokens, null, ct);
                    return new AiGenerateResult(text, AiEngineKindWin.LocalLlm);
                }
                if (engine == AiEngineKindWin.ExternalApi)
                {
                    var text = await GenerateWithApiAsync(request, providerId, ct);
                    return new AiGenerateResult(text, AiEngineKindWin.ExternalApi);
                }
            }
            catch (AiVisionUnsupportedException ve)
            {
                onError?.Invoke(ve.Message);
                throw;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (OperationCanceledException oce)
            {
                // HttpClient 超时抛的 TaskCanceledException 也继承 OperationCanceledException，
                // 但此时令牌并未被取消；必须报「超时」而不是当成用户取消（否则用户看到「已取消」却不知是网络问题）。
                var msg = $"{EngineDisplayName(engine)}：请求超时（{oce.Message}）";
                errors.Add(msg);
                onError?.Invoke(msg);
            }
            catch (Exception ex)
            {
                var msg = $"{EngineDisplayName(engine)}：{ex.Message}";
                errors.Add(msg);
                onError?.Invoke(msg);
            }
        }
        throw new AiEngineException(string.Join("；", errors));
    }

    public static string EngineDisplayName(AiEngineKindWin engine) => engine switch
    {
        AiEngineKindWin.LocalLlm => "本地大模型（GGUF）",
        AiEngineKindWin.ExternalApi => "在线 API",
        _ => "本地抽取式兜底"
    };

    public static string EngineName(AiEngineKindWin engine) => engine switch
    {
        AiEngineKindWin.LocalLlm => "localLLM",
        AiEngineKindWin.ExternalApi => "externalAPI",
        _ => "extractive"
    };

    /// <summary>OpenAI 推理系列模型（o1 / o3 / o4）要求 max_completion_tokens 且通常不支持自定义 temperature。</summary>
    public static bool IsReasoningModel(string model)
    {
        var lower = (model ?? "").Trim().ToLowerInvariant();
        var slash = lower.LastIndexOf('/');
        var name = slash >= 0 ? lower[(slash + 1)..] : lower;
        return name.StartsWith("o1", StringComparison.Ordinal)
            || name.StartsWith("o3", StringComparison.Ordinal)
            || name.StartsWith("o4", StringComparison.Ordinal);
    }

    public static bool LooksLikeVisionUnsupported(int statusCode, string body)
    {
        if (statusCode is not (400 or 422)) return false;
        var lower = (body ?? "").ToLowerInvariant();
        var hasImage = lower.Contains("image") || lower.Contains("vision") || lower.Contains("multimodal")
            || lower.Contains("image_url") || lower.Contains("content must be a string");
        var hasReject = lower.Contains("not support") || lower.Contains("unsupported") || lower.Contains("invalid")
            || lower.Contains("expected string") || lower.Contains("not allowed") || lower.Contains("cannot process")
            || lower.Contains("only support") || lower.Contains("text-only") || lower.Contains("multi_modal");
        return hasImage && hasReject;
    }

    private static async Task<string> GenerateWithApiAsync(AiGenerateRequest request, Guid? providerId, CancellationToken ct)
    {
        var store = AiProviderStore.Shared;
        var provider = providerId.HasValue ? store.FindProvider(providerId.Value) : store.DefaultProvider;
        if (provider is null) throw new AiEngineException("尚未配置在线 API");
        if (!store.IsUploadConfirmed(provider.Id)) throw new AiEngineException("首次使用该在线 API 服务商需要确认上传");
        var key = store.GetApiKey(provider.Id);
        if (string.IsNullOrEmpty(key) && !provider.IsKeyOptional()) throw new AiEngineException("尚未配置 API Key");
        // R7-02：尊重 API 配置中用户设定的温度与最大 tokens（请求值仅作上限）。
        var maxTokens = provider.MaxTokens > 0 ? Math.Min(request.MaxTokens, provider.MaxTokens) : request.MaxTokens;
        return await CallOpenAiCompatibleAsync(provider, key, request.System, request.User,
            provider.Temperature, maxTokens, ct, images: request.Images);
    }

    public static async Task<string> CallOpenAiCompatibleAsync(AiApiProvider cfg, string apiKey,
        string systemPrompt, string userPrompt, double temperature = 0.2, int maxTokens = 2048,
        CancellationToken ct = default, string? baseUrlOverride = null, IReadOnlyList<byte[]>? images = null)
    {
        var endpoint = (baseUrlOverride ?? cfg.Endpoint()).Trim();
        if (endpoint.Length == 0) throw new AiEngineException("API 地址无效");
        object userContent;
        if (images is { Count: > 0 })
        {
            var parts = new List<object> { new { type = "text", text = userPrompt } };
            foreach (var img in images)
            {
                parts.Add(new
                {
                    type = "image_url",
                    image_url = new { url = "data:image/jpeg;base64," + Convert.ToBase64String(img) }
                });
            }
            userContent = parts;
        }
        else
        {
            userContent = userPrompt;
        }

        var payload = new Dictionary<string, object>
        {
            ["model"] = cfg.ModelId,
            ["stream"] = false,
            ["messages"] = new object[]
            {
                new { role = "system", content = systemPrompt },
                new { role = "user", content = userContent }
            }
        };
        if (IsReasoningModel(cfg.ModelId))
        {
            payload["max_completion_tokens"] = Math.Max(16, maxTokens);
        }
        else
        {
            payload["temperature"] = temperature;
            payload["max_tokens"] = Math.Max(16, maxTokens);
        }

        var imageCount = images?.Count ?? 0;
        var timeoutSeconds = Math.Clamp(60 + (systemPrompt.Length + userPrompt.Length) / 200.0 + maxTokens / 4.0 + imageCount * 10.0, 60, 600);
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds));

        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        var key = (apiKey ?? "").Trim();
        if (key.Length > 0) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        using var resp = await Http.SendAsync(req, timeoutCts.Token);
        var body = await resp.Content.ReadAsStringAsync(timeoutCts.Token);
        if (!resp.IsSuccessStatusCode)
        {
            if (imageCount > 0 && LooksLikeVisionUnsupported((int)resp.StatusCode, body))
                throw new AiVisionUnsupportedException($"当前 API 模型不支持直接看图（HTTP {(int)resp.StatusCode}），将尝试本地 OCR 后重试。");
            throw new AiEngineException($"HTTP {(int)resp.StatusCode}: {(body.Length > 200 ? body[..200] : body)}");
        }
        var text = ParseChatContent(body);
        if (string.IsNullOrWhiteSpace(text)) throw new AiEngineException("API 返回了空内容");
        return text.Trim();
    }

    public static string? ParseChatContent(string body)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;
            if (root.TryGetProperty("choices", out var choices) && choices.ValueKind == JsonValueKind.Array && choices.GetArrayLength() > 0)
            {
                var first = choices[0];
                if (first.TryGetProperty("message", out var msg) && msg.TryGetProperty("content", out var c) && c.ValueKind == JsonValueKind.String)
                    return c.GetString();
                if (first.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String)
                    return t.GetString();
            }
            // Ollama 风格
            if (root.TryGetProperty("message", out var om) && om.TryGetProperty("content", out var oc) && oc.ValueKind == JsonValueKind.String)
                return oc.GetString();
            if (root.TryGetProperty("content", out var content) && content.ValueKind == JsonValueKind.String)
                return content.GetString();
        }
        catch { }
        return null;
    }

    /// <summary>获取 OpenAI 兼容服务端模型列表（GET /models），失败返回空列表。</summary>
    public static async Task<List<string>> ListModelsAsync(AiApiProvider provider, string? apiKeyOverride = null, CancellationToken ct = default)
    {
        var url = provider.ModelsEndpoint();
        if (url.Length == 0) return [];
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            var key = (apiKeyOverride ?? AiProviderStore.Shared.GetApiKey(provider.Id)).Trim();
            if (key.Length > 0) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            using var resp = await Http.SendAsync(req, ct);
            var body = await resp.Content.ReadAsStringAsync(ct);
            if (!resp.IsSuccessStatusCode) return [];
            using var doc = JsonDocument.Parse(body);
            var list = new List<string>();
            if (doc.RootElement.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in data.EnumerateArray())
                    if (el.TryGetProperty("id", out var id) && id.GetString() is { Length: > 0 } idStr) list.Add(idStr);
            }
            else if (doc.RootElement.TryGetProperty("models", out var models) && models.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in models.EnumerateArray())
                {
                    if (el.TryGetProperty("name", out var n) && n.GetString() is { Length: > 0 } nameStr) list.Add(nameStr);
                    else if (el.TryGetProperty("id", out var id) && id.GetString() is { Length: > 0 } idStr) list.Add(idStr);
                }
            }
            return list.OrderBy(x => x, StringComparer.OrdinalIgnoreCase).ToList();
        }
        catch { return []; }
    }
}

/// <summary>面向大模型的提示词与输出解析（与 macOS AIAssistantService.LLMPrompts / parseModelSummary 对齐）。</summary>
public static class AiLlmPrompts
{
    public const string System = """
        你是一名严谨的中文文档分析师。请完全基于用户提供的文档内容作答，不编造原文没有的信息。
        输出使用 Markdown，语言与原文保持一致（中文文档用中文）。
        """;

    public static string ChunkSummaryPrompt(string heading, string text) =>
        $"以下是文档《{heading}》的一部分内容，请提炼其核心信息，保留关键数字、结论与事实（不要泛泛而谈）：\n\n{text}";

    public static string FinalSummaryPrompt(string title, int pageCount, IEnumerable<string> partials,
        int totalChars, IReadOnlyCollection<int>? incompleteParts = null)
    {
        // 有失败分块时必须如实告知模型，避免它按「完整文档」编出看似完整的假总结。
        var coverageNote = incompleteParts is null || incompleteParts.Count == 0
            ? ""
            : $"\n\n⚠️ 注意：文档第 {string.Join("、", incompleteParts)} 部分未能成功总结，以下内容不覆盖全文。请在「一句话总结」末尾明确注明「本总结未覆盖全文」。";
        return $"文档标题：{title}（共 {pageCount} 页，约 {totalChars} 字）\n\n以下是按顺序整理的文档各部分摘要：\n\n{string.Join("\n\n", partials)}{coverageNote}\n\n" +
            "请据此生成一份完整的中文总结，严格按以下 Markdown 结构输出：\n\n" +
            "## 一句话总结\n（一句话概括整份文档）\n\n" +
            "## 核心要点\n- （3~6 条要点，每条一句话，保留关键数据）\n\n" +
            "## 分章概述\n### 章节标题\n（该章节 1~2 句话概述；按文档原有逻辑分 3~6 个章节）\n\n" +
            "## 结论 / 建议\n（若有明确的结论、风险或建议则列出；没有则写「文档未提供明确结论」）";
    }

    public static string SummaryPrompt(string fullText) =>
        "以下是整份文档的文本内容，请生成完整总结，严格按以下 Markdown 结构输出：\n\n" +
        "## 一句话总结\n（一句话概括整份文档）\n\n" +
        "## 核心要点\n- （3~6 条要点，保留关键数据）\n\n" +
        "## 分章概述\n### 章节标题\n（1~2 句话概述）\n\n" +
        "## 结论 / 建议\n（没有则写「文档未提供明确结论」）\n\n" +
        $"文档内容：\n{fullText}";

    public static string QaSystemPrompt() =>
        "你是文档问答助手。请完全基于用户提供的文档内容回答，不要使用文档之外的知识。\n" +
        "回答要点：\n1. 先直接给出结论，再给必要的依据；\n2. 尽量标注依据所在的页码（格式如 [第2页]）；\n" +
        "3. 如果文档中没有答案，明确说明「文档中未找到相关内容」，不要猜测；\n4. 使用与问题相同的语言，简洁清楚。";

    public static string QaPrompt(string question, string context) =>
        $"文档内容（按页标注）：\n{context}\n\n用户问题：{question}";

    /// <summary>把任意长文本按长度切块（优先在换行处切）。</summary>
    public static List<string> SplitIntoChunks(string text, int maxChars)
    {
        if (maxChars <= 200 || text.Length <= maxChars) return [text];
        var chunks = new List<string>();
        var current = new StringBuilder();
        foreach (var line in text.Split('\n'))
        {
            if (current.Length + line.Length + 1 > maxChars && current.Length > 0)
            {
                chunks.Add(current.ToString());
                current.Clear();
            }
            if (line.Length > maxChars)
            {
                var rest = line;
                while (rest.Length > maxChars)
                {
                    chunks.Add(rest[..maxChars]);
                    rest = rest[maxChars..];
                }
                current.Append(rest);
            }
            else
            {
                if (current.Length > 0) current.Append('\n');
                current.Append(line);
            }
        }
        if (current.ToString().Trim().Length > 0) chunks.Add(current.ToString());
        return chunks.Count == 0 ? [text] : chunks;
    }

    /// <summary>汇总后分段摘要的字符总量（含分隔符）。</summary>
    public static int JoinedPartialsLength(IEnumerable<string> partials) =>
        partials.Sum(p => p.Length + 2);

    /// <summary>把已生成的分段摘要按 maxChars 分组（每组不超过预算）。</summary>
    public static List<List<string>> GroupPartials(IReadOnlyList<string> partials, int maxChars)
    {
        if (maxChars <= 0) return [partials.ToList()];
        var groups = new List<List<string>>();
        var current = new List<string>();
        var currentChars = 0;
        foreach (var partial in partials)
        {
            var size = partial.Length + 2;
            if (current.Count > 0 && currentChars + size > maxChars)
            {
                groups.Add(current);
                current = [];
                currentChars = 0;
            }
            current.Add(partial);
            currentChars += size;
        }
        if (current.Count > 0) groups.Add(current);
        return groups;
    }

    /// <summary>
    /// 多轮压缩分段摘要，保证最终汇总输入不超出模型上下文预算。
    /// 与 macOS 端 AIAssistantService.reducePartials 行为一致：
    /// 超长文档（约 3 万字以上）的 partials 拼接会远超 n_ctx，llama-server 会直接拒绝请求，
    /// 导致总结必然失败并静默退回抽取式，因此必须先压缩到预算内。
    /// </summary>
    public static async Task<List<string>> ReducePartialsAsync(
        IReadOnlyList<string> partials,
        int maxChars,
        int maxTokensPerRound,
        Guid? providerId,
        Func<AiGenerateRequest, CancellationToken, Task<AiGenerateResult>> generate,
        Action<string>? onProgress,
        CancellationToken ct)
    {
        var current = partials.ToList();
        var round = 0;
        // 最多 4 轮压缩，每轮至少把段数减半，防止极端输入无限循环。
        while (current.Count > 1 && JoinedPartialsLength(current) > maxChars && round < 4)
        {
            round++;
            var groups = GroupPartials(current, maxChars);
            if (groups.Count <= 1) break;
            onProgress?.Invoke($"文档较长，正在压缩中间摘要（第 {round} 轮）…");
            var reduced = new List<string>();
            for (var gi = 0; gi < groups.Count; gi++)
            {
                ct.ThrowIfCancellationRequested();
                var group = groups[gi];
                if (group.Count == 1)
                {
                    // 单段已超预算：截断保留开头，避免整段被模型拒绝。
                    var text = group[0];
                    reduced.Add(text.Length > maxChars ? text[..maxChars] : text);
                    continue;
                }
                var r = await generate(new AiGenerateRequest(AiLlmPrompts.System,
                    AiLlmPrompts.ChunkSummaryPrompt($"分段摘要（第 {round} 轮 · 第 {gi + 1} 组）",
                        string.Join("\n\n", group)),
                    0.2, maxTokensPerRound, providerId), ct);
                reduced.Add($"【第 {gi + 1} 组】\n{r.Text}");
            }
            current = reduced;
        }
        // 兜底：仍超预算（单段超大等极端情况）时逐段截断，必要时只保留前若干段。
        if (JoinedPartialsLength(current) > maxChars)
        {
            current = current.Select(p => p.Length > maxChars ? p[..maxChars] : p).ToList();
            if (JoinedPartialsLength(current) > maxChars)
            {
                var kept = new List<string>();
                var total = 0;
                foreach (var part in current)
                {
                    if (total + part.Length + 2 > maxChars) break;
                    kept.Add(part);
                    total += part.Length + 2;
                }
                current = kept.Count == 0 ? [current[0][..Math.Min(maxChars, current[0].Length)]] : kept;
            }
        }
        return current;
    }
}

/// <summary>解析大模型总结 Markdown 为结构（一句话总结 / 核心要点 / 分章概述）。</summary>
public sealed record ParsedAiSummary(string Abstract, IReadOnlyList<string> KeyPoints,
    IReadOnlyList<(string Heading, string Summary)> Sections);

public static class AiSummaryParser
{
    public static ParsedAiSummary Parse(string raw)
    {
        var abstractText = new StringBuilder();
        var keyPoints = new List<string>();
        var sections = new List<(string, string)>();
        var mode = 0; // 0 padding 1 abstract 2 keypoints 3 sections 4 conclusion
        var curHeading = "";
        var curBody = new StringBuilder();
        var conclusion = new StringBuilder();

        void FlushSection()
        {
            var body = curBody.ToString().Trim();
            if (curHeading.Length > 0 || body.Length > 0)
                sections.Add((curHeading.Length == 0 ? "概述" : curHeading, body));
            curHeading = "";
            curBody.Clear();
        }

        foreach (var rawLine in raw.Split('\n'))
        {
            var line = rawLine.Trim();
            if (line.Length == 0) continue;
            var lower = line.ToLowerInvariant();
            if (line.StartsWith("## ", StringComparison.Ordinal))
            {
                FlushSection();
                var h = line[3..].Trim();
                if (h.Contains("一句话") || lower.Contains("summary")) mode = 1;
                else if (h.Contains("要点") || h.Contains("核心") || lower.Contains("key point") || lower.Contains("highlight")) mode = 2;
                else if (h.Contains("分章") || h.Contains("章节") || h.Contains("概述") || lower.Contains("section") || lower.Contains("outline")) mode = 3;
                else if (h.Contains("结论") || h.Contains("建议") || lower.Contains("conclusion") || lower.Contains("recommend")) { mode = 4; conclusion.Clear(); }
                else { mode = 3; curHeading = h; }
                continue;
            }
            if (line.StartsWith("### ", StringComparison.Ordinal))
            {
                if (mode == 3) FlushSection();
                curHeading = line[4..].Trim();
                curBody.Clear();
                mode = 3;
                continue;
            }
            switch (mode)
            {
                case 1:
                    if (abstractText.Length > 0) abstractText.Append(' ');
                    abstractText.Append(line);
                    break;
                case 2:
                    var kp = line.StartsWith("- ") ? line[2..] : (line.StartsWith("* ") ? line[2..] : line);
                    if (kp.Trim().Length > 0) keyPoints.Add(kp.Trim());
                    break;
                case 3:
                    if (curBody.Length > 0) curBody.Append('\n');
                    curBody.Append(line);
                    break;
                case 4:
                    conclusion.AppendLine(line);
                    break;
                default:
                    if (abstractText.Length == 0) abstractText.Append(line);
                    else keyPoints.Add(line);
                    break;
            }
        }
        FlushSection();
        var concl = conclusion.ToString().Trim();
        if (concl.Length > 0) sections.Add(("结论 / 建议", concl));
        return new ParsedAiSummary(abstractText.ToString().Trim(), keyPoints, sections);
    }
}
