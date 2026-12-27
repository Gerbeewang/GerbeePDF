// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// 打印纸张预设（纵向尺寸，单位 pt）。
public enum PrintPaper: String, CaseIterable, Sendable, Codable {
    case original
    case a4
    case a3
    case a5
    case letter
    case legal
    case custom

    public var displayName: String {
        switch self {
        case .original: return "保持页面原尺寸"
        case .a4: return "A4（210 × 297 mm）"
        case .a3: return "A3（297 × 420 mm）"
        case .a5: return "A5（148 × 210 mm）"
        case .letter: return "Letter（8.5 × 11 in）"
        case .legal: return "Legal（8.5 × 14 in）"
        case .custom: return "自定义尺寸"
        }
    }

    /// 纵向尺寸（pt）；nil 表示保持页面原尺寸 / 需外部提供 customSize。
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

    /// 解析 CLI 传入的纸型名称（`a4` / `a3` / `a5` / `letter` / `legal` / `595x842`）。
    public static func parse(_ raw: String) -> (paper: PrintPaper, customSize: CGSize?)? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "original", "same": return (.original, nil)
        case "a4": return (.a4, nil)
        case "a3": return (.a3, nil)
        case "a5": return (.a5, nil)
        case "letter": return (.letter, nil)
        case "legal": return (.legal, nil)
        default:
            let parts = s.split(whereSeparator: { $0 == "x" || $0 == "*" || $0 == "×" }).compactMap { Double($0) }
            guard parts.count == 2, parts[0] > 1, parts[1] > 1 else { return nil }
            return (.custom, CGSize(width: parts[0], height: parts[1]))
        }
    }
}

/// 打印四边页边距（pt）。
public struct PrintMargins: Sendable, Equatable, Codable {
    public var top: CGFloat
    public var bottom: CGFloat
    public var left: CGFloat
    public var right: CGFloat

    public init(top: CGFloat = 0, bottom: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0) {
        self.top = max(0, top)
        self.bottom = max(0, bottom)
        self.left = max(0, left)
        self.right = max(0, right)
    }

    public static let zero = PrintMargins()

    public static func uniform(_ value: CGFloat) -> PrintMargins {
        PrintMargins(top: value, bottom: value, left: value, right: value)
    }
}

/// 打印配置：页范围 + 缩放 + 纸张 / 方向 / 边距 / 份数 / 自动旋转。
/// 引擎与 App / CLI 共用，保证「另存为 PDF」与打印预览一致。
public struct PrintConfig: Sendable, Equatable, Codable {

    /// 打印缩放档位。
    public enum Scaling: String, CaseIterable, Sendable, Codable {
        case fitPage      // 适应纸张（整页等比缩放）
        case fitWidth     // 适应宽度（等比缩放到内容区宽度）
        case actualSize   // 实际大小 100%
        case custom       // 自定义百分比

        public var displayName: String {
            switch self {
            case .fitPage: return "适应纸张（整页等比缩放）"
            case .fitWidth: return "适应宽度"
            case .actualSize: return "实际大小（100%）"
            case .custom: return "自定义缩放"
            }
        }
    }

    /// 纸张方向。
    public enum Orientation: String, CaseIterable, Sendable, Codable {
        case auto       // 随页面方向
        case portrait   // 统一纵向
        case landscape  // 统一横向

        public var displayName: String {
            switch self {
            case .auto: return "自动（跟随页面）"
            case .portrait: return "纵向"
            case .landscape: return "横向"
            }
        }
    }

    /// 页码选择。
    public enum PageRange: Equatable, Sendable, Codable {
        case all
        case current(Int)
        case pages([Int])
        /// 文本形式，如 `1-3,5` / `all` / `current`。
        case custom(String)

        public var displayName: String {
            switch self {
            case .all: return "全部页面"
            case .current: return "当前页"
            case .pages(let p): return "选中 \(p.count) 页"
            case .custom(let s): return "自定义：\(s)"
            }
        }
    }

    public var pageRange: PageRange
    public var scaling: Scaling
    /// 自定义缩放百分比（如 80 表示 80%），仅 `scaling == .custom` 使用。
    public var customScalePercent: CGFloat
    public var paper: PrintPaper
    /// `paper == .custom` 时的纵向宽高（pt）。
    public var customPaperSize: CGSize?
    public var orientation: Orientation
    public var margins: PrintMargins
    public var copies: Int
    /// 页面方向与纸张方向不一致时自动旋转 90°。
    public var autoRotate: Bool

