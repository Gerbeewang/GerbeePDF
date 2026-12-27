// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #7 出血位与裁切线：尺寸换算、TrimBox/BleedBox/MediaBox、裁切后成品区一致、裁切线不进成品区、三种填充。
final class BleedTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-bleed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 2)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            ctx.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 20, y: 20, width: 120, height: 80))
            let attr = NSAttributedString(string: "Bleed test page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 40, y: 220)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testLayoutGeometry() {
        let trim = CGSize(width: 400, height: 300)
        // 不画任何标记时，扩出血尺寸严格 = 成品 + 2×出血
        let noMarks = BleedService.Options(bleed: LengthUnit.mm.toPoints(3), mode: .extend,
                                           marks: .init(cropMarks: false))
        let g0 = BleedService.layout(trimSize: trim, options: noMarks)
        let b = LengthUnit.mm.toPoints(3)
        XCTAssertEqual(g0.media.width, 400 + b * 2, accuracy: 0.001)
        XCTAssertEqual(g0.media.height, 300 + b * 2, accuracy: 0.001)
        XCTAssertEqual(g0.trimBox, CGRect(x: b, y: b, width: 400, height: 300))
        XCTAssertEqual(g0.bleedBox, g0.media)

        // 默认带裁切线：出血外再留标记区，标记完整落在 MediaBox 内且不进入出血区
        let opts = BleedService.Options(bleed: b, mode: .extend)
        let g = BleedService.layout(trimSize: trim, options: opts)
        let mark = LengthUnit.mm.toPoints(5)
        XCTAssertEqual(g.trimBox, CGRect(x: b + mark, y: b + mark, width: 400, height: 300))
        XCTAssertEqual(g.bleedBox, CGRect(x: mark, y: mark, width: 400 + b * 2, height: 300 + b * 2))
        XCTAssertEqual(g.media.width, 400 + (b + mark) * 2, accuracy: 0.001)
        let metrics = BleedService.cropMarkMetrics(markArea: mark)
        XCTAssertGreaterThanOrEqual(metrics.length, LengthUnit.mm.toPoints(3) - 0.001)
        XCTAssertLessThanOrEqual(metrics.length, LengthUnit.mm.toPoints(4) + 0.001)
        XCTAssertGreaterThanOrEqual(mark - metrics.offset - metrics.length, 0, "裁切线末端不得超出 MediaBox")
        XCTAssertLessThanOrEqual(g.trimBox.minX - (b + metrics.offset), g.bleedBox.minX + 0.001,
                                 "裁切线起点位于出血区外（即出血框之外）")
        XCTAssertGreaterThanOrEqual(mark - metrics.offset - metrics.length, 0)

        let marks = BleedService.Options(bleed: LengthUnit.mm.toPoints(3), mode: .marksOnly, markArea: LengthUnit.mm.toPoints(5))
        let gm = BleedService.layout(trimSize: trim, options: marks)
        let a = b + mark
        XCTAssertEqual(gm.trimBox, CGRect(x: a, y: a, width: 400, height: 300))
        XCTAssertEqual(gm.media.width, 400 + a * 2, accuracy: 0.001)
        XCTAssertEqual(gm.bleedBox.minX, mark, accuracy: 0.001)
    }

    func testExtendWritesBoxesAndTrimContentMatches() throws {
        let out = tmp.appendingPathComponent("extend.pdf")
        let opts = BleedService.Options(bleed: LengthUnit.mm.toPoints(3), mode: .extend, fillMode: .white,
                                        marks: .init(cropMarks: true, foldLines: true, registration: true, colorBar: true, infoText: true, foldAtMM: [50]))
        let r = try BleedService.apply(url: src, outputURL: out, options: opts)
        let b = LengthUnit.mm.toPoints(3)
        let mark = LengthUnit.mm.toPoints(5)
        let m = b + mark
        XCTAssertEqual(r.pageCount, 2)
        XCTAssertEqual(r.trimBox, CGRect(x: m, y: m, width: 400, height: 300))
        XCTAssertEqual(r.mediaBox.width, 400 + m * 2, accuracy: 0.001)
        let doc = try PDFDocumentService.open(url: out)
        let page = doc.page(at: 0)!
        XCTAssertEqual(page.bounds(for: .mediaBox).width, 400 + m * 2, accuracy: 0.5)
        let tb = page.bounds(for: .trimBox)
        XCTAssertEqual(tb.minX, m, accuracy: 0.001); XCTAssertEqual(tb.minY, m, accuracy: 0.001)
        XCTAssertEqual(tb.width, 400, accuracy: 0.001); XCTAssertEqual(tb.height, 300, accuracy: 0.001)
        XCTAssertEqual(page.bounds(for: .bleedBox).width, 400 + b * 2, accuracy: 0.5)
        XCTAssertEqual(page.bounds(for: .bleedBox).minX, mark, accuracy: 0.001)
        // 成品区文字保留
        XCTAssertTrue((page.string ?? "").contains("Bleed test page 1"))

        // 裁切到成品区后渲染：成品区内容应与原页一致（比较文字区域像素：裁剪输出 trim 区域）
        let cropped = tmp.appendingPathComponent("trimmed.pdf")
        try PageLayoutService.crop(url: out, options: .init(rect: r.trimBox, mode: .hard), outputURL: cropped)
        let croppedDoc = try PDFDocumentService.open(url: cropped)
        let cp = croppedDoc.page(at: 0)!
        XCTAssertEqual(cp.bounds(for: .mediaBox).size.width, 400, accuracy: 1)
        let img = PDFExtrasSupport.renderRGB(page: cp, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        // 红色块 (20,20,120,80) 在裁剪图中仍存在（PDF 坐标左下 → 位图左上：y 约 300-100=200..280）
        var red = 0
        for y in 200..<280 { for x in 30..<130 {
            if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.5, c.greenComponent < 0.4 { red += 1 }
        }}
        XCTAssertGreaterThan(red, 500, "裁剪到成品区后原内容应保留")
    }

    func testCropMarksStayOutsideTrim() throws {
        let out = tmp.appendingPathComponent("marks.pdf")
        let b = LengthUnit.mm.toPoints(3)
        let mark = LengthUnit.mm.toPoints(5)
        let opts = BleedService.Options(bleed: b, mode: .extend, fillMode: .white,
                                        marks: .init(cropMarks: true, registration: false), markArea: mark)
        _ = try BleedService.apply(url: src, outputURL: out, options: opts)
        let doc = try PDFDocumentService.open(url: out)
        let page = doc.page(at: 0)!
        let trim = page.bounds(for: .trimBox)
        let bleed = page.bounds(for: .bleedBox)
        let img = PDFExtrasSupport.renderRGB(page: page, dpi: 144)!
        let rep = NSBitmapImageRep(cgImage: img)
        let scale: CGFloat = 2.0
        let metrics = BleedService.cropMarkMetrics(markArea: mark)
        // 裁切线真实位置：成品区外侧 bleed + offset 起始，长度 metrics.length，方向朝 MediaBox 外侧
        // 1) 在裁切线范围内（水平裁切线沿 trim.minY，x 位于 [trim.minX-bleed-offset-length, trim.minX-bleed-offset]）必有黑色像素
        let startX = trim.minX - b - metrics.offset
        let endX = startX - metrics.length
        let lineY = Int((page.bounds(for: .mediaBox).height - trim.minY) * scale)
        var foundMark = false
        let x0 = Int((endX + 1) * scale), x1 = Int((startX - 1) * scale)
        if x0 >= 0, x1 < rep.pixelsWide, lineY >= 0, lineY < rep.pixelsHigh {
            for x in x0...x1 where (rep.colorAt(x: x, y: lineY)?.brightnessComponent ?? 1) < 0.4 {
                foundMark = true; break
            }
        }
        XCTAssertTrue(foundMark, "裁切线应在 MediaBox 内、出血区外侧，且实际可见")
        // 2) 裁切线所有像素坐标都在 MediaBox 内
        XCTAssertGreaterThanOrEqual(endX, 0)
        XCTAssertLessThanOrEqual(startX, page.bounds(for: .mediaBox).width)
        // 3) 裁切线位于出血框之外（不进入出血区，更不进入成品区）
        XCTAssertLessThanOrEqual(startX, bleed.minX + 0.01)
        // 4) 成品区内部（四角内缩 1pt 区域）不得有裁切线黑像素
        let trimTop = Int((page.bounds(for: .mediaBox).height - trim.maxY) * scale)
        let trimBottom = Int((page.bounds(for: .mediaBox).height - trim.minY) * scale)
        let trimLeft = Int(trim.minX * scale)
        let trimRight = Int(trim.maxX * scale)
        for x in stride(from: trimLeft + 2, to: min(trimLeft + 20, trimRight), by: 1) {
            for y in [trimTop + 2, trimTop + 3, trimBottom - 3, trimBottom - 2] {
                if y >= 0, y < rep.pixelsHigh, x >= 0, x < rep.pixelsWide,
                   let c = rep.colorAt(x: x, y: y) {
                    XCTAssertGreaterThan(c.brightnessComponent, 0.4, "成品区内不应出现裁切线")
                }
            }
        }
    }

    func testCropMarkLengthAndWidthGeometry() {
        // 默认 5mm 标记区：offset 1.5mm，长度 3mm（上限 4mm），线宽 0.25pt
        let m = LengthUnit.mm.toPoints(5)
        let metrics = BleedService.cropMarkMetrics(markArea: m)
        XCTAssertEqual(metrics.offset, LengthUnit.mm.toPoints(1.5), accuracy: 0.001)
        XCTAssertEqual(metrics.length, LengthUnit.mm.toPoints(3), accuracy: 0.001)
        // 8mm 标记区：长度达到上限 4mm
        let big = BleedService.cropMarkMetrics(markArea: LengthUnit.mm.toPoints(8))
        XCTAssertEqual(big.length, LengthUnit.mm.toPoints(4), accuracy: 0.001)
        // 极小标记区：长度不小于 0 且不越界
        let tiny = BleedService.cropMarkMetrics(markArea: LengthUnit.mm.toPoints(2))
        XCTAssertGreaterThanOrEqual(tiny.length, 0)
        XCTAssertLessThanOrEqual(tiny.offset + tiny.length, LengthUnit.mm.toPoints(2))
    }

    func testFillModesEdgeScaleWhite() throws {
        for fill in [BleedService.FillMode.edgeExtend, .scaleOverflow, .white] {
            let out = tmp.appendingPathComponent("fill-\(fill.rawValue).pdf")
            let opts = BleedService.Options(bleed: LengthUnit.mm.toPoints(3), mode: .extend, fillMode: fill,
                                            marks: .init(cropMarks: false))
            let r = try BleedService.apply(url: src, outputURL: out, options: opts)
            XCTAssertEqual(r.pageCount, 2)
            let doc = try PDFDocumentService.open(url: out)
            XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Bleed test page 1"))
            let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
            XCTAssertNotNil(img)
        }
    }

    func testMarksOnlyKeepsTrimSizeAndContent() throws {
        let out = tmp.appendingPathComponent("marksonly.pdf")
        let opts = BleedService.Options(bleed: LengthUnit.mm.toPoints(3), mode: .marksOnly,
                                        marks: .init(cropMarks: true), markArea: LengthUnit.mm.toPoints(8))
        let r = try BleedService.apply(url: src, outputURL: out, options: opts)
        let a = LengthUnit.mm.toPoints(8)
        XCTAssertEqual(r.trimBox, CGRect(x: a, y: a, width: 400, height: 300))
        XCTAssertEqual(r.mediaBox.width, 400 + a * 2, accuracy: 0.001)
        // 只加标记模式：出血框位于成品区外扩 bleed，裁切线在出血框外仍完整可见
        XCTAssertEqual(r.bleedBox.minX, a - LengthUnit.mm.toPoints(3), accuracy: 0.001)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Bleed test page 1"))
    }

    func testCLIParsing() throws {
        let o = try BleedService.parseCLI(bleed: "5mm", mode: "marks", fill: "scale", marks: "crop,reg,colorbar", foldAt: "105mm")
        XCTAssertEqual(o.bleed, LengthUnit.mm.toPoints(5), accuracy: 0.01)
        XCTAssertEqual(o.mode, .marksOnly)
        XCTAssertEqual(o.fillMode, .scaleOverflow)
        XCTAssertTrue(o.marks.cropMarks)
        XCTAssertTrue(o.marks.registration)
        XCTAssertTrue(o.marks.colorBar)
        XCTAssertTrue(o.marks.foldLines)
        XCTAssertEqual(o.marks.foldAtMM.first ?? 0, 105, accuracy: 0.01)
    }
}

