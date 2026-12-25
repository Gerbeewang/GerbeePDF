// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
@testable import PDFCoreKit
@testable import PDFCompressKit
@testable import PDFConvertKit
@testable import PDFOCRKit
@testable import PDFExtrasKit

/// Bug 审计修复回归测试（BUG-02 ~ BUG-25 关键验收项）。
final class RegressionTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-regression-\(UUID().uuidString)")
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
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            let attr = NSAttributedString(string: "Gerbee regression page \(i + 1) keyword",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 40, y: 760)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    // MARK: - BUG-02 加密 PDF 全链路

    func testEncryptedPipeline() throws {
        let enc = tmp.appendingPathComponent("enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        XCTAssertTrue(DocumentEnhancement.encryptionStatus(url: enc).needsPassword)

        // merge 加密文档
        let merged = tmp.appendingPathComponent("merged.pdf")
        try PDFDocumentService.merge(inputs: [enc], outputURL: merged, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: merged).pageCount, 3)

        // split 加密文档
        let splitDir = tmp.appendingPathComponent("split")
        let splitOpts = PDFDocumentService.SplitOptions(mode: .eachPage, outputDirectory: splitDir, fileNamePrefix: "e")
        let outs = try PDFDocumentService.split(url: enc, options: splitOpts, password: "pw")
        XCTAssertEqual(outs.count, 3)

        // 删除/旋转/提取/重排
        let del = tmp.appendingPathComponent("del.pdf")
        try PDFDocumentService.deletePages(url: enc, pageIndices: [1], outputURL: del, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: del, password: "pw").pageCount, 2)
        let rot = tmp.appendingPathComponent("rot.pdf")
        try PDFDocumentService.rotatePages(url: enc, pageIndices: [0], rotation: 90, outputURL: rot, password: "pw")
        XCTAssertEqual(try PDFDocumentService.open(url: rot, password: "pw").page(at: 0)?.rotation, 90)
        let ext = tmp.appendingPathComponent("ext.pdf")
        try PDFDocumentService.extractPages(url: enc, pageIndices: [0, 2], outputURL: ext, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: ext, password: "pw").pageCount, 2)
        let reo = tmp.appendingPathComponent("reo.pdf")
        try PDFDocumentService.reorder(url: enc, newOrder: [2, 0, 1], outputURL: reo, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: reo, password: "pw").pageCount, 3)

        // 导出图片 / 压缩 / 水印 / 裁剪 / 提取内嵌图 / 写书签
        let dir = tmp.appendingPathComponent("imgs")
        let imgs = try PDFDocumentService.exportImages(url: enc, options: .init(outputDirectory: dir, dpi: 72, format: .png), password: "pw")
        XCTAssertEqual(imgs.count, 3)
        let comp = tmp.appendingPathComponent("comp.pdf")
        _ = try PDFCompressor.compress(.init(inputURL: enc, outputURL: comp, preset: .balanced, password: "pw"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: comp.path))
        let wm = tmp.appendingPathComponent("wm.pdf")
        try DocumentEnhancement.addWatermark(url: enc, options: .init(text: "机密"), outputURL: wm, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: wm, password: "pw").pageCount, 3)
        let crop = tmp.appendingPathComponent("crop.pdf")
        try PageLayoutService.crop(url: enc, options: .init(rect: CGRect(x: 20, y: 20, width: 300, height: 400)), outputURL: crop, password: "pw")
        XCTAssertEqual(try PDFDocumentService.summary(url: crop, password: "pw").pageCount, 3)
        let exDir = tmp.appendingPathComponent("extracted")
        _ = try PDFImageExtractor.extractImages(from: enc, outputDirectory: exDir, password: "pw")
        let bm = tmp.appendingPathComponent("bm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "第一章", pageIndex: 0)], to: enc, outputURL: bm, password: "pw")
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: try PDFDocumentService.open(url: bm, password: "pw")).count, 1)
    }

    // MARK: - BUG-06 逆序与非法页范围不崩溃

    func testReversedPageRangeThrows() throws {
        XCTAssertThrowsError(try PDFDocumentService.parsePageRanges("5-3")) { error in
            guard case PDFEngineError.invalidSelection = error else {
                return XCTFail("应为 invalidSelection，实际 \(error)")
            }
        }
        XCTAssertThrowsError(try PDFDocumentService.parsePageRanges("0-2"))
        XCTAssertEqual(try PDFDocumentService.parsePageRanges("1-3,5"), [[0, 1, 2], [4]])
    }

    func testSplitDoesNotOverwrite() throws {
        let dir = tmp.appendingPathComponent("split2")
        let opts = PDFDocumentService.SplitOptions(mode: .ranges([[0, 1], [2]]), outputDirectory: dir, fileNamePrefix: "doc")
        let first = try PDFDocumentService.split(url: src, options: opts)
        let second = try PDFDocumentService.split(url: src, options: opts)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(second.count, 2)
        for f in first { XCTAssertTrue(FileManager.default.fileExists(atPath: f.path)) }
        for s in second { XCTAssertFalse(first.contains(s), "第二次拆分不应覆盖第一次的文件") }
    }

    // MARK: - BUG-09 EXIF Orientation 1..8

    func testEXIFOrientationBaking() throws {
        // 构造左上角为红色、其余为蓝色的非对称 2x1 横图（40x20 像素）
        let w = 40, h = 20
        let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CG 坐标左下原点：把“左上角”画成红色 → x 0..10, y h-10..h
        cg.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        cg.fill(CGRect(x: 0, y: h - 10, width: 10, height: 10))
        let base = cg.makeImage()!
        let baseURL = tmp.appendingPathComponent("base.jpg")
        let dest = CGImageDestinationCreateWithURL(baseURL as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, base, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        CGImageDestinationFinalize(dest)

        // 为每个 orientation 写出带 EXIF 方向标签的 JPEG，再转成 PDF 页面验证尺寸与红色位置
        for o in 1...8 {
            let oURL = tmp.appendingPathComponent("o\(o).jpg")
            let srcImg = CGImageSourceCreateWithURL(baseURL as CFURL, nil)!
            let d = CGImageDestinationCreateWithURL(oURL as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImageFromSource(d, srcImg, 0, [kCGImagePropertyOrientation: o] as CFDictionary)
            CGImageDestinationFinalize(d)
            let page = try PDFPageBuilder.imagePage(url: oURL)
            let box = page.bounds(for: .mediaBox)
            let expected = (o >= 5) ? CGSize(width: 20, height: 40) : CGSize(width: 40, height: 20)
            XCTAssertEqual(box.width, expected.width, accuracy: 0.5, "orientation \(o) 宽错误")
            XCTAssertEqual(box.height, expected.height, accuracy: 0.5, "orientation \(o) 高错误")
            let img = Rasterizer.render(page: page, dpi: 72)!
            XCTAssertGreaterThan(img.width, 0)
            // 红块面积应为 10x10 = 100 左右（不得丢失成空白页）
            let rep = NSBitmapImageRep(cgImage: img)
            var redCount = 0
            for y in stride(from: 0, to: img.height, by: 2) {
                for x in stride(from: 0, to: img.width, by: 2) {
                    if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.6 && c.blueComponent < 0.4 { redCount += 1 }
                }
            }
            XCTAssertGreaterThan(redCount, 4, "orientation \(o) 图像内容丢失")
        }
    }

    // MARK: - BUG-10 / BUG-11 旋转页

    func testRotatedPageExportAndCompress() throws {
        // 给 src 第 0 页加 /Rotate 90
        let doc = try PDFDocumentService.open(url: src)
        let rot = tmp.appendingPathComponent("rot90.pdf")
        try PDFDocumentService.rotatePages(url: src, pageIndices: [0], rotation: 90, outputURL: rot)
        let rotDoc = try PDFDocumentService.open(url: rot)
        XCTAssertEqual(rotDoc.page(at: 0)?.rotation, 90)

        // 导出图片：宽高应交换（842x595 @ 72dpi）
        let dir = tmp.appendingPathComponent("rotimgs")
        let imgs = try PDFDocumentService.exportImages(url: rot, options: .init(outputDirectory: dir, dpi: 72, format: .png, pageIndices: [0]))
        XCTAssertEqual(imgs[0].pixelWidth, 842)
        XCTAssertEqual(imgs[0].pixelHeight, 595)

        // 压缩后页面尺寸也应保持横向显示尺寸
        let comp = tmp.appendingPathComponent("rotcomp.pdf")
        _ = try PDFCompressor.compress(.init(inputURL: rot, outputURL: comp, preset: .extreme))
        let compDoc = try PDFDocumentService.open(url: comp)
        let disp = compDoc.page(at: 0)!.gerbeeDisplaySize
        XCTAssertEqual(disp.width, 842, accuracy: 1)
        XCTAssertEqual(disp.height, 595, accuracy: 1)

        // 书签重写保留旋转后显示尺寸
        let bm = tmp.appendingPathComponent("rotbm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "首页", pageIndex: 0)], to: rot, outputURL: bm)
        let bmDoc = try PDFDocumentService.open(url: bm)
        XCTAssertEqual(bmDoc.page(at: 0)!.gerbeeDisplaySize.width, 842, accuracy: 1)
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: bmDoc).count, 1)
        _ = doc
    }

    // MARK: - BUG-12 透明 + 灰度

    func testTransparentGrayscaleHasAlpha() throws {
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let gray = Rasterizer.render(page: page, dpi: 72, transparent: true, grayscale: true)
        XCTAssertNotNil(gray)
        XCTAssertNotEqual(gray?.alphaInfo, .none, "灰度+透明应带 Alpha 通道")
    }

    // MARK: - BUG-03 真 OCR 可搜索 PDF

    func testMakeSearchablePDFActuallyRunsOCR() throws {
        // 构造纯图像无文本层 PDF（把有文字的 src 栅格化）
        let imageOnly = tmp.appendingPathComponent("imgonly.pdf")
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let img = Rasterizer.render(page: page, dpi: 150)!
        var box = CGRect(origin: .zero, size: page.bounds(for: .mediaBox).size)
        let consumer = CGDataConsumer(url: imageOnly as CFURL)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.draw(img, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        let imgDoc = try PDFDocumentService.open(url: imageOnly)
        XCTAssertFalse((imgDoc.page(at: 0)?.string ?? "").contains("Gerbee"), "测试前提：源 PDF 应无文本层")

        let out = tmp.appendingPathComponent("searchable.pdf")
        try OCRService.makeSearchablePDF(url: imageOnly, outputURL: out, pageIndices: [0], options: .init(languages: ["en-US"], dpi: 150))
        let outDoc = try PDFDocumentService.open(url: out)
        let text = outDoc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Gerbee"), "可搜索 PDF 应包含 OCR 识别出的文本，实际：\(text)")
        let found = PDFDocumentService.search(in: outDoc, query: "Gerbee")
        XCTAssertFalse(found.isEmpty)
    }

    // MARK: - BUG-04 / BUG-05 高亮与签章持久化

    func testHighlightAndStampPersist() throws {
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let rect = CGRect(x: 100, y: 300, width: 150, height: 40)
        _ = AnnotationService.addHighlight(page: page, rect: rect, color: .yellow)
        let annOut = tmp.appendingPathComponent("ann.pdf")
        XCTAssertTrue(doc.write(to: annOut))
        let reread = try PDFDocumentService.open(url: annOut)
        let ann = reread.page(at: 0)!.annotations.first
        XCTAssertNotNil(ann)
        XCTAssertEqual(ann!.bounds.origin.x, 100, accuracy: 0.5)
        XCTAssertEqual(ann!.bounds.origin.y, 300, accuracy: 0.5)

        // 签章：写盘后目标区域应出现签章图像像素（蓝色块）
        let sign = tmp.appendingPathComponent("sign.png")
        let sctx = CGContext(data: nil, width: 60, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        sctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        sctx.fill(CGRect(x: 0, y: 0, width: 60, height: 30))
        let sdest = CGImageDestinationCreateWithURL(sign as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(sdest, sctx.makeImage()!, nil)
        CGImageDestinationFinalize(sdest)
        let stampOut = tmp.appendingPathComponent("stamped.pdf")
        try DocumentEnhancement.stampImage(url: src, imageURL: sign, pageIndex: 0, rect: CGRect(x: 200, y: 200, width: 120, height: 60), outputURL: stampOut)
        let sDoc = try PDFDocumentService.open(url: stampOut)
        let rendered = Rasterizer.render(page: sDoc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: rendered)
        // Bitmap y 轴从顶部数：PDF y=200..260 → 顶向下 842-260=582 .. 642；x=200..320
        var blue = 0
        for y in stride(from: 590, to: 640, by: 4) {
            for x in stride(from: 210, to: 310, by: 4) {
                if let c = rep.colorAt(x: x, y: y), c.blueComponent > 0.6 && c.redComponent < 0.4 { blue += 1 }
            }
        }
        XCTAssertGreaterThan(blue, 10, "签章图像应写入页面内容流")
    }

    // MARK: - BUG-15 Markdown 连续行不粘连

    func testMarkdownConsecutiveLinesNotGlued() throws {
        let md = tmp.appendingPathComponent("lines.md")
        try "# 标题\n正文行\n- 列表一\n- 列表二\n> 引用一\n> 引用二\n".write(to: md, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("lines.pdf")
        _ = try PDFImportService.importToPDF(inputURL: md, outputURL: out)
        let text = try PDFDocumentService.open(url: out).page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("标题"), "\(text)")
        // 若粘连成一行，标题/正文/列表/引用之间不会有换行分隔；修复后应为独立行
        let nonEmptyLines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        XCTAssertGreaterThanOrEqual(nonEmptyLines.count, 6, "各段应分行：\(text)")
    }

    // MARK: - BUG-16 水印旋转分支

    func testWatermarkWritesIntoContent() throws {
        let out = tmp.appendingPathComponent("wm.pdf")
        try DocumentEnhancement.addWatermark(url: src, options: WatermarkOptions(text: "机密 CONFIDENTIAL", layout: .center),
                                            pageIndices: [0], outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        // 水印不再以可一键删除的 freeText 批注存在
        XCTAssertEqual(doc.page(at: 0)?.annotations.count ?? -1, 0)
        // 栅格化后页面中部应出现红色像素
        let img = Rasterizer.render(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var red = 0
        for y in stride(from: 250, to: 590, by: 4) {
            for x in stride(from: 100, to: 500, by: 4) {
                if let c = rep.colorAt(x: x, y: y),
                   c.redComponent - c.greenComponent > 0.02 || c.redComponent - c.blueComponent > 0.02 { red += 1 }
            }
        }
        XCTAssertGreaterThan(red, 20, "水印应绘制进页面内容")
    }

    // MARK: - BUG-19 部分页拍平保留未选中页

    func testFlattenPartialKeepsOtherPages() throws {
        let out = tmp.appendingPathComponent("flatten2.pdf")
        try FlattenService.flatten(url: src, outputURL: out, pageIndices: [0])
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 3, "拍平部分页面时未选中的页必须保留")
    }

    // MARK: - BUG-20 压缩参数

    func testCompressionOptions() throws {
        // allowRasterize=false 时走无损重写，保持文本可搜索
        let out = tmp.appendingPathComponent("no-raster.pdf")
        let r = try PDFCompressor.compress(.init(inputURL: src, outputURL: out, preset: .extreme, allowRasterize: false))
        XCTAssertEqual(r.usedPreset, .extreme)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Gerbee"))

        // keepTextLayer=true 的栅格化压缩应保留可搜索文本
        let out2 = tmp.appendingPathComponent("keep-text.pdf")
        _ = try PDFCompressor.compress(.init(inputURL: src, outputURL: out2, preset: .extreme, keepTextLayer: true))
        let doc2 = try PDFDocumentService.open(url: out2)
        XCTAssertTrue((doc2.page(at: 0)?.string ?? "").contains("Gerbee"), "栅格化压缩保留文本层后应仍可搜索")

        // 连续压缩到已存在输出路径不崩
        let out3 = tmp.appendingPathComponent("again.pdf")
        try Data("stale".utf8).write(to: out3)
        _ = try PDFCompressor.compress(.init(inputURL: src, outputURL: out3, preset: .lossless))
    }

    // MARK: - BUG-21 元数据关键词回读 / 对比不同尺寸 / 体积分析

    func testMetadataKeywordsReadBackAndCompareSizes() throws {
        let meta = tmp.appendingPathComponent("meta.pdf")
        try MetadataService.write(.init(title: "T", keywords: ["a", "b"]), to: src, outputURL: meta)
        let sum = try PDFDocumentService.summary(url: meta)
        XCTAssertEqual(sum.keywords, ["a", "b"])

        // 不同页面尺寸的空白页：对比应判为有差异
        let a = tmp.appendingPathComponent("a.pdf")
        let b = tmp.appendingPathComponent("b.pdf")
        try Self.makeBlank(a, size: CGSize(width: 595, height: 842))
        try Self.makeBlank(b, size: CGSize(width: 842, height: 595))
        let res = try PDFCompareService.compare(left: a, right: b)
        XCTAssertEqual(res.changedPages, 1, "不同尺寸均应检出差异")
    }

    static func makeBlank(_ url: URL, size: CGSize) throws {
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(box)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    // MARK: - BUG-23 CLI 页眉页脚 / 页面尺寸方向

    func testHeaderFooterKeepsEmptySegments() throws {
        // 通过引擎验证居中/居右文本能写入（CLI 解析已保留空段）
        let out = tmp.appendingPathComponent("hf.pdf")
        let opts = HeaderFooterOptions(footerCenter: "- {page} -", footerRight: "{page}/{pages}")
        try DocumentEnhancement.addHeaderFooter(url: src, options: opts, outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("1/3"))
    }

    func testChangePageSizeForcedLandscape() throws {
        let out = tmp.appendingPathComponent("land.pdf")
        let opts = PageLayoutService.ResizeOptions(targetPreset: .a4, orientation: .landscape)
        try PageLayoutService.changePageSize(url: src, options: opts, outputURL: out)
        let size = try PDFDocumentService.open(url: out).page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertGreaterThan(size.width, size.height, "--landscape 应输出横向")
    }
}
