// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #22 对比增强：行级/字符级 diff、智能配对、视觉掩码抗噪、OCR 扫描件、报告导出、无并发静态变量。
final class CompareEnhancementTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-compare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: [[String]], size: CGSize = CGSize(width: 400, height: 300)) throws {
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for lines in pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            var y = size.height - 40
            for line in lines {
                let attr = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 18)])
                ctx.textPosition = CGPoint(x: 30, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= 26
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testLineAndCharDiff() {
        let left = [TextLineBox(text: "Hello world", bounds: CGRect(x: 10, y: 100, width: 100, height: 20)),
                    TextLineBox(text: "Remove me", bounds: CGRect(x: 10, y: 70, width: 100, height: 20)),
                    TextLineBox(text: "Same line", bounds: CGRect(x: 10, y: 40, width: 100, height: 20))]
        let right = [TextLineBox(text: "Hello brave world", bounds: CGRect(x: 10, y: 100, width: 140, height: 20)),
                     TextLineBox(text: "Same line", bounds: CGRect(x: 10, y: 40, width: 100, height: 20)),
                     TextLineBox(text: "Brand new", bounds: CGRect(x: 10, y: 20, width: 100, height: 20))]
        let diffs = PDFCompareService.diffLines(left, right, pageIndex: 0)
        XCTAssertTrue(diffs.contains { $0.kind == .changed && $0.oldText == "Hello world" && $0.newText == "Hello brave world" })
        let changed = diffs.first { $0.kind == .changed }!
        XCTAssertTrue(changed.charDiffs.contains { $0.op == .insert && $0.text.contains("brave") }, "字符级应标出新增 brave")
        XCTAssertTrue(diffs.contains { $0.kind == .removed && $0.oldText == "Remove me" })
        XCTAssertTrue(diffs.contains { $0.kind == .added && $0.newText == "Brand new" })
        XCTAssertNotNil(changed.oldBounds)
        XCTAssertNotNil(changed.newBounds)
    }

    func testNormalizationIgnoresNoise() {
        XCTAssertEqual(TextDiffEngine.normalizeLine("  Hello   WORLD "), TextDiffEngine.normalizeLine("hello world"))
        let a = [TextLineBox(text: "Hello, World", bounds: .zero)]
        let b = [TextLineBox(text: "hello,    world", bounds: .zero)]
        XCTAssertTrue(PDFCompareService.diffLines(a, b, pageIndex: 0).isEmpty)
    }

    func testSmartPagePairing() {
        let left = ["Invoice A total 100", "Invoice B total 200", "Invoice C total 300"]
        let right = ["Invoice C total 300", "Invoice A total 100", "Invoice B total 200"]
        let pairs = PageMatcher.pair(leftTexts: left, rightTexts: right, byIndex: false)
        XCTAssertEqual(pairs.count, 3)
        let map = Dictionary(uniqueKeysWithValues: pairs.map { ($0.leftIndex!, $0.rightIndex!) })
        XCTAssertEqual(map[0], 1)
        XCTAssertEqual(map[1], 2)
        XCTAssertEqual(map[2], 0)

        // 页数不同：多出的一页标记为仅一侧
        let left2 = ["Page one", "Page two"]
        let right2 = ["Page two", "Page one", "Appendix extra"]
        let pairs2 = PageMatcher.pair(leftTexts: left2, rightTexts: right2, byIndex: false)
        XCTAssertEqual(pairs2.count, 3)
        XCTAssertTrue(pairs2.contains { $0.leftIndex == nil && $0.rightIndex == 2 }, "extra page should be right-only")
    }

    func testVisualDiffMaskDenoiseAndShift() {
        // 构造两张 100×100 图：仅左上各有红块
        func make(_ offset: Int) -> CGImage {
            let ctx = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 20 + offset, y: 20, width: 20, height: 20))
            return ctx.makeImage()!
        }
        let a = make(0), b = make(0)
        let same = VisualDiff.diffMask(left: a, right: b)
        XCTAssertEqual(same.ratio, 0, accuracy: 0.001)

        let shifted = make(1)
        let strict = VisualDiff.diffMask(left: a, right: shifted, ignoreShift: 0)
        XCTAssertGreaterThan(strict.ratio, 0.002)
        let tolerant = VisualDiff.diffMask(left: a, right: shifted, ignoreShift: 1)
        XCTAssertEqual(tolerant.ratio, 0, accuracy: 0.001, "容忍 1px 位移后应视为一致")

        // 尺寸不同（右图更大）：不应漏报
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let big = ctx.makeImage()!
        let sizeDiff = VisualDiff.diffMask(left: a, right: big, ignoreShift: 0)
        XCTAssertGreaterThan(sizeDiff.ratio, 0.01, "尺寸/内容不同时不应漏报")

        // 掩码与叠加可用
        XCTAssertNotNil(strict.mask)
        XCTAssertNotNil(VisualDiff.overlay(base: b, mask: strict.mask!))
    }

    func testDetailedCompareReports() throws {
        let a = tmp.appendingPathComponent("a.pdf"), b = tmp.appendingPathComponent("b.pdf")
        try Self.makePDF(a, pages: [["Alpha line one", "To be removed", "Keep me"]])
        try Self.makePDF(b, pages: [["Alpha line one changed", "Keep me", "Added line"]])
        let options = CompareOptions(mode: .both, dpi: 72, threshold: 0.01, pairByIndex: true, denoise: true)
        let r = try PDFCompareService.compare(left: a, right: b, options: options)
        XCTAssertEqual(r.changedPages, 1)
        XCTAssertEqual(r.allPages.count, 1)
        let d = r.allPages[0]
        XCTAssertTrue(d.textDiffs.contains { $0.kind == .changed })
        XCTAssertTrue(d.textDiffs.contains { $0.kind == .removed && $0.oldText == "To be removed" })
        XCTAssertTrue(d.textDiffs.contains { $0.kind == .added && $0.newText == "Added line" })
        XCTAssertNotNil(d.maskPNG)
        XCTAssertNotNil(d.overlayPNG)

        let md = DiffReportWriter.markdown(result: r, leftName: "a.pdf", rightName: "b.pdf")
        XCTAssertTrue(md.contains("第 1 页"))
        XCTAssertTrue(md.contains("To be removed"))
        let json = try DiffReportWriter.jsonData(result: r)
        let obj = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        XCTAssertNotNil(obj?["pages"])
        let out = tmp.appendingPathComponent("highlight.pdf")
        try DiffReportWriter.highlightPDF(rightURL: b, result: r, outputURL: out)
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertGreaterThan(doc.page(at: 0)!.annotations.count, 0, "高亮 PDF 应带差异批注")
    }

    func testSmartPairCompareAcrossPages() throws {
        let a = tmp.appendingPathComponent("sa.pdf"), b = tmp.appendingPathComponent("sb.pdf")
        try Self.makePDF(a, pages: [["First section content alpha"], ["Second section content beta"]])
        try Self.makePDF(b, pages: [["Second section content beta"], ["First section content alpha"]])
        let options = CompareOptions(mode: .text, pairByIndex: false, detailedTextDiff: true)
        let r = try PDFCompareService.compare(left: a, right: b, options: options)
        XCTAssertTrue(r.usedSmartPairing)
        XCTAssertEqual(r.changedPages, 0, "重排页面后智能配对应判定内容一致")
        XCTAssertEqual(r.allPages.map { $0.rightPageIndex }, [1, 0])
    }

    func testOCRScansComparison() throws {
        // 扫描件：页面只是图像（无文本层），嵌入文字像素
        func makeScan(_ url: URL, text: String) throws {
            var box = CGRect(x: 0, y: 0, width: 500, height: 160)
            let cg = CGContext(url as CFURL, mediaBox: &box, nil)!
            cg.beginPDFPage(nil)
            cg.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); cg.fill(box)
            let attr = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 44), .foregroundColor: NSColor.black])
            cg.textPosition = CGPoint(x: 30, y: 60)
            CTLineDraw(CTLineCreateWithAttributedString(attr), cg)
            cg.endPDFPage(); cg.closePDF()
        }
        let a = tmp.appendingPathComponent("scanA.pdf"), b = tmp.appendingPathComponent("scanB.pdf")
        try makeScan(a, text: "HELLO WORLD")
        try makeScan(b, text: "HELLO BRAVE WORLD")
        // 无 OCR：两边文本都空 → 文字模式判一致（旧缺陷）
        _ = try? PDFCompareService.compare(left: a, right: b, options: CompareOptions(mode: .text, ocrScans: false, detailedTextDiff: true))

        // 开 OCR：应能检出文字不同
        let withOCR = try PDFCompareService.compare(left: a, right: b, options: CompareOptions(mode: .text, dpi: 200, ocrScans: true, detailedTextDiff: true))
        XCTAssertGreaterThanOrEqual(withOCR.changedPages, 1, "OCR 对比应发现扫描件文字差异")
    }
}

