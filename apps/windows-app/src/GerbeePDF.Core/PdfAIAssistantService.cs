// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

public enum AiEngineKind
{
    Extractive,
    ExternalApi,
    LocalLlm
}

public sealed record AiCitation(int PageIndex, string Snippet);

public sealed record AiAnswerResult(
    string Question,
    string Answer,
    List<AiCitation> Citations,
    bool Grounded,
    AiEngineKind Engine,
    bool IsError = false);

public sealed record AiSummaryResult(
    string SummaryMarkdown,
    List<string> KeyPoints,
    AiEngineKind Engine,
    string? ErrorMessage = null);

public sealed class ExternalAiConfig
{
    public bool Enabled { get; set; }
    public bool UploadConsentGranted { get; set; }
    public string BaseUrl { get; set; } = "https://api.openai.com/v1";
    public string Model { get; set; } = "gpt-4o-mini";
    public string EncryptedApiKey { get; set; } = "";
}

/// <summary>
/// AI 助手服务（#13）：本地优先检索增强（带页码引用、文档外拒答）、长文档摘要、智能目录转无损书签；
/// 外部 OpenAI 兼容 API 默认关闭，需用户明确勾选同意，Key 使用本地 AES-GCM 加密存储（不落明文）。
/// </summary>
public static class PdfAIAssistantService
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(45) };
    private static readonly Regex TokenSplitRegex = new(@"[\s,.;:!?()（）\[\]{}，。；：！？、“”‘’/\\]+", RegexOptions.Compiled);

    public static string ConfigPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "ai-config.json");

    private static string KeyPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "ai-key.bin");

    private static readonly object KeyLock = new();

    /// <summary>
    /// 读取或创建 AES 主密钥。
    /// 主密钥用 Windows DPAPI（CurrentUser）再包一层：仅当前登录用户可解密，
    /// 避免「密钥与密文同目录明文共存」导致加密形同虚设。
    /// 兼容旧版明文 32 字节密钥（就地迁移为 DPAPI 保护）。
    /// </summary>
    private static byte[] LoadOrCreateLocalKey()
    {
        lock (KeyLock)
        {
            var dir = Path.GetDirectoryName(KeyPath)!;
            Directory.CreateDirectory(dir);
            if (File.Exists(KeyPath))
            {
                var raw = File.ReadAllBytes(KeyPath);
                if (raw.Length > 0)
                {
                    try
                    {
                        var unprot = ProtectedData.Unprotect(raw, null, DataProtectionScope.CurrentUser);
                        if (unprot.Length == 32) return unprot;
                    }
                    catch
                    {
                        // 旧版明文密钥：就地迁移为 DPAPI 保护
                        if (raw.Length == 32)
                        {
                            SaveLocalKey(raw);
                            return raw;
                        }
                    }
                }
            }
            var key = RandomNumberGenerator.GetBytes(32);
            SaveLocalKey(key);
            return key;
        }
    }

    /// <summary>原子写入 DPAPI 保护后的主密钥（先写临时文件再替换，避免中途崩溃截断）。</summary>
    private static void SaveLocalKey(byte[] key)
    {
        var protectedKey = ProtectedData.Protect(key, null, DataProtectionScope.CurrentUser);
        var tmp = KeyPath + ".tmp";
        File.WriteAllBytes(tmp, protectedKey);
        File.Move(tmp, KeyPath, overwrite: true);
    }

    public static string EncryptSecret(string plain)
    {
        if (string.IsNullOrEmpty(plain)) return "";
        var key = LoadOrCreateLocalKey();
        var nonce = RandomNumberGenerator.GetBytes(12);
        var pt = Encoding.UTF8.GetBytes(plain);
        var ct = new byte[pt.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, pt, ct, tag);
        return Convert.ToBase64String(nonce.Concat(tag).Concat(ct).ToArray());
    }

    public static string DecryptSecret(string encoded)
    {
        if (string.IsNullOrEmpty(encoded)) return "";
        try
        {
            var all = Convert.FromBase64String(encoded);
            if (all.Length < 28) return "";
            var key = LoadOrCreateLocalKey();
            var nonce = all[..12];
            var tag = all[12..28];
            var ct = all[28..];
            var pt = new byte[ct.Length];
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(nonce, ct, tag, pt);
            return Encoding.UTF8.GetString(pt);
        }
        catch { return ""; }
    }

    public static ExternalAiConfig LoadConfig()
    {
        if (!File.Exists(ConfigPath)) return new ExternalAiConfig();
        try
        {
            return JsonSerializer.Deserialize<ExternalAiConfig>(File.ReadAllText(ConfigPath, Encoding.UTF8)) ?? new ExternalAiConfig();
        }
        catch { return new ExternalAiConfig(); }
    }

    public static void SaveConfig(ExternalAiConfig cfg)
    {
        var dir = Path.GetDirectoryName(ConfigPath)!;
        Directory.CreateDirectory(dir);
        File.WriteAllText(ConfigPath, JsonSerializer.Serialize(cfg, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
    }

    private static List<string> Tokenize(string text)
    {
        var tokens = new List<string>();
        foreach (var raw in TokenSplitRegex.Split(text.ToLowerInvariant()))
        {
            var t = raw.Trim();
            if (t.Length == 0) continue;
            tokens.Add(t);
            // 为中文连续文本补充 2-gram
            if (t.Any(c => c >= 0x4E00 && c <= 0x9FFF) && t.Length >= 2)
            {
                for (var i = 0; i < t.Length - 1; i++)
                    tokens.Add(t.Substring(i, 2));
            }
        }
        return tokens;
    }

    public static List<AiCitation> RetrieveTopChunks(IReadOnlyList<ExtractedPageText> pages, string question, int topK = 4)
    {
        var qTokens = Tokenize(question).ToHashSet(StringComparer.Ordinal);
        if (qTokens.Count == 0) return [];

        var scored = new List<(double Score, AiCitation Citation)>();
        foreach (var p in pages)
        {
            var segments = p.Text.Split(['\r', '\n', '。', '！', '？'], StringSplitOptions.RemoveEmptyEntries)
                .Select(s => s.Trim())
                .Where(s => s.Length >= 4)
                .ToList();

            foreach (var seg in segments)
            {
                var st = Tokenize(seg);
                var hits = st.Count(t => qTokens.Contains(t));
                if (hits == 0) continue;
                var score = hits / Math.Sqrt(Math.Max(1, st.Count));
                if (seg.Contains(question.Trim(), StringComparison.OrdinalIgnoreCase)) score += 3.0;
                scored.Add((score, new AiCitation(p.PageIndex, seg.Length > 180 ? seg[..180] : seg)));
            }
        }

        return scored.OrderByDescending(x => x.Score).Take(topK).Select(x => x.Citation).ToList();
    }

    public static AiAnswerResult AnswerLocal(IReadOnlyList<ExtractedPageText> pages, string question, int topK = 4)
    {
        var citations = RetrieveTopChunks(pages, question, topK);
        if (citations.Count == 0)
        {
            return new AiAnswerResult(question, "文档中未找到与该问题直接相关的依据。", [], false, AiEngineKind.Extractive);
        }
        var best = citations[0].Snippet;
        return new AiAnswerResult(question, best, citations, true, AiEngineKind.Extractive);
    }

    public static async Task<AiAnswerResult> AnswerAsync(
        IReadOnlyList<ExtractedPageText> pages,
        string question,
        ExternalAiConfig? cfg = null,
        Action<string>? onError = null,
        CancellationToken ct = default)
    {
        var local = AnswerLocal(pages, question, 4);
        cfg ??= LoadConfig();
        if (!cfg.Enabled || !cfg.UploadConsentGranted || !local.Grounded) return local;
        var apiKey = DecryptSecret(cfg.EncryptedApiKey);
        if (string.IsNullOrWhiteSpace(apiKey)) return local;

        try
        {
            var context = string.Join("\n\n", local.Citations.Select((c, i) => $"[页{c.PageIndex + 1}] {c.Snippet}"));
            var reply = await CallOpenAiCompatibleAsync(cfg, apiKey,
                "你是严格基于所提供 PDF 片段回答问题的助手。只依据片段回答并标注页码；片段没有依据时回答「文档中未提及」。",
                $"片段：\n{context}\n\n问题：{question}", ct);
            if (!string.IsNullOrWhiteSpace(reply))
                return new AiAnswerResult(question, reply.Trim(), local.Citations, true, AiEngineKind.ExternalApi);
        }
        catch (Exception ex)
        {
            onError?.Invoke($"外部 API 调用失败，已回退本地回答：{ex.Message}");
        }
        return local;
    }

    public static AiSummaryResult SummarizeLocal(IReadOnlyList<ExtractedPageText> pages, int maxPoints = 6)
    {
        var allSents = pages
            .SelectMany(p => p.Text.Split(['\r', '\n', '。', '！', '？'], StringSplitOptions.RemoveEmptyEntries)
                .Select(s => (Page: p.PageIndex, Text: s.Trim())))
            .Where(s => s.Text.Length is >= 10 and <= 200)
            .ToList();

        var keyPoints = allSents.Take(maxPoints).Select(s => $"[第 {s.Page + 1} 页] {s.Text}").ToList();
        var sb = new StringBuilder();
        sb.AppendLine("# 文档摘要");
        sb.AppendLine();
        if (keyPoints.Count == 0)
        {
            sb.AppendLine("（文档未提取到足够的正文文本，建议对扫描件开启 OCR 后重试。）");
        }
        else
        {
            foreach (var kp in keyPoints) sb.AppendLine($"- {kp}");
        }
        return new AiSummaryResult(sb.ToString(), keyPoints, AiEngineKind.Extractive);
    }

    public static async Task<AiSummaryResult> SummarizeAsync(
        IReadOnlyList<ExtractedPageText> pages,
        ExternalAiConfig? cfg = null,
        Action<string>? onError = null,
        CancellationToken ct = default)
    {
        var local = SummarizeLocal(pages);
        cfg ??= LoadConfig();
        if (!cfg.Enabled || !cfg.UploadConsentGranted) return local;
        var apiKey = DecryptSecret(cfg.EncryptedApiKey);
        if (string.IsNullOrWhiteSpace(apiKey)) return local;

        try
        {
            var sample = string.Join("\n", pages.Take(10).Select(p => $"[页{p.PageIndex + 1}] {p.Text}"));
            if (sample.Length > 12000) sample = sample[..12000];
            var reply = await CallOpenAiCompatibleAsync(cfg, apiKey,
                "请用简洁中文总结以下文档的核心内容与要点（Markdown 列表）。",
                sample, ct);
            if (!string.IsNullOrWhiteSpace(reply))
                return new AiSummaryResult(reply.Trim(), local.KeyPoints, AiEngineKind.ExternalApi);
        }
        catch (Exception ex)
        {
            onError?.Invoke($"外部 API 总结失败，已回退本地摘要：{ex.Message}");
        }
        return local;
    }

    public static async Task<(bool Ok, string Message)> TestConnectionAsync(ExternalAiConfig cfg, string apiKey, CancellationToken ct = default)
    {
        try
        {
            var res = await CallOpenAiCompatibleAsync(cfg, apiKey, "Reply OK.", "Ping", ct);
            return (true, string.IsNullOrWhiteSpace(res) ? "连接成功" : $"连接成功：{res.Trim()}");
        }
        catch (Exception ex)
        {
            return (false, $"连接失败：{ex.Message}");
        }
    }

    private static async Task<string?> CallOpenAiCompatibleAsync(ExternalAiConfig cfg, string apiKey, string systemPrompt, string userPrompt, CancellationToken ct)
    {
        var endpoint = cfg.BaseUrl.TrimEnd('/') + "/chat/completions";
        var payload = new
        {
            model = cfg.Model,
            temperature = 0.2,
            messages = new[]
            {
                new { role = "system", content = systemPrompt },
                new { role = "user", content = userPrompt }
            }
        };
        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        using var resp = await Http.SendAsync(req, ct);
        var body = await resp.Content.ReadAsStringAsync(ct);
        if (!resp.IsSuccessStatusCode)
            throw new HttpRequestException($"HTTP {(int)resp.StatusCode}: {(body.Length > 200 ? body[..200] : body)}");
        using var doc = JsonDocument.Parse(body);
        if (doc.RootElement.TryGetProperty("choices", out var choices) && choices.GetArrayLength() > 0)
        {
            return choices[0].GetProperty("message").GetProperty("content").GetString();
        }
        return null;
    }
}
