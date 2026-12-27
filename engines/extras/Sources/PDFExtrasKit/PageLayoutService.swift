// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import PDFConvertKit
import CoreGraphics
import AppKit

// MARK: - 公共纸张几何（供 N 合 1 / 小册子 / 出血 / 发票拼版复用）

/// 印前标记绘制（裁切线 / 折线 / 套准十字 / 色标 / 页面信息）。
/// 与 #7 出血位共用；所有坐标由调用方以 pt 传入。
public enum MarkDrawer {

    public enum CropMarkStyle: String, CaseIterable, Sendable, Codable {
        case corner      // 四角 L 形短线
        case cornerAndMid // 四角 + 四边中点
        public var displayName: String { self == .corner ? "四角裁切线" : "四角 + 四边中点" }
    }

    /// 画裁切线（成品区之外，长度 3–5mm、线宽 0.25pt、100% K，不进入成品区）。
    /// - Parameters:
    ///   - trimRect: 成品区（输出页坐标系，pt）
    ///   - pageRect: 整张输出页（含标记区）
    ///   - length: 裁切线长度（pt，默认 3mm ≈ 8.5pt）
    ///   - offset: 裁切线距成品区的偏移（pt，默认 1.5mm ≈ 4.25pt）
    ///   - lineWidth: 线宽（pt，默认 0.25）
    public static func drawCropMarks(trimRect: CGRect, pageRect: CGRect, context ctx: CGContext,
                                     length: CGFloat = LengthUnit.mm.toPoints(3),
                                     offset: CGFloat = LengthUnit.mm.toPoints(1.5),
                                     lineWidth: CGFloat = 0.25,
                                     style: CropMarkStyle = .corner) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(lineWidth)
        let l = max(2, length)
        let o = max(0, offset)
        // 四角
        addCornerMarks(trimRect: trimRect, pageRect: pageRect, context: ctx, length: l, offset: o)
        if style == .cornerAndMid {
            let midX = trimRect.midX, midY = trimRect.midY
            // 上边中点竖直短线（在成品区外，向上）
            drawLine(ctx, CGPoint(x: midX, y: trimRect.maxY + o), CGPoint(x: midX, y: trimRect.maxY + o + l))
            drawLine(ctx, CGPoint(x: midX, y: trimRect.minY - o), CGPoint(x: midX, y: trimRect.minY - o - l))
            drawLine(ctx, CGPoint(x: trimRect.minX - o, y: midY), CGPoint(x: trimRect.minX - o - l, y: midY))
            drawLine(ctx, CGPoint(x: trimRect.maxX + o, y: midY), CGPoint(x: trimRect.maxX + o + l, y: midY))
        }
        ctx.restoreGState()
    }

    private static func addCornerMarks(trimRect: CGRect, pageRect: CGRect, context ctx: CGContext,
                                       length l: CGFloat, offset o: CGFloat) {
        // 左下
        drawLine(ctx, CGPoint(x: trimRect.minX - o, y: trimRect.minY), CGPoint(x: trimRect.minX - o - l, y: trimRect.minY))
        drawLine(ctx, CGPoint(x: trimRect.minX, y: trimRect.minY - o), CGPoint(x: trimRect.minX, y: trimRect.minY - o - l))
        // 右下
        drawLine(ctx, CGPoint(x: trimRect.maxX + o, y: trimRect.minY), CGPoint(x: trimRect.maxX + o + l, y: trimRect.minY))
        drawLine(ctx, CGPoint(x: trimRect.maxX, y: trimRect.minY - o), CGPoint(x: trimRect.maxX, y: trimRect.minY - o - l))
        // 左上
        drawLine(ctx, CGPoint(x: trimRect.minX - o, y: trimRect.maxY), CGPoint(x: trimRect.minX - o - l, y: trimRect.maxY))
        drawLine(ctx, CGPoint(x: trimRect.minX, y: trimRect.maxY + o), CGPoint(x: trimRect.minX, y: trimRect.maxY + o + l))
        // 右上
        drawLine(ctx, CGPoint(x: trimRect.maxX + o, y: trimRect.maxY), CGPoint(x: trimRect.maxX + o + l, y: trimRect.maxY))
        drawLine(ctx, CGPoint(x: trimRect.maxX, y: trimRect.maxY + o), CGPoint(x: trimRect.maxX, y: trimRect.maxY + o + l))
    }

    /// 画折线（虚线，位置给定 x / y 坐标，在整页/成品区内）。
    public static func drawFoldLines(verticalX: [CGFloat] = [], horizontalY: [CGFloat] = [],
                                     from: CGFloat, to: CGFloat, pageRect: CGRect,
                                     context ctx: CGContext, lineWidth: CGFloat = 0.25) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(lineWidth)
        ctx.setLineDash(phase: 0, lengths: [3, 2])
        for x in verticalX where x > pageRect.minX && x < pageRect.maxX {
            drawLine(ctx, CGPoint(x: x, y: from), CGPoint(x: x, y: to))
        }
        for y in horizontalY where y > pageRect.minY && y < pageRect.maxY {
            drawLine(ctx, CGPoint(x: pageRect.minX, y: y), CGPoint(x: pageRect.maxX, y: y))
        }
        ctx.restoreGState()
    }

    /// 画套准十字（圆 + 十字，可放在四角外侧）。
    public static func drawRegistrationMarks(centers: [CGPoint], radius: CGFloat = LengthUnit.mm.toPoints(2),
                                             lineWidth: CGFloat = 0.25, context ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(lineWidth)
        for c in centers {
            let r = max(2, radius)
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            drawLine(ctx, CGPoint(x: c.x - r * 1.4, y: c.y), CGPoint(x: c.x + r * 1.4, y: c.y))
            drawLine(ctx, CGPoint(x: c.x, y: c.y - r * 1.4), CGPoint(x: c.x, y: c.y + r * 1.4))
        }
        ctx.restoreGState()
    }

    /// 画色标条（CMYK 小色块，仅作标记，不改变文档色彩空间）。
    public static func drawColorBar(at origin: CGPoint, blockSize: CGFloat = LengthUnit.mm.toPoints(4),
                                    context ctx: CGContext) {
        let patches: [[CGFloat]] = [
            [0, 0, 0, 1], [1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0],
            [0, 0, 0, 0.5], [0, 0, 0, 0.25],
        ]
        ctx.saveGState()
        let cs = CGColorSpaceCreateDeviceCMYK()
        for (i, comps) in patches.enumerated() {
            if let color = CGColor(colorSpace: cs, components: comps) {
                ctx.setFillColor(color)
                ctx.fill(CGRect(x: origin.x + CGFloat(i) * blockSize, y: origin.y, width: blockSize, height: blockSize))
            }
        }
        ctx.restoreGState()
    }

    /// 画页面信息文字（文件名 / 页码 / 日期等）。
    public static func drawInfoText(_ text: String, at origin: CGPoint, fontSize: CGFloat = 7,
                                    context ctx: CGContext) {
        guard !text.isEmpty else { return }
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.black,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.saveGState()
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawLine(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint) {
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
    }
}

