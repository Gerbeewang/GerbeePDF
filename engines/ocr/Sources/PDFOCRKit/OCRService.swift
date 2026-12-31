// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFConvertKit
import PDFKit
import Vision
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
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
        guard let cg = Rasterizer.render(page: page, dpi: options.dpi, transparent: false, grayscale: false) else {
            throw PDFEngineError.writeFailed("第 \(pageIndex + 1) 页栅格化失败")
        }
        let (result, _) = try recognize(cgImage: cg, pageIndex: pageIndex, options: options)
        return result
    }

    /// 核心识别：对已渲染好的位图执行 Vision 识别（含可选去背景与纠偏），
    /// 返回识别结果及“识别时实际使用的方向”（用于把图片/文本层同步摆正）。
    public static func recognize(cgImage input: CGImage, pageIndex: Int, options: Options = Options())
        throws -> (PageResult, CGImagePropertyOrientation) {
        var cg = input
        if options.removeBackground, let cleaned = removeBackground(from: cg) {
            cg = cleaned
        }
        var detected: String?
        // Vision 对无效语言码不报错、只返回空结果，必须在这里显式拦截（否则会静默产出零文本层）
        let languages = try validatedLanguages(options.languages, level: options.recognitionLevel)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = options.recognitionLevel
        request.usesLanguageCorrection = options.usesLanguageCorrection
        request.recognitionLanguages = languages

        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw PDFEngineError.unsupported("OCR 识别失败：\(error.localizedDescription)")
        }
        var observations = request.results ?? []
        var usedOrientation: CGImagePropertyOrientation = .up
        // 纠偏：当前方向“字符数过少或平均置信度过低”时尝试其它 3 个方向，
        // 取“字符数 × 平均置信度”最高者（倒置/侧向页面通常只能识别出少量低置信度噪点字符）
        if options.correctOrientation, needsOrientationRetry(observationsQuality(observations)) {
            var best = observations
            var bestScore = qualityScore(observationsQuality(observations))
            for orientation: CGImagePropertyOrientation in [.right, .down, .left] {
                let retry = VNRecognizeTextRequest()
                retry.recognitionLevel = options.recognitionLevel
                retry.usesLanguageCorrection = options.usesLanguageCorrection
                retry.recognitionLanguages = languages
                let h = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
                if (try? h.perform([retry])) != nil {
                    let score = qualityScore(observationsQuality(retry.results ?? []))
                    if score > bestScore {
                        bestScore = score
                        best = retry.results ?? []
                        usedOrientation = orientation
                    }
                }
            }
            observations = best
        }

        var lines: [PageResult.Line] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            lines.append(PageResult.Line(text: candidate.string, confidence: candidate.confidence,
                                         boundingBox: observation.boundingBox))
            if detected == nil, !candidate.string.isEmpty { detected = "auto" }
        }
        let fullText = lines.map { $0.text }.joined(separator: "\n")
        let result = PageResult(pageIndex: pageIndex, text: fullText, lines: lines, detectedLanguage: detected)
        return (result, usedOrientation)
    }

    /// 校验并规范化语言代码：不在当前识别级别支持列表内的一律抛错，而不是交给 Vision 静默返回空结果。
    static func validatedLanguages(_ languages: [String], level: VNRequestTextRecognitionLevel) throws -> [String] {
        guard !languages.isEmpty else { return languages }   // 空列表 = Vision 默认
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = level
        let supported = (try? probe.supportedRecognitionLanguages()) ?? []
        guard !supported.isEmpty else { return languages }
        var byLower: [String: String] = [:]
        for code in supported { byLower[code.lowercased()] = code }
        var out: [String] = []
        for lang in languages where !lang.isEmpty {
            guard let canonical = byLower[lang.lowercased()] else {
                throw PDFEngineError.unsupported(
                    "不支持的 OCR 语言代码：\(lang)（可用：\(supported.joined(separator: "、"))）")
            }
            if !out.contains(canonical) { out.append(canonical) }
        }
        return out
    }

    /// 识别质量：有效字符数与平均置信度。
    private static func observationsQuality(_ results: [VNRecognizedTextObservation]) -> (chars: Int, avgConfidence: Double) {
        var chars = 0
        var conf: Double = 0
        var n = 0
        for o in results {
            guard let c = o.topCandidates(1).first else { continue }
            chars += c.string.count
            conf += Double(c.confidence)
            n += 1
        }
        return (chars, n == 0 ? 0 : conf / Double(n))
    }

    /// 评分 = 字符数 × 平均置信度（置信度极低时按 0.05 计，仍以字符数为主）
    private static func qualityScore(_ q: (chars: Int, avgConfidence: Double)) -> Double {
        Double(q.chars) * max(q.avgConfidence, 0.05)
    }

    /// 触发纠偏重试的条件：有效字符不足 24 个，或平均置信度低于 0.4。
    private static func needsOrientationRetry(_ q: (chars: Int, avgConfidence: Double)) -> Bool {
        q.chars < 24 || q.avgConfidence < 0.4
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

    /// 生成“可搜索 PDF”：每页只栅格化一次，先执行 Vision OCR（不吞错），
    /// 再把位图编码为 JPEG（DCTDecode）嵌入输出页，避免原始位图导致体积暴涨；
    /// 若纠偏命中了其它方向，则同步把页面图像与隐藏文本层按同一方向摆正。
    /// - 逐页流式处理（单次循环内渲染-识别-绘制-释放），不把整本 PDF 的位图缓存在内存里。
    public static func makeSearchablePDF(url: URL, outputURL: URL, pageIndices: [Int]? = nil,
                                         options: Options = Options(), password: String? = nil,
                                         progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = (pageIndices ?? Array(0..<doc.pageCount)).filter { $0 >= 0 && $0 < doc.pageCount }
        guard !indices.isEmpty else { throw PDFEngineError.emptyDocument }
        guard let firstPage = doc.page(at: indices[0]) else { throw PDFEngineError.emptyDocument }
        // 先校验语言代码再创建输出文件：无效语言码直接抛错，不留下空壳 PDF
        _ = try validatedLanguages(options.languages, level: options.recognitionLevel)
        let firstSize = firstPage.gerbeeDisplaySize
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF")
        }
        var wrote = 0
        do {
            try writeSearchablePages(doc: doc, indices: indices, ctx: ctx, options: options,
                                     progress: progress, wrote: &wrote)
        } catch {
            // 识别/写入中途失败时删除未完成的输出文件，避免残留损坏或空壳 PDF
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        ctx.closePDF()
        guard wrote > 0 else { throw PDFEngineError.emptyDocument }
        progress?(1.0)
    }

    private static func writeSearchablePages(doc: PDFDocument, indices: [Int], ctx: CGContext,
                                             options: Options, progress: ProgressHandler?,
                                             wrote: inout Int) throws {

        for (n, idx) in indices.enumerated() {
            var pageError: Error?
            autoreleasepool {
                guard let page = doc.page(at: idx) else { return }
                do {
                    // 1) 栅格化：整页只渲染一次
                    guard let rawCG = Rasterizer.render(page: page, dpi: options.dpi) else {
                        throw PDFEngineError.writeFailed("第 \(idx + 1) 页渲染失败")
                    }
                    // 2) 真正执行 OCR 识别（错误向上抛出，不静默吞掉）
                    let (result, orientation) = try recognize(cgImage: rawCG, pageIndex: idx, options: options)
                    // 3) 纠偏命中其它方向时，把图像按同一方向摆正（与识别坐标系一致），页面框同步交换宽高
                    let placed = uprighted(rawCG, displaySize: page.gerbeeDisplaySize, orientation: orientation)
                    let uprightCG = placed.image
                    var box = placed.box
                    let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                    ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                      kCGPDFContextCropBox as String: boxData] as CFDictionary)
                    // 4) 位图按 JPEG(DCTDecode) 嵌入，避免原始 RGBA 体积暴涨
                    if let jpeg = jpegEmbeddable(uprightCG, quality: 0.85) {
                        ctx.draw(jpeg, in: box)
                    } else {
                        ctx.draw(uprightCG, in: box)
                    }
                    // 5) 按识别框写入不可见文字层
                    for line in result.lines where !line.text.isEmpty {
                        drawInvisibleLine(line, pageBox: box, in: ctx)
                    }
                    ctx.endPDFPage()
                    wrote += 1
                } catch {
                    pageError = error
                }
            }
            if let pageError { throw pageError }
            progress?(Double(n + 1) / Double(indices.count))
        }
    }

    /// 纠偏结果落地：把位图按识别时使用的方向摆正，并给出与摆正后图像宽高一致的页面框。
    /// 识别结果 boundingBox 的坐标系就是「摆正后的图像」，因此图像与隐藏文字层必须使用同一个框。
    static func uprighted(_ image: CGImage, displaySize: CGSize,
                          orientation: CGImagePropertyOrientation) -> (image: CGImage, box: CGRect) {
        let upright = rotate(image, to: orientation) ?? image
        let swapped = (orientation == .right || orientation == .left)
        let outSize = swapped ? CGSize(width: displaySize.height, height: displaySize.width) : displaySize
        return (upright, CGRect(origin: .zero, size: outSize))
    }

    /// 按 Vision orientation 语义把位图旋转/翻转成正立图像：
    /// `.right` → 顺时针 90°、`.left` → 逆时针 90°、`.down` → 180°（其余按水平翻转）。
    static func rotate(_ image: CGImage, to orientation: CGImagePropertyOrientation) -> CGImage? {
        guard orientation != .up else { return image }
        let w = image.width, h = image.height
        let swap = (orientation == .left || orientation == .right)
        let outW = swap ? h : w
        let outH = swap ? w : h
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let fw = CGFloat(outW), fh = CGFloat(outH)
        let iw = CGFloat(w), ih = CGFloat(h)
        switch orientation {
        case .right:   // EXIF 6：存储图顶行在显示右侧 → 顺时针转 90° 摆正（左上角 → 右上角）
            ctx.translateBy(x: 0, y: fh)
            ctx.rotate(by: -.pi / 2)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        case .left:    // EXIF 8：存储图顶行在显示左侧 → 逆时针转 90° 摆正（左上角 → 左下角）
            ctx.translateBy(x: fw, y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        case .down:
            ctx.translateBy(x: fw, y: fh)
            ctx.rotate(by: .pi)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        default:
            ctx.translateBy(x: fw, y: 0)
            ctx.scaleBy(x: -1, y: 1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        }
        return ctx.makeImage()
    }

    /// 把 CGImage 编码为 JPEG 后再解码回 CGImage，使 CGPDFContext 以 DCTDecode 流嵌入。
    private static func jpegEmbeddable(_ image: CGImage, quality: CGFloat) -> CGImage? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: max(0.05, min(1.0, quality))] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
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
        // 加密文档：先逐页复制到全新 PDFDocument 生成真正无密码的临时输入
        // （PDFKit 对已解锁文档直接 write 仍会带加密标记，LibreOffice 会转换失败）
        var inputURL = url
        if let password, !password.isEmpty {
            let status = DocumentEnhancement.encryptionStatus(url: url)
            if status.needsPassword || status.encrypted {
                let tmpInput = workDir.appendingPathComponent("input.pdf")
                try DocumentEnhancement.decrypt(url: url, password: password, outputURL: tmpInput)
                inputURL = tmpInput
            }
        }
        progress?(0.2)
        let profileDir = workDir.appendingPathComponent("lo-profile")
        try fm.createDirectory(at: profileDir, withIntermediateDirectories: true)
        let fcCacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GerbeePDF/fontconfig", isDirectory: true)
            ?? workDir.appendingPathComponent("fc-cache", isDirectory: true)
        try? fm.createDirectory(at: fcCacheDir, withIntermediateDirectories: true)
        let loFontsDir = lo.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/fonts")
        let userFontsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Fonts")
        let fcDirs = [
            "/System/Library/Fonts",
            "/System/Library/Fonts/Supplemental",
            "/Library/Fonts",
            userFontsDir.path,
            loFontsDir.path,
        ].filter { fm.fileExists(atPath: $0) }
         .map { "  <dir>\($0)</dir>" }
         .joined(separator: "\n")
        let fcFile = workDir.appendingPathComponent("fonts.conf")
        let fcXml = """
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        <fontconfig>
        \(fcDirs)
          <cachedir>\(fcCacheDir.path)</cachedir>
        </fontconfig>
        """
        try? fcXml.write(to: fcFile, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = lo
        var env = ProcessInfo.processInfo.environment
        if (env["LANG"] ?? "").lowercased().contains("utf") == false { env["LANG"] = "zh_CN.UTF-8" }
        if (env["LC_ALL"] ?? "").lowercased().contains("utf") == false { env["LC_ALL"] = "zh_CN.UTF-8" }
        env["FONTCONFIG_FILE"] = fcFile.path
        env["FONTCONFIG_PATH"] = workDir.path
        process.environment = env
        // PDF 默认由 LibreOffice Draw 打开，必须显式指定 writer_pdf_import 才能导出为 .docx
        process.arguments = [
            "-env:UserInstallation=\(profileDir.absoluteString)",
            "--headless",
            "--norestore",
            "--infilter=writer_pdf_import",
            "--convert-to", "docx",
            "--outdir", workDir.path,
            inputURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        progress?(0.8)
        // LibreOffice 按实际传入文件（inputURL）的主干名生成产物：加密输入被临时解密为 input.pdf 时，
        // 产物是 input.docx；若仍按原始 url 查找，除原文件恰好叫 input.pdf 外都会误报转换失败。
        let produced = WordExporter.producedDocxURL(workDir: workDir, inputURL: inputURL)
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

    /// LibreOffice 在 `--outdir` 中生成的 DOCX 路径：主干名跟随实际传入的文件（inputURL）。
    /// 加密输入会先被临时解密为 `input.pdf`，因此产物是 `input.docx`，不能按原始文件名推算。
    static func producedDocxURL(workDir: URL, inputURL: URL) -> URL {
        workDir.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + ".docx")
    }

    /// 检测 LibreOffice（可选外部依赖，不随主仓库分发）。
    public static func findLibreOffice() -> URL? {
        let candidates = [
            "/Applications/LibreOffice.app/Contents/MacOS/soffice",
            "/Applications/LibreOffice.app/Contents/MacOS/soffice.bin",
            NSHomeDirectory() + "/Applications/LibreOffice.app/Contents/MacOS/soffice",
            "/opt/homebrew/bin/soffice",
            "/usr/local/bin/soffice",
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
