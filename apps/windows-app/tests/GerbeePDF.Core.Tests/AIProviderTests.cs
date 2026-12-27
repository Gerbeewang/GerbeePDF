// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>Windows AI 助手核心（目录/GGUF 元数据/多 API 配置/上传门禁/大模型总结解析/分块/引用）测试。</summary>
public sealed class AIProviderTests : IDisposable
{
    private readonly string _dir;

    public AIProviderTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), $"gerbee-aiwin-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    [Fact]
    public void Catalog_PinsStableModels()
    {
        Assert.NotEmpty(AiLlmCatalog.Models);
        Assert.Single(AiLlmCatalog.Models, m => m.Recommended);
        foreach (var m in AiLlmCatalog.Models)
        {
            Assert.NotEmpty(m.Files);
            foreach (var f in m.Files)
            {
                Assert.StartsWith("https://huggingface.co/", f.Url);
                Assert.True(f.Size > 100_000_000);
                Assert.Equal(64, f.Sha256.Length);
            }
            Assert.Equal("Apache-2.0", m.License);
        }
        Assert.Equal(AiLlmCatalog.Models[0].Id, AiLlmCatalog.Recommended.Id);
    }

    [Fact]
    public void ProviderPresets_CoverMainstreamServices()
    {
        var names = AiProviderPresets.All.Select(p => p.Name).ToList();
        foreach (var required in new[] { "OpenAI", "DeepSeek", "通义千问（阿里云百炼）", "硅基流动 SiliconFlow", "智谱 GLM", "Kimi（月之暗面）", "OpenRouter", "MiniMax", "本地 Ollama" })
            Assert.Contains(required, names);
        foreach (var p in AiProviderPresets.All)
        {
            Assert.True(p.BaseUrl.StartsWith("https://") || p.BaseUrl.StartsWith("http://"));
            Assert.False(string.IsNullOrWhiteSpace(p.DefaultModel));
            Assert.Contains(p.DefaultModel, p.SuggestedModels);
            var provider = new AiApiProvider { Name = p.Name, BaseUrl = p.BaseUrl, ModelId = p.DefaultModel };
            Assert.EndsWith("/chat/completions", provider.Endpoint());
            Assert.EndsWith("/models", provider.ModelsEndpoint());
            Assert.Equal(!p.RequiresApiKey, provider.IsKeyOptional());
        }
    }

    [Fact]
    public void GgufReader_ReadsFakeHeader()
    {
        var path = Path.Combine(_dir, "Test-Model-Q4_K_M.gguf");
        using (var ms = new MemoryStream())
        using (var bw = new BinaryWriter(ms, Encoding.UTF8, leaveOpen: true))
        {
            bw.Write(Encoding.ASCII.GetBytes("GGUF"));
            bw.Write((uint)3);
            bw.Write((ulong)1);
            bw.Write((ulong)3);
            void Str(string s) { var b = Encoding.UTF8.GetBytes(s); bw.Write((ulong)b.Length); bw.Write(b); }
            Str("general.name"); bw.Write((uint)8); Str("Test Model 3B");
            Str("llama.context_length"); bw.Write((uint)4); bw.Write((uint)8192);
            Str("general.size_label"); bw.Write((uint)8); Str("3B");
            Str("blk.0.weight"); bw.Write((uint)2); bw.Write((ulong)4); bw.Write((ulong)4); bw.Write((uint)2); bw.Write((ulong)0);
            bw.Flush();
            File.WriteAllBytes(path, ms.ToArray());
        }
        var meta = GgufHeaderReader.Read(path);
        Assert.NotNull(meta);
        Assert.Equal("Test Model 3B", meta!.Name);
        Assert.Equal(8192, meta.ContextLength);
        Assert.Equal("3B", meta.ParameterCount);
        Assert.Equal("Q4_K_M", meta.Quantization);
    }

    [Fact]
    public void ProviderStore_IsolatesKeysAndUploadGate()
    {
        var path = Path.Combine(_dir, "providers.json");
        var store = new AiProviderStore(path, migrateLegacy: false);
        Assert.False(store.UploadConfirmed);
        Assert.Empty(store.Providers);

        var p1 = new AiApiProvider { Name = "DeepSeek", BaseUrl = "https://api.deepseek.com/v1", ModelId = "deepseek-chat" };
        store.UpsertProvider(p1, "sk-first");
        Assert.Equal(p1.Id, store.DefaultProvider!.Id);
        Assert.True(store.IsReady(p1));
        Assert.Equal("sk-first", store.GetApiKey(p1.Id));

        var p2 = new AiApiProvider { Name = "备用", BaseUrl = "https://api.backup.example.com/v1", ModelId = "backup" };
        store.UpsertProvider(p2, "");
        Assert.Equal(2, store.Providers.Count);
        Assert.Equal(p1.Id, store.DefaultProvider!.Id);
        Assert.False(store.IsReady(p2));
        Assert.True(store.HasApiKey(p1.Id));
        Assert.False(store.HasApiKey(p2.Id));

        var raw = File.ReadAllText(path);
        Assert.DoesNotContain("sk-first", raw);
        Assert.DoesNotContain("\"apiKey\"", raw, StringComparison.OrdinalIgnoreCase);

        store.SetDefaultProvider(p2.Id);
        Assert.Equal(p2.Id, store.DefaultProvider!.Id);
        store.DeleteProvider(p1.Id);
        Assert.Single(store.Providers);
        Assert.Equal("", store.GetApiKey(p1.Id));
        Assert.Equal(p2.Id, store.DefaultProvider!.Id);

        store.UploadConfirmed = true;
        Assert.True(store.UploadConfirmed);
        store.UploadConfirmed = false;
        Assert.False(store.UploadConfirmed);
    }

    [Fact]
    public void KeyOptional_ForLocalEndpointsAndOllama()
    {
        var ollama = new AiApiProvider { Name = "本地 Ollama", BaseUrl = "http://localhost:11434/v1", ModelId = "qwen2.5:7b" };
        Assert.True(ollama.IsKeyOptional());
        var local = new AiApiProvider { Name = "local", BaseUrl = "http://127.0.0.1:8000/v1", ModelId = "m" };
        Assert.True(local.IsKeyOptional());
        var remote = new AiApiProvider { Name = "remote", BaseUrl = "https://api.openai.com/v1", ModelId = "gpt-4o-mini" };
        Assert.False(remote.IsKeyOptional());
        var store = new AiProviderStore(Path.Combine(_dir, "optional.json"), migrateLegacy: false);
        store.UpsertProvider(ollama, "");
        Assert.True(store.IsReady(ollama));
        store.UpsertProvider(remote, "");
        Assert.False(store.IsReady(remote));
    }

    [Fact]
    public void ParseModelSummary_StructuredMarkdown()
    {
        var raw = """
            ## 一句话总结
            本报告总结 2026 年公司经营情况。

            ## 核心要点
            - 营收 1234 万元，同比增长 25%
            - 净利润 300 万元
            - 未来三年扩展移动端

            ## 分章概述
            ### 第一章 公司概况
            介绍公司成立时间与总部位置。
            ### 第二章 财务数据
            给出全年营收与净利润数据。

            ## 结论 / 建议
            建议继续投入人工智能研发。
            """;
        var baseline = new AiSummaryResult("# 文档摘要", [], AiEngineKind.Extractive);
        var s = AiDocumentSummarizer.ParseModelSummary(raw, AiEngineKind.LocalLlm, baseline);
        Assert.Equal(AiEngineKind.LocalLlm, s.Engine);
        Assert.Equal(3, s.KeyPoints.Count);
        Assert.Contains("2026 年公司经营情况", s.SummaryMarkdown);
        Assert.Contains("第一章 公司概况", s.SummaryMarkdown);
        Assert.Contains("本地大模型（GGUF）", s.SummaryMarkdown);
        Assert.Equal(1, CountOccurrences(s.SummaryMarkdown, "### 结论 / 建议"));
    }

    private static int CountOccurrences(string text, string needle)
    {
        var count = 0; var idx = 0;
        while ((idx = text.IndexOf(needle, idx, StringComparison.Ordinal)) >= 0) { count++; idx += needle.Length; }
        return count;
    }

    [Fact]
    public void SplitIntoChunks_And_Citations_And_PageBlocks()
    {
        var longText = string.Join("\n", Enumerable.Range(0, 40).Select(i => $"第{i}段。" + string.Concat(Enumerable.Repeat("内容", 30))));
        var chunks = AiLlmPrompts.SplitIntoChunks(longText, 300);
        Assert.True(chunks.Count > 3);
        Assert.All(chunks, c => Assert.True(c.Length <= 320, $"块长度 {c.Length}"));
        Assert.Equal(longText.Replace("\n", "").Length, string.Join("", chunks).Replace("\n", "").Length);

        var docText = "【第 1 页】\n第一章内容。\n【第 2 页】\n第二章营收 1234 万元。\n【第 3 页】\n第三章规划。";
        var cites = AiDocumentSummarizer.ExtractPageCitations("营收为 1234 万元 [第2页]，另见 [p3]。", docText);
        Assert.Equal([1, 2], cites.Select(c => c.PageIndex).ToList());
        Assert.Contains("1234", cites[0].Snippet);
        var blocks = AiDocumentSummarizer.ParsePageBlocks(docText);
        Assert.Equal(3, blocks.Count);
        Assert.Contains("1234", blocks[1].Text);
    }

    [Fact]
    public void ParseChatContent_HandlesOpenAiAndOllamaShapes()
    {
        Assert.Equal("hello", AiEngineRouter.ParseChatContent("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"hello\"}}]}"));
        Assert.Equal("hi", AiEngineRouter.ParseChatContent("{\"message\":{\"role\":\"assistant\",\"content\":\"hi\"}}"));
        Assert.Equal("plain", AiEngineRouter.ParseChatContent("{\"content\":\"plain\"}"));
        Assert.Null(AiEngineRouter.ParseChatContent("not json"));
        Assert.Null(AiEngineRouter.ParseChatContent("{\"choices\":[]}"));
    }
}
