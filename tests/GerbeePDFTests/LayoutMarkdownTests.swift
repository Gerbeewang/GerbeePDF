// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import PDFExtrasKit

/// #11 结构化提取转 Markdown：版面分析（标题/段落/列表/表格/代码/阅读顺序）+ MarkdownWriter + 低保真/页码注释。
final class LayoutMarkdownTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// 构造含标题/段落/列表/表格（用两个空格分列）的 PDF。
    static func makeStructuredPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        func draw(_ text: String, y: CGFloat, size: CGFloat, bold: Bool = false) {
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            ctx.textPosition = CGPoint(x: 50, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }
        draw("项目报告", y: 760, size: 30, bold: true)
        draw("第一章 简介", y: 700, size: 22, bold: true)
        draw("这是一段正文说明，包含较多内容用于验证段落合并与页码注释。", y: 650, size: 13)
        draw("这一段继续补充说明文字内容以便测试。", y: 630, size: 13)
        draw("• 列表项一", y: 580, size: 13)
        draw("• 列表项二", y: 560, size: 13)
        // 表格 4 行 3 列（用双空格分隔单元格）
        draw("姓名  部门  金额", y: 500, size: 12, bold: true)
        draw("张三  销售  1000", y: 480, size: 12)
        draw("李四  技术  2000", y: 460, size: 12)
        draw("王五  财务  1500", y: 440, size: 12)
        draw("第 1 页", y: 30, size: 9)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    func testAnalyzeStructuredPDF() throws {
        let pdf = tmp.appendingPathComponent("structured.pdf")
        try Self.makeStructuredPDF(pdf)
        let doc = try LayoutAnalyzer.analyze(url: pdf)
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertEqual(doc.pages.count, 1)
        let titles = doc.allElements.filter { $0.kind == .title }
        XCTAssertFalse(titles.isEmpty, "应识别标题")
        XCTAssertTrue(titles.contains { $0.text.contains("项目报告") && $0.level == 1 || $0.text.contains("第一章") })
        XCTAssertTrue(doc.allElements.contains { $0.kind == .paragraph && $0.text.contains("正文说明") })
        XCTAssertTrue(doc.allElements.contains { $0.kind == .listItem && $0.text.contains("列表项一") })
        XCTAssertGreaterThanOrEqual(doc.tables.count, 1, "应识别表格")
        let table = doc.tables[0]
        XCTAssertGreaterThanOrEqual(table.rows.count, 3)
        XCTAssertTrue(table.rows.contains { $0.contains("张三") && $0.contains("销售") && $0.contains("1000") }, "表格列应正确切分，实际：\(table.rows)")
        // 页眉页脚「第 1 页」应被识别为 headerFooter 而不是正文
        XCTAssertTrue(doc.allElements.contains { $0.kind == .headerFooter && $0.text.contains("第 1") || $0.text.contains("页") })
    }

    func testMarkdownWriterOutput() throws {
        let pdf = tmp.appendingPathComponent("structured.pdf")
        try Self.makeStructuredPDF(pdf)
        let doc = try LayoutAnalyzer.analyze(url: pdf)
        let md = MarkdownWriter.render(doc, options: .init(tableMode: .markdown, includePageComments: true))
        XCTAssertTrue(md.contains("# "), "应有标题层级")
        XCTAssertTrue(md.contains("项目报告"))
        XCTAssertTrue(md.contains("<!-- p1 -->"), "应有页码注释")
        XCTAssertTrue(md.contains("| 姓名 | 部门 | 金额 |"), "应输出 Markdown 表格表头，实际：\n\(md)")
        XCTAssertTrue(md.contains("| 张三 | 销售 | 1000 |"))
        XCTAssertTrue(md.contains("- 列表项一"), "列表项应转为 - 列表")
        // HTML / plain 表格模式
        let html = MarkdownWriter.render(doc, options: .init(tableMode: .html, includePageComments: false))
        XCTAssertTrue(html.contains("<table>") && html.contains("<th>姓名</th>"))
        let plain = MarkdownWriter.render(doc, options: .init(tableMode: .plain, includePageComments: false))
        XCTAssertTrue(plain.contains("姓名\t部门\t金额"))
    }

    func testTableWithMergedCellsFallsBackToHTML() throws {
        let table = LayoutTable(rows: [["A", "B", "C"], ["1", "", ""], ["2", "3", "4"]],
                                pageIndex: 0, mergedCells: [.init(row: 1, col: 1, colspan: 2)])
        let md = MarkdownWriter.renderTable(table, mode: .markdown)
        XCTAssertTrue(md.contains("<table>"), "含合并单元格时应降级 HTML 并标注")

        let tableNoMerge = LayoutTable(rows: [["A","B"],["1","2"]])
        XCTAssertTrue(MarkdownWriter.renderTable(tableNoMerge, mode: .markdown).contains("| A | B |"))
    }

    func testMultiColumnReadingOrder() {
        // 两栏：左栏 x 50-280，右栏 x 320-550
        let lines = [
            LayoutLine(text: "右栏第二行", bounds: CGRect(x: 320, y: 600, width: 200, height: 16)),
            LayoutLine(text: "左栏第一行", bounds: CGRect(x: 50, y: 700, width: 200, height: 16)),
            LayoutLine(text: "右栏第一行", bounds: CGRect(x: 320, y: 700, width: 200, height: 16)),
            LayoutLine(text: "左栏第二行", bounds: CGRect(x: 50, y: 600, width: 200, height: 16)),
            LayoutLine(text: "左栏第三行", bounds: CGRect(x: 50, y: 500, width: 200, height: 16)),
        ]
        let ordered = LayoutAnalyzer.sortReadingOrder(lines, pageWidth: 595, detectMultiColumn: true)
        let texts = ordered.map { $0.text }
        XCTAssertLessThan(texts.firstIndex(of: "左栏第三行")!, texts.firstIndex(of: "右栏第一行")!,
                          "多栏应先读完左栏再读右栏，实际：\(texts)")
    }

    func testOCRFallbackForScanPage() throws {
        let pdf = tmp.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 500, height: 180)
        let ctx = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        let attr = NSAttributedString(string: "SUMMARY TITLE", attributes: [.font: NSFont.boldSystemFont(ofSize: 36)])
        ctx.textPosition = CGPoint(x: 30, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        // 转为图像 PDF，无文本层
        let src = try PDFDocumentService.open(url: pdf)
        let img = PDFExtrasSupport.renderRGB(page: src.page(at: 0)!, dpi: 200)!
        let scan = tmp.appendingPathComponent("scan-img.pdf")
        var b2 = CGRect(x: 0, y: 0, width: 500, height: 180)
        let c2 = CGContext(scan as CFURL, mediaBox: &b2, nil)!
        c2.beginPDFPage(nil); c2.draw(img, in: b2); c2.endPDFPage(); c2.closePDF()
        let noOCR = try LayoutAnalyzer.analyze(url: scan, options: .init(useOCR: false))
        XCTAssertTrue(noOCR.allElements.isEmpty, "无文本层且不开 OCR 时无元素")
        let withOCR = try LayoutAnalyzer.analyze(url: scan, options: .init(useOCR: true))
        XCTAssertTrue(withOCR.usedOCR)
        XCTAssertTrue(withOCR.allElements.contains { $0.text.uppercased().contains("SUMMARY") }, "OCR 后应识别到文字，实际：\(withOCR.allElements.map { $0.text })")
    }
}