/// 公共纸张几何：输出纸张尺寸、边距/间距、网格格子矩形计算。
public struct SheetGeometry: Sendable, Equatable {
    public var paperSize: CGSize
    public var columns: Int
    public var rows: Int
    public var margin: CGFloat
    public var gap: CGFloat
    /// 行列排序：默认先左到右，再从上到下。
    public init(paperSize: CGSize, columns: Int, rows: Int, margin: CGFloat, gap: CGFloat) {
        self.paperSize = paperSize
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        self.margin = max(0, margin)
        self.gap = max(0, gap)
    }

    public var cellSize: CGSize {
        let w = (paperSize.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let h = (paperSize.height - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        return CGSize(width: max(1, w), height: max(1, h))
    }

    public var isValid: Bool {
        cellSize.width > 10 && cellSize.height > 10
    }

    /// 第 slot 个格子的矩形（从左到右、从上到下）。
    public func cellRect(slot: Int) -> CGRect {
        let col = slot % columns
        let rowFromTop = slot / columns
        let sz = cellSize
        let x = margin + CGFloat(col) * (sz.width + gap)
        let y = paperSize.height - margin - CGFloat(rowFromTop + 1) * sz.height - CGFloat(rowFromTop) * gap
        return CGRect(x: x, y: y, width: sz.width, height: sz.height)
    }

    /// 整页（输出纸）矩形。
    public var pageRect: CGRect { CGRect(origin: .zero, size: paperSize) }
}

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
            let media = userRectFull.intersection(currentMedia)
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
        // PDFKit 的 doc.write 会丢失原书签/大纲：先写出页面框，再把书签与元数据用 CGPDFContext 写回（保留 CropBox/MediaBox）
        let bookmarks = PDFDocumentReadBookmarks.read(from: doc)
        // 先把页面框写入文件（doc.write 保留 PDFKit 中页面的 /Rotate 等全部属性），再用 CGPDFContext 仅附加 Outline/元数据，不重绘页面内容。
        guard doc.write(to: outputURL) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        if !bookmarks.isEmpty {
            try appendOutlineToExistingPDF(pdfURL: outputURL, bookmarks: bookmarks)
        }
        progress?(1.0)
    }

