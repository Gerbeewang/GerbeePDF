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
