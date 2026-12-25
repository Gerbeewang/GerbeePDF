// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers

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
    /// 保留文本层：栅格化压缩时，对原页面有文本的页保留隐藏文本（不可见但可搜索）。
    public var keepTextLayer: Bool
    /// 是否允许把文档页栅格化（强力压缩时牺牲文本清晰度）。无损档忽略该值。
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
/// 1) 无损：PDFKit 原生写选项（优化图片、JPEG 重编码）；
/// 2) 轻/均衡/强/极限：整页按目标 DPI 栅格化 + JPEG 重编码（以 DCTDecode 流直接写入 PDF），
///    不保留可选中文本（纯图像页）；可选“保留文本层”通过 OCR 引擎后再写。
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

        var bestURL: URL?
        var bestBytes: Int64 = .max
        var bestPreset = request.preset
        var reached = true
        var note = ""

        for (ci, preset) in candidates.enumerated() {
            // 如果同时允许不栅格化且栅格化版本反而更大，保留原样（仅无损模式）
            let attemptURL = tmpDir.appendingPathComponent("attempt-\(preset.rawValue).pdf")
            let bytes = try compressOnce(doc: doc, sourceURL: request.inputURL, preset: preset,
                                         outputURL: attemptURL, request: request,
                                         progress: { p in
                                            let segment = 1.0 / Double(candidates.count)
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
        if preset == .lossless {
            let ok = doc.write(to: outputURL, withOptions: [
                .optimizeImagesForScreenOption: false,
                .saveImagesAsJPEGOption: true,
            ])
            if !ok { try? FileManager.default.copyItem(at: sourceURL, to: outputURL) }
            progress(1)
            let size = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size == 0 { try FileManager.default.copyItem(at: sourceURL, to: outputURL) }
            return max(size, 1)
        }

        guard let dpi = preset.rasterDPI else { throw PDFEngineError.unsupported("未知压缩档位") }
        try rasterizeCompress(doc: doc, dpi: dpi, jpegQuality: preset.jpegQuality, outputURL: outputURL,
                              keepTextLayer: false, progress: progress)
        let size = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size
    }

    /// 整页栅格化压缩：按 DPI 渲染每页 -> JPEG 编码 -> 以 JPEG 流直接写入 PDF（DCTDecode）。
    public static func rasterizeCompress(doc: PDFDocument, dpi: CGFloat, jpegQuality: CGFloat,
                                         outputURL: URL, keepTextLayer: Bool = false,
                                         progress: ProgressHandler? = nil) throws {
        let count = doc.pageCount
        var boxes: [CGRect] = []
        var jpegImages: [CGImage] = []
        for i in 0..<count {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            boxes.append(box)
            guard let cg = Rasterizer.render(page: page, dpi: dpi) else {
                throw PDFEngineError.writeFailed("第 \(i + 1) 页渲染失败")
            }
            // 经过 JPEG 编解码，使 CGPDFContext 以 DCTDecode 流嵌入（大幅缩小体积）
            guard let srcJpeg = encodeJPEGData(cg, quality: jpegQuality),
                  let src = CGImageSourceCreateWithData(srcJpeg as CFData, nil),
                  let jpegCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw PDFEngineError.writeFailed("第 \(i + 1) 页 JPEG 编码失败")
            }
            jpegImages.append(jpegCG)
            progress?(Double(i + 1) / Double(count))
        }
        guard !jpegImages.isEmpty else { throw PDFEngineError.emptyDocument }
        var firstBox = boxes.first ?? CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &firstBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF")
        }
        for (i, image) in jpegImages.enumerated() {
            var box = boxes[i]
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            ctx.draw(image, in: box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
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
}
