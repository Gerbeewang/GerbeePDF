// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// 本地模型目录 / GGUF 元数据 / 多 API 配置 / 文档文本自动 OCR / 大模型输出解析 测试。
final class AIAssistantConfigTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-aicfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func testLLMCatalogPinsStableFiles() {
        XCTAssertFalse(LLMCatalog.models.isEmpty)
        let recommended = LLMCatalog.models.filter(\.recommended)
        XCTAssertEqual(recommended.count, 1, "应只有一个推荐模型")
        for m in LLMCatalog.models {
            XCTAssertFalse(m.files.isEmpty)
            for f in m.files {
                XCTAssertTrue(f.url.hasPrefix("https://huggingface.co/"))
                XCTAssertGreaterThan(f.size, 100_000_000)
                XCTAssertEqual(f.sha256.count, 64)
            }
            XCTAssertEqual(m.license, "Apache-2.0")
        }
        // 模型名不写死：支持任意 GGUF 导入（目录只是推荐）
        XCTAssertTrue(LLMCatalog.models.contains { $0.name.contains("Qwen") })
    }

    @MainActor
    func testGGUFReaderReadsFakeHeader() throws {
        // 构造最小合法 GGUF v3 头：general.name、*.context_length、general.size_label + 1 个量化张量
        var data = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u64(_ v: UInt64) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func str(_ s: String) { u64(UInt64(s.utf8.count)); data.append(contentsOf: s.utf8) }
        data.append(contentsOf: Array("GGUF".utf8))
        u32(3) // version
        u64(1) // tensorCount
        u64(3) // kvCount
        // kv1: general.name (string)
        str("general.name"); u32(8); str("Test Model 3B")
        // kv2: llama.context_length (uint32)
        str("llama.context_length"); u32(4); u32(8192)
        // kv3: general.size_label (string)
        str("general.size_label"); u32(8); str("3B")
        // tensor: name, n_dims, dims, type(Q4_0=2), offset
        str("blk.0.weight"); u32(2); u64(4); u64(4); u32(2); u64(0)
        // 对齐到 32 字节后补一点权重区
        while data.count % 32 != 0 { data.append(0) }
        data.append(contentsOf: [UInt8](repeating: 0, count: 64))
        let url = tmp.appendingPathComponent("Test-Model-Q4_K_M.gguf")
        try data.write(to: url)
        let meta = LLMGGUFReader.read(url: url)
        XCTAssertNotNil(meta)
        XCTAssertEqual(meta?.name, "Test Model 3B")
        XCTAssertEqual(meta?.contextLength, 8192)
        XCTAssertEqual(meta?.parameterCount, "3B")

        let inspected = LLMModelRegistry.inspect(gguf: url)
        XCTAssertEqual(inspected?.quantization, "Q4_K_M")
        XCTAssertEqual(inspected?.parameterCount, "3B")
        XCTAssertEqual(inspected?.contextLength, 8192)
        XCTAssertTrue(inspected?.exists == true)
    }

    func testProviderPresetsCoverMainstreamServices() {
        let names = AIProviderPresets.all.map(\.name)
        for required in ["OpenAI", "DeepSeek", "通义千问（阿里云百炼）", "硅基流动 SiliconFlow", "智谱 GLM", "Kimi（月之暗面）", "OpenRouter", "MiniMax", "本地 Ollama"] {
            XCTAssertTrue(names.contains(required), "缺少主流服务商预设：\(required)")
        }
        for p in AIProviderPresets.all {
            XCTAssertTrue(p.baseURL.hasPrefix("https://") || p.baseURL.hasPrefix("http://"), p.name)
            XCTAssertFalse(p.defaultModel.isEmpty, p.name)
            XCTAssertFalse(p.suggestedModels.isEmpty, p.name)
            XCTAssertTrue(p.suggestedModels.contains(p.defaultModel), "\(p.name) 推荐模型应在候选中")
            let provider = AIAPIProvider(id: UUID(), name: p.name, baseURL: p.baseURL, modelID: p.defaultModel, temperature: 0.2, maxTokens: 2048)
            XCTAssertNotNil(provider.endpoint, "\(p.name) Base URL 应能拼出 endpoint")
            XCTAssertNotNil(provider.modelsEndpoint, "\(p.name) Base URL 应能拼出 /models")
            XCTAssertEqual(AIProviderStore.keyOptional(provider), !p.requiresAPIKey, p.name)
        }
    }

    @MainActor
    func testProviderStoreIsolatesKeysAndUploadGate() throws {
        let suite = "GerbeePDF.tests.provider.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = "com.gerbeepdf.tests.provider.\(UUID().uuidString)"
        let store = AIProviderStore(defaults: defaults, keychainService: service)
        defer {
            for p in store.configs { store.deleteAPIKey(for: p) }
        }
        XCTAssertFalse(store.uploadConfirmed, "上传确认默认必须为 false")
        XCTAssertTrue(store.configs.isEmpty)

        let p1 = AIAPIProvider(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", modelID: "deepseek-chat")
        try store.store(p1, apiKey: "sk-first")
        XCTAssertEqual(store.defaultID, p1.id)
        XCTAssertTrue(store.isReady(p1))
        XCTAssertEqual(store.apiKey(for: p1), "sk-first")

        let p2 = AIAPIProvider(name: "备用", baseURL: "https://api.backup.example.com/v1", modelID: "backup-model")
        try store.store(p2, apiKey: "")
        XCTAssertEqual(store.configs.count, 2)
        XCTAssertEqual(store.defaultID, p1.id, "新增第二条不应覆盖已有默认")
        XCTAssertFalse(store.isReady(p2), "没有 Key 的在线 API 不就绪")
        XCTAssertTrue(store.hasAPIKey(for: p1))
        XCTAssertFalse(store.hasAPIKey(for: p2), "Key 必须按配置隔离")

        store.setDefault(p2)
        XCTAssertEqual(store.defaultConfig?.id, p2.id)

        // 持久化 JSON 不含密钥
        let raw = String(data: defaults.data(forKey: "GerbeePDF.ai.providers") ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(raw.contains("sk-first"))
        XCTAssertFalse(raw.contains("apiKey"))

        store.delete(p1)
        XCTAssertEqual(store.configs.count, 1)
        XCTAssertNil(store.apiKey(for: p1), "删除配置应清理对应钥匙串")
        XCTAssertEqual(store.defaultID, p2.id, "删除默认后自动回落到剩余配置")

        store.confirmUpload()
        XCTAssertTrue(store.uploadConfirmed)
        store.resetUploadConfirmation()
        XCTAssertFalse(store.uploadConfirmed)
    }

    /// 回归：上传确认必须按服务商隔离。
    /// 修复前是全局单一标记——为 OpenAI 确认过一次后，新增任何服务商都不再弹确认，
    /// 文档全文会在未经确认的情况下发往新的第三方。
    @MainActor
    func testUploadConfirmationIsPerProvider() throws {
        let suite = "GerbeePDF.tests.perProvider.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = "com.gerbeepdf.tests.perProvider.\(UUID().uuidString)"
        let store = AIProviderStore(defaults: defaults, keychainService: service)
        defer { for p in store.configs { store.deleteAPIKey(for: p) } }

        let p1 = AIAPIProvider(name: "OpenAI", baseURL: "https://api.openai.com/v1", modelID: "gpt-4o-mini")
        let p2 = AIAPIProvider(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", modelID: "deepseek-chat")
        try store.store(p1, apiKey: "sk-1")
        try store.store(p2, apiKey: "sk-2")

        XCTAssertFalse(store.uploadConfirmed(for: p1), "默认未确认")
        XCTAssertFalse(store.uploadConfirmed(for: p2), "默认未确认")

        store.confirmUpload(for: p1)
        XCTAssertTrue(store.uploadConfirmed(for: p1), "p1 已确认")
        XCTAssertFalse(store.uploadConfirmed(for: p2), "p2 必须仍需确认——新增服务商不得沿用旧确认")

        // 旧版全局标记不得绕过按服务商隔离：确认 p1 后 p2 仍需独立确认
        store.setDefault(p1)
        store.confirmUpload()
        XCTAssertTrue(store.uploadConfirmed(for: p1), "p1 已确认")
        XCTAssertFalse(store.uploadConfirmed(for: p2), "全局标记不得绕过 p2 的确认")

        store.resetUploadConfirmation(for: p1)
        XCTAssertFalse(store.uploadConfirmed(for: p1), "重置 p1 后回到未确认")
        XCTAssertFalse(store.uploadConfirmed(for: p2), "p2 仍未确认")
    }

    func testProviderEndpointAndModelsURL() {
        let p = AIAPIProvider(name: "x", baseURL: "https://api.example.com/v1/", modelID: "m")
        XCTAssertEqual(p.endpoint?.absoluteString, "https://api.example.com/v1/chat/completions")
        XCTAssertEqual(p.modelsEndpoint?.absoluteString, "https://api.example.com/v1/models")
        var full = p; full.baseURL = "http://localhost:8080/v1/chat/completions"
        XCTAssertEqual(full.endpoint?.absoluteString, "http://localhost:8080/v1/chat/completions")
        var bad = p; bad.baseURL = "ftp://x"
        XCTAssertNil(bad.endpoint)
    }

    func testDocumentTextExtractorOCRAndAutoFallback() throws {
        // 文本层 PDF
        let textPDF = tmp.appendingPathComponent("text.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(textPDF as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        let attr = NSAttributedString(string: "年度报告：2026 年营收 1234 万元。", attributes: [.font: NSFont.systemFont(ofSize: 18)])
        ctx.textPosition = CGPoint(x: 50, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        let t = try AIDocumentTextExtractor.extract(url: textPDF)
        XCTAssertFalse(t.usedOCR)
        XCTAssertTrue(t.fullText.contains("1234"))
        XCTAssertTrue(t.fullText.contains("【第 1 页】"))
        XCTAssertEqual(t.pages.count, 1)

        // 扫描件 PDF（无文本层，图片内文字）
        let scanPDF = tmp.appendingPathComponent("scan.pdf")
        var b = CGRect(x: 0, y: 0, width: 520, height: 200)
        let c = CGContext(scanPDF as CFURL, mediaBox: &b, nil)!
        c.beginPDFPage(nil)
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(b)
        let big = NSAttributedString(string: "SCANNED REPORT 2026", attributes: [.font: NSFont.boldSystemFont(ofSize: 34)])
        c.textPosition = CGPoint(x: 30, y: 80)
        CTLineDraw(CTLineCreateWithAttributedString(big), c)
        c.endPDFPage(); c.closePDF()
        // 转成无文本层图片 PDF
        let src = try PDFDocumentService.open(url: scanPDF)
        let img = Rasterizer.render(page: src.page(at: 0)!, dpi: 150)!
        let scanImgPDF = tmp.appendingPathComponent("scan-img.pdf")
        var b2 = CGRect(x: 0, y: 0, width: 520, height: 200)
        let c2 = CGContext(scanImgPDF as CFURL, mediaBox: &b2, nil)!
        c2.beginPDFPage(nil); c2.draw(img, in: b2); c2.endPDFPage(); c2.closePDF()

        let noOCR = try AIDocumentTextExtractor.extract(url: scanImgPDF, allowOCR: false)
        XCTAssertTrue(noOCR.emptyPages.contains(0))
        let withOCR = try AIDocumentTextExtractor.extract(url: scanImgPDF, allowOCR: true)
        XCTAssertTrue(withOCR.usedOCR, "扫描页应自动 OCR")
        XCTAssertTrue(withOCR.ocrPages.contains(0))
        XCTAssertTrue(withOCR.fullText.uppercased().contains("SCANNED") || withOCR.fullText.uppercased().contains("REPORT"),
                      "OCR 应识别出文字，实际：\(withOCR.fullText)")
    }

    func testParseModelSummaryStructuredMarkdown() {
        let raw = """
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
        """
        let baseline = AISummary(title: "报告", abstract: "", sections: [], engine: .extractive)
        let s = AIAssistantService.parseModelSummary(raw, title: "报告", pageCount: 3, engine: .localLLM, fallback: baseline)
        XCTAssertEqual(s.engine, .localLLM)
        XCTAssertTrue(s.abstract.contains("2026 年公司经营情况"))
        XCTAssertEqual(s.keyPoints.count, 3)
        XCTAssertTrue(s.sections.contains { $0.heading.contains("第一章") })
        XCTAssertTrue(s.sections.contains { $0.heading.contains("结论") })
        XCTAssertTrue(s.title == "报告")
    }

    /// 回归：分章概述的页码必须从标题里解析出来；解析不到时导出不得谎报「第 1 页」。
    /// 修复前所有章节 pageIndex 硬编码为 0，导出的 Markdown 把每章都标成第 1 页。
    func testSectionPageNumbersParsedAndNotFabricated() {
        let raw = """
        ## 分章概述
        ### 第一章 公司概况（第 3 页）
        介绍公司成立时间。
        ### 第二章 财务数据 [p12]
        给出全年营收数据。
        ### 第三章 附录
        未标注页码的章节。
        """
        let baseline = AISummary(title: "报告", abstract: "", sections: [], engine: .extractive)
        let s = AIAssistantService.parseModelSummary(raw, title: "报告", pageCount: 20,
                                                     engine: .localLLM, fallback: baseline)
        let byHeading = Dictionary(uniqueKeysWithValues: s.sections.map { ($0.heading, $0) })

        // 页码被正确解析（0 基索引）
        XCTAssertEqual(byHeading["第一章 公司概况"]?.pageIndex, 2, "（第 3 页）应解析为索引 2")
        XCTAssertEqual(byHeading["第二章 财务数据"]?.pageIndex, 11, "[p12] 应解析为索引 11")
        // 标题里的页码标记必须被剥离
        XCTAssertFalse(byHeading.keys.contains { $0.contains("第 3 页") }, "页码标记应从标题剥离")
        XCTAssertFalse(byHeading.keys.contains { $0.contains("p12") }, "页码标记应从标题剥离")
        // 未标注页码的章节保持 0，导出时不显示虚假页码
        XCTAssertEqual(byHeading["第三章 附录"]?.pageIndex, 0)

        let md = AIAssistantService.markdown(s)
        XCTAssertTrue(md.contains("第一章 公司概况（第 3 页）"), "有页码时应显示：\(md)")
        XCTAssertTrue(md.contains("第二章 财务数据（第 12 页）"))
        XCTAssertFalse(md.contains("第三章 附录（第 1 页）"),
                       "未标注页码的章节不得谎报第 1 页：\(md)")
    }

    /// 回归：模型幻觉的越界页码不得生成引用（否则 currentPageIndex 会被写成非法值）。
    func testOutOfRangeCitationsAreDropped() {
        let text = "【第 1 页】\n第一章内容。\n【第 2 页】\n第二章营收 1234 万元。"
        // 第 99 页不存在
        let cites = AIAssistantService.extractPageCitations(from: "见 [第1页] 与 [第99页]。", text: text)
        XCTAssertEqual(cites.map(\.pageIndex), [0], "越界页码应被丢弃，只保留第 1 页")
    }

    func testSplitIntoChunksAndCitations() {
        let long = (0..<40).map { "第\($0)段。" + String(repeating: "内容", count: 30) }.joined(separator: "\n")
        let chunks = AIAssistantService.splitIntoChunks(long, maxChars: 300)
        XCTAssertGreaterThan(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 320 }, "分块不应显著超过上限：\(chunks.map(\.count))")
        XCTAssertEqual(chunks.joined().replacingOccurrences(of: "\n", with: "").count,
                       long.replacingOccurrences(of: "\n", with: "").count)

        let text = "【第 1 页】\n第一章内容。\n【第 2 页】\n第二章营收 1234 万元。\n【第 3 页】\n第三章规划。"
        let cites = AIAssistantService.extractPageCitations(from: "营收为 1234 万元 [第2页]，另见 [p3]。", text: text)
        XCTAssertEqual(cites.map(\.pageIndex), [1, 2])
        XCTAssertTrue(cites[0].snippet.contains("1234"))
        let blocks = AIAssistantService.parsePageBlocks(text)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertTrue(blocks[1].contains("1234"))
    }

    @MainActor
    func testEngineRouterPrefersConfiguredEngineAndNeverSilentlyCallsAPI() async {
        let status = await MainActor.run { AIEngineRouter.status(preference: .local) }
        XCTAssertEqual(status.preference, .local)
        // 未配置任何 API / 未安装模型时，local 偏好的解析结果为空
        let localOrder = await MainActor.run { AIEngineRouter.resolutionOrder(preference: .local) }
        let hasLocal = await MainActor.run { LLMModelRegistry.shared.selectedModel != nil }
        if !hasLocal {
            XCTAssertFalse(localOrder.contains(.localLLM))
        }
        // 外部 API 未被 uploadConfirmed 确认时绝不会出现在解析顺序中
        let apiOrder = await MainActor.run { AIEngineRouter.resolutionOrder(preference: .api) }
        XCTAssertTrue(AIEngineRouter.providerStore === AIProviderStore.shared, "Router 与配置界面必须共用同一隔离 store")
        let confirmed = await MainActor.run { AIProviderStore.shared.uploadConfirmed }
        if !confirmed {
            XCTAssertFalse(apiOrder.contains(.externalAPI), "未确认上传时不得解析到外部 API")
        }
        // 无 preference（旧接口）时走抽取式兜底，不调用任何大模型
        let chunks = [DocumentChunk(pageIndex: 0, text: "2026 年营收为 1234 万元，同比增长 25%。", heading: "财务", order: 0)]
        let a = await AIAssistantService.answerAsync(question: "营收多少", chunks: chunks)
        XCTAssertEqual(a.engine, .extractive)
        XCTAssertTrue(a.grounded)
    }

    /// 回归：长文档分块汇总的最终聚合输入必须受上下文预算约束。
    /// 修复前 3 万字以上文档的 partials 拼接会远超 n_ctx，LLMHelper 直接拒绝（"输入超出上下文长度"），
    /// 导致本地大模型总结必然失败并静默退回抽取式。
    func testLongDocumentPartialsAreReducedWithinBudget() async throws {
        // 模拟 60 段、每段接近 900 token 输出上限的分段摘要（约 6 万字文档的分块结果）
        let perChunk = String(repeating: "分块摘要正文内容。", count: 180)
        let partials = (0..<60).map { "【第 \($0 + 1) 部分】\n" + perChunk }
        let rawJoined = partials.reduce(0) { $0 + $1.count + 2 }
        let budget = 6000  // ctx 8192 时的最终汇总预算（singleShotBudget / 2）
        XCTAssertGreaterThan(rawJoined, budget, "前置条件：原始拼接必须超出预算")

        // 记录压缩过程实际发出的请求，断言每一轮输入都不超预算
        let recorder = ReductionRecorder()
        let reduced = try await AIAssistantService.reducePartials(
            partials, maxChars: budget, maxTokensPerRound: 900, providerID: nil,
            generate: { req in
                await recorder.record(req.user.count)
                return AIGenerateResult(text: String(repeating: "压缩摘要。", count: 40), engine: .localLLM)
            }, onProgress: nil)

        let reducedJoined = reduced.reduce(0) { $0 + $1.count + 2 }
        XCTAssertLessThanOrEqual(reducedJoined, budget,
                                 "压缩后必须落在预算内，否则最终汇总会被模型拒绝；实际 \(reducedJoined) > \(budget)")
        XCTAssertLessThan(reduced.count, partials.count, "应确实发生了多轮压缩")
        let maxRequest = await recorder.maxChars
        XCTAssertLessThanOrEqual(maxRequest, budget + 512,
                                 "任何一轮压缩请求的输入都不得明显超出预算；实际最大 \(maxRequest)")
    }

    /// 回归：单段本身超预算时必须截断而不是整段提交（否则请求必然被拒）。
    func testOversizedSinglePartialIsTruncated() async throws {
        let huge = String(repeating: "超长单段摘要内容。", count: 2000)  // 约 1.8 万字
        let reduced = try await AIAssistantService.reducePartials(
            [huge], maxChars: 3000, maxTokensPerRound: 900, providerID: nil,
            generate: { _ in
                XCTFail("单段超预算时不应再调用模型（应直接截断）")
                return AIGenerateResult(text: "", engine: .localLLM)
            }, onProgress: nil)
        XCTAssertEqual(reduced.count, 1)
        XCTAssertLessThanOrEqual(reduced[0].count, 3000, "超长单段必须截断到预算内")
    }

    /// 分组工具：每组不超过预算，且不丢段。
    func testGroupPartialsRespectsBudgetAndKeepsAll() {
        let partials = (0..<10).map { "第\($0)段" + String(repeating: "内容", count: 100) }
        let groups = AIAssistantService.groupPartials(partials, maxChars: 500)
        XCTAssertGreaterThan(groups.count, 1)
        XCTAssertEqual(groups.flatMap { $0 }.count, partials.count, "分组不得丢失任何分段")
        for group in groups.dropLast() {
            let size = group.reduce(0) { $0 + $1.count + 2 }
            XCTAssertLessThanOrEqual(size, 500, "非末组不得超过预算")
        }
    }

    // MARK: - Issue #25 / #26 / #27 & R7 回归测试

    func testMultimodalRequestAndReasoningModel() throws {
        let cfg = ExternalAIConfig(enabled: true, baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini", hasAPIKey: true, uploadConfirmed: true)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let req = try ExternalAIClient.makeRequest(config: cfg, apiKey: "sk-test", system: "sys", user: "请看图", images: [jpeg], temperature: 0.3, maxTokens: 512)
        let obj = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
        let msgs = obj["messages"] as! [[String: Any]]
        let parts = msgs[1]["content"] as! [[String: Any]]
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual(parts[1]["type"] as? String, "image_url")
        let imgURL = (parts[1]["image_url"] as! [String: Any])["url"] as! String
        XCTAssertTrue(imgURL.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertEqual(obj["max_tokens"] as? Int, 512)

        // R7-12: o4-mini 必须发送 max_completion_tokens 且不含 temperature
        let o4 = ExternalAIConfig(enabled: true, baseURL: "https://api.openai.com/v1", model: "o4-mini", hasAPIKey: true, uploadConfirmed: true)
        let o4Req = try ExternalAIClient.makeRequest(config: o4, apiKey: "sk-test", system: "sys", user: "hi", maxTokens: 256)
        let o4Obj = try JSONSerialization.jsonObject(with: o4Req.httpBody!) as! [String: Any]
        XCTAssertEqual(o4Obj["max_completion_tokens"] as? Int, 256)
        XCTAssertNil(o4Obj["max_tokens"])
        XCTAssertNil(o4Obj["temperature"])

        XCTAssertTrue(ExternalAIClient.looksLikeVisionUnsupported(statusCode: 400, body: "This model does not support image input"))
        XCTAssertFalse(ExternalAIClient.looksLikeVisionUnsupported(statusCode: 401, body: "Invalid API key"))
    }

    func testSummaryMarkdownKeepsKeyPointsAndExplicitPageOne() {
        let s = AISummary(
            title: "年度报告",
            abstract: "总结摘要。",
            sections: [
                .init(heading: "第一章 绪论", pageIndex: 0, summary: "开篇。", keyPoints: [], hasExplicitPage: true),
                .init(heading: "无页码章节", pageIndex: 0, summary: "未标页码。", keyPoints: [], hasExplicitPage: false),
                .init(heading: "第二章 财务", pageIndex: 2, summary: "数据。", keyPoints: [], hasExplicitPage: true),
            ],
            engine: .externalAPI,
            keyPoints: ["要点一", "要点二"]
        )
        let md = AIAssistantService.markdown(s)
        XCTAssertTrue(md.contains("## 核心要点"))
        XCTAssertTrue(md.contains("- 要点一"))
        XCTAssertTrue(md.contains("### 第一章 绪论（第 1 页）"), "显式第 1 页应保留：\(md)")
        XCTAssertTrue(md.contains("### 无页码章节\n"), "未标页码不应谎报第 1 页：\(md)")
        XCTAssertTrue(md.contains("### 第二章 财务（第 3 页）"), "有页码章节应保留：\(md)")
    }

    func testRenamePresetsDefaultTemplateAndAIJSON() throws {
        XCTAssertGreaterThanOrEqual(FieldRuleSet.builtIn.count, 9, "应提供多行业预设")
        XCTAssertEqual(FieldRuleSet.invoice.defaultTemplate, "{发票类型}-{发票号码}-{销售方名称}-{价税合计}元")
        XCTAssertEqual(RenameEngine.normalizeInvoiceType("增值税专用发票"), "专票")
        XCTAssertEqual(RenameEngine.normalizeInvoiceType("增值税普通发票"), "普票")
        XCTAssertEqual(RenameEngine.normalizeAmount("¥19999元"), "19999")
        let rendered = FileNameTemplate.makeBaseName(
            template: FieldRuleSet.invoice.defaultTemplate,
            fields: RenameEngine.normalizeExtractedFields(
                RenameEngine.parseAIJSONFields("```json\n{\"发票类型\":\"增值税专用发票\",\"发票号码\":\"46566\",\"销售方名称\":\"测试科技有限公司\",\"价税合计\":\"¥19999元\"}\n```"),
                ruleID: "invoice"),
            originalBaseName: "raw", index: 1)
        XCTAssertEqual(rendered, "专票-46566-测试科技有限公司-19999元")

        // 验证 copyMode 保留原文件并输出到子目录
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rename-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("orig.pdf")
        try Data("pdf".utf8).write(to: src)
        let outDir = tmp.appendingPathComponent("已重命名", isDirectory: true)
        let item = RenamePlanItem(id: UUID(), originalURL: src, originalName: "orig.pdf",
                                  newName: "专票-46566-测试-19999元.pdf",
                                  newURL: outDir.appendingPathComponent("专票-46566-测试-19999元.pdf"),
                                  missingFields: [], conflict: false, skipped: false, reason: "", fieldSummary: "", extraction: nil)
        let r = RenameEngine.apply(items: [item], copyMode: true)
        XCTAssertEqual(r.results.filter(\.success).count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path), "copyMode 不得删除原文件")
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.newURL.path))
    }
}

/// 记录压缩轮次中实际提交的请求大小（线程安全）。
private actor ReductionRecorder {
    private(set) var maxChars = 0
    func record(_ count: Int) { if count > maxChars { maxChars = count } }
}
