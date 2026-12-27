// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #6 拼版增强：SheetGeometry/MarkDrawer、实时预览、裁切线/折线/套准、自动旋转、小册子 4 页/张、
/// nup/booklet 页范围、mm 输入。
final class ImpositionEnhancementTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-impo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 9)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, landscape: Bool = false) throws {
        var box = CGRect(x: 0, y: 0, width: landscape ? 800 : 595, height: landscape ? 595 : 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: "Imposition page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 40, y: box.height - 80)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testSheetGeometryCells() {
        let g = SheetGeometry(paperSize: CGSize(width: 600, height: 800), columns: 2, rows: 2, margin: 20, gap: 10)
        XCTAssertEqual(g.cellSize.width, 275, accuracy: 0.001)
        XCTAssertEqual(g.cellSize.height, 375, accuracy: 0.001)
        // slot 0 左上
        XCTAssertEqual(g.cellRect(slot: 0), CGRect(x: 20, y: 405, width: 275, height: 375))
        // slot 1 右上
        XCTAssertEqual(g.cellRect(slot: 1), CGRect(x: 305, y: 405, width: 275, height: 375))
        // slot 2 左下
        XCTAssertEqual(g.cellRect(slot: 2), CGRect(x: 20, y: 20, width: 275, height: 375))
        XCTAssertFalse(SheetGeometry(paperSize: CGSize(width: 30, height: 30), columns: 2, rows: 2, margin: 20, gap: 5).isValid)
    }

    func testBookletOrder2And4PerSheet() {
        // 2 页/张（8 页）：(8,1),(2,7),(6,3),(4,5) —— 0-based (7,0),(1,6),(5,2),(3,4)
        let two = PageLayoutService.bookletSheetSlots(sourcePageCount: 8, pagesPerSheet: 2)
        XCTAssertEqual(two.count, 4)
        XCTAssertEqual(two.map { $0.compactMap { $0 } }, [[7, 0], [1, 6], [5, 2], [3, 4]])
        // 4 页/张（8 页）：一张物理纸正反两面 → 2 条各 4 槽的纸面条目（正面/背面）
        let four = PageLayoutService.bookletSheetSlots(sourcePageCount: 8, pagesPerSheet: 4)
        XCTAssertEqual(four.count, 2)
        XCTAssertEqual(four[0].compactMap { $0 }, [7, 0, 1, 6])
        XCTAssertEqual(four[1].compactMap { $0 }, [5, 2, 3, 4])
        // 页数补足：5 页 4 页/张 → 8 逻辑页 → 2 条 4 槽条目，5 页全部出现
        let padded = PageLayoutService.bookletSheetSlots(sourcePageCount: 5, pagesPerSheet: 4)
        XCTAssertEqual(padded.count, 2)
        XCTAssertEqual(padded[0].count, 4)
        XCTAssertEqual(padded[1].count, 4)
        XCTAssertEqual(padded.flatMap { $0 }.compactMap { $0 }.sorted(), [0, 1, 2, 3, 4])
        XCTAssertTrue(padded.flatMap { $0 }.contains(where: { $0 == nil }))
    }

