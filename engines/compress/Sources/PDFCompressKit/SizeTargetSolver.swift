// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 精确体积控制（#3）：目标体积 ±2% 求解器。
/// 策略：固定 DPI 对 JPEG 质量 q ∈ [0.05, 1.0] 做二分求「不超过目标的最大 q」；
/// q 到下限仍超标 → 对 DPI 再做二分（72~600）；每轮评估渲染+编码整本 PDF。
public enum SizeTargetSolver {

    public struct Options: Sendable {
        /// 目标体积（字节）
        public var targetBytes: Int64
        /// 允许误差策略（百分比；例如 2 表示目标 ±2%）
        public var tolerancePercent: Double
        /// 误差策略：strictBelow（严格 ≤ 目标）或 symmetric（目标 ±tolerance）
        public var strictBelow: Bool
        /// 优先级：体积优先（允许更低质量尽快达标）或清晰优先（在达标前提下尽量高质量）
        public var preferQuality: Bool
        /// 保留文本层（不可见文字叠加）
        public var keepTextLayer: Bool
        /// 密码
        public var password: String?
        /// 最小/最大 DPI
        public var minDPI: CGFloat
        public var maxDPI: CGFloat
        /// 最大迭代次数（每阶段）与总时间预算（秒）
        public var maxIterations: Int
        public var timeBudget: TimeInterval
        /// 可选取消回调（每轮评估前检查；命中后抛出 PDFEngineError.cancelled）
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
            self.maxDPI = max(minDPI, maxDPI)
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
        /// 是否达成目标（在误差容限内或 ≤ 目标）
        public var reached: Bool
        /// 最小可达体积（若未达成目标）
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

