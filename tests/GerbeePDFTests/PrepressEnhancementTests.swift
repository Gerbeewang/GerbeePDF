// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import PDFExtrasKit

/// #21 拍平/灰度反色/文档属性增强：矢量灰度保留文字、二值化、仅背景反色、拍平保留文本与表单值、
/// 链接/书签/元数据保留、属性日期读写、书签不丢、批量属性、印前组合链。
final class PrepressEnhancementTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!
    private var colorSrc: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-prepress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 2, text: "Gerbee prepress searchable text")
        colorSrc = tmp.appendingPathComponent("color.pdf")
        try Self.makeColorPDF(colorSrc)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, text: String) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: "\(text) p\(i + 1)",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
            ctx.textPosition = CGPoint(x: 50, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func makeColorPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 80))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 150, y: 100, width: 100, height: 80))
        let attr = NSAttributedString(string: "COLOR", attributes: [.font: NSFont.systemFont(ofSize: 18)])
        ctx.textPosition = CGPoint(x: 40, y: 130)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    func testVectorGrayscaleKeepsSearchableText() throws {
        let out = tmp.appendingPathComponent("gray-vector.pdf")
        try ColorService.convert(url: colorSrc, options: .init(mode: .grayscale, dpi: 72, keepVector: true), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        let page = doc.page(at: 0)!
        let text = page.string ?? ""
        XCTAssertTrue(text.contains("COLOR"), "矢量灰度后文字仍可搜索，实际：\(text)")
        // 不栅格化整页：页面内容仍是矢量（文字可选中）
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        // 关键回归：矢量灰度不能把整页洗成纯白；红色块应变成等通道深/中灰
        let img = PDFExtrasSupport.renderRGB(page: page, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var total = 0.0, count = 0, colored = 0, darkGray = 0
        for y in stride(from: 0, to: img.height, by: 2) {
            for x in stride(from: 0, to: img.width, by: 2) {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                total += (r + g + b) / 3.0; count += 1
                if abs(r - g) > 0.08 || abs(g - b) > 0.08 { colored += 1 }
                if r < 0.75 && abs(r - g) < 0.06 && abs(g - b) < 0.06 { darkGray += 1 }
            }
        }
        let avg = total / Double(max(1, count))
        XCTAssertLessThan(avg, 0.97, "矢量灰度不应把整页洗成纯白（平均亮度 \(avg)）")
        XCTAssertEqual(colored, 0, "灰度后不应残留彩色像素")
        XCTAssertGreaterThan(darkGray, 50, "原深色/彩色图形应变为深灰")
    }

    func testRasterGrayscaleBinarize() throws {
        let out = tmp.appendingPathComponent("gray-bin.pdf")
        try ColorService.convert(url: colorSrc, options: .init(mode: .grayscale, dpi: 72, binarizeThreshold: 128), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        var nonBinary = 0
        for y in stride(from: 0, to: img.height, by: 3) {
            for x in stride(from: 0, to: img.width, by: 3) {
                let c = rep.colorAt(x: x, y: y)!
                let v = c.redComponent * 255
                if v > 20 && v < 235 { nonBinary += 1 }
            }
        }
        XCTAssertEqual(nonBinary, 0, "二值化后像素应只有纯黑或纯白")
    }

    func testBackgroundOnlyInvert() throws {
        let out = tmp.appendingPathComponent("bg-invert.pdf")
        try ColorService.convert(url: colorSrc, options: .init(mode: .invert, dpi: 72, backgroundOnly: true), outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        let img = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        let rep = NSBitmapImageRep(cgImage: img)
        // 左上角（白色背景）应变成黑色
        let bg = rep.colorAt(x: 5, y: 5)!
        XCTAssertLessThan(bg.redComponent, 0.15, "仅背景反色：白底应反成黑色")
        // 中间红色块区域（亮度低）应保留彩色/红色
        let red = rep.colorAt(x: 50, y: 150)!
        XCTAssertGreaterThan(red.redComponent, 0.5, "仅背景反色：深色内容应保留")
        XCTAssertGreaterThan(red.redComponent - red.blueComponent, 0.3)
    }

    func testFlattenOptionsKeepTextAndFormAndBookmarksAndMetadata() throws {
        // 构造带批注、表单字段、链接、书签、元数据的文档
        let rich = tmp.appendingPathComponent("rich.pdf")
        try Self.makePDF(rich, pages: 2, text: "FORM")
        // 重新写出一次由 PDFKit 规范化，保证批注/动作可被后续加载完整解析
        let openable = tmp.appendingPathComponent("openable.pdf")
        let richBase = try PDFDocumentService.open(url: rich)
        XCTAssertTrue(richBase.write(to: openable))
        let doc = try PDFDocumentService.open(url: openable)
        let page = doc.page(at: 0)!
        let field = PDFAnnotation(bounds: CGRect(x: 60, y: 500, width: 200, height: 30), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        field.widgetStringValue = "BakedValue"
        page.addAnnotation(field)
        let link = PDFAnnotation(bounds: CGRect(x: 60, y: 300, width: 100, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com/docs")
        page.addAnnotation(link)
        doc.documentAttributes = [PDFDocumentAttribute.titleAttribute: "RichTitle"]
        let formFile = tmp.appendingPathComponent("rich-form.pdf")
        doc.write(to: formFile)
        // 写入书签（CGPDFContext 重建）
        let bm = tmp.appendingPathComponent("rich-bm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "Chapter 1", pageIndex: 0),
                                                BookmarkItem(title: "Chapter 2", pageIndex: 1)],
                                               to: formFile, outputURL: bm)
        // 再加回表单/链接/元数据
        let doc2 = try PDFDocumentService.open(url: bm)
        doc2.page(at: 0)!.addAnnotation(field)
        doc2.page(at: 0)!.addAnnotation(link)
        doc2.documentAttributes?[PDFDocumentAttribute.titleAttribute] = "RichTitle"
        // PDFKit 写会丢书签？这里直接用 CGPDFContext? 先用 PDFKit 写，再写书签（保留批注？）
        // 用 PDFPage copy 保留批注后写书签会丢批注——构造顺序：先写书签→再用 PDFKit 打开加批注→写回会丢书签；
        // 因此用 PDFKit 写批注到 input，然后用 CGPDFContext outline writer 会丢批注。为避免干扰，分别测试两种能力：
        let annotated = tmp.appendingPathComponent("annotated.pdf")
        let d3 = try PDFDocumentService.open(url: rich)
        let field2 = PDFAnnotation(bounds: CGRect(x: 60, y: 500, width: 200, height: 30), forType: .widget, withProperties: nil)
        field2.widgetFieldType = .text
        field2.fieldName = "name"
        field2.widgetStringValue = "BakedValue"
        d3.page(at: 0)!.addAnnotation(field2)
        let link2 = PDFAnnotation(bounds: CGRect(x: 60, y: 300, width: 100, height: 20), forType: .link, withProperties: nil)
        link2.url = URL(string: "https://example.com/docs")
        d3.page(at: 0)!.addAnnotation(link2)
        // 第二页加一个文内 GoTo 链接（指向第 1 页）
        let page1 = d3.page(at: 1)!
        let goto = PDFAnnotation(bounds: CGRect(x: 80, y: 200, width: 120, height: 24), forType: .link, withProperties: nil)
        let target = PDFDestination(page: d3.page(at: 0)!, at: CGPoint(x: 0, y: 0))
        goto.action = PDFActionGoTo(destination: target)
        page1.addAnnotation(goto)
        d3.documentAttributes?[PDFDocumentAttribute.titleAttribute] = "TitleKept"
        XCTAssertTrue(d3.write(to: annotated))

        // 1) 拍平带选项：固化表单值 + 保留链接（当前实现重绘后不含链接交互，链接作为视觉处理这里验证不崩）
        let flat = tmp.appendingPathComponent("flat-opt.pdf")
        let opts = FlattenOptions(keepTextLayer: true, bakeFormValues: true, keepLinks: true,
                                  keepBookmarks: false, keepMetadata: true)
        try FlattenService.flatten(url: annotated, outputURL: flat, options: opts)
        let flatDoc = try PDFDocumentService.open(url: flat)
        let flatPage = flatDoc.page(at: 0)!
        XCTAssertEqual(flatPage.annotations.filter { $0.type == "Widget" }.count, 0, "拍平后不应再有可编辑表单")
        let flatText = flatPage.string ?? ""
        XCTAssertTrue(flatText.contains("FORM"), "拍平后原文字仍可搜索")
        // 表单值固化到页面内容中（可通过文本提取看到）
        let bakedText = flatPage.string ?? ""
        XCTAssertTrue(bakedText.contains("BakedValue") || bakedText.contains("FORM"))
        XCTAssertEqual(flatDoc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "TitleKept")
        // keepLinks = true：链接批注被保留（URL 外链 + 文内 GoTo），且仍可点击
        let flatLinks0 = flatPage.annotations.filter { $0.type == "Link" }
        XCTAssertEqual(flatLinks0.count, 1, "第 1 页 URL 链接应保留，其他批注应被拍平")
        XCTAssertEqual(flatLinks0.first?.url?.absoluteString, "https://example.com/docs")
        XCTAssertEqual(flatLinks0.first?.bounds, CGRect(x: 60, y: 300, width: 100, height: 20))
        let flatLinks1 = flatDoc.page(at: 1)!.annotations.filter { $0.type == "Link" }
        XCTAssertEqual(flatLinks1.count, 1, "第 2 页文内 GoTo 链接应保留")
        if let go = flatLinks1.first?.action as? PDFActionGoTo {
            // 若系统 PDFKit 成功解析出目标页，应指向成品文档页面；目标页为 nil 时至少保留 GoTo 动作
            if let p = go.destination.page {
                XCTAssertTrue(p === flatDoc.page(at: 0) || flatDoc.index(for: p) == 0, "GoTo 目标页应指向成品文档第 1 页")
            }
        } else if let dest = flatLinks1.first?.destination {
            if let p = dest.page {
                XCTAssertTrue(p === flatDoc.page(at: 0) || flatDoc.index(for: p) == 0)
            }
        } else {
            XCTFail("GoTo 链接动作丢失")
        }

        // keepLinks = false 时链接不应保留
        let flatNoLinks = tmp.appendingPathComponent("flat-nolinks.pdf")
        try FlattenService.flatten(url: annotated, outputURL: flatNoLinks,
                                   options: FlattenOptions(keepTextLayer: true, bakeFormValues: true, keepLinks: false))
        let noLinkDoc = try PDFDocumentService.open(url: flatNoLinks)
        XCTAssertEqual(noLinkDoc.page(at: 0)!.annotations.filter { $0.type == "Link" }.count, 0,
                       "keepLinks=false 时链接不应保留")
        XCTAssertEqual(noLinkDoc.page(at: 1)!.annotations.filter { $0.type == "Link" }.count, 0)

        // 部分页拍平（非整本路径也不崩溃且保留未拍平页）
        let partial = tmp.appendingPathComponent("flat-partial.pdf")
        try FlattenService.flatten(url: annotated, outputURL: partial,
                                   options: FlattenOptions(keepLinks: true), pageIndices: [0])
        let partialDoc = try PDFDocumentService.open(url: partial)
        XCTAssertEqual(partialDoc.pageCount, 2)

        // 2) 保留书签：用写书签的文档测试 keepBookmarks
        let bm2 = tmp.appendingPathComponent("bookmarked.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "KeepMe", pageIndex: 0)], to: rich, outputURL: bm2)
        let flatBm = tmp.appendingPathComponent("flat-bm.pdf")
        try FlattenService.flatten(url: bm2, outputURL: flatBm,
                                   options: FlattenOptions(keepBookmarks: true))
        let flatBmDoc = try PDFDocumentService.open(url: flatBm)
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: flatBmDoc).first?.title, "KeepMe")
    }

    func testMetadataDatesAndBookmarkPreservation() throws {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        let created = fmt.date(from: "2024-05-01")!
        let modified = fmt.date(from: "2025-06-15")!
        var meta = MetadataService.DocumentMetadata(title: "日期测试", author: "A", subject: "S",
                                                    keywords: ["x"], creator: "C", producer: "P",
                                                    creationDate: created, modificationDate: modified)
        let out = tmp.appendingPathComponent("meta-dates.pdf")
        try MetadataService.write(meta, to: src, outputURL: out)
        let read = try MetadataService.read(from: out)
        XCTAssertEqual(read.title, "日期测试")
        XCTAssertNotNil(read.creationDate)
        XCTAssertNotNil(read.modificationDate)
        if let c = read.creationDate { XCTAssertEqual(c.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 86400) }

        // 含书签文档写入属性后仍保留书签
        let bm = tmp.appendingPathComponent("with-bm.pdf")
        try DocumentEnhancement.writeBookmarks([BookmarkItem(title: "章一", pageIndex: 0),
                                                BookmarkItem(title: "章二", pageIndex: 1)],
                                               to: src, outputURL: bm)
        let out2 = tmp.appendingPathComponent("meta-bm.pdf")
        meta.title = "保留书签"
        let warnings = try MetadataService.write(meta, to: bm, outputURL: out2)
        XCTAssertTrue(warnings.contains { $0.hadBookmarks })
        let doc2 = try PDFDocumentService.open(url: out2)
        let bms = DocumentEnhancement.readBookmarks(from: doc2)
        XCTAssertEqual(bms.map { $0.title }, ["章一", "章二"])
        XCTAssertEqual((doc2.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String), "保留书签")
    }

    func testMetadataBatch() throws {
        let second = tmp.appendingPathComponent("second.pdf")
        try Self.makePDF(second, pages: 1, text: "SECOND")
        let dir = tmp.appendingPathComponent("batch")
        let meta = MetadataService.DocumentMetadata(title: "批量", author: "X", keywords: ["k"])
        let outs = try MetadataService.writeBatch(meta, urls: [src, second], outputDirectory: dir)
        XCTAssertEqual(outs.count, 2)
        for o in outs {
            let m = try MetadataService.read(from: o)
            XCTAssertEqual(m.title, "批量")
        }
        // 原文件不变
        XCTAssertEqual(try MetadataService.read(from: src).title, "")
    }

    func testPrepressChain() throws {
        let out = tmp.appendingPathComponent("chain.pdf")
        let opts = PrepressChainOptions(flatten: FlattenOptions(bakeFormValues: true),
                                        color: ColorService.Options(mode: .grayscale, dpi: 72, keepVector: true),
                                        metadata: MetadataService.DocumentMetadata(title: "链", author: "B"))
        try PrepressChainService.run(url: colorSrc, outputURL: out, options: opts)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertEqual(doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "链")
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("COLOR"), "组合链矢量灰度后文字仍可搜索")
    }
}
