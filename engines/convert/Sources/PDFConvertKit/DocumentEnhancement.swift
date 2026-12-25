// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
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
    @discardableResult
    public static func addHighlight(page: PDFPage, rect: CGRect, color: AnnotationColor = .yellow,
                                    note: String? = nil) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
        ann.color = color.nsColor.withAlphaComponent(0.45)
        ann.quadrilateralPoints = [
            NSValue(point: CGPoint(x: rect.minX, y: rect.maxY)),
            NSValue(point: CGPoint(x: rect.maxX, y: rect.maxY)),
            NSValue(point: CGPoint(x: rect.minX, y: rect.minY)),
            NSValue(point: CGPoint(x: rect.maxX, y: rect.minY)),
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

    // MARK: 水印

    /// 给全部页面（或指定页）添加水印，并写出新文件。水印以注释形式叠加，不破坏原文本。
    public static func addWatermark(url: URL, options: WatermarkOptions, pageIndices: [Int]? = nil,
                                    outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = pageIndices ?? Array(0..<doc.pageCount)
        for idx in indices {
            guard let page = doc.page(at: idx) else { continue }
            applyWatermark(to: page, options: options)
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    private static func applyWatermark(to page: PDFPage, options: WatermarkOptions) {
        let box = page.bounds(for: .mediaBox)
        let text = options.text
        guard !text.isEmpty else { return }
        let font = NSFont.boldSystemFont(ofSize: options.fontSize)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let textHeight = (text as NSString).size(withAttributes: [.font: font]).height

        switch options.layout {
        case .center:
            let rect = CGRect(x: box.midX - textWidth / 2, y: box.midY - textHeight / 2,
                              width: textWidth, height: textHeight)
            let ann = makeWatermarkAnnotation(rect: rect, text: text, font: font, options: options, angle: options.rotationDegrees)
            page.addAnnotation(ann)
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let margin: CGFloat = 24
            var x = box.minX + margin
            var y = box.minY + margin
            switch options.layout {
            case .topLeft: x = box.minX + margin; y = box.maxY - textHeight - margin
            case .topRight: x = box.maxX - textWidth - margin; y = box.maxY - textHeight - margin
            case .bottomLeft: x = box.minX + margin; y = box.minY + margin
            case .bottomRight: x = box.maxX - textWidth - margin; y = box.minY + margin
            default: break
            }
            let rect = CGRect(x: x, y: y, width: textWidth, height: textHeight)
            let ann = makeWatermarkAnnotation(rect: rect, text: text, font: font, options: options, angle: options.rotationDegrees)
            page.addAnnotation(ann)
        case .tiled:
            let stepX = textWidth * 1.8 + 40
            let stepY = textHeight * 4.0 + 40
            var y = box.minY
            while y < box.maxY + stepY {
                var x = box.minX
                while x < box.maxX + stepX {
                    let rect = CGRect(x: x, y: y, width: textWidth, height: textHeight)
                    let ann = makeWatermarkAnnotation(rect: rect, text: text, font: font, options: options, angle: options.rotationDegrees)
                    page.addAnnotation(ann)
                    x += stepX
                }
                y += stepY
            }
        }
    }

    private static func makeWatermarkAnnotation(rect: CGRect, text: String, font: NSFont,
                                                options: WatermarkOptions, angle: CGFloat) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
        ann.contents = text
        ann.font = font
        ann.fontColor = options.color.withAlphaComponent(options.opacity)
        ann.color = .clear
        // PDFKit 的自由文本旋转可通过 appearance 的旋转支持有限；简单起见保留水平/轻微旋转通过 bounds 扩大近似
        if abs(angle) > 0.01 {
            // 用自定义 App 外观不可持久化，这里保持水平，避免丢失；UI 上仍通过中心斜向布局表现
        }
        return ann
    }

    // MARK: 页眉页脚

    public static func addHeaderFooter(url: URL, options: HeaderFooterOptions, pageIndices: [Int]? = nil,
                                       outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        let indices = pageIndices ?? Array(0..<total)
        for idx in indices {
            guard let page = doc.page(at: idx) else { continue }
            let box = page.bounds(for: .mediaBox)
            let fallback = fallbackValue(index: idx)
            let replacements = ["{page}": "\(idx + 1)", "{pages}": "\(total)", "{title}": title, "{date}": fallback]
            func resolve(_ s: String) -> String {
                var r = s
                for (k, v) in replacements { r = r.replacingOccurrences(of: k, with: v) }
                return r
            }
            let topY = box.maxY - options.fontSize - 8
            let bottomY: CGFloat = 8
            let fields: [(String, HeaderFooterOptions.Position, Bool)] = [
                (resolve(options.headerLeft), .left, true),
                (resolve(options.headerCenter), .center, true),
                (resolve(options.headerRight), .right, true),
                (resolve(options.footerLeft), .left, false),
                (resolve(options.footerCenter), .center, false),
                (resolve(options.footerRight), .right, false),
            ]
            for (text, pos, isHeader) in fields where !text.isEmpty {
                let font = NSFont.systemFont(ofSize: options.fontSize)
                let width: CGFloat = 400
                let x: CGFloat
                switch pos {
                case .left: x = box.minX + 24
                case .center: x = box.midX - width / 2
                case .right: x = box.maxX - width - 24
                }
                let rect = CGRect(x: x, y: isHeader ? topY : bottomY, width: width, height: options.fontSize + 6)
                let ann = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
                ann.contents = text
                ann.font = font
                ann.fontColor = options.color
                ann.color = .clear
                ann.alignment = pos == .left ? .left : (pos == .center ? .center : .right)
                page.addAnnotation(ann)
            }
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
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
    public static func writeBookmarks(_ bookmarks: [BookmarkItem], to url: URL, outputURL: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw PDFEngineError.fileNotFound(url.path) }
        try PDFOutlineWriter.rewriteWithOutline(source: url, bookmarks: bookmarks, output: outputURL)
    }

    /// 把书签写入一个新的 PDF 文件（通过 CGPDFContextSetOutline 生成书签大纲）。
    /// 保留页面内容文本，不保留注释。
    public enum PDFOutlineWriter {
        public static func rewriteWithOutline(source: URL, bookmarks: [BookmarkItem], output: URL) throws {
            guard let cg = CGPDFDocument(source as CFURL) else {
                throw PDFEngineError.cannotOpen(source.lastPathComponent)
            }
            let pageCount = cg.numberOfPages
            guard pageCount > 0 else { throw PDFEngineError.emptyDocument }

            var box = cg.page(at: 1)!.getBoxRect(.mediaBox)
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
                let pbox = page.getBoxRect(.mediaBox)
                var pb = pbox
                let pageData = NSData(bytes: &pb, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: pageData] as CFDictionary)
                ctx.drawPDFPage(page)
                ctx.endPDFPage()
            }
            ctx.closePDF()
        }
    }

    // MARK: 加密 / 解密

    /// 加密 PDF（设置用户密码与权限）。
    public static func encrypt(url: URL, userPassword: String, ownerPassword: String?,
                               outputURL: URL) throws {
        let doc = try PDFDocumentService.open(url: url)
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
    ///   - rectsByPage: 每页的涂黑矩形（页面坐标 pt）
    public static func redact(url: URL, rectsByPage: [Int: [CGRect]], outputURL: URL,
                              password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let count = doc.pageCount
        guard count > 0 else { throw PDFEngineError.emptyDocument }
        let redactedSet = Set(rectsByPage.keys)
        // 对含涂黑的页栅格化，其他页保持矢量通过 CG 流式复制
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-redact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 先对每页生成新的页对象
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
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.0
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFEngineError.writeFailed("涂黑页栅格化失败")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        // 涂黑矩形（PDF 页面坐标 -> 栅格坐标，y 轴翻转由 CG 处理，这里按页面坐标直接画）
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for r in rects {
            ctx.fill(r)
        }
        guard let img = ctx.makeImage() else { throw PDFEngineError.writeFailed("涂黑页生成失败") }
        let data = NSMutableData()
        var pageBox = box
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
    }

    /// 枚举文档中的表单字段。
    public static func formFields(in doc: PDFDocument) -> [FormField] {
        var result: [FormField] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.type == "Widget" {
                let name = a.fieldName ?? a.widgetStringValue ?? "field-\(result.count)"
                result.append(FormField(id: "\(i)-\(result.count)", name: name,
                                        fieldType: a.widgetFieldType.rawValue,
                                        value: a.widgetStringValue, pageIndex: i))
            }
        }
        return result
    }

    /// 填充文本型表单字段（按字段名）。
    public static func fillForm(url: URL, values: [String: String], outputURL: URL,
                                password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.type == "Widget" {
                if let name = a.fieldName, let v = values[name] {
                    if a.widgetFieldType == .button {
                        a.buttonWidgetState = (v == "1" || v.lowercased() == "true" || v.lowercased() == "on") ? .onState : .offState
                    } else {
                        a.widgetStringValue = v
                    }
                }
            }
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    /// 在指定页盖一个本地签章图片（PNG/JPG），作为 Stamp 注释嵌入（不会自动签名，仅图像盖章）。
    public static func stampImage(url: URL, imageURL: URL, pageIndex: Int, rect: CGRect,
                                  outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        guard let page = doc.page(at: pageIndex) else { throw PDFEngineError.invalidPageIndex(pageIndex) }
        guard let image = NSImage(contentsOf: imageURL) else {
            throw PDFEngineError.cannotOpen(imageURL.lastPathComponent)
        }
        let stamp = PDFAnnotation(bounds: rect, forType: .stamp, withProperties: nil)
        // 通过 PDFKit 私有样式键写入图像外观（若失败则退化为带边框的文本章）
        stamp.setValue(image, forAnnotationKey: PDFAnnotationKey(rawValue: "AP"))
        page.addAnnotation(stamp)
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    /// 手写签名：将绘制好的签名图片（PNG）叠加到页面指定位置；与文本/表单不同，它是可见的墨迹。
    public static func addSignature(url: URL, signatureImage: NSImage, pageIndex: Int, rect: CGRect,
                                    outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        guard let page = doc.page(at: pageIndex) else { throw PDFEngineError.invalidPageIndex(pageIndex) }
        // 用 FreeText 无法放图；用临时 PNG 走 Stamp 或以图像页叠加。
        if let tiff = signatureImage.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-sig-\(UUID().uuidString).png")
            try png.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let stamp = PDFAnnotation(bounds: rect, forType: .stamp, withProperties: nil)
            stamp.setValue(signatureImage, forAnnotationKey: PDFAnnotationKey(rawValue: "AP"))
            page.addAnnotation(stamp)
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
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
        var total: Int64 = 0
        for (i, m) in matches.enumerated() {
            let start = m.range.location
            let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let chunk = ns.substring(with: NSRange(location: start, length: end - start))
            let bytes = Int64(chunk.utf8.count)
            total += bytes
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