    /// 在保留原页面内容流、页面框（MediaBox/CropBox/TrimBox/BleedBox/ArtBox）与 /Rotate 的前提下，
    /// 使用 CGPDFContext 逐页原样复制页面并附加原书签大纲（不重绘、不叠加 page.transform）。
    private static func appendOutlineToExistingPDF(pdfURL: URL, bookmarks: [BookmarkItem]) throws {
        guard let cgDoc = CGPDFDocument(pdfURL as CFURL) else {
            throw PDFEngineError.cannotOpen(pdfURL.lastPathComponent)
        }
        let total = cgDoc.numberOfPages
        guard total > 0, let first = cgDoc.page(at: 1) else { throw PDFEngineError.emptyDocument }
        var defaultBox = first.getBoxRect(.mediaBox)
        let tmp = pdfURL.deletingLastPathComponent()
            .appendingPathComponent(".gerbee-outline-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let ctx = CGContext(tmp as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(pdfURL.lastPathComponent)
        }
        func outlineDict(_ item: BookmarkItem) -> [CFString: Any] {
            let pageNum = max(1, min(total, item.pageIndex + 1))
            var d: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
            if !item.children.isEmpty { d[kCGPDFOutlineChildren] = item.children.map { outlineDict($0) } }
            return d
        }
        CGPDFContextSetOutline(ctx, [kCGPDFOutlineChildren: bookmarks.map { outlineDict($0) }] as CFDictionary)
        for i in 1...total {
            guard let page = cgDoc.page(at: i) else { continue }
            // CGPDFPage 的页面框始终是未旋转的 PDF 用户坐标（getBoxRect 已应用 CropBox 裁剪范围；MediaBox 为原始未旋转框）。
            // 输出页保持与输入页完全一致的 MediaBox 与 CropBox（未旋转坐标），并通过 CGPDFPageRenderer 按 /Rotate 方向绘制到显示尺寸画布，
            // 这样显示尺寸、比例、裁剪区域与旋转角都与输入页一致，而不会双重旋转。
            let media = page.getBoxRect(.mediaBox)
            let crop = page.getBoxRect(.cropBox)
            let trim = page.getBoxRect(.trimBox)
            let bleed = page.getBoxRect(.bleedBox)
            let art = page.getBoxRect(.artBox)
            let rot = CGPDFPageRenderer.normalizedRotation(Int(page.rotationAngle))
            let isRotated = rot == 90 || rot == 270
            // 输入页的 MediaBox 是未旋转的（例如 200x400），显示尺寸 400x200（旋转 90°）；
            // CGPDFPageRenderer.drawPage 需要 rect 尺寸为显示尺寸并自动套用 /Rotate，因此用显示尺寸绘制到未旋转的 MediaBox 上会产生错位，
            // 正确做法：在未旋转的 MediaBox 尺寸画布上用 page.transform 之外的方式——直接调用 CGPDFPageRenderer 使用「显示尺寸画布」，
            // 但输出页的 MediaBox 必须等于该显示尺寸（且不设置 /Rotate），这样页面视觉与输入页一致。
            let dispSize = CGPDFPageRenderer.displaySize(of: page)
            // 计算裁剪后的显示坐标框：crop 为未旋转坐标；旋转 90/270 时按显示坐标映射
            func displayRect(_ r: CGRect, inMedia m: CGRect) -> CGRect {
                let x0 = r.minX - m.minX, y0 = r.minY - m.minY
                switch rot {
                case 90:
                    // (x, y) -> (y, W - x)
                    return CGRect(x: y0, y: m.width - (x0 + r.width), width: r.height, height: r.width)
                case 180:
                    return CGRect(x: m.width - (x0 + r.width), y: m.height - (y0 + r.height), width: r.width, height: r.height)
                case 270:
                    // (x, y) -> (H - y, x)
                    return CGRect(x: m.height - (y0 + r.height), y: x0, width: r.height, height: r.width)
                default:
                    return CGRect(x: x0, y: y0, width: r.width, height: r.height)
                }
            }
            let dispMedia = CGRect(origin: .zero, size: dispSize)
            let dispCrop = displayRect(crop, inMedia: media)
            let dispTrim = displayRect(trim, inMedia: media)
            let dispBleed = displayRect(bleed, inMedia: media)
            let dispArt = displayRect(art, inMedia: media)
            var attrs: [String: Any] = [:]
            func put(_ r: CGRect, _ key: CFString) {
                var rr = r
                attrs[key as String] = NSData(bytes: &rr, length: MemoryLayout<CGRect>.size)
            }
            put(dispMedia, kCGPDFContextMediaBox)
            put(dispCrop, kCGPDFContextCropBox)
            put(dispTrim, kCGPDFContextTrimBox)
            put(dispBleed, kCGPDFContextBleedBox)
            put(dispArt, kCGPDFContextArtBox)
            ctx.beginPDFPage(attrs as CFDictionary)
            // 画布已按显示尺寸建立；使用 CGPDFPageRenderer.drawPage 自动应用 /Rotate，不再叠加 page.transform
            // 但由于 /Rotate=90 的原始 MediaBox 200x400，显示尺寸 400x200；CGPDFPageRenderer.drawPage 的 rect 应为显示尺寸 400x200，
            // 且输出页无 /Rotate，因此显示效果与输入页完全一致。
            CGPDFPageRenderer.drawPage(page, in: dispMedia, context: ctx)
            ctx.endPDFPage()
            _ = isRotated
        }
        ctx.closePDF()
        if FileManager.default.fileExists(atPath: pdfURL.path) {
            _ = try FileManager.default.replaceItemAt(pdfURL, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: pdfURL)
        }
    }

