// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import CoreText
import AppKit
import PDFKit

/// #7 出血位与裁切线：把页面内容向外扩出血（3mm/5mm 等），在出血区外侧绘制裁切线 / 折线 / 套准 /
/// 色标 / 页面信息，并写入 MediaBox / TrimBox / BleedBox。
///
/// 三种出血填充方式：
/// - `edgeExtend`：取原页边缘条带向外拉伸（适合纯色/渐变边）
/// - `scaleOverflow`：把原页整体等比放大到出血尺寸后居中裁切（适合满版图）
/// - `white`：出血区留白（适合已有足够留白的设计）
public enum BleedService {

    public enum Mode: String, CaseIterable, Sendable, Codable {
        case extend     // 扩出血：页面尺寸 = 成品 + 2×bleed（+ 可选标记区）
        case marksOnly  // 只加标记：页面尺寸 = 成品 + 2×(bleed+标记区)，成品区内容不动

        public var displayName: String {
            switch self {
            case .extend: return "扩出血（内容延伸到出血位）"
            case .marksOnly: return "只加标记（不改成品尺寸，四周留白画标记）"
            }
        }
    }

    public enum FillMode: String, CaseIterable, Sendable, Codable {
        case edgeExtend
        case scaleOverflow
        case white

        public var displayName: String {
            switch self {
            case .edgeExtend: return "边缘延展（适合纯色/渐变边）"
            case .scaleOverflow: return "放大裁切（适合满版图）"
            case .white: return "留白"
            }
        }
    }

    public struct MarkOptions: Sendable {
        public var cropMarks: Bool
        public var foldLines: Bool
        public var registration: Bool
        public var colorBar: Bool
        public var infoText: Bool
        /// 折线位置（距左/上 mm，相对成品区）
        public var foldAtMM: [CGFloat]

        public init(cropMarks: Bool = true, foldLines: Bool = false, registration: Bool = false,
                    colorBar: Bool = false, infoText: Bool = false, foldAtMM: [CGFloat] = []) {
            self.cropMarks = cropMarks
            self.foldLines = foldLines
            self.registration = registration
            self.colorBar = colorBar
            self.infoText = infoText
            self.foldAtMM = foldAtMM
        }
    }

    public struct Options: Sendable {
        /// 出血宽度（pt）。默认 3mm。
        public var bleed: CGFloat
        public var mode: Mode
        public var fillMode: FillMode
        public var marks: MarkOptions
        /// 标记区宽度（pt，仅 marksOnly 模式 / 或 extend 模式额外留标记区）
        public var markArea: CGFloat

        public init(bleed: CGFloat = LengthUnit.mm.toPoints(3), mode: Mode = .extend,
                    fillMode: FillMode = .edgeExtend, marks: MarkOptions = MarkOptions(),
                    markArea: CGFloat = LengthUnit.mm.toPoints(5)) {
            self.bleed = max(0, bleed)
            self.mode = mode
            self.fillMode = fillMode
            self.marks = marks
            self.markArea = max(0, markArea)
        }

        /// 是否需要绘制任何印前标记。
        public var hasAnyMark: Bool {
            marks.cropMarks || marks.foldLines || marks.registration || marks.colorBar || marks.infoText
        }
    }

