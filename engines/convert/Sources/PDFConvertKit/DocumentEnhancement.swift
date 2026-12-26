// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import CoreText
import AppKit

/// 批注颜色选择（面向 UI 的简单枚举）。
public enum AnnotationColor: String, CaseIterable, Sendable, Codable {
    case yellow, green, blue, pink, purple, orange

    public var nsColor: NSColor {
        switch self {
        case .yellow: return NSColor(red: 1.0, green: 0.92, blue: 0.23, alpha: 1)
        case .green: return NSColor(red: 0.45, green: 0.85, blue: 0.45, alpha: 1)
        case .blue: return NSColor(red: 0.35, green: 0.65, blue: 1.0, alpha: 1)
        case .pink: return NSColor(red: 1.0, green: 0.55, blue: 0.75, alpha: 1)
        case .purple: return NSColor(red: 0.7, green: 0.5, blue: 1.0, alpha: 1)
        case .orange: return NSColor(red: 1.0, green: 0.65, blue: 0.2, alpha: 1)
        }
    }

    public var displayName: String {
        switch self {
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .pink: return "粉色"
        case .purple: return "紫色"
        case .orange: return "橙色"
        }
    }
}

/// 轻量批注服务（P1）：高亮 / 便签 / 自由文本 / 自由涂鸦 的创建与读取。
public enum AnnotationService {

    /// 在指定页添加高亮（矩形区域，页面坐标 pt）。
    /// PDFKit 的 `quadrilateralPoints` 坐标是相对 `ann.bounds.origin` 的局部坐标，
    /// 写出 `/QuadPoints` 时 PDFKit 会自动加上 bounds.origin；传页面绝对坐标会导致双倍偏移。
    @discardableResult
    public static func addHighlight(page: PDFPage, rect: CGRect, color: AnnotationColor = .yellow,
                                    note: String? = nil) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
        ann.color = color.nsColor.withAlphaComponent(0.45)
        ann.quadrilateralPoints = [
            NSValue(point: CGPoint(x: 0, y: rect.height)),
            NSValue(point: CGPoint(x: rect.width, y: rect.height)),
            NSValue(point: CGPoint(x: 0, y: 0)),
            NSValue(point: CGPoint(x: rect.width, y: 0)),
        ]
        if let note, !note.isEmpty { ann.contents = note }
        page.addAnnotation(ann)
        return ann
    }

    /// 在指定页添加便签（Text 注释，小图标）。
    @discardableResult
    public static func addStickyNote(page: PDFPage, at point: CGPoint, text: String,
                                     color: AnnotationColor = .yellow) -> PDFAnnotation {
        let size = CGSize(width: 28, height: 28)
        let rect = CGRect(x: point.x, y: point.y, width: size.width, height: size.height)
        let ann = PDFAnnotation(bounds: rect, forType: .text, withProperties: nil)
        ann.contents = text
        ann.color = color.nsColor
        ann.iconType = .note
        page.addAnnotation(ann)
        return ann
    }

    /// 在指定页添加自由文本（直接显示文字）。
    @discardableResult
    public static func addFreeText(page: PDFPage, rect: CGRect, text: String, fontSize: CGFloat = 14,
                                   color: NSColor = .black) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
        ann.contents = text
        ann.font = NSFont.systemFont(ofSize: fontSize)
        ann.fontColor = color
        ann.color = .clear
        page.addAnnotation(ann)
        return ann
    }

    /// 枚举页面上所有批注。
    public static func annotations(on page: PDFPage) -> [PDFAnnotation] {
        page.annotations
    }

    /// 删除指定页上的某条批注。
    public static func remove(_ annotation: PDFAnnotation, from page: PDFPage) {
        page.removeAnnotation(annotation)
    }

    /// 清除某页所有批注。
    public static func clearAll(on page: PDFPage) {
        for a in page.annotations { page.removeAnnotation(a) }
    }
}

