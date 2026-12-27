// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// #17 书签：目录页解析（点线+页码+缩进层级+偏移）、TXT/CSV 往返、标题层级生成、无损写入保留批注/表单/元数据。
final class BookmarkServiceTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-bookmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makeTOCPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        // 第 1 页：目录页
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        var y: CGFloat = 760
        for line in ["目录", "第一章 概述 ........ 1", "  1.1 背景 ........ 2", "  1.2 目标 ........ 3", "第二章 方案 ........ 5"] {
            let a = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            ctx.textPosition = CGPoint(x: 50, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx); y -= 34
        }
        ctx.endPDFPage()
        // 后续 5 页正文
        for i in 2...6 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let a = NSAttributedString(string: "正文内容 page \(i)", attributes: [.font: NSFont.systemFont(ofSize: 18)])
            ctx.textPosition = CGPoint(x: 50, y: 400); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testParseTOCWithOffsetAndLevels() throws {
        let pdf = tmp.appendingPathComponent("toc.pdf")
        try Self.makeTOCPDF(pdf)
        // 目录在第 1 页，正文印刷页 1 实际在 PDF 第 2 页 → offset = 1
        let r = try BookmarkService.parseTOC(url: pdf, offset: 1)
        XCTAssertEqual(r.entries.count, 4)
        XCTAssertEqual(r.entries[0].title, "第一章 概述")
        XCTAssertEqual(r.entries[0].printedPage, 1)
        XCTAssertEqual(r.entries[0].resolvedPageIndex, 1, "offset=1 → 印刷页码1对应 0-based 第 2 页 index 1")
        XCTAssertEqual(r.entries[1].title, "1.1 背景")
        XCTAssertEqual(r.entries[1].resolvedPageIndex, 2)
        XCTAssertGreaterThan(r.entries[1].level, r.entries[0].level, "缩进应推断出二级层级")
        XCTAssertEqual(r.entries[3].title, "第二章 方案")
        // 偏移 0
        let r0 = try BookmarkService.parseTOC(url: pdf, offset: 0)
        XCTAssertEqual(r0.entries[0].resolvedPageIndex, 0)
    }

    func testTXTAndCSVRoundTrip() {
        let tree = [
            BookmarkItem(title: "第一章", pageIndex: 0, children: [
                BookmarkItem(title: "1.1", pageIndex: 1),
                BookmarkItem(title: "1.2", pageIndex: 2),
            ]),
            BookmarkItem(title: "第二章, 含逗号", pageIndex: 5),
        ]
        let txt = BookmarkService.exportTXT(tree)
        XCTAssertTrue(txt.contains("第一章\t1"))
        XCTAssertTrue(txt.contains("  1.1\t2"))
        let back = BookmarkService.importTXT(txt)
        XCTAssertEqual(BookmarkService.countBookmarks(back), 4)
        XCTAssertEqual(back[0].title, "第一章")
        XCTAssertEqual(back[0].children.map { $0.title }, ["1.1", "1.2"])

        let csv = BookmarkService.exportCSV(tree)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("\"第二章, 含逗号\""))
        let backCSV = BookmarkService.importCSV(csv)
        XCTAssertEqual(BookmarkService.countBookmarks(backCSV), 4)
        XCTAssertEqual(backCSV[1].title, "第二章, 含逗号")
        XCTAssertEqual(backCSV[1].pageIndex, 5)
    }

    func testLosslessWritePreservesAnnotationsFormsAndMetadata() throws {
        let pdf = tmp.appendingPathComponent("annotated.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let a = NSAttributedString(string: "Lossless page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 50, y: 500); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        // 加批注 + 表单 + 元数据
        let doc = try PDFDocumentService.open(url: pdf)
        let page = doc.page(at: 0)!
        let highlight = PDFAnnotation(bounds: CGRect(x: 50, y: 490, width: 120, height: 30), forType: .highlight, withProperties: nil)
        highlight.color = NSColor.yellow.withAlphaComponent(0.4)
        page.addAnnotation(highlight)
        let widget = PDFAnnotation(bounds: CGRect(x: 60, y: 300, width: 160, height: 28), forType: .widget, withProperties: nil)
        widget.widgetFieldType = .text
        widget.fieldName = "customer"
        widget.widgetStringValue = "保留值"
        page.addAnnotation(widget)
        doc.documentAttributes = [PDFDocumentAttribute.titleAttribute: "无损书签测试",
                                 PDFDocumentAttribute.authorAttribute: "Gerbee"]
        let withAnn = tmp.appendingPathComponent("with-ann.pdf")
        XCTAssertTrue(doc.write(to: withAnn))

        let out = tmp.appendingPathComponent("bookmarked.pdf")
        let bms = [BookmarkItem(title: "第一章", pageIndex: 0, children: [BookmarkItem(title: "1.1", pageIndex: 1)])]
        let r = try BookmarkService.writeLossless(bms, to: withAnn, outputURL: out)
        XCTAssertEqual(r.bookmarkCount, 2)
        let outDoc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: outDoc).first?.title, "第一章")
        XCTAssertEqual(DocumentEnhancement.readBookmarks(from: outDoc).first?.children.first?.title, "1.1")
        let p0 = outDoc.page(at: 0)!
        XCTAssertTrue(p0.annotations.contains { $0.type == "Highlight" }, "无损写入应保留高亮批注，实际：\(p0.annotations.map { $0.type ?? "?" })")
        let restoredWidget = p0.annotations.first { $0.type == "Widget" }
        XCTAssertNotNil(restoredWidget, "应保留表单 Widget")
        XCTAssertEqual(restoredWidget?.fieldName, "customer")
        XCTAssertEqual(restoredWidget?.widgetStringValue, "保留值")
        XCTAssertEqual(outDoc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "无损书签测试")
        XCTAssertTrue((p0.string ?? "").contains("Lossless page 1"))
        XCTAssertTrue(r.preservedAnnotationCount >= 1)
        XCTAssertTrue(r.preservedFormCount >= 1)
    }

    func testBookmarksFromHeadings() throws {
        let pdf = tmp.appendingPathComponent("headings.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        for (_, title) in ["报告标题", "第一章 背景", "第二章 方法"].enumerated() {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let a = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
            ctx.textPosition = CGPoint(x: 50, y: 700); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let layout = try LayoutAnalyzer.analyze(url: pdf)
        let bms = BookmarkService.bookmarksFromHeadings(layout: layout)
        XCTAssertFalse(bms.isEmpty)
        let all = BookmarkService.flatten(bms).map { $0.item.title }
        XCTAssertTrue(all.contains("第一章 背景"))
    }
}

