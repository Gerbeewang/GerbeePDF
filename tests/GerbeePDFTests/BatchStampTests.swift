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

/// #15 批量盖章：九宫格预设 / 绝对坐标 / 关键词定位、页选择（首/末/全部/奇偶/范围）、多章、透明、批量与失败继续。
final class BatchStampTests: XCTestCase {
    private var tmp: URL!
    private var sealURL: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-stamp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        sealURL = tmp.appendingPathComponent("seal.png")
        let w = 200, h = 100
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 0.95)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: sealURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, keyword: String? = nil) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: "Document page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            if let kw = keyword {
                let k = NSAttributedString(string: kw, attributes: [.font: NSFont.systemFont(ofSize: 20)])
                ctx.textPosition = CGPoint(x: 60, y: 300)
                CTLineDraw(CTLineCreateWithAttributedString(k), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testNineGridPlacement() throws {
        let src = tmp.appendingPathComponent("a.pdf")
        try Self.makePDF(src, pages: 1)
        let doc = try PDFDocumentService.open(url: src)
        let seal = try SealRenderer.loadSeal(url: sealURL)
        let size = CGSize(width: 100, height: 0)
        // 右下 距边 10pt：等比高度 50，位置 x=595-10-100=485, y=10
        let p = BatchStampService.SealPlacement(imageURL: sealURL,
                                                anchor: .nineGrid(grid: .bottomTrailing, margin: CGSize(width: 10, height: 10)),
                                                pages: .last, size: size, lockAspect: true)
        let r = try XCTUnwrap(BatchStampService.resolveRect(placement: p, seal: seal, page: doc.page(at: 0)!, pageIndex: 0))
        XCTAssertEqual(r.maxX, 585, accuracy: 0.5)
        XCTAssertEqual(r.minY, 10, accuracy: 0.5)
        XCTAssertEqual(r.width, 100, accuracy: 0.5)
        XCTAssertEqual(r.height, 50, accuracy: 0.5, "锁定宽高比按章图 200×100 计算")
        // 左上
        let p2 = BatchStampService.SealPlacement(imageURL: sealURL,
                                                 anchor: .nineGrid(grid: .topLeading, margin: CGSize(width: 20, height: 30)),
                                                 pages: .first, size: size, lockAspect: true)
        let r2 = try XCTUnwrap(BatchStampService.resolveRect(placement: p2, seal: seal, page: doc.page(at: 0)!, pageIndex: 0))
        XCTAssertEqual(r2.minX, 20, accuracy: 0.5)
        XCTAssertEqual(r2.maxY, 842 - 30, accuracy: 0.5)
    }

    func testAbsoluteAndKeywordPlacement() throws {
        let src = tmp.appendingPathComponent("kw.pdf")
        try Self.makePDF(src, pages: 1, keyword: "签章处")
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let seal = try SealRenderer.loadSeal(url: sealURL)
        let abs = BatchStampService.SealPlacement(imageURL: sealURL,
                                                  anchor: .absolute(x: 100, y: 120, width: 80, height: 40),
                                                  pages: .all, size: CGSize(width: 80, height: 40), lockAspect: false)
        let r = try XCTUnwrap(BatchStampService.resolveRect(placement: abs, seal: seal, page: page, pageIndex: 0))
        XCTAssertEqual(r, CGRect(x: 100, y: 120, width: 80, height: 40))

        let kw = BatchStampService.SealPlacement(imageURL: sealURL,
                                                 anchor: .relativeToText(keyword: "签章处", side: .right, gap: 10, width: 60, height: 0),
                                                 pages: .all, size: CGSize(width: 60, height: 0), lockAspect: true)
        let kr = try XCTUnwrap(BatchStampService.resolveRect(placement: kw, seal: seal, page: page, pageIndex: 0))
        XCTAssertGreaterThan(kr.minX, 60, "关键词右侧定位的章应在关键词右边")
        XCTAssertEqual(kr.width, 60, accuracy: 0.5)
    }

    func testPageSelectorsAndMultipleSeals() throws {
        let src = tmp.appendingPathComponent("multi.pdf")
        try Self.makePDF(src, pages: 4, keyword: "签章处")
        let out = tmp.appendingPathComponent("out.pdf")
        let s1 = BatchStampService.SealPlacement(imageURL: sealURL,
                                                 anchor: .nineGrid(grid: .bottomTrailing, margin: CGSize(width: 20, height: 20)),
                                                 pages: try BatchStampService.PageSelector.parse("last", total: 4),
                                                 size: CGSize(width: 60, height: 0))
        let s2 = BatchStampService.SealPlacement(imageURL: sealURL,
                                                 anchor: .relativeToText(keyword: "签章处", side: .right, gap: 8, width: 50, height: 0),
                                                 pages: try BatchStampService.PageSelector.parse("all", total: 4),
                                                 size: CGSize(width: 50, height: 0))
        let count = try BatchStampService.stamp(url: src, outputURL: out, placements: [s1, s2])
        XCTAssertEqual(count, 4, "末页+全部页都应有章")
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 4)
        // 每页文字仍可搜索
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("Document page 1"))
        // 第 1 页（非末页）只在关键词右侧有红章
        let img0 = PDFExtrasSupport.renderRGB(page: doc.page(at: 0)!, dpi: 72)!
        var red0 = 0
        let rep0 = NSBitmapImageRep(cgImage: img0)
        for y in 0..<rep0.pixelsHigh { for x in 0..<rep0.pixelsWide {
            if let c = rep0.colorAt(x: x, y: y), c.redComponent > 0.5, c.greenComponent < 0.4 { red0 += 1 }
        }}
        XCTAssertGreaterThan(red0, 100, "第 1 页关键词定位应盖红章")
        // 页选择器
        XCTAssertEqual(try BatchStampService.PageSelector.parse("first", total: 4).resolve(total: 4), [0])
        XCTAssertEqual(try BatchStampService.PageSelector.parse("last", total: 4).resolve(total: 4), [3])
        XCTAssertEqual(try BatchStampService.PageSelector.parse("odd", total: 4).resolve(total: 4), [0, 2])
        XCTAssertEqual(try BatchStampService.PageSelector.parse("even", total: 4).resolve(total: 4), [1, 3])
        XCTAssertEqual(try BatchStampService.PageSelector.parse("2-3", total: 4).resolve(total: 4), [1, 2])
    }

    func testBatchFailureContinuesAndOutputNaming() throws {
        let dir = tmp.appendingPathComponent("batch")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf")
        try Self.makePDF(a, pages: 1, keyword: "签章处")
        try Self.makePDF(b, pages: 2, keyword: "签章处")
        let bad = dir.appendingPathComponent("bad.pdf")
        try Data("not a pdf".utf8).write(to: bad)
        let outDir = tmp.appendingPathComponent("out")
        let placement = BatchStampService.SealPlacement(imageURL: sealURL,
                                                        anchor: .nineGrid(grid: .center, margin: .zero),
                                                        pages: .all, size: CGSize(width: 50, height: 0))
        let opts = BatchStampService.Options(placements: [placement], outputDirectory: outDir, suffix: "-盖章")
        let results = BatchStampService.stampBatch(urls: [a, bad, b], options: opts)
        XCTAssertEqual(results.count, 3)
        XCTAssertTrue(results[0].success)
        XCTAssertFalse(results[1].success, "损坏文件应报错")
        XCTAssertTrue(results[2].success, "单文件失败不应影响其余文件")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("a-盖章.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("b-盖章.pdf").path))
    }

    func testCLIPlacementParsing() throws {
        let (p, _) = try BatchStampService.parseCLIPlacement(seal: sealURL, pos: "bottom-right", margin: "10mm", page: "last",
                                                             size: "30mm", keyword: nil, keywordSide: nil, keywordGap: nil, absRect: nil)
        if case .nineGrid(let g, let m) = p.anchor {
            XCTAssertEqual(g, .bottomTrailing)
            XCTAssertEqual(m.width, LengthUnit.mm.toPoints(10), accuracy: 0.01)
        } else { XCTFail("应为九宫格") }
        XCTAssertEqual(p.size.width, LengthUnit.mm.toPoints(30), accuracy: 0.01)
        let (k, _) = try BatchStampService.parseCLIPlacement(seal: sealURL, pos: nil, margin: nil, page: "1-2",
                                                             size: nil, keyword: "签章处", keywordSide: "below", keywordGap: "4mm", absRect: nil)
        if case .relativeToText(let kw, let side, let gap, _, _) = k.anchor {
            XCTAssertEqual(kw, "签章处"); XCTAssertEqual(side, .below)
            XCTAssertEqual(gap, LengthUnit.mm.toPoints(4), accuracy: 0.01)
        } else { XCTFail("应为关键词定位") }
        let (a, _) = try BatchStampService.parseCLIPlacement(seal: sealURL, pos: nil, margin: nil, page: nil,
                                                             size: nil, keyword: nil, keywordSide: nil, keywordGap: nil, absRect: "10,20,30,40")
        if case .absolute(let x, let y, let w, let h) = a.anchor {
            XCTAssertEqual(x, 10); XCTAssertEqual(y, 20); XCTAssertEqual(w, 30); XCTAssertEqual(h, 40)
        } else { XCTFail("应为绝对坐标") }
    }
}

