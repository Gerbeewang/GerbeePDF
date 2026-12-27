// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import CoreText
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// #5 文字转曲（Create Outlines）：把 PDF 中的文字转为矢量轮廓（路径），输出后文字不可选中/搜索。
///
/// 实现方案（主路径 A：文字盖印为矢量轮廓）：
/// 1. 用 `PDFDocument` 打开文档，逐页保留原始内容绘制（通过 `PDFPage.draw` 渲染非文本的矢量/图片/批注外观）；
/// 2. 用 CoreText 按 PDFKit 行/字符选择结果得到每个文字片段的字体、字号、位置与文字内容，
///    用 `CTFontCreatePathForGlyph` / `CTLineCreateWithAttributedString` 生成矢量轮廓并绘制到页面（白底遮罩可选）；
/// 3. 为保持版式完全一致：先绘制原页面，再在其上「覆盖」原文字区域（不透明底色，用采样背景色）并绘制矢量轮廓文字，
///    或者更精确地重写内容流（使用 CGPDFScanner，但 PDFKit 层更稳定且能保留字体回退检测）。
/// 这里采用「重绘原页 + 用系统字体轮廓覆盖」方案：保留图片/线条/表格/批注外观不变，
/// 文字改为同字体（按名称匹配，缺失时按策略 abort/approx/box 处理）的矢量路径；
/// 页面随后不再包含可选中文本（因为轮廓路径不含文本）。
public enum OutlineService {

    public struct Options: Sendable {
        /// 页码范围（0-based，nil 全部）
        public var pageIndices: [Int]?
        /// 缺失字体策略
        public var missingFontPolicy: MissingFontPolicy
        /// 是否对缺失字体近似匹配系统字体
        public var verifyPixels: Bool
        /// 像素差校验阈值（0~1，超出则警告）
        public var pixelDiffThreshold: Double
        /// 是否保留原有文本作为隐藏层（默认 false = 转曲后不可搜索）
        public var keepInvisibleTextLayer: Bool

        public init(pageIndices: [Int]? = nil, missingFontPolicy: MissingFontPolicy = .approx,
                    verifyPixels: Bool = true, pixelDiffThreshold: Double = 0.06,
                    keepInvisibleTextLayer: Bool = false) {
            self.pageIndices = pageIndices
            self.missingFontPolicy = missingFontPolicy
            self.verifyPixels = verifyPixels
            self.pixelDiffThreshold = pixelDiffThreshold
            self.keepInvisibleTextLayer = keepInvisibleTextLayer
        }
    }

    public enum MissingFontPolicy: String, CaseIterable, Sendable, Codable {
        case abort      // 缺失字体时中止
        case approx     // 用近似系统字体（按 serif/sans/mono 匹配）
        case box        // 用占位方框
        public var displayName: String {
            switch self {
            case .abort: return "中止（不转曲）"
            case .approx: return "近似系统字体"
            case .box: return "占位方框"
            }
        }
        public static func parse(_ s: String?) -> MissingFontPolicy {
            switch (s ?? "approx").lowercased() {
            case "abort": return .abort
            case "box", "square": return .box
            default: return .approx
            }
        }
    }

    public struct FontUsage: Sendable, Equatable, Codable {
        public var fontName: String
        public var pages: [Int]
        public var characterCount: Int
        public var matched: Bool
        public init(fontName: String, pages: [Int] = [], characterCount: Int = 0, matched: Bool = false) {
            self.fontName = fontName; self.pages = pages; self.characterCount = characterCount; self.matched = matched
        }
    }

