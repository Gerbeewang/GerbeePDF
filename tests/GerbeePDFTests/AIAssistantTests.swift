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
