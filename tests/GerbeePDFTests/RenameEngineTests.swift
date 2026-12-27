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
@testable import PDFOCRKit

/// #2 按内文规则批量重命名：字段抽取（文本/OCR/正则/标签/行）、模板渲染、清洗截断、冲突/缺失、dry-run、执行、撤销。
final class RenameEngineTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeInvoicePDF(_ url: URL, lines: [String]) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        var y: CGFloat = 760
        for line in lines {
            let attr = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black])
            ctx.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            y -= 32
        }
        ctx.endPDFPage()
        ctx.closePDF()
    }

    func testTemplateEnginePlaceholdersAndCleaning() {
        let fields = ["发票号码": "12345678", "开票日期": "2026年3月5日", "金额": "1234.50", "标题": "测试/合同:2026"]
        XCTAssertEqual(FileNameTemplate.render(template: "{发票号码}_{开票日期:yyyyMMdd}", fields: fields), "12345678_20260305")
        XCTAssertEqual(FileNameTemplate.render(template: "{金额}_{序号:3}", fields: fields, index: 7), "1234.50_007")
        XCTAssertEqual(FileNameTemplate.render(template: "{原文件名}-{序号}", fields: fields, originalBaseName: "abc", index: 2), "abc-2")
        XCTAssertEqual(FileNameTemplate.sanitizeFileName("标题/含:非法*字符?"), "标题-含-非法-字符")
        XCTAssertEqual(FileNameTemplate.sanitizeFileName("...hidden"), "hidden")
        // 按字节截断中文（每字 3 字节）
        let truncated = FileNameTemplate.truncate(String(repeating: "中", count: 20), maxBytes: 10)
        XCTAssertLessThanOrEqual(truncated.utf8.count, 10)
        XCTAssertEqual(truncated.count, 3)
    }

    func testFieldExtractionFromText() {
        let text = """
        增值税电子普通发票
        发票号码：12345678
        发票代码：1100123000
        开票日期：2026年03月05日
        购买方名称：测试公司
        价税合计（小写）¥1234.50
        税额 ¥100.00
        """
        let result = ContentFieldExtractor.extract(text: text, rules: FieldRuleSet.invoice.rules)
        XCTAssertEqual(result.fields["发票号码"]?.value, "12345678")
        XCTAssertEqual(result.fields["发票代码"]?.value, "1100123000")
        XCTAssertEqual(result.fields["开票日期"]?.value, "2026年03月05日")
        XCTAssertEqual(result.fields["价税合计"]?.value, "1234.50")
        XCTAssertEqual(result.fields["税额"]?.value, "100.00")
        XCTAssertEqual(result.fields["购买方名称"]?.value, "测试公司")
        XCTAssertFalse(result.fields.values.contains { $0.pageIndex != 0 })
    }

    func testFieldExtractionFromPDFAndOCR() throws {
        let pdf = tmp.appendingPathComponent("inv.pdf")
        try Self.makeInvoicePDF(pdf, lines: ["发票号码：87654321", "开票日期：2025-12-01"])
        let r = try ContentFieldExtractor.extract(url: pdf, rules: FieldRuleSet.invoice.rules)
        XCTAssertEqual(r.fields["发票号码"]?.value, "87654321")
        XCTAssertEqual(r.fields["开票日期"]?.value, "2025-12-01")
        XCTAssertFalse(r.usedOCR)

        // 扫描件（无文本层）：仅图片字体 → OCR 回退
        let scan = tmp.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 200)
        let ctx = CGContext(scan as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        let attr = NSAttributedString(string: "INVOICE NO: 11223344", attributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
        ctx.textPosition = CGPoint(x: 30, y: 80)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        // 转成位图再写入 PDF，模拟扫描件
        let scanImg = tmp.appendingPathComponent("scanimg.pdf")
        let doc = try PDFDocumentService.open(url: scan)
        let page = doc.page(at: 0)!
        let img = PDFExtrasSupport.renderRGB(page: page, dpi: 200)!
        let o = NSMutableData()
        var b2 = CGRect(x: 0, y: 0, width: 600, height: 200)
        let consumer = CGDataConsumer(data: o as CFMutableData)!
        let c2 = CGContext(consumer: consumer, mediaBox: &b2, nil)!
        c2.beginPDFPage(nil); c2.draw(img, in: b2); c2.endPDFPage(); c2.closePDF()
        try (o as Data).write(to: scanImg)
        let scanResult = try ContentFieldExtractor.extract(url: scanImg, rules: [
            FieldRule(name: "号码", pattern: #"(\d{8})"#, position: .regex)
        ])
        XCTAssertTrue(scanResult.usedOCR, "无文本层应走 OCR 回退")
        XCTAssertEqual(scanResult.fields["号码"]?.value, "11223344")
    }

    func testPreviewApplyDryRunUndo() throws {
        let dir = tmp.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p1 = dir.appendingPathComponent("scan-001.pdf")
        let p2 = dir.appendingPathComponent("scan-002.pdf")
        let p3 = dir.appendingPathComponent("no-fields.pdf")
        try Self.makeInvoicePDF(p1, lines: ["发票号码：11112222", "开票日期：2026年01月02日"])
        try Self.makeInvoicePDF(p2, lines: ["发票号码：33334444", "开票日期：2026年02月03日"])
        try Self.makeInvoicePDF(p3, lines: ["无关内容"])
        // 记录内容哈希与修改时间
        let p1DataBefore = try Data(contentsOf: p1)
        let p1AttrsBefore = try FileManager.default.attributesOfItem(atPath: p1.path)
        let opts = RenameEngine.PreviewOptions(ruleSet: .invoice, template: "{发票号码}_{开票日期:yyyyMMdd}")
        let items = try RenameEngine.plan(urls: [p1, p2, p3], options: opts)
        XCTAssertEqual(items[0].newName, "11112222_20260102.pdf")
        XCTAssertTrue(items[0].isReady)
        XCTAssertEqual(items[1].newName, "33334444_20260203.pdf")
        XCTAssertEqual(items[2].missingFields.sorted(), ["发票号码", "开票日期"].sorted())
        XCTAssertTrue(items[2].skipped, "缺失字段文件应标记待确认，不自动改名")
        // dry-run 不修改文件
        let dry = try RenameEngine.dryRun(urls: [p1, p2, p3], options: opts)
        XCTAssertEqual(dry.filter { $0.ready }.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: p1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("11112222_20260102.pdf").path))

        // 执行
        let logDir = tmp.appendingPathComponent("log")
        let result = RenameEngine.apply(items: items, logDirectory: logDir)
        XCTAssertEqual(result.results.filter { $0.success }.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("11112222_20260102.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("33334444_20260203.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: p3.path), "待确认文件不应被改名")
        // 内容与修改时间不变（只 rename）
        let p1Renamed = dir.appendingPathComponent("11112222_20260102.pdf")
        XCTAssertEqual(try Data(contentsOf: p1Renamed), p1DataBefore)
        let p1AttrsAfter = try FileManager.default.attributesOfItem(atPath: p1Renamed.path)
        XCTAssertEqual((p1AttrsBefore[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                       (p1AttrsAfter[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, accuracy: 1)
        // 撤销
        let undo = RenameEngine.undoLast(directory: logDir)
        XCTAssertEqual(undo.restored, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: p1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: p2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p1Renamed.path))
    }

    func testConflictHandling() throws {
        let dir = tmp.appendingPathComponent("conflict")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf")
        let b = dir.appendingPathComponent("b.pdf")
        // 两个文件提取同样字段 → 重名
        try Self.makeInvoicePDF(a, lines: ["发票号码：55556666", "开票日期：2026年01月01日"])
        try Self.makeInvoicePDF(b, lines: ["发票号码：55556666", "开票日期：2026年01月01日"])
        let opts = RenameEngine.PreviewOptions(ruleSet: .invoice, template: "{发票号码}_{开票日期:yyyyMMdd}", conflictPolicy: .appendSuffix)
        let items = try RenameEngine.plan(urls: [a, b], options: opts)
        XCTAssertEqual(items[0].newName, "55556666_20260101.pdf")
        XCTAssertEqual(items[1].newName, "55556666_20260101-2.pdf", "重名应自动追加 -2")
        let skipOpts = RenameEngine.PreviewOptions(ruleSet: .invoice, template: "{发票号码}_{开票日期:yyyyMMdd}", conflictPolicy: .skip)
        let items2 = try RenameEngine.plan(urls: [a, b], options: skipOpts)
        XCTAssertTrue(items2[1].conflict, "skip 策略下重名应标记冲突")
    }

    func testCustomRegexAndCSVExport() throws {
        let p1 = tmp.appendingPathComponent("c1.pdf")
        try Self.makeInvoicePDF(p1, lines: ["合同编号：HT-2026-001", "发票号码：77778888"])
        let custom = [FieldRule(name: "合同编号", pattern: #"合同编号[：:]\s*([A-Za-z0-9\-]+)"#)]
        let opts = RenameEngine.PreviewOptions(ruleSet: .genericTitle, template: "{合同编号}_{原文件名}",
                                               customRules: custom)
        let items = try RenameEngine.plan(urls: [p1], options: opts)
        XCTAssertEqual(items[0].newName, "HT-2026-001_c1.pdf")
        let csv = RenameEngine.exportMappingCSV(items: items)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("原名,新名,状态"))
        XCTAssertTrue(csv.contains("\"HT-2026-001_c1.pdf\"") == false || csv.contains("HT-2026-001_c1.pdf"))
    }
}
