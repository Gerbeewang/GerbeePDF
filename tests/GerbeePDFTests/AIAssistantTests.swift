// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// #13 AI 助手：检索、抽取式问答（带引用/拒答）、长文档总结、智能目录树、外部 API 默认关闭、无模型降级。
final class AIAssistantTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeDocPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        let pages: [[(String, CGFloat, Bool)]] = [
            [("年度报告 2026", 30, true), ("第一章 公司概况", 22, true),
             ("本公司成立于2020年，专注于办公软件研发，总部位于北京。", 13, false),
             ("公司坚持本地离线处理与数据隐私保护。", 13, false)],
            [("第二章 财务数据", 22, true),
             ("2026 年全年营收为 1234 万元，同比增长 25%。", 13, false),
             ("净利润为 300 万元，主要来自企业授权业务。", 13, false)],
            [("第三章 未来规划", 22, true),
             ("未来三年将扩展移动端与云端协作能力，并持续投入人工智能研发。", 13, false),
             ("联系人：李四 电话：13800000000", 13, false)],
        ]
        for page in pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            var y: CGFloat = 760
            for (text, size, bold) in page {
                let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
                let attr = NSAttributedString(string: text, attributes: [.font: font])
                ctx.textPosition = CGPoint(x: 50, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= size + 18
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testChunkingAndRetrieval() throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let chunks = DocumentIndexer.chunk(layout: layout)
        XCTAssertFalse(chunks.isEmpty)
        XCTAssertTrue(chunks.contains { $0.pageIndex == 1 && $0.text.contains("1234") })
        let hits = DocumentIndexer.search(query: "1234", in: chunks)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits[0].chunk.pageIndex, 1)
        let semantic = DocumentIndexer.semanticSearch(query: "营收多少", in: chunks)
        XCTAssertFalse(semantic.isEmpty)
    }

    func testExtractiveQAAanoWithCitationsAndRefusal() throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let chunks = DocumentIndexer.chunk(layout: layout)
        let a = AIAssistantService.answer(question: "2026年营收是多少？", chunks: chunks)
        XCTAssertTrue(a.grounded)
        XCTAssertTrue(a.answer.contains("1234") || a.answer.contains("营收"), "抽取式回答应包含相关句，实际：\(a.answer)")
        XCTAssertFalse(a.citations.isEmpty)
        XCTAssertTrue(a.citations.contains { $0.pageIndex == 1 }, "引用页码应指向财务页（第 2 页）")
        XCTAssertEqual(a.engine, .extractive)
        // 文档外问题应拒答
        let out = AIAssistantService.answer(question: "火星上的天气如何？", chunks: chunks)
        XCTAssertFalse(out.grounded)
        XCTAssertTrue(out.answer.contains("未找到"))
    }

    func testSummaryWithSectionsAndMarkdown() throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let chunks = DocumentIndexer.chunk(layout: layout)
        let s = AIAssistantService.summarize(chunks: chunks)
        XCTAssertFalse(s.abstract.isEmpty)
        XCTAssertGreaterThanOrEqual(s.sections.count, 2, "应分章节摘要，实际：\(s.sections.map { $0.heading })")
        let md = AIAssistantService.markdown(s)
        XCTAssertTrue(md.contains("# "))
        XCTAssertTrue(md.contains("全文摘要"))
        XCTAssertTrue(md.contains("第二章") || md.contains("财务"))
    }

    func testSmartTOCAndBookmarks() throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let toc = AIAssistantService.buildTOC(layout: layout)
        XCTAssertFalse(toc.isEmpty, "应识别目录标题")
        let flat = toc.flatMap { [$0] + $0.children }
        XCTAssertTrue(flat.contains { $0.title.contains("年度报告") || $0.title.contains("公司概况") })
        XCTAssertTrue(flat.contains { $0.title.contains("财务数据") && $0.pageIndex == 1 })
        // 写入书签后可被 PDFKit 读取
        let out = tmp.appendingPathComponent("bookmarked.pdf")
        func toItems(_ items: [TOCOutline]) -> [BookmarkItem] {
            items.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: toItems($0.children)) }
        }
        try DocumentEnhancement.writeBookmarks(toItems(toc), to: pdf, outputURL: out)
        let bms = DocumentEnhancement.readBookmarks(from: try PDFDocumentService.open(url: out))
        XCTAssertFalse(bms.isEmpty)
    }

    func testAvailabilityAndExternalDefaultOff() {
        let av = AIAssistantService.availability()
        if #available(macOS 26.0, *) {
            // macOS 26+ 可能是本地模型可用，也可能因设备/设置不可用 → 降级抽取式
            XCTAssertTrue(av.engine == .foundationModels || av.engine == .extractive)
        } else {
            XCTAssertEqual(av.engine, .extractive)
        }
        let cfg = ExternalAIConfigStore.load()
        XCTAssertFalse(cfg.enabled, "外部 API 默认必须关闭")
    }

    func testLongDocumentChunking() {
        let elements = (0..<120).map { i in
            LayoutElement(kind: .paragraph, text: String(repeating: "这是一段用于测试长文档分块与摘要的内容。", count: 4) + "第\(i)段",
                          pageIndex: i / 4, bounds: .zero)
        }
        let pages = Dictionary(grouping: elements, by: { $0.pageIndex }).map { pi, els in
            LayoutPage(pageIndex: pi, width: 595, height: 842, elements: els, tables: [])
        }.sorted { $0.pageIndex < $1.pageIndex }
        let layout = LayoutDocument(pageCount: pages.count, pages: pages, tables: [], usedOCR: false)
        let chunks = DocumentIndexer.chunk(layout: layout)
        XCTAssertGreaterThan(chunks.count, 10)
        XCTAssertLessThan(chunks.count, 120, "长段落应合并分块")
        let s = AIAssistantService.summarize(chunks: chunks)
        XCTAssertFalse(s.abstract.isEmpty)
        XCTAssertLessThanOrEqual(s.sections.count, 12, "长文档章节数应受限")
    }
}

