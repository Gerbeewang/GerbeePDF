// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Text;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

/// <summary>整篇文档喂给真实大模型（本地 GGUF / 在线 API）的总结与问答：
/// 超长文档先分块总结再汇总；任何失败自动降级到抽取式兜底（与 macOS AIAssistantService 对齐）。</summary>
public static class AiDocumentSummarizer
{
    private static readonly Regex CitationRegex = new(@"\[第\s*(\d+)\s*页\]|\[p(\d+)\]|第\s*(\d+)\s*页", RegexOptions.Compiled);

    public static AiSummaryResult SummarizeLocal(IReadOnlyList<ExtractedPageText> pages) =>
        PdfAIAssistantService.SummarizeLocal(pages);

    /// <summary>把文档文本按「【第 N 页】」拆分回逐页数组（供抽取式兜底）。</summary>
    public static List<ExtractedPageText> ParsePageBlocks(string text)
    {
        var result = new List<ExtractedPageText>();
        if (!text.Contains("【第 ")) return [new ExtractedPageText(0, text)];
        var matches = Regex.Matches(text, @"【第\s*(\d+)\s*页】");
        if (matches.Count == 0) return [new ExtractedPageText(0, text)];
        for (var i = 0; i < matches.Count; i++)
        {
            var m = matches[i];
            if (!int.TryParse(m.Groups[1].Value, out var pageNum) || pageNum < 1) continue;
            var start = m.Index + m.Length;
            var end = i + 1 < matches.Count ? matches[i + 1].Index : text.Length;
            var body = text[start..end].Trim();
            result.Add(new ExtractedPageText(pageNum - 1, body));
        }
        return result.Count == 0 ? [new ExtractedPageText(0, text)] : result;
    }

    public static AiSummaryResult ParseModelSummary(string raw, AiEngineKind engine,
        AiSummaryResult fallback)
    {
        var text = raw.Trim();
        if (text.Length == 0) return fallback;
        var parsed = AiSummaryParser.Parse(text);
        if (parsed.Abstract.Length == 0 && parsed.KeyPoints.Count == 0 && parsed.Sections.Count == 0)
            return new AiSummaryResult(text, fallback.KeyPoints, engine);

        // 组装 Markdown：一句话总结 + 核心要点 + 分章概述（与 macOS markdown() 对齐）
        var sb = new StringBuilder();
        sb.AppendLine("# 文档总结");
        sb.AppendLine();
        if (parsed.Abstract.Length > 0)
        {
            sb.AppendLine("## 全文摘要");
            sb.AppendLine();
            sb.AppendLine(parsed.Abstract);
            sb.AppendLine();
        }
        if (parsed.KeyPoints.Count > 0)
        {
            sb.AppendLine("## 核心要点");
            sb.AppendLine();
            foreach (var kp in parsed.KeyPoints) sb.AppendLine($"- {kp}");
            sb.AppendLine();
        }
        if (parsed.Sections.Count > 0)
        {
            sb.AppendLine("## 分章概述");
            sb.AppendLine();
            foreach (var (h, body) in parsed.Sections)
            {
                sb.AppendLine($"### {h}");
                sb.AppendLine();
                sb.AppendLine(body);
                sb.AppendLine();
            }
        }
        sb.AppendLine();
        sb.AppendLine($"<!-- 引擎：{AiEngineRouter.EngineDisplayName(AiDocumentSummarizer.ToEngineKindWin(engine))} -->");
        return new AiSummaryResult(sb.ToString().TrimEnd(), parsed.KeyPoints.ToList(), engine);
    }

    public static async Task<AiSummaryResult> SummarizeDocumentAsync(
        string documentText,
        string title,
        int pageCount,
        AiPreference preference,
        Guid? providerId = null,
        Action<string>? onError = null,
        Action<string>? onProgress = null,
        CancellationToken ct = default)
    {
        var normalized = documentText.Trim();
        var pagesForFallback = ParsePageBlocks(normalized);
        var baseline = PdfAIAssistantService.SummarizeLocal(pagesForFallback);
        if (normalized.Length == 0)
        {
            onError?.Invoke("文档没有可用的文字内容");
            return baseline;
        }

        var settings = AiLocalLlmService.Shared.CurrentSettings;
        var singleShotBudget = preference == AiPreference.Local
            ? Math.Max(2000, Math.Min(12000, settings.ContextLength * 2 - 3000))
            : 14000;
        var chunkBudget = preference == AiPreference.Local
            ? Math.Max(1500, Math.Min(4500, singleShotBudget / 3))
            : singleShotBudget * 2;
        var chunks = AiLlmPrompts.SplitIntoChunks(normalized, chunkBudget);
        AiEngineKind engine = AiEngineKind.Extractive;
        try
        {
            if (normalized.Length <= singleShotBudget || chunks.Count == 1)
            {
                onProgress?.Invoke("正在生成总结…");
                var result = await AiEngineRouter.GenerateAsync(
                    new AiGenerateRequest(AiLlmPrompts.System, AiLlmPrompts.SummaryPrompt(normalized), 0.2, 1800, providerId),
                    preference, providerId, onError, ct);
                engine = ToEngineKind(result.Engine);
                return ParseModelSummary(result.Text, engine, baseline);
            }
            var partials = new List<string>();
            Exception? lastError = null;
            for (var i = 0; i < chunks.Count; i++)
            {
                ct.ThrowIfCancellationRequested();
                onProgress?.Invoke($"正在分块总结 {i + 1}/{chunks.Count}…");
                try
                {
                    var r = await AiEngineRouter.GenerateAsync(
                        new AiGenerateRequest(AiLlmPrompts.System,
                            AiLlmPrompts.ChunkSummaryPrompt($"{title}（第 {i + 1} 部分）", chunks[i]),
                            0.2, 900, providerId),
                        preference, providerId, null, ct);
                    partials.Add($"【第 {i + 1} 部分】\n{r.Text}");
                    engine = ToEngineKind(r.Engine);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex)
                {
                    lastError = ex;
                    onError?.Invoke(ex.Message);
                    break;
                }
            }
            if (partials.Count == 0) throw lastError ?? new AiEngineException("模型返回了空内容");
            onProgress?.Invoke("正在汇总全文…");
            var final = await AiEngineRouter.GenerateAsync(
                new AiGenerateRequest(AiLlmPrompts.System,
                    AiLlmPrompts.FinalSummaryPrompt(title, pageCount, partials, normalized.Length),
                    0.2, 2000, providerId),
                preference, providerId, onError, ct);
            engine = ToEngineKind(final.Engine);
            return ParseModelSummary(final.Text, engine, baseline);
        }
        catch (OperationCanceledException)
        {
            return baseline;
        }
        catch (Exception ex)
        {
            if (engine == AiEngineKind.Extractive) onError?.Invoke(ex.Message);
            return baseline;
        }
    }