    public init(pageRange: PageRange = .all,
                scaling: Scaling = .fitPage,
                customScalePercent: CGFloat = 100,
                paper: PrintPaper = .original,
                customPaperSize: CGSize? = nil,
                orientation: Orientation = .auto,
                margins: PrintMargins = .zero,
                copies: Int = 1,
                autoRotate: Bool = true) {
        self.pageRange = pageRange
        self.scaling = scaling
        self.customScalePercent = max(5, min(customScalePercent, 500))
        self.paper = paper
        self.customPaperSize = customPaperSize
        self.orientation = orientation
        self.margins = margins
        self.copies = max(1, copies)
        self.autoRotate = autoRotate
    }

    public init() {
        self.init(pageRange: .all, scaling: .fitPage, customScalePercent: 100, paper: .original,
                  customPaperSize: nil, orientation: .auto, margins: .zero, copies: 1, autoRotate: true)
    }

    /// 解析 CLI / 文本框里的页码范围文本：`all` / `current` / `1-3,5`。
    /// - Parameters:
    ///   - raw: 文本
    ///   - currentPageIndex: 当前页（0-based）
    public static func parsePageRange(_ raw: String?, currentPageIndex: Int = 0) throws -> PageRange {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .all
        }
        let lower = raw.lowercased()
        if lower == "all" || lower == "全部" { return .all }
        if lower == "current" || lower == "当前页" || lower == "current-page" {
            return .current(currentPageIndex)
        }
        let groups = try PDFDocumentService.parsePageRanges(raw)
        return .pages(groups.flatMap { $0 })
    }
}

/// 单页打印布局结果（排版几何，供引擎渲染与 UI 预览共用）。
public struct PrintPageLayout: Sendable, Equatable {
    /// 输出页面尺寸（pt，已含方向与纸张）。
    public var pageSize: CGSize
    /// 内容绘制区域（页面尺寸减去页边距）。
    public var contentRect: CGRect
    /// 原页面显示尺寸。
    public var sourceSize: CGSize
    /// 页面内容相对输出页的变换矩阵（缩放 + 旋转 + 居中/对齐后的平移）。
    public var transform: CGAffineTransform
    /// 相对原页的缩放比例（1.0 = 100%）。
    public var scale: CGFloat
    /// 是否旋转了 90°。
    public var rotated: Bool
}

/// 打印准备服务：解析页范围、计算每页布局、生成「打印 / 另存为 PDF」用的输出 PDF。
/// 纯本地、不修改源文件；与系统打印共用同一套配置，确保屏幕预览、另存为 PDF 与打印结果一致。
public enum PrintPreparation {

    public struct Result: Sendable {
        public var outputURL: URL
        public var sourcePageCount: Int
        public var pageCount: Int
        /// 实际输出的源页索引（0-based）。
        public var sourcePages: [Int]
    }