/// 水印选项。
public struct WatermarkOptions: Sendable {
    public enum Layout: String, CaseIterable, Sendable {
        case center       // 页面中心单条大号斜向
        case tiled        // 平铺
        case topLeft, topRight, bottomLeft, bottomRight
    }
    public var text: String
    public var fontSize: CGFloat
    public var color: NSColor
    public var opacity: CGFloat
    public var rotationDegrees: CGFloat
    public var layout: Layout

    public init(text: String, fontSize: CGFloat = 60, color: NSColor = .systemRed,
                opacity: CGFloat = 0.25, rotationDegrees: CGFloat = -35, layout: Layout = .center) {
        self.text = text
        self.fontSize = fontSize
        self.color = color
        self.opacity = opacity
        self.rotationDegrees = rotationDegrees
        self.layout = layout
    }
}

/// 页眉页脚选项。
public struct HeaderFooterOptions: Sendable {
    public enum Position: String, CaseIterable, Sendable {
        case left, center, right
    }
    public var headerLeft: String
    public var headerCenter: String
    public var headerRight: String
    public var footerLeft: String
    public var footerCenter: String
    public var footerRight: String
    public var fontSize: CGFloat
    public var color: NSColor
    /// 支持占位符：{page} 当前页（1-based），{pages} 总页数，{title} 文档标题，{date} 日期。
    public init(headerLeft: String = "", headerCenter: String = "", headerRight: String = "",
                footerLeft: String = "", footerCenter: String = "", footerRight: String = "",
                fontSize: CGFloat = 10, color: NSColor = .darkGray) {
        self.headerLeft = headerLeft
        self.headerCenter = headerCenter
        self.headerRight = headerRight
        self.footerLeft = footerLeft
        self.footerCenter = footerCenter
        self.footerRight = footerRight
        self.fontSize = fontSize
        self.color = color
    }
}

/// 书签条目（可序列化，供 UI 编辑）。
public struct BookmarkItem: Sendable, Equatable, Identifiable, Codable {
    public var id: UUID
    public var title: String
    public var pageIndex: Int
    public var children: [BookmarkItem]

    public init(id: UUID = UUID(), title: String, pageIndex: Int, children: [BookmarkItem] = []) {
        self.id = id
        self.title = title
        self.pageIndex = pageIndex
        self.children = children
    }
}

/// 文档清理/加密/元数据/涂黑/表单签章/水印页眉页脚服务（P1）。
public enum DocumentEnhancement {

    // MARK: - 文本绘制辅助（写入页面内容流，不可被阅读器直接删除）

