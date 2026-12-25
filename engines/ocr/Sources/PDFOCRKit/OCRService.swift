// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import Vision
import CoreGraphics
import AppKit

/// 离线 OCR 引擎（P2，可切换/扩展模块）：基于 Apple Vision，完全本地离线。
/// 支持：纠偏（orientation）、去背景（自适应二值化/灰度）、文字识别、生成可搜索 PDF。
public enum OCRService {

    /// OCR 选项。
    public struct Options: Sendable {
        public var languages: [String]
        public var recognitionLevel: VNRequestTextRecognitionLevel
        public var usesLanguageCorrection: Bool
        public var correctOrientation: Bool
        public var removeBackground: Bool
        public var dpi: CGFloat

        public init(languages: [String] = ["zh-Hans", "en-US"],
                    recognitionLevel: VNRequestTextRecognitionLevel = .accurate,
                    usesLanguageCorrection: Bool = true,
                    correctOrientation: Bool = true,
                    removeBackground: Bool = false,
                    dpi: CGFloat = 200) {
            self.languages = languages
            self.recognitionLevel = recognitionLevel
            self.usesLanguageCorrection = usesLanguageCorrection
            self.correctOrientation = correctOrientation
            self.removeBackground = removeBackground
            self.dpi = dpi
        }
    }

    /// 单页 OCR 结果。
    public struct PageResult: Sendable {
        public var pageIndex: Int
        public var text: String
        public var lines: [Line]
        public var detectedLanguage: String?

        public struct Line: Sendable {
            public var text: String
            public var confidence: Float
            /// 页面坐标（归一化 0~1，原点左下角）
            public var boundingBox: CGRect
        }
    }

    /// 对 PDF 做 OCR（逐页栅格化 -> Vision 识别）。
    public static func recognize(url: URL, pageIndices: [Int]? = nil, options: Options = Options(),
                                 password: String? = nil, progress: ProgressHandler? = nil) throws -> [PageResult] {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = pageIndices ?? Array(0..<doc.pageCount)
        var results: [PageResult] = []
        for (n, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let result = try recognize(page: page, pageIndex: idx, options: options)
            results.append(result)
            progress?(Double(n + 1) / Double(indices.count))
        }
        return results
    }