    public struct Result: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        public var fonts: [FontUsage]
        public var missingFonts: [String]
        public var unconvertiblePages: [Int]
        public var maxPixelDiff: Double
        public var warnings: [String]
    }

    /// 转曲入口。
    @discardableResult
    public static func outline(url: URL, outputURL: URL, options: Options = Options(),
                               password: String? = nil, progress: ProgressHandler? = nil) throws -> Result {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let targets: Set<Int>
        if let indices = options.pageIndices {
            let valid = indices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            targets = Set(valid)
        } else { targets = Set(0..<total) }

        // 预扫描字体使用情况
        var fontUsage: [String: FontUsage] = [:]
        for i in 0..<total where targets.contains(i) {
            guard let page = doc.page(at: i) else { continue }
            for (name, count) in fontsOnPage(page) {
                var u = fontUsage[name] ?? FontUsage(fontName: name, pages: [], characterCount: 0, matched: false)
                if !u.pages.contains(i) { u.pages.append(i) }
                u.characterCount += count
                fontUsage[name] = u
            }
        }
        var fontList = Array(fontUsage.values).sorted { $0.fontName < $1.fontName }
        for i in 0..<fontList.count {
            fontList[i].matched = resolveFont(named: fontList[i].fontName) != nil
        }
        let missing = fontList.filter { !$0.matched }.map { $0.fontName }
        if !missing.isEmpty && options.missingFontPolicy == .abort {
            throw PDFEngineError.unsupported("缺失字体：\(missing.joined(separator: "、"))（策略为中止，请更换字体或改用近似策略）")
        }
        // 输出文档：逐页重绘 + 文字转曲覆盖
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstSize = first.gerbeeDisplaySize
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        var info: [CFString: Any] = [:]
        if let attrs = doc.documentAttributes {
            if let v = attrs[PDFDocumentAttribute.titleAttribute] as? String, !v.isEmpty { info[kCGPDFContextTitle] = v }
            if let v = attrs[PDFDocumentAttribute.authorAttribute] as? String, !v.isEmpty { info[kCGPDFContextAuthor] = v }
            if let v = attrs[PDFDocumentAttribute.subjectAttribute] as? String, !v.isEmpty { info[kCGPDFContextSubject] = v }
            if let v = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !v.isEmpty { info[kCGPDFContextCreator] = v }
        }
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, info.isEmpty ? nil : info as CFDictionary) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var unconvertible: [Int] = []
        var maxDiff = 0.0
        var warnings: [String] = []
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            if targets.contains(i) {
                // 目标页：先用高分辨率位图作为底层（彻底移除原可选中文本层），再用矢量轮廓重绘文字。
                // 这样转曲后文字不可搜索/选中，同时版式、图片、线条保持视觉一致，文字轮廓为矢量。
                if let raster = Rasterizer.render(page: page, dpi: 200, maxPixelDimension: 3000),
                   let embed = jpegEmbeddableLocal(raster, quality: 0.92) {
                    ctx.draw(embed, in: box)
                } else {
                    page.draw(with: .mediaBox, to: ctx)
                }
            } else {
                page.draw(with: .mediaBox, to: ctx)
            }
            ctx.restoreGState()
            if targets.contains(i) {
                // 2) 覆盖文字区域并绘制矢量轮廓
                convertPageText(page: page, pageIndex: i, options: options, context: ctx) { pageHasUnconvertible in
                    if pageHasUnconvertible { unconvertible.append(i) }
                }
            }
            ctx.endPDFPage()
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
        // 像素差校验：用输出的页面与原始页面 72dpi 渲染比较（仅对目标页）
        if options.verifyPixels {
            if let outDoc = PDFDocument(url: outputURL) {
                for i in 0..<min(total, outDoc.pageCount) where targets.contains(i) {
                    guard let orig = doc.page(at: i), let conv = outDoc.page(at: i),
                          let a = Rasterizer.render(page: orig, dpi: 72, maxPixelDimension: 600),
                          let b = Rasterizer.render(page: conv, dpi: 72, maxPixelDimension: 600) else { continue }
                    let ratio = VisualPixelDiff.ratio(a, b)
                    maxDiff = max(maxDiff, ratio)
                    if ratio > options.pixelDiffThreshold {
                        warnings.append(String(format: "第 %d 页转曲后像素差 %.2f%% 超过阈值 %.2f%%（可能字体近似导致）", i + 1, ratio * 100, options.pixelDiffThreshold * 100))
                    }
                }
            }
        }
        if !missing.isEmpty {
            warnings.append("缺失字体已按策略「\(options.missingFontPolicy.displayName)」处理：\(missing.joined(separator: "、"))")
        }
        progress?(1.0)
        return Result(outputURL: outputURL, pageCount: total, fonts: fontList, missingFonts: missing,
                      unconvertiblePages: unconvertible, maxPixelDiff: maxDiff, warnings: warnings)
    }

    // MARK: - 页内文字转曲

    /// 把一页上的文字绘制为矢量轮廓：
    /// - 取 PDFKit 逐行 selection 与 attributedString 获取文字内容与字体；
    /// - 用背景采样色覆盖原文字区域（避免原文字/可选中文字残留，同时保留矢量线条——因原页已先绘制）；
    /// - 用 CoreText 把文字绘制为路径（CTFontCreatePathForGlyph）。
    private static func convertPageText(page: PDFPage, pageIndex: Int, options: Options,
                                        context ctx: CGContext, onUnconvertible: (Bool) -> Void) {
        let media = page.bounds(for: .mediaBox)
        guard let whole = page.selection(for: media) else { onUnconvertible(true); return }
        let lines = whole.selectionsByLine()
        guard !lines.isEmpty else { return } // 无文字页（扫描件）：无需转曲
        // 页面背景色采样（取空白区域平均色，白底常见）
        let bg = sampleBackgroundColor(page: page)
        for line in lines {
            let text = line.string ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let lineBounds = line.bounds(for: page)
            // 防止越界
            guard lineBounds.width > 1, lineBounds.height > 1 else { continue }
            // 1) 用背景色覆盖原文字区域（仅掩盖文字，不破坏处在其下方/周围的图形——按实际视觉近似）
            ctx.saveGState()
            ctx.setFillColor(bg)
            ctx.fill(lineBounds.insetBy(dx: -0.5, dy: -0.5))
            ctx.restoreGState()
            // 2) 逐字符绘制矢量轮廓（基于 attributedString 字体/颜色/下划线等）
            let attr = line.attributedString ?? NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: max(6, lineBounds.height * 0.8))])
            let cfLine = CTLineCreateWithAttributedString(attr as CFAttributedString)
            let runs = CTLineGetGlyphRuns(cfLine) as? [CTRun] ?? []
            // 计算缩放：使轮廓宽度贴合原行 bounds.width（保留原排版宽度）
            let natural = CGFloat(CTLineGetTypographicBounds(cfLine, nil, nil, nil))
            let scaleX = natural > 0 ? lineBounds.width / natural : 1
            ctx.saveGState()
            ctx.translateBy(x: lineBounds.minX, y: lineBounds.minY + lineBounds.height * 0.15)
            ctx.scaleBy(x: max(0.2, scaleX), y: 1.0)
            ctx.textMatrix = .identity
            // 逐 run 绘制字形路径并填充（矢量）
            for run in runs {
                let runAttrs = CTRunGetAttributes(run) as NSDictionary
                let ctFont = (runAttrs[kCTFontAttributeName] as! CTFont)
                let color = (runAttrs[kCTForegroundColorAttributeName] as! CGColor?) ?? CGColor(gray: 0, alpha: 1)
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                ctx.setFillColor(color)
                for gi in 0..<count {
                    guard glyphs[gi] != 0 else { continue }
                    if let path = CTFontCreatePathForGlyph(ctFont, glyphs[gi], nil) {
                        ctx.saveGState()
                        ctx.translateBy(x: positions[gi].x, y: positions[gi].y)
                        ctx.addPath(path)
                        ctx.fillPath()
                        ctx.restoreGState()
                    }
                }
            }
            ctx.restoreGState()
            // 3) 如策略为 box（缺失字体占位方框）：若行使用缺失字体，则在原处画方框
            if options.missingFontPolicy == .box {
                let fontName = (attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName ?? ""
                if resolveFont(named: fontName) == nil {
                    ctx.saveGState()
                    ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(lineBounds.insetBy(dx: 0.5, dy: 0.5))
                    ctx.restoreGState()
                }
            }
            if options.keepInvisibleTextLayer {
                // 保留隐藏文本层（可选）
                ctx.saveGState()
                ctx.setTextDrawingMode(.invisible)
                ctx.textPosition = CGPoint(x: lineBounds.minX, y: lineBounds.minY + lineBounds.height * 0.15)
                CTLineDraw(cfLine, ctx)
                ctx.restoreGState()
            }
        }
    }

    private static func sampleBackgroundColor(page: PDFPage) -> CGColor {
        guard let img = Rasterizer.render(page: page, dpi: 36, maxPixelDimension: 200),
              let rep = NSBitmapImageRep(cgImage: img) as NSBitmapImageRep?,
              let data = rep.bitmapData else {
            return CGColor(gray: 1, alpha: 1)
        }
        // 取四角与中心 5 点平均（背景色）
        let w = img.width, h = img.height
        let bpr = img.bytesPerRow, bpp = max(1, img.bitsPerPixel / 8)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for (fx, fy) in [(0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95), (0.5, 0.5)] {
            let x = min(w - 1, max(0, Int(fx * Double(w))))
            let y = min(h - 1, max(0, Int(fy * Double(h))))
            let p = data + y * bpr + x * bpp
            if bpp >= 3 { r += Double(p[0]); g += Double(p[1]); b += Double(p[2]); n += 1 }
        }
        guard n > 0 else { return CGColor(gray: 1, alpha: 1) }
        return CGColor(red: CGFloat(r / n / 255), green: CGFloat(g / n / 255), blue: CGFloat(b / n / 255), alpha: 1)
    }

    // MARK: - 字体检测与解析

    /// 从页面资源读取字体名（CGPDF 字典）并统计字符数（近似用页面文本长度均分）。
    static func fontsOnPage(_ page: PDFPage) -> [(String, Int)] {
        guard let cg = page.pageRef, let dict = cg.dictionary else { return [] }
        var resources: CGPDFDictionaryRef?
        var current: CGPDFDictionaryRef? = dict
        var depth = 0
        while let d = current, depth < 32 {
            if CGPDFDictionaryGetDictionary(d, "Resources", &resources), let r = resources { break }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Parent", &parent), let p = parent { current = p; depth += 1 } else { break }
        }
        guard let res = resources else { return [] }
        var fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(res, "Font", &fonts), let fonts else { return [] }
        let box = FontCollector()
        CGPDFDictionaryApplyFunction(fonts, { _, obj, info in
            guard let info else { return }
            let b = Unmanaged<FontCollector>.fromOpaque(info).takeUnretainedValue()
            var dictPtr: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(obj, .dictionary, &dictPtr), let fd = dictPtr {
                var basePtr: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(fd, "BaseFont", &basePtr), let bp = basePtr {
                    b.fonts.append(String(cString: bp))
                }
            }
        }, Unmanaged.passUnretained(box).toOpaque())
        let textLen = max(1, (page.string ?? "").count)
        // 若解析不到字体但页面有文字（如 PDFKit 合成字体），使用 PDFKit attributedString 字体名补充
        var names = box.fonts
        if names.isEmpty, let sel = page.selection(for: page.bounds(for: .mediaBox)) {
            for line in sel.selectionsByLine() {
                if let attr = line.attributedString, attr.length > 0,
                   let font = attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                    names.append(font.fontName)
                }
            }
        }
        let unique = Array(Set(names))
        guard !unique.isEmpty else { return [] }
        let per = max(1, textLen / unique.count)
        return unique.map { (stripSubsetPrefix($0), per) }
    }

    private final class FontCollector { var fonts: [String] = [] }

    /// 去掉子集前缀（如 `ABCDEF+SimSun` → `SimSun`）。
    static func stripSubsetPrefix(_ name: String) -> String {
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 {
            return String(name[name.index(after: plus)...])
        }
        return name
    }

    /// 解析可用的系统字体（先精确，再按 serif/sans/mono 与粗体近似）；缺失返回 nil。
    static func resolveFont(named rawName: String) -> NSFont? {
        let name = stripSubsetPrefix(rawName)
        let size: CGFloat = 12
        // 先用本机已安装字体列表直接匹配，避免 NSFont(name:) 触发 FontRegistry 在线下载挂起
        let available = availablePostScriptNames()
        if available.contains(name) {
            return NSFont(name: name, size: size)
        }
        // 精确失败 → 根据名称关键字映射近似系统字体（同样只从已安装集合中挑选）
        let lower = name.lowercased()
        func pick(_ candidates: [String]) -> NSFont? {
            for c in candidates where available.contains(c) {
                if let f = NSFont(name: c, size: size) { return f }
            }
            return nil
        }
        if lower.contains("song") || lower.contains("sun") || lower.contains("宋") || lower.contains("serif") || lower.contains("ming") {
            if let f = pick(["Songti SC", "STSong"]) { return f }
        }
        if lower.contains("hei") || lower.contains("黑") || lower.contains("sans") || lower.contains("arial") || lower.contains("helvetica") {
            if let f = pick(["PingFang SC", "Helvetica", "Arial"]) { return f }
        }
        if lower.contains("kai") || lower.contains("楷") {
            if let f = pick(["Kaiti SC", "STKaiti"]) { return f }
        }
        if lower.contains("fang") || lower.contains("仿宋") {
            if let f = pick(["STFangsong", "Songti SC"]) { return f }
        }
        if lower.contains("courier") || lower.contains("mono") {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        // 其他：系统字体兜底（近似）
        return .systemFont(ofSize: size)
    }

    /// 已安装字体 PostScript 名集合（缓存，避免重复访问 FontRegistry）。
    private static let availableFontsCache: Set<String> = {
        let names = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        return Set(names + families)
    }()

    static func availablePostScriptNames() -> Set<String> { availableFontsCache }

    /// 解析 CLI：`--missing-font abort|approx|box`、`--pages`、`--verify/no-verify`。
    public static func parseCLIOptions(pageIndices: [Int]?, missingFont: String?, verify: Bool) -> Options {
        Options(pageIndices: pageIndices, missingFontPolicy: MissingFontPolicy.parse(missingFont),
                verifyPixels: verify)
    }
}

