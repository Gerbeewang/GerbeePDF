// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics

/// 精确体积控制（#3）：目标体积 ±tolerance% 求解器。
///
/// 性能优化策略（替代原先「每轮二分都整本重新渲染+编码+落盘」的慢路径）：
/// 1. 每个 DPI 档位只并行渲染一次，位图有界缓存在内存中；同一 DPI 下调 JPEG 质量只做并行编码，不重复光栅化页面。
/// 2. 体积预估公式 `sum(JPEG bytes) + 容器开销`（文本层流开销在首次组装后校准），试探阶段不反复组装/落盘整本 PDF；
///    仅对最终候选做内存/文件组装验证，若真实字节偏出窗口再用已缓存位图做最多几轮质量精修。
/// 3. 先二分 JPEG 质量；若 q=0.05 仍超标则在 [minDPI, dpi] 二分 DPI；若清晰优先且结果远低于目标下限则提高 DPI 二分。
/// 4. 最终输出直接复用已编码的最优 JPEG 字节，不再重渲染整本。
public enum SizeTargetSolver {

    public struct Options: Sendable {
        /// 目标体积（字节）
        public var targetBytes: Int64
        /// 允许误差策略（百分比；例如 2 表示目标 ±2%）
        public var tolerancePercent: Double
        /// 误差策略：strictBelow（严格 ≤ 目标）或 symmetric（目标 ±tolerance）
        public var strictBelow: Bool
        /// 优先级：清晰优先（尽量高 DPI/高质量）或体积优先
        public var preferQuality: Bool
        /// 保留文本层（不可见文字叠加）
        public var keepTextLayer: Bool
        /// 密码
        public var password: String?
        /// 最小/最大 DPI
        public var minDPI: CGFloat
        public var maxDPI: CGFloat
        /// 单档质量二分最大迭代次数
        public var maxIterations: Int
        public var timeBudget: TimeInterval
        /// 可选取消回调
        public var isCancelled: (@Sendable () -> Bool)?

        public init(targetBytes: Int64, tolerancePercent: Double = 2.0, strictBelow: Bool = false,
                    preferQuality: Bool = true, keepTextLayer: Bool = false, password: String? = nil,
                    minDPI: CGFloat = 72, maxDPI: CGFloat = 600, maxIterations: Int = 12,
                    timeBudget: TimeInterval = 120, isCancelled: (@Sendable () -> Bool)? = nil) {
            self.targetBytes = max(1, targetBytes)
            self.tolerancePercent = max(0, tolerancePercent)
            self.strictBelow = strictBelow
            self.preferQuality = preferQuality
            self.keepTextLayer = keepTextLayer
            self.password = password
            self.minDPI = max(36, minDPI)
            self.maxDPI = max(self.minDPI, maxDPI)
            self.maxIterations = max(2, maxIterations)
            self.timeBudget = max(5, timeBudget)
            self.isCancelled = isCancelled
        }
    }

    public struct SolveResult: Sendable {
        public var outputURL: URL
        public var originalBytes: Int64
        public var targetBytes: Int64
        public var finalBytes: Int64
        public var usedDPI: CGFloat
        public var usedQuality: CGFloat
        public var reached: Bool
        public var minimumReachableBytes: Int64
        public var iterations: Int
        public var elapsed: TimeInterval
        public var note: String
        public var keptOriginal: Bool

        public var errorPercent: Double {
            guard targetBytes > 0 else { return 0 }
            return (Double(finalBytes - targetBytes) / Double(targetBytes)) * 100
        }
    }