    /// 读取 PDFOutline 树为 BookmarkItem（独立实现，避免给 PDFExtrasKit 增加额外依赖）。
    private enum PDFDocumentReadBookmarks {
        static func read(from doc: PDFDocument) -> [BookmarkItem] {
            guard let root = doc.outlineRoot else { return [] }
            func walk(_ node: PDFOutline) -> [BookmarkItem] {
                var items: [BookmarkItem] = []
                for i in 0..<node.numberOfChildren {
                    guard let child = node.child(at: i) else { continue }
                    let pageIndex = child.destination?.page.map { doc.index(for: $0) } ?? 0
                    items.append(BookmarkItem(title: child.label ?? "", pageIndex: max(0, pageIndex),
                                                                  children: walk(child)))
                }
                return items
            }
            return walk(root)
        }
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
        /// 输出纸张尺寸（pt，纵向宽高；landscape 时交换）。默认 A4。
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
        /// 裁切线（在格子外/格内边缘？印前裁切线画在格子外侧）
        public var drawCropMarks: Bool
        /// 折线（小册子中心折线/分隔线）
        public var drawFoldLines: Bool
        /// 套准标记（四角/外侧）
        public var drawRegistration: Bool
        /// 自动旋转：页面与格子宽高比相反时旋转 90° 放入
        public var autoRotate: Bool
        /// 仅拼版指定页（0-based；nil 全部）
        public var pageIndices: [Int]?

