// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers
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

    // MARK: - BUG-09 / R2-07 EXIF Orientation 1..8：红块必须严格位于渲染图左上象限

    func testEXIFOrientationBaking() throws {
        // 目标显示图 D：40x20 横图，左上角 10x10 为红色、其余为蓝色。
        // 对每个 orientation o，按 EXIF 定义反推「存储图 S」（对 S 应用 o 号方向变换应恰好得到 D），
        // 再断言烘焙后的渲染图里红色像素全部落在左上象限（x < width/2，y < height/2，y 自顶部起算）。
        let dw: CGFloat = 40, dh: CGFloat = 20
        let redDisplay = CGRect(x: 0, y: 0, width: 10, height: 10)
        for o in 1...8 {
            let swapped = o >= 5
            let sw: CGFloat = swapped ? dh : dw, sh: CGFloat = swapped ? dw : dh
            // 逆映射：显示坐标 (x, y) → 存储坐标 (x', y')，均为左上原点
            func toStored(_ p: CGPoint) -> CGPoint {
                switch o {
                case 1: return p
                case 2: return CGPoint(x: dw - p.x, y: p.y)
                case 3: return CGPoint(x: dw - p.x, y: dh - p.y)
                case 4: return CGPoint(x: p.x, y: dh - p.y)
                case 5: return CGPoint(x: p.y, y: p.x)
                case 6: return CGPoint(x: p.y, y: sh - p.x)
                case 7: return CGPoint(x: sw - p.y, y: sh - p.x)
                default: return CGPoint(x: sw - p.y, y: p.x)
                }
            }
            let c0 = toStored(CGPoint(x: redDisplay.minX, y: redDisplay.minY))
            let c1 = toStored(CGPoint(x: redDisplay.maxX, y: redDisplay.maxY))
            let stored = CGRect(x: min(c0.x, c1.x), y: min(c0.y, c1.y),
                                width: abs(c1.x - c0.x), height: abs(c1.y - c0.y))
            let cg = try XCTUnwrap(CGContext(data: nil, width: Int(sw), height: Int(sh), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            cg.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            cg.fill(CGRect(x: 0, y: 0, width: sw, height: sh))
            cg.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            // CG 左下原点：把存储图（左上原点坐标）中的红块翻转后填充
            cg.fill(CGRect(x: stored.minX, y: sh - stored.maxY, width: stored.width, height: stored.height))
            let pixels = try XCTUnwrap(cg.makeImage())

            // 写成无损 PNG，方向只写在 EXIF Orientation 标签里（像素数据不动）
            let oURL = tmp.appendingPathComponent("o\(o).png")
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(oURL as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, pixels, [kCGImagePropertyOrientation: o] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            let props = CGImageSourceCopyPropertiesAtIndex(
                try XCTUnwrap(CGImageSourceCreateWithURL(oURL as CFURL, nil)), 0, nil) as? [String: Any]
            XCTAssertEqual(props?[kCGImagePropertyOrientation as String] as? Int, o, "orientation 标签未写入")

            let pageDoc = try PDFDocumentService.open(url: {
                let pdf = tmp.appendingPathComponent("o\(o).pdf")
                try PDFPageBuilder.writeImagePDF(images: [oURL], outputURL: pdf)
                return pdf
            }())
            let page = try XCTUnwrap(pageDoc.page(at: 0))
            let box = page.bounds(for: .mediaBox)
            XCTAssertEqual(box.width, CGFloat(dw), accuracy: 0.5, "orientation \(o) 宽错误")
            XCTAssertEqual(box.height, CGFloat(dh), accuracy: 0.5, "orientation \(o) 高错误")
            let img = try XCTUnwrap(Rasterizer.render(page: page, dpi: 72))
            XCTAssertEqual(img.width, Int(dw), "orientation \(o) 渲染宽度")
            XCTAssertEqual(img.height, Int(dh), "orientation \(o) 渲染高度")

            let rep = NSBitmapImageRep(cgImage: img)
            var redCount = 0
            var minX = img.width, maxX = -1, minY = img.height, maxY = -1
            for y in 0..<img.height {
                for x in 0..<img.width {
                    guard let c = rep.colorAt(x: x, y: y) else { continue }
                    guard c.redComponent > 0.6, c.blueComponent < 0.4 else { continue }
                    redCount += 1
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            XCTAssertGreaterThan(redCount, 60, "orientation \(o) 图像内容丢失")
            XCTAssertLessThan(redCount, 140, "orientation \(o) 红块面积异常")
            XCTAssertFalse(maxX < 0, "orientation \(o) 未找到红色像素")
            // 严格位于左上象限（允许半像素取整误差）
            XCTAssertTrue(minX >= 0 && maxX <= 10, "orientation \(o) 红块横向越界：x ∈ [\(minX), \(maxX)]")
            XCTAssertTrue(minY >= 0 && maxY <= 10, "orientation \(o) 红块不在顶部半区：y ∈ [\(minY), \(maxY)]")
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
        XCTAssertNotEqual(gray?.alphaInfo, CGImageAlphaInfo.none, "灰度+透明应带 Alpha 通道")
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
        let doc = try PDFDocumentService.open(url: out)
        let page = try XCTUnwrap(doc.page(at: 0))
        let text = page.string ?? ""
        XCTAssertTrue(text.contains("标题"), "\(text)")
        // 直接按 PDF 页面渲染几何位置验证 6 个段落处于自上而下严格递减的独立行
        // （避免依赖 macOS 15 vs 26+ 之间 PDFPage.string 启发式段落合并行为差异）
        let expectedOrder = ["标题", "正文行", "列表一", "列表二", "引用一", "引用二"]
        var prevMidY = CGFloat.greatestFiniteMagnitude
        for token in expectedOrder {
            let hits = doc.findString(token, withOptions: [])
            let hit = try XCTUnwrap(hits.first, "未找到段落文本「\(token)」，全文：\(text)")
            let rect = hit.bounds(for: page)
            XCTAssertLessThan(rect.midY, prevMidY - 10,
                              "段落「\(token)」未独立换行（midY=\(rect.midY)，前一段 midY=\(prevMidY)），全文：\(text)")
            prevMidY = rect.midY
        }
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

    // MARK: - BUG-20 / R2-02 压缩参数与栅格化文本层

    func testCompressionOptions() throws {
        // allowRasterize=false 时走无损重写，保持文本可搜索
        let out = tmp.appendingPathComponent("no-raster.pdf")
        let r = try PDFCompressor.compress(.init(inputURL: src, outputURL: out, preset: .extreme, allowRasterize: false))
        XCTAssertEqual(r.usedPreset, .extreme)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Gerbee"))

        // 连续压缩到已存在输出路径不崩
        let out3 = tmp.appendingPathComponent("again.pdf")
        try Data("stale".utf8).write(to: out3)
        _ = try PDFCompressor.compress(.init(inputURL: src, outputURL: out3, preset: .lossless))
    }

    /// 直接调用 rasterizeCompress 检验栅格化产物本身（compress 对小文件会走「体积未变小 → 原样拷贝」兜底，
    /// 用它测 keepTextLayer 是假通过）。
    func testRasterizeCompressKeepsTextLayerOnNormalAndRotatedPages() throws {
        let uprightSize = CGSize(width: 595, height: 842)
        let sidewaysSize = CGSize(width: 842, height: 595)
        for rotation in [0, 90, 180, 270] {
            let input = tmp.appendingPathComponent("rot\(rotation)-in.pdf")
            try PDFDocumentService.rotatePages(url: src, pageIndices: [0], rotation: rotation, outputURL: input)
            let inDoc = try PDFDocumentService.open(url: input)
            let out = tmp.appendingPathComponent("rot\(rotation)-out.pdf")
            try PDFCompressor.rasterizeCompress(doc: inDoc, dpi: 96, jpegQuality: 0.7, outputURL: out, keepTextLayer: true)
            // 第 0 页带 /Rotate；第 1、2 页保持正向
            let expected0 = try mappedKeywordRect(in: input, pageIndex: 0, keyword: "keyword")
            try assertRasterizedTextLayer(in: out, pageIndex: 0, label: "/Rotate \(rotation) 第 1 页", keyword: "keyword",
                                          expectedSize: rotation % 180 == 0 ? uprightSize : sidewaysSize,
                                          expectedRect: expected0)
            let expected2 = try mappedKeywordRect(in: input, pageIndex: 2, keyword: "keyword")
            try assertRasterizedTextLayer(in: out, pageIndex: 2, label: "/Rotate \(rotation) 第 3 页", keyword: "keyword",
                                          expectedSize: uprightSize, expectedRect: expected2)
        }
    }

    func testRasterizeCompressKeepsTextLayerOnOffsetOriginPage() throws {
        // MediaBox 原点非零（100, 200）的页面：文字绝对坐标 (140, 960)
        let input = tmp.appendingPathComponent("offset-in.pdf")
        var box = CGRect(x: 100, y: 200, width: 595, height: 842)
        let ctx = try XCTUnwrap(CGContext(input as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(box)
        let attr = NSAttributedString(string: "Gerbee offset origin keyword", attributes: [.font: NSFont.systemFont(ofSize: 22)])
        ctx.textPosition = CGPoint(x: 140, y: 960)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        let inDoc = try PDFDocumentService.open(url: input)
        let out = tmp.appendingPathComponent("offset-out.pdf")
        try PDFCompressor.rasterizeCompress(doc: inDoc, dpi: 96, jpegQuality: 0.7, outputURL: out, keepTextLayer: true)
        let expected = try mappedKeywordRect(in: input, pageIndex: 0, keyword: "keyword")
        try assertRasterizedTextLayer(in: out, pageIndex: 0, label: "非零原点页", keyword: "keyword",
                                      expectedSize: CGSize(width: 595, height: 842), expectedRect: expected)
    }

    /// 原页命中框经 `transform(for: .mediaBox)` 映射到显示坐标（= 栅格化输出页坐标）后的期望位置。
    private func mappedKeywordRect(in input: URL, pageIndex: Int, keyword: String) throws -> CGRect {
        let doc = try PDFDocumentService.open(url: input)
        let page = try XCTUnwrap(doc.page(at: pageIndex))
        let sel = try XCTUnwrap(doc.findString(keyword, withOptions: []).first { $0.pages.first == page })
        return sel.bounds(for: page).applying(page.transform(for: .mediaBox))
    }

    private func assertRasterizedTextLayer(in out: URL, pageIndex: Int, label: String, keyword: String,
                                           expectedSize: CGSize, expectedRect: CGRect) throws {
        let outDoc = try PDFDocumentService.open(url: out)
        let page = try XCTUnwrap(outDoc.page(at: pageIndex))
        // 确实是栅格化产物：输出内嵌 JPEG（DCTDecode）图像，而不是原矢量内容
        let raw = try Data(contentsOf: out)
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains("/DCTDecode"), "\(label)：输出应为栅格化图像 PDF")

        let text = page.string ?? ""
        XCTAssertTrue(text.contains("Gerbee"), "\(label)：文本层丢失，page.string = \(text.debugDescription)")
        XCTAssertTrue(text.contains(keyword), "\(label)：文本层缺少关键词，page.string = \(text.debugDescription)")

        // 命中框必须落在输出页 MediaBox 内
        let box = page.bounds(for: .mediaBox)
        XCTAssertEqual(box.width, expectedSize.width, accuracy: 1, "\(label) 宽")
        XCTAssertEqual(box.height, expectedSize.height, accuracy: 1, "\(label) 高")
        let pageHits = outDoc.findString(keyword, withOptions: []).filter { $0.pages.first == page }
        XCTAssertFalse(pageHits.isEmpty, "\(label)：findString 未命中")
        for sel in pageHits {
            let b = sel.bounds(for: page)
            XCTAssertTrue(box.contains(b), "\(label)：命中框 \(b) 超出页面 \(box)")
        }
        // 命中框位置应与原页文字经旋转/原点变换后的显示位置一致（旋转页文字不会飞走或倒置）
        let hitRect = pageHits[0].bounds(for: page)
        XCTAssertEqual(hitRect.midX, expectedRect.midX, accuracy: 12, "\(label)：命中框 X 与原页文字不符 \(hitRect) vs \(expectedRect)")
        XCTAssertEqual(hitRect.midY, expectedRect.midY, accuracy: 12, "\(label)：命中框 Y 与原页文字不符 \(hitRect) vs \(expectedRect)")
        XCTAssertEqual(hitRect.width, expectedRect.width, accuracy: 4, "\(label)：命中框宽与原页文字不符 \(hitRect) vs \(expectedRect)")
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
        let doc = try PDFDocumentService.open(url: out)
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertGreaterThan(size.width, size.height, "--landscape 应输出横向")
    }

    // MARK: - R2-03 修复加密 PDF 必须先解锁（不得产出空白文档）

    func testRepairEncryptedRequiresPassword() throws {
        let enc = tmp.appendingPathComponent("repair-enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        let out = tmp.appendingPathComponent("repair-out.pdf")
        XCTAssertThrowsError(try PDFRepairService.repair(url: enc, outputURL: out)) { error in
            guard case PDFEngineError.passwordRequired = error else {
                return XCTFail("未解锁加密 PDF 调用 repair 应抛 passwordRequired，实际 \(error)")
            }
        }
        XCTAssertThrowsError(try PDFRepairService.repair(url: enc, outputURL: out, password: "wrong")) { error in
            guard case PDFEngineError.wrongPassword = error else {
                return XCTFail("错误密码应抛 wrongPassword，实际 \(error)")
            }
        }

        // 带正确密码：修复成功，且页面内容不是空白
        _ = try PDFRepairService.repair(url: enc, outputURL: out, password: "pw")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Gerbee"), "修复后的页面不应是空白文档")
    }

    // MARK: - R2-04 导出图片防重名（在所选导出目录内逐文件处理）

    func testSinglePageExportDoesNotOverwrite() throws {
        let dir = tmp.appendingPathComponent("exports")   // 非源文件目录
        let options = ExportImageOptions(outputDirectory: dir, dpi: 72, format: .png, pageIndices: [2])
        let first = try PDFDocumentService.exportImages(url: src, options: options)
        let second = try PDFDocumentService.exportImages(url: src, options: options)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertTrue(first[0].url.lastPathComponent.hasSuffix("-003.png"), first[0].url.lastPathComponent)
        XCTAssertTrue(second[0].url.lastPathComponent.hasSuffix("-003-2.png"), second[0].url.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first[0].url.path), "第二次导出不得覆盖第一次的图片")

        // 带自定义前缀 + JPEG 同样防重名
        let jpgDir = tmp.appendingPathComponent("exports-jpg")
        let jpg = ExportImageOptions(outputDirectory: jpgDir, dpi: 72, format: .jpeg, pageIndices: [2], fileNamePrefix: "doc")
        _ = try PDFDocumentService.exportImages(url: src, options: jpg)
        let again = try PDFDocumentService.exportImages(url: src, options: jpg)
        XCTAssertTrue(again[0].url.lastPathComponent.hasSuffix("-003-2.jpg"), again[0].url.lastPathComponent)
    }

    // MARK: - R2-06 搜索命中：由 SearchHit 在单页直接构造选区（不重跑整本 findString）

    func testSearchHitBuildsSelectionOnSinglePage() throws {
        // 第 1 页两处 “needle”，第 2 页一处
        let multi = tmp.appendingPathComponent("multi.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = try XCTUnwrap(CGContext(multi as CFURL, mediaBox: &mediaBox, nil))
        let lines = [["alpha needle here", "beta needle there"], ["gamma needle end"]]
        for pageLines in lines {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
            for (i, text) in pageLines.enumerated() {
                let attr = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 22)])
                ctx.textPosition = CGPoint(x: 40, y: 760 - CGFloat(i) * 60)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()

        let doc = try PDFDocumentService.open(url: multi)
        let hits = PDFDocumentService.search(in: doc, query: "needle")
        XCTAssertEqual(hits.count, 3)
        XCTAssertEqual(hits.map(\.occurrenceIndex), [0, 1, 0])
        XCTAssertEqual(hits.map(\.pageIndex), [0, 0, 1])
        // characterOffset 是页内 UTF-16 偏移：第 1 页两处不同，第 2 页从 0 重新计
        XCTAssertEqual(hits.map(\.characterOffset), [6, 23, 6])
        XCTAssertEqual(Set(hits.map { "\($0.pageIndex)-\($0.characterOffset)" }).count, 3, "三处命中的（页, 偏移）应互不相同")
        for hit in hits {
            XCTAssertEqual(hit.utf16Length, "needle".utf16.count)
            let sel = try XCTUnwrap(PDFDocumentService.selection(for: hit, in: doc), "应由 SearchHit 直接构造选区")
            XCTAssertEqual(sel.string?.lowercased(), "needle")
            let page = try XCTUnwrap(doc.page(at: hit.pageIndex))
            XCTAssertEqual(sel.pages.first, page, "选区必须落在命中的那一页")
            XCTAssertEqual(sel.bounds(for: page), hit.bounds.first, "选区位置应与搜索记录的 bounds 一致")
        }
        // 同页两处命中的选区位置不同（第一处在上方）
        let s0 = try XCTUnwrap(PDFDocumentService.selection(for: hits[0], in: doc)).bounds(for: doc.page(at: 0)!)
        let s1 = try XCTUnwrap(PDFDocumentService.selection(for: hits[1], in: doc)).bounds(for: doc.page(at: 0)!)
        XCTAssertGreaterThan(s0.midY, s1.midY)
    }

    // MARK: - R2-05 OCR：无效语言码必须报错；纠偏后图像与隐藏文字层对齐

    func testOCRRejectsUnsupportedLanguage() throws {
        XCTAssertThrowsError(try OCRService.makeSearchablePDF(url: src, outputURL: tmp.appendingPathComponent("ocr-bad.pdf"),
                                                              options: .init(languages: ["xx-YY"], dpi: 120))) { error in
            XCTAssertTrue("\(error)".contains("xx-YY"), "错误信息应指出无效的语言代码，实际 \(error)")
        }
        // 合法代码大小写不敏感、重复项去重
        XCTAssertEqual(try OCRService.validatedLanguages(["EN-us", "zh-hans", "en-US"], level: .accurate),
                       ["en-US", "zh-Hans"])
    }

    func testOCRCorrectionHelpersRotateImageAndBoxTogether() throws {
        // 正立参考图 U（800x500）：左上角黑块 + 上部文字
        let upright = try Self.uprightTextImage()

        // .up：原样，框不变
        let up = OCRService.uprighted(upright, displaySize: CGSize(width: 800, height: 500), orientation: .up)
        XCTAssertEqual(up.image.width, 800)
        XCTAssertEqual(up.image.height, 500)
        XCTAssertEqual(up.box, CGRect(x: 0, y: 0, width: 800, height: 500))

        // 把 U 顺时针转 90° 得到「需逆时针转 90° 摆正」的存储图（EXIF 8）→ Vision orientation = .left
        let storedCW = try Self.rotateClockwise(upright)
        let fixedCW = OCRService.uprighted(storedCW, displaySize: CGSize(width: 500, height: 800), orientation: .left)
        XCTAssertEqual(fixedCW.image.width, 800, "逆时针 90° 后应恢复横版")
        XCTAssertEqual(fixedCW.image.height, 500)
        XCTAssertEqual(fixedCW.box, CGRect(x: 0, y: 0, width: 800, height: 500), "页面框必须随图像一起交换宽高")
        // 黑块回到左上角
        let repCW = NSBitmapImageRep(cgImage: fixedCW.image)
        XCTAssertLessThan(try Self.brightness(repCW, x: 20, y: 20), 0.3, "摆正后左上角应为黑块")
        XCTAssertGreaterThan(try Self.brightness(repCW, x: 780, y: 480), 0.8)

        // 把 U 逆时针转 90° 得到「需顺时针转 90° 摆正」的存储图 → Vision orientation = .right
        let storedCCW = try Self.rotateCounterClockwise(upright)
        let fixedCCW = OCRService.uprighted(storedCCW, displaySize: CGSize(width: 500, height: 800), orientation: .right)
        XCTAssertEqual(fixedCCW.image.width, 800)
        XCTAssertEqual(fixedCCW.image.height, 500)
        XCTAssertEqual(fixedCCW.box, CGRect(x: 0, y: 0, width: 800, height: 500))
        let repCCW = NSBitmapImageRep(cgImage: fixedCCW.image)
        XCTAssertLessThan(try Self.brightness(repCCW, x: 20, y: 20), 0.3, "摆正后左上角应为黑块")
        XCTAssertGreaterThan(try Self.brightness(repCCW, x: 780, y: 480), 0.8)

        // .down：180° 翻转后黑块到右下角
        let upsideDown = try Self.rotate180(upright)
        let fixedDown = OCRService.uprighted(upsideDown, displaySize: CGSize(width: 800, height: 500), orientation: .down)
        XCTAssertEqual(fixedDown.box, CGRect(x: 0, y: 0, width: 800, height: 500))
        let repDown = NSBitmapImageRep(cgImage: fixedDown.image)
        XCTAssertLessThan(try Self.brightness(repDown, x: 20, y: 20), 0.3)
    }

    func testOCRSearchablePDFUsesJPEGAndTextStaysOnPage() throws {
        // 正立页面：可搜索 PDF 以 JPEG(DCTDecode) 嵌入位图，且隐藏文字层与文字位置对齐
        let img = try Self.uprightTextImage()
        let imgURL = tmp.appendingPathComponent("upright.png")
        try XCTUnwrap(Rasterizer.encode(img, format: .png)).write(to: imgURL)
        let pdf = tmp.appendingPathComponent("upright.pdf")
        try PDFPageBuilder.writeImagePDF(images: [imgURL], outputURL: pdf)
        let out = tmp.appendingPathComponent("ocr-upright.pdf")
        try OCRService.makeSearchablePDF(url: pdf, outputURL: out, options: .init(languages: ["en-US"], dpi: 150))

        let raw = try Data(contentsOf: out)
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains("/DCTDecode"), "可搜索 PDF 应以 DCTDecode 嵌入位图，避免体积暴涨")

        let outDoc = try PDFDocumentService.open(url: out)
        let page = try XCTUnwrap(outDoc.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        XCTAssertEqual(box.width, 800, accuracy: 1)
        XCTAssertEqual(box.height, 500, accuracy: 1)
        let hits = outDoc.findString("ORIENT", withOptions: []).filter { $0.pages.first == page }
        XCTAssertFalse(hits.isEmpty, "隐藏文字层应可搜索到关键词")
        for sel in hits {
            let b = sel.bounds(for: page)
            XCTAssertTrue(box.contains(b), "命中框 \(b) 超出页面")
            // 画面文字位于页面中部偏上，隐藏文字框应在页面上半部
            XCTAssertGreaterThan(b.midY, box.height * 0.45, "隐藏文字框 \(b) 应与画面中的文字位置一致")
        }
    }

    private static func uprightTextImage() throws -> CGImage {
        let w = 800, h = 500
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 20, y: CGFloat(h) - 60, width: 40, height: 40))   // 左上角方位标记
        let attr = NSAttributedString(string: "GERBEE ORIENT SAMPLE",
                                      attributes: [.font: NSFont.boldSystemFont(ofSize: 72)])
        let line = CTLineCreateWithAttributedString(attr)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.textPosition = CGPoint(x: (CGFloat(w) - width) / 2, y: 300)
        CTLineDraw(line, ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    /// 视觉上顺时针旋转 90°（左上角 → 右上角）
    private static func rotateClockwise(_ image: CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        let ctx = try XCTUnwrap(CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(w))
        ctx.rotate(by: -.pi / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    /// 视觉上逆时针旋转 90°（左上角 → 左下角）
    private static func rotateCounterClockwise(_ image: CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        let ctx = try XCTUnwrap(CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: CGFloat(h), y: 0)
        ctx.rotate(by: .pi / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    private static func rotate180(_ image: CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
        ctx.rotate(by: .pi)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    /// colorAt 取不到像素时报错，避免把 nil 当成通过
    private static func brightness(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> Double {
        let c = try XCTUnwrap(rep.colorAt(x: x, y: y), "取色失败 (\(x), \(y))")
        return Double(c.redComponent + c.greenComponent + c.blueComponent) / 3
    }


    // MARK: - R3-01 Word 导出（加密 PDF 可编辑 / 保版面产物路径）

    func testWordExportEditableEncryptedAndProducedPath() throws {
        let enc = tmp.appendingPathComponent("word-enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)

        // 可编辑策略：加密输入必须带密码，输出 RTF 含原文
        let rtf = tmp.appendingPathComponent("word-enc-out.rtf")
        XCTAssertThrowsError(try WordExporter.export(url: enc, to: rtf, strategy: .editable))
        try WordExporter.export(url: enc, to: rtf, strategy: .editable, password: "pw")
        let rtfText = try String(contentsOf: rtf, encoding: .utf8)
        XCTAssertTrue(rtfText.contains("Gerbee"), "可编辑导出应包含页面文本")

        // 保版面：临时解密后的输入名为 input.pdf，产物应为 input.docx（按 inputURL 主干，而非原始文件名）
        let workDir = tmp.appendingPathComponent("lo-work")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let decryptedInput = workDir.appendingPathComponent("input.pdf")
        XCTAssertEqual(WordExporter.producedDocxURL(workDir: workDir, inputURL: decryptedInput).lastPathComponent, "input.docx")
        let normalInput = workDir.appendingPathComponent("report.pdf")
        XCTAssertEqual(WordExporter.producedDocxURL(workDir: workDir, inputURL: normalInput).lastPathComponent, "report.docx")
    }

    func testWordExportLayoutPreservingEncryptedWithStubConverter() throws {
        // 用桩脚本模拟 LibreOffice：按 --outdir 与「实际传入的文件名主干」生成 .docx，
        // 完整复现加密 PDF 先解密为 input.pdf 再转换的链路（旧代码按原文件名查找产物会失败）
        let stubDir = tmp.appendingPathComponent("lo-stub")
        try FileManager.default.createDirectory(at: stubDir, withIntermediateDirectories: true)
        let stub = stubDir.appendingPathComponent("soffice-stub.sh")
        let script = """
        #!/bin/bash
        set -e
        OUTDIR=""
        INPUT=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --outdir) OUTDIR="$2"; shift 2 ;;
            *.pdf) INPUT="$1"; shift ;;
            *) shift ;;
          esac
        done
        STEM="$(basename "$INPUT" .pdf)"
        printf 'PK fake docx' > "$OUTDIR/$STEM.docx"
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let defaults = UserDefaults.standard
        let old = defaults.string(forKey: "GerbeePDFLibreOfficePath")
        defaults.set(stub.path, forKey: "GerbeePDFLibreOfficePath")
        defer {
            if let old { defaults.set(old, forKey: "GerbeePDFLibreOfficePath") }
            else { defaults.removeObject(forKey: "GerbeePDFLibreOfficePath") }
        }
        // 若本机装了真实 LibreOffice，findLibreOffice 会优先返回真实路径，此时跳过桩脚本测试
        guard let found = WordExporter.findLibreOffice(), found.path == stub.path else {
            throw XCTSkip("本机已安装真实 LibreOffice，跳过桩脚本测试")
        }

        let enc = tmp.appendingPathComponent("lo-enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        let out = tmp.appendingPathComponent("lo-layout.docx")
        try WordExporter.export(url: enc, to: out, strategy: .layoutPreserving, password: "pw")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), "加密 PDF 保版面导出应产出 DOCX")
        XCTAssertEqual(try Data(contentsOf: out), Data("PK fake docx".utf8))
    }

    // MARK: - R4-01~R4-08 四轮审计回归测试

    func testWatermarkOpacityNotDoubleApplied() throws {
        // 白底单页 PDF 上叠加 50% 不透明度纯红水印：
        // 若正确只乘一次 alpha，红字区域绿通道约 0.50；旧代码双重叠加（0.5^2=0.25）会让绿通道高达 ~0.75。
        let blank = tmp.appendingPathComponent("wm-blank.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        guard let ctx = CGContext(blank as CFURL, mediaBox: &box, nil) else {
            return XCTFail("创建测试 PDF 失败")
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(box)
        ctx.endPDFPage()
        ctx.closePDF()

        let out = tmp.appendingPathComponent("wm-out.pdf")
        let opts = WatermarkOptions(text: "MMMM", fontSize: 100,
                                    color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                                    opacity: 0.5, rotationDegrees: 0, layout: .center)
        try DocumentEnhancement.addWatermark(url: blank, options: opts, outputURL: out)

        let doc = try PDFDocumentService.open(url: out)
        let page = try XCTUnwrap(doc.page(at: 0))
        let img = try XCTUnwrap(PDFExtrasSupport.renderRGB(page: page, dpi: 72))
        let rep = NSBitmapImageRep(cgImage: img)
        var minGreen = 1.0
        for y in 0..<img.height {
            for x in 0..<img.width {
                if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.85, c.greenComponent < minGreen {
                    minGreen = Double(c.greenComponent)
                }
            }
        }
        XCTAssertLessThan(minGreen, 0.62, "50% 红色水印绿通道应约 0.5（实测 \(minGreen)），不应被双重透明衰减到 0.75")
    }

    func testChangePageSizeOriginalAndCustomLandscape() throws {
        // 1) .original（「保持当前尺寸」）应成功保留原尺寸而非抛错
        let keepOut = tmp.appendingPathComponent("size-original.pdf")
        try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .original), outputURL: keepOut)
        let keepDoc = try PDFDocumentService.open(url: keepOut)
        let keepSize = try XCTUnwrap(keepDoc.page(at: 0)).bounds(for: .mediaBox).size
        XCTAssertEqual(keepSize.width, 595, accuracy: 1)
        XCTAssertEqual(keepSize.height, 842, accuracy: 1)

        // 2) 自定义横向尺寸 800×400 显式指定 .landscape 时不应被反向翻转为 400×800
        let landOut = tmp.appendingPathComponent("size-custom-land.pdf")
        try PageLayoutService.changePageSize(
            url: src,
            options: .init(targetPreset: .custom, customSize: CGSize(width: 800, height: 400), orientation: .landscape),
            outputURL: landOut)
        let landDoc = try PDFDocumentService.open(url: landOut)
        let landSize = try XCTUnwrap(landDoc.page(at: 0)).bounds(for: .mediaBox).size
        XCTAssertEqual(landSize.width, 800, accuracy: 1)
        XCTAssertEqual(landSize.height, 400, accuracy: 1)

        // 3) 自定义横向尺寸显式指定 .portrait 时应归一化为 400×800
        let portOut = tmp.appendingPathComponent("size-custom-port.pdf")
        try PageLayoutService.changePageSize(
            url: src,
            options: .init(targetPreset: .custom, customSize: CGSize(width: 800, height: 400), orientation: .portrait),
            outputURL: portOut)
        let portDoc = try PDFDocumentService.open(url: portOut)
        let portSize = try XCTUnwrap(portDoc.page(at: 0)).bounds(for: .mediaBox).size
        XCTAssertEqual(portSize.width, 400, accuracy: 1)
        XCTAssertEqual(portSize.height, 800, accuracy: 1)
    }

    func testHalveHorizontalPreservesTopThenBottomOrder() throws {
        let onePage = tmp.appendingPathComponent("halve-src.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(onePage as CFURL, mediaBox: &box, nil) else {
            return XCTFail("创建测试 PDF 失败")
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(box)
        let top = NSAttributedString(string: "TopSectionAlpha", attributes: [.font: NSFont.systemFont(ofSize: 22)])
        ctx.textPosition = CGPoint(x: 60, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(top), ctx)
        let bot = NSAttributedString(string: "BottomSectionBeta", attributes: [.font: NSFont.systemFont(ofSize: 22)])
        ctx.textPosition = CGPoint(x: 60, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(bot), ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        let out = tmp.appendingPathComponent("halve-horiz.pdf")
        try PageLayoutService.halvePages(url: onePage, vertical: false, outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        let p0 = doc.page(at: 0)?.string ?? ""
        let p1 = doc.page(at: 1)?.string ?? ""
        XCTAssertTrue(p0.contains("TopSectionAlpha"), "横切第 1 页应为上半页，实际：\(p0)")
        XCTAssertFalse(p0.contains("BottomSectionBeta"))
        XCTAssertTrue(p1.contains("BottomSectionBeta"), "横切第 2 页应为下半页，实际：\(p1)")
        XCTAssertFalse(p1.contains("TopSectionAlpha"))
    }

    func testWorkflowExportWordDoesNotOverwriteAndEdgeGuards() throws {
        // 1) 工作流连续两次导出 Word（RTF）不应互相覆盖
        let dir = tmp.appendingPathComponent("wf-word")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out1 = dir.appendingPathComponent("run1.pdf")
        let out2 = dir.appendingPathComponent("run2.pdf")
        let r1 = try PDFWorkflowRunner.run(inputURL: src, outputURL: out1, steps: [.exportWordEditable])
        let r2 = try PDFWorkflowRunner.run(inputURL: src, outputURL: out2, steps: [.exportWordEditable])
        let rtf1 = try XCTUnwrap(r1.producedFiles.first(where: { $0.pathExtension == "rtf" }))
        let rtf2 = try XCTUnwrap(r2.producedFiles.first(where: { $0.pathExtension == "rtf" }))
        XCTAssertNotEqual(rtf1.path, rtf2.path, "两次工作流导出的 RTF 不应覆盖同一路径")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rtf1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rtf2.path))

        // 2) crop 传入全部越界页码应抛 invalidSelection
        XCTAssertThrowsError(try PageLayoutService.crop(
            url: src,
            options: .init(rect: CGRect(x: 0, y: 0, width: 200, height: 200), pageIndices: [99]),
            outputURL: tmp.appendingPathComponent("crop-bad.pdf")))

        // 3) poster 在缩放后尺寸小于重叠量时仍至少产出 1×1 块而非报错
        let posterOut = tmp.appendingPathComponent("poster-small.pdf")
        let grid = try PageLayoutService.makePoster(url: src, options: .init(scale: 0.1, overlap: 100), outputURL: posterOut)
        XCTAssertGreaterThanOrEqual(grid.columns, 1)
        XCTAssertGreaterThanOrEqual(grid.rows, 1)

        // 4) writeImagePDF 全部图片解码失败时不应留下空壳文件
        let fakeImg = tmp.appendingPathComponent("corrupt.png")
        try Data("not an image".utf8).write(to: fakeImg)
        let badPDF = tmp.appendingPathComponent("should-not-exist.pdf")
        XCTAssertThrowsError(try PDFPageBuilder.writeImagePDF(images: [fakeImg], outputURL: badPDF))
        XCTAssertFalse(FileManager.default.fileExists(atPath: badPDF.path), "全部图片失败时不应遗留空壳 PDF")
    }

    func testOwnerOnlyEncryptedPDFBookmarksWithoutPassword() throws {
        // 仅设置所有者密码（空打开密码）：PDFKit 无需密码即可打开，写书签也不应误报需要密码
        let doc = try PDFDocumentService.open(url: src)
        let ownerOnly = tmp.appendingPathComponent("owner-only.pdf")
        XCTAssertTrue(doc.write(to: ownerOnly, withOptions: [
            .ownerPasswordOption: "owner123",
        ]))
        let bmOut = tmp.appendingPathComponent("owner-only-bm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "第一章", pageIndex: 0)], to: ownerOnly, outputURL: bmOut)
        let reopened = try PDFDocumentService.open(url: bmOut)
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: reopened).first?.title, "第一章")
    }

    func testPageDimensionInfoStandardPapersAndRotation() throws {
        // 1) A4 纵向 (595.28 x 841.89 pt = 210.0 x 297.0 mm)
        let a4 = PageDimensionInfo(widthPt: 595.28, heightPt: 841.89)
        XCTAssertEqual(a4.paperLabel, "A4")
        XCTAssertEqual(a4.orientationLabel, "纵向")
        XCTAssertEqual(a4.badgeText, "A4 纵向")
        XCTAssertEqual(a4.mmText, "210.0 × 297.0 mm")

        // 2) Letter 横向 (792 x 612 pt)
        let letterLandscape = PageDimensionInfo(widthPt: 792, heightPt: 612)
        XCTAssertEqual(letterLandscape.paperLabel, "Letter")
        XCTAssertEqual(letterLandscape.orientationLabel, "横向")

        // 3) 旋转 90° 的 A4 页面应自动互换宽高，并优先使用 CropBox
        let doc = try PDFDocumentService.open(url: src)
        let page = try XCTUnwrap(doc.page(at: 0))
        page.setBounds(CGRect(x: 0, y: 0, width: 595.28, height: 841.89), for: .mediaBox)
        page.setBounds(CGRect(x: 0, y: 0, width: 595.28, height: 841.89), for: .cropBox)
        page.rotation = 90
        let rotatedDim = PageDimensionInfo.from(page: page)
        XCTAssertEqual(rotatedDim.paperLabel, "A4")
        XCTAssertEqual(rotatedDim.orientationLabel, "横向")
        XCTAssertGreaterThan(rotatedDim.widthMm, rotatedDim.heightMm)

        // 4) 非标准自定义尺寸不应误识别为纸型
        let custom = PageDimensionInfo(widthPt: 300, heightPt: 300)
        XCTAssertNil(custom.paperLabel)
        XCTAssertEqual(custom.orientationLabel, "方形")
    }

    func testReorderPagesMoveSequencePreservesContentOrder() throws {
        // 构造 4 页带独立标记的 PDF，将第 4 页（索引 3）拖到第 2 页（索引 1）
        let fourPage = tmp.appendingPathComponent("four-pages.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let ctx = CGContext(fourPage as CFURL, mediaBox: &box, nil)!
        let markers = ["PageOneAlpha", "PageTwoBeta", "PageThreeGamma", "PageFourDelta"]
        for m in markers {
            ctx.beginPDFPage(nil)
            let attr = NSAttributedString(string: m, attributes: [.font: NSFont.systemFont(ofSize: 24)])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 40, y: 200)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()

        var newOrder = Array(0..<4)
        let moved = newOrder.remove(at: 3)
        newOrder.insert(moved, at: 1) // 期望: [0, 3, 1, 2]
        let out = tmp.appendingPathComponent("reordered.pdf")
        try PDFDocumentService.reorder(url: fourPage, newOrder: newOrder, outputURL: out)

        let reopened = try PDFDocumentService.open(url: out)
        XCTAssertEqual(reopened.pageCount, 4)
        XCTAssertTrue((reopened.page(at: 0)?.string ?? "").contains("PageOneAlpha"))
        XCTAssertTrue((reopened.page(at: 1)?.string ?? "").contains("PageFourDelta"))
        XCTAssertTrue((reopened.page(at: 2)?.string ?? "").contains("PageTwoBeta"))
        XCTAssertTrue((reopened.page(at: 3)?.string ?? "").contains("PageThreeGamma"))
    }
}

// MARK: - v0.3.6：侧栏拖入外部 PDF/图片插入页面 & ⌘/⇧ 多选页逻辑

extension RegressionTests {
    private func makeMarkerPDF(_ url: URL, markers: [String]) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for m in markers {
            ctx.beginPDFPage(nil)
            let attr = NSAttributedString(string: m, attributes: [.font: NSFont.systemFont(ofSize: 24)])
            ctx.textPosition = CGPoint(x: 40, y: 200)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func makeTestPNG(_ url: URL, width: Int = 300, height: Int = 200) throws {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw PDFEngineError.writeFailed("bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw PDFEngineError.writeFailed("png")
        }
        try data.write(to: url)
    }

    private func pageTexts(_ url: URL) throws -> [String] {
        let doc = try PDFDocumentService.open(url: url)
        return (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
    }

    func testInsertExternalPDFAtEndAndMiddle() throws {
        let base = tmp.appendingPathComponent("base-insert.pdf")
        let other = tmp.appendingPathComponent("other-insert.pdf")
        try makeMarkerPDF(base, markers: ["BaseOne", "BaseTwo"])
        try makeMarkerPDF(other, markers: ["ExtraOne", "ExtraTwo"])

        // 插到末尾（insertIndex == pageCount，对应拖到第 1 页缩略图下方→第 2 页）
        let appended = tmp.appendingPathComponent("appended.pdf")
        try PDFDocumentService.insertPages(baseURL: base, insertIndex: 2, sources: [other], outputURL: appended)
        XCTAssertEqual(try PDFDocumentService.summary(url: appended).pageCount, 4)
        let appendedTexts = try pageTexts(appended)
        XCTAssertTrue(appendedTexts[0].contains("BaseOne"))
        XCTAssertTrue(appendedTexts[1].contains("BaseTwo"))
        XCTAssertTrue(appendedTexts[2].contains("ExtraOne"))
        XCTAssertTrue(appendedTexts[3].contains("ExtraTwo"))

        // 插到第 1 页之前（insertIndex == 0）
        let prepended = tmp.appendingPathComponent("prepended.pdf")
        try PDFDocumentService.insertPages(baseURL: base, insertIndex: 0, sources: [other], outputURL: prepended)
        let prependedTexts = try pageTexts(prepended)
        XCTAssertEqual(prependedTexts.count, 4)
        XCTAssertTrue(prependedTexts[0].contains("ExtraOne"))
        XCTAssertTrue(prependedTexts[1].contains("ExtraTwo"))
        XCTAssertTrue(prependedTexts[2].contains("BaseOne"))
        XCTAssertTrue(prependedTexts[3].contains("BaseTwo"))
    }

    func testInsertExternalImageAsPage() throws {
        let base = tmp.appendingPathComponent("base-img.pdf")
        try makeMarkerPDF(base, markers: ["BaseOnly"])
        let img = tmp.appendingPathComponent("extra.png")
        try makeTestPNG(img)

        let out = tmp.appendingPathComponent("base-with-img.pdf")
        try PDFDocumentService.insertPages(baseURL: base, insertIndex: 1, sources: [img], outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("BaseOnly"))
        let insertedPage = try XCTUnwrap(doc.page(at: 1))
        XCTAssertEqual(insertedPage.bounds(for: .mediaBox).width, 300, accuracy: 2)
        XCTAssertEqual(insertedPage.bounds(for: .mediaBox).height, 200, accuracy: 2)
    }

    func testInsertExternalPDFSupportsRotationAndEncryptedBase() throws {
        let base = tmp.appendingPathComponent("base-rot.pdf")
        try makeMarkerPDF(base, markers: ["BaseA", "BaseB"])
        // 给当前文档第 1 页加旋转，插入后应保留旋转
        let rotated = tmp.appendingPathComponent("base-rotated.pdf")
        try PDFDocumentService.rotatePages(url: base, pageIndices: [0], rotation: 90, outputURL: rotated)
        let other = tmp.appendingPathComponent("other-insert2.pdf")
        try makeMarkerPDF(other, markers: ["OtherX"])
        let out = tmp.appendingPathComponent("rot-insert.pdf")
        try PDFDocumentService.insertPages(baseURL: rotated, insertIndex: 1, sources: [other], outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertEqual(doc.page(at: 0)?.rotation, 90)
        XCTAssertTrue((doc.page(at: 1)?.string ?? "").contains("OtherX"))
        XCTAssertEqual(doc.page(at: 2)?.rotation, 0)

        // 加密当前文档 + 加密待插入文档
        let encBase = tmp.appendingPathComponent("base-enc.pdf")
        try DocumentEnhancement.encrypt(url: base, userPassword: "bpw", ownerPassword: nil, outputURL: encBase)
        let encOther = tmp.appendingPathComponent("other-enc.pdf")
        try DocumentEnhancement.encrypt(url: other, userPassword: "x", ownerPassword: nil, outputURL: encOther)
        let out2 = tmp.appendingPathComponent("enc-insert.pdf")
        XCTAssertThrowsError(try PDFDocumentService.insertPages(baseURL: encBase, insertIndex: 1,
                                                                sources: [encOther], outputURL: out2))
    }

    func testReorderedOrderSingleAndMultiPage() {
        // 单页向前 / 向后 / 原位不动
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 5, moving: [0], insertSlot: 0), [0, 1, 2, 3, 4])
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 5, moving: [0], insertSlot: 1), [0, 1, 2, 3, 4])
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 5, moving: [0], insertSlot: 2), [1, 0, 2, 3, 4])
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 5, moving: [3], insertSlot: 1), [0, 3, 1, 2, 4])

        // 多页非连续拖拽到末尾或中间
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 6, moving: [0, 2, 4], insertSlot: 6), [1, 3, 5, 0, 2, 4])
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 6, moving: [4, 2, 2], insertSlot: 1), [0, 2, 4, 1, 3, 5])
        XCTAssertEqual(PDFDocumentService.reorderedOrder(totalCount: 4, moving: [-1, 99], insertSlot: 2), [0, 1, 2, 3])
    }

    func testReorderMultiplePDFPagesEndToEnd() throws {
        let src = tmp.appendingPathComponent("multi-reorder-src.pdf")
        try makeMarkerPDF(src, markers: ["M1", "M2", "M3", "M4"])
        let rotated = tmp.appendingPathComponent("multi-reorder-rot.pdf")
        try PDFDocumentService.rotatePages(url: src, pageIndices: [0], rotation: 90, outputURL: rotated)

        let out = tmp.appendingPathComponent("multi-reorder-out.pdf")
        try PDFDocumentService.reorderMultiple(url: rotated, moving: [0, 2], insertSlot: 4, outputURL: out)
        let texts = try pageTexts(out)
        XCTAssertEqual(texts.count, 4)
        XCTAssertTrue(texts[0].contains("M2"))
        XCTAssertTrue(texts[1].contains("M4"))
        XCTAssertTrue(texts[2].contains("M1"))
        XCTAssertTrue(texts[3].contains("M3"))

        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.page(at: 2)?.rotation, 90)
    }

    func testSuggestedExtractFileName() {
        XCTAssertEqual(PDFDocumentService.suggestedExtractFileName(baseName: "合同", pageIndices: [1]), "合同-第2页.pdf")
        XCTAssertEqual(PDFDocumentService.suggestedExtractFileName(baseName: "合同", pageIndices: [1, 2, 3]), "合同-第2-4页.pdf")
        XCTAssertEqual(PDFDocumentService.suggestedExtractFileName(baseName: "合同", pageIndices: [4, 0, 2, 3]), "合同-第1,3-5页.pdf")
        XCTAssertEqual(PDFDocumentService.suggestedExtractFileName(baseName: "a/b:c", pageIndices: Array(stride(from: 0, to: 30, by: 2))),
                       "a-b-c-提取15页.pdf")
    }

    func testFontMatcherExactAndApproximateMatching() {
        // 1. 剥离 PDF 6位子集前缀 + 系统已安装字体 -> 完美匹配
        XCTAssertEqual(PDFFontMatcher.stripSubsetPrefix("ABCDEF+Helvetica-Bold"), "Helvetica-Bold")
        XCTAssertEqual(PDFFontMatcher.stripSubsetPrefix("NoPrefixFont"), "NoPrefixFont")
        let exact = PDFFontMatcher.match(pdfFontName: "AAAAAB+Helvetica-Bold", sampleText: "Contract Title", size: 18)
        XCTAssertEqual(exact.quality, .exact)
        XCTAssertEqual(exact.matchedFontName, "Helvetica-Bold")

        // 2. 系统未安装字体（如 Windows 微软雅黑 / Calibri / SimSun）-> 智能近似匹配
        let yahei = PDFFontMatcher.match(pdfFontName: "BCDEEE+MicrosoftYaHei", sampleText: "甲乙双方合同金额", size: 14)
        XCTAssertEqual(yahei.quality, .approximate)
        XCTAssertFalse(yahei.matchedFontName.isEmpty)

        let simsun = PDFFontMatcher.match(pdfFontName: "XYZABC+SimSun", sampleText: "正文宋体测试", size: 12)
        XCTAssertEqual(simsun.quality, .approximate)
        XCTAssertTrue(simsun.matchedFontName.contains("Song") || simsun.matchedFontName.contains("PingFang"))

        let calibriBold = PDFFontMatcher.match(pdfFontName: "GHIJKL+Calibri-Bold", sampleText: "Summary", size: 16)
        XCTAssertEqual(calibriBold.quality, .approximate)
        XCTAssertTrue(calibriBold.isBold)

        let families = PDFFontMatcher.availableSystemFontFamilies()
        XCTAssertFalse(families.isEmpty)
        XCTAssertTrue(families.contains(where: { $0.isRecommended }))
    }

    func testTextEditExtractAndApplyVectorAndCleanModes() throws {
        let src = tmp.appendingPathComponent("text-edit-src.pdf")
        try makeMarkerPDF(src, markers: ["OldAmount1000", "PageTwoKeep"])

        // 提取第一页文本块并确认字体匹配
        var blocks = try PDFTextEditService.extractEditableBlocks(url: src, pageIndex: 0)
        XCTAssertFalse(blocks.isEmpty)
        blocks[0].editedText = "NewAmount9999"
        blocks[0].fontSize = 20

        // 1. 纯矢量模式修改第 1 页，第 2 页原样保留
        let vectorOut = tmp.appendingPathComponent("text-edit-vector.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: blocks], removeUnderlyingText: false, outputURL: vectorOut)
        let vTexts = try pageTexts(vectorOut)
        XCTAssertEqual(vTexts.count, 2)
        XCTAssertTrue(vTexts[0].contains("NewAmount9999"))
        XCTAssertTrue(vTexts[1].contains("PageTwoKeep"))

        // 2. 清除旧字底稿模式：旧字不再能被搜到，新字保留为矢量可搜索文本
        let cleanOut = tmp.appendingPathComponent("text-edit-clean.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: blocks], removeUnderlyingText: true, outputURL: cleanOut)
        let cTexts = try pageTexts(cleanOut)
        XCTAssertEqual(cTexts.count, 2)
        XCTAssertTrue(cTexts[0].contains("NewAmount9999"))
        XCTAssertFalse(cTexts[0].contains("OldAmount1000"))
        XCTAssertTrue(cTexts[1].contains("PageTwoKeep"))
    }
}

// MARK: - V1-R4-01: CLI 参数按子命令隔离布尔开关

extension RegressionTests {
    func testCLIPerCommandSwitchIsolation() {
        // ask --json 是无值开关，不能吞掉 --question
        let ask = CLIArgumentParser.parse(command: "ask", args: ["doc.pdf", "--json", "--question", "hello", "--top", "3"])
        XCTAssertEqual(ask.positionals, ["doc.pdf"])
        XCTAssertTrue(ask.switches.contains("json"))
        XCTAssertEqual(ask.flags["question"], "hello")
        XCTAssertEqual(ask.flags["top"], "3")

        // compare --json 是带值选项，不能丢失输出路径
        let cmp = CLIArgumentParser.parse(command: "compare", args: ["a.pdf", "b.pdf", "--mode", "both", "--json", "cmp.json"])
        XCTAssertEqual(cmp.positionals, ["a.pdf", "b.pdf"])
        XCTAssertEqual(cmp.flags["json"], "cmp.json")
        XCTAssertFalse(cmp.switches.contains("json"))
        XCTAssertEqual(cmp.flags["mode"], "both")

        // invoice-pack --json 是带值选项
        let inv = CLIArgumentParser.parse(command: "invoice-pack", args: ["a.pdf", "--out", "p.pdf", "--json", "info.json"])
        XCTAssertEqual(inv.positionals, ["a.pdf"])
        XCTAssertEqual(inv.flags["out"], "p.pdf")
        XCTAssertEqual(inv.flags["json"], "info.json")
        XCTAssertFalse(inv.switches.contains("json"))

        // nup / booklet --marks 是无值开关，不能吞掉 --out
        let nup = CLIArgumentParser.parse(command: "nup", args: ["in.pdf", "--marks", "--out", "out.pdf"])
        XCTAssertEqual(nup.positionals, ["in.pdf"])
        XCTAssertTrue(nup.switches.contains("marks"))
        XCTAssertEqual(nup.flags["out"], "out.pdf")
        let booklet = CLIArgumentParser.parse(command: "booklet", args: ["in.pdf", "--marks", "--out", "out.pdf"])
        XCTAssertEqual(booklet.positionals, ["in.pdf"])
        XCTAssertTrue(booklet.switches.contains("marks"))
        XCTAssertEqual(booklet.flags["out"], "out.pdf")

        // bleed --marks 是带值选项（crop,fold）
        let bleed = CLIArgumentParser.parse(command: "bleed", args: ["in.pdf", "--marks", "crop,fold", "--out", "out.pdf"])
        XCTAssertEqual(bleed.positionals, ["in.pdf"])
        XCTAssertEqual(bleed.flags["marks"], "crop,fold")
        XCTAssertFalse(bleed.switches.contains("marks"))
        XCTAssertEqual(bleed.flags["out"], "out.pdf")

        // 旧式 =1 / 1 布尔写法不污染位置参数
        let img = CLIArgumentParser.parse(command: "images", args: ["in.pdf", "--grayscale=1", "--transparent", "1", "--out", "imgs"])
        XCTAssertEqual(img.positionals, ["in.pdf"])
        XCTAssertTrue(img.switches.contains("grayscale"))
        XCTAssertTrue(img.switches.contains("transparent"))
        XCTAssertEqual(img.flags["out"], "imgs")
    }
}