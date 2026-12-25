// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import Vision
import CoreGraphics
import CoreText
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
        var observations = request.results ?? []
        // 纠偏：若当前方向几乎没识别出内容，尝试其它 3 个方向（90°/180°/270°）并取识别字符最多的方向
        if options.correctOrientation, recognizedCharacterCount(observations) < 4 {
            var best = observations
            var bestCount = recognizedCharacterCount(observations)
            for orientation: CGImagePropertyOrientation in [.right, .down, .left] {
                let retry = VNRecognizeTextRequest()
                retry.recognitionLevel = options.recognitionLevel
                retry.usesLanguageCorrection = options.usesLanguageCorrection
                retry.recognitionLanguages = options.languages
                let h = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
                if (try? h.perform([retry])) != nil {
                    let count = recognizedCharacterCount(retry.results ?? [])
                    if count > bestCount {
                        bestCount = count
                        best = retry.results ?? []
                    }
                }
            }
            observations = best
        }

        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            lines.append(PageResult.Line(text: candidate.string, confidence: candidate.confidence,
                                         boundingBox: observation.boundingBox))
            if detected == nil, !candidate.string.isEmpty { detected = "auto" }
        }
        let fullText = lines.map { $0.text }.joined(separator: "\n")
        return PageResult(pageIndex: pageIndex, text: fullText, lines: lines, detectedLanguage: detected)
    }

    private static func recognizedCharacterCount(_ results: [VNRecognizedTextObservation]) -> Int {
        results.reduce(0) { $0 + ($1.topCandidates(1).first?.string.count ?? 0) }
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

    /// 生成“可搜索 PDF”：逐页栅格化后真正调用 Vision OCR，把识别结果作为不可见文本层
    /// 按识别框位置精确叠加，输出新文件。
    /// - 逐页流式处理（单次循环内渲染-识别-绘制-释放），不把整本 PDF 的位图缓存在内存里。
    public static func makeSearchablePDF(url: URL, outputURL: URL, pageIndices: [Int]? = nil,
                                         options: Options = Options(), password: String? = nil,
                                         progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = (pageIndices ?? Array(0..<doc.pageCount)).filter { $0 >= 0 && $0 < doc.pageCount }
        guard !indices.isEmpty else { throw PDFEngineError.emptyDocument }
        guard let firstPage = doc.page(at: indices[0]) else { throw PDFEngineError.emptyDocument }
        let firstSize = firstPage.gerbeeDisplaySize
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF")
        }

        for (n, idx) in indices.enumerated() {
            autoreleasepool {
                guard let page = doc.page(at: idx) else { return }
                let disp = page.gerbeeDisplaySize
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                // 1) 栅格化页面
                let image = Rasterizer.render(page: page, dpi: options.dpi)
                if let image {
                    ctx.draw(image, in: box)
                }
                // 2) 真正执行 OCR 识别
                if let result = try? recognize(page: page, pageIndex: idx, options: options) {
                    for line in result.lines where !line.text.isEmpty {
                        drawInvisibleLine(line, pageBox: box, in: ctx)
                    }
                }
                ctx.endPDFPage()
            }
            progress?(Double(n + 1) / Double(indices.count))
        }
        ctx.closePDF()
        progress?(1.0)
    }

    /// 把一条 OCR 识别结果按归一化边界框映射到页面坐标后以不可见文本模式绘制。
    private static func drawInvisibleLine(_ line: PageResult.Line, pageBox: CGRect, in ctx: CGContext) {
        let nb = line.boundingBox
        let rect = CGRect(x: pageBox.minX + nb.minX * pageBox.width,
                          y: pageBox.minY + nb.minY * pageBox.height,
                          width: max(1, nb.width * pageBox.width),
                          height: max(1, nb.height * pageBox.height))
        let fontSize = max(4, rect.height * 0.82)
        let font = NSFont.systemFont(ofSize: fontSize)
        let attr = NSAttributedString(string: line.text, attributes: [.font: font])
        let ctLine = CTLineCreateWithAttributedString(attr)
        let naturalWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        guard naturalWidth > 0 else { return }
        // 水平缩放让不可见文字宽度贴合识别框，搜索高亮框才能对得上
        let scaleX = rect.width / naturalWidth
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        ctx.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.18)
        ctx.scaleBy(x: scaleX, y: 1)
        ctx.textPosition = .zero
        CTLineDraw(ctLine, ctx)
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

    /// 保版面：如果检测到 LibreOffice 则调用其 headless 转 docx；否则报错提示。
    /// 先用独立临时目录作为 --outdir，确认转换成功且产出 .docx 后再移动到目标路径；
    /// 不再用 `produced != outputURL` 判断（默认同名导出时两者相等，会误报未安装 LibreOffice）。
    private static func exportLayoutPreserving(url: URL, to outputURL: URL, password: String?, progress: ProgressHandler?) throws {
        guard let lo = findLibreOffice() else {
            throw PDFEngineError.unsupported("保版面导出需要可选的 LibreOffice 扩展包；可在设置中配置 LibreOffice 路径，或改用“可编辑”策略")
        }
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("gerbee-word-\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        // 加密文档：先解密文本版/临时副本再交给 LibreOffice
        var inputURL = url
        if let password, !password.isEmpty {
            if let doc = PDFDocument(url: url), doc.isLocked {
                // 尝试解锁后写到临时副本（PDFKit 写回会丢书签，但 Word 转换不依赖书签）
                if doc.unlock(withPassword: password) {
                    let tmpInput = workDir.appendingPathComponent("input.pdf")
                    if doc.write(to: tmpInput) { inputURL = tmpInput }
                }
            }
        }
        progress?(0.2)
        let process = Process()
        process.executableURL = lo
        process.arguments = ["--headless", "--convert-to", "docx", "--outdir", workDir.path, inputURL.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        progress?(0.8)
        let produced = workDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".docx")
        guard process.terminationStatus == 0, fm.fileExists(atPath: produced.path) else {
            throw PDFEngineError.writeFailed("LibreOffice 转换失败（退出码 \(process.terminationStatus)）")
        }
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        try fm.moveItem(at: produced, to: outputURL)
        progress?(1.0)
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
