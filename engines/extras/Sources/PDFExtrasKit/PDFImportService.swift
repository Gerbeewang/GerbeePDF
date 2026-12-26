// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import AppKit
import CoreGraphics
import CoreText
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
        case rtf
        case text
        case markdown

        public var displayName: String {
            switch self {
            case .html: return "HTML 网页文件"
            case .word: return "Word 文档（.doc/.docx/.odt）"
            case .rtf: return "RTF 富文本"
            case .text: return "纯文本（.txt）"
            case .markdown: return "Markdown（.md）"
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

        public init(pageSize: CGSize = CGSize(width: 595.28, height: 841.89), landscape: Bool = false,
                    margin: CGFloat = 56, fontSize: CGFloat = 14, showPageNumbers: Bool = true) {
            self.pageSize = pageSize
            self.landscape = landscape
            self.margin = max(12, margin)
            self.fontSize = max(6, fontSize)
            self.showPageNumbers = showPageNumbers
        }
    }

    /// 支持导入的扩展名。
    public static let supportedExtensions: Set<String> = [
        "html", "htm", "xhtml", "doc", "docx", "odt", "rtf", "rtfd", "txt", "text", "md", "markdown",
    ]

    public static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// 按文件扩展名推断来源类型。
    public static func kind(for url: URL) -> SourceKind {
        switch url.pathExtension.lowercased() {
        case "html", "htm", "xhtml": return .html
        case "doc", "docx", "odt", "rtf", "rtfd": return .word
        case "md", "markdown": return .markdown
        default: return .text
        }
    }

    /// 把单个文档转为 PDF。
    public static func importToPDF(inputURL: URL, outputURL: URL, options: Options = Options(),
                                   progress: ProgressHandler? = nil) throws -> Int {
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw PDFEngineError.fileNotFound(inputURL.path)
        }
        let attributed = try loadAttributedString(from: inputURL, options: options)
        let pageCount = try paginateToPDF(attributed, outputURL: outputURL, options: options, progress: progress)
        return pageCount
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
            return MarkdownRenderer.render(raw, fontSize: options.fontSize)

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

        let margin = options.margin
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

// MARK: - Markdown 轻量渲染

/// 轻量 Markdown 渲染（标题、加粗、斜体、行内代码、列表、引用、分隔线、代码块）。
enum MarkdownRenderer {

    static func render(_ markdown: String, fontSize: CGFloat) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: .newlines)
        var inCodeBlock = false

        func appendParagraph(_ text: String, attributes: [NSAttributedString.Key: Any]) {
            let para = NSMutableParagraphStyle()
            para.lineSpacing = fontSize * 0.35
            para.paragraphSpacing = fontSize * 0.45
            let line = NSMutableAttributedString(attributedString: inline(text, base: attributes))
            // 每段末尾先补换行符再统一加 paragraphStyle，确保终止符 \n 完整继承段落间距
            line.append(NSAttributedString(string: "\n", attributes: attributes))
            line.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: line.length))
            output.append(line)
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock {
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 2
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: fontSize - 2, weight: .regular),
                    .foregroundColor: NSColor(white: 0.2, alpha: 1),
                    .backgroundColor: NSColor(white: 0.94, alpha: 1),
                    .paragraphStyle: para,
                ]
                output.append(NSAttributedString(string: rawLine + "\n", attributes: attrs))
                continue
            }
            if trimmed.isEmpty {
                output.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.5)]))
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                appendParagraph(String(repeating: "─", count: 48), attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize - 2),
                    .foregroundColor: NSColor.gray,
                ])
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
                continue
            }
            // 引用
            if trimmed.hasPrefix("> ") {
                let para = NSMutableParagraphStyle()
                para.headIndent = 16
                para.firstLineHeadIndent = 16
                para.lineSpacing = fontSize * 0.3
                para.paragraphSpacing = fontSize * 0.45
                let body = String(trimmed.dropFirst(2))
                let quoteAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize),
                    .foregroundColor: NSColor.darkGray,
                ]
                let line = NSMutableAttributedString(attributedString: inline(body, base: quoteAttrs))
                line.append(NSAttributedString(string: "\n", attributes: quoteAttrs))
                line.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: line.length))
                output.append(line)
                continue
            }
            // 无序 / 有序列表
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                let body = String(trimmed.dropFirst(2))
                appendParagraph("• " + body, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
                continue
            }
            if let dot = trimmed.firstIndex(of: "."), trimmed[..<dot].allSatisfy({ $0.isNumber }), trimmed.index(after: dot) < trimmed.endIndex, trimmed[trimmed.index(after: dot)] == " " {
                appendParagraph(trimmed, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
                continue
            }
            appendParagraph(trimmed, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
        }
        return output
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
