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

    private static int GetFreePort()
    {
        var l = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        l.Start();
        var port = ((IPEndPoint)l.LocalEndpoint).Port;
        l.Stop();
        return port;
    }
}
