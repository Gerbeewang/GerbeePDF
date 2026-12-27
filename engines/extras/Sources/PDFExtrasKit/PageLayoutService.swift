// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit

/// 页面级扩展操作：裁剪、修改页面尺寸、N 合 1、小册子、海报分块。
public enum PageLayoutService {

    // MARK: - 裁剪

    /// 裁剪语义：`hard` 真裁剪（内容被裁掉，不可恢复、体积变小）；`box` 仅改页面框（内容仍在文件里，可恢复）。
    public enum CropMode: String, CaseIterable, Sendable, Codable {
        case hard
        case box

        public var displayName: String {
            switch self {
            case .hard: return "真裁剪（移除框外内容，不可恢复）"
            case .box: return "仅改页面框（可恢复，内容仍在文件里）"
            }
        }
    }

    public struct CropOptions: Sendable {
        /// 裁剪矩形（页面显示坐标系，pt；原点在显示页左下角）。
        public var rect: CGRect
        /// 四边边距（pt）；非 nil 时优先于 rect，按每页显示尺寸内缩得到裁剪框。
        public var insets: EdgeInsetsPt?
        /// 仅裁剪指定页；nil 表示所有页。
        public var pageIndices: [Int]?
        /// 裁剪语义（默认 .hard 保持原有行为）。
        public var mode: CropMode
        /// 可选写入的 TrimBox / BleedBox / ArtBox（输出页面坐标系，pt）。
        public var boxes: PageBoxes

        public init(rect: CGRect, insets: EdgeInsetsPt? = nil, pageIndices: [Int]? = nil,
                    mode: CropMode = .hard, boxes: PageBoxes = .none) {
            self.rect = rect
            self.insets = insets
            self.pageIndices = pageIndices
            self.mode = mode
            self.boxes = boxes
        }
    }

    /// 根据显示尺寸与选项计算实际裁剪矩形（显示坐标系）。
    public static func resolvedCropRect(forDisplaySize size: CGSize, options: CropOptions) -> CGRect {
        if let insets = options.insets {
            let w = max(1, size.width - insets.left - insets.right)
            let h = max(1, size.height - insets.top - insets.bottom)
            return CGRect(x: insets.left, y: insets.bottom, width: w, height: h)
        }
        return options.rect
    }

    /// 把显示坐标系矩形转为页面 MediaBox 坐标系（考虑 /Rotate 旋转与 MediaBox 原点）。
    static func displayRectToMediaRect(_ rect: CGRect, page: PDFPage) -> CGRect {
        let media = page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        func invert(_ r: CGRect) -> CGRect {
            switch rot {
            case 90:
                // 显示 (x, y) = (media.y - minY, maxX - media.x) → media.x = maxX - y, media.y = minY + x
                return CGRect(x: media.maxX - r.maxY, y: media.minY + r.minX, width: r.height, height: r.width)
            case 180:
                return CGRect(x: media.maxX - r.maxX, y: media.maxY - r.maxY, width: r.width, height: r.height)
            case 270:
                // 显示 (x, y) = (maxY - media.y, media.x - minX) → media.x = minX + y, media.y = maxY - x
                return CGRect(x: media.minX + r.minY, y: media.maxY - r.maxX, width: r.height, height: r.width)
            default:
                return CGRect(x: media.minX + r.minX, y: media.minY + r.minY, width: r.width, height: r.height)
            }
        }
        return invert(rect).standardized
    }