    public struct Result: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        public var trimBox: CGRect
        public var bleedBox: CGRect
        public var mediaBox: CGRect
    }

    /// 标记区下限：裁切线的起始偏移（1.5mm）加上标记长度（至少 3mm），再留 0.5mm 安全边。
    public static let minimumMarkArea: CGFloat = LengthUnit.mm.toPoints(5)

    /// 裁切线参数：起始偏移 1.5mm、长度尽量 4mm，并保证完全落在标记区（MediaBox）之内。
    public static func cropMarkMetrics(markArea: CGFloat) -> (offset: CGFloat, length: CGFloat) {
        let offset = min(LengthUnit.mm.toPoints(1.5), max(0, markArea * 0.3))
        let length = max(0, min(LengthUnit.mm.toPoints(4), markArea - offset - LengthUnit.mm.toPoints(0.5)))
        return (offset, length)
    }

    /// 计算页面几何：输出 MediaBox、TrimBox、BleedBox（pt，相对页面左下原点）。
    /// - extend：页面 = 成品 + 2×出血；若需要绘制裁切线等标记，则再在出血外增加标记区（至少 5mm），
    ///   保证标记落在 MediaBox 内且不进入成品区/出血区。
    /// - marksOnly：页面 = 成品 + 2×标记区，成品区内容不动。
    public static func layout(trimSize: CGSize, options: Options) -> (media: CGRect, bleedBox: CGRect, trimBox: CGRect) {
        switch options.mode {
        case .extend:
            let b = options.bleed
            let markMargin = options.hasAnyMark ? max(options.markArea, minimumMarkArea) : 0
            let margin = b + markMargin
            let mediaSize = CGSize(width: trimSize.width + margin * 2, height: trimSize.height + margin * 2)
            let media = CGRect(origin: .zero, size: mediaSize)
            let bleedBox = CGRect(x: markMargin, y: markMargin,
                                  width: trimSize.width + b * 2, height: trimSize.height + b * 2)
            let trimBox = CGRect(x: margin, y: margin, width: trimSize.width, height: trimSize.height)
            return (media, bleedBox, trimBox)
        case .marksOnly:
            let b = options.bleed
            // 需要画标记时，标记区（出血框之外）至少留 5mm，保证裁切线完整落在 MediaBox 内且不进入出血区
            let areaFinal = options.hasAnyMark ? max(options.markArea, b + minimumMarkArea) : max(options.markArea, b)
            let mediaSize = CGSize(width: trimSize.width + areaFinal * 2, height: trimSize.height + areaFinal * 2)
            let media = CGRect(origin: .zero, size: mediaSize)
            let trimBox = CGRect(x: areaFinal, y: areaFinal, width: trimSize.width, height: trimSize.height)
            // 出血框 = 成品区（仅加标记时无额外出血）；若指定了 bleed，则出血框取成品外扩 bleed
            let bleedBox = b > 0
                ? CGRect(x: areaFinal - b, y: areaFinal - b, width: trimSize.width + b * 2, height: trimSize.height + b * 2)
                : trimBox
            return (media, bleedBox, trimBox)
        }
    }

    /// 处理整本 PDF：扩出血 + 标记 + 写入 TrimBox/BleedBox。
    public static func apply(url: URL, outputURL: URL, options: Options = Options(),
                             password: String? = nil, progress: ProgressHandler? = nil) throws -> Result {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstTrim = BleedPageSupport.displaySize(of: first)
        let firstLayout = layout(trimSize: firstTrim, options: options)
        guard let ctx = BleedPageSupport.beginPDFContext(at: outputURL, pageSize: firstLayout.media.size) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        let fm = FileManager.default
        let baseName = url.deletingPathExtension().lastPathComponent
        let dateStr = {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
        }()
        for i in 0..<total {
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let trim = BleedPageSupport.displaySize(of: page)
                let geo = layout(trimSize: trim, options: options)
                var media = geo.media
                let trimBox = geo.trimBox
                let bleedBox = geo.bleedBox
                let mediaData = NSData(bytes: &media, length: MemoryLayout<CGRect>.size)
                var attrs: [String: Any] = [kCGPDFContextMediaBox as String: mediaData]
                var tb = trimBox
                let trimData = NSData(bytes: &tb, length: MemoryLayout<CGRect>.size)
                attrs[kCGPDFContextTrimBox as String] = trimData
                var bb = bleedBox
                let bleedData = NSData(bytes: &bb, length: MemoryLayout<CGRect>.size)
                attrs[kCGPDFContextBleedBox as String] = bleedData
                ctx.beginPDFPage(attrs as CFDictionary)
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(media)

                // 1) 绘制页面内容到成品区 / 出血区
                switch options.mode {
                case .extend:
                    drawExtended(page: page, trimBox: trimBox, media: media, fillMode: options.fillMode,
                                 bleed: options.bleed, context: ctx)
                case .marksOnly:
                    ctx.saveGState()
                    ctx.clip(to: trimBox)
                    ctx.translateBy(x: trimBox.minX, y: trimBox.minY)
                    BleedPageSupport.drawPage(page, in: CGRect(origin: .zero, size: trim), context: ctx)
                    ctx.restoreGState()
                }

                // 2) 绘制标记（位于成品区外）
                let trimBoxForMarks = trimBox
                // 标记区：extend 模式位于出血区之外；marksOnly 模式为成品区外的标记区
                // 标记区宽度：extend 模式为出血区外侧的留白；marksOnly 模式为出血框外侧的留白
                let markArea = max(0, trimBox.minX - options.bleed)
                let metrics = cropMarkMetrics(markArea: markArea)
                let markOffset = options.bleed + metrics.offset
                if options.marks.cropMarks {
                    // 复用公共 MarkDrawer 逻辑（裁切线不进入成品区）
                    drawCropMarks(trimRect: trimBoxForMarks, pageRect: media, context: ctx,
                                  length: metrics.length, offset: markOffset, lineWidth: 0.25)
                }
                if options.marks.foldLines {
                    let vx = options.marks.foldAtMM.map { trimBox.minX + LengthUnit.mm.toPoints($0) }
                    drawFoldLines(verticalX: vx, pageRect: media, trimBox: trimBox, context: ctx)
                }
                if options.marks.registration {
                    let centers = [
                        CGPoint(x: 10, y: 10), CGPoint(x: media.maxX - 10, y: 10),
                        CGPoint(x: 10, y: media.maxY - 10), CGPoint(x: media.maxX - 10, y: media.maxY - 10),
                    ]
                    drawRegistration(centers: centers, context: ctx)
                }
                if options.marks.colorBar {
                    drawColorBar(at: CGPoint(x: trimBox.minX, y: 2), blockSize: 8, context: ctx)
                }
                if options.marks.infoText {
                    let info = "\(baseName) · 第 \(i + 1)/\(total) 页 · \(dateStr)"
                    drawInfoText(info, at: CGPoint(x: trimBox.minX, y: media.maxY - 10), fontSize: 6, context: ctx)
                }
                ctx.endPDFPage()
                progress?(Double(i + 1) / Double(total))
            }
        }
        ctx.closePDF()
        progress?(1.0)
        _ = fm
        return Result(outputURL: outputURL, pageCount: total, trimBox: firstLayout.trimBox,
                      bleedBox: firstLayout.bleedBox, mediaBox: firstLayout.media)
    }

    // MARK: - 出血内容绘制

    private static func drawExtended(page: PDFPage, trimBox: CGRect, media: CGRect, fillMode: FillMode,
                                     bleed: CGFloat, context ctx: CGContext) {
        let trimSize = trimBox.size
        switch fillMode {
        case .white:
            // 出血区留白：仅把原页内容绘制到成品区（1:1）
            ctx.saveGState()
            ctx.clip(to: trimBox)
            ctx.translateBy(x: trimBox.minX, y: trimBox.minY)
            BleedPageSupport.drawPage(page, in: CGRect(origin: .zero, size: trimSize), context: ctx)
            ctx.restoreGState()
        case .scaleOverflow:
            // 放大裁切：等比放大到覆盖整个 bleedBox（含出血，不含标记区）并居中，避免正文图素溢入裁切线/色标区
            let bleedBox = CGRect(x: trimBox.minX - bleed, y: trimBox.minY - bleed,
                                  width: trimSize.width + bleed * 2, height: trimSize.height + bleed * 2)
            let s = max(bleedBox.width / trimSize.width, bleedBox.height / trimSize.height)
            let w = trimSize.width * s, h = trimSize.height * s
            let dst = CGRect(x: bleedBox.midX - w / 2, y: bleedBox.midY - h / 2, width: w, height: h)
            ctx.saveGState()
            ctx.clip(to: bleedBox)
            BleedPageSupport.drawPage(page, in: dst, context: ctx)
            ctx.restoreGState()
        case .edgeExtend:
            // 边缘延展：先把原页 1:1 绘制到成品区，再把四条边渲染成薄条带拉伸到出血区。
            // 低成本实现：将原页渲染为位图，取边缘 1px 条带绘制到四条出血带；成品区仍保持矢量绘制。
            ctx.saveGState()
            ctx.clip(to: trimBox)
            ctx.translateBy(x: trimBox.minX, y: trimBox.minY)
            BleedPageSupport.drawPage(page, in: CGRect(origin: .zero, size: trimSize), context: ctx)
            ctx.restoreGState()
            guard bleed > 0, let cg = BleedPageSupport.renderEdges(page: page, scale: 2.0) else { return }
            let w = cg.width, h = cg.height
            guard w > 1, h > 1 else { return }
            let leftStrip = cg.cropping(to: CGRect(x: 0, y: 0, width: 1, height: h))
            let rightStrip = cg.cropping(to: CGRect(x: w - 1, y: 0, width: 1, height: h))
            let bottomStrip = cg.cropping(to: CGRect(x: 0, y: h - 1, width: w, height: 1))
            let topStrip = cg.cropping(to: CGRect(x: 0, y: 0, width: w, height: 1))
            // 注意 CGImage 坐标（左上原点）：bottom 行 = y=h-1，top 行 = y=0
            ctx.saveGState()
            let leftX = trimBox.minX - bleed
            let rightX = trimBox.maxX
            let bottomY = trimBox.minY - bleed
            let topY = trimBox.maxY
            if let l = leftStrip {
                ctx.draw(l, in: CGRect(x: leftX, y: trimBox.minY, width: bleed, height: trimSize.height))
            }
            if let r = rightStrip {
                ctx.draw(r, in: CGRect(x: rightX, y: trimBox.minY, width: bleed, height: trimSize.height))
            }
            if let b = bottomStrip {
                ctx.draw(b, in: CGRect(x: trimBox.minX, y: bottomY, width: trimSize.width, height: bleed))
            }
            if let t = topStrip {
                ctx.draw(t, in: CGRect(x: trimBox.minX, y: topY, width: trimSize.width, height: bleed))
            }
            // 四角：用角像素拉伸，紧贴 trim 四角并落在出血区内
            if let cornerBL = cg.cropping(to: CGRect(x: 0, y: h - 1, width: 1, height: 1)) {
                ctx.draw(cornerBL, in: CGRect(x: leftX, y: bottomY, width: bleed, height: bleed))
            }
            if let cornerBR = cg.cropping(to: CGRect(x: w - 1, y: h - 1, width: 1, height: 1)) {
                ctx.draw(cornerBR, in: CGRect(x: rightX, y: bottomY, width: bleed, height: bleed))
            }
            if let cornerTL = cg.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)) {
                ctx.draw(cornerTL, in: CGRect(x: leftX, y: topY, width: bleed, height: bleed))
            }
            if let cornerTR = cg.cropping(to: CGRect(x: w - 1, y: 0, width: 1, height: 1)) {
                ctx.draw(cornerTR, in: CGRect(x: rightX, y: topY, width: bleed, height: bleed))
            }
            ctx.restoreGState()
        }
    }

    // MARK: - 标记绘制

    static func drawCropMarks(trimRect: CGRect, pageRect: CGRect, context ctx: CGContext,
                              length: CGFloat, offset: CGFloat, lineWidth: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(lineWidth)
        let l = max(2, length), o = max(0, offset)
        func line(_ a: CGPoint, _ b: CGPoint) {
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
        }
        // 左下
        line(CGPoint(x: trimRect.minX - o, y: trimRect.minY), CGPoint(x: trimRect.minX - o - l, y: trimRect.minY))
        line(CGPoint(x: trimRect.minX, y: trimRect.minY - o), CGPoint(x: trimRect.minX, y: trimRect.minY - o - l))
        // 右下
        line(CGPoint(x: trimRect.maxX + o, y: trimRect.minY), CGPoint(x: trimRect.maxX + o + l, y: trimRect.minY))
        line(CGPoint(x: trimRect.maxX, y: trimRect.minY - o), CGPoint(x: trimRect.maxX, y: trimRect.minY - o - l))
        // 左上
        line(CGPoint(x: trimRect.minX - o, y: trimRect.maxY), CGPoint(x: trimRect.minX - o - l, y: trimRect.maxY))
        line(CGPoint(x: trimRect.minX, y: trimRect.maxY + o), CGPoint(x: trimRect.minX, y: trimRect.maxY + o + l))
        // 右上
        line(CGPoint(x: trimRect.maxX + o, y: trimRect.maxY), CGPoint(x: trimRect.maxX + o + l, y: trimRect.maxY))
        line(CGPoint(x: trimRect.maxX, y: trimRect.maxY + o), CGPoint(x: trimRect.maxX, y: trimRect.maxY + o + l))
        ctx.restoreGState()
    }

    static func drawFoldLines(verticalX: [CGFloat], pageRect: CGRect, trimBox: CGRect, context ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(0.25)
        ctx.setLineDash(phase: 0, lengths: [3, 2])
        for x in verticalX where x > pageRect.minX && x < pageRect.maxX {
            ctx.move(to: CGPoint(x: x, y: pageRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: pageRect.maxY))
            ctx.strokePath()
        }
        ctx.restoreGState()
        _ = trimBox
    }

    static func drawRegistration(centers: [CGPoint], context ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(0.25)
        for c in centers {
            let r: CGFloat = 5
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.move(to: CGPoint(x: c.x - r * 1.4, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + r * 1.4, y: c.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y - r * 1.4)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + r * 1.4))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    static func drawColorBar(at origin: CGPoint, blockSize: CGFloat, context ctx: CGContext) {
        let patches: [[CGFloat]] = [[0,0,0,1],[1,0,0,0],[0,1,0,0],[0,0,1,0],[0,0,0,0.5],[0,0,0,0.25]]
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

    static func drawInfoText(_ text: String, at origin: CGPoint, fontSize: CGFloat, context ctx: CGContext) {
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

    // MARK: - CLI 参数解析

    public static func parseCLI(bleed: String?, mode: String?, fill: String?, marks: String?,
                                foldAt: String?) throws -> Options {
        let bleedPt = bleed.flatMap { LengthUnit.parsePoints($0, defaultUnit: .mm) } ?? LengthUnit.mm.toPoints(3)
        let modeValue: Mode
        switch (mode ?? "extend").lowercased() {
        case "marks", "marksonly", "marks-only": modeValue = .marksOnly
        default: modeValue = .extend
        }
        let fillValue: FillMode
        switch (fill ?? "edge").lowercased() {
        case "scale", "scaleoverflow", "scale-overflow": fillValue = .scaleOverflow
        case "white": fillValue = .white
        default: fillValue = .edgeExtend
        }
        let markList = (marks ?? "crop").lowercased().split(whereSeparator: { ",，;；".contains($0) }).map(String.init)
        var m = MarkOptions()
        if marks != nil {
            m = MarkOptions(cropMarks: markList.contains("crop"), foldLines: markList.contains("fold"),
                            registration: markList.contains("register") || markList.contains("registration") || markList.contains("reg"),
                            colorBar: markList.contains("colorbar"), infoText: markList.contains("info"),
                            foldAtMM: [])
        }
        if let foldAt {
            m.foldAtMM = foldAt.split(separator: ",").compactMap { raw in
                let s = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "mm", with: "")
                return Double(s).map { CGFloat($0) }
            }
            m.foldLines = true
        }
        return Options(bleed: bleedPt, mode: modeValue, fillMode: fillValue, marks: m)
    }
}

/// 轻量桥接：避免 PDFCoreKit 依赖 PDFExtrasKit（BleedService 在 PDFCoreKit 中供全端复用）。
enum BleedPageSupport {
    static func beginPDFContext(at url: URL, pageSize: CGSize) -> CGContext? {
        var box = CGRect(origin: .zero, size: pageSize)
        return CGContext(url as CFURL, mediaBox: &box, nil)
    }

    static func displaySize(of page: PDFPage) -> CGSize {
        let b = page.bounds(for: .mediaBox)
        let r = b.applying(page.transform(for: .mediaBox))
        return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
    }

    /// 把页面等比绘制到 rect（保留矢量与旋转）。
    static func drawPage(_ page: PDFPage, in rect: CGRect, context ctx: CGContext) {
        let disp = displaySize(of: page)
        guard disp.width > 0, disp.height > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / disp.width, rect.height / disp.height)
        let w = disp.width * scale, h = disp.height * scale
        let ox = rect.midX - w / 2, oy = rect.midY - h / 2
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: ox, y: oy)
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
    }

    /// 渲染页面位图（用于取边缘条带做 edge-extend）。
    static func renderEdges(page: PDFPage, scale: CGFloat) -> CGImage? {
        let disp = displaySize(of: page)
        let w = max(1, Int((disp.width * scale).rounded()))
        let h = max(1, Int((disp.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }
}
