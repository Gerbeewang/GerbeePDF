// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #1 打印功能：页范围解析、缩放三档、纸张/方向/边距、另存为 PDF 结构与参数解析。
final class PrintTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 5)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, landscape: Bool = false) throws {
        var box = CGRect(x: 0, y: 0, width: landscape ? 842 : 595, height: landscape ? 595 : 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            let attr = NSAttributedString(string: "Gerbee print page \(i + 1)",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 40, y: box.height - 80)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testPageRangeParsing() throws {
        XCTAssertEqual(try PrintConfig.parsePageRange("1-3,5"), .pages([0, 1, 2, 4]))
        XCTAssertEqual(try PrintConfig.parsePageRange("all"), .all)
        XCTAssertEqual(try PrintConfig.parsePageRange("current", currentPageIndex: 2), .current(2))
        XCTAssertThrowsError(try PDFDocumentService.parsePageRanges("5-3"))
    }

    func testPageRangeResolution() throws {
        XCTAssertEqual(try PrintPreparation.resolvePages(total: 5, range: .all), [0, 1, 2, 3, 4])
        XCTAssertEqual(try PrintPreparation.resolvePages(total: 5, range: .current(3)), [3])
        XCTAssertEqual(try PrintPreparation.resolvePages(total: 5, range: .pages([4, 1, 1])), [1, 4])
        XCTAssertEqual(try PrintPreparation.resolvePages(total: 5, range: .custom("2-4")), [1, 2, 3])
        XCTAssertThrowsError(try PrintPreparation.resolvePages(total: 5, range: .current(9)))
        XCTAssertThrowsError(try PrintPreparation.resolvePages(total: 5, range: .pages([])))
        XCTAssertThrowsError(try PrintPreparation.resolvePages(total: 5, range: .custom("9-10")))
    }

    func testScalingModesLayout() {
        let source = CGSize(width: 400, height: 200)
        let paper = CGSize(width: 200, height: 200)

        let fit = PrintPreparation.layout(sourceSize: source,
                                          config: PrintConfig(scaling: .fitPage, paper: .custom, customPaperSize: paper,
                                                              orientation: .portrait, autoRotate: false))
        XCTAssertEqual(fit.scale, 0.5, accuracy: 0.001, "fitPage 应取宽高最小缩放比")

        let width = PrintPreparation.layout(sourceSize: source,
                                            config: PrintConfig(scaling: .fitWidth, paper: .custom, customPaperSize: paper,
                                                                orientation: .portrait, autoRotate: false))
        XCTAssertEqual(width.scale, 0.5, accuracy: 0.001)

        let actual = PrintPreparation.layout(sourceSize: source,
                                             config: PrintConfig(scaling: .actualSize, paper: .custom, customPaperSize: paper,
                                                                 orientation: .portrait, autoRotate: false))
        XCTAssertEqual(actual.scale, 1.0, accuracy: 0.001, "实际大小不应缩放")

        let custom = PrintPreparation.layout(sourceSize: source,
                                             config: PrintConfig(scaling: .custom, customScalePercent: 80, paper: .custom,
                                                                 customPaperSize: paper, orientation: .portrait, autoRotate: false))
        XCTAssertEqual(custom.scale, 0.8, accuracy: 0.001)
    }

    func testAutoRotateLandscapePageInPortraitPaper() {
        let source = CGSize(width: 800, height: 400)
        let paper = CGSize(width: 300, height: 400)
        let layout = PrintPreparation.layout(sourceSize: source,
                                             config: PrintConfig(scaling: .fitPage, paper: .custom, customPaperSize: paper,
                                                                 orientation: .portrait, margins: PrintMargins.uniform(10),
                                                                 autoRotate: true))
        XCTAssertTrue(layout.rotated)
        // 旋转后有效尺寸 400×800，内容区 280×380，按高度缩放 380/800 = 0.475
        XCTAssertEqual(layout.scale, 380.0 / 800.0, accuracy: 0.001)
        // 旋转后的绘制框应完全落在内容区内
        let drawn = CGRect(x: 0, y: 0, width: source.width, height: source.height).applying(layout.transform)
        XCTAssertGreaterThanOrEqual(drawn.minX, layout.contentRect.minX - 0.5)
        XCTAssertLessThanOrEqual(drawn.maxX, layout.contentRect.maxX + 0.5)
        XCTAssertGreaterThanOrEqual(drawn.minY, layout.contentRect.minY - 0.5)
        XCTAssertLessThanOrEqual(drawn.maxY, layout.contentRect.maxY + 0.5)
    }

    func testPaperOrientationAndMargins() {
        let source = CGSize(width: 595, height: 842)
        let landscape = PrintPreparation.layout(sourceSize: source,
                                                config: PrintConfig(paper: .a4, orientation: .landscape))
        XCTAssertEqual(landscape.pageSize.width, 841.89, accuracy: 0.1)
        XCTAssertEqual(landscape.pageSize.height, 595.28, accuracy: 0.1)

        let m = PrintMargins(top: 20, bottom: 30, left: 40, right: 10)
        let layout = PrintPreparation.layout(sourceSize: source, config: PrintConfig(paper: .a4, margins: m))
        XCTAssertEqual(layout.contentRect, CGRect(x: 40, y: 30, width: 595.28 - 50, height: 841.89 - 50))
    }

    func testSaveAsPDFRangeAndOrder() throws {
        let out = tmp.appendingPathComponent("out.pdf")
        let config = PrintConfig(pageRange: .pages([4, 1]), scaling: .fitPage, paper: .a5,
                                 orientation: .auto, margins: PrintMargins.uniform(12), copies: 2)
        let result = try PrintPreparation.preparePDF(url: src, config: config, outputURL: out)
        XCTAssertEqual(result.sourcePages, [1, 4])
        XCTAssertEqual(result.pageCount, 2)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("page 2"))
        XCTAssertTrue((doc.page(at: 1)?.string ?? "").contains("page 5"))
        // 纸张设为 A5 纵向（595×842 来源页在 A5 上保持纵向）
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 419.53, accuracy: 0.5)
        XCTAssertEqual(size.height, 595.28, accuracy: 0.5)
    }

    func testCustomRangeAndEncrypted() throws {
        let enc = tmp.appendingPathComponent("enc.pdf")
        try DocumentEnhancementBridge.encrypt(url: src, password: "pw", outputURL: enc)
        let out = tmp.appendingPathComponent("enc-out.pdf")
        let config = PrintConfig(pageRange: .custom("1,3-4"), scaling: .fitPage)
        XCTAssertThrowsError(try PrintPreparation.preparePDF(url: enc, config: config, outputURL: out))
        let r = try PrintPreparation.preparePDF(url: enc, config: config, outputURL: out, password: "pw")
        XCTAssertEqual(r.pageCount, 3)
        XCTAssertEqual(r.sourcePages, [0, 2, 3])
    }
}

