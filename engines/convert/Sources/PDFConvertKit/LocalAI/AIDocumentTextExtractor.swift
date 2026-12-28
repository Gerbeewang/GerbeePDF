// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - 文档文本抽取（文本层优先 + 扫描页自动 OCR）

public struct AIDocumentText: Sendable, Equatable {
    public var fullText: String
    public var pageCount: Int
    /// 每页文本（下标 = 页索引）
    public var pages: [String]
    /// 是否至少有一页使用了 OCR
    public var usedOCR: Bool
    /// 使用 OCR 的页索引
    public var ocrPages: [Int]
    /// 文本层为空 / OCR 也无法识别的页（API 模式下即待直传图片的扫描页）
    public var emptyPages: [Int]
    /// 是否跳过本地 OCR（例如 API 模式下直传扫描页图片）
    public var skippedOCR: Bool

    public init(fullText: String, pageCount: Int, pages: [String], usedOCR: Bool,
                ocrPages: [Int], emptyPages: [Int], skippedOCR: Bool = false) {
        self.fullText = fullText
        self.pageCount = pageCount
        self.pages = pages
        self.usedOCR = usedOCR
        self.ocrPages = ocrPages
        self.emptyPages = emptyPages
        self.skippedOCR = skippedOCR
    }

    public var characterCount: Int { fullText.count }
}

/// 抽取 PDF 文本用于喂给大模型：优先 PDF 文本层，扫描页（文本层为空）自动用 Apple Vision OCR。
/// 不需要像版面分析那样识别表格/标题，直接按页输出干净文本，速度快且不会丢页。
public enum AIDocumentTextExtractor {

    public enum ExtractError: LocalizedError {
        case emptyDocument
        case noText

        public var errorDescription: String? {
            switch self {
            case .emptyDocument: return "文档没有页面"
            case .noText: return "未能从文档中提取到任何文字（可能是纯图片扫描件且 OCR 未识别到内容）"
            }
        }
    }

    /// 判断是否应该用 OCR 兜底：文本层有效字符太少（少于阈值）。
    static func needsOCR(pageText: String) -> Bool {
        let compact = pageText.filter { !$0.isWhitespace }
        return compact.count < 12
    }

    /// 逐页提取文本；扫描页自动 OCR。`pageIndices` 为空表示全部页面。
    public static func extract(url: URL, password: String? = nil, pageIndices: [Int]? = nil,
                               allowOCR: Bool = true, ocrDPI: CGFloat = 200,
                               progress: (@Sendable (Double) -> Void)? = nil) throws -> AIDocumentText {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw ExtractError.emptyDocument }
        let indices = (pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        guard !indices.isEmpty else { throw ExtractError.emptyDocument }

        var pages: [Int: String] = [:]
        var ocrPages: [Int] = []
        var emptyPages: [Int] = []
        for (n, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let textLayer = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var text = textLayer
            if allowOCR && needsOCR(pageText: textLayer) {
                let ocrText = recognizePage(page: page, dpi: ocrDPI)
                if !ocrText.isEmpty {
                    // 文本层如果仍有少量内容，优先与 OCR 结果合并去重
                    if textLayer.isEmpty {
                        text = ocrText
                    } else if ocrText.count > textLayer.count {
                        text = ocrText + "\n" + textLayer
                    }
                    ocrPages.append(idx)
                }
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyPages.append(idx)
            } else {
                pages[idx] = text
            }
            progress?(Double(n + 1) / Double(indices.count))
        }
        progress?(1.0)

        let orderedIndices = indices.filter { pages[$0] != nil }
        // 契约：pages 下标 = 页索引。空页用 "" 占位，不能压缩，
        // 否则调用方按 pages[pageIndex] 取页会拿到错页。
        let pageList = (0..<total).map { pages[$0] ?? "" }
        let full = orderedIndices.map { idx -> String in
            let text = pages[idx] ?? ""
            return "【第 \(idx + 1) 页】\n\(text)"
        }.joined(separator: "\n\n")
        return AIDocumentText(fullText: full, pageCount: total, pages: pageList,
                              usedOCR: !ocrPages.isEmpty, ocrPages: ocrPages, emptyPages: emptyPages,
                              skippedOCR: !allowOCR && !emptyPages.isEmpty)
    }

    /// 将指定页渲染为 JPEG bytes，供在线视觉 API 直接看图（免本地 OCR）。
    public static func renderPageJPEG(url: URL, pageIndex: Int, password: String? = nil,
                                      dpi: CGFloat = 144, maxDimension: CGFloat = 1600,
                                      quality: CGFloat = 0.8) -> Data? {
        guard let doc = try? PDFDocumentService.open(url: url, password: password),
              let page = doc.page(at: pageIndex) else { return nil }
        return renderPageJPEG(page: page, dpi: dpi, maxDimension: maxDimension, quality: quality)
    }

    public static func renderPageJPEG(page: PDFPage, dpi: CGFloat = 144,
                                      maxDimension: CGFloat = 1600, quality: CGFloat = 0.8) -> Data? {
        let disp = page.gerbeeDisplaySize
        let maxSide = max(disp.width, disp.height)
        guard maxSide > 0 else { return nil }
        let rawPixels = maxSide * dpi / 72.0
        let effectiveDPI = rawPixels > maxDimension ? dpi * (maxDimension / rawPixels) : dpi
        guard let cg = Rasterizer.render(page: page, dpi: max(72, effectiveDPI)) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cg, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// 单页 OCR（Apple Vision，与 GerbeeTranslate OCRHelper 同类的系统框架方案，离线、无额外依赖）。
    public static func recognizePage(page: PDFPage, dpi: CGFloat = 200) -> String {
        guard let cg = Rasterizer.render(page: page, dpi: dpi) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([request])) != nil else { return "" }
        let observations = request.results ?? []
        // 按视觉位置排序（从上到下 / 从左到右），再合并同一视觉行
        var items: [(rect: CGRect, text: String, confidence: Double)] = []
        let disp = page.gerbeeDisplaySize
        for obs in observations {
            guard let cand = obs.topCandidates(1).first else { continue }
            let nb = obs.boundingBox
            let r = CGRect(x: nb.minX * disp.width, y: nb.minY * disp.height,
                           width: nb.width * disp.width, height: nb.height * disp.height)
            items.append((r, cand.string, Double(cand.confidence)))
        }
        if items.isEmpty { return "" }
        items.sort { $0.rect.midY > $1.rect.midY }
        var merged: [(CGRect, String, Double)] = []
        for item in items {
            if let last = merged.last,
               abs(last.0.midY - item.0.midY) < max(last.0.height, item.0.height) * 0.5,
               abs(last.0.height - item.0.height) < max(last.0.height, item.0.height) * 0.4 {
                let union = last.0.union(item.0)
                let leftRight = last.0.minX <= item.0.minX ? (last.1, item.1) : (item.1, last.1)
                merged[merged.count - 1] = (union, leftRight.0 + " " + leftRight.1, max(last.2, item.2))
            } else {
                merged.append((item.0, item.1, item.2))
            }
        }
        return merged.map { $0.1 }.joined(separator: "\n")
    }
}