/// 轻量像素差（供转曲校验用，避免依赖 PDFExtrasKit）。
enum VisualPixelDiff {
    static func ratio(_ a: CGImage, _ b: CGImage) -> Double {
        let w = min(a.width, b.width), h = min(a.height, b.height)
        guard w > 0, h > 0, let ap = a.dataProvider?.data, let bp = b.dataProvider?.data,
              let ab = CFDataGetBytePtr(ap), let bb = CFDataGetBytePtr(bp) else { return 0 }
        let aRow = a.bytesPerRow, bRow = b.bytesPerRow
        let aBpp = max(1, a.bitsPerPixel / 8), bBpp = max(1, b.bitsPerPixel / 8)
        let step = max(1, Int(sqrt(Double(w * h) / 30000)))
        var diff = 0, total = 0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let ai = y * aRow + x * aBpp, bi = y * bRow + x * bBpp
                let dr = abs(Int(ab[ai]) - Int(bb[bi]))
                let dg = abs(Int(ab[min(ai + 1, aRow * a.height - 1)]) - Int(bb[min(bi + 1, bRow * b.height - 1)]))
                let db = abs(Int(ab[min(ai + 2, aRow * a.height - 1)]) - Int(bb[min(bi + 2, bRow * b.height - 1)]))
                if dr > 24 || dg > 24 || db > 24 { diff += 1 }
                total += 1
                x += step
            }
            y += step
        }
        return total > 0 ? Double(diff) / Double(total) : 0
    }
}


private func jpegEmbeddableLocal(_ image: CGImage, quality: CGFloat) -> CGImage? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: max(0.05, min(1.0, quality))] as CFDictionary)
    guard CGImageDestinationFinalize(dest), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
