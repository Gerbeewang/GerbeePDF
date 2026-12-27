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
}
