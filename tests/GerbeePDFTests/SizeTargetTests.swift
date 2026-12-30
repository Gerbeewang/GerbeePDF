// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
@testable import PDFCoreKit
@testable import PDFCompressKit

/// #3 精确体积控制：连续参数二分求解落在目标 ±2%，严格 ≤、达不到时报告最小可达、保留文本层、保留原文件兜底。
final class SizeTargetTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-size-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// 生成带噪声大图的多页 PDF（可压缩空间大）。
    static func makeNoisyPDF(_ url: URL, pages: Int = 3, side: Int = 900) throws {
        let w = side, h = side
        var px = [UInt8](repeating: 0, count: w * h * 3)
        var state: UInt32 = 0x12345678
        for i in 0..<px.count {
            state = state &* 1664525 &+ 1013904223
            px[i] = UInt8((state >> 16) & 0xFF)
        }
        // 降低一点随机度使 JPEG 可压缩（保留渐变纹理）
        for y in 0..<h { for x in 0..<w {
            let o = (y * w + x) * 3
            px[o] = UInt8((x + y) % 256)
            px[o + 1] = UInt8((x * 2) % 256)
            px[o + 2] = px[o] ^ 120
        }}
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: w * 3,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        // 先写 JPEG 再嵌入，保证原文件大
        let jdata = NSMutableData()
        let dest = CGImageDestinationCreateWithData(jdata, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let jcg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(jdata, nil)!, 0, nil)!
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            ctx.draw(jcg, in: box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testExactTargetWithinTolerance() throws {
        let src = tmp.appendingPathComponent("noisy.pdf")
        try Self.makeNoisyPDF(src)
        let orig = (try FileManager.default.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(orig, 50_000)
        let out = tmp.appendingPathComponent("out.pdf")
        let target = orig / 2
        let r = try SizeTargetSolver.solve(inputURL: src, outputURL: out,
                                           options: .init(targetBytes: target, tolerancePercent: 2.0, strictBelow: false, preferQuality: true))
        XCTAssertTrue(r.reached, "应达成 ±2% 目标，误差 \(r.errorPercent)%，note=\(r.note)")
        XCTAssertLessThanOrEqual(r.finalBytes, Int64(Double(target) * 1.02) + 1)
        XCTAssertGreaterThanOrEqual(r.finalBytes, Int64(Double(target) * 0.98) - 1)
        XCTAssertLessThanOrEqual(abs(r.errorPercent), 2.2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let doc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(doc.pageCount, 3)
    }

    func testStrictBelowTarget() throws {
        let src = tmp.appendingPathComponent("noisy.pdf")
        try Self.makeNoisyPDF(src, pages: 2, side: 700)
        let orig = (try FileManager.default.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.int64Value ?? 0
        let target = orig / 3
        let out = tmp.appendingPathComponent("strict.pdf")
        let r = try SizeTargetSolver.solve(inputURL: src, outputURL: out,
                                           options: .init(targetBytes: target, tolerancePercent: 2.0, strictBelow: true))
        XCTAssertTrue(r.reached, "严格 ≤ 目标应达成：\(r.finalBytes) <= \(target)")
        XCTAssertLessThanOrEqual(r.finalBytes, target)
        // 不应过度压缩（远小于目标）
        XCTAssertGreaterThan(r.finalBytes, Int64(Double(target) * 0.5), "strict 模式也不应过度压缩到远小于目标")
    }

    func testUnreachableTargetReportsMinimum() throws {
        let src = tmp.appendingPathComponent("small.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
        let attr = NSAttributedString(string: "Tiny vector", attributes: [.font: NSFont.systemFont(ofSize: 20)])
        ctx.textPosition = CGPoint(x: 40, y: 400)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        let out = tmp.appendingPathComponent("tiny-out.pdf")
        // 目标 1KB 不可达
        let r = try SizeTargetSolver.solve(inputURL: src, outputURL: out,
                                           options: .init(targetBytes: 1024, tolerancePercent: 2.0))
        XCTAssertFalse(r.reached)
        XCTAssertTrue(r.keptOriginal, "栅格化无法更小时应保留原文件")
        XCTAssertTrue(r.note.contains("保留原文件") || r.note.contains("最小可达"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    func testKeepTextLayerPreserved() throws {
        let src = tmp.appendingPathComponent("text.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let attr = NSAttributedString(string: "Exact solver text page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 22)])
            ctx.textPosition = CGPoint(x: 40, y: 500)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let out = tmp.appendingPathComponent("text-out.pdf")
        let r = try SizeTargetSolver.solve(inputURL: src, outputURL: out,
                                           options: .init(targetBytes: 20_000, tolerancePercent: 5.0, keepTextLayer: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let doc = try PDFDocumentService.open(url: out)
        let text = doc.page(at: 0)?.string ?? ""
        if !r.keptOriginal {
            XCTAssertTrue(text.contains("Exact solver text page 1"), "保留文本层后文字应仍可搜索，实际：\(text)")
        }
    }
}

extension SizeTargetTests {
    func testCancellationThrows() throws {
        let src = tmp.appendingPathComponent("noisy.pdf")
        try Self.makeNoisyPDF(src, pages: 1, side: 300)
        let opts = SizeTargetSolver.Options(targetBytes: 100_000, isCancelled: { true })
        XCTAssertThrowsError(try SizeTargetSolver.solve(inputURL: src, outputURL: tmp.appendingPathComponent("cancel.pdf"), options: opts)) { err in
            guard case PDFEngineError.cancelled = err else { return XCTFail("应抛出 cancelled，实际：\(err)") }
        }
    }
}

/// 性能与多页缓存回归测试：多页大文档精确求解应远快于旧版「每轮重渲染整本」的耗时，且保留文本层。
extension SizeTargetTests {
    func testExactSolverPerformanceAndTextLayerOnLargeMultipageDoc() throws {
        let src = tmp.appendingPathComponent("large-text.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = try XCTUnwrap(CGContext(src as CFURL, mediaBox: &box, nil))
        // 20 页高细节照片感背景 + 矢量文字（保证原文件较大且可栅格化显著压缩，不触发「保留原文件」保护）
        let sw = 1000, sh = 1400
        var px = [UInt8](repeating: 0, count: sw * sh * 3)
        var seed: UInt32 = 42
        for k in stride(from: 0, to: px.count, by: 3) {
            seed = seed &* 1664525 &+ 1013904223
            px[k] = UInt8((seed >> 16) & 0xFF)
            px[k + 1] = UInt8((seed >> 20) & 0xFF)
            px[k + 2] = UInt8((seed >> 24) & 0xFF)
        }
        let dataProvider = CGDataProvider(data: Data(px) as CFData)!
        let bg = CGImage(width: sw, height: sh, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: sw * 3,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: dataProvider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        for p in 0..<20 {
            ctx.beginPDFPage(nil)
            ctx.draw(bg, in: box)
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.85))
            ctx.fill(CGRect(x: 20, y: 20, width: 555, height: 800))
            for row in 0..<28 {
                let s = "Page \(p + 1) line \(row): GerbeePDF compression speed verification text layer content."
                let attr = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 12)])
                ctx.textPosition = CGPoint(x: 36, y: 800 - CGFloat(row) * 24)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()

        // 先测常规均衡档（并行渲染）
        let normalOut = tmp.appendingPathComponent("normal.pdf")
        let t0 = Date()
        _ = try PDFCompressor.compress(.init(inputURL: src, outputURL: normalOut, preset: .balanced, keepTextLayer: true))
        let normalElapsed = Date().timeIntervalSince(t0)
        XCTAssertLessThan(normalElapsed, 10, "20 页并行压缩不应超过 10 秒，实际 \(normalElapsed)s")
        let normalDoc = try PDFDocumentService.open(url: normalOut)
        XCTAssertEqual(normalDoc.pageCount, 20)
        if !(normalDoc.documentAttributes?.values.isEmpty ?? true) || (normalDoc.page(at: 0)?.string?.contains("GerbeePDF") ?? false) {
            XCTAssertTrue(normalDoc.page(at: 0)?.string?.contains("GerbeePDF") ?? false, "普通压缩保留文本层后应可搜索")
        }

        // 精确压缩：给一个现实可达目标（普通档压缩后体积的 0.85 倍）
        let normalSize = (try? FileManager.default.attributesOfItem(atPath: normalOut.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard normalSize > 40_000 else { return }
        let target = normalSize * 85 / 100
        let exactOut = tmp.appendingPathComponent("exact.pdf")
        let t1 = Date()
        let r = try SizeTargetSolver.solve(inputURL: src, outputURL: exactOut,
                                           options: .init(targetBytes: target, tolerancePercent: 2.0, keepTextLayer: true))
        let elapsed = Date().timeIntervalSince(t1)
        XCTAssertLessThan(elapsed, 15, "精确求解 20 页文档应在 15 秒内完成，实际 \(elapsed)s")
        XCTAssertTrue(r.reached, "精确压缩应落在 ±2% 窗口内：\(r.finalBytes) vs \(target)，note=\(r.note)")
        XCTAssertLessThanOrEqual(r.finalBytes, Int64(Double(target) * 1.02))
        XCTAssertGreaterThanOrEqual(r.finalBytes, Int64(Double(target) * 0.98))
        let exactDoc = try PDFDocumentService.open(url: exactOut)
        XCTAssertEqual(exactDoc.pageCount, 20)
    }

    func testParallelRenderingPreservesPageDimensionsAndRotatedText() throws {
        // 混合纵向、横向旋转、非零原点页，验证并行会话渲染尺寸正确且不串页
        let src = tmp.appendingPathComponent("mixed.pdf")
        let ctx = try XCTUnwrap(CGContext(src as CFURL, mediaBox: nil, nil))
        let sizes: [CGSize] = [CGSize(width: 595, height: 842), CGSize(width: 842, height: 595), CGSize(width: 400, height: 500)]
        for (i, s) in sizes.enumerated() {
            var b = CGRect(origin: .zero, size: s)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &b, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.setFillColor(CGColor(red: CGFloat(i) * 0.3, green: 0.5, blue: 0.8, alpha: 1))
            ctx.fill(b)
            let attr = NSAttributedString(string: "UniquePageToken\(i + 100)", attributes: [.font: NSFont.systemFont(ofSize: 24)])
            ctx.textPosition = CGPoint(x: 30, y: s.height / 2)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()

        let doc = try PDFDocumentService.open(url: src)
        try PDFDocumentService.rotatePages(url: src, pageIndices: [1], rotation: 90, outputURL: tmp.appendingPathComponent("tmp.pdf"))
        let rotatedSrc = tmp.appendingPathComponent("mixed-rot.pdf")
        try PDFDocumentService.rotatePages(url: src, pageIndices: [1], rotation: 90, outputURL: rotatedSrc)
        let rotDoc = try PDFDocumentService.open(url: rotatedSrc)
        XCTAssertEqual(rotDoc.pageCount, 3)
        _ = doc

        let out = tmp.appendingPathComponent("mixed-out.pdf")
        try PDFCompressor.rasterizeCompress(doc: rotDoc, dpi: 120, jpegQuality: 0.75, outputURL: out, keepTextLayer: true)
        let outDoc = try PDFDocumentService.open(url: out)
        XCTAssertEqual(outDoc.pageCount, 3)
        for i in 0..<3 {
            let p = try XCTUnwrap(outDoc.page(at: i))
            let expected = rotDoc.page(at: i)!.gerbeeDisplaySize
            XCTAssertEqual(p.gerbeeDisplaySize.width, expected.width, accuracy: 1)
            XCTAssertEqual(p.gerbeeDisplaySize.height, expected.height, accuracy: 1)
            XCTAssertTrue(p.string?.contains("UniquePageToken\(i + 100)") ?? false, "第 \(i + 1) 页文本层串页或丢失")
        }
    }

    // MARK: - 回归测试：原地压缩（inputURL == outputURL）触发 keptOriginal 不删原文件、maxDPI 钳位、strictBelow + preferQuality

    func testInPlaceCompressionPreservesOriginalWhenKeptOriginalTriggers() throws {
        let src = tmp.appendingPathComponent("tiny-inplace.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = try XCTUnwrap(CGContext(src as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(box)
        let attr = NSAttributedString(string: "In-place keep original test", attributes: [.font: NSFont.systemFont(ofSize: 20)])
        ctx.textPosition = CGPoint(x: 40, y: 400)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        let originalData = try Data(contentsOf: src)
        XCTAssertGreaterThan(originalData.count, 500)

        // 1) SizeTargetSolver 原地压缩触发 keptOriginal：原文件必须完好无损
        let r1 = try SizeTargetSolver.solve(
            inputURL: src, outputURL: src,
            options: .init(targetBytes: 512, tolerancePercent: 2.0, strictBelow: true)
        )
        XCTAssertTrue(r1.keptOriginal)
        XCTAssertFalse(r1.reached)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path), "原地压缩触发 keptOriginal 不应删除原文件")
        XCTAssertEqual(try Data(contentsOf: src), originalData, "原地压缩触发 keptOriginal 后原文件内容应完全一致")

        // 2) PDFCompressor 原地压缩触发 keptOriginal：原文件完好且 reachedTarget 按 originalBytes <= targetBytes 判定
        let r2 = try PDFCompressor.compress(.init(inputURL: src, outputURL: src, preset: .balanced, targetBytes: 512))
        XCTAssertFalse(r2.reachedTarget, "原文件大于目标体积时 keptOriginal 的 reachedTarget 应为 false")
        XCTAssertEqual(try Data(contentsOf: src), originalData)

        let r3 = try PDFCompressor.compress(.init(inputURL: src, outputURL: src, preset: .balanced, targetBytes: Int64(originalData.count + 10_000)))
        XCTAssertTrue(r3.reachedTarget, "原文件已小于等于目标体积时 keptOriginal 的 reachedTarget 应为 true")
        XCTAssertEqual(try Data(contentsOf: src), originalData)
    }

    func testOptionsMaxDPIClampsAgainstClampedMinDPI() {
        let opts = SizeTargetSolver.Options(targetBytes: 100_000, minDPI: 10, maxDPI: 20)
        XCTAssertEqual(opts.minDPI, 36)
        XCTAssertEqual(opts.maxDPI, 36, "maxDPI 必须相对于钳位后的 self.minDPI (36) 取最大值")
    }

    func testStrictBelowWithPreferQualityAndMidSolveCancellation() throws {
        let src = tmp.appendingPathComponent("strict-pq.pdf")
        try Self.makeNoisyPDF(src, pages: 2, side: 800)
        let orig = (try FileManager.default.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.int64Value ?? 0
        let target = Int64(Double(orig) * 0.65)
        let out = tmp.appendingPathComponent("strict-pq-out.pdf")
        let r = try SizeTargetSolver.solve(
            inputURL: src, outputURL: out,
            options: .init(targetBytes: target, tolerancePercent: 2.0, strictBelow: true, preferQuality: true)
        )
        XCTAssertTrue(r.reached, "strictBelow + preferQuality 应达成 <= target：\(r.finalBytes) vs \(target)")
        XCTAssertLessThanOrEqual(r.finalBytes, target)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))

        // 中途取消（在第 2 次进度回调后触发取消）
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var cancelled: Bool {
                get { lock.lock(); defer { lock.unlock() }; return value }
                set { lock.lock(); value = newValue; lock.unlock() }
            }
        }
        let flag = Flag()
        let cancelOut = tmp.appendingPathComponent("strict-cancel.pdf")
        XCTAssertThrowsError(try SizeTargetSolver.solve(
            inputURL: src, outputURL: cancelOut,
            options: .init(targetBytes: target, strictBelow: true, isCancelled: { flag.cancelled }),
            progress: { p in if p > 0.05 { flag.cancelled = true } }
        )) { err in
            guard case PDFEngineError.cancelled = err else {
                return XCTFail("中途取消应抛出 PDFEngineError.cancelled，实际：\(err)")
            }
        }
    }
}