    /// 根据页范围解析出有效页索引（0-based）。
    public static func resolvePages(total: Int, range: PrintConfig.PageRange) throws -> [Int] {
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        switch range {
        case .all:
            return Array(0..<total)
        case .current(let idx):
            guard idx >= 0, idx < total else { throw PDFEngineError.invalidPageIndex(idx) }
            return [idx]
        case .pages(let list):
            let valid = Array(Set(list.filter { $0 >= 0 && $0 < total })).sorted()
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            return valid
        case .custom(let text):
            let groups = try PDFDocumentService.parsePageRanges(text)
            let flat = groups.flatMap { $0 }
            let valid = Array(Set(flat.filter { $0 >= 0 && $0 < total })).sorted()
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("页码范围超出文档页数") }
            return valid
        }
    }

    /// 计算单页的打印布局。
    /// - Parameters:
    ///   - sourceSize: 原页面显示尺寸（已考虑 /Rotate）
    ///   - config: 打印配置
    public static func layout(sourceSize: CGSize, config: PrintConfig) -> PrintPageLayout {
        let src = CGSize(width: max(1, sourceSize.width), height: max(1, sourceSize.height))
        // 目标纸张尺寸
        var target: CGSize
        if config.paper == .original {
            target = src
        } else if config.paper == .custom, let custom = config.customPaperSize,
                  custom.width > 1, custom.height > 1 {
            target = config.paperOrientationApplied(size: custom, orientation: config.orientation, pageIsLandscape: src.width > src.height)
        } else if let portrait = config.paper.portraitSize {
            target = config.paperOrientationApplied(size: portrait, orientation: config.orientation, pageIsLandscape: src.width > src.height)
        } else {
            target = src
        }
        let margins = config.margins
        // 边距过大时收缩到至少保留 1pt 内容区
        var m = margins
        if m.left + m.right >= target.width - 1 {
            let half = max(0, (target.width - 1) / 2)
            m.left = min(m.left, half); m.right = min(m.right, half)
        }
        if m.top + m.bottom >= target.height - 1 {
            let half = max(0, (target.height - 1) / 2)
            m.top = min(m.top, half); m.bottom = min(m.bottom, half)
        }
        let contentRect = CGRect(x: m.left, y: m.bottom,
                                 width: max(1, target.width - m.left - m.right),
                                 height: max(1, target.height - m.top - m.bottom))

        let pageLandscape = src.width > src.height
        let contentLandscape = contentRect.width > contentRect.height
        var rotated = false
        if config.autoRotate, pageLandscape != contentLandscape {
            rotated = true
        }
        let effectiveSize = rotated ? CGSize(width: src.height, height: src.width) : src

        let scale: CGFloat
        switch config.scaling {
        case .fitPage:
            scale = min(contentRect.width / effectiveSize.width, contentRect.height / effectiveSize.height)
        case .fitWidth:
            scale = contentRect.width / effectiveSize.width
        case .actualSize:
            scale = 1.0
        case .custom:
            scale = max(0.05, min(config.customScalePercent / 100.0, 5.0))
        }

        // 旋转页排版：返回把「页面显示坐标（原点左下，宽 src.width 高 src.height）」映射到输出页坐标的矩阵。
        // 先缩放到中心原点 → 可选顺时针旋转 90° → 放到内容区左上对齐 / 居中。
        // 旋转后落到输出页上的实际宽高：未旋转为 src*scale，旋转时为交换后的宽高*scale
        let drawnW = (rotated ? src.height : src.width) * scale
        let drawnH = (rotated ? src.width : src.height) * scale
        // fitWidth 允许纵向溢出：顶部对齐，避免内容被裁掉上半截；其余居中并顶部对齐（超出时裁底部）。
        let ox = contentRect.minX + max(0, (contentRect.width - drawnW) / 2)
        let oy: CGFloat
        if drawnH <= contentRect.height {
            oy = contentRect.minY + (contentRect.height - drawnH) / 2
        } else {
            // 纵向溢出：对齐内容区顶部（阅读顺序从上往下，保证标题/首行可见）
            oy = contentRect.maxY - drawnH
        }

        // 页面显示坐标（原点左下，宽 src.width 高 src.height）→ 输出页坐标。
        // 注意：CGPDFContext 的 CTM 原点在输出页左下，页面绘制时同样按左下原点，
        // 因此只做「平移到中心 → 旋转 → 缩放 → 平移到目标中心」的顺序组合。
        let centerX = ox + drawnW / 2
        let centerY = oy + drawnH / 2
        var transform = CGAffineTransform.identity
        transform = transform.translatedBy(x: centerX, y: centerY)
        if rotated { transform = transform.rotated(by: -.pi / 2) }
        transform = transform.scaledBy(x: scale, y: scale)
        transform = transform.translatedBy(x: -src.width / 2, y: -src.height / 2)

        return PrintPageLayout(pageSize: target, contentRect: contentRect,
                               sourceSize: src, transform: transform,
                               scale: scale, rotated: rotated)
    }

    /// 生成打印输出 PDF（应用页范围、纸张、方向、边距、缩放三档与自动旋转）。
    public static func preparePDF(url: URL, config: PrintConfig, outputURL: URL,
                                  password: String? = nil,
                                  progress: ProgressHandler? = nil) throws -> Result {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let pages = try resolvePages(total: total, range: config.pageRange)
        guard let firstPage = doc.page(at: pages[0]) else { throw PDFEngineError.emptyDocument }
        let firstLayout = layout(sourceSize: displaySize(of: firstPage), config: config)
        guard let ctx = PDFExtrasSupportBridge.beginPDFContext(at: outputURL, pageSize: firstLayout.pageSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        for (n, idx) in pages.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let layout = layout(sourceSize: displaySize(of: page), config: config)
            var box = CGRect(origin: .zero, size: layout.pageSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            ctx.saveGState()
            ctx.clip(to: layout.contentRect)
            ctx.concatenate(layout.transform)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            ctx.endPDFPage()
            progress?(Double(n + 1) / Double(pages.count))
        }
        ctx.closePDF()
        progress?(1.0)
        return Result(outputURL: outputURL, sourcePageCount: total, pageCount: pages.count, sourcePages: pages)
    }

    /// 页面显示尺寸（已考虑 /Rotate 与 MediaBox 原点归一化）。
    public static func displaySize(of page: PDFPage) -> CGSize {
        let b = page.bounds(for: .mediaBox)
        let r = b.applying(page.transform(for: .mediaBox))
        return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
    }
}