extension LayoutMarkdownTests {
    func testHeaderFooterDoesNotSwallowTitleInTopZone() {
        // 顶部 7% 区域的短标题（非页码）不应被误判为页眉页脚
        let lines = [
            LayoutLine(text: "年度报告", bounds: CGRect(x: 200, y: 790, width: 120, height: 24), fontSize: 20, bold: true),
            LayoutLine(text: "正文第一段内容", bounds: CGRect(x: 50, y: 400, width: 200, height: 14), fontSize: 12, bold: false),
            LayoutLine(text: "12", bounds: CGRect(x: 290, y: 10, width: 10, height: 10), fontSize: 9, bold: false),
        ]
        let (body, margin) = LayoutAnalyzerBridge.splitHeaderFooter(lines: lines, pageHeight: 842)
        XCTAssertTrue(body.contains { $0.text == "年度报告" }, "顶部短标题不应被当页眉删除")
        XCTAssertEqual(margin.map { $0.text }, ["12"], "页码仍应识别为页脚")
    }
}

extension LayoutMarkdownTests {
    func testKeyValueIDUniqueForDuplicateKeysOnSamePage() {
        let a = TabularExport.KeyValue(key: "金额", value: "100", pageIndex: 0)
        let b = TabularExport.KeyValue(key: "金额", value: "200", pageIndex: 0)
        XCTAssertNotEqual(a.id, b.id, "同页重名键 ID 必须唯一")
        let r = TabularExport.KeyValue(key: "金额", value: "100", pageIndex: 0)
        XCTAssertNotEqual(a.id, r.id)
    }
}