    /// 把「显示坐标系」矩形转换为 PDF 页面用户坐标（给已旋转的 PDFPage 设置 setBounds 用）。
    /// PDFKit 的 setBounds 使用页面 MediaBox 坐标，旋转角对显示方向的影响需要在这里逆变换；
    /// 使用平移旋转矩阵显式映射，避免依赖 PDFKit transform(for:) 的约定差异。
    static func userSpaceRect(fromDisplay rect: CGRect, displaySize: CGSize, rotation: Int) -> CGRect {
        let rot = ((rotation % 360) + 360) % 360
        // 未旋转 MediaBox 的宽高（旋转 90°/270° 时与显示尺寸互换）
        let mediaW = (rot == 90 || rot == 270) ? displaySize.height : displaySize.width
        let mediaH = (rot == 90 || rot == 270) ? displaySize.width : displaySize.height
        // 显示坐标（左下原点）→ 原未旋转页面用户坐标：
        // 90: (dx, dy) = (uy, mediaW - ux) → ux = mediaW - dy, uy = dx
        // 270: (dx, dy) = (mediaH - uy, ux) → ux = dy, uy = mediaH - dx
        switch rot {
        case 90:
            return CGRect(x: mediaW - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        case 180:
            return CGRect(x: mediaW - rect.maxX, y: mediaH - rect.maxY, width: rect.width, height: rect.height)
        case 270:
            return CGRect(x: rect.minY, y: mediaH - rect.maxX, width: rect.height, height: rect.width)
        default:
            return rect
        }
    }

    /// 把 MediaBox 坐标系矩形转为显示坐标系（裁剪预览用）。
    static func mediaRectToDisplayRect(_ rect: CGRect, page: PDFPage) -> CGRect {
        let media = page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        switch rot {
        case 90:
            return CGRect(x: rect.minY - media.minY, y: media.maxX - rect.maxX, width: rect.height, height: rect.width)
        case 180:
            return CGRect(x: media.maxX - rect.maxX, y: media.maxY - rect.maxY, width: rect.width, height: rect.height)
        case 270:
            return CGRect(x: media.maxY - rect.maxY, y: rect.minX - media.minX, width: rect.height, height: rect.width)
        default:
            return CGRect(x: rect.minX - media.minX, y: rect.minY - media.minY, width: rect.width, height: rect.height)
        }
    }

    /// 按显示坐标裁剪页面，输出新 PDF。
    /// - `.hard`（默认）：矢量保留，文字仍可搜索；被裁区域不可恢复。
    /// - `.box`：通过 `PDFPage.setBounds` 同时写入 MediaBox 与 CropBox（内容未被移除，可恢复）；
    ///   不同阅读器对 MediaBox/CropBox 的取舍不一，因此两个框都写入。
    public static func crop(url: URL, options: CropOptions, outputURL: URL,
                            password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let targetPages: Set<Int>
        if let indices = options.pageIndices {
            let valid = indices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            targetPages = Set(valid)
        } else {
            targetPages = Set(0..<total)
        }
        if options.insets == nil {
            guard options.rect.width > 1, options.rect.height > 1 else {
                throw PDFEngineError.invalidSelection("裁剪区域宽高必须大于 1pt")
            }
        }

        if options.mode == .box {
            try cropBoxMode(doc: doc, total: total, targetPages: targetPages, options: options,
                            outputURL: outputURL, progress: progress)
            return
        }

        let firstCropSize: CGSize
        if let firstIdx = (0..<total).first(where: { targetPages.contains($0) }), let firstPage = doc.page(at: firstIdx) {
            firstCropSize = resolvedCropRect(forDisplaySize: PDFExtrasSupport.displaySize(of: firstPage), options: options).size
        } else {
            firstCropSize = options.rect.size
        }
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: firstCropSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            if targetPages.contains(i) {
                let cropRect = resolvedCropRect(forDisplaySize: PDFExtrasSupport.displaySize(of: page), options: options)
                guard cropRect.width > 1, cropRect.height > 1 else {
                    throw PDFEngineError.invalidSelection("裁剪区域宽高必须大于 1pt")
                }
                let dst = CGRect(origin: .zero, size: cropRect.size)
                var box = dst
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                var attrs: [String: Any] = [kCGPDFContextMediaBox as String: boxData,
                                            kCGPDFContextCropBox as String: boxData]
                addBoxAttributes(options.boxes, to: &attrs, offset: CGPoint(x: -cropRect.minX, y: -cropRect.minY))
                ctx.beginPDFPage(attrs as CFDictionary)
                ctx.saveGState()
                ctx.clip(to: dst)
                ctx.translateBy(x: -cropRect.minX, y: -cropRect.minY)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
                ctx.endPDFPage()
            } else {
                // 未选中的页原样保留（复制原页面并按其显示尺寸创建页面）
                let disp = PDFExtrasSupport.displaySize(of: page)
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                page.draw(with: .mediaBox, to: ctx)
                ctx.endPDFPage()
            }
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
    }

    /// 仅改页面框（可恢复）：内容与流都不变，只调整 MediaBox / CropBox 与可选 TrimBox / BleedBox / ArtBox。
    private static func cropBoxMode(doc: PDFDocument, total: Int, targetPages: Set<Int>, options: CropOptions,
                                    outputURL: URL, progress: ProgressHandler?) throws {
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            defer { progress?(Double(i + 1) / Double(total)) }
            guard targetPages.contains(i) else { continue }
            let disp = PDFExtrasSupport.displaySize(of: page)
            let cropDisplay = resolvedCropRect(forDisplaySize: disp, options: options)
            guard cropDisplay.width > 1, cropDisplay.height > 1 else {
                throw PDFEngineError.invalidSelection("裁剪区域宽高必须大于 1pt")
            }
            let currentMedia = page.bounds(for: .mediaBox)
            // PDFKit setBounds 需要使用未旋转的 MediaBox 坐标系
            let rot = ((page.rotation % 360) + 360) % 360
            let userRectFull = page.rotation == 0
                ? displayRectToMediaRect(cropDisplay, page: page)
                : userSpaceRect(fromDisplay: cropDisplay, displaySize: disp, rotation: rot).offsetBy(dx: currentMedia.minX, dy: currentMedia.minY)
            var media = userRectFull.intersection(currentMedia)
            guard !media.isNull, media.width > 1, media.height > 1 else {
                throw PDFEngineError.invalidSelection("裁剪区域与页面区域无交集")
            }
            page.setBounds(media, for: .cropBox)
            page.setBounds(media, for: .mediaBox)
            // 写入可选 TrimBox / BleedBox / ArtBox（输入是输出页坐标系，需叠加新原点并夹到新页面框内）
            let boxes = offsetBoxes(options.boxes, by: media.origin, clampTo: media)
            if let t = boxes.trimBox { page.setBounds(t, for: .trimBox) }
            if let b = boxes.bleedBox { page.setBounds(b, for: .bleedBox) }
            if let a = boxes.artBox { page.setBounds(a, for: .artBox) }
        }
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard doc.write(to: outputURL) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        progress?(1.0)
    }

