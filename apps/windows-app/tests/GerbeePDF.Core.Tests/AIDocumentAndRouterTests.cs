// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Net;
using System.Text;
using System.Text.Json;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>AI 文档文本提取（文本层/OCR 回调）与引擎路由（偏好顺序/上传门禁/本地 HTTP mock API）测试。</summary>
public sealed class AIDocumentAndRouterTests : IDisposable
{
    private readonly string _dir;
    public AIDocumentAndRouterTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), $"gerbee-aiwin2-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_dir);
    }
    public void Dispose() { try { Directory.Delete(_dir, recursive: true); } catch { } }

    /// <summary>
    /// 回归：长文档分块汇总的最终聚合输入必须受上下文预算约束。
    /// 修复前约 3 万字以上文档的 partials 拼接会远超 n_ctx，llama-server 直接拒绝请求，
    /// 导致本地大模型总结必然失败并静默退回抽取式。与 macOS 端 AIAssistantConfigTests 对齐。
    /// </summary>
    [Fact]
    public async Task LongDocumentPartialsAreReducedWithinBudget()
    {
        var perChunk = string.Concat(Enumerable.Repeat("分块摘要正文内容。", 180));
        var partials = Enumerable.Range(0, 60).Select(i => $"【第 {i + 1} 部分】\n{perChunk}").ToList();
        const int budget = 6000; // ctx 8192 时的最终汇总预算（singleShotBudget / 2）
        Assert.True(AiLlmPrompts.JoinedPartialsLength(partials) > budget, "前置条件：原始拼接必须超出预算");

        var maxRequest = 0;
        var reduced = await AiLlmPrompts.ReducePartialsAsync(
            partials, budget, 900, null,
            (req, _) =>
            {
                maxRequest = Math.Max(maxRequest, req.User.Length);
                return Task.FromResult(new AiGenerateResult(string.Concat(Enumerable.Repeat("压缩摘要。", 40)), AiEngineKindWin.LocalLlm));
            },
            null, CancellationToken.None);

        Assert.True(AiLlmPrompts.JoinedPartialsLength(reduced) <= budget,
            $"压缩后必须落在预算内，否则最终汇总会被模型拒绝；实际 {AiLlmPrompts.JoinedPartialsLength(reduced)} > {budget}");
        Assert.True(reduced.Count < partials.Count, "应确实发生了多轮压缩");
        Assert.True(maxRequest <= budget + 512, $"任何一轮压缩请求的输入都不得明显超出预算；实际最大 {maxRequest}");
    }

    /// <summary>回归：单段本身超预算时必须截断而不是整段提交（否则请求必然被拒）。</summary>
    [Fact]
    public async Task OversizedSinglePartialIsTruncated()
    {
        var huge = string.Concat(Enumerable.Repeat("超长单段摘要内容。", 2000));
        var reduced = await AiLlmPrompts.ReducePartialsAsync(
            [huge], 3000, 900, null,
            (_, _) => throw new InvalidOperationException("单段超预算时不应再调用模型（应直接截断）"),
            null, CancellationToken.None);
        Assert.Single(reduced);
        Assert.True(reduced[0].Length <= 3000, "超长单段必须截断到预算内");
    }

    /// <summary>分组工具：每组不超过预算，且不丢段。</summary>
    [Fact]
    public void GroupPartialsRespectsBudgetAndKeepsAll()
    {
        var partials = Enumerable.Range(0, 10)
            .Select(i => $"第{i}段" + string.Concat(Enumerable.Repeat("内容", 100)))
            .ToList();
        var groups = AiLlmPrompts.GroupPartials(partials, 500);
        Assert.True(groups.Count > 1);
        Assert.Equal(partials.Count, groups.Sum(g => g.Count));
        foreach (var group in groups.Take(groups.Count - 1))
        {
            Assert.True(AiLlmPrompts.JoinedPartialsLength(group) <= 500, "非末组不得超过预算");
        }
    }

    private string MakeTextPdf(string name, string text)
    {
        var md = Path.Combine(_dir, name + ".md");
        File.WriteAllText(md, text, Encoding.UTF8);
        var pdf = Path.Combine(_dir, name + ".pdf");
        PdfExtrasService.ImportToPdf(md, pdf, new ImportDocumentOptions(FontSize: 16));
        return pdf;
    }

    [Fact]
    public void DocumentTextExtractor_TextLayerAndOcrFallback()
    {
        var pdf = MakeTextPdf("doc", "# 年度报告 2026\n2026 年全年营收为 1234 万元。\n净利润 300 万元。");
        var extracted = AiDocumentTextExtractor.Extract(pdf);
        Assert.False(extracted.UsedOcr);
        Assert.Contains("1234", extracted.FullText);
        Assert.Contains("【第 1 页】", extracted.FullText);
        Assert.Empty(extracted.EmptyPages);

        // 模拟扫描页：文本层为空，OCR 回调返回内容
        var emptyPdf = Path.Combine(_dir, "scan.pdf");
        PdfEngineFacade.CreateBlankPdf(emptyPdf, 1, "Scan");
        var withOcr = AiDocumentTextExtractor.Extract(emptyPdf, ocrPageProvider: idx => idx == 0 ? "SCANNED REPORT 2026" : null);
        Assert.True(withOcr.UsedOcr);
        Assert.Contains(0, withOcr.OcrPages);
        Assert.Contains("SCANNED REPORT 2026", withOcr.FullText);

        var noOcr = AiDocumentTextExtractor.Extract(emptyPdf, ocrPageProvider: null);
        Assert.False(noOcr.UsedOcr);
        Assert.Contains(0, noOcr.EmptyPages);
        Assert.True(AiDocumentTextExtractor.NeedsOcr(""));
        Assert.False(AiDocumentTextExtractor.NeedsOcr("This is a normal page with enough text characters."));
    }

    [Fact]
    public void Router_ExtractiveNeverSelectsEngine_AndApiNeedsConfirmation()
    {
        // 本地模型未安装且未确认上传：任意偏好解析结果都为空
        var orderLocal = AiEngineRouter.ResolutionOrder(AiPreference.Local);
        if (AiLocalModelRegistry.Shared.SelectedModel is null) Assert.Empty(orderLocal);
        var store = AiProviderStore.Shared;
        if (!store.UploadConfirmed)
        {
            var orderApi = AiEngineRouter.ResolutionOrder(AiPreference.Api);
            Assert.DoesNotContain(AiEngineKindWin.ExternalApi, orderApi);
        }
    }

    [Fact]
    public async Task Router_ExternalApiEndToEndWithMockServer()
    {
        // 起一个本地 HttpListener 模拟 OpenAI 兼容接口
        var port = GetFreePort();
        using var listener = new HttpListener();
        listener.Prefixes.Add($"http://127.0.0.1:{port}/");
        listener.Start();
        var serverTask = Task.Run(async () =>
        {
            for (var i = 0; i < 2; i++)
            {
                var ctx = await listener.GetContextAsync();
                var body = new StreamReader(ctx.Request.InputStream, Encoding.UTF8).ReadToEnd();
                string reply;
                if (ctx.Request.Url!.AbsolutePath.EndsWith("/models"))
                    reply = "{\"data\":[{\"id\":\"mock-model\"}]}";
                else
                {
                    using var doc = JsonDocument.Parse(body);
                    var msgs = doc.RootElement.GetProperty("messages");
                    var sys = msgs[0].GetProperty("content").GetString() ?? "";
                    var usr = msgs[msgs.GetArrayLength() - 1].GetProperty("content").GetString() ?? "";
                    var content = $"MOCK_REPLY[{sys[..Math.Min(8, sys.Length)]}] {usr}";
                    reply = JsonSerializer.Serialize(new { choices = new[] { new { message = new { role = "assistant", content } } } });
                }
                var bytes = Encoding.UTF8.GetBytes(reply);
                ctx.Response.ContentType = "application/json";
                ctx.Response.ContentLength64 = bytes.Length;
                await ctx.Response.OutputStream.WriteAsync(bytes);
                ctx.Response.Close();
            }
        });

        var provider = new AiApiProvider { Name = "Mock", BaseUrl = $"http://127.0.0.1:{port}/v1", ModelId = "mock-model" };
        var direct = await AiEngineRouter.CallOpenAiCompatibleAsync(provider, "sk-mock", "你是测试助手", "测试内容");
        Assert.StartsWith("MOCK_REPLY", direct);
        Assert.Contains("测试内容", direct);
        var models = await AiEngineRouter.ListModelsAsync(provider, "sk-mock");
        Assert.Equal(["mock-model"], models);
        await serverTask;
    }

    [Fact]
    public void ReasoningModelAndVisionUnsupportedDetection()
    {
        Assert.True(AiEngineRouter.IsReasoningModel("o4-mini"));
        Assert.True(AiEngineRouter.IsReasoningModel("openai/o3-mini"));
        Assert.False(AiEngineRouter.IsReasoningModel("gpt-4o-mini"));
        Assert.True(AiEngineRouter.LooksLikeVisionUnsupported(400, "This model does not support image input"));
        Assert.False(AiEngineRouter.LooksLikeVisionUnsupported(401, "Invalid API key"));
    }

    [Fact]
    public void RenamePresets_DefaultInvoiceTemplateAndCopyMode()
    {
        Assert.True(PdfContentFieldExtractor.Presets.Count >= 9);
        var invoice = PdfContentFieldExtractor.GetPreset("invoice");
        Assert.Equal("{发票类型}-{发票号码}-{销售方}-{价税合计}元", invoice.DefaultTemplate);
        var parsed = PdfContentFieldExtractor.NormalizeFields(
            PdfContentFieldExtractor.ParseAiJsonFields("```json\n{\"发票类型\":\"增值税专用发票\",\"发票号码\":\"46566\",\"销售方\":\"测试科技有限公司\",\"价税合计\":\"¥19999元\"}\n```"),
            "invoice");
        var rendered = PdfContentFieldExtractor.RenderTemplate(invoice.DefaultTemplate, parsed, 1, "raw");
        Assert.Equal("专票-46566-测试科技有限公司-19999元", rendered);

        var src = Path.Combine(_dir, "orig-rename.pdf");
        PdfEngineFacade.CreateBlankPdf(src, 1, "Test");
        var outDir = Path.Combine(_dir, "已重命名");
        var item = new RenamePreviewItem(src, "orig-rename.pdf", rendered + ".pdf", Path.Combine(outDir, rendered + ".pdf"), true, false, "test", 0.9);
        var res = PdfRenameEngine.Apply([item], copyMode: true, outputDirectory: outDir);
        Assert.Equal(1, res.RenamedCount);
        Assert.True(File.Exists(src));
        Assert.True(File.Exists(Path.Combine(outDir, rendered + ".pdf")));
    }

    [Fact]
    public void UpdateSha256Parser_MatchesExpectedAsset()
    {
        var sums = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  GerbeePDF-Windows-x64-Setup.exe\n" +
                   "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *GerbeePDF-Windows-x64-Portable.zip\n";
        Assert.Equal("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            UpdateCheckerService.ParseExpectedSha256(sums, "GerbeePDF-Windows-x64-Setup.exe"));
        Assert.Equal("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            UpdateCheckerService.ParseExpectedSha256(sums, "GerbeePDF-Windows-x64-Portable.zip"));
        Assert.Null(UpdateCheckerService.ParseExpectedSha256(sums, "other.dmg"));
    }

    [Fact]
    public void ProviderStore_PerProviderConfirmationAndEndpointChangeClearsKey()
    {
        var path = Path.Combine(_dir, "providers-r7.json");
        var store = new AiProviderStore(path, migrateLegacy: false);
        var p1 = new AiApiProvider { Name = "OpenAI", BaseUrl = "https://api.openai.com/v1", ModelId = "gpt-4o-mini" };
        var p2 = new AiApiProvider { Name = "DeepSeek", BaseUrl = "https://api.deepseek.com/v1", ModelId = "deepseek-chat" };
        store.UpsertProvider(p1, "sk-old-1");
        store.UpsertProvider(p2, "sk-old-2");
        Assert.False(store.IsUploadConfirmed(p1.Id));
        store.ConfirmUpload(p1.Id);
        Assert.True(store.IsUploadConfirmed(p1.Id));
        Assert.False(store.IsUploadConfirmed(p2.Id));

        // 变更服务地址且不填新 Key：必须清除旧 Key 与确认状态
        p1.BaseUrl = "https://evil.example.com/v1";
        store.UpsertProvider(p1, "");
        Assert.Equal("", store.GetApiKey(p1.Id));
        Assert.False(store.IsUploadConfirmed(p1.Id));
    }

    [Fact]
    public void Citations_DropOutOfRangePages()
    {
        var doc = "【第 1 页】\n第一页内容\n\n【第 2 页】\n第二页内容";
        var cites = AiDocumentSummarizer.ExtractPageCitations("详见 [第1页] 与 [第99页]。", doc, totalPageCount: 2);
        Assert.Single(cites);
        Assert.Equal(0, cites[0].PageIndex);
    }

    [Fact]
    public async Task DirectPdfUpload_And_NoExtractiveFallbackOnApiFailure()
    {
        // 1) 错误识别与内容块解析
        Assert.True(AiEngineRouter.LooksLikeFileUnsupported(400, "{\"error\":{\"message\":\"unknown variant `file`, expected `text`\"}}"));
        Assert.True(AiEngineRouter.LooksLikeFileUnsupported(422, "messages[1].content must be a string"));
        Assert.False(AiEngineRouter.LooksLikeFileUnsupported(401, "Invalid API key"));
        Assert.False(AiEngineRouter.LooksLikeFileUnsupported(429, "Rate limit exceeded for file upload"));
        Assert.True(AiEngineRouter.IsReasoningModel("gpt-5"));
        Assert.Equal("段落一\n段落二", AiEngineRouter.ParseChatContent("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"段落一\"},{\"type\":\"text\",\"text\":\"段落二\"}]}}]}"));
        Assert.Equal("思考结论", AiEngineRouter.ParseChatContent("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"reasoning_content\":\"思考结论\"}}]}"));
        Assert.Equal("余额不足", AiEngineRouter.ExtractErrorMessage("{\"error\":{\"message\":\"余额不足\"}}"));

        // 2) 在线 API 失败绝不静默退回本地抽取式兜底
        var store = AiProviderStore.Shared;
        var bad = new AiApiProvider { Name = "BrokenApiTest", BaseUrl = "http://127.0.0.1:1/v1", ModelId = "m" };
        store.UpsertProvider(bad, "sk-bad");
        store.ConfirmUpload(bad.Id);
        try
        {
            var badAns = await AiDocumentSummarizer.AnswerDocumentAsync("营收多少？", "【第 1 页】\n2026 年营收 1234 万元。", "年报", AiPreference.Api, bad.Id);
            Assert.True(badAns.IsError);
            Assert.Equal(AiEngineKind.ExternalApi, badAns.Engine);
            Assert.False(badAns.Grounded);

            var badSum = await AiDocumentSummarizer.SummarizeDocumentAsync("【第 1 页】\n2026 年营收 1234 万元。", "年报", 1, AiPreference.Api, bad.Id);
            Assert.False(string.IsNullOrWhiteSpace(badSum.ErrorMessage));
            Assert.Equal(AiEngineKind.ExternalApi, badSum.Engine);
        }
        finally
        {
            store.DeleteProvider(bad.Id);
        }

        // 3) 直传 PDF 原件端到端测试（不提取文本、不 OCR）
        var port = GetFreePort();
        using var listener = new HttpListener();
        listener.Prefixes.Add($"http://127.0.0.1:{port}/");
        listener.Start();
        var serverTask = Task.Run(async () =>
        {
            var ctx = await listener.GetContextAsync();
            var body = new StreamReader(ctx.Request.InputStream, Encoding.UTF8).ReadToEnd();
            using var doc = JsonDocument.Parse(body);
            var msgs = doc.RootElement.GetProperty("messages");
            var lastContent = msgs[msgs.GetArrayLength() - 1].GetProperty("content");
            string fname = "", prompt = "";
            foreach (var part in lastContent.EnumerateArray())
            {
                var t = part.GetProperty("type").GetString();
                if (t == "file") fname = part.GetProperty("file").GetProperty("filename").GetString() ?? "";
                else if (t == "text") prompt = part.GetProperty("text").GetString() ?? "";
            }
            var reply = JsonSerializer.Serialize(new { choices = new[] { new { message = new { role = "assistant", content = $"PDF_OK:{fname} PROMPT:{prompt} [第1页]" } } } });
            var bytes = Encoding.UTF8.GetBytes(reply);
            ctx.Response.ContentType = "application/json";
            ctx.Response.ContentLength64 = bytes.Length;
            await ctx.Response.OutputStream.WriteAsync(bytes);
            ctx.Response.Close();
        });

        var okProv = new AiApiProvider { Name = "PdfMockWin", BaseUrl = $"http://127.0.0.1:{port}/v1", ModelId = "gpt-4.1" };
        store.UpsertProvider(okProv, "sk-ok");
        store.ConfirmUpload(okProv.Id);
        try
        {
            var pdf = new AiPdfAttachment("report.pdf", Encoding.UTF8.GetBytes("%PDF-1.4\nfake"));
            var ans = await AiDocumentSummarizer.AnswerDocumentAsync("请分析这份PDF", "", "report",
                AiPreference.Api, okProv.Id, totalPageCount: 2, pdfAttachment: pdf);
            Assert.False(ans.IsError, ans.Answer);
            Assert.Equal(AiEngineKind.ExternalApi, ans.Engine);
            Assert.Contains("PDF_OK:report.pdf", ans.Answer);
            Assert.Contains("PROMPT:请分析这份PDF", ans.Answer);
        }
        finally
        {
            store.DeleteProvider(okProv.Id);
        }
        await serverTask;
    }

    private static int GetFreePort()
    {
        var l = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        l.Start();
        var port = ((IPEndPoint)l.LocalEndpoint).Port;
        l.Stop();
        return port;
    }
}
