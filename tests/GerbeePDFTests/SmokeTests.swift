// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
@testable import PDFCoreKit
@testable import PDFCompressKit
@testable import PDFConvertKit
@testable import PDFOCRKit

final class SmokeTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 3)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 0.9, green: 0.95, blue: 1, alpha: 1))
            ctx.fill(box)
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 40, y: 100, width: 200, height: 120))
            let attr = NSAttributedString(string: "GerbeePDF page \(i + 1) search word",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 40, y: 760)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testSummaryAndSearch() throws {
        let s = try PDFDocumentService.summary(url: src)
        XCTAssertEqual(s.pageCount, 3)
        let doc = try PDFDocumentService.open(url: src)
        let hits = PDFDocumentService.search(in: doc, query: "search word")
        XCTAssertEqual(hits.count, 3)
    }

    func testMergeAndPageOrganization() throws {
        let merged = tmp.appendingPathComponent("merged.pdf")
        try PDFDocumentService.merge(inputs: [src, src], outputURL: merged)
        XCTAssertEqual(try PDFDocumentService.summary(url: merged).pageCount, 6)

        let del = tmp.appendingPathComponent("del.pdf")
        try PDFDocumentService.deletePages(url: src, pageIndices: [1], outputURL: del)
        XCTAssertEqual(try PDFDocumentService.summary(url: del).pageCount, 2)

        let rot = tmp.appendingPathComponent("rot.pdf")
        try PDFDocumentService.rotatePages(url: src, pageIndices: [0], rotation: 90, outputURL: rot)
        XCTAssertEqual(try PDFDocumentService.open(url: rot).page(at: 0)?.rotation, 90)

        let ext = tmp.appendingPathComponent("ext.pdf")
        try PDFDocumentService.extractPages(url: src, pageIndices: [2, 0], outputURL: ext)
        XCTAssertEqual(try PDFDocumentService.summary(url: ext).pageCount, 2)

        let reo = tmp.appendingPathComponent("reo.pdf")
        try PDFDocumentService.reorder(url: src, newOrder: [2, 0, 1], outputURL: reo)
        XCTAssertEqual(try PDFDocumentService.summary(url: reo).pageCount, 3)

        let images = tmp.appendingPathComponent("imgs")
        let exported = try PDFDocumentService.exportImages(url: src, options: .init(outputDirectory: images, dpi: 100, format: .png, pageIndices: [0]))
        XCTAssertEqual(exported.count, 1)
        XCTAssertEqual(exported[0].pixelWidth, 826)
    }

    func testCompressionAndConvert() throws {
        let out = tmp.appendingPathComponent("small.pdf")
        let result = try PDFCompressor.compress(.init(inputURL: src, outputURL: out, preset: .balanced))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))

        let enc = tmp.appendingPathComponent("enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        XCTAssertEqual(DocumentEnhancement.encryptionStatus(url: enc).needsPassword, true)
        let dec = tmp.appendingPathComponent("dec.pdf")
        try DocumentEnhancement.decrypt(url: enc, password: "pw", outputURL: dec)
        XCTAssertFalse(DocumentEnhancement.encryptionStatus(url: dec).needsPassword)

        let red = tmp.appendingPathComponent("red.pdf")
        try DocumentEnhancement.redact(url: src, rectsByPage: [0: [CGRect(x: 40, y: 740, width: 200, height: 40)]], outputURL: red)
        let redText = try PDFDocumentService.open(url: red).page(at: 0)?.string ?? ""
        XCTAssertFalse(redText.contains("GerbeePDF page 1"))

        let bm = tmp.appendingPathComponent("bm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "第一章", pageIndex: 0, children: [])], to: src, outputURL: bm)
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: try PDFDocumentService.open(url: bm)).count, 1)
    }

    func testOCR() throws {
        let results = try OCRService.recognize(url: src, pageIndices: [0], options: .init(languages: ["en-US"], dpi: 120))
        XCTAssertTrue(results.first?.text.contains("GerbeePDF") ?? false)
    }

    func testURLSchemeRoundTrip() {
        let paths = ["/tmp/a.pdf", "/tmp/中文 文件.png"]
        let url = GerbeeShared.URLScheme.makeURL(action: .quickMerge, paths: paths)!
        let parsed = GerbeeShared.URLScheme.parse(url)
        XCTAssertEqual(parsed?.action, .quickMerge)
        XCTAssertEqual(parsed?.paths, paths)
    }

    func testExtensionSortOrder() {
        // 验证自然排序逻辑（与扩展内实现一致）
        let names = ["file10.pdf", "file2.pdf", "file1.pdf", "scan10.png", "scan2.png"]
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        XCTAssertEqual(sorted, ["file1.pdf", "file2.pdf", "file10.pdf", "scan2.png", "scan10.png"])
    }
}
