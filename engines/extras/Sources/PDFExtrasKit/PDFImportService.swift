// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import PDFOCRKit
import PDFKit

/// 文档导入：把 HTML / Word / RTF / 纯文本 / Markdown 转为 PDF（纯系统框架，不依赖第三方引擎）。
///
/// 实现方式：
/// 1) NSAttributedString 读取富文本（HTML、RTF、Word/ODT 由系统文本系统解析）；
/// 2) CoreText 按页面框分页排版；
/// 3) 逐页绘制到 CGPDFContext，文字保持矢量可搜索。
public enum PDFImportService {

    public enum SourceKind: String, CaseIterable, Sendable {
        case html
        case word
        case presentation
        case spreadsheet
        case rtf
        case text
        case markdown
        case image

        public var displayName: String {
            switch self {
            case .html: return "HTML 网页文件"
            case .word: return "Word 文档（.doc/.docx/.odt）"
            case .presentation: return "PowerPoint 演示文稿（.ppt/.pptx）"
            case .spreadsheet: return "表格（.xls/.xlsx/.csv）"
            case .rtf: return "RTF 富文本"
            case .text: return "纯文本（.txt）"
            case .markdown: return "Markdown（.md）"
            case .image: return "图片（PNG/JPG/HEIC/WebP/TIFF/BMP/GIF/ICO/AVIF/SVG）"
            }
        }
    }

    public struct Options: Sendable {
        /// 输出纸张尺寸（pt），默认 A4
        public var pageSize: CGSize
        /// 是否横向
        public var landscape: Bool
        /// 页边距（pt）
        public var margin: CGFloat
        /// 正文字号（pt）
        public var fontSize: CGFloat
        /// 是否在页脚显示页码
        public var showPageNumbers: Bool
        /// 缩放比例（1.0 = 100%，文本排版按比例缩放字号与页边距）
        public var scale: CGFloat
        /// HTML 引擎：webkit 高保真（离线拦截）、text 快速 NSAttributedString 回退
        public var htmlEngine: HTMLEngine
        /// Word 高保真：检测到 LibreOffice 时调用 soffice --headless --convert-to pdf
        public var useLibreOffice: Bool
        /// 图片适配方式（图片转 PDF 时）
        public var imageFit: ImageFit

        public enum HTMLEngine: String, CaseIterable, Sendable {
            case webkit
            case text
            public var displayName: String { self == .webkit ? "WebKit 高保真（离线）" : "快速文本排版（回退）" }
        }
        public enum ImageFit: String, CaseIterable, Sendable {
            case contain
            case original
            case cover
            public var displayName: String {
                switch self {
                case .contain: return "适应纸张（contain）"
                case .original: return "原始尺寸"
                case .cover: return "铺满裁切（cover）"
                }
            }
        }

        public init(pageSize: CGSize = CGSize(width: 595.28, height: 841.89), landscape: Bool = false,
                    margin: CGFloat = 56, fontSize: CGFloat = 14, showPageNumbers: Bool = true,
                    scale: CGFloat = 1.0, htmlEngine: HTMLEngine = .webkit, useLibreOffice: Bool = false,
                    imageFit: ImageFit = .contain) {
            self.pageSize = pageSize
            self.landscape = landscape
            self.margin = max(12, margin)
            self.fontSize = max(6, fontSize)
            self.showPageNumbers = showPageNumbers
            self.scale = max(0.3, min(scale, 3.0))
            self.htmlEngine = htmlEngine
            self.useLibreOffice = useLibreOffice
            self.imageFit = imageFit
        }
    }

    /// 支持导入的扩展名。
    public static let supportedExtensions: Set<String> = [
        "html", "htm", "xhtml",
        "doc", "docx", "odt", "rtf", "rtfd",
        "ppt", "pptx", "xls", "xlsx", "csv",
        "txt", "text", "md", "markdown",
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp", "ico", "avif", "svg",
    ]

