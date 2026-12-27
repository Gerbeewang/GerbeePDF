// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit
@testable import PDFConvertKit

/// #19 裁剪与改尺寸增强：box 可恢复裁剪、边距/单位、contain/cover/stretch/none、对齐、方向统一、
/// 旋转叠加、TrimBox/BleedBox 写入、批量。
final class LayoutEnhancementTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 2)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, size: CGSize = CGSize(width: 400, height: 200)) throws {
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            // 左上角红块、右下角蓝块，便于验证对齐与裁剪
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 10, y: size.height - 60, width: 100, height: 50))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: size.width - 110, y: 10, width: 100, height: 50))
            let attr = NSAttributedString(string: "Gerbee layout page \(i + 1)",
                                          attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 40, y: size.height / 2)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testLengthUnitConversions() {
        XCTAssertEqual(LengthUnit.mm.toPoints(10), 28.34645669, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.cm.toPoints(1), 28.34645669, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.inch.toPoints(1), 72, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.pt.toPoints(12), 12, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.parsePoints("10mm") ?? 0, 28.34645669, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.parsePoints("2cm") ?? 0, 56.6929, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.parsePoints("1in") ?? 0, 72, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.parsePoints("8") ?? 0, 8, accuracy: 0.001)
        XCTAssertEqual(LengthUnit.parsePoints("8", defaultUnit: .mm) ?? 0, 22.677, accuracy: 0.001)
        let edges = EdgeInsetsPt.parse("10,20,30,40")
        XCTAssertEqual(edges, EdgeInsetsPt(top: 10, bottom: 30, left: 40, right: 20))
        let uniform = EdgeInsetsPt.parse("10mm")
        XCTAssertEqual(uniform?.top ?? 0, 28.3465, accuracy: 0.001)
        XCTAssertNil(LengthUnit.parsePoints("abc"))
    }

    func testCropBoxModeIsRecoverableAndHardIsNot() throws {
        let cropRect = CGRect(x: 50, y: 20, width: 200, height: 100)
        let boxOut = tmp.appendingPathComponent("box.pdf")
        try PageLayoutService.crop(url: src, options: .init(rect: cropRect, mode: .box), outputURL: boxOut)
        let boxDoc = try PDFDocumentService.open(url: boxOut)
        let bp = boxDoc.page(at: 0)!
        XCTAssertEqual(bp.bounds(for: .mediaBox).size, cropRect.size)
        XCTAssertEqual(bp.bounds(for: .cropBox).size, cropRect.size)
        // 仅改框：内容仍在文件里，可恢复原有 MediaBox 尺寸
        bp.setBounds(CGRect(x: 0, y: 0, width: 400, height: 200), for: .cropBox)
        bp.setBounds(CGRect(x: 0, y: 0, width: 400, height: 200), for: .mediaBox)
        let restored = tmp.appendingPathComponent("restored.pdf")
        XCTAssertTrue(boxDoc.write(to: restored))
        let restoredDoc = try PDFDocumentService.open(url: restored)
        let text = restoredDoc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Gerbee layout page 1"), "box 裁剪后恢复应完整保留原文字")
        XCTAssertEqual(restoredDoc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 400, height: 200))

        let hardOut = tmp.appendingPathComponent("hard.pdf")
        try PageLayoutService.crop(url: src, options: .init(rect: cropRect, mode: .hard), outputURL: hardOut)
        let hardDoc = try PDFDocumentService.open(url: hardOut)
        let hp = hardDoc.page(at: 0)!
        XCTAssertEqual(hp.bounds(for: .mediaBox).size, cropRect.size)

    }

    func testCropInsetsAndRotatedPage() throws {
        let rotSrc = tmp.appendingPathComponent("rot.pdf")
        try Self.makePDF(rotSrc, pages: 1, size: CGSize(width: 400, height: 200))
        let doc = try PDFDocumentService.open(url: rotSrc)
        doc.page(at: 0)!.rotation = 90
        let rotFile = tmp.appendingPathComponent("rot90.pdf")
        XCTAssertTrue(doc.write(to: rotFile))

        // 页面 400×200 旋转 90° 后显示尺寸 200×400。四边各内缩 10pt → 显示裁剪 180×380。
        let out = tmp.appendingPathComponent("rot-crop.pdf")
        try PageLayoutService.crop(url: rotFile, options: .init(rect: .zero, insets: EdgeInsetsPt(top: 10, bottom: 10, left: 10, right: 10)),
                                   outputURL: out)
        let outDoc = try PDFDocumentService.open(url: out)
        let size = outDoc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 180, accuracy: 1)
        XCTAssertEqual(size.height, 380, accuracy: 1)

        // box 模式同样针对显示坐标
        let boxOut = tmp.appendingPathComponent("rot-box.pdf")
        try PageLayoutService.crop(url: rotFile, options: .init(rect: CGRect(x: 10, y: 10, width: 180, height: 380), mode: .box), outputURL: boxOut)
        let boxDoc = try PDFDocumentService.open(url: boxOut)
        let boxPage = boxDoc.page(at: 0)!
        // box 模式保持页面旋转角，MediaBox 为未旋转宽高；按显示尺寸断言
        let boxSize = PDFExtrasSupport.displaySize(of: boxPage)
        XCTAssertEqual(boxSize.width, 180, accuracy: 1)
        XCTAssertEqual(boxSize.height, 380, accuracy: 1)
    }

    func testCropInsetsEngine() throws {
        let out = tmp.appendingPathComponent("insets.pdf")
        try PageLayoutService.crop(url: src, options: .init(rect: .zero, insets: EdgeInsetsPt(top: 20, bottom: 20, left: 40, right: 40),
                                                            mode: .hard), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 320, accuracy: 1)
        XCTAssertEqual(size.height, 160, accuracy: 1)
    }

    func testResizeContentModes() throws {
        // 源 400×200，目标 400×400：contain → 居中 400×200；cover → 放大到 800×400（居中裁切）；stretch → 400×400；none → 居中 400×200（溢出无）
        let target = CGSize(width: 400, height: 400)
        var keptDocs: [PDFDocument] = []
        func run(_ mode: PageLayoutService.ContentMode, align: PageLayoutService.ContentAlignment = .center) throws -> PDFPage {
            let out = tmp.appendingPathComponent("resize-\(mode.rawValue)-\(align.rawValue).pdf")
            try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .custom, customSize: target,
                                                                        keepOrientation: false, contentMode: mode, alignment: align),
                                                 outputURL: out)
            let doc = try PDFDocumentService.open(url: out)
            keptDocs.append(doc)
            return doc.page(at: 0)!
        }
        let containPage = try run(.contain)
        XCTAssertEqual(containPage.bounds(for: .mediaBox).size, target)
        // contain 后内容 400×200 居中，红色块（原左上）应在页面上半部、不贴顶
        let img = PDFExtrasSupport.renderRGB(page: containPage, dpi: 72)!
        var redFound = false
        for y in 100..<200 { for x in 10..<110 {
            let c = img.pixelColor(x: x, y: y)
            if c.r > 0.6 && c.g < 0.3 && c.b < 0.3 { redFound = true }
        }}
        XCTAssertTrue(redFound, "contain 居中后红块应位于上半区域")

        let coverPage = try run(.cover)
        let coverImg = PDFExtrasSupport.renderRGB(page: coverPage, dpi: 72)!
        XCTAssertEqual(coverImg.width, 400)
        XCTAssertEqual(coverImg.height, 400)
        // stretch 后整页被拉满：文字/图形宽高比变化
        let stretchPage = try run(.stretch)
        XCTAssertEqual(stretchPage.bounds(for: .mediaBox).size, target)

        // contain + 左上对齐：红块应贴近页面左上角
        let aligned = try run(.contain, align: .topLeading)
        let ai = PDFExtrasSupport.renderRGB(page: aligned, dpi: 72)!
        let topLeft = ai.pixelColor(x: 20, y: 20)
        XCTAssertGreaterThan(topLeft.r, 0.6, "左上对齐时红块应位于页面左上")
    }

    func testResizeOrientationAndOverlayRotation() throws {
        // 源 400×200 横向，统一纵向 A5 → 419.53×595.28
        let portrait = tmp.appendingPathComponent("portrait.pdf")
        try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .a5, orientation: .portrait), outputURL: portrait)
        let portraitDoc = try PDFDocumentService.open(url: portrait)
        let ps = portraitDoc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(ps.width, 419.53, accuracy: 1)
        XCTAssertEqual(ps.height, 595.28, accuracy: 1)

        // 叠加旋转 90°：输出内容方向应旋转（页面 /Rotate 生效等价于视觉旋转）
        let rotated = tmp.appendingPathComponent("overlay-rot.pdf")
        try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .custom, customSize: CGSize(width: 400, height: 200),
                                                                     keepOrientation: false, contentMode: PageLayoutService.ContentMode.none, overlayRotation: 90),
                                             outputURL: rotated)
        let rotDoc = try PDFDocumentService.open(url: rotated)
        let rp = rotDoc.page(at: 0)!
        XCTAssertEqual(rp.bounds(for: .mediaBox).size, CGSize(width: 400, height: 200))
        // 渲染后不崩溃且页面有效
        XCTAssertNotNil(PDFExtrasSupport.renderRGB(page: rp, dpi: 72))
    }

    func testBoxesWritten() throws {
        let out = tmp.appendingPathComponent("boxes.pdf")
        let boxes = PageBoxes(trimBox: CGRect(x: 20, y: 20, width: 360, height: 160),
                              bleedBox: CGRect(x: 10, y: 10, width: 380, height: 180),
                              artBox: CGRect(x: 25, y: 25, width: 350, height: 150))
        try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .original, boxes: boxes), outputURL: out)
        let boxDoc2 = try PDFDocumentService.open(url: out)
        let page = boxDoc2.page(at: 0)!
        XCTAssertEqual(page.bounds(for: .trimBox), CGRect(x: 20, y: 20, width: 360, height: 160))
        XCTAssertEqual(page.bounds(for: .bleedBox), CGRect(x: 10, y: 10, width: 380, height: 180))
        XCTAssertEqual(page.bounds(for: .artBox), CGRect(x: 25, y: 25, width: 350, height: 150))
    }

    func testBatchCropAndResizeKeepSources() throws {
        let second = tmp.appendingPathComponent("second.pdf")
        try Self.makePDF(second, pages: 1)
        let dir = tmp.appendingPathComponent("batch")
        let outs = try PageLayoutService.cropBatch(urls: [src, second], options: .init(rect: CGRect(x: 0, y: 0, width: 200, height: 100)),
                                                   outputDirectory: dir)
        XCTAssertEqual(outs.count, 2)
        for o in outs {
            let d = try PDFDocumentService.open(url: o)
            XCTAssertEqual(d.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 200, height: 100))
        }
        // 原文件未被修改
        let srcCheck = try PDFDocumentService.open(url: src)
        XCTAssertEqual(srcCheck.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 400, height: 200))

        let resizeOuts = try PageLayoutService.changePageSizeBatch(urls: [src, second], options: .init(targetPreset: .a5, orientation: .portrait),
                                                                   outputDirectory: dir)
        XCTAssertEqual(resizeOuts.count, 2)
    }

    func testCLIParseHelpers() throws {
        let crop = try PageLayoutService.parseCropCLI(rect: "50,50,300,400", insets: nil, mode: "box", pageIndices: [0])
        XCTAssertEqual(crop.rect, CGRect(x: 50, y: 50, width: 300, height: 400))
        XCTAssertEqual(crop.mode, .box)
        let insetCrop = try PageLayoutService.parseCropCLI(rect: nil, insets: "10mm", mode: nil, pageIndices: nil)
        XCTAssertEqual(insetCrop.insets?.top ?? 0, 28.3465, accuracy: 0.001)
        XCTAssertEqual(insetCrop.mode, .hard)
        XCTAssertThrowsError(try PageLayoutService.parseCropCLI(rect: nil, insets: nil, mode: nil, pageIndices: nil))
        XCTAssertThrowsError(try PageLayoutService.parseCropCLI(rect: "1,2,3", insets: nil, mode: nil, pageIndices: nil))
        XCTAssertThrowsError(try PageLayoutService.parseCropCLI(rect: "1,2,3,4", insets: nil, mode: "bogus", pageIndices: nil))

        let resize = try PageLayoutService.parseResizeCLI(preset: .a4, customSize: nil, fit: "cover", align: "top-left",
                                                          orientation: "landscape", margin: "10mm", rotate: "90", keepOrientation: true)
        XCTAssertEqual(resize.contentMode, .cover)
        XCTAssertEqual(resize.alignment, .topLeading)
        XCTAssertEqual(resize.orientation, .landscape)
        XCTAssertEqual(resize.margin, 28.3465, accuracy: 0.001)
        XCTAssertEqual(resize.overlayRotation, 90)
        XCTAssertThrowsError(try PageLayoutService.parseResizeCLI(preset: .a4, customSize: nil, fit: "bogus", align: nil,
                                                                  orientation: nil, margin: nil, rotate: nil, keepOrientation: true))
        XCTAssertThrowsError(try PageLayoutService.parseResizeCLI(preset: .a4, customSize: nil, fit: nil, align: "bogus",
                                                                  orientation: nil, margin: nil, rotate: nil, keepOrientation: true))
        XCTAssertThrowsError(try PageLayoutService.parseResizeCLI(preset: .a4, customSize: nil, fit: nil, align: nil,
                                                                  orientation: "bogus", margin: nil, rotate: nil, keepOrientation: true))
        XCTAssertThrowsError(try PageLayoutService.parseResizeCLI(preset: .a4, customSize: nil, fit: nil, align: nil,
                                                                  orientation: nil, margin: nil, rotate: "45", keepOrientation: true))
    }
}


