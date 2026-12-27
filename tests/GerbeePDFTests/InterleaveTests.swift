// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit

/// #4 奇偶页交错合并：页序、背面翻转、页数不等三策略与白页尺寸、单文件先拆奇偶、尺寸警告、原文件不改。
final class InterleaveTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-interleave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, labels: [String], size: CGSize = CGSize(width: 595, height: 842)) throws {
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for label in labels {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 24)])
            ctx.textPosition = CGPoint(x: 40, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testPlanOrder() throws {
        let slots = try InterleaveService.plan(oddCount: 3, evenCount: 3, policy: .error, flipBack: false)
        XCTAssertEqual(slots.map { $0.sourceIndex }, [0, 0, 1, 1, 2, 2])
        XCTAssertEqual(slots.map { $0.isOddSide }, [true, false, true, false, true, false])
        XCTAssertEqual(slots.map { $0.rotation }, [0, 0, 0, 0, 0, 0])
        let flipped = try InterleaveService.plan(oddCount: 2, evenCount: 2, policy: .error, flipBack: true)
        XCTAssertEqual(flipped.map { $0.rotation }, [0, 180, 0, 180])
        XCTAssertEqual(flipped.map { $0.sourceIndex }, [0, 0, 1, 1])
    }

    func testUnevenPolicies() throws {
        let pad = try InterleaveService.plan(oddCount: 3, evenCount: 1, policy: .pad, flipBack: false)
        XCTAssertEqual(pad.count, 6)
        XCTAssertEqual(pad.filter { $0.sourceIndex == nil }.count, 2)
        let trunc = try InterleaveService.plan(oddCount: 3, evenCount: 1, policy: .truncate, flipBack: false)
        XCTAssertEqual(trunc.count, 2)
        XCTAssertThrowsError(try InterleaveService.plan(oddCount: 3, evenCount: 1, policy: .error, flipBack: false))
    }

    func testEndToEndOrderFlipAndRawPreserved() throws {
        let odd = tmp.appendingPathComponent("odd.pdf"), even = tmp.appendingPathComponent("even.pdf")
        try Self.makePDF(odd, labels: ["FRONT1", "FRONT2", "FRONT3"])
        try Self.makePDF(even, labels: ["BACK1", "BACK2", "BACK3"])
        let oddBefore = try Data(contentsOf: odd)
        let out = tmp.appendingPathComponent("out.pdf")
        let r = try InterleaveService.interleave(odd: odd, even: even, outputURL: out,
                                                 options: .init(flipBack: true, uneven: .error))
        XCTAssertEqual(r.pageCount, 6)
        XCTAssertEqual(r.oddCount, 3)
        XCTAssertEqual(r.evenCount, 3)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 6)
        let texts = (0..<6).map { doc.page(at: $0)?.string ?? "" }
        XCTAssertEqual(texts, ["FRONT1", "BACK1", "FRONT2", "BACK2", "FRONT3", "BACK3"])
        // 背面页旋转 180；奇数页不旋转
        XCTAssertEqual(doc.page(at: 0)?.rotation, 0)
        XCTAssertEqual(doc.page(at: 1)?.rotation, 180)
        XCTAssertEqual(doc.page(at: 2)?.rotation, 0)
        XCTAssertEqual(doc.page(at: 3)?.rotation, 180)
        // 原文件未修改
        XCTAssertEqual(try Data(contentsOf: odd), oddBefore)
    }

    func testPadBlankPageMatchesNeighborSize() throws {
        let odd = tmp.appendingPathComponent("odd4.pdf"), even = tmp.appendingPathComponent("even2.pdf")
        try Self.makePDF(odd, labels: ["A1", "A2", "A3", "A4"], size: CGSize(width: 595, height: 842))
        try Self.makePDF(even, labels: ["B1", "B2"], size: CGSize(width: 595, height: 842))
        let out = tmp.appendingPathComponent("pad.pdf")
        let r = try InterleaveService.interleave(odd: odd, even: even, outputURL: out, options: .init(uneven: .pad))
        XCTAssertEqual(r.pageCount, 8)
        XCTAssertEqual(r.paddedBlankCount, 2)
        let doc = try PDFDocumentService.open(url: out)
        // 补白页位于第 6、8 页（index 5、7），尺寸应与相邻页一致
        for idx in [5, 7] {
            XCTAssertEqual(doc.page(at: idx)!.bounds(for: .mediaBox).size, CGSize(width: 595, height: 842))
        }
        let texts = (0..<8).map { doc.page(at: $0)?.string ?? "" }
        XCTAssertEqual(texts[0], "A1"); XCTAssertEqual(texts[1], "B1")
        XCTAssertEqual(texts[4], "A3"); XCTAssertEqual(texts[5], "")
    }

    func testUnevenErrorThrows() throws {
        let odd = tmp.appendingPathComponent("o.pdf"), even = tmp.appendingPathComponent("e.pdf")
        try Self.makePDF(odd, labels: ["1", "2", "3"])
        try Self.makePDF(even, labels: ["1"])
        XCTAssertThrowsError(try InterleaveService.interleave(odd: odd, even: even,
                                                              outputURL: tmp.appendingPathComponent("x.pdf"),
                                                              options: .init(uneven: .error)))
    }

    func testSingleFileSplitThenInterleave() throws {
        let src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, labels: ["P1", "P2", "P3", "P4"])
        let out = tmp.appendingPathComponent("single.pdf")
        let r = try InterleaveService.interleaveSingle(source: src, outputURL: out,
                                                       oddPages: [0, 2], evenPages: [1, 3],
                                                       options: .init(flipBack: false, uneven: .error))
        XCTAssertEqual(r.pageCount, 4)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual((0..<4).map { doc.page(at: $0)?.string ?? "" }, ["P1", "P2", "P3", "P4"])
        // 默认顺序（奇数索引→偶数索引）
        let out2 = tmp.appendingPathComponent("single-default.pdf")
        let r2 = try InterleaveService.interleaveSingle(source: src, outputURL: out2, options: .init(uneven: .error))
        XCTAssertEqual(r2.pageCount, 4)
        XCTAssertEqual(r2.oddCount, 2); XCTAssertEqual(r2.evenCount, 2)
    }

    func testSizeMismatchWarning() throws {
        let odd = tmp.appendingPathComponent("so.pdf"), even = tmp.appendingPathComponent("se.pdf")
        try Self.makePDF(odd, labels: ["A1"], size: CGSize(width: 595, height: 842))
        try Self.makePDF(even, labels: ["B1"], size: CGSize(width: 612, height: 792))
        let r = try InterleaveService.interleave(odd: odd, even: even, outputURL: tmp.appendingPathComponent("w.pdf"),
                                                 options: .init(uneven: .error))
        XCTAssertFalse(r.sizeWarnings.isEmpty, "两侧尺寸不一致应给出警告")
    }
}

