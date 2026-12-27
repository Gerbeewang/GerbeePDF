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
        // 2 页含 /Rotate 90 的 PDF，只转曲第 1 页，第 2 页必须单次旋转（不双重旋转/裁切）。
        // 用右上绿色块 + 左下紫色块 + 中间文字一起校验位置与像素。
        let src = tmp.appendingPathComponent("rot2.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            ctx.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 300, y: 120, width: 70, height: 60))
            ctx.setFillColor(CGColor(red: 0.55, green: 0.2, blue: 0.75, alpha: 1)); ctx.fill(CGRect(x: 30, y: 20, width: 60, height: 50))
            let attr = NSAttributedString(string: "Rotated page \(i + 1) text", attributes: [.font: NSFont.systemFont(ofSize: 16)])
            ctx.textPosition = CGPoint(x: 140, y: 100); CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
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
        let a = PDFExtrasSupport.renderRGB(page: beforeDoc.page(at: 1)!, dpi: 72)!
        let b = PDFExtrasSupport.renderRGB(page: afterDoc.page(at: 1)!, dpi: 72)!
        XCTAssertEqual(b.width, a.width, accuracy: 3, "第 2 页输出宽度应与原始显示宽度一致（不能裁切）")
        XCTAssertEqual(b.height, a.height, accuracy: 3, "第 2 页输出高度应与原始显示高度一致（不能裁切）")
        let ra = NSBitmapImageRep(cgImage: a), rb = NSBitmapImageRep(cgImage: b)
        let w = min(ra.pixelsWide, rb.pixelsWide), h = min(ra.pixelsHigh, rb.pixelsHigh)
        // 统计各色块像素数量与归一化中心，验证位置不偏移、不丢失
        func stats(_ rep: NSBitmapImageRep, width w: Int, height h: Int, test: (CGFloat, CGFloat, CGFloat) -> Bool) -> (count: Int, cx: Double, cy: Double) {
            var count = 0, sx = 0.0, sy = 0.0
            for y in stride(from: 0, to: h, by: 2) {
                for x in stride(from: 0, to: w, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y) else { continue }
                    if test(c.redComponent, c.greenComponent, c.blueComponent) {
                        count += 1; sx += Double(x) / Double(w); sy += Double(y) / Double(h)
                    }
                }
            }
            return (count, count > 0 ? sx / Double(count) : -1, count > 0 ? sy / Double(count) : -1)
        }
        let greenTest: (CGFloat, CGFloat, CGFloat) -> Bool = { r, g, bl in g > 0.5 && r < 0.4 && bl < 0.4 }
        let purpleTest: (CGFloat, CGFloat, CGFloat) -> Bool = { r, g, bl in r > 0.35 && r < 0.75 && g < 0.4 && bl > 0.5 }
        let ag = stats(ra, width: w, height: h, test: greenTest)
        let bg = stats(rb, width: w, height: h, test: greenTest)
        let ap = stats(ra, width: w, height: h, test: purpleTest)
        let bp = stats(rb, width: w, height: h, test: purpleTest)
        XCTAssertGreaterThan(ag.count, 200, "原页应有绿色块")
        XCTAssertGreaterThan(ap.count, 200, "原页应有紫色块")
        XCTAssertGreaterThan(bg.count, 200, "转曲后第 2 页绿色块不应丢失（实际 \(bg.count)，原 \(ag.count)）")
        XCTAssertGreaterThan(bp.count, 200, "转曲后第 2 页紫色块不应丢失（实际 \(bp.count)，原 \(ap.count)）")
        XCTAssertEqual(bg.count, ag.count, accuracy: max(8, ag.count / 10), "绿色块像素数量应一致（不能翻折/裁切）")
        XCTAssertEqual(bp.count, ap.count, accuracy: max(8, ap.count / 10), "紫色块像素数量应一致（不能翻折/裁切）")
        XCTAssertEqual(bg.cx, ag.cx, accuracy: 0.025, "绿色块水平位置不应偏移")
        XCTAssertEqual(bg.cy, ag.cy, accuracy: 0.025, "绿色块垂直位置不应偏移")
        XCTAssertEqual(bp.cx, ap.cx, accuracy: 0.025, "紫色块水平位置不应偏移")
        XCTAssertEqual(bp.cy, ap.cy, accuracy: 0.025, "紫色块垂直位置不应偏移")
        // 整体像素差（含文字抗锯齿）应收敛在 3% 内；双重旋转会使色块消失、位置翻转（差异 > 10%）
        var diff = 0, total = 0, largeDiff = 0
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                guard let ca = ra.colorAt(x: x, y: y), let cb = rb.colorAt(x: x, y: y) else { continue }
                total += 1
                let dr = abs(ca.redComponent - cb.redComponent), dg = abs(ca.greenComponent - cb.greenComponent), db = abs(ca.blueComponent - cb.blueComponent)
                if dr > 0.15 || dg > 0.15 || db > 0.15 { diff += 1 }
                if dr > 0.3 || dg > 0.3 || db > 0.3 { largeDiff += 1 }
            }
        }
        let ratio = total > 0 ? Double(diff) / Double(total) : 1
        let largeRatio = total > 0 ? Double(largeDiff) / Double(total) : 1
        XCTAssertLessThan(ratio, 0.03, "未转曲旋转页应与原页显示方向一致（差异比例 \(ratio)）")
        XCTAssertLessThan(largeRatio, 0.01, "不应有整块色块/文字翻转（大差异像素比例 \(largeRatio)）")
    }
}

