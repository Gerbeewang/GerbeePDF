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

/// #5 文字转曲（Create Outlines）：基于 `CGPDFScanner` 解释并重绘页面内容流 +
/// CoreText 字形轮廓（`CTFontCreatePathForGlyph`），在移除可选中文本的同时完整保留
/// 原页面的矢量线条、图片、页面尺寸与旋转。
///
/// 工作方式：
/// 1. `OutlineInterpreter` 用 `CGPDFContentStreamCreateWithPage` + `CGPDFScanner` 逐操作符解释页面内容流：
///    所有非文本操作符（路径、颜色、变换、裁剪、图像/Form XObject `Do`）重放到输出 `CGContext`；
///    文本操作符（`Tj/TJ/'/"`）不写文字，而是按文本矩阵/字号/字体用 CoreText 生成矢量轮廓并填充/描边。
/// 2. 因此输出页面只包含矢量路径/图片/字形轮廓，**不含任何文字对象**（不可选中/搜索），
///    同时矢量线条与图片保持矢量不变。
/// 3. 无法解析的字体（Type3 / 无 ToUnicode 的 CID 等）按缺失字体策略处理并告警；
///    解析失败且策略为 `rasterize` 时对该页回退为栅格化并明确标注。
public enum OutlineService {

    public struct Options: Sendable {
        /// 页码范围（0-based，nil 全部）
        public var pageIndices: [Int]?
        /// 缺失字体策略
        public var missingFontPolicy: MissingFontPolicy
        /// 是否对转曲前后做像素差校验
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
        case rasterize  // 无法解析的页面回退为高分辨率栅格化（保留版式，非矢量）
        public var displayName: String {
            switch self {
            case .abort: return "中止（不转曲）"
            case .approx: return "近似系统字体"
            case .box: return "占位方框"
            case .rasterize: return "无法解析页栅格化回退"
            }
        }
        public static func parse(_ s: String?) -> MissingFontPolicy {
            switch (s ?? "approx").lowercased() {
            case "abort": return .abort
            case "box", "square": return .box
            case "raster", "rasterize": return .rasterize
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
        /// 已按栅格化回退的页（若 policy 为 rasterize 或无法解析）
        public var rasterizedPages: [Int]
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
        var rasterizedPages: [Int] = []
        var warnings: [String] = []
        var maxDiff = 0.0

        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            if targets.contains(i) {
                var outcome: RenderOutcome
                let pageMissing = pageHasMissingFont(page)
                if options.missingFontPolicy == .rasterize && pageMissing {
                    // 仅页面确实含缺失字体时栅格化整页（保留版式，非矢量），正常字体页面继续矢量转曲
                    if let cg = Rasterizer.render(page: page, dpi: 200, maxPixelDimension: 3000) {
                        ctx.draw(cg, in: box)
                        rasterizedPages.append(i)
                        outcome = RenderOutcome(hadUnresolvableText: true, hadUnsupportedOperator: false)
                    } else {
                        outcome = renderOutlinedPage(page: page, options: options, context: ctx)
                    }
                } else {
                    outcome = renderOutlinedPage(page: page, options: options, context: ctx)
                    if outcome.hadUnresolvableText && options.missingFontPolicy == .rasterize,
                       let cg = Rasterizer.render(page: page, dpi: 200, maxPixelDimension: 3000) {
                        ctx.saveGState()
                        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                        ctx.fill(box)
                        ctx.draw(cg, in: box)
                        ctx.restoreGState()
                        rasterizedPages.append(i)
                    }
                }
                if options.keepInvisibleTextLayer && !rasterizedPages.contains(i) {
                    // 叠加不可见原文文本层（可搜索/复制，但不显示）
                    drawInvisibleTextLayer(page: page, box: box, context: ctx)
                }
                if outcome.hadUnresolvableText {
                    unconvertible.append(i)
                    if options.missingFontPolicy == .box {
                        warnings.append("第 \(i + 1) 页含缺失字体，已按策略「占位方框」绘制灰色占位框（其余字体正常转曲）")
                    } else {
                        warnings.append("第 \(i + 1) 页含无法解析的字体编码（可能为 Type3/无 ToUnicode CID），已按近似字体转曲")
                    }
                }
                if outcome.hadUnsupportedOperator {
                    warnings.append("第 \(i + 1) 页含未支持的内容流操作符，已尽量保留可见内容（建议对比检查）")
                }
            } else {
                // 非目标页：输出页已按显示尺寸建立（未写 /Rotate）；改用 CGPDFPageRenderer 显式单次套用 /Rotate 旋转矩阵，
                // 避免与 PDFPage.draw 的内置旋转变换叠加造成 180° 双重旋转与内容裁切。
                ctx.saveGState()
                if let cgPage = page.pageRef {
                    CGPDFPageRenderer.drawPage(cgPage, in: box, context: ctx)
                } else {
                    page.draw(with: .mediaBox, to: ctx)
                }
                ctx.restoreGState()
            }
            ctx.restoreGState()
            ctx.endPDFPage()
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()

        // 像素差校验
        if options.verifyPixels, let outDoc = PDFDocument(url: outputURL) {
            for i in 0..<min(total, outDoc.pageCount) where targets.contains(i) && !rasterizedPages.contains(i) {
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
        if !missing.isEmpty {
            warnings.append("缺失字体已按策略「\(options.missingFontPolicy.displayName)」处理：\(missing.joined(separator: "、"))")
        }
        progress?(1.0)
        return Result(outputURL: outputURL, pageCount: total, fonts: fontList, missingFonts: missing,
                      unconvertiblePages: unconvertible, maxPixelDiff: maxDiff, warnings: warnings,
                      rasterizedPages: rasterizedPages)
    }

    private struct RenderOutcome {
        var hadUnresolvableText: Bool
        var hadUnsupportedOperator: Bool
    }

    /// 用 CGPDFScanner 解释重绘页面（保留矢量/图片，文本转为 CoreText 轮廓）。
    private static func renderOutlinedPage(page: PDFPage, options: Options, context ctx: CGContext) -> RenderOutcome {
        guard let cgPage = page.pageRef, let pageDict = cgPage.dictionary else {
            page.draw(with: .mediaBox, to: ctx)
            return RenderOutcome(hadUnresolvableText: false, hadUnsupportedOperator: true)
        }
        let resources = inheritedResources(of: pageDict)
        let fontMap = parsePageFonts(resources: resources)
        let state = OutlineInterpreterState(ctx: ctx)
        state.pageToDisplay = page.transform(for: .mediaBox)
        state.fonts = fontMap
        state.resources = resources
        state.ctm = .identity
        // 内容流重放：路径/图片/颜色/变换全部重放到 ctx；文本操作符跳过（不写文字），
        // 随后用 PDFKit 精确行位置 + attributedString 字体把文字绘制为 CoreText 矢量轮廓。
        state.skipTextGlyphs = true
        let stream = CGPDFContentStreamCreateWithPage(cgPage)
        defer { CGPDFContentStreamRelease(stream) }
        let table = OutlineInterpreter.makeTable()
        defer { CGPDFOperatorTableRelease(table) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        // 用 PDFKit 逐行绘制矢量文字轮廓（位置/字体/颜色准确）
        var hadUnresolvable = false
        let missingRegions = state.missingFontRegions
        if let whole = page.selection(for: page.bounds(for: .mediaBox)) {
            for line in whole.selectionsByLine() {
                let raw = line.string ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let bounds = line.bounds(for: page)
                guard bounds.width > 0.5, bounds.height > 0.5 else { continue }
                let lineMissingFont = lineMatchesMissingFont(trimmed: trimmed, bounds: bounds, regions: missingRegions)
                drawPDFKitLineOutline(line: line, bounds: bounds, page: page, options: options, context: ctx,
                                      hadUnresolvable: &hadUnresolvable, missingFontLine: lineMissingFont)
            }
        }
        return RenderOutcome(hadUnresolvableText: hadUnresolvable,
                             hadUnsupportedOperator: state.hadUnsupported)
    }

    /// 叠加不可见文本层（渲染模式 3：不显示但可搜索/复制）。
    private static func drawInvisibleTextLayer(page: PDFPage, box: CGRect, context ctx: CGContext) {
        guard let whole = page.selection(for: page.bounds(for: .mediaBox)) else { return }
        let transform = page.transform(for: .mediaBox)
        ctx.saveGState()
        for line in whole.selectionsByLine() {
            let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let b = line.bounds(for: page)
            guard b.width > 0.5, b.height > 0.5 else { continue }
            let attr = line.attributedString ?? NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: max(6, b.height * 0.75))])
            let ctLine = CTLineCreateWithAttributedString(attr as CFAttributedString)
            let natural = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            guard natural > 0.1 else { continue }
            ctx.saveGState()
            ctx.concatenate(transform)
            ctx.setTextDrawingMode(.invisible)
            ctx.translateBy(x: b.minX, y: b.minY + b.height * 0.15)
            ctx.scaleBy(x: max(0.05, b.width / natural), y: 1)
            ctx.textPosition = .zero
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// 把 PDFKit 的一行文字按原位置绘制为 CoreText 矢量轮廓（不写入任何可选中文字）。
    private static func drawPDFKitLineOutline(line: PDFSelection, bounds: CGRect, page: PDFPage,
                                              options: Options, context ctx: CGContext,
                                              hadUnresolvable: inout Bool, missingFontLine: Bool = false) {
        let raw = line.string ?? ""
        let attr = line.attributedString ?? NSAttributedString(string: trimmedOrEmpty(raw), attributes: [
            .font: NSFont.systemFont(ofSize: max(6, bounds.height * 0.75)),
            .foregroundColor: NSColor.black,
        ])
        guard attr.length > 0 else { return }
        // 首选字体：若 PDFKit 解析出 NSFont 使用之；否则逐 run 使用 attributedString 字体
        // 宽度对齐：按原行宽做水平缩放（与 PDFKit 行 bounds 一致）
        let ctLine = CTLineCreateWithAttributedString(attr as CFAttributedString)
        let natural = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        guard natural > 0.1 else { return }
        // 处理缺失字体策略：检测 attributedString 中的字体是否系统可用（PDFKit 可能返回已替换字体名）
        let firstFontName = (attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName ?? ""
        let hasCJK = raw.unicodeScalars.contains { $0.value > 0x2E80 }
        let rawFontMissing = !isLikelyInstalledFont(firstFontName)
        let lineFontMissing: Bool = {
            // 逐 run 检查该行实际字体是否缺失（避免同页混合字体时整页变灰框）
            let runs = (CTLineGetGlyphRuns(ctLine) as? [CTRun]) ?? []
            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                if let rawFont = attrs[kCTFontAttributeName] {
                    let f: CTFont = unsafeBitCast(rawFont as AnyObject, to: CTFont.self)
                    let psName = CTFontCopyPostScriptName(f) as String
                    if !isLikelyInstalledFont(psName) { return true }
                }
            }
            return false
        }()
        // 缺失字体判定：优先使用内容流扫描得到的原始字体信息（missingFontLine），
        // 因为 PDFKit 已将可提取的缺失字体替换为系统兜底字体（如 Helvetica），其 CTFont 名不可信。
        if options.missingFontPolicy == .box && (missingFontLine || (rawFontMissing && lineFontMissing)) {
            ctx.saveGState()
            ctx.concatenate(page.transform(for: .mediaBox))
            ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 1))
            ctx.setLineWidth(0.8)
            ctx.stroke(bounds)
            ctx.restoreGState()
            hadUnresolvable = true
            return
        }
        let color = (attr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.cgColor
            ?? CGColor(gray: 0, alpha: 1)
        let scaleX = bounds.width / natural
        // 基线位置：PDFKit 的 bounds 是文字包围盒，绘制时基线取 bounds.minY + 约 0.15 行高
        ctx.saveGState()
        // PDFKit 的 bounds 用页面显示坐标，需要叠加页面旋转/变换以对齐显示画布
        ctx.concatenate(page.transform(for: .mediaBox))
        ctx.translateBy(x: bounds.minX, y: bounds.minY + bounds.height * 0.15)
        ctx.scaleBy(x: max(0.05, scaleX), y: 1.0)
        let runs = (CTLineGetGlyphRuns(ctLine) as? [CTRun]) ?? []
        for run in runs {
            let runAttrs = CTRunGetAttributes(run) as NSDictionary
            guard let rawFont = runAttrs[kCTFontAttributeName] else { continue }
            let ctFont: CTFont = unsafeBitCast(rawFont as AnyObject, to: CTFont.self)
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            // 字号按 run 字体点大小换算到页面显示坐标：bounds.height 与 CTFont size 的比例
            let runFontSize = CTFontGetSize(ctFont)
            let fontScale = runFontSize > 0 ? max(0.1, bounds.height / (runFontSize * 1.2)) : 1
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for gi in 0..<count {
                guard glyphs[gi] != 0, let path = CTFontCreatePathForGlyph(ctFont, glyphs[gi], nil) else { continue }
                ctx.saveGState()
                ctx.translateBy(x: positions[gi].x, y: positions[gi].y * fontScale)
                ctx.scaleBy(x: 1, y: fontScale)
                ctx.setFillColor(color)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
        _ = hasCJK
    }

    private static func trimmedOrEmpty(_ s: String) -> String { s }

    /// 按原始字体记录的缺失字体区域匹配 PDFKit 行：优先精确文本相等，其次要求页面坐标框有足够重叠，
    /// 避免单个缺失字符（如 "a"）通过无界子串匹配误伤同页正常系统字体行。
    private static func lineMatchesMissingFont(trimmed: String, bounds: CGRect,
                                               regions: [MissingFontRegion]) -> Bool {
        let l = normalizeText(trimmed)
        // 1) 精确相同（单行/整行同文本）直接命中
        for region in regions where !normalizeText(region.text).isEmpty && normalizeText(region.text) == l {
            return true
        }
        // 2) 位置对齐：按缺失字体文本区域与实际行包围框求中心距离/面积匹配；
        // 缺失框以同一扫描估算生成，行框来自 PDFKit，二者可能在基线与行高上有偏差，
        // 但同页不同行在垂直方向相距至少一个行高，可据此区分。
        let lineCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        for region in regions {
            let rb = region.bounds
            guard rb.width > 0.1, rb.height > 0.1 else { continue }
            let regionCenter = CGPoint(x: rb.midX, y: rb.midY)
            let verticalDistance = abs(lineCenter.y - regionCenter.y)
            let heightLimit = max(bounds.height, rb.height, 12)
            guard verticalDistance <= heightLimit * 0.75 else { continue }
            let horizontalDistance = abs(lineCenter.x - regionCenter.x)
            let widthLimit = max(bounds.width, rb.width, 12)
            guard horizontalDistance <= widthLimit * 0.85 else { continue }
            return true
        }
        // 3) 较长缺失片段（≥3 字符且占行主体）才允许包含匹配，避免单字符误伤正常行
        for region in regions {
            let m = normalizeText(region.text)
            if m.count >= 3 && l.contains(m) && m.count * 2 >= l.count { return true }
        }
        return false
    }

    private static func normalizeText(_ s: String) -> String {
        let collapsed = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return collapsed.lowercased()
    }

    /// 页面字体字典中是否存在系统未安装的字体（用于 .box 策略判定，避免依赖 PDFKit 替换后的字体名）。
    private static func pageHasMissingFont(_ page: PDFPage) -> Bool {
        guard let cgPage = page.pageRef, let pageDict = cgPage.dictionary else { return false }
        let fonts = parsePageFonts(resources: inheritedResources(of: pageDict))
        return fonts.values.contains { !isLikelyInstalledFont($0.baseFont) }
    }

    static func isLikelyInstalledFont(_ name: String) -> Bool {
        let clean = stripSubsetPrefix(name)
        let available = availablePostScriptNames()
        if available.contains(clean) { return true }
        if clean.hasPrefix(".") { return true } // 系统隐藏字体（.SFNS 等）
        return resolveFont(named: clean) != nil
    }

    // MARK: - 字体检测与解析

    static func inheritedResources(of dict: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var current: CGPDFDictionaryRef? = dict
        var depth = 0
        while let d = current, depth < 32 {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Resources", &resources), let r = resources { return r }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Parent", &parent), let p = parent {
                current = p; depth += 1
            } else { break }
        }
        return nil
    }

    static func parsePageFonts(resources: CGPDFDictionaryRef?) -> [String: PageFontInfo] {
        guard let resources else { return [:] }
        var fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { return [:] }
        let box = FontInfoCollector()
        CGPDFDictionaryApplyFunction(fonts, OutlineService.fontInfoCallback, Unmanaged.passUnretained(box).toOpaque())
        return box.map
    }

    private static let fontInfoCallback: CGPDFDictionaryApplierFunction = { key, obj, info in
        guard let info else { return }
        let b = Unmanaged<FontInfoCollector>.fromOpaque(info).takeUnretainedValue()
        var dictPtr: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(obj, .dictionary, &dictPtr), let dict = dictPtr else { return }
        var subtypePtr: UnsafePointer<CChar>?
        var subtype = ""
        if CGPDFDictionaryGetName(dict, "Subtype", &subtypePtr), let s = subtypePtr { subtype = String(cString: s) }
        var basePtr: UnsafePointer<CChar>?
        var base = String(cString: key)
        if CGPDFDictionaryGetName(dict, "BaseFont", &basePtr), let bp = basePtr { base = String(cString: bp) }
        let cleanBase = OutlineService.stripSubsetPrefix(base)
        let std14: Set<String> = ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
                                  "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
                                  "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
                                  "Symbol", "ZapfDingbats"]
        let isStd = std14.contains(cleanBase)
        b.set(String(cString: key), PageFontInfo(baseFont: base, isType0: subtype == "Type0",
                                                 isType3: subtype == "Type3", isStandard14: isStd))
    }

    private final class FontInfoCollector {
        var map: [String: PageFontInfo] = [:]
        func set(_ k: String, _ v: PageFontInfo) { map[k] = v }
    }

    /// 从页面资源解析字体并统计（用 CGPDFScanner 确认实际使用的字体与字符数）。
    static func fontsOnPage(_ page: PDFPage) -> [(String, Int)] {
        guard let cgPage = page.pageRef, let pageDict = cgPage.dictionary else { return [] }
        let resources = inheritedResources(of: pageDict)
        let fontMap = parsePageFonts(resources: resources)
        guard !fontMap.isEmpty else { return [] }
        final class UsedFontBox { var used: Set<String> = []; var totalChars = 0 }
        let used = UsedFontBox()
        let stream = CGPDFContentStreamCreateWithPage(cgPage)
        defer { CGPDFContentStreamRelease(stream) }
        let table = CGPDFOperatorTableCreate()!
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "Tf", OutlineService.tfCallback)
        CGPDFOperatorTableSetCallback(table, "Tj", OutlineService.tjCallback)
        CGPDFOperatorTableSetCallback(table, "TJ", OutlineService.tjArrayCallback)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(used).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        if used.used.isEmpty {
            let textLen = max(1, (page.string ?? "").count)
            let names = Array(Set(fontMap.values.map { stripSubsetPrefix($0.baseFont) })).sorted()
            let per = max(1, textLen / max(1, names.count))
            return names.map { ($0, per) }
        }
        let charsPer = max(1, used.totalChars / max(1, used.used.count))
        return used.used.compactMap { key -> (String, Int)? in
            guard let info = fontMap[key] else { return nil }
            return (stripSubsetPrefix(info.baseFont), charsPer)
        }.sorted { $0.0 < $1.0 }
    }

    private final class UsedFontBox {
        var used: Set<String> = []
        var totalChars = 0
    }

    private static let tfCallback: @convention(c) (CGPDFScannerRef, UnsafeMutableRawPointer?) -> Void = { scanner, info in
        guard let info else { return }
        let box = Unmanaged<UsedFontBox>.fromOpaque(info).takeUnretainedValue()
        var sz: CGPDFReal = 0
        var namePtr: UnsafePointer<CChar>?
        if CGPDFScannerPopNumber(scanner, &sz), CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
            box.used.insert(String(cString: np))
        }
    }