extension AIAssistantTests {
    func testKeychainRoundtripIsolated() {
        let store = KeychainStore(service: "com.gerbeepdf.tests.\(UUID().uuidString)", account: "api-key")
        XCTAssertFalse(store.exists())
        XCTAssertNil(store.string())
        XCTAssertTrue(store.setString("sk-test-123"))
        XCTAssertTrue(store.exists())
        XCTAssertEqual(store.string(), "sk-test-123")
        XCTAssertTrue(store.setString("sk-test-456"), "覆盖已有 Key 应更新成功")
        XCTAssertEqual(store.string(), "sk-test-456")
        XCTAssertTrue(store.delete())
        XCTAssertFalse(store.exists())
        XCTAssertTrue(store.delete(), "重复删除应幂等成功")
    }

    func testExternalConfigDoesNotPersistKeyAndConfirmationGate() {
        let suite = "GerbeePDF.tests.externalAI.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1) 默认关闭
        let initial = ExternalAIConfigStore.load(defaults: defaults)
        XCTAssertFalse(initial.enabled)
        XCTAssertFalse(initial.uploadConfirmed)

        // 2) 开启但未确认：上传门禁要求确认；带 Key 也不能直接 ready
        let unconfirmed = ExternalAIConfig(enabled: true, baseURL: "https://api.example.com/v1", model: "m", uploadConfirmed: false)
        XCTAssertTrue(ExternalAIUploadGate.needsConfirmation(config: unconfirmed))
        XCTAssertFalse(ExternalAIUploadGate.isReady(config: unconfirmed, hasAPIKey: true))

        // 3) 确认后 ready
        var confirmed = unconfirmed
        confirmed.uploadConfirmed = true
        XCTAssertFalse(ExternalAIUploadGate.needsConfirmation(config: confirmed))
        XCTAssertTrue(ExternalAIUploadGate.isReady(config: confirmed, hasAPIKey: true))
        XCTAssertFalse(ExternalAIUploadGate.isReady(config: confirmed, hasAPIKey: false), "无 Key 不可用")
        var noURL = confirmed; noURL.baseURL = " "
        XCTAssertFalse(ExternalAIUploadGate.isReady(config: noURL, hasAPIKey: true))

        // 4) 持久化到 UserDefaults 的 JSON 绝不能包含 API Key / 不持久化 hasAPIKey
        let cfgWithFlag = ExternalAIConfig(enabled: true, baseURL: "https://api.example.com/v1", model: "m", hasAPIKey: true, uploadConfirmed: true)
        ExternalAIConfigStore.save(cfgWithFlag, defaults: defaults)
        let raw = defaults.data(forKey: "GerbeePDF.externalAI.config")!
        let json = String(data: raw, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("hasAPIKey"), "hasAPIKey 仅展示用，不应写入配置")
        XCTAssertFalse(json.contains("sk-"))
        let loaded = ExternalAIConfigStore.load(defaults: defaults)
        XCTAssertTrue(loaded.enabled)
        XCTAssertTrue(loaded.uploadConfirmed)
        XCTAssertEqual(loaded.baseURL, "https://api.example.com/v1")

        // 5) 关闭重置确认状态
        ExternalAIConfigStore.disableAndResetConfirmation(defaults: defaults)
        let reset = ExternalAIConfigStore.load(defaults: defaults)
        XCTAssertFalse(reset.enabled)
        XCTAssertFalse(reset.uploadConfirmed)
    }