/// 测试内最小加密辅助（不引入 PDFConvertKit 依赖时的独立实现占位）。
private enum DocumentEnhancementBridge {
    static func encrypt(url: URL, password: String, outputURL: URL) throws {
        let doc = try PDFDocumentService.open(url: url)
        let ok = doc.write(to: outputURL, withOptions: [
            .userPasswordOption: password,
            .ownerPasswordOption: password,
        ])
        guard ok else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }
}

extension PrintTests {
    func testCLIArgumentParsing() throws {
        let all = try PrintCLIArguments.parse(pageRange: nil)
        XCTAssertEqual(all.config.pageRange, .all)
        XCTAssertEqual(all.config.scaling, .fitPage)
        XCTAssertFalse(all.silent)
        XCTAssertNil(all.printerName)

        let custom = try PrintCLIArguments.parse(pageRange: "1-3,5", fit: "custom", scale: "80",
                                                 paper: "a4", margins: "10,20,30,40", copies: "3",
                                                 orientation: "landscape", autoRotate: false,
                                                 silent: true, printerName: "HP")
        XCTAssertEqual(custom.config.pageRange, .pages([0, 1, 2, 4]))
        XCTAssertEqual(custom.config.scaling, .custom)
        XCTAssertEqual(custom.config.customScalePercent, 80)
        XCTAssertEqual(custom.config.paper, .a4)
        XCTAssertEqual(custom.config.margins, PrintMargins(top: 10, bottom: 20, left: 30, right: 40))
        XCTAssertEqual(custom.config.copies, 3)
        XCTAssertEqual(custom.config.orientation, .landscape)
        XCTAssertFalse(custom.config.autoRotate)
        XCTAssertTrue(custom.silent)
        XCTAssertEqual(custom.printerName, "HP")

        let size = try PrintCLIArguments.parse(pageRange: "current", fit: "actual", paper: "595x842", margins: "5")
        XCTAssertEqual(size.config.pageRange, PrintConfig.PageRange.current(0))
        XCTAssertEqual(size.config.paper, PrintPaper.custom)
        XCTAssertEqual(size.config.customPaperSize, CGSize(width: 595, height: 842))
        XCTAssertEqual(size.config.margins, PrintMargins.uniform(5))
        XCTAssertEqual(size.config.scaling, PrintConfig.Scaling.actualSize)

        XCTAssertThrowsError(try PrintCLIArguments.parse(pageRange: nil, fit: "bogus"))
        XCTAssertThrowsError(try PrintCLIArguments.parse(pageRange: nil, paper: "bogus"))
        XCTAssertThrowsError(try PrintCLIArguments.parse(pageRange: "5-3"))
    }
}