    private static func offsetBoxes(_ boxes: PageBoxes, by origin: CGPoint, clampTo bounds: CGRect) -> PageBoxes {
        func adjust(_ r: CGRect?) -> CGRect? {
            guard let r else { return nil }
            let moved = r.offsetBy(dx: origin.x, dy: origin.y).standardized
            let clipped = moved.intersection(bounds)
            guard !clipped.isNull, clipped.width > 0.5, clipped.height > 0.5 else { return nil }
            return clipped
        }
        return PageBoxes(trimBox: adjust(boxes.trimBox), bleedBox: adjust(boxes.bleedBox), artBox: adjust(boxes.artBox))
    }

    private static func addBoxAttributes(_ boxes: PageBoxes, to attrs: inout [String: Any], offset: CGPoint) {
        func add(_ rect: CGRect?, key: CFString) {
            guard let rect else { return }
            var r = rect.offsetBy(dx: offset.x, dy: offset.y)
            attrs[key as String] = NSData(bytes: &r, length: MemoryLayout<CGRect>.size)
        }
        add(boxes.trimBox, key: kCGPDFContextTrimBox)
        add(boxes.bleedBox, key: kCGPDFContextBleedBox)
        add(boxes.artBox, key: kCGPDFContextArtBox)
    }

    // MARK: - 修改页面尺寸

    public enum PageSizePreset: String, CaseIterable, Sendable, Codable {
        case original
        case a4
        case a3
        case a5
        case letter
        case legal
        case custom

        public var displayName: String {
            switch self {
            case .original: return "保持当前尺寸"
            case .a4: return "A4（210 × 297 mm）"
            case .a3: return "A3（297 × 420 mm）"
            case .a5: return "A5（148 × 210 mm）"
            case .letter: return "Letter（8.5 × 11 in）"
            case .legal: return "Legal（8.5 × 14 in）"
            case .custom: return "自定义尺寸"
            }
        }

        /// 纵向尺寸（pt）。横向由调用方交换宽高。
        public var portraitSize: CGSize? {
            switch self {
            case .original, .custom: return nil
            case .a4: return CGSize(width: 595.28, height: 841.89)
            case .a3: return CGSize(width: 841.89, height: 1190.55)
            case .a5: return CGSize(width: 419.53, height: 595.28)
            case .letter: return CGSize(width: 612, height: 792)
            case .legal: return CGSize(width: 612, height: 1008)
            }
        }
    }

    /// 改页面尺寸时的内容处理方式。
    public enum ContentMode: String, CaseIterable, Sendable, Codable {
        case contain   // 等比缩放完整放入（可留白）
        case cover     // 等比放大填满（裁掉超出部分）
        case stretch   // 非等比拉伸填满
        case none      // 1:1 不缩放（可能被裁切）

        public var displayName: String {
            switch self {
            case .contain: return "适应（等比缩放，不裁切）"
            case .cover: return "填充（等比放大，裁掉超出部分）"
            case .stretch: return "拉伸（非等比填满）"
            case .none: return "不缩放（原始大小，可能裁切）"
            }
        }
    }

    /// 内容对齐（九宫格）。
    public enum ContentAlignment: String, CaseIterable, Sendable, Codable {
        case topLeading, top, topTrailing
        case leading, center, trailing
        case bottomLeading, bottom, bottomTrailing

        public var displayName: String {
            switch self {
            case .topLeading: return "左上"
            case .top: return "上"
            case .topTrailing: return "右上"
            case .leading: return "左"
            case .center: return "居中"
            case .trailing: return "右"
            case .bottomLeading: return "左下"
            case .bottom: return "下"
            case .bottomTrailing: return "右下"
            }
        }

        /// 解析 CLI 文本（`center` / `top-left` / `bottom-right` 等）。
        public static func parse(_ s: String) -> ContentAlignment? {
            let k = s.lowercased().replacingOccurrences(of: "_", with: "-")
            switch k {
            case "top-leading", "top-left", "topleft": return .topLeading
            case "top", "top-center": return .top
            case "top-trailing", "top-right", "topright": return .topTrailing
            case "leading", "left", "middle-left", "left-center": return .leading
            case "center", "centre", "middle": return .center
            case "trailing", "right", "middle-right", "right-center": return .trailing
            case "bottom-leading", "bottom-left", "bottomleft": return .bottomLeading
            case "bottom", "bottom-center": return .bottom
            case "bottom-trailing", "bottom-right", "bottomright": return .bottomTrailing
            default: return nil
            }
        }

        public var horizontal: Int { // -1 left, 0 center, 1 right
            switch self {
            case .topLeading, .leading, .bottomLeading: return -1
            case .topTrailing, .trailing, .bottomTrailing: return 1
            default: return 0
            }
        }