extension BleedTests {
    func testEdgeExtendBleedStripsAdhereToTrimAndStayOutOfMarkArea() throws {
        // 原页为满版蓝色，验证左/下出血条带位于 trim 紧邻处（不是画到纸边 x=0/y=0）
        let srcFull = tmp.appendingPathComponent("full.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let c = CGContext(srcFull as CFURL, mediaBox: &box, nil)!
        c.beginPDFPage(nil)
        c.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)); c.fill(box)
        c.endPDFPage(); c.closePDF()
        let out = tmp.appendingPathComponent("full-bleed.pdf")
        let b = LengthUnit.mm.toPoints(3), mark = LengthUnit.mm.toPoints(5)
        let opts = BleedService.Options(bleed: b, mode: .extend, fillMode: .edgeExtend,
                                        marks: .init(cropMarks: true), markArea: mark)
        _ = try BleedService.apply(url: srcFull, outputURL: out, options: opts)
        let bleedDoc = try PDFDocumentService.open(url: out)
        let page = bleedDoc.page(at: 0)!
        let img = PDFExtrasSupport.renderRGB(page: page, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        let scale: CGFloat = 1.0
        let trim = page.bounds(for: .trimBox)
        let mediaH = page.bounds(for: .mediaBox).height
        // 位图坐标 (x, yTop)：yTop = mediaH - pdfY
        // 紧贴 trim 左侧 1pt：（trim.minX - 1）应为蓝色
        let midY = Int((mediaH - trim.midY) * scale)
        let xLeftInside = Int((trim.minX - 1) * scale)
        let cLeft = rep.colorAt(x: xLeftInside, y: midY)!
        XCTAssertGreaterThan(cLeft.blueComponent, 0.7, "左出血条带应紧贴成品区左侧")
        // 标记区最左（x=1）应为白纸/标记区，不应被正文蓝色污染
        let cFarLeft = rep.colorAt(x: 1, y: midY)!
        XCTAssertGreaterThan(cFarLeft.redComponent + cFarLeft.greenComponent + cFarLeft.blueComponent, 2.5,
                             "标记区最左侧不应被正文图像污染（应保持白底）")
        // 下出血条带：trim.minY - 1 应为蓝色；最底 1pt 应为白底
        let xMid = Int(trim.midX * scale)
        let cBottomInside = rep.colorAt(x: xMid, y: Int((mediaH - (trim.minY - 1)) * scale))!
        XCTAssertGreaterThan(cBottomInside.blueComponent, 0.7, "下出血条带应紧贴成品区下侧")
        let cFarBottom = rep.colorAt(x: xMid, y: rep.pixelsHigh - 2)!
        XCTAssertGreaterThan(cFarBottom.redComponent + cFarBottom.greenComponent + cFarBottom.blueComponent, 2.5,
                             "标记区最底部不应被正文图像污染")
    }