    public static func solve(inputURL: URL, outputURL: URL, options: Options,
                             progress: ProgressHandler? = nil) throws -> SolveResult {
        let started = Date()
        let fm = FileManager.default
        guard fm.fileExists(atPath: inputURL.path) else {
            throw PDFEngineError.fileNotFound(inputURL.path)
        }
        let originalBytes = (try? fm.attributesOfItem(atPath: inputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let doc = try PDFDocumentService.open(url: inputURL, password: options.password)
        guard doc.pageCount > 0 else { throw PDFEngineError.emptyDocument }

        let work = fm.temporaryDirectory.appendingPathComponent("gerbee-sizesolver-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        func checkCancelled() throws {
            if options.isCancelled?() == true { throw PDFEngineError.cancelled }
        }
        try checkCancelled()

        let target = Double(options.targetBytes)
        let upperLimit = options.strictBelow ? target : target * (1.0 + options.tolerancePercent / 100.0)
        let lowerLimit = options.strictBelow ? 0.0 : target * (1.0 - options.tolerancePercent / 100.0)

        let session = RasterCompressionSession(doc: doc, sourceURL: inputURL, password: options.password,
                                               keepTextLayer: options.keepTextLayer)
        var overhead = Double(session.pageCount * 700 + 1200)
        var iterations = 0

        func outOfTime() -> Bool { Date().timeIntervalSince(started) > options.timeBudget }
        func isInWindow(_ bytes: Double) -> Bool { bytes >= lowerLimit && bytes <= upperLimit }

        struct Candidate {
            var bytes: Int64
            var dpi: CGFloat
            var quality: CGFloat
        }
        var bestMatch: Candidate? = nil
        var bestUnder: Candidate? = nil
        var minCand: Candidate? = nil

        func isBetter(_ a: Candidate, than b: Candidate?) -> Bool {
            guard let b else { return true }
            if isInWindow(Double(a.bytes)) != isInWindow(Double(b.bytes)) {
                return isInWindow(Double(a.bytes))
            }
            if options.strictBelow {
                let au = Double(a.bytes) <= target, bu = Double(b.bytes) <= target
                if au != bu { return au }
                if au { return a.bytes > b.bytes }
                return a.bytes < b.bytes
            }
            return abs(Double(a.bytes) - target) < abs(Double(b.bytes) - target)
        }

        func record(_ c: Candidate) {
            if minCand == nil || c.bytes < minCand!.bytes { minCand = c }
            if Double(c.bytes) <= upperLimit {
                if bestUnder == nil || c.bytes > bestUnder!.bytes { bestUnder = c }
            }
            if isBetter(c, than: bestMatch) { bestMatch = c }
        }

        /// CGPDFContext 会把字节完全相同的 JPEG 合并成共享 XObject 只存一份，因此体积预估必须对 JPEG 去重求和。
        func uniqueJpegBytes(_ jpegs: [Data]) -> Double {
            var seen = Set<Data>()
            var total = 0.0
            for d in jpegs where seen.insert(d).inserted {
                total += Double(d.count)
            }
            return total
        }

        @discardableResult
        func eval(level: RasterCompressionSession.RenderedLevel, dpi: CGFloat, quality: CGFloat,
                  exact: Bool = false) throws -> (bytes: Int64, quality: CGFloat) {
            try checkCancelled()
            iterations += 1
            progress?(min(0.9, Double(iterations) / Double(max(12, options.maxIterations * 2))))
            let q = max(0.05, min(1.0, quality))
            let jpegs = try session.encodeJPEGs(for: level, quality: q, isCancelled: options.isCancelled)
            let sum = uniqueJpegBytes(jpegs)
            var bytes = Int64((sum + overhead).rounded())
            if exact || !didCalibrateOverhead {
                let data = try session.buildPDFData(jpegs: jpegs, isCancelled: options.isCancelled)
                bytes = Int64(data.count)
                overhead = max(0, Double(data.count) - sum)
                didCalibrateOverhead = true
            }
            record(Candidate(bytes: bytes, dpi: dpi, quality: q))
            return (bytes, q)
        }
        var didCalibrateOverhead = false

        let qMin: CGFloat = 0.05, qMax: CGFloat = 1.0

        /// 在固定 DPI 下二分质量求「≤ upperLimit 的最大 q」，返回 (qMin 字节, 该档最优质量, 该档最优质量预估字节)。
        func searchQuality(dpi: CGFloat, level: RasterCompressionSession.RenderedLevel, seedQ: CGFloat? = nil) throws -> (Int64, CGFloat, Int64) {
            let low = try eval(level: level, dpi: dpi, quality: qMin)
            if Double(low.bytes) > upperLimit { return (low.bytes, qMin, low.bytes) }

            // 优先探测清晰优先常用的中高质量点，可直接命中窗口
            let hiStart = seedQ ?? 0.7
            let probe = try eval(level: level, dpi: dpi, quality: hiStart)
            var lo = low.quality, hi = qMax
            var bestQ = low.quality, bestBytes = low.bytes
            if Double(probe.bytes) <= upperLimit {
                lo = max(lo, probe.quality)
                bestQ = probe.quality
                bestBytes = probe.bytes
            } else {
                hi = min(hi, probe.quality)
            }

            let steps = max(4, min(10, options.maxIterations))
            let effectiveLower = options.strictBelow
                ? max(0, target * (1.0 - min(max(1.0, options.tolerancePercent), 2.0) / 100.0))
                : lowerLimit
            let halfWindow = max(1.0, (upperLimit - effectiveLower) / 2.0)
            for _ in 0..<steps {
                if outOfTime() || hi - lo < 0.012 { break }
                let mid = ((lo + hi) / 2 * 100).rounded() / 100
                let c = try eval(level: level, dpi: dpi, quality: mid)
                if Double(c.bytes) <= upperLimit {
                    lo = CGFloat(c.quality)
                    bestQ = CGFloat(c.quality)
                    bestBytes = c.bytes
                } else {
                    hi = CGFloat(c.quality)
                }
                if Double(c.bytes) >= effectiveLower && Double(c.bytes) <= upperLimit && abs(Double(c.bytes) - target) <= halfWindow * 0.35 {
                    break
                }
            }
            // 二分结果太低于目标且 probe 曾落在窗口内时，取更接近目标的候选（record 已记录两者，最终按 bestMatch 挑选）
            _ = bestBytes
            return (low.bytes, bestQ, bestBytes)
        }

        // 初始 DPI：兼顾目标/原体积比值
        let ratio = originalBytes > 0 ? target / Double(originalBytes) : 0.5
        // 位图内存上限保护：避免高 DPI 大页数文档一次缓存全部位图撑爆内存
        var startDPI: CGFloat = ratio > 0.7 ? 170 : (ratio > 0.4 ? 135 : (ratio > 0.2 ? 105 : 80))
        var effectiveMaxDPI = options.maxDPI
        while effectiveMaxDPI > options.minDPI && session.estimatedBitmapBytes(dpi: effectiveMaxDPI) > 420 * 1024 * 1024 {
            effectiveMaxDPI = max(options.minDPI, effectiveMaxDPI * 0.8)
        }
        startDPI = max(options.minDPI, min(effectiveMaxDPI, startDPI))

        let refineLower = options.strictBelow
            ? max(0, target * (1.0 - max(0.02, options.tolerancePercent / 100.0)))
            : lowerLimit

        let startLevel = try session.renderedLevel(dpi: startDPI, isCancelled: options.isCancelled)
        let initial = try searchQuality(dpi: startDPI, level: startLevel)

        if Double(initial.0) > upperLimit {
            // 需要降 DPI：在 [minDPI, startDPI] 二分最大可达 DPI
            var loD = options.minDPI, hiD = startDPI
            var bestD = options.minDPI
            for _ in 0..<8 {
                try checkCancelled()
                if outOfTime() || hiD - loD < 3 { break }
                let mid = ((loD + hiD) / 2).rounded()
                let lv = try session.renderedLevel(dpi: mid, isCancelled: options.isCancelled)
                let r = try searchQuality(dpi: mid, level: lv)
                if Double(r.0) <= upperLimit {
                    loD = mid
                    bestD = mid
                } else {
                    hiD = mid
                }
            }
            let bestLv = try session.renderedLevel(dpi: bestD, isCancelled: options.isCancelled)
            _ = try searchQuality(dpi: bestD, level: bestLv)
        } else if options.preferQuality, let bm = bestMatch, Double(bm.bytes) < refineLower, startDPI < effectiveMaxDPI {
            // 初始 DPI 下 q=1 都填不满目标下限（strictBelow 下按 refineLower 判断）：升 DPI 提高清晰度
            var loD = startDPI, hiD = min(effectiveMaxDPI, startDPI * 3)
            var bestD = startDPI
            for _ in 0..<5 {
                try checkCancelled()
                if outOfTime() || hiD - loD < 3 { break }
                let mid = ((loD + hiD) / 2).rounded()
                let lv = try session.renderedLevel(dpi: mid, isCancelled: options.isCancelled)
                let r = try searchQuality(dpi: mid, level: lv)
                if Double(r.0) <= upperLimit {
                    loD = mid
                    bestD = mid
                } else {
                    hiD = mid
                }
            }
            let bestLv = try session.renderedLevel(dpi: bestD, isCancelled: options.isCancelled)
            _ = try searchQuality(dpi: bestD, level: bestLv)
        }

        try checkCancelled()
        let anchor = bestMatch ?? bestUnder ?? minCand ?? Candidate(bytes: Int64(target), dpi: startDPI, quality: initial.1)
        var finalDPI = anchor.dpi
        var finalQ = anchor.quality

        // 输出前用已编码 JPEG 组装一次（同时校准文本流开销），若偏出窗口再用缓存位图做局部质量精修
        let anchorLevel = try session.renderedLevel(dpi: finalDPI, isCancelled: options.isCancelled)
        let anchorJpegs = try session.encodeJPEGs(for: anchorLevel, quality: finalQ, isCancelled: options.isCancelled)
        let tmpFile = work.appendingPathComponent("best.pdf")
        try session.writePDF(jpegs: anchorJpegs, to: tmpFile, isCancelled: options.isCancelled)
        var bestRealBytes = (try? fm.attributesOfItem(atPath: tmpFile.path)[.size] as? NSNumber)?.int64Value ?? Int64.max
        didCalibrateOverhead = true
        overhead = max(0, Double(bestRealBytes) - uniqueJpegBytes(anchorJpegs))

        func betterReal(_ b1: Int64, _ b2: Int64) -> Bool {
            let aIn = isInWindow(Double(b1)), bIn = isInWindow(Double(b2))
            if aIn != bIn { return aIn }
            if options.strictBelow {
                let au = Double(b1) <= target, bu = Double(b2) <= target
                if au != bu { return au }
                return au ? b1 > b2 : b1 < b2
            }
            return abs(Double(b1) - target) < abs(Double(b2) - target)
        }

        func inTargetWindow(_ b: Double) -> Bool {
            return b >= refineLower && b <= upperLimit && (!options.strictBelow || b <= target)
        }
        func needsRefinement(_ b: Int64) -> Bool { return !inTargetWindow(Double(b)) }

        if needsRefinement(bestRealBytes), !outOfTime() {
            let baseD = finalDPI
            let lvAnchor = anchorLevel
            var tested: [(CGFloat, Int64)] = []

            func tryPoint(_ qRaw: CGFloat) throws {
                try checkCancelled()
                if outOfTime() { return }
                let q = min(qMax, max(qMin, (qRaw * 10000).rounded() / 10000))
                if tested.contains(where: { abs($0.0 - q) < 0.0004 }) { return }
                iterations += 1
                let jpegs = try session.encodeJPEGs(for: lvAnchor, quality: q, isCancelled: options.isCancelled)
                let data = try session.buildPDFData(jpegs: jpegs, isCancelled: options.isCancelled)
                let actual = Int64(data.count)
                overhead = max(0, Double(actual) - uniqueJpegBytes(jpegs))
                tested.append((q, actual))
                record(Candidate(bytes: actual, dpi: baseD, quality: q))
                if betterReal(actual, bestRealBytes) {
                    bestRealBytes = actual
                    finalDPI = baseD
                    finalQ = q
                    try data.write(to: tmpFile, options: .atomic)
                }
            }

            try tryPoint(finalQ)
            for i in 0...12 {
                try checkCancelled()
                if inTargetWindow(Double(bestRealBytes)) || outOfTime() { break }
                try tryPoint(qMin + (qMax - qMin) * CGFloat(i) / 12.0)
            }

            for round in 0..<14 {
                try checkCancelled()
                if !needsRefinement(bestRealBytes) || outOfTime() { break }
                let below = tested.filter { Double($0.1) < target }.max(by: { $0.1 < $1.1 })
                let above = tested.filter { Double($0.1) >= target }.min(by: { $0.1 < $1.1 })
                var nextQ: CGFloat = 0.5
                if let b = below, let a = above, b.0 < a.0 {
                    let ratioQ = b.0 + (a.0 - b.0) * CGFloat((target - Double(b.1)) / max(1.0, Double(a.1 - b.1)))
                    nextQ = (round % 2 == 0) ? ratioQ : (b.0 + a.0) / 2.0
                    if abs(nextQ - b.0) < 0.0004 || abs(a.0 - nextQ) < 0.0004 {
                        nextQ = b.0 + (a.0 - b.0) * CGFloat(max(0.1, 0.37 - Double(round) * 0.06))
                    }
                } else if let closest = tested.min(by: { abs(Double($0.1) - target) < abs(Double($1.1) - target) }) {
                    nextQ = closest.0 + (round % 2 == 0 ? 1 : -1) * CGFloat(0.003 * Double(round / 2 + 1))
                }
                try tryPoint(nextQ)
            }

            if needsRefinement(bestRealBytes), !outOfTime() {
                for dc in [baseD * 1.04, baseD * 0.96] {
                    try checkCancelled()
                    let d = min(effectiveMaxDPI, max(options.minDPI, dc.rounded()))
                    if abs(d - baseD) < 1 { continue }
                    let lv2 = try session.renderedLevel(dpi: d, isCancelled: options.isCancelled)
                    for i in 0...14 {
                        try checkCancelled()
                        if !needsRefinement(bestRealBytes) || outOfTime() { break }
                        iterations += 1
                        let q = min(qMax, max(qMin, qMin + (qMax - qMin) * CGFloat(i) / 14.0))
                        let jpegs = try session.encodeJPEGs(for: lv2, quality: q, isCancelled: options.isCancelled)
                        let data = try session.buildPDFData(jpegs: jpegs, isCancelled: options.isCancelled)
                        let actual = Int64(data.count)
                        record(Candidate(bytes: actual, dpi: d, quality: q))
                        if betterReal(actual, bestRealBytes) {
                            bestRealBytes = actual
                            finalDPI = d
                            finalQ = q
                            try data.write(to: tmpFile, options: .atomic)
                        }
                    }
                    if !needsRefinement(bestRealBytes) { break }
                }
            }
        }

        // strictBelow 模式下若精修后真实字节仍 > target 且当前 DPI > minDPI，则继续向下步进/二分 DPI 直至 <= target
        if options.strictBelow, Double(bestRealBytes) > target, finalDPI > options.minDPI, !outOfTime() {
            var hiD = finalDPI
            let loD = options.minDPI
            var probeD = max(loD, (finalDPI * 0.85).rounded())
            for _ in 0..<8 {
                try checkCancelled()
                if outOfTime() { break }
                let d = max(loD, min(hiD - 1, probeD))
                let lv = try session.renderedLevel(dpi: d, isCancelled: options.isCancelled)
                let jpegsLow = try session.encodeJPEGs(for: lv, quality: qMin, isCancelled: options.isCancelled)
                let dataLow = try session.buildPDFData(jpegs: jpegsLow, isCancelled: options.isCancelled)
                let actualLow = Int64(dataLow.count)
                iterations += 1
                record(Candidate(bytes: actualLow, dpi: d, quality: qMin))
                if betterReal(actualLow, bestRealBytes) {
                    bestRealBytes = actualLow
                    finalDPI = d
                    finalQ = qMin
                    try dataLow.write(to: tmpFile, options: .atomic)
                }
                if Double(actualLow) <= target {
                    var qLo = qMin, qHi = qMax
                    for _ in 0..<6 {
                        try checkCancelled()
                        if outOfTime() || qHi - qLo < 0.02 { break }
                        let qMid = ((qLo + qHi) / 2 * 100).rounded() / 100
                        let jMid = try session.encodeJPEGs(for: lv, quality: qMid, isCancelled: options.isCancelled)
                        let dMid = try session.buildPDFData(jpegs: jMid, isCancelled: options.isCancelled)
                        let aMid = Int64(dMid.count)
                        iterations += 1
                        record(Candidate(bytes: aMid, dpi: d, quality: qMid))
                        if Double(aMid) <= target {
                            qLo = qMid
                            if betterReal(aMid, bestRealBytes) {
                                bestRealBytes = aMid
                                finalDPI = d
                                finalQ = qMid
                                try dMid.write(to: tmpFile, options: .atomic)
                            }
                        } else {
                            qHi = qMid
                        }
                    }
                    break
                }
                if d <= loD { break }
                hiD = d
                probeD = (hiD - loD <= 2) ? loD : ((loD + hiD) / 2.0).rounded()
            }
        }

        try checkCancelled()
        let isSameFile = inputURL.standardizedFileURL.resolvingSymlinksInPath() == outputURL.standardizedFileURL.resolvingSymlinksInPath()
        var outputBytes = bestRealBytes
        var keptOriginal = false
        var reached: Bool
        if originalBytes > 0 && outputBytes >= originalBytes {
            if !isSameFile {
                try Self.atomicInstall(from: inputURL, to: outputURL, copySource: true)
            }
            keptOriginal = true
            outputBytes = originalBytes
            finalDPI = 0; finalQ = 1
            reached = Double(originalBytes) <= upperLimit && (options.strictBelow ? Double(originalBytes) <= target : true)
        } else {
            try Self.atomicInstall(from: tmpFile, to: outputURL, copySource: false)
            outputBytes = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? outputBytes
            reached = options.strictBelow ? Double(outputBytes) <= target : (Double(outputBytes) >= lowerLimit && Double(outputBytes) <= upperLimit)
        }

        let minReachable = min(minCand?.bytes ?? outputBytes, keptOriginal ? originalBytes : outputBytes)
        let elapsed = Date().timeIntervalSince(started)
        let note: String
        if keptOriginal {
            note = "原文件已是较小形态，栅格化后无法更小，已保留原文件"
        } else if reached {
            note = String(format: "已达成目标（误差 %+.1f%%，DPI %.0f，质量 %.2f）", (Double(outputBytes) - target) / target * 100, finalDPI, finalQ)
        } else {
            note = "未能达成目标：最接近体积 \(PDFCompressor.formatBytes(outputBytes))，目标 \(PDFCompressor.formatBytes(options.targetBytes))；建议适当放宽目标体积"
        }
        progress?(1.0)
        return SolveResult(outputURL: outputURL, originalBytes: originalBytes, targetBytes: options.targetBytes,
                           finalBytes: outputBytes, usedDPI: finalDPI, usedQuality: finalQ, reached: reached,
                           minimumReachableBytes: minReachable, iterations: iterations, elapsed: elapsed,
                           note: note, keptOriginal: keptOriginal)
    }

    private static func atomicInstall(from source: URL, to destination: URL, copySource: Bool) throws {
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let staging = dir.appendingPathComponent(".gerbee-size-stage-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: staging) }
        if copySource {
            try fm.copyItem(at: source, to: staging)
        } else {
            do {
                try fm.moveItem(at: source, to: staging)
            } catch {
                try fm.copyItem(at: source, to: staging)
            }
        }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }
}