    func testBooklet4UpOutputAndPreviewMatch() throws {
        let out = tmp.appendingPathComponent("booklet4.pdf")
        let opts = PageLayoutService.BookletOptions(landscape: true, pagesPerSheet: 4, drawFoldLine: true, autoRotate: true)
        let padded = try PageLayoutService.makeBooklet(url: src, options: opts, outputURL: out)
        XCTAssertEqual(padded, 16, "9 页 4 页/张应补足到 16 逻辑页")
        let pv = ImpositionPreview.booklet(totalPages: 9, options: opts)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, pv.sheets.count)
        for (i, sheet) in pv.sheets.enumerated() {
            XCTAssertEqual(sheet.cells.count, 4)
            let page = doc.page(at: i)!
            XCTAssertEqual(page.bounds(for: .mediaBox).size, sheet.size)
            let text = page.string ?? ""
            // 每张纸 4 个页号都应出现（白页无）
            for cell in sheet.cells {
                if let idx = cell.pageIndex {
                    XCTAssertTrue(text.contains("Imposition page \(idx + 1)"), "第 \(i) 张应含第 \(idx + 1) 页")
                }
            }
        }
    }

    func testNUpPreviewMatchesOutputAndPageRangeAndAutoRotate() throws {
        let land = tmp.appendingPathComponent("land.pdf")
        try Self.makePDF(land, pages: 1, landscape: true)
        let opts = PageLayoutService.NUpOptions(columns: 2, rows: 1, landscape: false,
                                                gap: LengthUnit.mm.toPoints(5), margin: LengthUnit.mm.toPoints(10),
                                                drawCropMarks: true, autoRotate: true, pageIndices: [0, 1, 2])
        let out = tmp.appendingPathComponent("nup.pdf")
        try PageLayoutService.nUp(url: src, options: opts, outputURL: out)
        let pv = ImpositionPreview.nUp(totalPages: 9, options: opts)
        XCTAssertEqual(pv.pagesPerSheet, 2)
        XCTAssertEqual(pv.sheets.count, 2)
        XCTAssertEqual(pv.pageOrderText, "1, 2 | 3, —")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 595.28, height: 841.89))
        let text0 = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text0.contains("Imposition page 1"))
        XCTAssertTrue(text0.contains("Imposition page 2"))
        XCTAssertEqual(doc.page(at: 1)?.string?.contains("Imposition page 3"), true)

        // 自动旋转：横向页放入纵向格子应旋转（页面内容仍在格内，尺寸比例正确）
        let rotOut = tmp.appendingPathComponent("nup-rot.pdf")
        let rotOpts = PageLayoutService.NUpOptions(columns: 1, rows: 1, landscape: false, drawBorder: false,
                                                   autoRotate: true)
        try PageLayoutService.nUp(url: land, options: rotOpts, outputURL: rotOut)
        let rotDoc = try PDFDocumentService.open(url: rotOut)
        XCTAssertEqual(rotDoc.pageCount, 1)
        XCTAssertNotNil(rotDoc.page(at: 0))
    }

    func testMarkDrawerGeometry() {
        // 裁切线在成品区外侧、不进入成品区
        let trim = CGRect(x: 50, y: 50, width: 200, height: 100)
        let page = CGRect(x: 0, y: 0, width: 300, height: 200)
        let ctx = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(page)
        MarkDrawer.drawCropMarks(trimRect: trim, pageRect: page, context: ctx, length: 10, offset: 5)
        MarkDrawer.drawCropMarks(trimRect: CGRect(x: 50, y: 50, width: 200, height: 100), pageRect: page, context: ctx,
                                 length: 10, offset: 30, lineWidth: 3, style: .cornerAndMid)
        MarkDrawer.drawRegistrationMarks(centers: [CGPoint(x: 15, y: 15)], radius: 12, lineWidth: 1.5, context: ctx)
        MarkDrawer.drawColorBar(at: CGPoint(x: 200, y: 170), blockSize: 9, context: ctx)
        let img = ctx.makeImage()!
        let rep = NSBitmapImageRep(cgImage: img)
        // 成品区内部应为白色（无标记进入）
        var darkInside = 0
        for y in 60..<140 { for x in 60..<240 {
            if let c = rep.colorAt(x: x, y: y), c.brightnessComponent < 0.8 { darkInside += 1 }
        }}
        XCTAssertEqual(darkInside, 0, "裁切线不应进入成品区")
        // 成品区外的左下角裁切线位置应有黑色像素（视图坐标左下原点需注意 NSBitmap 左上原点：y=height-50）
        var darkOutside = 0
        for y in 0..<200 { for x in 0..<300 {
            if let c = rep.colorAt(x: x, y: y), c.brightnessComponent < 0.5 {
                let pdfY = 200 - y
                if !trim.contains(CGPoint(x: x, y: pdfY)) { darkOutside += 1 }
            }
        }}
        XCTAssertGreaterThan(darkOutside, 5, "裁切线/套准标记应绘制在成品区之外")
    }

    func testPaperParseAndMMInput() throws {
        XCTAssertEqual(PageLayoutService.parsePaperSize("a4") ?? .zero, CGSize(width: 595.28, height: 841.89))
        let mm = try XCTUnwrap(PageLayoutService.parsePaperSize("210x297mm"))
        XCTAssertEqual(mm.width, 595.28, accuracy: 0.5)
        XCTAssertEqual(mm.height, 841.89, accuracy: 0.5)
        XCTAssertNil(PageLayoutService.parsePaperSize("bogus"))
        XCTAssertEqual(LengthUnit.mm.toPoints(10), 28.3465, accuracy: 0.001)
    }
}