    public static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// 按文件扩展名推断来源类型。
    public static func kind(for url: URL) -> SourceKind {
        switch url.pathExtension.lowercased() {
        case "html", "htm", "xhtml": return .html
        case "doc", "docx", "odt", "rtf", "rtfd": return .word
        case "ppt", "pptx": return .presentation
        case "xls", "xlsx", "csv": return .spreadsheet
        case "md", "markdown": return .markdown
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp", "ico", "avif", "svg": return .image
        default: return .text
        }
    }

    /// 把单个文档转为 PDF（支持多页 TIFF、Word/PPT/Excel 优先 LibreOffice、CSV/RTF/MD/HTML/TXT 内置离线排版）。
    public static func importToPDF(inputURL: URL, outputURL: URL, options: Options = Options(),
                                   progress: ProgressHandler? = nil) throws -> Int {
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw PDFEngineError.fileNotFound(inputURL.path)
        }
        let ext = inputURL.pathExtension.lowercased()
        let k = kind(for: inputURL)
        // 图片 → PDF（支持多页 TIFF 逐帧流式写出、ICO 最大帧、GIF 首帧、SVG/HEIC/WebP/BMP/AVIF）
        if k == .image {
            if ImageSupport.isMultiPageTiff(inputURL) {
                let count = ImageSupport.pageCount(of: inputURL)
                guard count > 0 else {
                    throw PDFEngineError.cannotOpen("无法解码图片（可能格式不受当前系统支持或文件已损坏）：\(inputURL.lastPathComponent)")
                }
                try PDFPageBuilder.writeImagePDF(images: [inputURL], outputURL: outputURL)
                progress?(1.0)
                return count
            }
            guard let img = ImageSupport.orientedCGImage(from: inputURL) else {
                throw PDFEngineError.cannotOpen("无法解码图片（可能格式不受当前系统支持或文件已损坏）：\(inputURL.lastPathComponent)")
            }
            try imageToPDF(image: img, inputURL: inputURL, outputURL: outputURL, options: options)
            progress?(1.0)
            return 1
        }
        // HTML：WebKit 高保真（本地离线、拦截 http(s)）
        if k == .html && options.htmlEngine == .webkit, #available(macOS 14.0, *) {
            let out = outputURL
            let opts = options
            var failure: Error?
            var pageCount = 0
            try runBlockingMain {
                Task { @MainActor in
                    do {
                        let result = try await HTMLToPDFService.convert(htmlURL: inputURL, outputURL: out,
                                                                      options: .init(pageSize: opts.pageSize,
                                                                                     landscape: opts.landscape,
                                                                                     margin: opts.margin,
                                                                                     scale: opts.scale),
                                                                      progress: progress)
                        pageCount = result.pageCount
                        if result.blockedRequestCount > 0 {
                            // 被拦截外链不阻断转换；调用方可通过返回值/日志感知
                        }
                    } catch { failure = error }
                }
            }
            if let failure {
                if case HTMLToPDFService.HTMLError.notFound = failure { throw failure }
                if case HTMLToPDFService.HTMLError.timeout = failure { throw failure }
                // 加载/CSP 失败时优雅回退到文本排版路径（保持可用性）
                let attributed = try loadAttributedString(from: inputURL, options: options)
                return try paginateToPDF(attributed, outputURL: outputURL, options: options, progress: progress)
            }
            if pageCount > 0 { return pageCount }
            // 极端兜底：读回输出文件页数
            if let d = PDFDocument(url: outputURL), d.pageCount > 0 { return d.pageCount }
        }
        // Office 文档（.doc/.docx/.odt/.ppt/.pptx/.xls/.xlsx）：检测到 LibreOffice 时优先无损静默转换
        let isLibreOfficeCandidate = ["doc", "docx", "odt", "ppt", "pptx", "xls", "xlsx"].contains(ext)
        var libreOfficeAttempted = false
        if isLibreOfficeCandidate && options.useLibreOffice {
            if let lo = WordExporter.findLibreOffice() {
                libreOfficeAttempted = true
                try convertWithLibreOffice(inputURL: inputURL, outputURL: outputURL, libreOffice: lo, progress: progress)
                if let d = PDFDocument(url: outputURL), d.pageCount > 0 { return d.pageCount }
            }
        }
        // PPT/Excel 无法走 macOS NSAttributedString 原生排版：区分未安装 LibreOffice 与转换空文档
        if ["ppt", "pptx", "xls", "xlsx"].contains(ext) {
            if libreOfficeAttempted {
                throw PDFEngineError.writeFailed("LibreOffice 转换 \(inputURL.lastPathComponent) 失败（未生成有效 PDF 页面），请确认文件未损坏且未加密。")
            }
            throw PDFEngineError.unsupported(
                "转换 .\(ext) 文档需要本机安装免费开源的 LibreOffice（https://www.libreoffice.org）。安装后直接拖入即可自动转 PDF。"
            )
        }
        let attributed = try loadAttributedString(from: inputURL, options: options)
        let pageCount = try paginateToPDF(attributed, outputURL: outputURL, options: options, progress: progress)
        return pageCount
    }

    /// 图片 → PDF：按 Options.imageFit 决定适配方式（contain / original / cover）。
    private static func imageToPDF(image: CGImage, inputURL: URL, outputURL: URL, options: Options) throws {
        let imgW = CGFloat(image.width), imgH = CGFloat(image.height)
        let pageW = options.landscape ? options.pageSize.height : options.pageSize.width
        let pageH = options.landscape ? options.pageSize.width : options.pageSize.height
        switch options.imageFit {
        case .original:
            // 原始尺寸（1px = 1pt），页面尺寸 = 图片尺寸
            guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: CGSize(width: imgW, height: imgH)) else {
                throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
            }
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: imgW, height: imgH))
            ctx.endPDFPage()
            ctx.closePDF()
        case .contain, .cover:
            let margin = options.margin * options.scale
            var box2 = CGRect(x: 0, y: 0, width: pageW, height: pageH)
            guard let fileCtx = CGContext(outputURL as CFURL, mediaBox: &box2, nil) else {
                throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
            }
            fileCtx.beginPDFPage(nil)
            fileCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); fileCtx.fill(box2)
            let content = CGRect(x: margin, y: margin, width: max(1, pageW - margin * 2), height: max(1, pageH - margin * 2))
            if options.imageFit == .contain {
                let sc = min(content.width / imgW, content.height / imgH)
                let w = imgW * sc, h = imgH * sc
                fileCtx.draw(image, in: CGRect(x: content.midX - w / 2, y: content.midY - h / 2, width: w, height: h))
            } else {
                let sc = max(content.width / imgW, content.height / imgH)
                let w = imgW * sc, h = imgH * sc
                fileCtx.saveGState()
                fileCtx.clip(to: content)
                fileCtx.draw(image, in: CGRect(x: content.midX - w / 2, y: content.midY - h / 2, width: w, height: h))
                fileCtx.restoreGState()
            }
            fileCtx.endPDFPage()
            fileCtx.closePDF()
        }
        _ = inputURL
    }

    /// 在同步上下文阻塞等待 MainActor 任务完成（保持 RunLoop 泵动，供 CLI 同步调用）。
    private static func runBlockingMain(_ body: @escaping @MainActor () -> Void) throws {
        let sem = DispatchSemaphore(value: 0)
        var taskDone = false
        Task { @MainActor in
            body()
            taskDone = true
            sem.signal()
        }
        while sem.wait(timeout: .now() + 0.02) == .timedOut {
            if Thread.isMainThread {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            } else {
                // 非主线程：让出时间片等待 MainActor 执行
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        _ = taskDone
    }

    /// LibreOffice 高保真 Office → PDF（使用独立 UserInstallation 配置目录，避免与已打开的 LibreOffice 冲突，且不阻塞管道）。
    private static func convertWithLibreOffice(inputURL: URL, outputURL: URL, libreOffice: URL,
                                               progress: ProgressHandler?) throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("gerbee-import-lo-\(UUID().uuidString)")
        let profileDir = workDir.appendingPathComponent("lo-profile")
        try fm.createDirectory(at: profileDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        let process = Process()
        process.executableURL = libreOffice
        process.arguments = [
            "-env:UserInstallation=\(profileDir.absoluteString)",
            "--headless",
            "--norestore",
            "--convert-to", "pdf",
            "--outdir", workDir.path,
            inputURL.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        progress?(0.8)
        let expected = workDir.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + ".pdf")
        let produced: URL?
        if fm.fileExists(atPath: expected.path) {
            produced = expected
        } else {
            produced = (try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil))?
                .first { $0.pathExtension.lowercased() == "pdf" }
        }
        guard process.terminationStatus == 0, let pdfURL = produced else {
            throw PDFEngineError.writeFailed("LibreOffice 转换失败（退出码 \(process.terminationStatus)）")
        }
        if fm.fileExists(atPath: outputURL.path) { try? fm.removeItem(at: outputURL) }
        try fm.moveItem(at: pdfURL, to: outputURL)
    }

    // MARK: - 读取文档

    private static func loadAttributedString(from url: URL, options: Options) throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "txt", "text":
            let encoding = detectEncoding(of: url)
            guard let raw = try? String(contentsOf: url, encoding: encoding) else {
                throw PDFEngineError.cannotOpen(url.lastPathComponent)
            }
            return plainAttributed(raw, options: options)

        case "md", "markdown":
            let encoding = detectEncoding(of: url)
            guard let raw = try? String(contentsOf: url, encoding: encoding) else {
                throw PDFEngineError.cannotOpen(url.lastPathComponent)
            }
            return MarkdownRenderer.render(raw, fontSize: options.fontSize, baseDir: url.deletingLastPathComponent())

        case "htm", "html", "xhtml":
            let data = (try? Data(contentsOf: url)) ?? Data()
            return try parseRichText(data: data, documentType: .html, fallbackPlain: url, options: options)

        case "rtf":
            return try parseRichText(data: Data(contentsOf: url), documentType: .rtf, fallbackPlain: url, options: options)

        case "rtfd":
            var attrs: NSDictionary?
            guard let a = try? NSAttributedString(url: url, options: [:], documentAttributes: &attrs) else {
                throw PDFEngineError.cannotOpen(url.lastPathComponent)
            }
            return a

        case "docx":
            return try parseRichText(data: Data(contentsOf: url), documentType: .officeOpenXML, fallbackPlain: url, options: options)

        case "doc":
            return try parseRichText(data: Data(contentsOf: url), documentType: .docFormat, fallbackPlain: url, options: options)

        case "odt":
            return try parseRichText(data: Data(contentsOf: url), documentType: .openDocument, fallbackPlain: url, options: options)

        case "csv":
            let encoding = detectEncoding(of: url)
            guard var raw = try? String(contentsOf: url, encoding: encoding) else {
                throw PDFEngineError.cannotOpen(url.lastPathComponent)
            }
            if raw.unicodeScalars.first == "\u{FEFF}" {
                raw = String(raw.unicodeScalars.dropFirst())
            }
            let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { parseCSVLine(String($0)).joined(separator: "  |  ") }
                .joined(separator: "\n")
            return plainAttributed(lines.isEmpty ? " " : lines, options: options)

        default:
            // 兜底尝试按普通文本读取
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
                throw PDFEngineError.unsupported("不支持的导入格式：\(url.lastPathComponent)")
            }
            return plainAttributed(raw, options: options)
        }
    }

    private static func parseRichText(data: Data, documentType: NSAttributedString.DocumentType,
                                      fallbackPlain url: URL, options: Options) throws -> NSAttributedString {
        var attrs: NSDictionary?
        do {
            var opt: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: documentType]
            if documentType == .html {
                opt[.characterEncoding] = String.Encoding.utf8.rawValue
            }
            let a = try NSAttributedString(data: data, options: opt, documentAttributes: &attrs)
            guard a.length > 0 else { throw PDFEngineError.emptyDocument }
            return a
        } catch {
            // 解析失败：若内容看起来是纯文本则兜底为纯文本，否则报错
            if let text = String(data: data, encoding: .utf8), !text.contains("\0") {
                return plainAttributed(text, options: options)
            }
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
    }

    private static func plainAttributed(_ text: String, options: Options) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = options.fontSize * 0.35
        style.paragraphSpacing = options.fontSize * 0.5
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: options.fontSize),
            .foregroundColor: NSColor.black,
            .paragraphStyle: style,
        ])
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        current.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    current.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == "," {
                    result.append(current)
                    current = ""
                } else {
                    current.append(ch)
                }
            }
            i += 1
        }
        result.append(current)
        return result
    }

    private static func detectEncoding(of url: URL) -> String.Encoding {
        let data = (try? Data(contentsOf: url)) ?? Data()
        if String(data: data, encoding: .utf8) != nil { return .utf8 }
        if String(data: data, encoding: .utf16) != nil { return .utf16 }
        // GB18030 兼容中文旧文件
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if String(data: data, encoding: gb) != nil { return gb }
        return .utf8
    }

    // MARK: - 分页输出 PDF

    private static func paginateToPDF(_ attributed: NSAttributedString, outputURL: URL, options: Options,
                                      progress: ProgressHandler?) throws -> Int {
        let pageW = options.landscape ? options.pageSize.height : options.pageSize.width
        let pageH = options.landscape ? options.pageSize.width : options.pageSize.height
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }

        let margin = options.margin * options.scale
        let footerHeight: CGFloat = options.showPageNumbers ? 20 : 0
        let contentRect = CGRect(x: margin, y: margin + footerHeight,
                                 width: max(40, pageW - margin * 2),
                                 height: max(40, pageH - margin * 2 - footerHeight))
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let totalLength = attributed.length
        let path = CGPath(rect: contentRect, transform: nil)

        var start = 0
        var pageNumber = 1
        let maxPages = 5000
        guard totalLength > 0 else { throw PDFEngineError.emptyDocument }

        // 页脚页码字体
        let footerFont = NSFont.systemFont(ofSize: 9)

        while start < totalLength && pageNumber <= maxPages {
            var frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
            var visible = CTFrameGetVisibleStringRange(frame)
            if visible.length == 0 {
                // 页面放不下任何字符（例如单字超大）：按 UTF-16 安全取一个完整字符并前进，避免死循环或劈裂代理对
                let ns = attributed.string as NSString
                let charRange = ns.rangeOfComposedCharacterSequence(at: start)
                let oneChar = ns.substring(with: charRange)
                let attr = NSAttributedString(string: oneChar, attributes: [
                    .font: NSFont.systemFont(ofSize: min(options.fontSize, 8)),
                    .foregroundColor: NSColor.black,
                ])
                frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attr as CFAttributedString),
                                                 CFRange(location: 0, length: 0), path, nil)
                visible = CFRange(location: start, length: max(1, charRange.length))
                ctx.beginPDFPage(nil)
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(box)
                CTFrameDraw(frame, ctx)
                ctx.endPDFPage()
                start += visible.length
                pageNumber += 1
                progress?(min(1.0, Double(start) / Double(totalLength)))
                continue
            }
            ctx.beginPDFPage(nil)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            CTFrameDraw(frame, ctx)
            if options.showPageNumbers {
                let label = NSAttributedString(string: "\(pageNumber)", attributes: [
                    .font: footerFont,
                    .foregroundColor: NSColor.gray,
                ])
                let line = CTLineCreateWithAttributedString(label)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                ctx.textPosition = CGPoint(x: pageW / 2 - bounds.width / 2, y: margin / 2 + 4)
                CTLineDraw(line, ctx)
            }
            ctx.endPDFPage()
            start += visible.length
            pageNumber += 1
            progress?(min(1.0, Double(start) / Double(totalLength)))
        }
        ctx.closePDF()
        let produced = pageNumber - 1
        guard produced > 0 else { throw PDFEngineError.emptyDocument }
        progress?(1.0)
        return produced
    }
}

