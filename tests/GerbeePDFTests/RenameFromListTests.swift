// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// #18 按外部清单批量改名：CSV/TSV（UTF-8/GBK）、顺序/关键字/字段匹配、模板编号、非法字符、dry-run/撤销、对照表。
final class RenameFromListTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, lines: [String]) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        var y: CGFloat = 760
        for l in lines {
            let a = NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: 18)])
            ctx.textPosition = CGPoint(x: 50, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx); y -= 28
        }
        ctx.endPDFPage(); ctx.closePDF()
    }

    func testCSVAndTSVAndGBKAndXLSHint() throws {
        let csv = tmp.appendingPathComponent("list.csv")
        try "序号,客户,金额\n1,张三,100\n2,\"李四, 公司\",200\n".write(to: csv, atomically: true, encoding: .utf8)
        let t = try RenameFromListService.loadList(from: csv)
        XCTAssertEqual(t.headers, ["序号", "客户", "金额"])
        XCTAssertEqual(t.rows.count, 2)
        XCTAssertEqual(t.rows[1][1], "李四, 公司")

        // GBK 编码
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let gbkFile = tmp.appendingPathComponent("gbk.csv")
        try "客户,编号\n王五,001\n".write(to: gbkFile, atomically: true, encoding: gb)
        let tg = try RenameFromListService.loadList(from: gbkFile)
        XCTAssertEqual(tg.headers, ["客户", "编号"])
        XCTAssertEqual(tg.rows[0][0], "王五")

        // TSV
        let tsv = tmp.appendingPathComponent("list.tsv")
        try "名称\t页数\nA\t1\nB\t2\n".write(to: tsv, atomically: true, encoding: .utf8)
        let tt = try RenameFromListService.loadList(from: tsv)
        XCTAssertEqual(tt.headers, ["名称", "页数"])

        // XLS 提示另存为 CSV
        let xls = tmp.appendingPathComponent("list.xlsx")
        try Data("dummy".utf8).write(to: xls)
        XCTAssertThrowsError(try RenameFromListService.loadList(from: xls)) { err in
            XCTAssertTrue(err.localizedDescription.contains("另存为 CSV"))
        }
    }

    func testOrderMatchAndTemplates() throws {
        let dir = tmp.appendingPathComponent("pdfs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("a-010.pdf"), f2 = dir.appendingPathComponent("b-002.pdf")
        try Self.makePDF(f1, lines: ["A"])
        try Self.makePDF(f2, lines: ["B"])
        let list = tmp.appendingPathComponent("l.csv")
        try "客户,日期\n张三,2026-01-01\n李四,2026-02-02\n".write(to: list, atomically: true, encoding: .utf8)
        let table = try RenameFromListService.loadList(from: list)
        let opts = RenameFromListService.Options(matchMode: .order, template: "{序号:3}_{客户}", allowOCR: false)
        let items = try RenameFromListService.plan(files: [f2, f1], table: table, options: opts)
        // 文件自然排序 a-010 在前 → 第 1 行 张三
        XCTAssertEqual(items[0].originalName, "a-010.pdf")
        XCTAssertEqual(items[0].newName, "001_张三.pdf")
        XCTAssertEqual(items[1].newName, "002_李四.pdf")
        XCTAssertTrue(items[0].isReady)
        // 执行 + 撤销
        let logDir = tmp.appendingPathComponent("log")
        let r = RenameEngine.apply(items: items, logDirectory: logDir)
        XCTAssertEqual(r.results.filter { $0.success }.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("001_张三.pdf").path))
        let undo = RenameEngine.undoLast(directory: logDir)
        XCTAssertEqual(undo.restored, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f1.path))
    }

    func testKeyMatchNormalizationAndUnmatched() throws {
        let dir = tmp.appendingPathComponent("key")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("报价单-00123.pdf"), f2 = dir.appendingPathComponent("未匹配文件.pdf")
        try Self.makePDF(f1, lines: ["x"]); try Self.makePDF(f2, lines: ["y"])
        let list = tmp.appendingPathComponent("k.csv")
        try "编号,客户\n123,张大\n999,王二\n".write(to: list, atomically: true, encoding: .utf8)
        let table = try RenameFromListService.loadList(from: list)
        let opts = RenameFromListService.Options(matchMode: .key, keyColumn: "编号", template: "{客户}_{编号}", allowOCR: false)
        let items = try RenameFromListService.plan(files: [f1, f2], table: table, options: opts)
        let matched = items.first { $0.originalName.contains("00123") }
        XCTAssertEqual(matched?.newName, "张大_123.pdf", "关键匹配应忽略前导零：00123 ↔ 123")
        let unmatched = items.first { $0.originalName.contains("未匹配") }
        XCTAssertFalse(unmatched?.missingFields.isEmpty ?? true, "未匹配项应标记待确认")
        XCTAssertTrue(unmatched?.skipped ?? false)
    }

    func testFieldMatchByExtractedInvoiceNumber() throws {
        let dir = tmp.appendingPathComponent("field")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("x1.pdf")
        try Self.makePDF(f1, lines: ["发票号码：11223344", "开票日期：2026年01月01日"])
        let list = tmp.appendingPathComponent("f.csv")
        try "发票号,客户\n11223344,甲公司\n".write(to: list, atomically: true, encoding: .utf8)
        let table = try RenameFromListService.loadList(from: list)
        let opts = RenameFromListService.Options(matchMode: .field, ruleSet: .invoice, fieldColumn: "发票号",
                                                 fieldName: "发票号码", template: "{客户}_{发票号}", allowOCR: false)
        let items = try RenameFromListService.plan(files: [f1], table: table, options: opts)
        XCTAssertEqual(items.first?.newName, "甲公司_11223344.pdf")
    }

    func testDelimitedParserQuotes() {
        let table = RenameFromListService.parseDelimited("a,b,c\n1,\"x,y\",\"he said \"\"hi\"\"\"\n", delimiter: ",")
        XCTAssertEqual(table.headers, ["a", "b", "c"])
        XCTAssertEqual(table.rows[0][1], "x,y")
        XCTAssertEqual(table.rows[0][2], "he said \"hi\"")
    }
}