        public init(columns: Int = 2, rows: Int = 2, paperSize: CGSize = CGSize(width: 595.28, height: 841.89),
                    landscape: Bool = false, gap: CGFloat = 8, margin: CGFloat = 24,
                    drawBorder: Bool = true, showPageNumbers: Bool = false,
                    drawCropMarks: Bool = false, drawFoldLines: Bool = false, drawRegistration: Bool = false,
                    autoRotate: Bool = false, pageIndices: [Int]? = nil) {
            self.columns = max(1, columns)
            self.rows = max(1, rows)
            self.paperSize = paperSize
            self.landscape = landscape
            self.gap = max(0, gap)
            self.margin = max(0, margin)
            self.drawBorder = drawBorder
            self.showPageNumbers = showPageNumbers
            self.drawCropMarks = drawCropMarks
            self.drawFoldLines = drawFoldLines
            self.drawRegistration = drawRegistration
            self.autoRotate = autoRotate
            self.pageIndices = pageIndices
        }

        public var perSheet: Int { max(1, columns * rows) }
    }

    /// N 合 1：把多页缩排到每张纸上（如 2×2 = 4 页/张），可加页框与页码。
    public static func nUp(url: URL, options: NUpOptions, outputURL: URL,
                           password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let orderedPages: [Int]
        if let indices = options.pageIndices {
            let valid = indices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            orderedPages = valid
        } else {
            orderedPages = Array(0..<total)
        }
        let cols = max(1, options.columns), rows = max(1, options.rows)
        let perSheet = cols * rows
        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        let geom = SheetGeometry(paperSize: sheetSize, columns: cols, rows: rows, margin: options.margin, gap: options.gap)
        guard geom.isValid else {
            throw PDFEngineError.invalidSelection("纸张过小或页边距/间距过大")
        }
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: sheetSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }

