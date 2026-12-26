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

    public struct CropOptions: Sendable {
        /// 裁剪矩形（页面显示坐标系，pt；原点在显示页左下角）。
        /// nil 表示每页使用相同裁剪矩形；也可用 perPage 单独指定。
        public var rect: CGRect
        /// 仅裁剪指定页；nil 表示所有页。
        public var pageIndices: [Int]?

        public init(rect: CGRect, pageIndices: [Int]? = nil) {
            self.rect = rect
            self.pageIndices = pageIndices
        }
    }

    /// 按显示坐标裁剪页面，输出新 PDF（矢量保留，文字仍可搜索）。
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
        guard options.rect.width > 1, options.rect.height > 1 else {
            throw PDFEngineError.invalidSelection("裁剪区域宽高必须大于 1pt")
        }

        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: options.rect.size) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            if targetPages.contains(i) {
                let cropRect = options.rect
                let dst = CGRect(origin: .zero, size: cropRect.size)
                var box = dst
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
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

    public struct ResizeOptions: Sendable {
        public var targetPreset: PageSizePreset
        /// 自定义尺寸（pt，纵向宽高）；preset 为 .custom 时使用。
        public var customSize: CGSize?
        /// true：按目标尺寸等比缩放页面内容并居中（可加白边）；false：只把页面框改为目标尺寸，内容保持原始比例（可能被裁切）。
        public var scaleContent: Bool
        /// 对齐方式（页面内容对齐）。
        public var margin: CGFloat
        /// 是否把尺寸方向匹配每页原始方向（横向页继续横向）。
        public var keepOrientation: Bool
        /// 显式方向策略：nil 按 keepOrientation 逻辑；.landscape/.portrait 强制全部页面方向。
        public var orientation: Orientation?

        public enum Orientation: String, CaseIterable, Sendable, Codable {
            case portrait
            case landscape
        }

        public init(targetPreset: PageSizePreset = .a4, customSize: CGSize? = nil,
                    scaleContent: Bool = true, margin: CGFloat = 0, keepOrientation: Bool = true,
                    orientation: Orientation? = nil) {
            self.targetPreset = targetPreset
            self.customSize = customSize
            self.scaleContent = scaleContent
            self.margin = margin
            self.keepOrientation = keepOrientation
            self.orientation = orientation
        }
    }

    /// 修改页面尺寸（改纸型）：可选等比缩放内容或只改页面框。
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
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            if options.scaleContent {
                let inset = max(0, options.margin)
                let targetRect = CGRect(x: inset, y: inset,
                                        width: max(1, target.width - inset * 2),
                                        height: max(1, target.height - inset * 2))
                PDFExtrasSupport.drawPage(page, in: targetRect, context: ctx)
            } else {
                // 不缩放：仅以 1:1 绘制，超出部分裁掉，居中偏移
                let ox = (target.width - disp.width) / 2
                let oy = (target.height - disp.height) / 2
                ctx.saveGState()
                ctx.clip(to: box)
                ctx.translateBy(x: ox, y: oy)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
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
}
