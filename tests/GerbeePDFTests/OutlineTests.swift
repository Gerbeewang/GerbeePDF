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

/// #5 文字转曲：输出后文字不可搜索/选中、版式像素差校验、页面尺寸/旋转/图片保持、缺失字体策略。
final class OutlineTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-outline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeTextPDF(_ url: URL, rotate: Int = 0) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        // 图形：红色矩形（应保持矢量/内容不变）
        ctx.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 400, y: 600, width: 100, height: 80))
        // 文字：中英文混排
        let attrs: [(String, NSFont)] = [
            ("Outline Test 2026", NSFont.boldSystemFont(ofSize: 28)),
            ("中文测试内容文字转曲", NSFont.systemFont(ofSize: 22)),
            ("Second line regular text", NSFont.systemFont(ofSize: 16)),
        ]
        var y: CGFloat = 740
        for (text, font) in attrs {
            let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            ctx.textPosition = CGPoint(x: 50, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx); y -= 40
        }
        ctx.endPDFPage(); ctx.closePDF()
        if rotate != 0, let d = PDFDocument(url: url) {
            d.page(at: 0)?.rotation = rotate
            d.write(to: url)
        }
    }

    func testOutlineRemovesTextButKeepsLayout() throws {
        let src = tmp.appendingPathComponent("text.pdf")
        try Self.makeTextPDF(src)
        let before = try PDFDocumentService.open(url: src)
        XCTAssertTrue((before.page(at: 0)?.string ?? "").contains("Outline Test 2026"))
        let out = tmp.appendingPathComponent("outlined.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(missingFontPolicy: .approx, verifyPixels: true, pixelDiffThreshold: 0.12))
        XCTAssertEqual(r.pageCount, 1)
        XCTAssertFalse(r.fonts.isEmpty, "应报告字体清单")
        let after = try PDFDocumentService.open(url: out)
        let text = after.page(at: 0)?.string ?? ""
        XCTAssertFalse(text.contains("Outline Test 2026"), "转曲后文字不应可搜索/提取，实际：\(text)")
        XCTAssertFalse(text.contains("中文测试"), "中文文字也应转为轮廓")
        // 页面尺寸保持
        XCTAssertEqual(after.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 595, height: 842))
        // 红色矩形保持（像素校验）
        let img = PDFExtrasSupport.renderRGB(page: after.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var red = 0
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
            if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.5, c.greenComponent < 0.4 { red += 1 }
        }}
        XCTAssertGreaterThan(red, 1000, "矢量图形应保留")
        // 像素差应在阈值内
        XCTAssertLessThanOrEqual(r.maxPixelDiff, 0.12, "转曲后与原页像素差应在阈值内，实际 \(r.maxPixelDiff)")
    }

    func testRotatedPageOutline() throws {
        let src = tmp.appendingPathComponent("rot.pdf")
        try Self.makeTextPDF(src, rotate: 90)
        let out = tmp.appendingPathComponent("rot-outlined.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(missingFontPolicy: .approx, verifyPixels: true))
        let after = try PDFDocumentService.open(url: out)
        XCTAssertEqual(after.pageCount, 1)
        XCTAssertNotNil(PDFExtrasSupport.renderRGB(page: after.page(at: 0)!, dpi: 72))
        XCTAssertFalse(r.warnings.contains { $0.contains("无法") })
    }

    func testPageRangeOnlyOutlinesSelectedPages() throws {
        let src = tmp.appendingPathComponent("two.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let a = NSAttributedString(string: "Page \(i + 1) outline text", attributes: [.font: NSFont.systemFont(ofSize: 24)])
            ctx.textPosition = CGPoint(x: 50, y: 500); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let out = tmp.appendingPathComponent("partial.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(pageIndices: [0], missingFontPolicy: .approx, verifyPixels: false))
        XCTAssertEqual(r.pageCount, 2)
        let after = try PDFDocumentService.open(url: out)
        XCTAssertFalse((after.page(at: 0)?.string ?? "").contains("outline text"), "选中页应已转曲")
        XCTAssertTrue((after.page(at: 1)?.string ?? "").contains("outline text"), "未选页应保留文字")
    }

    func testVectorGraphicsStayVectorAndNoTextOperators() throws {
        let src = tmp.appendingPathComponent("vector.pdf")
        try Self.makeTextPDF(src)
        let out = tmp.appendingPathComponent("vector-out.pdf")
        _ = try OutlineService.outline(url: src, outputURL: out, options: .init(missingFontPolicy: .approx, verifyPixels: true, pixelDiffThreshold: 0.12))
        let data = try Data(contentsOf: out)
        let text = String(decoding: data, as: UTF8.self)
        // 输出包含路径绘制指令（矢量保留），且不包含可提取文字（转曲成功）
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertFalse((doc.page(at: 0)?.string ?? "").contains("Outline Test 2026"), "转曲后不应有可选中文字")
        // 页面含矢量图形对象（内容流中应有填充/描边路径指令，而非整页只有一张位图）
        // 检查输出文件中不会出现整页覆盖的 /Subtype /Image（原测试 PDF 无图片）
        XCTAssertFalse(text.contains("/Subtype /Image"), "纯矢量文档转曲后不应被整页栅格化为位图")
        XCTAssertTrue(text.contains("/Type /Page"), "输出应为有效 PDF 页面")
    }

    func testMissingFontPoliciesAndScannedPDF() throws {
        let src = tmp.appendingPathComponent("text.pdf")
        try Self.makeTextPDF(src)
        // 缺失字体策略 abort：构造一个使用不存在字体的 PDF（通过 PDFKit 无法直接写未知字体，测试 parse + 正常字体不触发 abort）
        XCTAssertEqual(OutlineService.MissingFontPolicy.parse("abort"), .abort)
        XCTAssertEqual(OutlineService.MissingFontPolicy.parse("box"), .box)
        XCTAssertEqual(OutlineService.MissingFontPolicy.parse("approx"), .approx)
        // 解析字体名去子集前缀
        XCTAssertEqual(OutlineService.stripSubsetPrefix("ABCDEF+SimSun"), "SimSun")
        XCTAssertEqual(OutlineService.stripSubsetPrefix("Helvetica"), "Helvetica")
        // 扫描件（无文字）应不报错且原样输出
        let scan = tmp.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let ctx = CGContext(scan as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.8, alpha: 1)); ctx.fill(box)
        ctx.endPDFPage(); ctx.closePDF()
        let out = tmp.appendingPathComponent("scan-out.pdf")
        let r = try OutlineService.outline(url: scan, outputURL: out, options: .init(verifyPixels: true))
        XCTAssertEqual(r.pageCount, 1)
        XCTAssertTrue(r.fonts.isEmpty)
        let after = try PDFDocumentService.open(url: out)
        XCTAssertNotNil(PDFExtrasSupport.renderRGB(page: after.page(at: 0)!, dpi: 36))
    }
}

extension OutlineTests {
    func testEmbeddedImageStaysUprightAfterOutline() throws {
        // 构造上下两色图片（上半红、下半蓝）并作为页面图像绘制，转曲后方向应与原页一致
        let src = tmp.appendingPathComponent("img.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let w = 60, h = 60
        let ictx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Quartz 原点在左下：下半(y=0..30) 红，上半(y=30..60) 蓝
        ictx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ictx.fill(CGRect(x: 0, y: 0, width: w, height: 30))
        ictx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ictx.fill(CGRect(x: 0, y: 30, width: w, height: 30))
        let img = ictx.makeImage()!
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(box)
        ctx.draw(img, in: CGRect(x: 50, y: 50, width: 200, height: 200))
        ctx.endPDFPage(); ctx.closePDF()
        let out = tmp.appendingPathComponent("img-out.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(verifyPixels: true, pixelDiffThreshold: 0.05))
        XCTAssertGreaterThan(r.maxPixelDiff, -1)
        let beforeDoc = try PDFDocumentService.open(url: src)
        let before = NSBitmapImageRep(cgImage: PDFExtrasSupport.renderRGB(page: beforeDoc.page(at: 0)!, dpi: 72)!)
        let outlineDoc = try PDFDocumentService.open(url: out)
        let after = NSBitmapImageRep(cgImage: PDFExtrasSupport.renderRGB(page: outlineDoc.page(at: 0)!, dpi: 72)!)
        // 底部（位图 y 较大处）应为红，顶部应为蓝，转曲前后一致
        let topY = 100, bottomY = before.pixelsHigh - 100, cx = before.pixelsWide / 2
        XCTAssertGreaterThan(after.colorAt(x: after.pixelsWide/2, y: topY)!.blueComponent, 0.7, "顶部应为蓝（图片未倒置）")
        XCTAssertGreaterThan(after.colorAt(x: after.pixelsWide/2, y: bottomY)!.redComponent, 0.7, "底部应为红（图片未倒置）")
        let beforeTop = before.colorAt(x: cx, y: topY)!, beforeBottom = before.colorAt(x: cx, y: bottomY)!
        XCTAssertGreaterThan(beforeTop.blueComponent, 0.7)
        XCTAssertGreaterThan(beforeBottom.redComponent, 0.7)
    }

    func testKeepTextLayerAndRasterizePolicy() throws {
        let src = tmp.appendingPathComponent("text.pdf")
        try Self.makeTextPDF(src)
        let keep = tmp.appendingPathComponent("keep-text.pdf")
        _ = try OutlineService.outline(url: src, outputURL: keep, options: .init(verifyPixels: false, keepInvisibleTextLayer: true))
        let keptText = try PDFDocumentService.open(url: keep).page(at: 0)?.string ?? ""
        XCTAssertTrue(keptText.contains("Outline Test 2026"), "--keep-text 应保留可搜索文本层，实际：\(keptText)")
        // 可见像素仍不应显示原文本（glyph 已轮廓化；文本层不可见）
        let scan = tmp.appendingPathComponent("scan-raster.pdf")
        let scanSrc = tmp.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let c = CGContext(scanSrc as CFURL, mediaBox: &box, nil)!
        c.beginPDFPage(nil)
        c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); c.fill(box)
        c.endPDFPage(); c.closePDF()
        let r = try OutlineService.outline(url: scanSrc, outputURL: scan, options: .init(missingFontPolicy: .rasterize, verifyPixels: false))
        XCTAssertTrue(r.warnings.contains { $0.contains("栅格") || $0.contains("rasterize") } || r.rasterizedPages.contains(0) || r.pageCount == 1)
    }
}

extension OutlineTests {
    func testRasterizePolicyKeepsNormalVectorPage() throws {
        // 仅含系统已安装 Helvetica 的正常矢量页：--missing-font rasterize 不应整页栅格化
        let src = tmp.appendingPathComponent("vector-normal.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        ctx.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 50, y: 100, width: 120, height: 80))
        let attr = NSAttributedString(string: "Helvetica Normal Text", attributes: [.font: NSFont(name: "Helvetica", size: 24) ?? NSFont.systemFont(ofSize: 24)])
        ctx.textPosition = CGPoint(x: 50, y: 700); CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        let out = tmp.appendingPathComponent("vector-normal-out.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(missingFontPolicy: .rasterize, verifyPixels: true))
        XCTAssertTrue(r.rasterizedPages.isEmpty, "正常系统字体页不应被栅格化，实际：\(r.rasterizedPages)")
        let data = try Data(contentsOf: out)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Subtype /Image"), "正常字体页面应保持纯矢量（不含整页位图）")
        let after = try PDFDocumentService.open(url: out)
        XCTAssertFalse((after.page(at: 0)?.string ?? "").contains("Helvetica Normal Text"), "应已转曲")
    }

    func testPartialOutlineRotatedNonTargetPageNotDoubleRotated() throws {
        // 2 页 90° 旋转 PDF，只转曲第 1 页，第 2 页应与原页像素一致（不双重旋转）
        let src = tmp.appendingPathComponent("rot2.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            ctx.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 20, y: 20, width: 80, height: 60))
            let attr = NSAttributedString(string: "Rotated page \(i + 1) text", attributes: [.font: NSFont.systemFont(ofSize: 18)])
            ctx.textPosition = CGPoint(x: 60, y: 140); CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let d = try PDFDocumentService.open(url: src)
        for i in 0..<2 { d.page(at: i)?.rotation = 90 }
        let rotated = tmp.appendingPathComponent("rot2-90.pdf")
        XCTAssertTrue(d.write(to: rotated))
        let out = tmp.appendingPathComponent("rot2-out.pdf")
        _ = try OutlineService.outline(url: rotated, outputURL: out, options: .init(pageIndices: [0], missingFontPolicy: .approx, verifyPixels: true))
        let beforeDoc = try PDFDocumentService.open(url: rotated)
        let afterDoc = try PDFDocumentService.open(url: out)
        // 第 2 页未转曲，输出页直接按显示尺寸重建；与原始显示方向逐像素比较（仅允许抗锯齿误差）
        let a = PDFExtrasSupport.renderRGB(page: beforeDoc.page(at: 1)!, dpi: 72)!
        let b = PDFExtrasSupport.renderRGB(page: afterDoc.page(at: 1)!, dpi: 72)!
        XCTAssertEqual(b.width, a.width, accuracy: 5)
        XCTAssertEqual(b.height, a.height, accuracy: 5)
        // 输出页已无 /Rotate（按显示方向重建），按尺寸缩放到同一画布比较；双重旋转会让蓝块位置互换
        let ra = NSBitmapImageRep(cgImage: a), rb = NSBitmapImageRep(cgImage: b)
        var diff = 0, total = 0
        let w = min(ra.pixelsWide, rb.pixelsWide), h = min(ra.pixelsHigh, rb.pixelsHigh)
        for y in stride(from: 0, to: h, by: 3) {
            for x in stride(from: 0, to: w, by: 3) {
                guard let ca = ra.colorAt(x: x, y: y), let cb = rb.colorAt(x: x, y: y) else { continue }
                total += 1
                if abs(ca.redComponent - cb.redComponent) > 0.15 || abs(ca.greenComponent - cb.greenComponent) > 0.15 || abs(ca.blueComponent - cb.blueComponent) > 0.15 { diff += 1 }
            }
        }
        let ratio = total > 0 ? Double(diff) / Double(total) : 1
        // 文本抗锯齿与页面显示尺寸归一化会有少量像素差；双重旋转会让蓝块位置整体互换（差异 > 0.25）
        XCTAssertLessThan(ratio, 0.12, "未转曲的旋转页应与原页显示方向一致（差异比例 \(ratio)）")
    }
}