        public var vertical: Int { // 1 top, 0 center, -1 bottom
            switch self {
            case .topLeading, .top, .topTrailing: return 1
            case .bottomLeading, .bottom, .bottomTrailing: return -1
            default: return 0
            }
        }
    }

    public struct ResizeOptions: Sendable {
        public var targetPreset: PageSizePreset
        /// 自定义尺寸（pt，纵向宽高）；preset 为 .custom 时使用。
        public var customSize: CGSize?
        /// 是否缩放内容（向后兼容字段；设置时同步 contentMode）。
        public var scaleContent: Bool {
            get { contentMode != .none }
            set { contentMode = newValue ? .contain : .none }
        }
        /// 内容处理方式：contain / cover / stretch / none。
        public var contentMode: ContentMode
        /// 对齐方式（页面内容对齐）。
        public var margin: CGFloat
        /// 内容对齐（.none / .contain 时生效；cover/stretch 填满内容区）。
        public var alignment: ContentAlignment
        /// 是否把尺寸方向匹配每页原始方向（横向页继续横向）。
        public var keepOrientation: Bool
        /// 显式方向策略：nil 按 keepOrientation 逻辑；.landscape/.portrait 强制全部页面方向。
        public var orientation: Orientation?
        /// 叠加旋转（0/90/180/270），叠加在页面原有旋转之上。
        public var overlayRotation: Int
        /// 可选写入的 TrimBox / BleedBox / ArtBox（输出页面坐标系，pt）。
        public var boxes: PageBoxes

        public enum Orientation: String, CaseIterable, Sendable, Codable {
            case portrait
            case landscape
        }

        public init(targetPreset: PageSizePreset = .a4, customSize: CGSize? = nil,
                    scaleContent: Bool = true, margin: CGFloat = 0, keepOrientation: Bool = true,
                    orientation: Orientation? = nil, contentMode: ContentMode? = nil,
                    alignment: ContentAlignment = .center, overlayRotation: Int = 0,
                    boxes: PageBoxes = .none) {
            self.targetPreset = targetPreset
            self.customSize = customSize
            self.contentMode = contentMode ?? (scaleContent ? .contain : .none)
            self.margin = margin
            self.alignment = alignment
            self.keepOrientation = keepOrientation
            self.orientation = orientation
            self.overlayRotation = ((overlayRotation % 360) + 360) % 360
            self.boxes = boxes
        }
    }

    /// 修改页面尺寸（改纸型）：支持 contain / cover / stretch / none 四种内容处理、九宫格对齐、
    /// 方向统一、叠加旋转；可选写入 TrimBox / BleedBox / ArtBox。
    public static func changePageSize(url: URL, options: ResizeOptions, outputURL: URL,
                                      password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let fixedBaseSize: CGSize?
        if options.targetPreset == .original {
            fixedBaseSize = nil
        } else if options.targetPreset == .custom, let custom = options.customSize, custom.width > 1, custom.height > 1 {
            fixedBaseSize = custom
        } else if let s = options.targetPreset.portraitSize {
            fixedBaseSize = s
        } else {
            throw PDFEngineError.invalidSelection("请选择有效的目标页面尺寸")
        }

        let firstDisp = doc.page(at: 0).map { PDFExtrasSupport.displaySize(of: $0) } ?? (fixedBaseSize ?? CGSize(width: 595.28, height: 841.89))
        let defaultLandscape = firstDisp.width > firstDisp.height

        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: fixedBaseSize ?? firstDisp) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = PDFExtrasSupport.displaySize(of: page)
            let baseSize = fixedBaseSize ?? disp
            let shortSide = min(baseSize.width, baseSize.height)
            let longSide = max(baseSize.width, baseSize.height)
            let target: CGSize
            if let explicit = options.orientation {
                target = explicit == .landscape
                    ? CGSize(width: longSide, height: shortSide)
                    : CGSize(width: shortSide, height: longSide)
            } else if options.targetPreset == .original {
                target = disp
            } else if options.keepOrientation {
                let isLandscape = disp.width > disp.height
                target = isLandscape
                    ? CGSize(width: longSide, height: shortSide)
                    : CGSize(width: shortSide, height: longSide)
            } else if options.targetPreset == .custom {
                // 自定义尺寸且未要求跟随原方向时，精确尊重用户输入的宽×高
                target = baseSize
            } else if defaultLandscape {
                target = CGSize(width: longSide, height: shortSide)
            } else {
                target = CGSize(width: shortSide, height: longSide)
            }
            var box = CGRect(origin: .zero, size: target)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            var attrs: [String: Any] = [kCGPDFContextMediaBox as String: boxData,
                                        kCGPDFContextCropBox as String: boxData]
            addBoxAttributes(options.boxes, to: &attrs, offset: .zero)
            ctx.beginPDFPage(attrs as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            let inset = max(0, options.margin)
            let contentRect = CGRect(x: inset, y: inset,
                                     width: max(1, target.width - inset * 2),
                                     height: max(1, target.height - inset * 2))
            drawPageTransformed(page, in: contentRect, context: ctx,
                                contentMode: options.contentMode,
                                alignment: options.alignment,
                                overlayRotation: options.overlayRotation,
                                clipToRect: true)
            ctx.endPDFPage()
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
    }