    /// 在页面内容流中以指定中心点绘制一行文字（可旋转）。
    private static func drawCenteredText(_ text: String, font: NSFont, color: NSColor,
                                         center: CGPoint, rotationDegrees: CGFloat, context ctx: CGContext) {
        guard !text.isEmpty else { return }
        let attr = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
        ctx.saveGState()
        ctx.setTextDrawingMode(.fill)
        ctx.translateBy(x: center.x, y: center.y)
        if abs(rotationDegrees) > 0.01 {
            ctx.rotate(by: rotationDegrees * .pi / 180)
        }
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// 以基线位置绘制一行文字，用于页眉页脚。
    private static func drawText(_ text: String, font: NSFont, color: NSColor,
                                 baselineOrigin: CGPoint, context ctx: CGContext) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attr = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        ctx.setTextDrawingMode(.fill)
        ctx.textPosition = baselineOrigin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return CGFloat(width)
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    // MARK: - 水印

    /// 给全部页面（或指定页）添加水印，并写出新文件。
    /// 水印通过 CoreGraphics 直接写入页面内容流（矢量、不可被阅读器一键删除），
    /// 居中/平铺布局按 `rotationDegrees` 真正旋转；旋转页与非零 MediaBox 原点按显示尺寸绘制。
    public static func addWatermark(url: URL, options: WatermarkOptions, pageIndices: [Int]? = nil,
                                    outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let targets: Set<Int>
        if let pageIndices {
            let valid = pageIndices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            targets = Set(valid)
        } else {
            targets = Set(0..<total)
        }
        guard !options.text.isEmpty else { throw PDFEngineError.invalidSelection("水印文字不能为空") }

        let font = NSFont.boldSystemFont(ofSize: options.fontSize)
        // 透明度仅由 ctx.setAlpha 统一控制，避免 color.withAlphaComponent + ctx.setAlpha 双重叠加（opacity²）
        let color = options.color.withAlphaComponent(1.0)
        let alpha = max(0, min(1, options.opacity))

        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstSize = first.gerbeeDisplaySize
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for idx in 0..<total {
            guard let page = doc.page(at: idx) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if targets.contains(idx) {
                ctx.saveGState()
                ctx.setAlpha(alpha)
                drawWatermark(in: box, text: options.text, font: font, color: color,
                              options: options, context: ctx)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func drawWatermark(in box: CGRect, text: String, font: NSFont, color: NSColor,
                                      options: WatermarkOptions, context ctx: CGContext) {
        let textWidth = textWidth(text, font: font)
        let textHeight = (text as NSString).size(withAttributes: [.font: font]).height
        switch options.layout {
        case .center:
            drawCenteredText(text, font: font, color: color,
                             center: CGPoint(x: box.midX, y: box.midY),
                             rotationDegrees: options.rotationDegrees, context: ctx)
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let margin: CGFloat = 24
            let center: CGPoint
            switch options.layout {
            case .topLeft:
                center = CGPoint(x: box.minX + margin + textWidth / 2, y: box.maxY - margin - textHeight / 2)
            case .topRight:
                center = CGPoint(x: box.maxX - margin - textWidth / 2, y: box.maxY - margin - textHeight / 2)
            case .bottomLeft:
                center = CGPoint(x: box.minX + margin + textWidth / 2, y: box.minY + margin + textHeight / 2)
            default:
                center = CGPoint(x: box.maxX - margin - textWidth / 2, y: box.minY + margin + textHeight / 2)
            }
            drawCenteredText(text, font: font, color: color, center: center,
                             rotationDegrees: 0, context: ctx)
        case .tiled:
            let stepX = textWidth * 1.8 + 40
            let stepY = textHeight * 4.0 + 40
            var y = box.minY
            while y < box.maxY + stepY {
                var x = box.minX
                while x < box.maxX + stepX {
                    let center = CGPoint(x: x + textWidth / 2, y: y + textHeight / 2)
                    drawCenteredText(text, font: font, color: color, center: center,
                                     rotationDegrees: options.rotationDegrees, context: ctx)
                    x += stepX
                }
                y += stepY
            }
        }
    }

    // MARK: 页眉页脚

    public static func addHeaderFooter(url: URL, options: HeaderFooterOptions, pageIndices: [Int]? = nil,
                                       outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        let targets: Set<Int>
        if let pageIndices {
            let valid = pageIndices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            targets = Set(valid)
        } else {
            targets = Set(0..<total)
        }
        let font = NSFont.systemFont(ofSize: options.fontSize)
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        var defaultBox = CGRect(origin: .zero, size: first.gerbeeDisplaySize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for idx in 0..<total {
            guard let page = doc.page(at: idx) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if targets.contains(idx) {
                let fallback = fallbackValue(index: idx)
                let replacements = ["{page}": "\(idx + 1)", "{pages}": "\(total)", "{title}": title, "{date}": fallback]
                func resolve(_ s: String) -> String {
                    var r = s
                    for (k, v) in replacements { r = r.replacingOccurrences(of: k, with: v) }
                    return r
                }
                let topBaseline = box.maxY - options.fontSize - 8
                let bottomBaseline: CGFloat = 8
                let fields: [(String, HeaderFooterOptions.Position, Bool)] = [
                    (resolve(options.headerLeft), .left, true),
                    (resolve(options.headerCenter), .center, true),
                    (resolve(options.headerRight), .right, true),
                    (resolve(options.footerLeft), .left, false),
                    (resolve(options.footerCenter), .center, false),
                    (resolve(options.footerRight), .right, false),
                ]
                ctx.saveGState()
                ctx.setAlpha(1)
                for (text, pos, isHeader) in fields where !text.isEmpty {
                    let w = textWidth(text, font: font)
                    let x: CGFloat
                    switch pos {
                    case .left: x = box.minX + 24
                    case .center: x = box.midX - w / 2
                    case .right: x = box.maxX - 24 - w
                    }
                    _ = drawText(text, font: font, color: options.color,
                                 baselineOrigin: CGPoint(x: x, y: isHeader ? topBaseline : bottomBaseline),
                                 context: ctx)
                }
                ctx.restoreGState()
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func fallbackValue(index: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    // MARK: 书签

    /// 读取书签树。
    public static func readBookmarks(from doc: PDFDocument) -> [BookmarkItem] {
        func collect(_ outline: PDFOutline?) -> [BookmarkItem] {
            guard let outline else { return [] }
            var items: [BookmarkItem] = []
            for i in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: i) else { continue }
                let pageIndex: Int
                if let dest = child.destination, let page = dest.page {
                    pageIndex = doc.index(for: page)
                } else {
                    pageIndex = 0
                }
                items.append(BookmarkItem(title: child.label ?? "未命名", pageIndex: max(0, pageIndex),
                                          children: collect(child)))
            }
            return items
        }
        guard let root = doc.outlineRoot else { return [] }
        return collect(root)
    }

    /// 将书签树写入文档并持久化。
    /// PDFKit 写 PDF 会丢失 outline，故这里使用 CoreGraphics `CGPDFContextSetOutline` 重新生成 PDF；
    /// 注意：重绘会丢失注释/表单，因此调用方需在无注释文档上使用，或接受批注丢失。
    public static func writeBookmarks(_ bookmarks: [BookmarkItem], to url: URL, outputURL: URL,
                                      password: String? = nil) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw PDFEngineError.fileNotFound(url.path) }
        try PDFOutlineWriter.rewriteWithOutline(source: url, bookmarks: bookmarks, output: outputURL, password: password)
    }

    /// 把书签写入一个新的 PDF 文件（通过 CGPDFContextSetOutline 生成书签大纲）。
    /// 保留页面内容与旋转角度（重建时按显示尺寸绘制并把 /Rotate 烘焙进内容），不保留注释。
    public enum PDFOutlineWriter {
        public static func rewriteWithOutline(source: URL, bookmarks: [BookmarkItem], output: URL,
                                              password: String? = nil) throws {
            guard let cg = CGPDFDocument(source as CFURL) else {
                throw PDFEngineError.cannotOpen(source.lastPathComponent)
            }
            if cg.isEncrypted && !cg.isUnlocked {
                guard let password, !password.isEmpty else { throw PDFEngineError.passwordRequired }
                guard cg.unlockWithPassword(password) else { throw PDFEngineError.wrongPassword }
            }
            let pageCount = cg.numberOfPages
            guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
            guard let firstPage = cg.page(at: 1) else { throw PDFEngineError.emptyDocument }

            var box = CGRect(origin: .zero, size: CGPDFPageRenderer.displaySize(of: firstPage))
            guard let ctx = CGContext(output as CFURL, mediaBox: &box, nil) else {
                throw PDFEngineError.writeFailed(output.lastPathComponent)
            }

            func dict(for item: BookmarkItem) -> [CFString: Any] {
                let pageNum = max(1, min(pageCount, item.pageIndex + 1))
                var d: [CFString: Any] = [
                    kCGPDFOutlineTitle: item.title,
                    kCGPDFOutlineDestination: pageNum,
                ]
                if !item.children.isEmpty {
                    d[kCGPDFOutlineChildren] = item.children.map { dict(for: $0) }
                }
                return d
            }
            let outline: [CFString: Any] = [kCGPDFOutlineChildren: bookmarks.map { dict(for: $0) }]
            if !bookmarks.isEmpty {
                CGPDFContextSetOutline(ctx, outline as CFDictionary)
            }
            for i in 1...pageCount {
                guard let page = cg.page(at: i) else { continue }
                let disp = CGPDFPageRenderer.displaySize(of: page)
                var pb = CGRect(origin: .zero, size: disp)
                let pageData = NSData(bytes: &pb, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: pageData,
                                  kCGPDFContextCropBox as String: pageData] as CFDictionary)
                CGPDFPageRenderer.drawPage(page, in: CGRect(origin: .zero, size: disp), context: ctx)
                ctx.endPDFPage()
            }
            ctx.closePDF()
        }
    }

    // MARK: 加密 / 解密

    /// 加密 PDF（设置用户密码与权限）。
    public static func encrypt(url: URL, userPassword: String, ownerPassword: String?,
                               outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let owner = (ownerPassword?.isEmpty == false) ? ownerPassword! : userPassword
        guard doc.write(to: outputURL, withOptions: [
            .userPasswordOption: userPassword,
            .ownerPasswordOption: owner,
        ]) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
    }

    /// 解密 PDF（需要提供打开密码），写出无密码文件。
    /// 注意：PDFKit 直接 write 会保留加密标记，这里逐页复制到全新文档后再写出，确保不加密。
    public static func decrypt(url: URL, password: String, outputURL: URL) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let fresh = PDFDocument()
        for i in 0..<doc.pageCount {
            if let p = doc.page(at: i)?.copy() as? PDFPage {
                fresh.insert(p, at: fresh.pageCount)
            }
        }
        guard fresh.write(to: outputURL) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
    }

    /// 检测加密状态。
    public static func encryptionStatus(url: URL) -> (encrypted: Bool, needsPassword: Bool) {
        guard let doc = PDFDocument(url: url) else { return (false, false) }
        return (doc.isEncrypted, doc.isLocked)
    }

    // MARK: 元数据清理

    /// 清空文档元数据（标题/作者/主题/关键词/创建器/生成器/时间等）。
    public static func clearMetadata(url: URL, outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        doc.documentAttributes = [:]
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    // MARK: 真涂黑（Redaction）

    /// 对一页的多个矩形区域做“真涂黑”：把页面区域栅格化并覆盖黑块，
    /// 然后重新生成该页为图像 PDF，确保底层文本/图像信息不再可提取。
    /// - Parameters:
    ///   - pageIndices: 要涂黑的页（0-based）
    ///   - rectsByPage: 每页的涂黑矩形（页面显示坐标 pt，原点在左下角）
    public static func redact(url: URL, rectsByPage: [Int: [CGRect]], outputURL: URL,
                              password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let count = doc.pageCount
        guard count > 0 else { throw PDFEngineError.emptyDocument }
        let redactedSet = Set(rectsByPage.keys)
        // 对含涂黑的页栅格化，其他页保持矢量
        let outDoc = PDFDocument()
        for i in 0..<count {
            guard let page = doc.page(at: i) else { continue }
            if redactedSet.contains(i) {
                let rects = rectsByPage[i] ?? []
                let newPage = try rasterizeRedactedPage(page: page, rects: rects)
                outDoc.insert(newPage, at: outDoc.pageCount)
            } else if let copied = page.copy() as? PDFPage {
                outDoc.insert(copied, at: outDoc.pageCount)
            }
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    private static func rasterizeRedactedPage(page: PDFPage, rects: [CGRect]) throws -> PDFPage {
        // 使用显示尺寸（已考虑 /Rotate），画布与输出页面框一致，不裁切。
        let size = page.gerbeeDisplaySize
        let scale: CGFloat = 2.0
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFEngineError.writeFailed("涂黑页栅格化失败")
        }
        ctx.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        page.draw(with: .mediaBox, to: ctx)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for r in rects {
            ctx.fill(r)
        }
        guard let img = ctx.makeImage() else { throw PDFEngineError.writeFailed("涂黑页生成失败") }
        let data = NSMutableData()
        var pageBox = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let out = CGContext(consumer: consumer, mediaBox: &pageBox, nil) else {
            throw PDFEngineError.writeFailed("涂黑页写出失败")
        }
        out.beginPDFPage(nil)
        out.draw(img, in: pageBox)
        out.endPDFPage()
        out.closePDF()
        guard let d = PDFDocument(data: data as Data), let p = d.page(at: 0) else {
            throw PDFEngineError.writeFailed("涂黑页构造失败")
        }
        return (p.copy() as? PDFPage) ?? p
    }

    // MARK: 表单与本地签章

    /// 表单字段描述。
    public struct FormField: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var fieldType: String
        public var value: String?
        public var pageIndex: Int
        /// 该 Widget 是否有真实字段名（无字段名的匿名 Widget 仅展示，不可按名填充）。
        public var hasFieldName: Bool

        public init(id: String, name: String, fieldType: String, value: String?, pageIndex: Int,
                    hasFieldName: Bool = true) {
            self.id = id
            self.name = name
            self.fieldType = fieldType
            self.value = value
            self.pageIndex = pageIndex
            self.hasFieldName = hasFieldName
        }
    }

    /// 枚举文档中的表单字段。
    public static func formFields(in doc: PDFDocument) -> [FormField] {
        var result: [FormField] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.type == "Widget" {
                let realName = a.fieldName
                let name = realName ?? a.widgetStringValue ?? "field-\(result.count)"
                let value: String?
                if a.widgetFieldType == .button {
                    value = a.buttonWidgetState == .onState ? a.buttonWidgetStateString : nil
                } else {
                    value = a.widgetStringValue
                }
                result.append(FormField(id: "\(i)-\(result.count)", name: name,
                                        fieldType: a.widgetFieldType.rawValue,
                                        value: value, pageIndex: i,
                                        hasFieldName: realName != nil))
            }
        }
        return result
    }

    /// 填充文本型表单字段（按字段名）。
    /// - 单选按钮组（同名字段多个 Widget）按选项值（buttonWidgetStateString）区分选中；
    /// - 无真实字段名的匿名 Widget 跳过。
    public static func fillForm(url: URL, values: [String: String], outputURL: URL,
                                password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        // 先收集所有按钮组（按字段名分组）
        var buttonGroups: [String: [PDFAnnotation]] = [:]
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.type == "Widget" {
                if a.widgetFieldType == .button, let name = a.fieldName {
                    buttonGroups[name, default: []].append(a)
                }
            }
        }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.type == "Widget" {
                guard let name = a.fieldName, let v = values[name] else { continue }
                if a.widgetFieldType == .button {
                    if let group = buttonGroups[name], group.count > 1 {
                        // 单选按钮组：按选项值匹配
                        let matched = (a.buttonWidgetStateString.caseInsensitiveCompare(v) == .orderedSame)
                        a.buttonWidgetState = matched ? .onState : .offState
                    } else {
                        let on = (v == "1" || v.lowercased() == "true" || v.lowercased() == "on")
                        a.buttonWidgetState = on ? .onState : .offState
                    }
                } else {
                    a.widgetStringValue = v
                }
            }
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    /// 在指定页盖一个本地签章图片（PNG/JPG），直接合成进页面内容流（保留透明通道），
    /// 所有阅读器 100% 一致显示，而不是依赖 PDFKit 不支持的 /AP 私有写法。
    public static func stampImage(url: URL, imageURL: URL, pageIndex: Int, rect: CGRect,
                                  outputURL: URL, password: String? = nil) throws {
        guard let image = NSImage(contentsOf: imageURL) else {
            throw PDFEngineError.cannotOpen(imageURL.lastPathComponent)
        }
        try overlayImage(on: url, image: image, pageIndex: pageIndex, rect: rect,
                         outputURL: outputURL, password: password)
    }

    /// 手写签名：将绘制好的签名图片（PNG）叠加到页面指定位置；与文本/表单不同，它是可见的墨迹。
    public static func addSignature(url: URL, signatureImage: NSImage, pageIndex: Int, rect: CGRect,
                                    outputURL: URL, password: String? = nil) throws {
        try overlayImage(on: url, image: signatureImage, pageIndex: pageIndex, rect: rect,
                         outputURL: outputURL, password: password)
    }

    /// 把签章/签名图片合成到目标页（CoreGraphics 重绘，保留旋转页方向与透明通道）。
    private static func overlayImage(on url: URL, image: NSImage, pageIndex: Int, rect: CGRect,
                                     outputURL: URL, password: String?) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard pageIndex >= 0, pageIndex < total else { throw PDFEngineError.invalidPageIndex(pageIndex) }
        guard rect.width > 0, rect.height > 0 else {
            throw PDFEngineError.invalidSelection("签章区域宽高必须大于 0")
        }
        guard let cgImage = cgImage(from: image) else {
            throw PDFEngineError.cannotOpen("签章图片无法解码")
        }
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        var defaultBox = CGRect(origin: .zero, size: first.gerbeeDisplaySize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if i == pageIndex {
                ctx.saveGState()
                ctx.draw(cgImage, in: rect)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// 把 NSImage 转成合适的 CGImage（优先取位图表示，保留 alpha）。
    private static func cgImage(from image: NSImage) -> CGImage? {
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let cg = rep.cgImage {
            return cg
        }
        return nil
    }

    // MARK: 元素体积分析

    /// 元素体积项。
    public struct ElementSize: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var kind: String
        public var bytes: Int64
        public var pageIndex: Int?
    }

    /// 分析 PDF 中各对象/流的体积构成（近似：图像、字体、内容流、其他）。
    /// 通过解析 PDF 原始对象流估算，不依赖第三方库。
    public static func analyzeElements(url: URL) -> [ElementSize] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return PDFObjectAnalyzer.analyze(data: data)
    }
}

/// 轻量 PDF 对象体积分析器（纯 Swift，解析 `obj ... endobj` 块并按类型分类）。
enum PDFObjectAnalyzer {
    static func analyze(data: Data) -> [DocumentEnhancement.ElementSize] {
        // 以 latin1 扫描，支持二进制流（不解析流内容）
        guard let text = String(data: data, encoding: .isoLatin1) else { return [] }
        let ns = text as NSString
        let regex = try! NSRegularExpression(pattern: #"(\d+)\s+\d+\s+obj\b"#)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var results: [DocumentEnhancement.ElementSize] = []
        for (i, m) in matches.enumerated() {
            let start = m.range.location
            let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            // ISO-Latin-1 下 1 个 UTF-16 单元严格对应 1 个原始字节，直接用区间长度，
            // 不能转 UTF-8 统计（0x80..0xFF 会膨胀为 2 字节，体积虚高约 1.5 倍）
            let bytes = Int64(end - start)
            let chunk = ns.substring(with: NSRange(location: start, length: end - start))
            let kind: String
            if chunk.contains("/Subtype /Image") || chunk.contains("/Subtype/Image") {
                kind = "图片"
            } else if chunk.contains("/FontFile") || chunk.contains("/Type /Font") || chunk.contains("/Type/Font") {
                kind = "字体"
            } else if chunk.contains("/Type /Page") || chunk.contains("/Type/Page") {
                kind = "页面结构"
            } else if chunk.contains("/FlateDecode") || chunk.contains("/Length") {
                kind = "内容流"
            } else {
                kind = "其他"
            }
            let name = "对象 \(m.range(at: 1).location >= 0 ? ns.substring(with: m.range(at: 1)) : "\(i)")"
            results.append(DocumentEnhancement.ElementSize(id: "\(i)", name: "\(name)（\(kind)）", kind: kind, bytes: bytes, pageIndex: nil))
        }
        let sorted = results.sorted { $0.bytes > $1.bytes }
        return Array(sorted.prefix(50))
    }
}