        var cursor = 0
        while cursor < orderedPages.count {
            var box = CGRect(origin: .zero, size: sheetSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            for slot in 0..<perSheet {
                let idx = cursor + slot
                guard idx < orderedPages.count, let page = doc.page(at: orderedPages[idx]) else { break }
                let cellRect = geom.cellRect(slot: slot)
                var rotation = 0
                if options.autoRotate {
                    let disp = PDFExtrasSupport.displaySize(of: page)
                    let pageLandscape = disp.width > disp.height
                    let cellLandscape = cellRect.width > cellRect.height
                    if pageLandscape != cellLandscape { rotation = 90 }
                }
                if rotation == 0 {
                    PDFExtrasSupport.drawPage(page, in: cellRect, context: ctx)
                } else {
                    drawPageTransformed(page, in: cellRect, context: ctx, contentMode: .contain, alignment: .center,
                                        overlayRotation: rotation, clipToRect: true)
                }
                if options.drawBorder {
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(cellRect.insetBy(dx: 0.25, dy: 0.25))
                }
                if options.drawCropMarks {
                    MarkDrawer.drawCropMarks(trimRect: cellRect, pageRect: box, context: ctx)
                }
                if options.showPageNumbers {
                    let label = NSAttributedString(string: "\(orderedPages[idx] + 1)", attributes: [
                        .font: NSFont.systemFont(ofSize: 8),
                        .foregroundColor: NSColor.gray,
                    ])
                    let line = CTLineCreateWithAttributedString(label)
                    let bounds = CTLineGetBoundsWithOptions(line, [])
                    ctx.textPosition = CGPoint(x: cellRect.midX - bounds.width / 2, y: max(2, cellRect.minY - 11))
                    CTLineDraw(line, ctx)
                }
            }
            if options.drawCropMarks || options.drawRegistration {
                let markRect = geom.pageRect
                let corners = [CGPoint(x: markRect.minX + 12, y: markRect.maxY - 12),
                               CGPoint(x: markRect.maxX - 12, y: markRect.maxY - 12),
                               CGPoint(x: markRect.minX + 12, y: markRect.minY + 12),
                               CGPoint(x: markRect.maxX - 12, y: markRect.minY + 12)]
                if options.drawRegistration {
                    MarkDrawer.drawRegistrationMarks(centers: corners, context: ctx)
                }
                _ = markRect
            }
            ctx.endPDFPage()
            cursor += perSheet
            progress?(Double(min(cursor, orderedPages.count)) / Double(orderedPages.count))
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
        public var drawBorder: Bool
        /// 每张纸页数：2（对折骑马钉，默认）或 4（四页/张：外侧对 + 内侧对）。
        public var pagesPerSheet: Int
        /// 仅拼版指定页（0-based；nil 全部）
        public var pageIndices: [Int]?
        /// 绘制中心折线 / 裁切线 / 套准
        public var drawFoldLine: Bool
        public var drawCropMarks: Bool
        public var drawRegistration: Bool
        /// 自动旋转页面以适配格子
        public var autoRotate: Bool

        public init(paperSize: CGSize = CGSize(width: 595.28, height: 841.89), landscape: Bool = true,
                    gap: CGFloat = 0, margin: CGFloat = 0, drawBorder: Bool = false,
                    pagesPerSheet: Int = 2, pageIndices: [Int]? = nil,
                    drawFoldLine: Bool = false, drawCropMarks: Bool = false,
                    drawRegistration: Bool = false, autoRotate: Bool = false) {
            self.paperSize = paperSize
            self.landscape = landscape
            self.gap = max(0, gap)
            self.margin = max(0, margin)
            self.drawBorder = drawBorder
            self.pagesPerSheet = pagesPerSheet == 4 ? 4 : 2
            self.pageIndices = pageIndices
            self.drawFoldLine = drawFoldLine
            self.drawCropMarks = drawCropMarks
            self.drawRegistration = drawRegistration
            self.autoRotate = autoRotate
        }
    }

    /// 计算小册子（骑马钉）每张纸的页序（元素为源页索引，nil 表示白页）。
    /// - 2 页/张：每张纸两列（左, 右）；8 页 → 正面 (8,1)、背面 (2,7)、(6,3)、(4,5)（0-based：7,0 / 1,6 / 5,2 / 3,4）。
    /// - 4 页/张：每张纸 2×2 格（左上, 右上, 左下, 右下），8 页 → [8,1,2,7,6,3,4,5]（0-based：7,0,1,6,5,2,3,4）。
    /// 返回按纸张顺序排列的槽位页索引数组（每张纸 pagesPerSheet 个槽位）。
    public static func bookletSheetSlots(sourcePageCount: Int, pagesPerSheet: Int) -> [[Int?]] {
        let padded: Int
        if pagesPerSheet == 4 { padded = ((sourcePageCount + 7) / 8) * 8 }
        else { padded = ((sourcePageCount + 3) / 4) * 4 }
        var slots: [[Int?]] = []
        if pagesPerSheet == 2 {
            var low = 0, high = padded - 1
            while low < high {
                // 正面：高页在左，低页在右
                slots.append([high < sourcePageCount ? high : nil, low < sourcePageCount ? low : nil])
                low += 1; high -= 1
                // 背面：低页在左，高页在右
                slots.append([low < sourcePageCount ? low : nil, high < sourcePageCount ? high : nil])
                low += 1; high -= 1
            }
            return slots
        }
        // 4 页/张（十字折 / 2×2）：每张物理纸正反两面共 8 个逻辑页，每面 2×2 四格：
        // 正面 [a, b, c, d]、背面 [e, f, g, h]；每张物理纸拆成 2 条各 4 槽的纸面条目。
        // 参考：padded=8 → 正面 [7,0,1,6]、背面 [5,2,3,4]（0-based），共 2 输出页。
        var sheetIndex = 0
        let sheetCount = padded / 8
        while sheetIndex < sheetCount {
            let base = sheetIndex * 4
            let a = padded - 1 - base
            let b = base
            let c = base + 1
            let d = padded - 2 - base
            let e = padded - 3 - base
            let f = base + 2
            let g = base + 3
            let h = padded - 4 - base
            let mapped = [a, b, c, d, e, f, g, h].map { ($0 >= 0 && $0 < sourcePageCount) ? $0 : nil }
            slots.append(Array(mapped[0..<4]))
            slots.append(Array(mapped[4..<8]))
            sheetIndex += 1
        }
        return slots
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
        let sourcePages: [Int]
        if let indices = options.pageIndices {
            let valid = indices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            sourcePages = valid
        } else {
            sourcePages = Array(0..<total)
        }
        let logical = sourcePages.count
        let perSheet = options.pagesPerSheet // 2 or 4
        let padded: Int
        if perSheet == 4 { padded = ((logical + 7) / 8) * 8 } else { padded = ((logical + 3) / 4) * 4 }
        // 按逻辑页序（sourcePages 映射）计算槽位
        func logicalPage(_ idx: Int?) -> Int? {
            guard let idx, idx >= 0, idx < logical else { return nil }
            return sourcePages[idx]
        }
        let rawSlots = bookletSheetSlots(sourcePageCount: logical, pagesPerSheet: perSheet)

        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: sheetSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        let margin = options.margin
        let gap = options.gap
        let cols = 2
        let rows = perSheet == 4 ? 2 : 1
        let geom = SheetGeometry(paperSize: sheetSize, columns: cols, rows: rows, margin: margin, gap: gap)
        guard geom.isValid else {
            throw PDFEngineError.invalidSelection("纸张过小或页边距/间距过大")
        }

        for (si, slots) in rawSlots.enumerated() {
            var box = CGRect(origin: .zero, size: sheetSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            for (slotIdx, slotPage) in slots.enumerated() {
                guard let sourceIdx = logicalPage(slotPage), let page = doc.page(at: sourceIdx), slotIdx < perSheet else { continue }
                let rect = geom.cellRect(slot: slotIdx)
                var rotation = 0
                if options.autoRotate {
                    let disp = PDFExtrasSupport.displaySize(of: page)
                    if (disp.width > disp.height) != (rect.width > rect.height) { rotation = 90 }
                }
                if rotation == 0 { PDFExtrasSupport.drawPage(page, in: rect, context: ctx) }
                else { drawPageTransformed(page, in: rect, context: ctx, contentMode: .contain, alignment: .center, overlayRotation: rotation, clipToRect: true) }
                if options.drawBorder {
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(rect.insetBy(dx: 0.25, dy: 0.25))
                }
                if options.drawCropMarks { MarkDrawer.drawCropMarks(trimRect: rect, pageRect: box, context: ctx) }
            }
            if options.drawFoldLine {
                // 对折线：2 页/张在中间垂直；4 页/张为横纵十字
                MarkDrawer.drawFoldLines(verticalX: [sheetSize.width / 2],
                                         horizontalY: perSheet == 4 ? [sheetSize.height / 2] : [],
                                         from: margin, to: sheetSize.height - margin, pageRect: box, context: ctx)
            }
            if options.drawRegistration {
                let corners = [CGPoint(x: 12, y: sheetSize.height - 12), CGPoint(x: sheetSize.width - 12, y: sheetSize.height - 12),
                               CGPoint(x: 12, y: 12), CGPoint(x: sheetSize.width - 12, y: 12)]
                MarkDrawer.drawRegistrationMarks(centers: corners, context: ctx)
            }
            ctx.endPDFPage()
            progress?(Double(si + 1) / Double(rawSlots.count))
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


    // MARK: - 纸张解析（mm 支持）

    /// 解析纸张尺寸字符串：`a4` / `a3` / `a5` / `letter` / `legal` / `210x297mm` / `595x842`。
    public static func parsePaperSize(_ raw: String) -> CGSize? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "a4": return CGSize(width: 595.28, height: 841.89)
        case "a3": return CGSize(width: 841.89, height: 1190.55)
        case "a5": return CGSize(width: 419.53, height: 595.28)
        case "letter": return CGSize(width: 612, height: 792)
        case "legal": return CGSize(width: 612, height: 1008)
        default:
            // 支持 210x297mm / 21x29.7cm / 8.5x11in / 595x842pt / 595x842
            var text = s
            var unit: LengthUnit = .pt
            // 解析形如 210x297mm（单位后缀在末尾）
            for (suffix, u) in [("mm", LengthUnit.mm), ("cm", .cm), ("in", .inch), ("pt", .pt)] {
                if text.hasSuffix(suffix) { unit = u; text = String(text.dropLast(suffix.count)); break }
            }
            let parts = text.split(whereSeparator: { $0 == "x" || $0 == "*" || $0 == "×" }).compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return CGSize(width: unit.toPoints(CGFloat(parts[0])), height: unit.toPoints(CGFloat(parts[1])))
        }
    }

}