    /// 求解并输出：生成落在目标附近的压缩 PDF（写新文件，不改原文件）。
    public static func solve(inputURL: URL, outputURL: URL, options: Options,
                             progress: ProgressHandler? = nil) throws -> SolveResult {
        let started = Date()
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw PDFEngineError.fileNotFound(inputURL.path)
        }
        let originalBytes = (try? FileManager.default.attributesOfItem(atPath: inputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let doc = try PDFDocumentService.open(url: inputURL, password: options.password)
        let pageCount = doc.pageCount
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("gerbee-sizesolver-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var iterations = 0
        func checkCancelled() throws {
            if options.isCancelled?() == true { throw PDFEngineError.cancelled }
        }
        try checkCancelled()
        // 单次评估：按 (dpi, quality) 渲染+编码整本，返回输出 PDF 字节数
        func evaluate(dpi: CGFloat, quality: CGFloat, to url: URL) throws -> Int64 {
            try checkCancelled()
            iterations += 1
            try PDFCompressor.rasterizeCompress(doc: doc, dpi: dpi, jpegQuality: quality,
                                                outputURL: url, keepTextLayer: options.keepTextLayer)
            return (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }

        // 指数剩余时间预算
        func outOfTime() -> Bool { Date().timeIntervalSince(started) > options.timeBudget }
        let workFile = work.appendingPathComponent("candidate.pdf")
        let target = options.targetBytes
        let upperLimit: Double = options.strictBelow ? Double(target) : Double(target) * (1.0 + options.tolerancePercent / 100.0)
        let lowerLimit: Double = options.strictBelow ? 0 : Double(target) * (1.0 - options.tolerancePercent / 100.0)

        // 阶段 1：固定初始 DPI，对质量 q 二分求 ≤ 目标的最大 q
        // 初始 DPI 取决于目标比原文件小多少：小幅度用高 DPI，大幅度用低 DPI 起步
        let ratio = originalBytes > 0 ? Double(target) / Double(originalBytes) : 0.5
        var dpi: CGFloat = ratio > 0.7 ? 200 : (ratio > 0.4 ? 150 : (ratio > 0.2 ? 120 : 96))
        dpi = max(options.minDPI, min(options.maxDPI, dpi))

        var best: (bytes: Int64, dpi: CGFloat, quality: CGFloat)? = nil
        var bestInWindow: (bytes: Int64, dpi: CGFloat, quality: CGFloat)? = nil
        var minReachable: Int64 = .max

        func record(bytes: Int64, dpi d: CGFloat, quality q: CGFloat) {
            minReachable = min(minReachable, bytes)
            // 若在目标窗口内（≤ upperLimit 且 ≥ lowerLimit[若未 strict]）则优先选「最接近 target 且质量更高」的
            let inUpper = Double(bytes) <= upperLimit
            if inUpper {
                if best == nil || bytes > best!.bytes { best = (bytes, d, q) }
                // 越接近目标越好：选择 |bytes - target| 最小的
                let dist = abs(Double(bytes) - Double(target))
                if bestInWindow == nil || dist < abs(Double(bestInWindow!.bytes) - Double(target)) {
                    bestInWindow = (bytes, d, q)
                }
            }
        }

        // 如果优先体积：先试最低质量看是否已低于目标；若可以，再向上二分提高质量
        let qMin: CGFloat = 0.05, qMax: CGFloat = 1.0
        // 先评估几个采样点，拟合体积-质量关系（粗略），避免过多整本渲染
        var foundAtDpi = false
        // 检查最低质量在初始 DPI 下是否仍超标
        let bytesAtMinQ = try evaluate(dpi: dpi, quality: qMin, to: workFile)
        record(bytes: bytesAtMinQ, dpi: dpi, quality: qMin)
        if bytesAtMinQ > Int64(upperLimit) {
            // 当前 DPI 无法达标 → 阶段 2：降低 DPI 直到达标（二分 DPI）
            let lowD = options.minDPI
            let highD = dpi
            let bytesAtMinD: Int64
            do { bytesAtMinD = try evaluate(dpi: lowD, quality: qMin, to: workFile) }
            catch { throw error }
            record(bytes: bytesAtMinD, dpi: lowD, quality: qMin)
            if bytesAtMinD > Int64(upperLimit) {
                // 即使最低 DPI + 最低质量也超标：返回最小可达
                dpi = lowD
                foundAtDpi = true
            } else {
                // 二分 DPI（lowD 可达标，highD 不达标）求最大可达标 DPI
                var lo = lowD, hi = highD
                for _ in 0..<6 where !outOfTime() {
                    let mid = (lo + hi) / 2
                    let b = try evaluate(dpi: mid, quality: qMin, to: workFile)
                    record(bytes: b, dpi: mid, quality: qMin)
                    if Double(b) <= upperLimit { lo = mid } else { hi = mid }
                }
                dpi = lo
                foundAtDpi = true
            }
        }
        if !foundAtDpi {
            // 当前 DPI 下最低质量已 ≤ 目标：二分质量求最大 q 使 bytes ≤ upperLimit
            var lo = qMin, hi = qMax
            for _ in 0..<options.maxIterations where !outOfTime() {
                let mid = (lo + hi) / 2
                let b = try evaluate(dpi: dpi, quality: mid, to: workFile)
                record(bytes: b, dpi: dpi, quality: mid)
                progress?(min(0.95, Double(iterations) / Double(options.maxIterations + 4)))
                if Double(b) <= upperLimit {
                    lo = mid
                } else {
                    hi = mid
                }
                if abs(hi - lo) < 0.01 { break }
            }
            // 若二分后最佳仍未进入窗口下限（过度压缩），尝试在「不超过 upperLimit 的前提下」能否提高质量到接近 target：
            // 实际上 lo 已经是满足 ≤upperLimit 的最大 q（在迭代精度内），若 bytes 远低于 target 说明该 DPI 下 q=1 也达不到 target：
            if let b = best?.bytes, options.preferQuality, Double(b) < lowerLimit, dpi < options.maxDPI, !outOfTime() {
                // 提高 DPI（重新二分一次 DPI 并配合质量）
                var loD = dpi, hiD = options.maxDPI
                for _ in 0..<4 where !outOfTime() {
                    let midD = (loD + hiD) / 2
                    // 在该 DPI 下试 q=0.9 与 q=0.5，取接近目标的
                    let b1 = try evaluate(dpi: midD, quality: 0.85, to: workFile)
                    record(bytes: b1, dpi: midD, quality: 0.85)
                    if Double(b1) < upperLimit && Double(b1) > Double(best?.bytes ?? 0) {
                        loD = midD
                    } else {
                        hiD = midD
                    }
                }
            }
        }

        // 选最终结果：优先 bestInWindow（最接近 target），否则 best（≤ 目标的最大体积），再否则最低可达
        let chosen: (bytes: Int64, dpi: CGFloat, quality: CGFloat)
        if let w = bestInWindow { chosen = w }
        else if let b = best { chosen = b }
        else {
            // 全部超标：返回最小可达（最低 DPI + 最低质量）
            let b = try evaluate(dpi: options.minDPI, quality: qMin, to: workFile)
            chosen = (b, options.minDPI, qMin)
        }
        try checkCancelled()
        // 按最终参数重新输出到目标路径（若最后一次评估的参数即 chosen，可直接复制；为稳妥重新生成一次）
        let finalBytes: Int64
        if chosen.bytes > 0 {
            try PDFCompressor.rasterizeCompress(doc: doc, dpi: chosen.dpi, jpegQuality: chosen.quality,
                                                outputURL: outputURL, keepTextLayer: options.keepTextLayer)
            finalBytes = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? chosen.bytes
        } else {
            throw PDFEngineError.writeFailed("无法生成压缩结果")
        }

        // 若所有方案都不比原文件小 → 保留原文件（沿用现有兜底，并提示）
        var finalUsedDPI = chosen.dpi, finalUsedQ = chosen.quality
        var keptOriginal = false
        if originalBytes > 0 && finalBytes >= originalBytes {
            if fm.fileExists(atPath: outputURL.path) { try? fm.removeItem(at: outputURL) }
            try fm.copyItem(at: inputURL, to: outputURL)
            keptOriginal = true
            finalUsedDPI = 0; finalUsedQ = 1
        }
        let reached: Bool
        if keptOriginal {
            reached = Double(originalBytes) <= upperLimit && (options.strictBelow ? originalBytes <= target : true)
        } else {
            reached = options.strictBelow ? finalBytes <= target : (Double(finalBytes) >= lowerLimit && Double(finalBytes) <= upperLimit)
        }
        let elapsed = Date().timeIntervalSince(started)
        var note: String
        if reached {
            note = String(format: "已达成目标（误差 %+.1f%%，DPI %.0f，质量 %.2f）", (Double(finalBytes - target) / Double(target)) * 100, finalUsedDPI, finalUsedQ)
        } else {
            note = "未能达成目标：最小可达 \(PDFCompressor.formatBytes(minReachable == .max ? finalBytes : minReachable))，目标 \(PDFCompressor.formatBytes(target))；建议降低 DPI / 转灰度 / 去除大图"
        }
        if keptOriginal { note = "原文件已是较小形态，栅格化后无法更小，已保留原文件" }
        progress?(1.0)
        return SolveResult(outputURL: outputURL, originalBytes: originalBytes, targetBytes: target,
                           finalBytes: keptOriginal ? originalBytes : finalBytes,
                           usedDPI: finalUsedDPI, usedQuality: finalUsedQ, reached: reached,
                           minimumReachableBytes: minReachable == .max ? finalBytes : minReachable,
                           iterations: iterations, elapsed: elapsed, note: note, keptOriginal: keptOriginal)
    }
}
