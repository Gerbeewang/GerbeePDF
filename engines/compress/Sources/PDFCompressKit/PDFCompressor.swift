// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CoreText

/// 压缩档位。
public enum CompressionPreset: String, CaseIterable, Sendable, Codable {
    case lossless      // 无损：仅优化图像编码/结构，不改画质
    case light         // 轻度：150 DPI，JPEG 0.85
    case balanced      // 均衡：120 DPI，JPEG 0.72
    case strong        // 强力：96 DPI，JPEG 0.55
    case extreme       // 极限：72 DPI，JPEG 0.42

    public var displayName: String {
        switch self {
        case .lossless: return "无损（仅优化结构）"
        case .light: return "轻度（清晰优先）"
        case .balanced: return "均衡（推荐）"
        case .strong: return "强力（体积优先）"
        case .extreme: return "极限（最小体积）"
        }
    }

    public var detail: String {
        switch self {
        case .lossless: return "不降采样、不重编码，保留可选中文本"
        case .light: return "约 150 DPI，JPEG 质量 0.85"
        case .balanced: return "约 120 DPI，JPEG 质量 0.72"
        case .strong: return "约 96 DPI，JPEG 质量 0.55"
        case .extreme: return "约 72 DPI，JPEG 质量 0.42，栅格化页面"
        }
    }

    /// 栅格化目标 DPI；nil 表示不栅格化（使用 PDFKit 原生重压缩）。
    public var rasterDPI: CGFloat? {
        switch self {
        case .lossless: return nil
        case .light: return 150
        case .balanced: return 120
        case .strong: return 96
        case .extreme: return 72
        }
    }

    public var jpegQuality: CGFloat {
        switch self {
        case .lossless: return 1.0
        case .light: return 0.85
        case .balanced: return 0.72
        case .strong: return 0.55
        case .extreme: return 0.42
        }
    }
}

/// 压缩请求。
public struct CompressionRequest: Sendable {
    public var inputURL: URL
    public var outputURL: URL
    public var preset: CompressionPreset
    /// 目标体积（字节）；设置后会从当前档位继续向更低质量搜索，直到达标或达到极限档。
    public var targetBytes: Int64?
    /// 保留文本层：栅格化压缩时，把原页面文本按词组位置以不可见文字重新叠加（保留可搜索/可选中）。
    public var keepTextLayer: Bool
    /// 是否允许把文档页栅格化（强力压缩时牺牲文本清晰度）。无损档忽略该值；
    /// 设为 false 时所有档位都回退为无损重写。
    public var allowRasterize: Bool
    /// 密码（加密 PDF）。
    public var password: String?

    public init(inputURL: URL, outputURL: URL, preset: CompressionPreset = .balanced,
                targetBytes: Int64? = nil, keepTextLayer: Bool = true, allowRasterize: Bool = true,
                password: String? = nil) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.preset = preset
        self.targetBytes = targetBytes
        self.keepTextLayer = keepTextLayer
        self.allowRasterize = allowRasterize
        self.password = password
    }
}

/// 压缩结果。
public struct CompressionResult: Sendable {
    public var outputURL: URL
    public var originalBytes: Int64
    public var compressedBytes: Int64
    /// 实际使用的档位（目标体积模式下可能比请求档位更激进）。
    public var usedPreset: CompressionPreset
    public var pageCount: Int
    /// 是否达成目标体积。
    public var reachedTarget: Bool
    public var note: String

    public var ratio: Double {
        guard originalBytes > 0 else { return 1 }
        return Double(compressedBytes) / Double(originalBytes)
    }

    public var savedBytes: Int64 { max(0, originalBytes - compressedBytes) }

    public var savedPercent: Double { (1 - ratio) * 100 }
}

/// 压缩引擎：本地离线，分两路：
/// 1) 无损：PDFKit 原生写选项（仅优化结构）；
/// 2) 轻/均衡/强/极限：整页按目标 DPI 栅格化 + JPEG 重编码（以 DCTDecode 流直接写入 PDF），
///    默认保留可搜索文本层（隐藏文字），可关闭。
public enum PDFCompressor {