extension BookmarkServiceTests {
    func testBookmarkTreeMoveAndDescendantGuard() {
        let c1 = BookmarkItem(title: "C1", pageIndex: 2)
        let b = BookmarkItem(title: "B", pageIndex: 1, children: [c1])
        let a = BookmarkItem(title: "A", pageIndex: 0)
        let tree = [a, b]
        // 拖到自身子孙节点必须拒绝（避免摘除父节点后整棵子树丢失）
        XCTAssertNil(BookmarkTreeOps.moveNode(in: tree, sourceID: b.id, targetID: c1.id), "拖到自身子孙应被拒绝")
        XCTAssertNil(BookmarkTreeOps.moveNode(in: tree, sourceID: b.id, targetID: b.id), "拖到自身应被拒绝")
        // 正常拖 A 到 B 之后
        let moved = BookmarkTreeOps.moveNode(in: tree, sourceID: a.id, targetID: b.id)
        XCTAssertNotNil(moved)
        XCTAssertEqual(moved?.count, 2)
        XCTAssertEqual(moved?.first?.id, b.id)
        XCTAssertEqual(moved?.last?.id, a.id)
        // 拖 C1 到根 A 之后 → 脱离 B 变成根节点
        let detached = BookmarkTreeOps.moveNode(in: tree, sourceID: c1.id, targetID: a.id)
        XCTAssertEqual(detached?.count, 3)
        XCTAssertTrue(detached?.contains { $0.id == c1.id } == true)
    }
}