extension ImpositionEnhancementTests {
    func testPosterPreviewMatchesOutputGeometry() throws {
        let src = tmp.appendingPathComponent("poster-src.pdf")
        try Self.makePDF(src, pages: 1)
        let pageSize = CGSize(width: 595, height: 842)
        let opts = PageLayoutService.PosterOptions(scale: 2, drawBorder: true)
        let pv = ImpositionPreview.poster(sourceSize: pageSize, options: opts)
        XCTAssertEqual(pv.columns, 2)
        XCTAssertEqual(pv.rows, 2)
        XCTAssertEqual(pv.totalTiles, 4)
        XCTAssertEqual(pv.stepX, 595, accuracy: 0.001)
        XCTAssertEqual(pv.stepY, 842, accuracy: 0.001)
        // 第 1 块（左上）位于虚拟页顶部：(0, scaledH - tileH) = (0, 842)
        XCTAssertEqual(pv.virtualRect(tileIndex: 0), CGRect(x: 0, y: 842, width: 595, height: 842))
        // 第 4 块（右下）位于 (595, 0)
        XCTAssertEqual(pv.virtualRect(tileIndex: 3), CGRect(x: 595, y: 0, width: 595, height: 842))
        // 与实际输出页数一致
        let out = tmp.appendingPathComponent("poster-out.pdf")
        let r = try PageLayoutService.makePoster(url: src, options: opts, outputURL: out)
        XCTAssertEqual(r.columns, pv.columns)
        XCTAssertEqual(r.rows, pv.rows)
        XCTAssertEqual(r.pageCount, pv.totalTiles)
        // 自定义行列与重叠
        let custom = ImpositionPreview.poster(sourceSize: pageSize, options: .init(scale: 1.5, columns: 3, rows: 2, overlap: 10))
        XCTAssertEqual(custom.columns, 3)
        XCTAssertEqual(custom.rows, 2)
        XCTAssertEqual(custom.stepX, 595 - 10, accuracy: 0.001)
        XCTAssertEqual(custom.virtualRect(tileIndex: 1).minX, 585, accuracy: 0.001)
    }

    func testHalvePreviewMatchesOutputRects() {
        let size = CGSize(width: 400, height: 300)
        let v = ImpositionPreview.halve(sourceSize: size, vertical: true)
        XCTAssertTrue(v.vertical)
        XCTAssertEqual(v.firstRect, CGRect(x: 0, y: 0, width: 200, height: 300))
        XCTAssertEqual(v.secondRect, CGRect(x: 200, y: 0, width: 200, height: 300))
        XCTAssertEqual(v.outputSize, CGSize(width: 200, height: 300))
        let h = ImpositionPreview.halve(sourceSize: size, vertical: false)
        // 横切：第 1 页为上半页（y 从 h/2 开始），第 2 页为下半页（y=0），与 halvePages 输出顺序一致
        XCTAssertEqual(h.firstRect, CGRect(x: 0, y: 150, width: 400, height: 150))
        XCTAssertEqual(h.secondRect, CGRect(x: 0, y: 0, width: 400, height: 150))
        XCTAssertEqual(h.outputSize, CGSize(width: 400, height: 150))
    }
}


extension ImpositionEnhancementTests {
    func testBooklet4UpEightPagesOutputsTwoSheetsWithAllPages() throws {
        let src8 = tmp.appendingPathComponent("src8.pdf")
        try Self.makePDF(src8, pages: 8)
        let out = tmp.appendingPathComponent("booklet4-8.pdf")
        let opts = PageLayoutService.BookletOptions(landscape: true, pagesPerSheet: 4, drawFoldLine: true)
        let padded = try PageLayoutService.makeBooklet(url: src8, options: opts, outputURL: out)
        XCTAssertEqual(padded, 8)
        let pv = ImpositionPreview.booklet(totalPages: 8, options: opts)
        XCTAssertEqual(pv.sheets.count, 2, "8 页 4 页/张应输出正反 2 页")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2, "8 页 4 页/张应写入 2 张纸面")
        let allText = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        for i in 1...8 {
            XCTAssertTrue(allText.contains("Imposition page \(i)"), "输出应包含第 \(i) 页，实际文本：\(allText)")
        }
    }
}