    /// 按内容处理方式 / 对齐 / 叠加旋转，把页面绘制到 rect 内。
    /// - `page.draw(with:.mediaBox,to:)` 按页面显示方向（已含 /Rotate）绘制到 (0,0,disp.w,disp.h)。
    static func drawPageTransformed(_ page: PDFPage, in rect: CGRect, context ctx: CGContext,
                                    contentMode: ContentMode, alignment: ContentAlignment,
                                    overlayRotation: Int, clipToRect: Bool) {
        let disp = PDFExtrasSupport.displaySize(of: page)
        guard disp.width > 0, disp.height > 0, rect.width > 0, rect.height > 0 else { return }
        let rot = ((overlayRotation % 360) + 360) % 360
        let isQuarter = (rot == 90 || rot == 270)
        let effW = isQuarter ? disp.height : disp.width
        let effH = isQuarter ? disp.width : disp.height

        var sx: CGFloat = 1, sy: CGFloat = 1
        switch contentMode {
        case .contain:
            let s = min(rect.width / effW, rect.height / effH)
            sx = s; sy = s
        case .cover:
            let s = max(rect.width / effW, rect.height / effH)
            sx = s; sy = s
        case .stretch:
            sx = rect.width / effW
            sy = rect.height / effH
        case .none:
            sx = 1; sy = 1
        }
        let drawnW = effW * sx
        let drawnH = effH * sy
        // cover 居中；其余按对齐方式
        let hAlign = contentMode == .cover ? ContentAlignment.center : alignment
        let originX: CGFloat
        switch hAlign.horizontal {
        case -1: originX = rect.minX
        case 1: originX = rect.maxX - drawnW
        default: originX = rect.midX - drawnW / 2
        }
        let originY: CGFloat
        switch hAlign.vertical {
        case 1: originY = rect.maxY - drawnH
        case -1: originY = rect.minY
        default: originY = rect.midY - drawnH / 2
        }
        let centerX = originX + drawnW / 2
        let centerY = originY + drawnH / 2

        ctx.saveGState()
        if clipToRect { ctx.clip(to: rect) }
        // 与 PrintPreparation 相同的变换组合顺序：先目标变换、再绕页面中心旋转/缩放/平移
        var t = CGAffineTransform.identity
        t = t.translatedBy(x: centerX, y: centerY)
        if rot != 0 { t = t.rotated(by: -CGFloat(rot) * .pi / 180) }
        t = t.scaledBy(x: sx, y: sy)
        t = t.translatedBy(x: -disp.width / 2, y: -disp.height / 2)
        ctx.concatenate(t)
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
    }

    // MARK: - 批量（裁剪 / 改尺寸）

