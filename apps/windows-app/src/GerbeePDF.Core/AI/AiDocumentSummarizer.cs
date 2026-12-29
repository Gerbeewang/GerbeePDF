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
        CancellationToken ct = default,
        IReadOnlyList<(int PageIndex, byte[] Jpeg)>? scanImages = null,
        Action? onVisionUnsupported = null,
        AiPdfAttachment? pdfAttachment = null,
        Action? onFileUploadUnsupported = null)
    {
        var targetEngine = preference == AiPreference.Api ? AiEngineKind.ExternalApi : AiEngineKind.LocalLlm;
        var normalized = (documentText ?? "").Trim();
        var usePdfDirect = preference == AiPreference.Api && pdfAttachment is not null;
        var useImages = preference == AiPreference.Api && scanImages is { Count: > 0 };
        var emptyFallback = new AiSummaryResult("", [], targetEngine);
        if (!usePdfDirect && normalized.Length == 0 && !useImages)
        {
            const string msg = "文档没有可用的文字内容";
            onError?.Invoke(msg);
            return new AiSummaryResult("", [], targetEngine, msg);
        }

        // 1) 在线 API 优先直接上传 PDF 原件让服务商模型阅读（无需本地 OCR）
        if (usePdfDirect && pdfAttachment is not null)
        {
            try
            {
                onProgress?.Invoke("正在上传 PDF 原件给在线 API 生成总结…");
                var r = await AiEngineRouter.GenerateAsync(
                    new AiGenerateRequest(AiLlmPrompts.System,
                        AiLlmPrompts.PdfDirectSummaryPrompt(title, pageCount),
                        0.2, 4096, providerId, PdfAttachment: pdfAttachment),
                    AiPreference.Api, providerId, onError, ct);
                return ParseModelSummary(r.Text, ToEngineKind(r.Engine), emptyFallback);
            }
            catch (AiFileUploadUnsupportedException fe)
            {
                onFileUploadUnsupported?.Invoke();
                if (normalized.Length == 0 && !useImages)
                    return new AiSummaryResult("", [], AiEngineKind.ExternalApi, fe.Message);
                onProgress?.Invoke("该 API 不支持直接上传 PDF 原件，已自动改为发送完整文档内容…");
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, "已取消");
            }
            catch (OperationCanceledException oce)
            {
                var msg = $"请求超时：{oce.Message}";
                onError?.Invoke(msg);
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, msg);
            }
            catch (Exception ex)
            {
                onError?.Invoke(ex.Message);
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, ex.Message);
            }
        }

        if (useImages)
        {
            try
            {
                const int batchSize = 6;
                var sortedImgs = scanImages!.OrderBy(x => x.PageIndex).ToList();
                if (normalized.Length > 0 && sortedImgs.Count <= batchSize)
                {
                    onProgress?.Invoke($"正在把文字与 {sortedImgs.Count} 页扫描图直传 API 生成总结…");
                    var labels = string.Join("、", sortedImgs.Select(x => $"第 {x.PageIndex + 1} 页"));
                    var prompt = AiLlmPrompts.SummaryPrompt(normalized + $"\n\n（另附以下扫描页图片，请直接阅读图片内容并合并入总结：{labels}）");
                    var r = await AiEngineRouter.GenerateAsync(
                        new AiGenerateRequest(AiLlmPrompts.System, prompt, 0.2, 4096, providerId, sortedImgs.Select(x => x.Jpeg).ToList()),
                        AiPreference.Api, providerId, onError, ct);
                    return ParseModelSummary(r.Text, ToEngineKind(r.Engine), emptyFallback);
                }

                var partials = new List<string>();
                if (normalized.Length > 0)
                {
                    var textChunks = AiLlmPrompts.SplitIntoChunks(normalized, 24000);
                    for (var i = 0; i < textChunks.Count; i++)
                    {
                        ct.ThrowIfCancellationRequested();
                        onProgress?.Invoke($"正在总结文本部分 {i + 1}/{textChunks.Count}…");
                        var r = await AiEngineRouter.GenerateAsync(
                            new AiGenerateRequest(AiLlmPrompts.System,
                                AiLlmPrompts.ChunkSummaryPrompt($"{title}（文本第 {i + 1} 部分）", textChunks[i]),
                                0.2, 1200, providerId),
                            AiPreference.Api, providerId, null, ct);
                        partials.Add($"【文本第 {i + 1} 部分】\n{r.Text}");
                    }
                }
                var batches = sortedImgs.Chunk(batchSize).ToList();
                for (var bi = 0; bi < batches.Count; bi++)
                {
                    ct.ThrowIfCancellationRequested();
                    var batch = batches[bi];
                    var labels = string.Join("、", batch.Select(x => $"第 {x.PageIndex + 1} 页"));
                    onProgress?.Invoke($"正在直传图片给 API 总结 {bi + 1}/{batches.Count}（{labels}）…");
                    var prompt = $"以下是文档《{title}》的扫描页图片（按顺序对应：{labels}）。请直接阅读图片中的全部文字与表格，提炼核心信息并保留关键数字、结论与页码标记【第 N 页】：";
                    var r = await AiEngineRouter.GenerateAsync(
                        new AiGenerateRequest(AiLlmPrompts.System, prompt, 0.2, 1600, providerId, batch.Select(x => x.Jpeg).ToList()),
                        AiPreference.Api, providerId, null, ct);
                    partials.Add($"【扫描页 {labels}】\n{r.Text}");
                }
                var reduced = await AiLlmPrompts.ReducePartialsAsync(
                    partials, 24000, 1200, providerId,
                    (req, token) => AiEngineRouter.GenerateAsync(req, AiPreference.Api, providerId, null, token),
                    onProgress, ct);
                onProgress?.Invoke("正在汇总全文…");
                var final = await AiEngineRouter.GenerateAsync(
                    new AiGenerateRequest(AiLlmPrompts.System,
                        AiLlmPrompts.FinalSummaryPrompt(title, pageCount, reduced, Math.Max(normalized.Length, sortedImgs.Count * 800)),
                        0.2, 4096, providerId),
                    AiPreference.Api, providerId, onError, ct);
                return ParseModelSummary(final.Text, ToEngineKind(final.Engine), emptyFallback);
            }
            catch (AiVisionUnsupportedException ve)
            {
                onVisionUnsupported?.Invoke();
                onError?.Invoke(ve.Message);
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, ve.Message);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, "已取消");
            }
            catch (OperationCanceledException oce)
            {
                var msg = $"请求超时：{oce.Message}";
                onError?.Invoke(msg);
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, msg);
            }
            catch (Exception ex)
            {
                onError?.Invoke(ex.Message);
                return new AiSummaryResult("", [], AiEngineKind.ExternalApi, ex.Message);
            }
        }

        var settings = AiLocalLlmService.Shared.CurrentSettings;
        var singleShotBudget = preference == AiPreference.Local
            ? Math.Max(2000, Math.Min(12000, settings.ContextLength * 2 - 3000))
            : 60000;
        var chunkBudget = preference == AiPreference.Local
            ? Math.Max(1500, Math.Min(4500, singleShotBudget / 3))
            : 30000;
        // 最终汇总输入预算（分段摘要拼接后的上限）。必须小于单次预算，否则长文档汇总会被模型拒绝。
        var finalAggregateBudget = preference == AiPreference.Local
            ? Math.Max(1000, singleShotBudget / 2)
            : Math.Max(8000, singleShotBudget / 2);
        var chunks = AiLlmPrompts.SplitIntoChunks(normalized, chunkBudget);
        AiEngineKind engine = targetEngine;
        try
        {
            if (normalized.Length <= singleShotBudget || chunks.Count == 1)
            {
                onProgress?.Invoke("正在生成总结…");
                var result = await AiEngineRouter.GenerateAsync(
                    new AiGenerateRequest(AiLlmPrompts.System, AiLlmPrompts.SummaryPrompt(normalized), 0.2,
                        preference == AiPreference.Api ? 4096 : 1800, providerId),
                    preference, providerId, onError, ct);
                engine = ToEngineKind(result.Engine);
                return ParseModelSummary(result.Text, engine, emptyFallback);
            }
            var partials = new List<string>();
            var failedChunks = new List<int>();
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
                            0.2, preference == AiPreference.Api ? 1200 : 900, providerId),
                        preference, providerId, null, ct);
                    partials.Add($"【第 {i + 1} 部分】\n{r.Text}");
                    engine = ToEngineKind(r.Engine);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (Exception ex)
                {
                    // 记录失败块后继续：单块失败不应让整篇总结只覆盖开头几段。
                    lastError = ex;
                    onError?.Invoke(ex.Message);
                    failedChunks.Add(i + 1);
                }
            }
            if (partials.Count == 0) throw lastError ?? new AiEngineException("模型返回了空内容");
            // 失败块过半时放弃：宁可不输出，也不把残缺内容伪装成「全文总结」。
            if (failedChunks.Count * 2 > chunks.Count)
            {
                throw new AiEngineException(
                    $"分块总结失败 {failedChunks.Count}/{chunks.Count} 块（第 {string.Join("、", failedChunks)} 部分），已放弃生成全文总结");
            }
            if (failedChunks.Count > 0)
            {
                onError?.Invoke($"注意：第 {string.Join("、", failedChunks)} 部分总结失败，以下总结未覆盖全文");
            }
            // 分段摘要总量可能远超上下文（长文档），先多轮压缩到预算内再汇总。
            var reduced = await AiLlmPrompts.ReducePartialsAsync(
                partials, finalAggregateBudget, 900, providerId,
                (req, token) => AiEngineRouter.GenerateAsync(req, preference, providerId, null, token),
                onProgress, ct);
            onProgress?.Invoke("正在汇总全文…");
            var final = await AiEngineRouter.GenerateAsync(
                new AiGenerateRequest(AiLlmPrompts.System,
                    AiLlmPrompts.FinalSummaryPrompt(title, pageCount, reduced, normalized.Length, failedChunks),
                    0.2, preference == AiPreference.Api ? 4096 : 2000, providerId),
                preference, providerId, onError, ct);
            engine = ToEngineKind(final.Engine);
            return ParseModelSummary(final.Text, engine, emptyFallback);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return new AiSummaryResult("", [], targetEngine, "已取消");
        }
        catch (OperationCanceledException oce)
        {
            var msg = $"请求超时：{oce.Message}";
            onError?.Invoke(msg);
            return new AiSummaryResult("", [], targetEngine, msg);
        }
        catch (Exception ex)
        {
            // 汇总阶段失败必须直接报错，绝不静默退回抽取式兜底。
            onError?.Invoke(ex.Message);
            return new AiSummaryResult("", [], targetEngine, ex.Message);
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
        CancellationToken ct = default,
        int totalPageCount = 0,
        IReadOnlyList<(int PageIndex, byte[] Jpeg)>? scanImages = null,
        Action? onVisionUnsupported = null,
        AiPdfAttachment? pdfAttachment = null,
        IReadOnlyList<AiChatMessage>? history = null,
        Action? onFileUploadUnsupported = null)
    {
        var targetEngine = preference == AiPreference.Api ? AiEngineKind.ExternalApi : AiEngineKind.LocalLlm;
        var q = (question ?? "").Trim();
        if (q.Length == 0) return new AiAnswerResult(question ?? "", "请输入问题或提示词。", [], false, targetEngine, IsError: true);
        var normalized = (documentText ?? "").Trim();
        var usePdfDirect = preference == AiPreference.Api && pdfAttachment is not null;
        var useImages = preference == AiPreference.Api && scanImages is { Count: > 0 };
        if (!usePdfDirect && normalized.Length == 0 && !useImages)
        {
            const string msg = "文档中没有可用的文字内容。";
            onError?.Invoke(msg);
            return new AiAnswerResult(q, msg, [], false, targetEngine, IsError: true);
        }

        // 1) 在线 API 优先直接上传 PDF 原件让服务商模型阅读并按用户提示词作答
        if (usePdfDirect && pdfAttachment is not null)
        {
            try
            {
                var result = await AiEngineRouter.GenerateAsync(
                    new AiGenerateRequest(AiLlmPrompts.PdfDirectQaSystemPrompt(), q,
                        0.2, 4096, providerId, PdfAttachment: pdfAttachment, History: history),
                    AiPreference.Api, providerId, onError, ct);
                var citations = ExtractPageCitations(result.Text, normalized, Math.Max(1, totalPageCount));
                return new AiAnswerResult(q, result.Text, citations, grounded, ToEngineKind(result.Engine), IsError: false);
            }
            catch (AiFileUploadUnsupportedException fe)
            {
                onFileUploadUnsupported?.Invoke();
                if (normalized.Length == 0 && !useImages)
                    return new AiAnswerResult(q, fe.Message, [], false, AiEngineKind.ExternalApi, IsError: true);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return new AiAnswerResult(q, "已取消", [], false, AiEngineKind.ExternalApi, IsError: true);
            }
            catch (OperationCanceledException oce)
            {
                var msg = $"请求超时：{oce.Message}";
                onError?.Invoke(msg);
                return new AiAnswerResult(q, msg, [], false, AiEngineKind.ExternalApi, IsError: true);
            }
            catch (Exception ex)
            {
                onError?.Invoke(ex.Message);
                return new AiAnswerResult(q, ex.Message, [], false, AiEngineKind.ExternalApi, IsError: true);
            }
        }

        var settings = AiLocalLlmService.Shared.CurrentSettings;
        var budget = preference == AiPreference.Local
            ? Math.Max(2000, Math.Min(10000, settings.ContextLength * 2 - 3500))
            : 80000;
        var imagesToSend = useImages ? scanImages!.OrderBy(x => x.PageIndex).Take(8).ToList() : [];
        string context;
        if (normalized.Length == 0)
        {
            var labels = string.Join("、", imagesToSend.Select(x => $"第 {x.PageIndex + 1} 页"));
            context = $"（本文档为扫描件，已直接附上以下页面图片，请直接查看图片内容作答并标注 [第N页]：{labels}）";
        }
        else if (normalized.Length <= budget)
        {
            context = normalized;
        }
        else
        {
            // 超长文档：按完整页优先保留最相关页，绝不退化成 180 字碎片
            var pages = ParsePageBlocks(normalized);
            var hits = PdfAIAssistantService.RetrieveTopChunks(pages, q, 20);
            var pickedPages = new List<int>();
            var seen = new HashSet<int>();
            foreach (var h in hits)
            {
                if (seen.Add(h.PageIndex)) pickedPages.Add(h.PageIndex);
            }
            for (var idx = 0; idx < pages.Count; idx++)
            {
                if (seen.Add(pages[idx].PageIndex)) pickedPages.Add(pages[idx].PageIndex);
            }
            var pageMap = pages.ToDictionary(p => p.PageIndex, p => p.Text);
            var sb = new StringBuilder();
            foreach (var pi in pickedPages)
            {
                if (!pageMap.TryGetValue(pi, out var body) || string.IsNullOrWhiteSpace(body)) continue;
                var piece = $"【第 {pi + 1} 页】\n{body}\n\n";
                if (sb.Length + piece.Length > budget) break;
                sb.Append(piece);
            }
            context = sb.Length == 0 ? normalized[..Math.Min(budget, normalized.Length)] : sb.ToString();
        }
        if (imagesToSend.Count > 0 && normalized.Length > 0)
        {
            var labels = string.Join("、", imagesToSend.Select(x => $"第 {x.PageIndex + 1} 页"));
            context += $"\n\n（另附以下扫描页图片，请直接阅读图片内容并标注 [第N页]：{labels}）";
        }
        try
        {
            var result = await AiEngineRouter.GenerateAsync(
                new AiGenerateRequest(AiLlmPrompts.QaSystemPrompt(), AiLlmPrompts.QaPrompt(q, context),
                    0.2, preference == AiPreference.Api ? 4096 : 1200, providerId,
                    imagesToSend.Select(x => x.Jpeg).ToList(), History: history),
                preference, providerId, onError, ct);
            var maxPages = Math.Max(totalPageCount, imagesToSend.Count > 0 ? imagesToSend.Max(x => x.PageIndex) + 1 : 0);
            var citations = ExtractPageCitations(result.Text, normalized, maxPages);
            return new AiAnswerResult(q, result.Text, citations, grounded, ToEngineKind(result.Engine), IsError: false);
        }
        catch (AiVisionUnsupportedException ve)
        {
            onVisionUnsupported?.Invoke();
            onError?.Invoke(ve.Message);
            return new AiAnswerResult(q, ve.Message, [], false, AiEngineKind.ExternalApi, IsError: true);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return new AiAnswerResult(q, "已取消", [], false, targetEngine, IsError: true);
        }
        catch (OperationCanceledException oce)
        {
            var msg = $"请求超时：{oce.Message}";
            onError?.Invoke(msg);
            return new AiAnswerResult(q, msg, [], false, targetEngine, IsError: true);
        }
        catch (Exception ex)
        {
            onError?.Invoke(ex.Message);
            return new AiAnswerResult(q, ex.Message, [], false, targetEngine, IsError: true);
        }
    }

    /// <summary>从大模型回答中提取页码引用：解析 [第N页] / [pN] / 第 N 页，丢弃越界页码并附上对应页片段。</summary>
    public static List<AiCitation> ExtractPageCitations(string answer, string documentText, int totalPageCount = 0)
    {
        var pages = ParsePageBlocks(documentText);
        var maxPage = Math.Max(totalPageCount, pages.Count == 0 ? 1 : pages.Max(p => p.PageIndex) + 1);
        var seen = new HashSet<int>();
        var citations = new List<AiCitation>();
        foreach (Match m in CitationRegex.Matches(answer))
        {
            int pageNum = 0;
            for (var g = 1; g <= 3; g++)
            {
                if (m.Groups[g].Success && int.TryParse(m.Groups[g].Value, out var n)) { pageNum = n; break; }
            }
            if (pageNum < 1 || pageNum > maxPage || !seen.Add(pageNum)) continue;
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