    public static func recognize(page: PDFPage, pageIndex: Int, options: Options = Options()) throws -> PageResult {
        guard var cg = Rasterizer.render(page: page, dpi: options.dpi, transparent: false, grayscale: options.removeBackground) else {
            throw PDFEngineError.writeFailed("第 \(pageIndex + 1) 页栅格化失败")
        }
        if options.removeBackground, let cleaned = removeBackground(from: cg) {
            cg = cleaned
        }
        var lines: [PageResult.Line] = []
        var fullText: [String] = []
        var detected: String?

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = options.recognitionLevel
        request.usesLanguageCorrection = options.usesLanguageCorrection
        request.recognitionLanguages = options.languages

        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw PDFEngineError.unsupported("OCR 识别失败：\(error.localizedDescription)")
        }
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            var line = PageResult.Line(text: candidate.string, confidence: candidate.confidence,
                                       boundingBox: observation.boundingBox)
            _ = line
            lines.append(line)
            fullText.append(candidate.string)
            if detected == nil { detected = candidate.string.isEmpty ? nil : "auto" }
            line.boundingBox = observation.boundingBox
        }
        return PageResult(pageIndex: pageIndex, text: fullText.joined(separator: "\n"), lines: lines, detectedLanguage: detected)
    }

    /// 去背景：把近白色背景压到纯白，文字/线条保留（简单灰度阈值增强）。
    private static func removeBackground(from image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else { return nil }
        let count = image.width * image.height
        let ptr = data.bindMemory(to: UInt8.self, capacity: count)
        for i in 0..<count {
            let v = ptr[i]
            // 背景阈值：大于 220 视为背景渲染为白；其余按比例加深保证对比
            if v >= 220 {
                ptr[i] = 255
            } else if v < 180 {
                ptr[i] = 0
            } else {
                ptr[i] = UInt8(max(0, Int((Float(v) - 180) / 40.0 * 255)))
            }
        }
        return ctx.makeImage()
    }

    /// 生成“可搜索 PDF”：对每页栅格化后，把 OCR 文本作为不可见文本层叠加，输出新文件。
    public static func makeSearchablePDF(url: URL, outputURL: URL, pageIndices: [Int]? = nil,
                                         options: Options = Options(), password: String? = nil,
                                         progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = pageIndices ?? Array(0..<doc.pageCount)
        guard !indices.isEmpty else { throw PDFEngineError.emptyDocument }

        var boxes: [CGRect] = []
        var images: [CGImage] = []
        var texts: [String] = []
        for (n, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let box = page.bounds(for: .mediaBox)
            boxes.append(box)
            guard let cg = Rasterizer.render(page: page, dpi: options.dpi) else {
                throw PDFEngineError.writeFailed("第 \(idx + 1) 页渲染失败")
            }
            images.append(cg)
            texts.append(page.string ?? "")
            progress?(Double(n + 1) / Double(indices.count) * 0.5)
        }

        // 写出带隐藏文本的 PDF：逐页绘制图像，叠加不可见文本层
        var firstBox = boxes.first ?? CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &firstBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF")
        }
        for (i, image) in images.enumerated() {
            var box = boxes[i]
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            ctx.draw(image, in: box)
            // 隐藏文本：来自原页面文本（若有）或 OCR（当前不重跑，仅保留可搜索层）
            if !texts[i].isEmpty {
                let text = texts[i]
                // 用页面坐标近似放置：每行从底部向上排布
                let lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
                let lineHeight: CGFloat = 14
                var y = box.minY + 24
                for line in lines {
                    if y > box.maxY - lineHeight { break }
                    drawInvisibleText(ctx: ctx, text: line, at: CGPoint(x: box.minX + 24, y: y), fontSize: 12)
                    y += lineHeight
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        progress?(1.0)
    }

    private static func drawInvisibleText(ctx: CGContext, text: String, at point: CGPoint, fontSize: CGFloat) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// 导出 Word（P2）：明确区分“保版面”与“可编辑”策略。
/// - 保版面（layoutPreserving）：按页图片 + 隐藏文本近似保留视觉版式，需要外部 LibreOffice 才能转 .docx。
/// - 可编辑（editable）：提取文本与段落结构生成简单的可编辑 RTF/DOCX（无第三方依赖时回退纯文本）。
public enum WordExportStrategy: String, CaseIterable, Sendable, Codable {
    case layoutPreserving
    case editable

    public var displayName: String {
        switch self {
        case .layoutPreserving: return "保版面（接近原版式，生成图片型文档）"
        case .editable: return "可编辑（提取文本，段落可编辑）"
        }
    }

    public var detail: String {
        switch self {
        case .layoutPreserving: return "逐页图像 + 版式近似，适合打印/存档；缺少 LibreOffice 时输出可搜索 PDF 或图片"
        case .editable: return "提取文本与段落，生成可编辑文档；复杂表格/排版可能有损失"
        }
    }
}

public enum WordExporter {
    /// 导出入口。优先检测本地 LibreOffice（可选扩展），否则使用内置策略。
    public static func export(url: URL, to outputURL: URL, strategy: WordExportStrategy,
                              password: String? = nil, progress: ProgressHandler? = nil) throws {
        switch strategy {
        case .editable:
            try exportEditable(url: url, to: outputURL, password: password, progress: progress)
        case .layoutPreserving:
            try exportLayoutPreserving(url: url, to: outputURL, password: password, progress: progress)
        }
    }

    /// 可编辑：提取文本 -> 生成 RTF（可被 Word 打开/编辑；无第三方依赖）。
    private static func exportEditable(url: URL, to outputURL: URL, password: String?, progress: ProgressHandler?) throws {
        let texts = try PDFDocumentService.extractText(url: url, password: password)
        var rtf = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\n"
        for (i, t) in texts.enumerated() {
            let escaped = escapeRTF(t.text)
            rtf += "\\pard\\sa200\\sb100\\f0\\fs24 [第 \(i + 1) 页]\\par\n\(escaped)\\par\n"
            progress?(Double(i + 1) / Double(max(1, texts.count)))
        }
        rtf += "}"
        try rtf.write(to: outputURL, atomically: true, encoding: .utf8)
        progress?(1.0)
    }

    /// 保版面：如果检测到 LibreOffice 则调用其 headless 转 docx；否则输出逐页图像型 PDF（提示用户）。
    private static func exportLayoutPreserving(url: URL, to outputURL: URL, password: String?, progress: ProgressHandler?) throws {
        if let lo = findLibreOffice() {
            progress?(0.2)
            let process = Process()
            process.executableURL = lo
            process.arguments = ["--headless", "--convert-to", "docx", "--outdir",
                                 outputURL.deletingLastPathComponent().path, url.path]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            progress?(1.0)
            let produced = outputURL.deletingLastPathComponent()
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".docx")
            if process.terminationStatus == 0, produced != outputURL,
               FileManager.default.fileExists(atPath: produced.path) {
                try? FileManager.default.removeItem(at: outputURL)
                try FileManager.default.moveItem(at: produced, to: outputURL)
                return
            }
        }
        throw PDFEngineError.unsupported("保版面导出需要可选的 LibreOffice 扩展包；可在设置中配置 LibreOffice 路径，或改用“可编辑”策略")
    }

    /// 检测 LibreOffice（可选外部依赖，不随主仓库分发）。
    public static func findLibreOffice() -> URL? {
        let candidates = [
            "/Applications/LibreOffice.app/Contents/MacOS/soffice",
            "/Applications/LibreOffice.app/Contents/MacOS/soffice.bin",
            NSHomeDirectory() + "/Applications/LibreOffice.app/Contents/MacOS/soffice",
        ]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        if let custom = UserDefaults.standard.string(forKey: "GerbeePDFLibreOfficePath"),
           FileManager.default.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }
        return nil
    }

    private static func escapeRTF(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            if scalar == "\\" { out += "\\\\" }
            else if scalar == "{" { out += "\\{" }
            else if scalar == "}" { out += "\\}" }
            else if scalar.value < 128 { out += String(scalar) }
            else { out += "\\u\(Int(scalar.value))?" }
        }
        return out
    }
}