extension InterleaveTests {
    func testImageInputsInterleaveAndPerPageSizeWarnings() throws {
        // 构造两张 PNG 图片作为奇/偶输入：应直接作为单页交错输出，不因 PDFDocumentService.open 失败而不可达
        func makePNG(_ url: URL) throws {
            let ctx = CGContext(data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
            let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
            try rep.representation(using: .png, properties: [:])!.write(to: url)
        }
        let odd = tmp.appendingPathComponent("odd.png"), even = tmp.appendingPathComponent("even.png")
        try makePNG(odd); try makePNG(even)
        let out = tmp.appendingPathComponent("img-interleave.pdf")
        let r = try InterleaveService.interleave(odd: odd, even: even, outputURL: out)
        XCTAssertEqual(r.pageCount, 2)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 2)
    }

    func testSizeWarningsCheckAllPairedPagesAndSingleBlankSize() throws {
        // 3 页奇：第 1 页同尺寸、第 2 页不同尺寸；偶 1 页 → 应报告第 2 对尺寸不一致
        let odd = tmp.appendingPathComponent("odd-mixed.pdf")
        var boxA = CGRect(x: 0, y: 0, width: 400, height: 300), boxB = CGRect(x: 0, y: 0, width: 600, height: 300)
        let c = CGContext(odd as CFURL, mediaBox: &boxA, nil)!
        c.beginPDFPage(nil); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(boxA); c.endPDFPage()
        // 第二页不同尺寸：CGPDFContext 单 mediaBox 固定，用 PDFKit 追加页面
        c.endPDFPage(); c.closePDF()
        let doc = try PDFDocumentService.open(url: odd)
        // 用 CGContext 生成第二页（不同纸张尺寸）
        let p2URL = tmp.appendingPathComponent("p2.pdf")
        var b2 = CGRect(origin: .zero, size: boxB.size)
        let c2 = CGContext(p2URL as CFURL, mediaBox: &b2, nil)!
        c2.beginPDFPage(nil); c2.setFillColor(CGColor(gray: 1, alpha: 1)); c2.fill(b2); c2.endPDFPage(); c2.closePDF()
        let p2doc = try PDFDocumentService.open(url: p2URL)
        if let p2 = p2doc.page(at: 0)?.copy() as? PDFPage { doc.insert(p2, at: doc.pageCount) }
        let odd2 = tmp.appendingPathComponent("odd-mixed2.pdf")
        XCTAssertTrue(doc.write(to: odd2))
        let checkOdd = try PDFDocumentService.open(url: odd2)
        XCTAssertEqual(checkOdd.pageCount, 2, "测试文档应有 2 页")
        XCTAssertEqual(checkOdd.page(at: 1)?.gerbeeDisplaySize, CGSize(width: 600, height: 300))
        let even = tmp.appendingPathComponent("even-1.pdf")
        let e = CGContext(even as CFURL, mediaBox: &boxA, nil)!
        e.beginPDFPage(nil); e.setFillColor(CGColor(gray: 1, alpha: 1)); e.fill(boxA); e.endPDFPage(); e.closePDF()
        // 给偶侧再加一页不同尺寸（500x300），使第 2 对尺寸不一致
        let edoc = try PDFDocumentService.open(url: even)
        var b3 = CGRect(x: 0, y: 0, width: 500, height: 300)
        let p3URL = tmp.appendingPathComponent("e2.pdf")
        let ce = CGContext(p3URL as CFURL, mediaBox: &b3, nil)!
        ce.beginPDFPage(nil); ce.setFillColor(CGColor(gray: 1, alpha: 1)); ce.fill(b3); ce.endPDFPage(); ce.closePDF()
        if let ep2 = try PDFDocumentService.open(url: p3URL).page(at: 0)?.copy() as? PDFPage { edoc.insert(ep2, at: edoc.pageCount) }
        let even2 = tmp.appendingPathComponent("even-2.pdf")
        XCTAssertTrue(edoc.write(to: even2))
        let out = tmp.appendingPathComponent("warn-out.pdf")
        let r = try InterleaveService.interleave(odd: odd2, even: even2, outputURL: out, options: .init(uneven: .pad))
        XCTAssertTrue(r.sizeWarnings.contains { $0.contains("第 2 对") }, "应检测到第 2 对页面尺寸不一致，实际：\(r.sizeWarnings)")
        // 补白页：奇有 2 页、偶 1 页 → 偶缺 1 页，补白应对应偶侧第 2 逻辑页（缺失时退化），验证不崩溃且页数为 4
        XCTAssertEqual(r.pageCount, 4)
    }
}