    /// 压缩入口。
    public static func compress(_ request: CompressionRequest, progress: ProgressHandler? = nil) throws -> CompressionResult {
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw PDFEngineError.fileNotFound(request.inputURL.path)
        }
        let originalBytes = (try? FileManager.default.attributesOfItem(atPath: request.inputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let doc = try PDFDocumentService.open(url: request.inputURL, password: request.password)
        let pageCount = doc.pageCount
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }

        let fm = FileManager.default
        try fm.createDirectory(at: request.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("gerbee-compress-\(UUID().uuidString)")
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 候选档位序列：请求档位 -> 更激进（目标体积时）
        var candidates: [CompressionPreset] = [request.preset]
        if request.targetBytes != nil {
            let order: [CompressionPreset] = [.lossless, .light, .balanced, .strong, .extreme]
            if let idx = order.firstIndex(of: request.preset) {
                candidates = Array(order[idx...])
            }
        }
        // allowRasterize == false 时全部回退为无损重写
        if !request.allowRasterize {
            candidates = [.lossless]
        }

        var bestURL: URL?
        var bestBytes: Int64 = .max
        var bestPreset = request.preset
        var reached = true
        var note = ""

        let candidateCount = candidates.count   // 局部常量：后台进度闭包只读，避免捕获可变数组
        for (ci, preset) in candidates.enumerated() {
            let attemptURL = tmpDir.appendingPathComponent("attempt-\(preset.rawValue).pdf")
            let bytes = try compressOnce(doc: doc, sourceURL: request.inputURL, preset: preset,
                                         outputURL: attemptURL, request: request,
                                         progress: { p in
                                            let segment = 1.0 / Double(candidateCount)
                                            progress?(Double(ci) * segment + p * segment)
                                         })
            if bytes < bestBytes {
                bestBytes = bytes
                bestPreset = preset
                bestURL = attemptURL
            }
            if let target = request.targetBytes, bytes <= target {
                bestURL = attemptURL
                bestBytes = bytes
                bestPreset = preset
                reached = true
                break
            }
            if request.targetBytes == nil { break }
        }

        if let target = request.targetBytes, bestBytes > target {
            reached = false
            note = "已用最小体积档位，仍无法达到目标（当前 \(formatBytes(bestBytes))，目标 \(formatBytes(target))）"
        }
        guard let chosen = bestURL else { throw PDFEngineError.writeFailed("压缩未产出文件") }

        // 安全兜底：如果所有方案都不比原文件小（例如本身已是小体积矢量 PDF），保留原文件并提示
        var finalBytes = bestBytes
        if bestBytes >= originalBytes, originalBytes > 0 {
            if fm.fileExists(atPath: request.outputURL.path) { try? fm.removeItem(at: request.outputURL) }
            try fm.copyItem(at: request.inputURL, to: request.outputURL)
            finalBytes = originalBytes
            bestPreset = request.preset
            if note.isEmpty {
                note = "原文件已是较小的矢量/压缩形态，栅格化无法进一步减小体积，已保留原文件"
            }
        } else {
            if fm.fileExists(atPath: request.outputURL.path) { try? fm.removeItem(at: request.outputURL) }
            try fm.copyItem(at: chosen, to: request.outputURL)
        }
        progress?(1.0)

        return CompressionResult(outputURL: request.outputURL, originalBytes: originalBytes,
                                 compressedBytes: finalBytes, usedPreset: bestPreset, pageCount: pageCount,
                                 reachedTarget: reached, note: note)
    }

    /// 单档位压缩，返回输出字节数。
    private static func compressOnce(doc: PDFDocument, sourceURL: URL, preset: CompressionPreset,
                                     outputURL: URL, request: CompressionRequest,
                                     progress: @escaping ProgressHandler) throws -> Int64 {
        let fm = FileManager.default
        if preset == .lossless {
            // 无损档：不重编码图片（不设 saveImagesAsJPEGOption），只优化文档结构
            let ok = doc.write(to: outputURL, withOptions: [
                .optimizeImagesForScreenOption: false,
            ])
            if !ok { try? fm.copyItem(at: sourceURL, to: outputURL) }
            progress(1)
            let size = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size == 0 {
                // 兜底：若写入产出 0 字节空文件，先删除目标再复制源文件（否则 copyItem 会因“文件已存在”抛错）
                try? fm.removeItem(at: outputURL)
                try fm.copyItem(at: sourceURL, to: outputURL)
            }
            let finalSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return max(finalSize, 1)
        }

        guard let dpi = preset.rasterDPI else { throw PDFEngineError.unsupported("未知压缩档位") }
        try rasterizeCompress(doc: doc, dpi: dpi, jpegQuality: preset.jpegQuality, outputURL: outputURL,
                              keepTextLayer: request.keepTextLayer, progress: progress)
        let size = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size
    }

    /// 整页栅格化压缩：按 DPI 渲染每页 -> JPEG 编码 -> 以 JPEG 流直接写入 PDF（DCTDecode）。
    /// - 逐页流式处理（渲染、编码、绘制、释放），不把整本 PDF 的位图同时缓存在内存中。
    /// - 画布与新页面框使用页面「显示尺寸」（已考虑 /Rotate 旋转），旋转页不会被裁切。
    /// - keepTextLayer == true 时把原页文本词框以不可见文字叠加，保留可搜索/可选中。
    public static func rasterizeCompress(doc: PDFDocument, dpi: CGFloat, jpegQuality: CGFloat,
                                         outputURL: URL, keepTextLayer: Bool = false,
                                         progress: ProgressHandler? = nil) throws {
        let count = doc.pageCount
        guard count > 0 else { throw PDFEngineError.emptyDocument }
        guard let firstPage = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        var firstBox = CGRect(origin: .zero, size: firstPage.gerbeeDisplaySize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &firstBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF")
        }
        var wrote = 0
        for i in 0..<count {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let disp = page.gerbeeDisplaySize
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                guard let cg = Rasterizer.render(page: page, dpi: dpi) else {
                    throw PDFEngineError.writeFailed("第 \(i + 1) 页渲染失败")
                }
                // 经过 JPEG 编解码，使 CGPDFContext 以 DCTDecode 流嵌入（大幅缩小体积）
                guard let srcJpeg = encodeJPEGData(cg, quality: jpegQuality),
                      let src = CGImageSourceCreateWithData(srcJpeg as CFData, nil),
                      let jpegCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    throw PDFEngineError.writeFailed("第 \(i + 1) 页 JPEG 编码失败")
                }
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                ctx.draw(jpegCG, in: box)
                if keepTextLayer {
                    overlayInvisibleText(from: page, pageBox: box, in: ctx)
                }
                ctx.endPDFPage()
                wrote += 1
            }
            progress?(Double(i + 1) / Double(count))
        }
        ctx.closePDF()
        guard wrote > 0 else { throw PDFEngineError.emptyDocument }
    }

    /// 保留文本层：按行把原页文字以不可见文本写入输出页（保留可搜索/可选中）。
    /// - 通过 PDFPage.selection 取逐行选区，并用 `page.transform(for:)` 把原始页面坐标变换到
    ///   输出页的显示坐标系（自动处理 /Rotate 旋转与 MediaBox 原点偏移），旋转页文字不再飞出画布；
    /// - 文字沿原页 +x 轴方向绘制（旋转页按页面旋转角旋转文字方向），字号取原始行高，
    ///   避免旋转页被横向压缩成大字号窄条；
    /// - 整行绘制，不劈裂 UTF-16 代理对，且每页仅几十条绘制指令，避免流膨胀。
    static func overlayInvisibleText(from page: PDFPage, pageBox: CGRect, in ctx: CGContext) {
        struct Row {
            let text: String
            let origin: CGPoint
            let angle: CGFloat
            let fontSize: CGFloat
            let width: CGFloat
        }
        var rows: [Row] = []
        let mediaBox = page.bounds(for: .mediaBox)
        let displayTransform = page.transform(for: .mediaBox)
        // 原页 +x 方向在显示坐标系中的方向角（0 → 0，/Rotate 90 → -90°，180 → 180°，270 → +90°）
        let angle = atan2(displayTransform.b, displayTransform.a)
        if let whole = page.selection(for: mediaBox) {
            for line in whole.selectionsByLine() {
                let text = line.string ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let raw = line.bounds(for: page)
                guard raw.width > 0.5, raw.height > 0.5 else { continue }
                let baseline = CGPoint(x: raw.minX, y: raw.minY + raw.height * 0.15).applying(displayTransform)
                rows.append(Row(text: text, origin: baseline, angle: angle,
                                fontSize: max(4, raw.height * 0.8), width: raw.width))
            }
        }
        // 兜底：选区不可用（例如纯图像页），不写文本层（avoid misaligned garbage）
        if rows.isEmpty { return }
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for row in rows {
            let font = NSFont.systemFont(ofSize: row.fontSize)
            let attr = NSAttributedString(string: row.text, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attr)
            let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            guard natural > 0 else { continue }
            ctx.saveGState()
            ctx.translateBy(x: row.origin.x, y: row.origin.y)
            if row.angle != 0 { ctx.rotate(by: row.angle) }
            ctx.scaleBy(x: row.width / natural, y: 1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    static func encodeJPEGData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: max(0.05, min(1.0, quality))] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 如果希望保留原文档文本层的同时压缩，可先用 PDFCompressKit 压缩为图像 PDF，
    /// 再由 PDFOCRKit.makeSearchablePDF 叠加 OCR 文本层。
    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 将位图按指定角度（度，顺时针为正）旋转，返回新位图（用于扫描件纠偏）。
    public static func rotateImage(_ image: CGImage, degrees: CGFloat) -> CGImage? {
        let radians = degrees * .pi / 180
        let w = image.width, h = image.height
        let swap = abs(abs(degrees.truncatingRemainder(dividingBy: 180)) - 90) < 1
        let outW = swap ? h : w, outH = swap ? w : h
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.translateBy(x: CGFloat(outW) / 2, y: CGFloat(outH) / 2)
        ctx.rotate(by: radians)
        ctx.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

}