    func testExternalClientRequestAndResponseParsing() throws {
        let cfg = ExternalAIConfig(enabled: true, baseURL: "https://api.example.com/v1/", model: "gpt-test", uploadConfirmed: true)
        let req = try ExternalAIClient.makeRequest(config: cfg, apiKey: "sk-secret", system: "sys", user: "usr")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.absoluteString, "https://api.example.com/v1/chat/completions")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-secret")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as! [String: Any]
        XCTAssertEqual(body["model"] as? String, "gpt-test")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual((body["temperature"] as? Double) ?? -1, 0.2, accuracy: 0.001)
        let msgs = body["messages"] as? [[String: String]]
        XCTAssertEqual(msgs?.map { $0["role"] }, ["system", "user"])

        // 已含 /chat/completions 不重复拼接；非法 scheme 抛错；空配置抛 notConfigured
        var full = cfg; full.baseURL = "http://localhost:8080/chat/completions"
        XCTAssertEqual(try ExternalAIClient.makeRequest(config: full, apiKey: "k", system: "s", user: "u").url?.absoluteString,
                       "http://localhost:8080/chat/completions")
        var bad = cfg; bad.baseURL = "ftp://example.com"
        XCTAssertThrowsError(try ExternalAIClient.makeRequest(config: bad, apiKey: "k", system: "s", user: "u"))
        var empty = cfg; empty.model = ""
        XCTAssertThrowsError(try ExternalAIClient.makeRequest(config: empty, apiKey: "k", system: "s", user: "u"))

        // 解析 OpenAI 兼容响应
        let ok = #"{"choices":[{"message":{"role":"assistant","content":" 答案 [p2] "}}]}"#
        XCTAssertEqual(try ExternalAIClient.parseContent(from: Data(ok.utf8)), "答案 [p2]")
        XCTAssertThrowsError(try ExternalAIClient.parseContent(from: Data(#"{"choices":[]}"#.utf8)))
        XCTAssertThrowsError(try ExternalAIClient.parseContent(from: Data("not json".utf8)))
    }

    func testAsyncAnswerFallsBackWithoutExternalConsent() async throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let chunks = DocumentIndexer.chunk(layout: layout)
        // 外部配置开启但未确认 → 不允许联网，异步回答仍走抽取式且带引用
        let unconfirmed = ExternalAIConfig(enabled: true, baseURL: "http://127.0.0.1:1", model: "m", uploadConfirmed: false)
        let a = await AIAssistantService.answerAsync(question: "2026年营收是多少？", chunks: chunks,
                                                     config: unconfirmed, externalAPIKey: "sk-x")
        XCTAssertTrue(a.grounded)
        XCTAssertEqual(a.engine, .extractive, "未确认上传时不得调用外部 API，应降级抽取式")
        XCTAssertTrue(a.answer.contains("1234") || a.answer.contains("营收"))
        XCTAssertTrue(a.citations.contains { $0.pageIndex == 1 })

        // 已确认 + 但端点不可达 → 仍降级抽取式，不崩溃
        let confirmed = ExternalAIConfig(enabled: true, baseURL: "http://127.0.0.1:1/v1", model: "m", uploadConfirmed: true)
        let b = await AIAssistantService.answerAsync(question: "2026年营收是多少？", chunks: chunks,
                                                     config: confirmed, externalAPIKey: "sk-x", allowExternal: true)
        XCTAssertEqual(b.engine, .extractive)
        XCTAssertTrue(b.grounded)

        // 摘要异步兜底
        let s = await AIAssistantService.summarizeAsync(chunks: chunks, config: unconfirmed, externalAPIKey: "sk-x")
        XCTAssertFalse(s.abstract.isEmpty)
        XCTAssertGreaterThanOrEqual(s.sections.count, 2)
    }

    func testPromptsTruncateAndQAPromptFormat() {
        let hit = RetrievalHit(chunk: DocumentChunk(pageIndex: 1, text: "营收 1234 万元", heading: "财务", order: 0), score: 1, snippet: "营收 1234 万元")
        let p = AIAssistantPrompts.qaPrompt(question: "营收？", hits: [hit])
        XCTAssertTrue(p.contains("[p2]"))
        XCTAssertTrue(p.contains("营收 1234 万元"))
        XCTAssertTrue(p.contains("营收？"))
        XCTAssertTrue(AIAssistantPrompts.qaInstructions.contains("[p"))
        let t = AIAssistantPrompts.truncate(String(repeating: "字", count: 20), maxChars: 5)
        XCTAssertEqual(t.count, 6)
        XCTAssertTrue(t.hasSuffix("…"))
    }
}

extension AIAssistantTests {
    func testSemanticLanguageDetectionEnglishAndChinese() {
        XCTAssertEqual(DocumentIndexer.detectLanguage(query: "What is the total revenue in 2026?"), .english)
        XCTAssertEqual(DocumentIndexer.detectLanguage(query: "2026年营收是多少？"), .simplifiedChinese)
        let chunks = [
            DocumentChunk(pageIndex: 0, text: "The total revenue was 1234 in 2026.", heading: "Finance", order: 0),
            DocumentChunk(pageIndex: 1, text: "本公司总部位于北京，主营业务为软件研发。", heading: "Overview", order: 1),
        ]
        let en = DocumentIndexer.semanticSearch(query: "total revenue", in: chunks, topK: 1)
        XCTAssertFalse(en.isEmpty)
        XCTAssertEqual(en.first?.chunk.pageIndex, 0)
    }