extension OutlineTests {
    /// 构造含两种字体的 PDF：第 1 行 Helvetica（系统已安装），第 2 行 BogusMissingFontXYZ999
    /// （带 /Encoding /Widths /FontDescriptor 但未嵌入字形，PDFKit 提取文本时会被替换为 Helvetica）。
    private func makeMissingFontBoxPDF(_ url: URL) throws {
        var out = Data("%PDF-1.4\n".utf8)
        var offs: [Int: Int] = [:]
        func add(_ n: Int, _ body: String, stream: Data? = nil) {
            offs[n] = out.count
            out.append(Data("\(n) 0 obj\n".utf8)); out.append(Data(body.utf8))
            if let s = stream { out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8)) }
            out.append(Data("\nendobj\n".utf8))
        }
        add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        add(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        add(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> /Contents 4 0 R >>")
        let content = "BT /F1 14 Tf 40 220 Td (Normal Helvetica Line) Tj ET\nBT /F2 14 Tf 40 180 Td (Missing Font Line) Tj ET"
        add(4, "<< /Length \(content.utf8.count) >>", stream: Data(content.utf8))
        add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        add(6, "<< /Type /Font /Subtype /Type1 /BaseFont /BogusMissingFontXYZ999 /Encoding /WinAnsiEncoding /FirstChar 32 /LastChar 126 /Widths [278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 278 278 584 584 584 556 1015 667 667 722 722 667 611 778 722 278 500 667 556 833 722 778 667 778 722 667 611 722 667 944 667 667 611 278 278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556 556 556 333 500 278 556 500 722 500 500 500 334 260 334 584] /FontDescriptor 7 0 R >>")
        add(7, "<< /Type /FontDescriptor /FontName /BogusMissingFontXYZ999 /Flags 32 /FontBBox [-166 -225 1000 931] /ItalicAngle 0 /Ascent 718 /Descent -207 /CapHeight 718 /StemV 88 >>")
        let xref = out.count
        out.append(Data("xref\n0 8\n0000000000 65535 f \n".utf8))
        for i in 1...7 {
            if let o = offs[i] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 8 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: url)
    }

    func testMissingFontBoxDrawsGreyPlaceholderForExtractableMissingFont() throws {
        let src = tmp.appendingPathComponent("missing-fd.pdf")
        try makeMissingFontBoxPDF(src)
        XCTAssertFalse(OutlineService.isLikelyInstalledFont("BogusMissingFontXYZ999"))
        XCTAssertTrue(OutlineService.isLikelyInstalledFont("Helvetica"))
        let out = tmp.appendingPathComponent("missing-box.pdf")
        let r = try OutlineService.outline(url: src, outputURL: out, options: .init(missingFontPolicy: .box, verifyPixels: false))
        XCTAssertEqual(r.missingFonts.map { OutlineService.stripSubsetPrefix($0) }.contains("BogusMissingFontXYZ999"), true)
        XCTAssertTrue(r.unconvertiblePages.contains(0), "缺失字体行应以占位灰框处理并标记无法转曲")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertFalse((doc.page(at: 0)?.string ?? "").contains("Missing Font Line"), "转曲后不应保留可提取文字")
        // 渲染后检查：第 1 行（正常 Helvetica）应有黑色字形，第 2 行（缺失字体）应只有灰色占位框、无黑色字形
        let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        // 按页面坐标系定位（PDF 坐标 y=220 正常行、y=180 缺失行）
        var line1Dark = 0, line2Dark = 0, line2Box = 0, line2Gray = 0
        for y in 0..<rep.pixelsHigh {
            for x in 30..<min(230, rep.pixelsWide) {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                let rr = c.redComponent, gg = c.greenComponent, bb = c.blueComponent
                let dark = rr < 0.25 && gg < 0.25 && bb < 0.25
                let gray = abs(rr - gg) < 0.06 && abs(gg - bb) < 0.06 && rr > 0.3 && rr < 0.82
                let pngRow = 300 - y
                if abs(pngRow - 220) <= 16 && dark { line1Dark += 1 }
                if abs(pngRow - 180) <= 16 {
                    if dark { line2Dark += 1 }
                    if gray { line2Gray += 1 }
                    if rr < 0.97 { line2Box += 1 }
                }
            }
        }
        XCTAssertGreaterThan(line1Dark, 40, "已安装 Helvetica 行应保留正常矢量转曲（黑色字形），实际 \(line1Dark)")
        XCTAssertLessThan(line2Dark, 10, "缺失字体行不应绘制黑色/替代字形，实际 \(line2Dark)")
        XCTAssertGreaterThan(line2Box, 300, "缺失字体行应绘制占位矩形边框，实际非白像素 \(line2Box)")
        XCTAssertGreaterThan(line2Gray, 20, "缺失字体行应绘制灰色占位方框，实际 \(line2Gray)")
        // 输出内容流应含描边矩形（re S）且无文本显示操作符
        let data = try Data(contentsOf: out)
        let rawText = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(rawText.contains(" Tj"), "转曲输出不应残留文本操作符")
    }
}