    private static let tjCallback: @convention(c) (CGPDFScannerRef, UnsafeMutableRawPointer?) -> Void = { scanner, info in
        guard let info else { return }
        let box = Unmanaged<UsedFontBox>.fromOpaque(info).takeUnretainedValue()
        var str: CGPDFStringRef?
        if CGPDFScannerPopString(scanner, &str), let s = str {
            box.totalChars += CGPDFStringGetLength(s)
        }
    }

    private static let tjArrayCallback: @convention(c) (CGPDFScannerRef, UnsafeMutableRawPointer?) -> Void = { scanner, info in
        guard let info else { return }
        let box = Unmanaged<UsedFontBox>.fromOpaque(info).takeUnretainedValue()
        var arr: CGPDFArrayRef?
        if CGPDFScannerPopArray(scanner, &arr), let arr {
            for i in 0..<CGPDFArrayGetCount(arr) {
                var str: CGPDFStringRef?
                if CGPDFArrayGetString(arr, i, &str), let s = str {
                    box.totalChars += CGPDFStringGetLength(s)
                }
            }
        }
    }

    /// 去掉子集前缀（如 `ABCDEF+SimSun` → `SimSun`）。
    static func stripSubsetPrefix(_ name: String) -> String {
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 {
            return String(name[name.index(after: plus)...])
        }
        return name
    }