    public static async Task<AiAnswerResult> AnswerDocumentAsync(
        string question,
        string documentText,
        string title,
        AiPreference preference,
        Guid? providerId = null,
        bool grounded = true,
        Action<string>? onError = null,
        CancellationToken ct = default)
    {
        var q = question.Trim();
        if (q.Length == 0) return new AiAnswerResult(question, "请输入问题。", [], false, AiEngineKind.Extractive);
        var normalized = documentText.Trim();
        if (normalized.Length == 0)
            return new AiAnswerResult(question, "文档中没有可用的文字内容。", [], false, AiEngineKind.Extractive);

        var settings = AiLocalLlmService.Shared.CurrentSettings;
        var budget = preference == AiPreference.Local
            ? Math.Max(2000, Math.Min(10000, settings.ContextLength * 2 - 3500))
            : 12000;
        string context;
        if (normalized.Length <= budget)
        {
            context = normalized;
        }
        else
        {
            // 超长文档：用本地检索挑出最相关的片段（按页），再截断到预算
            var pages = ParsePageBlocks(normalized);
            var hits = PdfAIAssistantService.RetrieveTopChunks(pages, q, 10);
            var sb = new StringBuilder();
            foreach (var h in hits)
            {
                var piece = $"【第 {h.PageIndex + 1} 页】{h.Snippet}\n";
                if (sb.Length + piece.Length > budget) break;
                sb.Append(piece);
            }
            context = sb.Length == 0 ? normalized[..Math.Min(budget, normalized.Length)] : sb.ToString();
        }
        try
        {
            var result = await AiEngineRouter.GenerateAsync(
                new AiGenerateRequest(AiLlmPrompts.QaSystemPrompt(), AiLlmPrompts.QaPrompt(q, context), 0.2, 1200, providerId),
                preference, providerId, onError, ct);
            var citations = ExtractPageCitations(result.Text, normalized);
            return new AiAnswerResult(q, result.Text, citations, grounded, ToEngineKind(result.Engine));
        }
        catch (OperationCanceledException)
        {
            return new AiAnswerResult(q, "已取消", [], false, AiEngineKind.Extractive);
        }
        catch (Exception ex)
        {
            onError?.Invoke(ex.Message);
            var pages = ParsePageBlocks(normalized);
            return PdfAIAssistantService.AnswerLocal(pages, q, 4);
        }
    }

    /// <summary>从大模型回答中提取页码引用：解析 [第N页] / [pN] / 第 N 页，并附上对应页片段。</summary>
    public static List<AiCitation> ExtractPageCitations(string answer, string documentText)
    {
        var pages = ParsePageBlocks(documentText);
        var seen = new HashSet<int>();
        var citations = new List<AiCitation>();
        foreach (Match m in CitationRegex.Matches(answer))
        {
            int pageNum = 0;
            for (var g = 1; g <= 3; g++)
            {
                if (m.Groups[g].Success && int.TryParse(m.Groups[g].Value, out var n)) { pageNum = n; break; }
            }
            if (pageNum < 1 || !seen.Add(pageNum)) continue;
            var pageText = pages.FirstOrDefault(p => p.PageIndex == pageNum - 1)?.Text ?? "";
            var snippet = pageText.Trim();
            if (snippet.Length == 0 && pages.Count == 1) snippet = pages[0].Text.Trim();
            if (snippet.Length > 160) snippet = snippet[..160];
            citations.Add(new AiCitation(pageNum - 1, snippet.Length == 0 ? $"第 {pageNum} 页" : snippet));
            if (citations.Count >= 5) break;
        }
        return citations;
    }

    public static AiEngineKind ToEngineKind(AiEngineKindWin e) => e switch
    {
        AiEngineKindWin.LocalLlm => AiEngineKind.LocalLlm,
        AiEngineKindWin.ExternalApi => AiEngineKind.ExternalApi,
        _ => AiEngineKind.Extractive
    };

    public static AiEngineKindWin ToEngineKindWin(AiEngineKind e) => e switch
    {
        AiEngineKind.LocalLlm => AiEngineKindWin.LocalLlm,
        AiEngineKind.ExternalApi => AiEngineKindWin.ExternalApi,
        _ => AiEngineKindWin.Extractive
    };
}