extension BatchStampTests {
    func testPreviewPageSelectionResolvesRequestedPage() throws {
        let src = tmp.appendingPathComponent("two-pages.pdf")
        try Self.makePDF(src, pages: 2)
        let doc = try PDFDocumentService.open(url: src)
        // 模拟 BatchStampSheet.preview 的选择逻辑：pageChoice=first → 第 0 页；last → 第 1 页
        let firstSel = try BatchStampService.PageSelector.parse("first", total: doc.pageCount)
        let lastSel = try BatchStampService.PageSelector.parse("last", total: doc.pageCount)
        XCTAssertEqual(try firstSel.resolve(total: doc.pageCount), [0])
        XCTAssertEqual(try lastSel.resolve(total: doc.pageCount), [1])
        // 红框几何：resolveRect 在请求页上应位于页面范围内
        let placements = [BatchStampService.SealPlacement(imageURL: sealURL, anchor: .nineGrid(grid: .bottomTrailing, margin: CGSize(width: 20, height: 20)), pages: lastSel, size: CGSize(width: 100, height: 0), lockAspect: true)]
        let seal = try SealRenderer.loadSeal(url: sealURL)
        let r = try XCTUnwrap(BatchStampService.resolveRect(placement: placements[0], seal: seal, page: doc.page(at: 1)!, pageIndex: 1))
        XCTAssertTrue(CGRect(origin: .zero, size: doc.page(at: 1)!.gerbeeDisplaySize).contains(r), "红框应位于预览页内")
    }

    func testBatchStampBatchPassesPasswordAndOverwriteOption() throws {
        // 加密文档批量盖章：password 必须传递，否则失败
        let src = tmp.appendingPathComponent("enc-stamp.pdf")
        try Self.makePDF(src, pages: 1)
        let enc = tmp.appendingPathComponent("enc-stamp-enc.pdf")
        try DocumentEnhancement.encrypt(url: src, userPassword: "pw", ownerPassword: nil, outputURL: enc)
        let placement = BatchStampService.SealPlacement(imageURL: sealURL, anchor: .nineGrid(grid: .center, margin: .zero), pages: .all, size: CGSize(width: 80, height: 0), lockAspect: true)
        let outDir = tmp.appendingPathComponent("enc-out")
        let res = BatchStampService.stampBatch(urls: [enc], options: .init(placements: [placement], outputDirectory: outDir, overwrite: false, password: "pw"))
        XCTAssertEqual(res.count, 1)
        XCTAssertTrue(res[0].success, res[0].error ?? "")
        let d = try PDFDocumentService.open(url: URL(fileURLWithPath: res[0].outputPath), password: "pw")
        XCTAssertEqual(d.pageCount, 1)
    }
}