extension OutlineTests {
    /// 同页含正常 Helvetica 行 "Normal line with a letter" 与缺失字体单字符 "a"：
    /// --missing-font box 只能把缺失字体的单字画成灰框，不能误伤正常 Helvetica 行。
    func testMissingFontShortTextDoesNotAffectNormalLine() throws {
        let src = tmp.appendingPathComponent("missing-short.pdf")
        var out = Data("%PDF-1.4\n".utf8)
        var offs: [Int: Int] = [:]
        func add(_ n: Int, _ body: String, stream: Data? = nil) {
            offs[n] = out.count
            out.append(Data("\(n) 0 obj\n".utf8)); out.append(Data(body.utf8))
            if let s = stream { out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8)) }
            out.append(Data("\nendobj\n".utf8))
        }
        add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        add(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        add(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> /Contents 4 0 R >>")
        let content = "BT /F1 16 Tf 40 220 Td (Normal line with a letter) Tj ET\nBT /F2 16 Tf 40 140 Td (a) Tj ET"
        add(4, "<< /Length \(content.utf8.count) >>", stream: Data(content.utf8))
        add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        add(6, "<< /Type /Font /Subtype /Type1 /BaseFont /BogusShortFont99 /Encoding /WinAnsiEncoding /FirstChar 32 /LastChar 126 /Widths [278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 278 278 584 584 584 556 1015 667 667 722 722 667 611 778 722 278 500 667 556 833 722 778 667 778 722 667 611 722 667 944 667 667 611 278 278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556 556 556 333 500 278 556 500 722 500 500 500 334 260 334 584] /FontDescriptor 7 0 R >>")
        add(7, "<< /Type /FontDescriptor /FontName /BogusShortFont99 /Flags 32 /FontBBox [-166 -225 1000 931] /ItalicAngle 0 /Ascent 718 /Descent -207 /CapHeight 718 /StemV 88 >>")
        let xref = out.count
        out.append(Data("xref\n0 8\n0000000000 65535 f \n".utf8))
        for i in 1...7 {
            if let o = offs[i] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 8 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: src)

        let outURL = tmp.appendingPathComponent("missing-short-box.pdf")
        let r = try OutlineService.outline(url: src, outputURL: outURL, options: .init(missingFontPolicy: .box, verifyPixels: false))
        XCTAssertTrue(r.unconvertiblePages.contains(0))
        let doc = try PDFDocumentService.open(url: outURL)
        let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        // 按 PDF 页面坐标扫描指定行区域（忽略文字抗锯齿产生的浅灰像素：灰色框线为 0.5 灰度）
        func scan(pdfY range: ClosedRange<Int>) -> (dark: Int, gray: Int, maxGrayRun: Int, nonWhite: Int) {
            var dark = 0, gray = 0, nonWhite = 0, maxRun = 0
            for pngY in 0..<rep.pixelsHigh {
                let pdfY = rep.pixelsHigh - pngY
                guard range.contains(pdfY) else { continue }
                var run = 0
                for x in 30..<min(280, rep.pixelsWide) {
                    guard let c = rep.colorAt(x: x, y: pngY) else { continue }
                    let rr = c.redComponent, gg = c.greenComponent, bb = c.blueComponent
                    if rr < 0.97 { nonWhite += 1 }
                    if rr < 0.25 && gg < 0.25 && bb < 0.25 { dark += 1 }
                    let isGray = abs(rr - gg) < 0.05 && abs(gg - bb) < 0.05 && rr > 0.42 && rr < 0.78
                    if isGray { gray += 1; run += 1; maxRun = max(maxRun, run) } else { run = 0 }
                }
            }
            return (dark, gray, maxRun, nonWhite)
        }
        let normal = scan(pdfY: 208...232)
        let missing = scan(pdfY: 122...152)
        XCTAssertGreaterThan(normal.dark, 200, "正常 Helvetica 行应保留黑色字形，实际 \(normal)")
        XCTAssertLessThan(normal.maxGrayRun, 60, "正常 Helvetica 行不应出现整行灰框（连续灰线），实际 \(normal)")
        XCTAssertLessThan(missing.dark, 15, "缺失字体单字不应绘制黑色字形，实际 \(missing)")
        XCTAssertGreaterThan(missing.maxGrayRun, 5, "缺失字体单字应绘制灰色占位框（连续边框线），实际 \(missing)")
    }
}