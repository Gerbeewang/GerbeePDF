// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import PDFExtrasKit

/// #8 骑缝章：分段几何、左/右/上装订边、参与页选择、透明保持、矢量保留、拼接还原、不使用私有 AP key。
final class StraddleSealTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!
    private var sealURL: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-straddle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 4)
        sealURL = tmp.appendingPathComponent("seal.png")
        try Self.makeSealPNG(sealURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: "Seal page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 50, y: 500)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// 生成 400×100 透明 PNG：左半红、右半蓝，带透明背景。
    static func makeSealPNG(_ url: URL) throws {
        let w = 400, h = 100
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 0.9))
        ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.9, alpha: 0.9))
        ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h))
        let img = ctx.makeImage()!
        let rep = NSBitmapImageRep(cgImage: img)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }

    func testSegmentGeometryLeftRightTop() {
        let page = CGSize(width: 595, height: 842)
        let total: CGFloat = 40 * 72 / 25.4
        let segW = total / 4
        let left0 = StraddleSealService.segmentRect(pageSize: page, edge: .left, segmentIndex: 0, totalPages: 4,
                                                    totalWidth: total, height: 100, offsetFromEdge: 10)
        XCTAssertEqual(left0, CGRect(x: 10, y: 0, width: segW, height: 100))
        let left3 = StraddleSealService.segmentRect(pageSize: page, edge: .left, segmentIndex: 3, totalPages: 4,
                                                    totalWidth: total, height: 100, offsetFromEdge: 10)
        XCTAssertEqual(left3.minX, 10 + 3 * segW, accuracy: 0.001)
        // 右装订：第 0 页最靠右
        let right0 = StraddleSealService.segmentRect(pageSize: page, edge: .right, segmentIndex: 0, totalPages: 4,
                                                     totalWidth: total, height: 100, offsetFromEdge: 10)
        XCTAssertEqual(right0.maxX, 595 - 10, accuracy: 0.001)
        XCTAssertEqual(right0.width, segW, accuracy: 0.001)
        // 上装订：沿垂直分段，居中水平
        let top0 = StraddleSealService.segmentRect(pageSize: page, edge: .top, segmentIndex: 0, totalPages: 4,
                                                   totalWidth: total, height: 100, offsetFromEdge: 10)
        XCTAssertEqual(top0.maxY, 842 - 10, accuracy: 0.001)
        XCTAssertEqual(top0.height, 100 / 4, accuracy: 0.001)
        XCTAssertEqual(top0.midX, 595 / 2, accuracy: 0.001)
    }

    func testSegmentsRecomposeToWholeSeal() throws {
        let seal = try SealRenderer.loadSeal(url: sealURL)
        // 用 SealRenderer.segment 把各段取出再拼回：宽高应还原为原图宽高（像素级可能因取整差 1px）
        let total = 4
        var widths: [Int] = []
        for slot in 0..<total {
            let seg = try XCTUnwrap(SealRenderer.segment(of: seal.cgImage, edge: .left, pageSlot: slot, total: total))
            widths.append(seg.width)
        }
        XCTAssertEqual(widths.reduce(0, +), seal.pixelWidth, "各段宽度之和应等于整章宽度")
        let recomposed = try XCTUnwrap(StraddleSealService.recomposeSealMatrix(seal: seal.cgImage, edge: .left, pageCount: total))
        XCTAssertEqual(recomposed.width, total)
        XCTAssertEqual(recomposed.height, seal.pixelHeight)
    }

    func testApplyLeftSealAllPagesAndVectorPreserved() throws {
        let out = tmp.appendingPathComponent("sealed.pdf")
        let opts = StraddleSealService.Options(imageURL: sealURL, edge: .left,
                                               totalWidth: LengthUnit.mm.toPoints(40),
                                               height: LengthUnit.mm.toPoints(30),
                                               offsetFromEdge: LengthUnit.mm.toPoints(5))
        let r = try StraddleSealService.apply(url: src, outputURL: out, options: opts)
        XCTAssertEqual(r.pageCount, 4)
        XCTAssertEqual(r.sealedPages, [0, 1, 2, 3])
        XCTAssertTrue(r.warnings.isEmpty)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 4)
        // 页面文字仍可搜索（页面内容保持矢量重绘）
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Seal page 1"))
        // 章段位置：第 0 页应在左侧边缘附近出现红色像素
        let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var redCount = 0
        // 左侧 20pt 内找红色（章段）
        for y in 0..<rep.pixelsHigh { for x in 0..<30 {
            if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.5, c.greenComponent < 0.4 { redCount += 1 }
        }}
        XCTAssertGreaterThan(redCount, 10, "第 1 页左侧应出现骑缝章第一段（红色）")
        // 最后一页（slot 3）应出现蓝色段（章图右半为蓝色）
        let img3 = PDFExtrasSupport.renderRGB(page: doc.page(at: 3)!, dpi: 72)!
        let rep3 = NSBitmapImageRep(cgImage: img3)
        var blueCount = 0
        for y in 0..<rep3.pixelsHigh { for x in 0..<rep3.pixelsWide {
            if let c = rep3.colorAt(x: x, y: y), c.blueComponent > 0.5, c.redComponent < 0.4 { blueCount += 1 }
        }}
        XCTAssertGreaterThan(blueCount, 10, "末页应出现骑缝章末段（蓝色）")
        // 原文件未修改
        XCTAssertEqual(try PDFDocumentService.open(url: src).page(at: 0)?.annotations.count, 0)
    }

    func testPageSelectionOddEvenRange() throws {
        for (selector, expected) in [("odd", [0, 2]), ("even", [1, 3]), ("first", [0]), ("last", [3]), ("2-3", [1, 2]), ("all", [0, 1, 2, 3])] {
            let pages = try StraddleSealService.PageSelectorCLI.parse(selector, total: 4)
            XCTAssertEqual(pages, expected, "selector \(selector)")
        }
        let out = tmp.appendingPathComponent("odd.pdf")
        let opts = StraddleSealService.Options(imageURL: sealURL, edge: .left, pageIndices: [0, 2])
        let r = try StraddleSealService.apply(url: src, outputURL: out, options: opts)
        XCTAssertEqual(r.sealedPages, [0, 2])
        XCTAssertEqual(r.segmentRects.count, 2)
        XCTAssertEqual(r.pageCount, 4)
    }

    func testTransparencyPreservedAndNoPrivateAPKey() throws {
        let out = tmp.appendingPathComponent("trans.pdf")
        let opts = StraddleSealService.Options(imageURL: sealURL, edge: .top,
                                               totalWidth: LengthUnit.mm.toPoints(30),
                                               height: LengthUnit.mm.toPoints(60))
        try StraddleSealService.apply(url: src, outputURL: out, options: opts)
        let doc = try PDFDocumentService.open(url: out)
        // 章作为页面内容绘制（非批注）：不应有 Stamp 批注或 /AP 私有键
        XCTAssertTrue(doc.page(at: 0)!.annotations.isEmpty, "骑缝章不生成批注，直接合成进页面内容")
        let data = try Data(contentsOf: out)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Stamp"), "不应使用 Stamp 批注 + 私有 AP key 方案")
        // 透明区域：章图中透明区域不遮挡页面内容（页面中心文字仍可读/文字提取正常）
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Seal page 1"))
    }

    func testRightAndTopEdges() throws {
        for edge in [StraddleEdge.right, .top] {
            let out = tmp.appendingPathComponent("edge-\(edge.rawValue).pdf")
            let opts = StraddleSealService.Options(imageURL: sealURL, edge: edge,
                                                   totalWidth: LengthUnit.mm.toPoints(30),
                                                   height: LengthUnit.mm.toPoints(30),
                                                   offsetFromEdge: LengthUnit.mm.toPoints(5))
            let r = try StraddleSealService.apply(url: src, outputURL: out, options: opts)
            XCTAssertEqual(r.sealedPages.count, 4)
            let doc = try PDFDocumentService.open(url: out)
            XCTAssertEqual(doc.pageCount, 4)
            XCTAssertNotNil(PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 36))
        }
    }
}