extension CompareEnhancementTests {
    func testPageFingerprintSkipsIdenticalPages() throws {
        let a = tmp.appendingPathComponent("fpa.pdf")
        let b = tmp.appendingPathComponent("fpb.pdf")
        // 3 页：第 1 页相同、第 2 页相同、第 3 页不同
        try Self.makePDF(a, pages: [["Same page one"], ["Same page two"], ["Original third page"]])
        try Self.makePDF(b, pages: [["Same page one"], ["Same page two"], ["Changed third page"]])
        let opts = CompareOptions(mode: .visual, dpi: 96, threshold: 0.01, pairByIndex: true, detailedTextDiff: false)
        let r = try PDFCompareService.compare(left: a, right: b, options: opts)
        XCTAssertEqual(r.skippedByFingerprintCount, 2, "前两页指纹一致，应被跳过")
        XCTAssertEqual(r.identicalPages, 2)
        XCTAssertEqual(r.changedPages, 1)
        XCTAssertTrue(r.allPages[0].skippedByFingerprint)
        XCTAssertTrue(r.allPages[0].fingerprintMatched)
        XCTAssertNil(r.allPages[0].maskPNG, "指纹跳过的页不应做全分辨率渲染/掩码")
        XCTAssertFalse(r.allPages[2].skippedByFingerprint)
        XCTAssertFalse(r.allPages[2].fingerprintMatched)

        // 纯文字模式不做视觉渲染，也不走指纹跳过
        let textResult = try PDFCompareService.compare(left: a, right: b,
                                                       options: CompareOptions(mode: .text, pairByIndex: true))
        XCTAssertEqual(textResult.skippedByFingerprintCount, 0)

        // 指纹本身：相同页面指纹一致、不同页面指纹不同
        let da = try PDFDocumentService.open(url: a), db = try PDFDocumentService.open(url: b)
        let fa0 = PageFingerprint.fingerprint(for: da.page(at: 0)!)
        let fb0 = PageFingerprint.fingerprint(for: db.page(at: 0)!)
        let fa2 = PageFingerprint.fingerprint(for: da.page(at: 2)!)
        let fb2 = PageFingerprint.fingerprint(for: db.page(at: 2)!)
        XCTAssertNotNil(fa0); XCTAssertEqual(fa0, fb0)
        XCTAssertNotEqual(fa2, fb2)
    }