extension RenameFromListTests {
    func testSortByColumnAndGroupNumbering() throws {
        let dir = tmp.appendingPathComponent("group")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = ["A.pdf", "B.pdf", "C.pdf", "D.pdf"].map { dir.appendingPathComponent($0) }
        for f in files { try Data("%PDF-1.4".utf8).write(to: f) }
        // 清单乱序：按日期排序，再按客户分组编号
        let table = RenameFromListService.ListTable(headers: ["名称", "日期", "客户", "客户"], rows: [
            ["A", "2026-01-03", "乙", "乙"],
            ["B", "2026-01-01", "甲", "甲"],
            ["C", "2026-01-04", "甲", "甲"],
            ["D", "2026-01-02", "乙", "乙"],
        ])
        let opts = RenameFromListService.Options(matchMode: .order, keyColumn: "名称",
                                                 fieldColumn: "名称", fieldName: "客户",
                                                 template: "{客户}-{分组序号}-{组内序号}",
                                                 sortByColumn: "日期", groupByColumn: "客户")
        let items = try RenameFromListService.plan(files: files, table: table, options: opts)
        // 按日期排序后行顺序：B(0101 甲), D(0102 乙), A(0103 乙), C(0104 甲)
        // 文件自然排序 A,B,C,D 与排序后的行一一对应
        let names = items.map { $0.newName }
        XCTAssertEqual(names.count, 4)
        // 甲组第 1 个（第 1 行）→ 甲-1-1；乙组第 1 个（第 2 行）→ 乙-2-1；乙组第 2 个 → 乙-2-2；甲组第 2 个 → 甲-1-2
        XCTAssertEqual(names[0], "甲-1-1.pdf", "排序后第 1 行（甲）应编号 1-1，实际：\(names)")
        XCTAssertEqual(names[1], "乙-2-1.pdf", "排序后第 2 行（乙）组号 2 组内 1，实际：\(names)")
        XCTAssertEqual(names[2], "乙-2-2.pdf", "排序后第 3 行（乙）组内 2，实际：\(names)")
        XCTAssertEqual(names[3], "甲-1-2.pdf", "排序后第 4 行（甲）组内 2，实际：\(names)")
    }

    func testClipboardTSVParsing() {
        let tsv = "名称\t日期\t金额\n甲\t2026-01-01\t100.00\n乙\t2026-01-02\t200.00"
        let t = RenameFromListService.parseDelimited(tsv, delimiter: "\t")
        XCTAssertEqual(t.headers, ["名称", "日期", "金额"])
        XCTAssertEqual(t.rows.count, 2)
        XCTAssertEqual(t.rows[1][0], "乙")
    }
}