    /// 批量裁剪多个文件：输出到 `outputDirectory`，文件名 `{原名}{suffix}.pdf`（自动防重名），绝不修改原文件。
    @discardableResult
    public static func cropBatch(urls: [URL], options: CropOptions, outputDirectory: URL,
                                 suffix: String = "-裁剪", password: String? = nil,
                                 progress: ProgressHandler? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for (i, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent + suffix
            let out = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: base, ext: "pdf")
            try crop(url: url, options: options, outputURL: out, password: password)
            outputs.append(out)
            progress?(Double(i + 1) / Double(max(1, urls.count)))
        }
        return outputs
    }

    /// 批量改页面尺寸多个文件：输出到 `outputDirectory`，文件名 `{原名}{suffix}.pdf`（自动防重名），绝不修改原文件。
    @discardableResult
    public static func changePageSizeBatch(urls: [URL], options: ResizeOptions, outputDirectory: URL,
                                           suffix: String = "-改尺寸", password: String? = nil,
                                           progress: ProgressHandler? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for (i, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent + suffix
            let out = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: base, ext: "pdf")
            try changePageSize(url: url, options: options, outputURL: out, password: password)
            outputs.append(out)
            progress?(Double(i + 1) / Double(max(1, urls.count)))
        }
        return outputs
    }

    // MARK: - N 合 1（每张纸多页）

    public struct NUpOptions: Sendable {
        /// 每行页数
        public var columns: Int
        /// 每列页数
        public var rows: Int
        /// 输出纸张尺寸（pt）。默认 A4 纵向。
        public var paperSize: CGSize
        /// 纸张方向（true 横向）
        public var landscape: Bool
        /// 页间距（pt）
        public var gap: CGFloat
        /// 外边距（pt）
        public var margin: CGFloat
        /// 每页外框
        public var drawBorder: Bool
        /// 每页下方显示页码
        public var showPageNumbers: Bool

        public init(columns: Int = 2, rows: Int = 2, paperSize: CGSize = CGSize(width: 595.28, height: 841.89),
                    landscape: Bool = false, gap: CGFloat = 8, margin: CGFloat = 24,
                    drawBorder: Bool = true, showPageNumbers: Bool = false) {
            self.columns = max(1, columns)
            self.rows = max(1, rows)
            self.paperSize = paperSize
            self.landscape = landscape
            self.gap = max(0, gap)
            self.margin = max(0, margin)
            self.drawBorder = drawBorder
            self.showPageNumbers = showPageNumbers
        }

        public var perSheet: Int { max(1, columns * rows) }
    }

    /// N 合 1：把多页缩排到每张纸上（如 2×2 = 4 页/张），可加页框与页码。
    public static func nUp(url: URL, options: NUpOptions, outputURL: URL,
                           password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let cols = max(1, options.columns), rows = max(1, options.rows)
        let perSheet = cols * rows
        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: sheetSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }

        let margin = options.margin
        let gap = options.gap
        let cellW = (pageW - margin * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let cellH = (pageH - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        guard cellW > 10, cellH > 10 else {
            throw PDFEngineError.invalidSelection("纸张过小或页边距/间距过大")
        }

        var pageIndex = 0
        while pageIndex < total {
            var box = CGRect(origin: .zero, size: sheetSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            for slot in 0..<perSheet {
                let idx = pageIndex + slot
                guard idx < total, let page = doc.page(at: idx) else { break }
                let col = slot % cols
                // 第一行排在纸张顶部
                let rowFromTop = slot / cols
                let cellX = margin + CGFloat(col) * (cellW + gap)
                let cellY = pageH - margin - CGFloat(rowFromTop + 1) * cellH - CGFloat(rowFromTop) * gap
                let cellRect = CGRect(x: cellX, y: cellY, width: cellW, height: cellH)
                PDFExtrasSupport.drawPage(page, in: cellRect, context: ctx)
                if options.drawBorder {
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(cellRect.insetBy(dx: 0.25, dy: 0.25))
                }
                if options.showPageNumbers {
                    let label = NSAttributedString(string: "\(idx + 1)", attributes: [
                        .font: NSFont.systemFont(ofSize: 8),
                        .foregroundColor: NSColor.gray,
                    ])
                    let line = CTLineCreateWithAttributedString(label)
                    let bounds = CTLineGetBoundsWithOptions(line, [])
                    ctx.textPosition = CGPoint(x: cellRect.midX - bounds.width / 2, y: max(2, cellY - 11))
                    CTLineDraw(line, ctx)
                }
            }
            ctx.endPDFPage()
            pageIndex += perSheet
            progress?(Double(min(pageIndex, total)) / Double(total))
        }
        ctx.closePDF()
    }

    // MARK: - 小册子（Booklet）

    public struct BookletOptions: Sendable {
        /// 输出纸张尺寸（pt），默认 A4 纵向
        public var paperSize: CGSize
        public var landscape: Bool
        /// 页间距
        public var gap: CGFloat
        public var margin: CGFloat
        /// 每张纸每面印 2 页（对折装订）
        public var drawBorder: Bool

        public init(paperSize: CGSize = CGSize(width: 595.28, height: 841.89), landscape: Bool = true,
                    gap: CGFloat = 0, margin: CGFloat = 0, drawBorder: Bool = false) {
            self.paperSize = paperSize
            self.landscape = landscape
            self.gap = max(0, gap)
            self.margin = max(0, margin)
            self.drawBorder = drawBorder
        }
    }

    /// 生成小册子拼版：按“对折骑马钉”顺序重排页面为双面打印顺序，
    /// 每张纸左右各一页（先印正面，再印背面）。页数自动补足到 4 的倍数（补白页）。
    /// 返回实际逻辑页数（含补白）。
    @discardableResult
    public static func makeBooklet(url: URL, options: BookletOptions, outputURL: URL,
                                   password: String? = nil, progress: ProgressHandler? = nil) throws -> Int {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        // 补足到 4 的倍数
        let padded = ((total + 3) / 4) * 4
        // 构造每张纸的 (left, right) 页序列表（0-based，nil 为白页）
        // 例：8 页 -> sheet0 正面 (8,1)，背面 (2,7)；sheet1 正面 (6,3)，背面 (4,5)
        var sheets: [(left: Int?, right: Int?)] = []
        var low = 0
        var high = padded - 1
        while low < high {
            // 正面：高页在左，低页在右
            sheets.append((left: high < total ? high : nil, right: low < total ? low : nil))
            low += 1
            high -= 1
            // 背面：低页在左，高页在右
            sheets.append((left: low < total ? low : nil, right: high < total ? high : nil))
            low += 1
            high -= 1
        }

        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: sheetSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        let margin = options.margin
        let gap = options.gap
        let halfW = (pageW - margin * 2 - gap) / 2
        let fullH = pageH - margin * 2
        guard halfW > 10, fullH > 10 else {
            throw PDFEngineError.invalidSelection("纸张过小或页边距/间距过大")
        }

        for (si, sheet) in sheets.enumerated() {
            var box = CGRect(origin: .zero, size: sheetSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            let leftRect = CGRect(x: margin, y: margin, width: halfW, height: fullH)
            let rightRect = CGRect(x: margin + halfW + gap, y: margin, width: halfW, height: fullH)
            for (slot, rect) in [(sheet.left, leftRect), (sheet.right, rightRect)] {
                guard let idx = slot, let page = doc.page(at: idx) else { continue }
                PDFExtrasSupport.drawPage(page, in: rect, context: ctx)
                if options.drawBorder {
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(rect.insetBy(dx: 0.25, dy: 0.25))
                }
            }
            ctx.endPDFPage()
            progress?(Double(si + 1) / Double(sheets.count))
        }
        ctx.closePDF()
        return padded
    }

    // MARK: - 海报分块（Poster）

    public struct PosterOptions: Sendable {
        /// 每块输出纸上显示的缩放比例（1.0 = 原始大小；2.0 = 放大 2 倍）
        public var scale: CGFloat
        /// 横向/纵向块数（自动由目标页码与比例推算，也可显式指定）
        public var columns: Int?
        public var rows: Int?
        /// 输出每块纸张尺寸（pt），默认与原页同尺寸
        public var tileSize: CGSize?
        /// 分块重叠（pt），便于拼接
        public var overlap: CGFloat
        /// 页码分块边界框线
        public var drawBorder: Bool

        public init(scale: CGFloat = 1.0, columns: Int? = nil, rows: Int? = nil,
                    tileSize: CGSize? = nil, overlap: CGFloat = 0, drawBorder: Bool = true) {
            self.scale = max(0.1, scale)
            self.columns = columns.map { max(1, $0) }
            self.rows = rows.map { max(1, $0) }
            self.tileSize = tileSize
            self.overlap = max(0, overlap)
            self.drawBorder = drawBorder
        }
    }

    /// 海报分块：把页面放大后按行列切块，每块输出为独立页面（便于打印后拼接）。
    /// 返回 (列数, 行数, 生成页数)。
    @discardableResult
    public static func makePoster(url: URL, options: PosterOptions, outputURL: URL,
                                  pageIndices: [Int]? = nil, password: String? = nil,
                                  progress: ProgressHandler? = nil) throws -> (columns: Int, rows: Int, pageCount: Int) {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let indices = (pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        guard !indices.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }

        let first = doc.page(at: indices[0])!
        let firstDisp = PDFExtrasSupport.displaySize(of: first)
        let tileSize = options.tileSize ?? firstDisp
        guard tileSize.width > 1, tileSize.height > 1 else {
            throw PDFEngineError.invalidSelection("分块纸张尺寸无效")
        }

        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: tileSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var lastCols = 1, lastRows = 1
        var produced = 0
        let perPageProgress = 1.0 / Double(indices.count)

        for (pi, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let disp = PDFExtrasSupport.displaySize(of: page)
            // 放大后的虚拟页面尺寸
            let scaledW = disp.width * options.scale
            let scaledH = disp.height * options.scale
            // 分块步进 = 块尺寸 - 重叠
            let stepX = max(1, tileSize.width - options.overlap)
            let stepY = max(1, tileSize.height - options.overlap)
            let cols = options.columns ?? max(1, Int(ceil(max(0, scaledW - options.overlap) / stepX)))
            let rows = options.rows ?? max(1, Int(ceil(max(0, scaledH - options.overlap) / stepY)))
            guard cols >= 1, rows >= 1 else { throw PDFEngineError.invalidSelection("分块数无效") }
            lastCols = cols
            lastRows = rows

            for r in 0..<rows {
                for c in 0..<cols {
                    var box = CGRect(origin: .zero, size: tileSize)
                    let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                    ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                      kCGPDFContextCropBox as String: boxData] as CFDictionary)
                    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                    ctx.fill(box)
                    // 该块在“放大后的虚拟页面”上的位置：列 c 从左侧数，行 r 从顶部数
                    // 虚拟页面总高 scaledH；块在虚拟页上的下边 y = scaledH - (r * stepY) - tileSize.height
                    let vx = CGFloat(c) * stepX
                    let vy = scaledH - CGFloat(r) * stepY - tileSize.height
                    // 在输出页（尺寸 tileSize）上绘制：先让输出原点对应虚拟页上的 (vx, vy)
                    ctx.saveGState()
                    ctx.clip(to: CGRect(origin: .zero, size: tileSize))
                    ctx.translateBy(x: -vx, y: -vy)
                    // 虚拟页坐标系 = 原显示页坐标放大 scale 倍
                    ctx.scaleBy(x: options.scale, y: options.scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    if options.drawBorder {
                        ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
                        ctx.setLineWidth(0.5)
                        ctx.stroke(CGRect(origin: .zero, size: tileSize).insetBy(dx: 0.25, dy: 0.25))
                    }
                    ctx.endPDFPage()
                    produced += 1
                }
            }
            progress?(Double(pi + 1) * perPageProgress)
        }
        ctx.closePDF()
        return (lastCols, lastRows, produced)
    }

    // MARK: - 一页拆两半（Halve）

    /// 把每页按水平或垂直方向对半拆成两页（输出为每页原始尺寸的一半）。
    /// - Parameters:
    ///   - vertical: true 表示左右对半切（竖切，竖长页变宽）；false 表示上下对半切（横切）。
    public static func halvePages(url: URL, vertical: Bool, outputURL: URL,
                                  password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        var firstSize: CGSize?
        for i in 0..<total {
            guard let p = doc.page(at: i) else { continue }
            let d = PDFExtrasSupport.displaySize(of: p)
            let half = vertical ? CGSize(width: d.width / 2, height: d.height) : CGSize(width: d.width, height: d.height / 2)
            if firstSize == nil { firstSize = half }
        }
        guard let pageSize = firstSize,
              let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: pageSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var count = 0
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = PDFExtrasSupport.displaySize(of: page)
            let rects: [CGRect]
            if vertical {
                rects = [CGRect(x: 0, y: 0, width: disp.width / 2, height: disp.height),
                         CGRect(x: disp.width / 2, y: 0, width: disp.width / 2, height: disp.height)]
            } else {
                // PDF y 向上：阅读顺序从上到下，先输出上半页（y = h/2），再输出下半页（y = 0）
                rects = [CGRect(x: 0, y: disp.height / 2, width: disp.width, height: disp.height / 2),
                         CGRect(x: 0, y: 0, width: disp.width, height: disp.height / 2)]
            }
            for r in rects {
                var box = CGRect(origin: .zero, size: r.size)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                ctx.saveGState()
                ctx.clip(to: box)
                ctx.translateBy(x: -r.minX, y: -r.minY)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
                ctx.endPDFPage()
                count += 1
            }
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
        _ = count
    }

    // MARK: - CLI 参数解析辅助（无 UI / 无附加依赖，便于单元测试）

    /// 解析裁剪参数：`--rect x,y,w,h` 或 `--insets 10,10,10,10mm`，以及 `--mode box|hard`。
    public static func parseCropCLI(rect: String?, insets: String?, mode: String?,
                                    pageIndices: [Int]?, password: String? = nil) throws -> CropOptions {
        let m: CropMode
        switch (mode ?? "hard").lowercased() {
        case "box": m = .box
        case "hard": m = .hard
        default: throw PDFEngineError.unsupported("未知裁剪模式：\(mode ?? "")（可用：box | hard）")
        }
        if let insetsRaw = insets {
            guard let e = EdgeInsetsPt.parse(insetsRaw) else {
                throw PDFEngineError.invalidSelection("--insets 格式无效：\(insetsRaw)（示例：10mm 或 10,10,10,10mm）")
            }
            return CropOptions(rect: .zero, insets: e, pageIndices: pageIndices, mode: m)
        }
        guard let rectRaw = rect else {
            throw PDFEngineError.invalidSelection("需要 --rect x,y,w,h 或 --insets 10mm")
        }
        let p = rectRaw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 4 else {
            throw PDFEngineError.invalidSelection("--rect 格式无效：\(rectRaw)（示例：50,50,300,400）")
        }
        return CropOptions(rect: CGRect(x: p[0], y: p[1], width: p[2], height: p[3]),
                           pageIndices: pageIndices, mode: m)
    }

    /// 解析改尺寸参数：`--fit contain|cover|stretch|none`、`--align center|top-left|...`、`--orientation keep|portrait|landscape`、`--rotate 0|90|180|270`、`--margin`（mm/pt）。
    public static func parseResizeCLI(preset: PageSizePreset, customSize: CGSize?,
                                      fit: String?, align: String?, orientation: String?,
                                      margin: String?, rotate: String?, keepOrientation: Bool) throws -> ResizeOptions {
        let cm: ContentMode
        switch (fit ?? "contain").lowercased() {
        case "contain", "fit": cm = .contain
        case "cover", "fill": cm = .cover
        case "stretch": cm = .stretch
        case "none", "original": cm = .none
        default: throw PDFEngineError.unsupported("未知内容处理方式：\(fit ?? "")（可用：contain | cover | stretch | none）")
        }
        let al: ContentAlignment
        if let raw = align {
            guard let a = ContentAlignment.parse(raw) else {
                throw PDFEngineError.unsupported("未知对齐方式：\(raw)（示例：center | top-left | bottom-right）")
            }
            al = a
        } else {
            al = .center
        }
        let ori: ResizeOptions.Orientation?
        switch (orientation ?? "keep").lowercased() {
        case "keep", "auto": ori = nil
        case "portrait": ori = .portrait
        case "landscape": ori = .landscape
        default: throw PDFEngineError.unsupported("未知方向：\(orientation ?? "")（可用：keep | portrait | landscape）")
        }
        var marginPt: CGFloat = 0
        if let mRaw = margin {
            guard let v = LengthUnit.parsePoints(mRaw, defaultUnit: .pt) else {
                throw PDFEngineError.invalidSelection("--margin 格式无效：\(mRaw)")
            }
            marginPt = max(0, v)
        }
        var rotation = 0
        if let rRaw = rotate, let r = Int(rRaw) {
            rotation = (((r % 360) + 360) % 360)
            if !(rotation == 0 || rotation == 90 || rotation == 180 || rotation == 270) {
                throw PDFEngineError.invalidSelection("--rotate 仅支持 0 / 90 / 180 / 270")
            }
        }
        return ResizeOptions(targetPreset: preset, customSize: customSize, margin: marginPt,
                             keepOrientation: keepOrientation, orientation: ori,
                             contentMode: cm, alignment: al, overlayRotation: rotation)
    }

}