    func testScaleOverflowDoesNotSpillIntoMarkArea() throws {
        let srcFull = tmp.appendingPathComponent("full2.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let c = CGContext(srcFull as CFURL, mediaBox: &box, nil)!
        c.beginPDFPage(nil)
        c.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)); c.fill(box)
        c.endPDFPage(); c.closePDF()
        let out = tmp.appendingPathComponent("full-scale.pdf")
        let b = LengthUnit.mm.toPoints(3), mark = LengthUnit.mm.toPoints(5)
        let opts = BleedService.Options(bleed: b, mode: .extend, fillMode: .scaleOverflow,
                                        marks: .init(cropMarks: true), markArea: mark)
        _ = try BleedService.apply(url: srcFull, outputURL: out, options: opts)
        let bleedDoc = try PDFDocumentService.open(url: out)
        let page = bleedDoc.page(at: 0)!
        let img = PDFExtrasSupport.renderRGB(page: page, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        let mediaH = page.bounds(for: .mediaBox).height
        // 标记区（media 左上角 2pt 内）应为白底，不被放大图像铺满
        let cornerColor = rep.colorAt(x: 2, y: 2)!
        XCTAssertGreaterThan(cornerColor.redComponent + cornerColor.greenComponent + cornerColor.blueComponent, 2.5, "scaleOverflow 不应溢入标记区")
        // 成品区中心应为红色
        let trim = page.bounds(for: .trimBox)
        let center = rep.colorAt(x: Int(trim.midX), y: Int(mediaH - trim.midY))!
        XCTAssertGreaterThan(center.redComponent, 0.7)
    }
}
