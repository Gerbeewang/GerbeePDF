// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #16 发票识别与拼版：类型识别、字段提取、金额合计、自动旋转、排序、拼版几何与汇总。
final class InvoiceServiceTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-invoice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeInvoice(_ url: URL, kindText: String, number: String, date: String, amount: String,
                            size: CGSize = CGSize(width: 595, height: 396)) throws {
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        func draw(_ t: String, y: CGFloat, size: CGFloat = 14) {
            let a = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: size)])
            ctx.textPosition = CGPoint(x: 30, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
        }
        draw(kindText, y: size.height - 40, size: 22)
        draw("发票号码：\(number)", y: size.height - 80)
        draw("开票日期：\(date)", y: size.height - 110)
        draw("价税合计（小写）¥\(amount)", y: size.height - 140)
        draw("销售方名称：测试商户", y: size.height - 170)
        draw("购买方名称：测试公司", y: size.height - 200)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    func testRecognizeTypesAndFields() throws {
        let a = tmp.appendingPathComponent("a.pdf")
        try Self.makeInvoice(a, kindText: "增值税专用发票", number: "11112222", date: "2026年01月15日", amount: "1000.00")
        let b = tmp.appendingPathComponent("b.pdf")
        try Self.makeInvoice(b, kindText: "电子发票（普通发票）", number: "33334444", date: "2026-02-20", amount: "2500.50")
        let c = tmp.appendingPathComponent("c.pdf")
        try Self.makeInvoice(c, kindText: "航空运输电子客票行程单", number: "55556666", date: "2026/03/05", amount: "880.00")
        let infos = try InvoiceService.recognize(urls: [a, b, c])
        XCTAssertEqual(infos.count, 3)
        XCTAssertEqual(infos[0].kind, .vatSpecial)
        XCTAssertEqual(infos[0].invoiceNumber, "11112222")
        XCTAssertEqual(infos[0].date, "2026-01-15")
        XCTAssertEqual(infos[0].amount ?? 0, 1000.0, accuracy: 0.01)
        XCTAssertEqual(infos[1].kind, .electronic)
        XCTAssertEqual(infos[1].amount ?? 0, 2500.5, accuracy: 0.01)
        XCTAssertEqual(infos[2].kind, .itinerary)
        XCTAssertEqual(infos[2].date, "2026-03-05")
        XCTAssertGreaterThan(infos[0].confidence, 0.5)
    }

    func testPackAutoRotateSortAndSummary() throws {
        let a = tmp.appendingPathComponent("a.pdf")
        let b = tmp.appendingPathComponent("b.pdf")
        // 两个横向发票
        try Self.makeInvoice(a, kindText: "增值税普通发票", number: "A0000001", date: "2026-01-01", amount: "100.00", size: CGSize(width: 800, height: 400))
        try Self.makeInvoice(b, kindText: "增值税普通发票", number: "B0000002", date: "2026-02-01", amount: "300.00", size: CGSize(width: 800, height: 400))
        let out = tmp.appendingPathComponent("packed.pdf")
        let opts = InvoiceService.PackOptions(perSheet: 2, paperSize: CGSize(width: 595.28, height: 841.89),
                                              landscape: false, sort: .amount, showSummary: true)
        let r = try InvoiceService.pack(urls: [a, b], outputURL: out, options: opts)
        XCTAssertEqual(r.invoiceCount, 2)
        XCTAssertEqual(r.sheetCount, 1)
        XCTAssertEqual(r.totalAmount, 400.0, accuracy: 0.01)
        // 按金额从大到小：B(300) 在前
        XCTAssertEqual(r.invoices.first?.invoiceNumber, "B0000002")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 595.28, height: 841.89))
        let text = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("B0000002") || text.contains("300"), "拼版页应有发票标签/汇总")
        XCTAssertTrue(text.contains("总计") || text.contains("400"), "应包含金额汇总，实际：\(text.prefix(200))")
        // 横向发票自动旋转后内容应落在竖向单元格（2 格）：渲染不崩溃
        XCTAssertNotNil(PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72))
    }

    func testPackMultipleSheetsAndLandscapePaper() throws {
        let urls = (0..<5).map { i -> URL in
            let u = tmp.appendingPathComponent("inv\(i).pdf")
            try? Self.makeInvoice(u, kindText: "电子发票", number: "N000000\(i)", date: "2026-0\(i % 9 + 1)-01", amount: "\(100 * (i + 1)).00")
            return u
        }
        let out = tmp.appendingPathComponent("packed2.pdf")
        let opts = InvoiceService.PackOptions(perSheet: 4, paperSize: CGSize(width: 595.28, height: 841.89), landscape: true)
        let r = try InvoiceService.pack(urls: urls, outputURL: out, options: opts)
        XCTAssertEqual(r.invoiceCount, 5)
        XCTAssertEqual(r.sheetCount, 2, "5 张 4 页/张 → 2 张纸")
        XCTAssertEqual(r.totalAmount, 1500.0, accuracy: 0.01)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 841.89, height: 595.28))
        XCTAssertEqual(InvoiceService.PackOptions(perSheet: 6).grid.columns, 2)
        XCTAssertEqual(InvoiceService.PackOptions(perSheet: 6).grid.rows, 3)
    }
}