    func testAsyncErrorsReportedAndEngineAttribution() async throws {
        let pdf = tmp.appendingPathComponent("report.pdf")
        try Self.makeDocPDF(pdf)
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let chunks = DocumentIndexer.chunk(layout: layout)
        // 已确认但端点不可达：应通过 onError 暴露失败原因，并保持抽取式引擎标注
        let confirmed = ExternalAIConfig(enabled: true, baseURL: "http://127.0.0.1:1/v1", model: "m", uploadConfirmed: true)
        let box = ErrorCapture()
        let a = await AIAssistantService.answerAsync(question: "2026年营收是多少？", chunks: chunks,
                                                     config: confirmed, externalAPIKey: "sk-x",
                                                     onError: { msg in box.append(msg) })
        XCTAssertEqual(a.engine, .extractive)
        XCTAssertFalse(box.text.isEmpty, "外部 API 失败原因应通过 onError 暴露")
        XCTAssertTrue(box.text.contains("外部 API"), box.text)
        // 未确认上传：不得调用外部 API，也不应报外部失败
        let unconfirmed = ExternalAIConfig(enabled: true, baseURL: "http://127.0.0.1:1/v1", model: "m", uploadConfirmed: false)
        let box2 = ErrorCapture()
        let b = await AIAssistantService.answerAsync(question: "2026年营收是多少？", chunks: chunks,
                                                     config: unconfirmed, externalAPIKey: "sk-x",
                                                     onError: { msg in box2.append(msg) })
        XCTAssertEqual(b.engine, .extractive)
        XCTAssertTrue(box2.text.isEmpty, "未确认上传时不应尝试外部调用，实际：\(box2.text)")
    }

    func testAICLIWriteBookmarksLosslessKeepsAnnotations() throws {
        // 模拟 AI 目录写书签：BookmarkService.writeLossless 应保留原批注
        let pdf = tmp.appendingPathComponent("annot.pdf")
        try Self.makeDocPDF(pdf)
        let doc = try PDFDocumentService.open(url: pdf)
        let ann = PDFAnnotation(bounds: CGRect(x: 50, y: 100, width: 100, height: 30), forType: .highlight, withProperties: nil)
        doc.page(at: 0)?.addAnnotation(ann)
        let annotated = tmp.appendingPathComponent("annot2.pdf")
        XCTAssertTrue(doc.write(to: annotated))
        let out = tmp.appendingPathComponent("annot-bm.pdf")
        let toc = [BookmarkItem(title: "第一章", pageIndex: 0), BookmarkItem(title: "第二章", pageIndex: 1)]
        let r = try BookmarkService.writeLossless(toc, to: annotated, outputURL: out)
        XCTAssertEqual(r.bookmarkCount, 2)
        XCTAssertGreaterThanOrEqual(r.preservedAnnotationCount, 1, "无损写书签应保留批注")
    }
}

private final class ErrorCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var msgs: [String] = []
    func append(_ m: String) { lock.lock(); msgs.append(m); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return msgs.joined(separator: " | ") }
}
