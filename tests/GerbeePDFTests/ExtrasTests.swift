// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import PDFExtrasKit

/// 扩展能力（v0.2.0）吸烟测试：提取图片、裁剪、改纸张、N 合 1、小册子、海报、拆半、
/// 修复、拍平、颜色、元数据、对比、导入、工作流、打印准备。
final class ExtrasTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!
    private var imgPDF: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-extras-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makeRichPDF(src, pages: 2)
        imgPDF = src
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// 生成带文字、红色块与 JPEG 内嵌图片的测试 PDF。
    static func makeRichPDF(_ url: URL, pages: Int) throws {
        let cg = CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        let img = cg.makeImage()!
        let jpeg = NSMutableData()
        let dest = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let jcg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(jpeg, nil)!, 0, nil)!

        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); ctx.fill(box)
            ctx.draw(jcg, in: CGRect(x: 60, y: 500, width: 160, height: 120))
            let attr = NSAttributedString(string: "Gerbee extras page \(i + 1)",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 60, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 60, y: 60, width: 100, height: 60))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testExtractImages() throws {
        let out = tmp.appendingPathComponent("imgs")
        let results = try PDFImageExtractor.extractImages(from: imgPDF, outputDirectory: out)
        XCTAssertFalse(results.isEmpty)
        let saved = results.compactMap { $0.fileURL }
        XCTAssertFalse(saved.isEmpty)
        for f in saved { XCTAssertTrue(FileManager.default.fileExists(atPath: f.path)) }
        // 两页引用同一张图，默认去重后只应产出 1 张
        XCTAssertEqual(saved.count, 1, "相同图片应被去重")
    }

    func testCrop() throws {
        let out = tmp.appendingPathComponent("crop.pdf")
        try PageLayoutService.crop(url: src, options: .init(rect: CGRect(x: 50, y: 50, width: 300, height: 400)), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 300, height: 400))
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Gerbee"))
    }

    func testChangePageSize() throws {
        let out = tmp.appendingPathComponent("a5.pdf")
        try PageLayoutService.changePageSize(url: src, options: .init(targetPreset: .a5), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 419.53, accuracy: 1)
        XCTAssertEqual(size.height, 595.28, accuracy: 1)
    }

    func testNUpAndBookletAndPosterAndHalve() throws {
        let nup = tmp.appendingPathComponent("nup.pdf")
        try PageLayoutService.nUp(url: src, options: .init(columns: 2, rows: 1), outputURL: nup)
        XCTAssertEqual(try PDFDocumentService.open(url: nup).pageCount, 1)

        let booklet = tmp.appendingPathComponent("booklet.pdf")
        let padded = try PageLayoutService.makeBooklet(url: src, options: .init(landscape: true), outputURL: booklet)
        XCTAssertEqual(padded, 4)
        let bookletDoc = try PDFDocumentService.open(url: booklet)
        XCTAssertEqual(bookletDoc.pageCount, 2)
        XCTAssertEqual(bookletDoc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 841.89, height: 595.28))

        let poster = tmp.appendingPathComponent("poster.pdf")
        let grid = try PageLayoutService.makePoster(url: src, options: .init(scale: 2), outputURL: poster)
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual(grid.rows, 2)
        XCTAssertEqual(grid.pageCount, 8)

        let halve = tmp.appendingPathComponent("halve.pdf")
        try PageLayoutService.halvePages(url: src, vertical: true, outputURL: halve)
        let halveDoc = try PDFDocumentService.open(url: halve)
        XCTAssertEqual(halveDoc.pageCount, 4)
        XCTAssertEqual(halveDoc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 297.5, height: 842))
    }

    func testRepairBrokenPDF() throws {
        let data = try Data(contentsOf: src)
        let broken = tmp.appendingPathComponent("broken.pdf")
        try (data.prefix(data.count - 120) + Data("garbage".utf8)).write(to: broken)
        XCTAssertNil(PDFDocument(url: broken), "截断后的文件应打不开")

        let out = tmp.appendingPathComponent("fixed.pdf")
        let result = try PDFRepairService.repair(url: broken, outputURL: out)
        XCTAssertEqual(result.pageCount, 2)
        XCTAssertTrue(result.method.contains("重建交叉引用表"))
        XCTAssertEqual(try PDFDocumentService.open(url: out).pageCount, 2)
    }

    func testFlattenAnnotations() throws {
        // 先给 src 加一个高亮批注
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let ann = PDFAnnotation(bounds: CGRect(x: 60, y: 380, width: 200, height: 40), forType: .highlight, withProperties: nil)
        ann.color = NSColor.yellow.withAlphaComponent(0.4)
        page.addAnnotation(ann)
        let annotated = tmp.appendingPathComponent("annotated.pdf")
        XCTAssertTrue(doc.write(to: annotated))
        XCTAssertEqual(try PDFDocumentService.open(url: annotated).page(at: 0)!.annotations.count, 1)

        let flat = tmp.appendingPathComponent("flat.pdf")
        try FlattenService.flatten(url: annotated, outputURL: flat)
        let flatDoc = try PDFDocumentService.open(url: flat)
        XCTAssertEqual(flatDoc.page(at: 0)!.annotations.count, 0)
        XCTAssertTrue((flatDoc.page(at: 0)?.string ?? "").contains("Gerbee"))
    }

    func testColorService() throws {
        let gray = tmp.appendingPathComponent("gray.pdf")
        try ColorService.convert(url: src, options: .init(mode: .grayscale, dpi: 72), outputURL: gray)
        // PDFPage.document 是 weak 引用：必须先持有 PDFDocument，否则绘制时宿主已释放
        let grayDoc = try PDFDocumentService.open(url: gray)
        let grayPage = grayDoc.page(at: 0)!
        let img = PDFExtrasSupport.renderRGB(page: grayPage, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var colored = 0
        for y in stride(from: 0, to: img.height, by: 5) {
            for x in stride(from: 0, to: img.width, by: 5) {
                if let c = rep.colorAt(x: x, y: y),
                   abs(c.redComponent - c.greenComponent) > 0.05 || abs(c.greenComponent - c.blueComponent) > 0.05 { colored += 1 }
            }
        }
        XCTAssertEqual(colored, 0, "灰度输出不应包含彩色像素")

        let invert = tmp.appendingPathComponent("invert.pdf")
        try ColorService.convert(url: src, options: .init(mode: .invert, dpi: 72), outputURL: invert)
        XCTAssertEqual(try PDFDocumentService.open(url: invert).pageCount, 2)
    }

    func testMetadata() throws {
        let out = tmp.appendingPathComponent("meta.pdf")
        try MetadataService.write(.init(title: "测试标题", author: "作者", subject: "主题",
                                        keywords: ["k1", "k2"], creator: "G", producer: "P"),
                                  to: src, outputURL: out)
        let m = try MetadataService.read(from: out)
        XCTAssertEqual(m.title, "测试标题")
        XCTAssertEqual(m.author, "作者")
        XCTAssertEqual(m.keywords, ["k1", "k2"])
    }

    func testCompare() throws {
        // 相同文档：全部一致
        let same = try PDFCompareService.compare(left: src, right: src)
        XCTAssertEqual(same.changedPages, 0)
        XCTAssertEqual(same.identicalPages, 2)

        // 改动第 2 页内容：应检测到差异
        let changed = tmp.appendingPathComponent("changed.pdf")
        let doc = try PDFDocumentService.open(url: src)
        doc.page(at: 1)!.setBounds(CGRect(x: 0, y: 0, width: 300, height: 300), for: .cropBox)
        doc.write(to: changed)
        let result = try PDFCompareService.compare(left: src, right: changed)
        XCTAssertGreaterThanOrEqual(result.changedPages, 1)
    }

    // MARK: R2-03 对比 / 工作流：左右文档各自的密码都要传到引擎

    func testCompareEncryptedWithSeparatePasswords() throws {
        let left = tmp.appendingPathComponent("cmp-left.pdf")
        let right = tmp.appendingPathComponent("cmp-right.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "leftpw", ownerPassword: nil, outputURL: left)
        try DocumentEnhancement.encrypt(url: src, userPassword: "rightpw", ownerPassword: nil, outputURL: right)
        // 不带密码 / 只带左侧密码：应失败，而不是静默得到错误结果
        XCTAssertThrowsError(try PDFCompareService.compare(left: left, right: right))
        XCTAssertThrowsError(try PDFCompareService.compare(left: left, right: right, password: "leftpw"))
        // 左右各自密码
        let result = try PDFCompareService.compare(left: left, right: right, password: "leftpw", rightPassword: "rightpw")
        XCTAssertEqual(result.changedPages, 0)
        XCTAssertEqual(result.identicalPages, 2)
    }

    func testWorkflowOnEncryptedInput() throws {
        let enc = tmp.appendingPathComponent("wf-enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        XCTAssertThrowsError(try PDFWorkflowRunner.run(inputURL: enc, outputURL: tmp.appendingPathComponent("wf-x.pdf"),
                                                       steps: [.flatten]))
        let out = tmp.appendingPathComponent("wf-enc-out.pdf")
        let result = try PDFWorkflowRunner.run(inputURL: enc, outputURL: out,
                                               steps: [.setMetadata(title: "WF", author: "", subject: "", keywords: ""),
                                                       .flatten],
                                               password: "pw")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.finalURL.path))
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Gerbee"), "工作流结果不应是空白页")
    }

    func testImport() throws {
        let html = tmp.appendingPathComponent("a.html")
        try "<html><head><meta charset='utf-8'></head><body><h1>标题</h1><p>Hello 中文</p></body></html>"
            .write(to: html, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("html.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: html, outputURL: out)
        XCTAssertEqual(pages, 1)
        let doc = try PDFDocumentService.open(url: out)
        let text = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("标题"))
        XCTAssertTrue(text.contains("Hello"))

        let md = tmp.appendingPathComponent("b.md")
        try "# 标题\n\n- 项目一\n- **加粗** 文本\n".write(to: md, atomically: true, encoding: .utf8)
        let mdOut = tmp.appendingPathComponent("md.pdf")
        XCTAssertEqual(try PDFImportService.importToPDF(inputURL: md, outputURL: mdOut), 1)
        XCTAssertTrue((try PDFDocumentService.open(url: mdOut).page(at: 0)?.string ?? "").contains("加粗"))
    }

    func testWorkflow() throws {
        let out = tmp.appendingPathComponent("wf.pdf")
        let result = try PDFWorkflowRunner.run(inputURL: src, outputURL: out,
                                               steps: [.setMetadata(title: "WF", author: "", subject: "", keywords: ""),
                                                       .watermark(text: "机密", opacity: 0.2, layout: .tiled),
                                                       .flatten])
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.finalURL.path))
        XCTAssertEqual(try PDFDocumentService.open(url: out).pageCount, 2)
        XCTAssertEqual(try MetadataService.read(from: out).title, "WF")
    }
}