    func testCompareCancellationThrows() throws {
        let a = tmp.appendingPathComponent("ca.pdf")
        let b = tmp.appendingPathComponent("cb.pdf")
        try Self.makePDF(a, pages: [["Page A1"], ["Page A2"], ["Page A3"]])
        try Self.makePDF(b, pages: [["Page B1"], ["Page B2"], ["Page B3"]])
        // 立即取消：应在首页前抛出 cancelled
        let opts = CompareOptions(mode: .both, pairByIndex: true, isCancelled: { true })
        XCTAssertThrowsError(try PDFCompareService.compare(left: a, right: b, options: opts)) { err in
            guard case PDFEngineError.cancelled = err else {
                return XCTFail("应抛出 PDFEngineError.cancelled，实际：\(err)")
            }
        }
        // 进度回调阶段取消：收到第一次进度后置位，下一次检查应抛出
        let flag = CancelAfterFirstProgress()
        let opts2 = CompareOptions(mode: .visual, pairByIndex: true, isCancelled: { flag.isCancelled })
        XCTAssertThrowsError(try PDFCompareService.compare(left: a, right: b, options: opts2, progress: { _ in flag.mark() })) { err in
            guard case PDFEngineError.cancelled = err else {
                return XCTFail("中途取消应抛出 cancelled，实际：\(err)")
            }
        }
        // 未取消正常完成
        let r = try PDFCompareService.compare(left: a, right: b, options: CompareOptions(mode: .text, pairByIndex: true))
        XCTAssertEqual(r.totalPages, 3)
    }
}

private final class CancelAfterFirstProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func mark() { lock.lock(); value = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