    /// 解析可用的系统字体（先精确，再按 serif/sans/mono 近似）；缺失返回 nil。
    static func resolveFont(named rawName: String) -> NSFont? {
        let name = stripSubsetPrefix(rawName)
        let size: CGFloat = 12
        let available = availablePostScriptNames()
        if available.contains(name), let f = NSFont(name: name, size: size) { return f }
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
        if lower.contains("pingfang") || lower.contains("sfns") || lower.contains("stheit") || lower.contains("hiragino") || lower.contains("noto") || lower.contains("source han") || lower.contains("heiti") {
            if let f = pick(["PingFang SC", "Heiti SC", "STHeiti"]) { return f }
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
        if lower.contains("times") || lower.contains("roman") {
            if let f = pick(["Times New Roman", "Times"]) { return f }
        }
        if lower.contains("courier") || lower.contains("mono") {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        let std14: Set<String> = ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
                                  "Times", "Times-Bold", "Times-Italic", "Times-BoldItalic",
                                  "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
                                  "Symbol", "ZapfDingbats"]
        if std14.contains(name) { return NSFont(name: name == "Times" ? "Times-Roman" : name, size: size) }
        return nil
    }

    /// 已安装字体 PostScript 名集合（缓存，避免重复访问 FontRegistry）。
    private static let availableFontsCache: Set<String> = {
        let names = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        return Set(names + families)
    }()

    static func availablePostScriptNames() -> Set<String> { availableFontsCache }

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