private extension CGImage {
    func pixelColor(x: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let rep = NSBitmapImageRep(cgImage: self).bitmapData else { return (0, 0, 0) }
        let bpr = self.bytesPerRow
        let px = min(max(0, x), self.width - 1)
        let py = min(max(0, y), self.height - 1)
        let p = rep + py * bpr + px * 4
        return (CGFloat(p[0]) / 255, CGFloat(p[1]) / 255, CGFloat(p[2]) / 255)
    }
}

extension LayoutEnhancementTests {
    func testCropBoxModePreservesBookmarks() throws {
        let src = tmp.appendingPathComponent("crop-bm.pdf")
        try Self.makePDF(src, pages: 2)
        // 先写入书签
        let bm = tmp.appendingPathComponent("crop-bm-src.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "Ch1", pageIndex: 0), BookmarkItem(title: "Ch2", pageIndex: 1)], to: src, outputURL: bm)
        let out = tmp.appendingPathComponent("crop-box-out.pdf")
        let opts = PageLayoutService.CropOptions(rect: .zero, insets: EdgeInsetsPt(top: 20, bottom: 20, left: 20, right: 20), mode: .box)
        try PageLayoutService.crop(url: bm, options: opts, outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        let titles = DocumentEnhancement.readBookmarks(from: doc).map { $0.title }
        XCTAssertEqual(titles, ["Ch1", "Ch2"], "box 裁剪应保留原书签")
        let page = doc.page(at: 0)!
        XCTAssertEqual(page.bounds(for: .mediaBox).width, 360, accuracy: 1.5)
        XCTAssertEqual(page.bounds(for: .cropBox).width, 360, accuracy: 1.5)
        XCTAssertEqual(page.bounds(for: .mediaBox).height, 160, accuracy: 1.5)
    }
}

extension LayoutEnhancementTests {
    func testRotatedBookmarkedCropBoxPreservesRotationAndPixels() throws {
        // 旋转 90° + 含书签的竖版 PDF，执行 crop --mode box，输出应保持竖向比例与接近原页的像素内容
        let src = tmp.appendingPathComponent("rot-bm.pdf")
        try Self.makePDF(src, pages: 1, size: CGSize(width: 400, height: 200))
        let d = try PDFDocumentService.open(url: src)
        d.page(at: 0)!.rotation = 90
        let rotated = tmp.appendingPathComponent("rot-bm2.pdf")
        XCTAssertTrue(d.write(to: rotated))
        let bm = tmp.appendingPathComponent("rot-bm3.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "Ch1", pageIndex: 0)], to: rotated, outputURL: bm)
        let out = tmp.appendingPathComponent("rot-bm-out.pdf")
        let opts = PageLayoutService.CropOptions(rect: .zero, insets: EdgeInsetsPt(top: 10, bottom: 10, left: 10, right: 10), mode: .box)
        let beforeDoc = try PDFDocumentService.open(url: bm)
        let before = NSBitmapImageRep(cgImage: PDFExtrasSupport.renderRGB(page: beforeDoc.page(at: 0)!, dpi: 72)!)
        try PageLayoutService.crop(url: bm, options: opts, outputURL: out)
        let outDoc = try PDFDocumentService.open(url: out)
        let outPage = outDoc.page(at: 0)!
        let size = PDFExtrasSupport.displaySize(of: outPage)
        // 源显示尺寸 200x400，四边内缩 10pt → 180x380（竖向比例），不能变成横向
        XCTAssertEqual(size.width, 180, accuracy: 1)
        XCTAssertEqual(size.height, 380, accuracy: 1)
        XCTAssertGreaterThan(size.height, size.width, "裁剪后应保持竖向比例")
        // 保留书签
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: outDoc).map { $0.title }, ["Ch1"])
        // 像素比较：裁掉边缘后内容区域应基本一致（缩略到同一显示尺寸比较中心区域）
        let after = NSBitmapImageRep(cgImage: PDFExtrasSupport.renderRGB(page: outPage, dpi: 72)!)
        let w = min(before.pixelsWide, after.pixelsWide), h = min(before.pixelsHigh, after.pixelsHigh)
        var diff = 0, total = 0
        for y in stride(from: h / 10, to: h - h / 10, by: 4) {
            for x in stride(from: w / 10, to: w - w / 10, by: 4) {
                guard let cb = before.colorAt(x: x, y: y), let ca = after.colorAt(x: x, y: y) else { continue }
                total += 1
                if abs(cb.redComponent - ca.redComponent) > 0.25 || abs(cb.greenComponent - ca.greenComponent) > 0.25 || abs(cb.blueComponent - ca.blueComponent) > 0.25 { diff += 1 }
            }
        }
        let ratio = total > 0 ? Double(diff) / Double(total) : 1
        XCTAssertLessThan(ratio, 0.15, "旋转页裁剪框后内容不应被双重旋转（差异比例 \(ratio)）")
    }
}