// MARK: - Markdown 渲染（标题 / 段落 / 表格 / 围栏代码块 / 嵌套列表 / 引用 / 行内标记 / 图片）

/// Markdown 轻量渲染器：输出 NSAttributedString 供 CoreText 分页写 PDF。
public enum MarkdownRenderer {

    static func render(_ markdown: String, fontSize: CGFloat, baseDir: URL? = nil) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: .newlines)
        var i = 0
        var listDepth = 0

        func appendParagraph(_ text: String, attributes: [NSAttributedString.Key: Any], indent: CGFloat = 0, spacing: CGFloat? = nil) {
            let para = NSMutableParagraphStyle()
            para.lineSpacing = fontSize * 0.35
            para.paragraphSpacing = spacing ?? fontSize * 0.45
            para.headIndent = indent
            para.firstLineHeadIndent = indent
            let line = NSMutableAttributedString(attributedString: inline(text, base: attributes))
            line.append(NSAttributedString(string: "\n", attributes: attributes))
            line.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: line.length))
            output.append(line)
        }

        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            // 围栏代码块（```lang ... ```）
            if trimmed.hasPrefix("```") {
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { i += 1; break }
                    codeLines.append(l)
                    i += 1
                }
                let codeText = codeLines.joined(separator: "\n")
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 2
                para.paragraphSpacing = fontSize * 0.5
                para.headIndent = 10; para.firstLineHeadIndent = 10
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: fontSize - 2, weight: .regular),
                    .foregroundColor: NSColor(white: 0.12, alpha: 1),
                    .backgroundColor: NSColor(white: 0.94, alpha: 1),
                    .paragraphStyle: para,
                ]
                let block = NSMutableAttributedString()
                for (idx, line) in codeText.components(separatedBy: "\n").enumerated() {
                    block.append(NSAttributedString(string: line + (idx < codeText.components(separatedBy: "\n").count - 1 ? "\n" : ""), attributes: attrs))
                }
                block.append(NSAttributedString(string: "\n", attributes: attrs))
                block.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: block.length))
                output.append(block)
                output.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.4)]))
                continue
            }
            // 表格（| ... | 表头 + 分隔行 |---|---|）
            if trimmed.contains("|") && i + 1 < lines.count,
               isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let header = parseTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if !t.contains("|") || t.isEmpty { break }
                    rows.append(parseTableRow(t))
                    i += 1
                }
                appendTable(header: header, rows: rows, fontSize: fontSize, to: output)
                output.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.4)]))
                continue
            }
            if trimmed.isEmpty {
                output.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.5)]))
                i += 1
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                appendParagraph(String(repeating: "─", count: 48), attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize - 2),
                    .foregroundColor: NSColor.gray,
                ])
                i += 1
                continue
            }
            // 标题
            var level = 0
            for ch in trimmed { if ch == "#" { level += 1 } else { break } }
            if level > 0 && level <= 6 && trimmed.dropFirst(level).hasPrefix(" ") {
                let text = String(trimmed.dropFirst(level + 1))
                let sizes: [CGFloat] = [2.0, 1.6, 1.35, 1.2, 1.1, 1.05]
                let font = NSFont.boldSystemFont(ofSize: fontSize * sizes[min(level - 1, 5)])
                appendParagraph(text, attributes: [.font: font, .foregroundColor: NSColor.black])
                i += 1
                continue
            }
            // 引用块（可多行）
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("> ") { quoteLines.append(String(t.dropFirst(2))) }
                    else if t == ">" { quoteLines.append("") }
                    else { break }
                    i += 1
                }
                let para = NSMutableParagraphStyle()
                para.headIndent = 16
                para.firstLineHeadIndent = 16
                para.lineSpacing = fontSize * 0.3
                para.paragraphSpacing = fontSize * 0.45
                let body = quoteLines.joined(separator: "\n")
                let quoteAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize),
                    .foregroundColor: NSColor.darkGray,
                ]
                let block = NSMutableAttributedString()
                for (idx, ql) in quoteLines.enumerated() {
                    let line = NSMutableAttributedString(attributedString: inline(ql, base: quoteAttrs))
                    line.append(NSAttributedString(string: idx < quoteLines.count - 1 ? "\n" : "\n", attributes: quoteAttrs))
                    block.append(line)
                }
                _ = body
                block.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: block.length))
                output.append(block)
                continue
            }
            // 列表（支持缩进嵌套与有序/无序）
            if let (indentLevel, marker, body) = parseListItem(rawLine) {
                listDepth = max(0, indentLevel)
                let indent = CGFloat(listDepth) * 18 + 8
                let prefix: String
                if marker == "-" || marker == "*" || marker == "+" { prefix = "• " }
                else { prefix = marker + " " }
                appendParagraph(prefix + body, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black], indent: indent, spacing: fontSize * 0.2)
                i += 1
                continue
            }
            // 图片语法 ![alt](path)：本地图片按 baseDir 解析并嵌入 NSTextAttachment，远程/缺失时退化为占位文本
            if let range = trimmed.range(of: "^!\\[[^\\]]*\\]\\(([^)]+)\\)$", options: .regularExpression) {
                let match = String(trimmed[range])
                if let open = match.firstIndex(of: "("), let close = match.lastIndex(of: ")") {
                    let path = String(match[match.index(after: open)..<close])
                    appendMarkdownImage(path, baseDir: baseDir, fontSize: fontSize, to: output, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
                }
                i += 1
                continue
            }
            appendParagraph(trimmed, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
            i += 1
        }
        _ = listDepth
        return output
    }

    private static func appendMarkdownImage(_ path: String, baseDir: URL?, fontSize: CGFloat,
                                            to output: NSMutableAttributedString,
                                            attributes: [NSAttributedString.Key: Any]) {
        let decoded = path.removingPercentEncoding ?? path
        let candidate: URL?
        if decoded.hasPrefix("http://") || decoded.hasPrefix("https://") || decoded.hasPrefix("data:") {
            candidate = nil
        } else if decoded.hasPrefix("/") {
            candidate = URL(fileURLWithPath: decoded)
        } else if let base = baseDir {
            candidate = base.appendingPathComponent(decoded)
        } else {
            candidate = nil
        }
        if let url = candidate, FileManager.default.fileExists(atPath: url.path),
           let image = NSImage(contentsOf: url), image.size.width > 0 {
            let maxW: CGFloat = 460
            let scale = min(1, maxW / max(1, image.size.width))
            let w = image.size.width * scale, h = image.size.height * scale
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -fontSize * 0.25, width: w, height: h)
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = fontSize * 0.4
            let block = NSMutableAttributedString(attachment: attachment)
            block.addAttributes(attributes, range: NSRange(location: 0, length: block.length))
            block.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: block.length))
            output.append(block)
            output.append(NSAttributedString(string: "\n", attributes: attributes))
        } else {
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = fontSize * 0.4
            let placeholder = NSMutableAttributedString(string: "🖼 图片：\(decoded)\n", attributes: [
                .font: NSFont.systemFont(ofSize: fontSize - 1), .foregroundColor: NSColor.gray, .paragraphStyle: para])
            output.append(placeholder)
        }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let chars = line.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "|", with: "")
        return !chars.isEmpty && chars.allSatisfy { $0 == "-" }
    }

    private static func parseTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseListItem(_ raw: String) -> (indentLevel: Int, marker: String, body: String)? {
        // 计算缩进层级（每 2 空格 1 层）
        var spaces = 0
        for ch in raw { if ch == " " { spaces += 1 } else if ch == "\t" { spaces += 2 } else { break } }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let level = spaces / 2
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return (level, String(trimmed.prefix(1)), String(trimmed.dropFirst(2)))
        }
        // 有序列表：1. / 1)
        if let dot = trimmed.firstIndex(where: { $0 == "." || $0 == ")" }) {
            let head = trimmed[..<dot]
            if !head.isEmpty, head.allSatisfy({ $0.isNumber }),
               trimmed.index(after: dot) < trimmed.endIndex, trimmed[trimmed.index(after: dot)] == " " {
                return (level, String(head) + ".", String(trimmed[trimmed.index(after: dot)...].dropFirst()))
            }
        }
        return nil
    }

    private static func appendTable(header: [String], rows: [[String]], fontSize: CGFloat, to output: NSMutableAttributedString) {
        let colCount = max(header.count, rows.map { $0.count }.max() ?? 0)
        guard colCount > 0 else { return }
        // 生成 Markdown 风格的对齐表格文本（保留竖线分隔），在不支持真表格的文本上下文中清晰可读
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        para.paragraphSpacing = fontSize * 0.2
        let mono = NSFont.monospacedSystemFont(ofSize: fontSize - 2, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: fontSize - 2, weight: .semibold)
        // 等宽显示的中文宽度按 2 字符近似补齐
        func pad(_ s: String, width: Int) -> String {
            let w = s.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) }
            return s + String(repeating: " ", count: max(0, width - w))
        }
        let widths = (0..<colCount).map { c in
            var maxW = (c < header.count ? displayWidth(header[c]) : 0)
            for r in rows where c < r.count { maxW = max(maxW, displayWidth(r[c])) }
            return max(maxW, 3)
        }
        func displayWidth(_ s: String) -> Int { s.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) } }
        var rowsText: [NSAttributedString] = []
        // 表头
        var headerLine = ""
        for c in 0..<colCount {
            headerLine += " " + pad(c < header.count ? header[c] : "", width: widths[c]) + " "
            if c < colCount - 1 { headerLine += "|" }
        }
        let hAttr = NSMutableAttributedString(string: headerLine + "\n", attributes: [.font: bold, .foregroundColor: NSColor.black])
        rowsText.append(hAttr)
        var sepLine = ""
        for c in 0..<colCount {
            sepLine += String(repeating: "-", count: widths[c] + 2)
            if c < colCount - 1 { sepLine += "+" }
        }
        rowsText.append(NSAttributedString(string: sepLine + "\n", attributes: [.font: mono, .foregroundColor: NSColor.gray]))
        for r in rows {
            var line = ""
            for c in 0..<colCount {
                line += " " + pad(c < r.count ? r[c] : "", width: widths[c]) + " "
                if c < colCount - 1 { line += "|" }
            }
            rowsText.append(NSAttributedString(string: line + "\n", attributes: [.font: mono, .foregroundColor: NSColor.black]))
        }
        for r in rowsText {
            let m = NSMutableAttributedString(attributedString: r)
            m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
            output.append(m)
        }
    }

    /// 处理行内标记：`code`、**bold**、*italic*
    private static func inline(_ text: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ns = text as NSString
        let pattern = #"`([^`]+)`|\*\*([^*]+)\*\*|\*([^*]+)\*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return NSAttributedString(string: text, attributes: base)
        }
        var cursor = 0
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            if m.range.location > cursor {
                result.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), attributes: base))
            }
            if m.range(at: 1).location != NSNotFound {
                var attrs = base
                let codeSize = max(6, ((base[.font] as? NSFont)?.pointSize ?? 14) - 1)
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
                attrs[.backgroundColor] = NSColor(white: 0.93, alpha: 1)
                result.append(NSAttributedString(string: ns.substring(with: m.range(at: 1)), attributes: attrs))
            } else if m.range(at: 2).location != NSNotFound {
                var attrs = base
                let size = (base[.font] as? NSFont)?.pointSize ?? 14
                attrs[.font] = NSFont.boldSystemFont(ofSize: size)
                result.append(NSAttributedString(string: ns.substring(with: m.range(at: 2)), attributes: attrs))
            } else if m.range(at: 3).location != NSNotFound {
                var attrs = base
                let size = (base[.font] as? NSFont)?.pointSize ?? 14
                let italic = NSFontManager.shared.convert(NSFont.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
                attrs[.font] = italic
                result.append(NSAttributedString(string: ns.substring(with: m.range(at: 3)), attributes: attrs))
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: base))
        }
        return result
    }
}
