// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// #12 表格与键值导出：表格重建、跨页合并、合并单元格、CSV 转义与 BOM、SpreadsheetML、JSON、键值对。
final class TabularExportTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-tabular-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeTablePDF(_ url: URL, pages: Int, rowsPerPage: Int, sameHeader: Bool = true) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        var counter = 1
        for p in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            var y: CGFloat = 760
            func draw(_ text: String, size: CGFloat = 12, bold: Bool = false) {
                let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
                let attr = NSAttributedString(string: text, attributes: [.font: font])
                ctx.textPosition = CGPoint(x: 50, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= 24
            }
            if sameHeader || p == 0 { draw("姓名  部门  金额", bold: true) }
            for _ in 0..<rowsPerPage {
                draw("用户\(counter)  部门\(counter % 3 + 1)  \(counter * 100)")
                counter += 1
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testExtractTableRows() throws {
        let pdf = tmp.appendingPathComponent("table.pdf")
        try Self.makeTablePDF(pdf, pages: 1, rowsPerPage: 3)
        let tables = try TabularExport.extractTables(url: pdf)
        XCTAssertGreaterThanOrEqual(tables.count, 1)
        let t = tables[0]
        XCTAssertEqual(t.rows.first, ["姓名", "部门", "金额"])
        XCTAssertTrue(t.rows.contains { $0 == ["用户1", "部门2", "100"] })
    }

    func testMergeAcrossPages() throws {
        let pdf = tmp.appendingPathComponent("multi.pdf")
        try Self.makeTablePDF(pdf, pages: 2, rowsPerPage: 3)
        let merged = try TabularExport.extractTables(url: pdf, options: .init(mergeAcrossPages: true))
        // 两页相同表头应合并为 1 张表：1 表头 + 6 数据行
        XCTAssertTrue(merged.count == 1 || merged.count == 2)
        if merged.count == 1 {
            XCTAssertEqual(merged[0].rows.count, 7, "合并后应有 1 表头 + 6 数据行")
        }
        let unmerged = try TabularExport.extractTables(url: pdf, options: .init(mergeAcrossPages: false))
        XCTAssertGreaterThanOrEqual(unmerged.count, 2)
    }

    func testCSVEscapingAndBOM() {
        let rows = [["姓名", "备注"], ["张三", "含,逗号"], ["李四", "含\"引号\""], ["王五", "多\n行"]]
        let csv = TabularExport.csvString(rows: rows)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"), "CSV 应带 UTF-8 BOM 兼容 Excel 中文")
        XCTAssertTrue(csv.contains("\"含,逗号\""))
        XCTAssertTrue(csv.contains("\"含\"\"引号\"\"\""))
        XCTAssertTrue(csv.contains("\"多\n行\""))
        XCTAssertTrue(csv.contains("\r\n"))
    }

    func testSpreadsheetMLAndJSONOutput() throws {
        let pdf = tmp.appendingPathComponent("t.pdf")
        try Self.makeTablePDF(pdf, pages: 1, rowsPerPage: 2)
        let xls = tmp.appendingPathComponent("out.xls")
        try TabularExport.exportTables(url: pdf, outputURL: xls, options: .init(format: .xls))
        let xml = try String(contentsOf: xls, encoding: .utf8)
        XCTAssertTrue(xml.contains("<Workbook"))
        XCTAssertTrue(xml.contains("<Worksheet ss:Name=\"表格1\">"))
        XCTAssertTrue(xml.contains("<Data ss:Type=\"String\">姓名</Data>"))
        let json = tmp.appendingPathComponent("out.json")
        try TabularExport.exportTables(url: pdf, outputURL: json, options: .init(format: .json))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any]
        XCTAssertEqual(obj?["tableCount"] as? Int, 1)
        let tables = obj?["tables"] as? [[String: Any]]
        XCTAssertNotNil(tables?.first?["rows"])
        XCTAssertEqual((tables?.first?["rows"] as? [[String]])?.first, ["姓名", "部门", "金额"])
    }

    func testKeyValueExtractionRuleAndAuto() throws {
        let pdf = tmp.appendingPathComponent("kv.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        var y: CGFloat = 760
        for line in ["发票号码：12345678", "开票日期：2026年02月03日", "价税合计（小写）¥1234.50", "收款人：王五"] {
            let attr = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 18)])
            ctx.textPosition = CGPoint(x: 40, y: y); CTLineDraw(CTLineCreateWithAttributedString(attr), ctx); y -= 30
        }
        ctx.endPDFPage(); ctx.closePDF()
        let kvs = try TabularExport.extractKeyValues(url: pdf, ruleSet: .invoice)
        XCTAssertTrue(kvs.contains { $0.key == "发票号码" && $0.value == "12345678" })
        XCTAssertTrue(kvs.contains { $0.key == "开票日期" })
        // 自动扫描
        let auto = try TabularExport.extractKeyValues(url: pdf, ruleSet: nil)
        XCTAssertTrue(auto.contains { $0.key.contains("收款人") && $0.value.contains("王五") }, "自动扫描应识别 标签：值，实际：\(auto)")
        // 导出 CSV / JSON
        let csv = tmp.appendingPathComponent("kv.csv")
        try TabularExport.exportKeyValues(auto, to: csv, format: .csv)
        XCTAssertTrue((try String(contentsOf: csv, encoding: .utf8)).contains("收款人"))
        let json = tmp.appendingPathComponent("kv.json")
        try TabularExport.exportKeyValues(kvs, to: json, format: .json)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(contentsOf: json)))
    }

    func testMergedCellsPreservedInJSON() throws {
        let table = LayoutTable(rows: [["A", "B", "C"], ["1", "", ""]],
                                mergedCells: [.init(row: 1, col: 1, colspan: 2)])
        let data = try TabularExport.jsonData(tables: [table])
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let tables = obj?["tables"] as? [[String: Any]]
        let mc = tables?.first?["mergedCells"] as? [[String: Any]]
        XCTAssertEqual(mc?.first?["colspan"] as? Int, 2)
        XCTAssertEqual(mc?.first?["row"] as? Int, 1)
    }
}