private extension PrintConfig {
    func paperOrientationApplied(size: CGSize, orientation: Orientation, pageIsLandscape: Bool) -> CGSize {
        // `portraitSize` 约定为纵向尺寸（宽 <= 高）；自定义尺寸尊重用户输入的宽高。
        let isWideInput = size.width > size.height
        let portrait = isWideInput ? CGSize(width: size.height, height: size.width) : size
        let landscape = CGSize(width: portrait.height, height: portrait.width)
        switch orientation {
        case .portrait: return portrait
        case .landscape: return landscape
        case .auto: return pageIsLandscape ? landscape : portrait
        }
    }
}

/// 轻量桥接：避免 PDFCoreKit 直接依赖 PDFExtrasKit（后者依赖本模块）。
private enum PDFExtrasSupportBridge {
    static func beginPDFContext(at url: URL, pageSize: CGSize) -> CGContext? {
        var box = CGRect(origin: .zero, size: pageSize)
        return CGContext(url as CFURL, mediaBox: &box, nil)
    }
}


/// CLI 参数解析辅助：把 `print` 子命令的 --fit / --paper / --margins / --copies 等参数转为 PrintConfig。
/// 抽到 PDFCoreKit 便于单元测试直接覆盖，不触发任何真实打印。
public enum PrintCLIArguments {

    public struct Parsed: Sendable, Equatable {
        public var config: PrintConfig
        public var silent: Bool
        public var printerName: String?
    }

    public static func parse(pageRange: String?,
                             fit: String? = nil,
                             scale: String? = nil,
                             paper: String? = nil,
                             margins: String? = nil,
                             copies: String? = nil,
                             orientation: String? = nil,
                             autoRotate: Bool = true,
                             silent: Bool = false,
                             printerName: String? = nil) throws -> Parsed {
        let range = try PrintConfig.parsePageRange(pageRange)
        let scaling: PrintConfig.Scaling
        switch (fit ?? "fit").lowercased() {
        case "fit", "page", "fitpage": scaling = .fitPage
        case "width", "fitwidth": scaling = .fitWidth
        case "actual", "none": scaling = .actualSize
        case "custom": scaling = .custom
        default:
            throw PDFEngineError.unsupported("未知缩放档位：\(fit ?? "")（可用：fit | width | actual | custom）")
        }
        var parsedPaper: PrintPaper = .original
        var customPaper: CGSize?
        if let raw = paper {
            guard let p = PrintPaper.parse(raw) else {
                throw PDFEngineError.unsupported("未知纸张：\(raw)（示例：a4 / letter / 595x842）")
            }
            parsedPaper = p.paper
            customPaper = p.customSize
        }
        var m = PrintMargins.zero
        if let raw = margins {
            let vals = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if vals.count == 4 {
                m = PrintMargins(top: vals[0], bottom: vals[1], left: vals[2], right: vals[3])
            } else if vals.count == 1 {
                m = PrintMargins.uniform(vals[0])
            } else {
                throw PDFEngineError.invalidSelection("--margins 需要 1 个或 4 个数值（top,bottom,left,right，单位 pt）")
            }
        }
        let orient: PrintConfig.Orientation
        switch (orientation ?? "auto").lowercased() {
        case "portrait": orient = .portrait
        case "landscape": orient = .landscape
        default: orient = .auto
        }
        let copyCount = max(1, Int(copies ?? "1") ?? 1)
        let config = PrintConfig(pageRange: range, scaling: scaling,
                                 customScalePercent: CGFloat(Double(scale ?? "100") ?? 100),
                                 paper: parsedPaper, customPaperSize: customPaper,
                                 orientation: orient, margins: m, copies: copyCount,
                                 autoRotate: autoRotate)
        return Parsed(config: config, silent: silent, printerName: printerName)
    }
}
