// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import CoreText
import Vision
import AppKit
import ImageIO
import UniformTypeIdentifiers
import PDFCoreKit

// MARK: - Issue #36 扫描件文字编辑：本地 OCR、字体/排版估计与保线背景修复

/// 扫描页 OCR 提取附加信息（用于 UI 显示扫描模式提示、低置信度/复杂背景提醒与识别失败提示）。
public struct ScannedPageEditInfo: Sendable, Equatable {
    public let isScannedPage: Bool
    public let isMixedPage: Bool
    public let ocrLineCount: Int
    public let lowConfidenceCount: Int
    public let complexBackgroundCount: Int
    public let failureMessage: String?

    public init(isScannedPage: Bool, isMixedPage: Bool, ocrLineCount: Int,
                lowConfidenceCount: Int, complexBackgroundCount: Int, failureMessage: String?) {
        self.isScannedPage = isScannedPage
        self.isMixedPage = isMixedPage
        self.ocrLineCount = ocrLineCount
        self.lowConfidenceCount = lowConfidenceCount
        self.complexBackgroundCount = complexBackgroundCount
        self.failureMessage = failureMessage
    }

    public static let none = ScannedPageEditInfo(
        isScannedPage: false, isMixedPage: false, ocrLineCount: 0,
        lowConfidenceCount: 0, complexBackgroundCount: 0, failureMessage: nil
    )
}

/// 图像墨迹区域样式估计结果。
struct ScannedGlyphStyle {
    var fontSize: CGFloat
    var characterSpacing: CGFloat
    var fontPostScriptName: String
    var colorRGBA: [CGFloat]
    /// 基线在页面显示坐标系（左下角原点）中的 Y 坐标。
    var baselineDisplayY: CGFloat
    /// 原墨迹左边缘在页面显示坐标系中的 X 坐标。
    var inkLeftDisplayX: CGFloat
    /// 原墨迹紧凑高度（pt）。
    var inkCapHeightPt: CGFloat
    /// 扫描行相对水平方向的倾斜角（弧度，显示坐标系逆时针为正）。
    var skewAngleRadians: CGFloat
    /// 背景复杂度 0...1（印章/彩色底纹/复杂纹理较高）。
    var backgroundComplexity: Float
    /// 风格匹配置信度 0...1。
    var styleMatchScore: Float
}

enum ScannedTextEditSupport {

    static let analysisDPI: CGFloat = 300
    static let patchDPI: CGFloat = 300

    // MARK: - 页面类型判断

    /// 提取原生 PDF 文本层非空白字符数。
    static func nativeEffectiveCharCount(page: PDFPage) -> Int {
        let crop = page.bounds(for: .cropBox)
        guard let sel = page.selection(for: crop), let str = sel.string else { return 0 }
        return str.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
    }

    /// 检查页面图像 XObject 覆盖面积占比（判断是否含大面积扫描图，用于混合页决定是否补 OCR）。
    static func imageCoverageRatio(page: PDFPage) -> CGFloat {
        guard let cgPage = page.pageRef, let dict = cgPage.dictionary else { return 0 }
        var res: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &res), let r = res else { return 0 }
        var xo: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(r, "XObject", &xo), let x = xo else { return 0 }
        var count = 0
        CGPDFDictionaryApplyFunction(x, { _, obj, info in
            guard let info else { return }
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(obj, .stream, &stream), let s = stream,
               let sd = CGPDFStreamGetDictionary(s) {
                var subtype: UnsafePointer<Int8>?
                if CGPDFDictionaryGetName(sd, "Subtype", &subtype), let sub = subtype,
                   String(cString: sub) == "Image" {
                    info.assumingMemoryBound(to: Int.self).pointee += 1
                }
            }
        }, &count)
        if count > 0 { return 1.0 }
        return 0
    }

    static func shouldRunOCR(page: PDFPage, nativeCharCount: Int) -> Bool {
        if nativeCharCount < 8 { return true }
        return imageCoverageRatio(page: page) > 0.25
    }

    // MARK: - 渲染与像素读取

    final class BitmapCanvas {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let storage: UnsafeMutablePointer<UInt8>

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
            self.bytesPerRow = width * 4
            self.storage = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
            self.storage.initialize(repeating: 255, count: width * height * 4)
        }

        func makeImage() -> CGImage? {
            let data = Data(bytes: storage, count: width * height * 4) as CFData
            guard let provider = CGDataProvider(data: data) else { return nil }
            return CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        }

        deinit { storage.deallocate() }
    }

    static func renderCanvas(page: PDFPage, dpi: CGFloat) -> BitmapCanvas? {
        let size = page.gerbeeDisplaySize
        let scale = dpi / 72.0
        let w = max(1, Int((size.width * scale).rounded()))
        let h = max(1, Int((size.height * scale).rounded()))
        let canvas = BitmapCanvas(width: w, height: h)
        guard let ctx = CGContext(
            data: canvas.storage, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: canvas.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return canvas
    }

    private static func lum(_ storage: UnsafePointer<UInt8>, _ bytesPerRow: Int, _ x: Int, _ y: Int) -> Int {
        let o = y * bytesPerRow + x * 4
        return (Int(storage[o]) * 299 + Int(storage[o+1]) * 587 + Int(storage[o+2]) * 114) / 1000
    }

    // MARK: - 从 PDFKit 行块重叠去重

    static func isOverlappingNative(_ rectDisplay: CGRect, nativeBlocks: [EditableTextBlock]) -> Bool {
        for b in nativeBlocks {
            let nb = b.originalBoundsDisplay
            let inter = rectDisplay.intersection(nb)
            if inter.isNull || inter.isEmpty { continue }
            let interArea = inter.width * inter.height
            let smaller = min(rectDisplay.width * rectDisplay.height, nb.width * nb.height)
            if smaller > 0 && interArea / smaller > 0.2 { return true }
            // 中心点落在原生块内（防部分重叠漏滤）
            let cx = rectDisplay.midX, cy = rectDisplay.midY
            if nb.insetBy(dx: -3, dy: -3).contains(CGPoint(x: cx, y: cy)) { return true }
        }
        return false
    }

    // MARK: - OCR 与扫描块构建

    /// 对页面运行本地 Vision OCR 并生成可编辑扫描文字块（与已有原生文字块自动去重）。
    static func extractScannedBlocks(url: URL, pageIndex: Int, password: String? = nil, precomputedNativeBlocks: [EditableTextBlock]? = nil) throws -> ([EditableTextBlock], ScannedPageEditInfo) {
        let doc = try PDFDocumentService.open(url: url, password: password)
        guard pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) else {
            throw PDFEngineError.invalidSelection("页码超出范围")
        }
        let nativeBlocks = precomputedNativeBlocks ?? ((try? extractNativeOnlyBlocks(page: page, pageIndex: pageIndex)) ?? [])
        let nativeChars = nativeBlocks.reduce(0) { $0 + $1.originalText.filter { !$0.isWhitespace }.count }
        let coverage = imageCoverageRatio(page: page)
        let isScannedPage = nativeChars < 8
        let isMixedPage = !isScannedPage && coverage > 0.25
        guard shouldRunOCR(page: page, nativeCharCount: nativeChars) else {
            return ([], .none)
        }

        let lines = try runVisionOCR(page: page, pageIndex: pageIndex)
        guard let canvas = renderCanvas(page: page, dpi: analysisDPI) else {
            return ([], ScannedPageEditInfo(
                isScannedPage: isScannedPage, isMixedPage: isMixedPage, ocrLineCount: 0,
                lowConfidenceCount: 0, complexBackgroundCount: 0,
                failureMessage: "无法渲染页面图像用于文字识别"
            ))
        }
        let pageSize = page.gerbeeDisplaySize
        let scale = analysisDPI / 72.0

        var blocks: [EditableTextBlock] = []
        var lowConfCount = 0
        var complexBgCount = 0

        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let b = line.boundingBox
            let dispRect = CGRect(
                x: b.minX * pageSize.width,
                y: b.minY * pageSize.height,
                width: b.width * pageSize.width,
                height: b.height * pageSize.height
            )
            guard dispRect.width >= 3, dispRect.height >= 3 else { continue }
            if isOverlappingNative(dispRect, nativeBlocks: nativeBlocks) { continue }

            let (style, bgRGBA, patchDisplayRect) = estimateStyle(
                text: text, rectDisplay: dispRect, canvas: canvas, scale: scale, pageSize: pageSize
            )
            let match = PDFFontMatcher.match(
                pdfFontName: style.fontPostScriptName,
                sampleText: text,
                size: style.fontSize
            )
            // match 可能把 PostScript 名映射成近似名称；为保证 OCR 模板估计的字体精准落地，只要系统能按该 PS 名实例化就用它
            let exactFont = NSFont(name: style.fontPostScriptName, size: style.fontSize)
            let selectedPS = exactFont?.fontName ?? match.matchedFontName

            if line.confidence < 0.65 { lowConfCount += 1 }
            if style.backgroundComplexity > 0.35 { complexBgCount += 1 }

            let rawCharBoundsDisp: [CGRect] = line.charBoundsNormalized.map { cb in
                CGRect(
                    x: cb.minX * pageSize.width,
                    y: cb.minY * pageSize.height,
                    width: cb.width * pageSize.width,
                    height: cb.height * pageSize.height
                )
            }
            let charBoundsDisp = ScannedCharacterGeometry.refine(
                text: text, rects: rawCharBoundsDisp, canvas: canvas, pageSize: pageSize,
                fontName: selectedPS, fontSize: style.fontSize
            )

            blocks.append(EditableTextBlock(
                pageIndex: pageIndex,
                originalText: text,
                editedText: text,
                originalBoundsDisplay: dispRect,
                editedBoundsDisplay: dispRect,
                originalPDFFontName: selectedPS,
                fontMatch: match,
                selectedFontName: selectedPS,
                originalFontSize: style.fontSize,
                fontSize: style.fontSize,
                originalColorRGBA: style.colorRGBA,
                colorRGBA: style.colorRGBA,
                backgroundColorRGBA: bgRGBA,
                isNewBlock: false,
                isDeleted: false,
                isScannedBlock: true,
                ocrConfidence: line.confidence,
                originalBaselineDisplayY: style.baselineDisplayY,
                characterSpacing: style.characterSpacing,
                originalCharacterSpacing: style.characterSpacing,
                skewAngleRadians: style.skewAngleRadians,
                estimatedBackgroundComplexity: style.backgroundComplexity,
                erasePatchRectDisplay: patchDisplayRect,
                originalInkLeftDisplayX: style.inkLeftDisplayX,
                ocrCharBoundsDisplay: charBoundsDisp
            ))
        }

        // 按视觉从上到下、从左到右排序，阅读顺序自然
        blocks.sort { a, b in
            let ay = pageSize.height - a.originalBoundsDisplay.maxY
            let by = pageSize.height - b.originalBoundsDisplay.maxY
            if abs(ay - by) > max(8, a.fontSize * 0.6) { return ay < by }
            return a.originalBoundsDisplay.minX < b.originalBoundsDisplay.minX
        }

        let info = ScannedPageEditInfo(
            isScannedPage: isScannedPage,
            isMixedPage: isMixedPage,
            ocrLineCount: blocks.count,
            lowConfidenceCount: lowConfCount,
            complexBackgroundCount: complexBgCount,
            failureMessage: blocks.isEmpty ? "未在当前页识别到可编辑文字（可能为纯图形/空白页，或扫描分辨率过低导致 OCR 识别失败）。可尝试「添加文字」手动插入。" : nil
        )
        return (blocks, info)
    }

    /// 仅提取原生 PDF 文本块（与 PDFTextEditService 共享的内部入口，避免重复走 OCR）。
    static func extractNativeOnlyBlocks(page: PDFPage, pageIndex: Int) throws -> [EditableTextBlock] {
        let crop = page.bounds(for: .cropBox)
        let pageTransform = page.transform(for: .mediaBox)
        guard let fullSel = page.selection(for: crop) else { return [] }
        let lineSelections = fullSel.selectionsByLine()
        var blocks: [EditableTextBlock] = []
        for sel in lineSelections {
            let rawStr = (sel.string ?? "").precomposedStringWithCanonicalMapping
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var dispBounds = sel.bounds(for: page).applying(pageTransform).standardized
            dispBounds.origin.x = max(0, dispBounds.origin.x)
            dispBounds.origin.y = max(0, dispBounds.origin.y)
            guard dispBounds.width >= 2, dispBounds.height >= 2 else { continue }
            let fontSize = max(6, dispBounds.height * 0.78)
            let match = PDFFontMatcher.match(pdfFontName: "Helvetica", sampleText: trimmed, size: fontSize)
            blocks.append(EditableTextBlock(
                pageIndex: pageIndex,
                originalText: trimmed, editedText: trimmed,
                originalBoundsDisplay: dispBounds, editedBoundsDisplay: dispBounds,
                originalPDFFontName: match.cleanPDFFontName, fontMatch: match,
                selectedFontName: match.matchedFontName,
                originalFontSize: fontSize, fontSize: fontSize,
                originalColorRGBA: [0, 0, 0, 1], colorRGBA: [0, 0, 0, 1],
                backgroundColorRGBA: nil, isNewBlock: false, isDeleted: false
            ))
        }
        return blocks
    }

    // MARK: - Vision OCR

    struct OCRLine {
        let text: String
        let confidence: Float
        let boundingBox: CGRect // 归一化，左下原点
        let charBoundsNormalized: [CGRect]
    }

    struct OCRRawLine {
        let text: String
        let confidence: Float
        let boundingBox: CGRect
        let charBoundsNormalized: [CGRect]
    }

    /// 评分：奖励清晰西文/数字与合理汉字，惩罚把西文逗号/句号误识成全角符号（如 ， ： ．）的候选。
    static func scoreOCRLine(_ s: String) -> Double {
        var cjk = 0, asciiAlnum = 0, badSym = 0, fullPunct = 0, asciiPunct = 0
        for ch in s {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { asciiAlnum += 1 }
            else if ch >= "\u{4E00}" && ch <= "\u{9FFF}" { cjk += 1 }
            else if "：，（）．＠〔〕".contains(ch) { fullPunct += 1 }
            else if ",:()".contains(ch) { asciiPunct += 1 }
            else if "×℃〕".contains(ch) { badSym += 1 }
        }
        _ = asciiPunct
        var score = 100.0 - Double(badSym) * 25.0 - Double(fullPunct) * 10.0
        if cjk >= 2 {
            score += Double(cjk) * 4.0 - Double(asciiAlnum) * 1.5
        } else {
            score += Double(asciiAlnum) * 0.4
        }
        return score
    }

    static func mergeDualOCR(enLines: [OCRRawLine], zhLines: [OCRRawLine], pageSize: CGSize) -> [OCRLine] {
        func toDisplayRect(_ b: CGRect) -> CGRect {
            CGRect(x: b.minX * pageSize.width, y: b.minY * pageSize.height, width: b.width * pageSize.width, height: b.height * pageSize.height)
        }
        struct Cand {
            let line: OCRRawLine
            let rect: CGRect
            let score: Double
        }
        let allCands: [Cand] = (enLines + zhLines).compactMap { l in
            let t = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return Cand(line: l, rect: toDisplayRect(l.boundingBox), score: scoreOCRLine(t))
        }
        let sorted = allCands.sorted { $0.score > $1.score }
        var chosen: [Cand] = []
        for cand in sorted {
            var matchedIdx: Int? = nil
            for (i, c) in chosen.enumerated() {
                let ix = max(0, min(cand.rect.maxX, c.rect.maxX) - max(cand.rect.minX, c.rect.minX))
                let iy = max(0, min(cand.rect.maxY, c.rect.maxY) - max(cand.rect.minY, c.rect.minY))
                let minH = min(cand.rect.height, c.rect.height)
                let overlapRatioY = minH > 0 ? iy / minH : 0
                let ixRatio = min(cand.rect.width, c.rect.width) > 0 ? ix / min(cand.rect.width, c.rect.width) : 0
                // 同行判定：垂直重叠 >= 55% 且水平重叠 >= 30%
                if overlapRatioY >= 0.55 && ixRatio >= 0.3 {
                    matchedIdx = i
                    break
                }
            }
            if let idx = matchedIdx {
                let cur = chosen[idx]
                // 选取分数高的文字，但框取两者并集防止丢字；若分数接近且一个明显更宽，取更宽者文字
                let winnerIsCand: Bool
                if cur.score >= cand.score + 3 { winnerIsCand = false }
                else if cand.score >= cur.score + 3 { winnerIsCand = true }
                else { winnerIsCand = cand.line.text.count >= cur.line.text.count }
                let winnerText = winnerIsCand ? cand.line.text : cur.line.text
                let winnerCharBounds = winnerIsCand ? cand.line.charBoundsNormalized : cur.line.charBoundsNormalized
                // 框采用「文字胜出候选」的原生行框（避免取并集把相邻行框/上方细线合并进来放大框高），
                // 但仅当两个框宽度差异悬殊（短词被并入长句）且分数相当时保留覆盖更全的原生框。
                let winnerBox = winnerIsCand ? cand.rect : cur.rect
                let norm = CGRect(x: winnerBox.minX / pageSize.width, y: winnerBox.minY / pageSize.height,
                                  width: winnerBox.width / pageSize.width, height: winnerBox.height / pageSize.height)
                chosen[idx] = Cand(line: OCRRawLine(text: winnerText, confidence: max(cur.line.confidence, cand.line.confidence), boundingBox: norm, charBoundsNormalized: winnerCharBounds), rect: winnerBox, score: max(cur.score, cand.score))
            } else {
                chosen.append(cand)
            }
        }
        return chosen.map { OCRLine(text: $0.line.text.trimmingCharacters(in: .whitespacesAndNewlines), confidence: $0.line.confidence, boundingBox: $0.line.boundingBox, charBoundsNormalized: $0.line.charBoundsNormalized) }
    }

    /// 从 Vision 识别候选中提取与 trimmed 字符串逐字符对应的归一化外接框（缺失字符如空格按相邻框线性插值补齐）。
    private static func extractCharBoxesNormalized(candidate: VNRecognizedText, raw: String, trimmed: String, fallbackLineBox: CGRect) -> [CGRect] {
        guard !trimmed.isEmpty else { return [] }
        var startIdx = raw.startIndex
        while startIdx < raw.endIndex && raw[startIdx].isWhitespace { startIdx = raw.index(after: startIdx) }
        var endIdx = raw.endIndex
        while endIdx > startIdx {
            let prev = raw.index(before: endIdx)
            if raw[prev].isWhitespace { endIdx = prev } else { break }
        }
        var rawBoxes: [CGRect?] = []
        var cur = startIdx
        while cur < endIdx {
            let next = raw.index(after: cur)
            if let rect = (try? candidate.boundingBox(for: cur..<next))?.boundingBox,
               !rect.isNull, !rect.isEmpty, rect.width > 0, rect.height > 0 {
                rawBoxes.append(rect)
            } else {
                rawBoxes.append(nil)
            }
            cur = next
        }
        let n = rawBoxes.count
        guard n > 0 else { return [] }
        var result = [CGRect](repeating: .zero, count: n)
        let stepW = fallbackLineBox.width / CGFloat(n)
        for i in 0..<n {
            if let b = rawBoxes[i] {
                result[i] = b
            } else {
                let leftIdx = (0..<i).reversed().first { rawBoxes[$0] != nil }
                let rightIdx = ((i + 1)..<n).first { rawBoxes[$0] != nil }
                if let li = leftIdx, let ri = rightIdx, let lb = rawBoxes[li], let rb = rawBoxes[ri] {
                    let gap = max(0.0001, rb.minX - lb.maxX)
                    let segW = gap / CGFloat(ri - li - 1)
                    let x = lb.maxX + segW * CGFloat(i - li - 1)
                    let minY = min(lb.minY, rb.minY)
                    let maxY = max(lb.maxY, rb.maxY)
                    result[i] = CGRect(x: x, y: minY, width: max(0.0005, segW), height: max(0.0005, maxY - minY))
                } else {
                    result[i] = CGRect(
                        x: fallbackLineBox.minX + stepW * CGFloat(i),
                        y: fallbackLineBox.minY,
                        width: max(0.0005, stepW),
                        height: fallbackLineBox.height
                    )
                }
            }
        }
        return result
    }

    static func runSingleOCR(cg: CGImage, languages: [String]) -> [OCRRawLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = languages
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let cand = obs.topCandidates(1).first else { return nil }
            let raw = cand.string
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let charBoxes = extractCharBoxesNormalized(candidate: cand, raw: raw, trimmed: trimmed, fallbackLineBox: obs.boundingBox)
            return OCRRawLine(text: trimmed, confidence: cand.confidence, boundingBox: obs.boundingBox, charBoundsNormalized: charBoxes)
        }
    }

    static func runVisionOCR(page: PDFPage, pageIndex: Int, dpi: CGFloat = 240) throws -> [OCRLine] {
        guard let cg = Rasterizer.render(page: page, dpi: dpi, maxPixelDimension: 7000, transparent: false, grayscale: false) else {
            throw PDFEngineError.writeFailed("第 \(pageIndex + 1) 页渲染失败，无法执行 OCR")
        }
        let available = (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []
        func has(_ lang: String) -> Bool { available.contains { $0.caseInsensitiveCompare(lang) == .orderedSame } }
        let enLangs = has("en-US") ? ["en-US"] : (has("en-GB") ? ["en-GB"] : [])
        let zhLangs = (has("zh-Hans") ? ["zh-Hans"] : []) + (has("en-US") ? ["en-US"] : [])
        guard !enLangs.isEmpty || !zhLangs.isEmpty else { return [] }

        let enLines = enLangs.isEmpty ? [] : runSingleOCR(cg: cg, languages: enLangs)
        let zhLines = zhLangs.isEmpty ? enLines : runSingleOCR(cg: cg, languages: zhLangs)
        if zhLangs.isEmpty { return enLines.map { OCRLine(text: $0.text, confidence: $0.confidence, boundingBox: $0.boundingBox, charBoundsNormalized: $0.charBoundsNormalized) } }

        return mergeDualOCR(enLines: enLines, zhLines: zhLines, pageSize: page.gerbeeDisplaySize)
    }

    // MARK: - 墨迹测量与字体匹配

    private static let latinCandidateNames = [
        "HelveticaNeue", "HelveticaNeue-Medium", "HelveticaNeue-Bold",
        "Helvetica", "Helvetica-Bold", "ArialMT", "Arial-BoldMT",
        "TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT", "Georgia", "Georgia-Bold",
    ]
    private static let cjkCandidateNames = [
        "PingFangSC-Regular", "PingFangSC-Medium", "PingFangSC-Semibold",
        "STHeitiSC-Light", "STSongti-SC-Regular", "Heiti SC",
        "HelveticaNeue", "HelveticaNeue-Bold", "ArialMT",
    ]

    private struct TemplateMask {
        let w: Int, h: Int, v: [Float]
    }

    /// 渲染「基线对齐字身带」模板：画布左下角为基线起点，截取 y ∈ [0, capHeight] 高度范围（对应原墨迹的基线以上 capPx 带，不受 descender 干扰）。
    private static func renderTemplate(text: String, font: NSFont) -> TemplateMask? {
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(attr)
        let capH = max(10, font.capHeight)
        let pad: CGFloat = 16
        let natW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let w = Int(ceil(natW)) + Int(pad * 2) + 40
        let h = Int(ceil(capH)) + Int(pad * 2) + 30
        guard w > 2, h > 2, w * h < 16_000_000 else { return nil }
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
        buf.initialize(repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            buf.deallocate(); return nil
        }
        let baselineYPx = pad + 10 // 基线位置
        c.textPosition = CGPoint(x: pad, y: baselineYPx)
        CTLineDraw(line, c)

        // CGContext 原始位图行 0 在图像顶部，而 CTM 基线 y 自下而上递增；字身带在 buf 中的行区间需做上下翻转映射
        let yCTMTop = min(h - 1, Int(baselineYPx + capH.rounded(.up)))
        let yCTMBottom = max(0, Int(baselineYPx))
        let rowTop = max(0, h - 1 - yCTMTop)
        let rowBottom = min(h - 1, h - 1 - yCTMBottom)
        var minX = w, maxX = -1
        for y in rowTop...rowBottom {
            let row = y * w * 4
            for x in 0..<w where buf[row + x * 4 + 3] > 50 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
            }
        }
        guard maxX >= minX, rowBottom >= rowTop else { buf.deallocate(); return nil }
        let tw = maxX - minX + 1, th = rowBottom - rowTop + 1
        var out = [Float](repeating: 0, count: tw * th)
        for y in 0..<th {
            let srcRow = (rowTop + y) * w * 4
            for x in 0..<tw { out[y * tw + x] = Float(buf[srcRow + (x + minX) * 4 + 3]) / 255.0 }
        }
        buf.deallocate()
        return TemplateMask(w: tw, h: th, v: out)
    }

    private static func resizeMask(_ v: [Float], _ w: Int, _ h: Int, _ tw: Int, _ th: Int) -> [Float] {
        var out = [Float](repeating: 0, count: tw * th)
        v.withUnsafeBufferPointer { srcB in
            out.withUnsafeMutableBufferPointer { dstB in
                guard let src = srcB.baseAddress, let dst = dstB.baseAddress else { return }
                let ratioY = Float(h) / Float(th), ratioX = Float(w) / Float(tw)
                for y in 0..<th {
                    let fy = (Float(y) + 0.5) * ratioY - 0.5
                    let y0 = max(0, min(h - 1, Int(floor(fy)))), y1 = min(h - 1, y0 + 1)
                    let dy = max(0, min(1, fy - Float(y0)))
                    let r0 = src.advanced(by: y0 * w), r1 = src.advanced(by: y1 * w)
                    let orow = dst.advanced(by: y * tw)
                    for x in 0..<tw {
                        let fx = (Float(x) + 0.5) * ratioX - 0.5
                        let x0 = max(0, min(w - 1, Int(floor(fx)))), x1 = min(w - 1, x0 + 1)
                        let dx = max(0, min(1, fx - Float(x0)))
                        orow[x] = (r0[x0] * (1 - dx) + r0[x1] * dx) * (1 - dy) + (r1[x0] * (1 - dx) + r1[x1] * dx) * dy
                    }
                }
            }
        }
        return out
    }

    nonisolated(unsafe) private static var templateCache: [String: TemplateMask?] = [:]
    private static let templateCacheLock = NSLock()

    private static func cachedTemplate(text: String, font: NSFont) -> TemplateMask? {
        let key = "\(font.fontName)|\(text)"
        templateCacheLock.lock()
        if let cached = templateCache[key] {
            templateCacheLock.unlock()
            return cached
        }
        templateCacheLock.unlock()
        let made = renderTemplate(text: text, font: font)
        templateCacheLock.lock()
        if templateCache.count > 1500 { templateCache.removeAll() }
        templateCache[key] = made
        templateCacheLock.unlock()
        return made
    }

    private static func compareMasks(target: [Float], tw: Int, th: Int, tpl: TemplateMask) -> (iou: Float, thicknessDiff: Float) {
        let scaleF = Float(th) / Float(tpl.h)
        let sw = max(4, min(1200, Int((Float(tpl.w) * scaleF).rounded())))
        let scaled = resizeMask(tpl.v, tpl.w, tpl.h, sw, th)
        let cw = max(tw, sw) + 16
        let tOff = (cw - tw) / 2, sOff = (cw - sw) / 2
        var inter: Float = 0, union: Float = 0
        var tArea: Float = 0, sArea: Float = 0, sharedN: Float = 0
        target.withUnsafeBufferPointer { tBuf in
            scaled.withUnsafeBufferPointer { sBuf in
                guard let tP = tBuf.baseAddress, let sP = sBuf.baseAddress else { return }
                for y in 0..<th {
                    let rowT = tP.advanced(by: y * tw)
                    let rowS = sP.advanced(by: y * sw)
                    for x in 0..<cw {
                        let tx = x - tOff, sx = x - sOff
                        let av = (tx >= 0 && tx < tw) ? rowT[tx] : 0
                        let bv = (sx >= 0 && sx < sw) ? rowS[sx] : 0
                        let a = av > 0.45, b = bv > 0.45
                        if a { tArea += 1 }
                        if b { sArea += 1 }
                        if a || b { union += 1 }
                        if a && b { inter += 1 }
                        if x >= tOff && x < tOff + tw {
                            if a && b { sharedN += 1 } else if a || b { sharedN += 1 }
                        }
                    }
                }
            }
        }
        _ = sharedN
        let iou = union > 0 ? inter / union : 0
        // 笔画粗细密度差 = (模板墨迹面积 - 原墨迹面积) / 画布面积；正数表示候选比原字粗
        let thicknessDiff = sArea > 0 && tArea > 0 ? (sArea - tArea) / Float(max(1, cw * th)) : 0
        return (iou, thicknessDiff)
    }

    static func estimateStyle(text: String, rectDisplay: CGRect, canvas: BitmapCanvas, scale: CGFloat, pageSize: CGSize)
        -> (style: ScannedGlyphStyle, bgRGBA: [CGFloat], patchDisplayRect: CGRect) {
        // 上下外扩仅 4pt 足够容纳字形 ascender，同时避免 OCR 行框外 6~10pt 处的表格横线被连通进字身带把 capPx 拉高
        // 上下外扩仅 2.2pt（约 9px）防止把紧贴行框下方的表格底线纳入窗口
        let padXPx = Int((3.0 * scale).rounded()), padYPx = Int((2.2 * scale).rounded())
        let pxX0 = max(0, Int((rectDisplay.minX * scale).rounded()) - padXPx)
        let pxY0 = max(0, Int(((pageSize.height - rectDisplay.maxY) * scale).rounded()) - padYPx)
        let pxW = max(2, min(canvas.width - pxX0, Int((rectDisplay.width * scale).rounded()) + padXPx * 2))
        let pxH = max(2, min(canvas.height - pxY0, Int((rectDisplay.height * scale).rounded()) + padYPx * 2))

        var lums = [Int](repeating: 255, count: pxW * pxH)
        for y in 0..<pxH {
            for x in 0..<pxW {
                lums[y * pxW + x] = lum(canvas.storage, canvas.bytesPerRow, pxX0 + x, pxY0 + y)
            }
        }
        let sorted = lums.sorted()
        let bgL = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.8))]
        let inkTh = max(35, bgL - 55)
        var m = [Float](repeating: 0, count: pxW * pxH)
        for i in 0..<(pxW * pxH) where lums[i] < inkTh { m[i] = 1 }

        // 1) 去除横向规则线（单行长段 >= 38% 框宽）
        var cleaned = m
        for y in 0..<pxH {
            var x = 0
            while x < pxW {
                if m[y * pxW + x] > 0.5 {
                    var e = x; while e < pxW && m[y * pxW + e] > 0.5 { e += 1 }
                    if e - x >= max(40, pxW * 38 / 100) {
                        for xx in x..<e { cleaned[y * pxW + xx] = 0 }
                    }
                    x = e
                } else { x += 1 }
            }
        }

        // 2) 连通域分析：剔除噪点、竖表格线、微倾横表格线，以及碰触上下边缘的邻行文字碎片
        struct GlyphComp {
            let pixels: [Int]
            let minX: Int, maxX: Int, minY: Int, maxY: Int
            var w: Int { maxX - minX + 1 }
            var h: Int { maxY - minY + 1 }
            var centerX: Double { Double(minX + maxX) * 0.5 }
            var centerY: Double { Double(minY + maxY) * 0.5 }
        }
        var compId = [Int](repeating: 0, count: pxW * pxH)
        var rawComps: [GlyphComp] = []
        var nextId = 1
        for start in 0..<(pxW * pxH) where cleaned[start] > 0.5 && compId[start] == 0 {
            var stack = [start]
            compId[start] = nextId
            var pix: [Int] = []
            var cMinX = pxW, cMaxX = -1, cMinY = pxH, cMaxY = -1
            while let cur = stack.popLast() {
                pix.append(cur)
                let cx = cur % pxW, cy = cur / pxW
                if cx < cMinX { cMinX = cx }; if cx > cMaxX { cMaxX = cx }
                if cy < cMinY { cMinY = cy }; if cy > cMaxY { cMaxY = cy }
                // 8-连通可把微倾横表格线完整聚成单个连通域便于整体剔除
                for dy in -1...1 {
                    for dx in -1...1 where !(dx == 0 && dy == 0) {
                        let nx = cx + dx, ny = cy + dy
                        if nx >= 0 && nx < pxW && ny >= 0 && ny < pxH {
                            let ni = ny * pxW + nx
                            if cleaned[ni] > 0.5 && compId[ni] == 0 {
                                compId[ni] = nextId
                                stack.append(ni)
                            }
                        }
                    }
                }
            }
            rawComps.append(GlyphComp(pixels: pix, minX: cMinX, maxX: cMaxX, minY: cMinY, maxY: cMaxY))
            nextId += 1
        }

        var filtered = [Float](repeating: 0, count: pxW * pxH)
        var glyphComps: [GlyphComp] = []
        let maxArea = rawComps.map { $0.pixels.count }.max() ?? 10
        for c in rawComps {
            guard c.pixels.count >= max(4, maxArea / 150) else { continue }
            // 剔除贯穿全高的竖表格线
            let isFullHeightBar = c.h >= Int(Double(pxH) * 0.88) && (c.minY <= 2 || c.maxY >= pxH - 3) && c.w <= max(18, pxH / 3)
            if isFullHeightBar { continue }
            // 剔除微倾横表格线（水平跨度 >= max(55, pxW * 0.28) 且平均列厚 <= 14px）
            if c.w >= max(55, Int(Double(pxW) * 0.28)) {
                let avgColThickness = Double(c.pixels.count) / Double(max(1, c.w))
                if avgColThickness <= 14.0 { continue }
            }
            // 剔除紧贴窗口最上边/最下边且中心偏离主文字带的邻行残片（例如下一行字母顶部探入 padYPx 边缘）
            let touchesTop = c.minY <= 1
            let touchesBottom = c.maxY >= pxH - 2
            if (touchesTop && c.centerY < Double(pxH) * 0.16 && c.h < Int(Double(pxH) * 0.35))
                || (touchesBottom && c.centerY > Double(pxH) * 0.84 && c.h < Int(Double(pxH) * 0.35)) {
                continue
            }
            glyphComps.append(c)
            for p in c.pixels { filtered[p] = 1 }
        }
        if glyphComps.isEmpty {
            glyphComps = rawComps
            filtered = cleaned
        }

        var minX = pxW, minY = pxH, maxX = -1, maxY = -1
        for y in 0..<pxH {
            for x in 0..<pxW where filtered[y * pxW + x] > 0.5 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, !glyphComps.isEmpty else {
            let fallbackSize = max(8, rectDisplay.height * 0.72)
            let bg = medianBackground(canvas: canvas, around: rectDisplay, pageSize: pageSize, scale: scale)
            let st = ScannedGlyphStyle(
                fontSize: fallbackSize, characterSpacing: 0, fontPostScriptName: "Helvetica",
                colorRGBA: [0.15, 0.15, 0.15, 1], baselineDisplayY: rectDisplay.minY + rectDisplay.height * 0.2,
                inkLeftDisplayX: rectDisplay.minX, inkCapHeightPt: fallbackSize * 0.7,
                skewAngleRadians: 0,
                backgroundComplexity: 0.2, styleMatchScore: 0
            )
            return (st, bg, erasePatchRect(for: rectDisplay, pageSize: pageSize))
        }

        // 3) 基于真实字形连通域估计行倾斜角、基线与字身高度（绝不受表格线、邻行字或长行斜率拖累）
        let compHeights = glyphComps.map(\.h).sorted()
        let refGlyphH = compHeights[min(compHeights.count - 1, Int(Double(compHeights.count) * 0.75))]
        // 挑出正常字高构件（过滤掉逗号、句号、短横线、冒号点等小标点）
        let mainGlyphs = glyphComps.filter { $0.h >= max(5, Int(Double(refGlyphH) * 0.55)) }
        let usableGlyphs = mainGlyphs.count >= 3 ? mainGlyphs : glyphComps

        var skewAngleRad: CGFloat = 0
        var slopePx: Double = 0
        let spanX = maxX - minX + 1
        if spanX >= 80 && usableGlyphs.count >= 4 {
            let pts = usableGlyphs.map { (x: $0.centerX, y: Double($0.maxY)) }
            let n = Double(pts.count)
            let meanX = pts.reduce(0.0) { $0 + $1.x } / n
            let meanY = pts.reduce(0.0) { $0 + $1.y } / n
            var num = 0.0, den = 0.0
            for p in pts {
                let dx = p.x - meanX
                num += dx * (p.y - meanY)
                den += dx * dx
            }
            if den > 100 {
                let candidateSlope = num / den
                var residuals = pts.map { abs($0.y - (meanY + candidateSlope * ($0.x - meanX))) }
                residuals.sort()
                let medianRes = residuals[residuals.count / 2]
                let angle = atan(-candidateSlope)
                let maxRad = 3.5 * Double.pi / 180.0
                let minRad = 0.12 * Double.pi / 180.0
                if abs(angle) <= maxRad && abs(angle) >= minRad && medianRes <= max(6.0, Double(refGlyphH) * 0.18) {
                    skewAngleRad = CGFloat(angle)
                    slopePx = candidateSlope
                }
            }
        }

        // 去倾斜后在每个主字形连通域上取精确底端（基线）与顶端（字身顶）：
        // 基线取 60% 分位（跳过 g/p/y/q/逗号 等下伸部），字身顶取 20% 分位（捕捉大写字母与 ascender 高度）。
        var corrGlyphBottoms = usableGlyphs.map { Double($0.maxY) - ($0.centerX - Double(minX)) * slopePx }
        corrGlyphBottoms.sort()
        let leftBaselinePx = CGFloat(corrGlyphBottoms[min(corrGlyphBottoms.count - 1, Int(Double(corrGlyphBottoms.count) * 0.60))])
        let leftBaselineInt = Int(leftBaselinePx.rounded())

        var corrGlyphTops = usableGlyphs.map { Double($0.minY) - ($0.centerX - Double(minX)) * slopePx }
        corrGlyphTops.sort()
        let corrTopYFloat = corrGlyphTops[min(corrGlyphTops.count - 1, Int(Double(corrGlyphTops.count) * 0.18))]
        let corrTopY = Int(corrTopYFloat.rounded())
        let capPx = max(6, leftBaselineInt - corrTopY + 1)

        // 去倾斜后的水平字身带掩膜（用于精确字体/字重模板匹配）
        let cMinX = minX, cMaxX = maxX
        let tw = max(1, cMaxX - cMinX + 1), th = max(1, capPx)
        var sub = [Float](repeating: 0, count: tw * th)
        var inkCount = 0
        for c in glyphComps {
            for p in c.pixels {
                let x = p % pxW, y = p / pxW
                let cy = y - Int((Double(x - minX) * slopePx).rounded())
                let sy = cy - corrTopY
                if sy >= 0 && sy < th && x >= cMinX && x <= cMaxX {
                    sub[sy * tw + (x - cMinX)] = 1
                    inkCount += 1
                }
            }
        }
        let density = Double(inkCount) / Double(max(1, tw * capPx))

        // 墨迹颜色：取字身带内亮度 20% ~ 55% 分位区间均值（避开极黑噪点与边缘抗锯齿浅灰，还原原稿真实炭灰/深黑墨色）
        var darkPix: [(Int, Int, Int, Int)] = []
        for c in glyphComps {
            for p in c.pixels {
                let x = p % pxW, y = p / pxW
                let cy = y - Int((Double(x - minX) * slopePx).rounded())
                guard cy >= corrTopY && cy <= leftBaselineInt else { continue }
                let o = (pxY0 + y) * canvas.bytesPerRow + (pxX0 + x) * 4
                let l = (Int(canvas.storage[o]) * 299 + Int(canvas.storage[o + 1]) * 587 + Int(canvas.storage[o + 2]) * 114) / 1000
                darkPix.append((l, Int(canvas.storage[o]), Int(canvas.storage[o + 1]), Int(canvas.storage[o + 2])))
            }
        }
        darkPix.sort { $0.0 < $1.0 }
        let loIdx = min(darkPix.count - 1, Int(Double(darkPix.count) * 0.20))
        let hiIdx = max(loIdx + 1, min(darkPix.count, Int(Double(darkPix.count) * 0.55)))
        let sampleN = max(1, hiIdx - loIdx)
        var sr = 0, sg = 0, sb = 0
        for i in loIdx..<hiIdx { sr += darkPix[i].1; sg += darkPix[i].2; sb += darkPix[i].3 }
        let colorRGBA: [CGFloat] = [
            CGFloat(sr) / CGFloat(sampleN) / 255.0,
            CGFloat(sg) / CGFloat(sampleN) / 255.0,
            CGFloat(sb) / CGFloat(sampleN) / 255.0,
            1,
        ]

        // 背景复杂度：彩色像素占比（印章蓝色或彩色底纹）+ 非均匀背景波动
        var chromaticCount = 0, totalSampled = 0
        for i in stride(from: 0, to: pxW * pxH, by: 3) {
            let x = i % pxW, y = i / pxW
            if filtered[y * pxW + x] > 0.5 || lums[i] > bgL - 25 { continue }
            let o = (pxY0 + y) * canvas.bytesPerRow + (pxX0 + x) * 4
            let r = Int(canvas.storage[o]), g = Int(canvas.storage[o + 1]), b = Int(canvas.storage[o + 2])
            let mx = max(r, g, b), mn = min(r, g, b)
            if mx - mn > 22 && mx > 60 { chromaticCount += 1 }
            totalSampled += 1
        }
        let colorRatio = totalSampled > 20 ? Float(chromaticCount) / Float(totalSampled) : 0
        // 墨迹周围局部方差估计
        var localVar = 0.0
        let bgSample = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.85))]
        let lowDiff = sorted.filter { abs($0 - bgSample) > 18 && $0 >= inkTh }.count
        localVar = Double(lowDiff) / Double(max(1, sorted.count))
        let complexity = min(1.0, Float(max(0, Double(colorRatio) * 1.5 + localVar * 1.2)))

        // 模板匹配字体候选
        let hasCJK = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let names = hasCJK ? cjkCandidateNames : latinCandidateNames
        var fontPool: [NSFont] = []
        for name in names where NSFont(name: name, size: 100) != nil {
            if let f = NSFont(name: name, size: 100) { fontPool.append(f) }
        }
        if fontPool.isEmpty { fontPool = [NSFont.systemFont(ofSize: 100)] }

        let HN = 28
        let tWn = max(4, min(1000, Int((Double(tw) * Double(HN) / Double(th)).rounded())))
        let tNorm = resizeMask(sub, tw, th, tWn, HN)

        var bestScore: Float = -10
        var bestPS = "Helvetica"
        var bestSize: CGFloat = CGFloat(capPx) / scale

        for font in fontPool {
            let isBold = NSFontManager.shared.traits(of: font).contains(.boldFontMask)
                || font.fontName.lowercased().contains("semibold")
            guard let tpl = cachedTemplate(text: text, font: font) else { continue }
            // 用字体真实 capHeight（100pt 下约 71pt）与去倾斜实测 capPx 精确换算字号；
            // 同时结合去倾斜后的有效行框高度做合理上下界保护，避免异常噪声导致字号塌缩或飞大。
            let capAt100 = max(20, font.capHeight)
            let fsH = CGFloat(capPx) / scale * (100.0 / capAt100)
            let skewSpanPt = abs(rectDisplay.width * tan(skewAngleRad))
            let effBoxH = max(8, rectDisplay.height - skewSpanPt * 0.65)
            let minReasonableFS = max(6, effBoxH * 0.48)
            let maxReasonableFS = max(minReasonableFS + 2, effBoxH * 1.38)
            let fs = max(minReasonableFS, min(min(180, fsH), maxReasonableFS))

            let tplScalePx = CGFloat(capPx) / CGFloat(max(1, tpl.h))
            let tplExpectedPxW = CGFloat(tpl.w) * tplScalePx
            let actualW = CGFloat(tw)
            let widthRatio = Double(actualW / max(1, tplExpectedPxW))
            let cmp = compareMasks(target: tNorm, tw: tWn, th: HN, tpl: tpl)
            let iou = cmp.iou
            let widthDev = abs(log(max(0.2, widthRatio)))
            let widthPenalty = Float(min(1.2, widthDev)) * 0.42
            // 笔画厚度非对称惩罚：扫描件抗锯齿会让墨迹偏胖，候选比原字粗重罚；同时当原字墨迹密度偏细（<0.30）时额外抑制 Bold 误判
            let td = cmp.thicknessDiff
            let boldOverPenalty: Float = (isBold && density < 0.30) ? 0.14 : 0
            let thicknessPenalty: Float = (td > 0.008 ? td * 7.0 : (-td) * 2.2) + boldOverPenalty
            let lown = font.fontName.lowercased()
            let sansPrior: Float = lown.contains("times") || lown.contains("georgia") ? -0.16 : ((lown.contains("helvetica") || lown.contains("arial")) ? 0.03 : 0)
            let score = iou - widthPenalty - thicknessPenalty + sansPrior
            if score > bestScore {
                bestScore = score
                bestPS = font.fontName
                bestSize = fs
            }
        }

        let chosenFont = NSFont(name: bestPS, size: bestSize) ?? NSFont.systemFont(ofSize: bestSize)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: chosenFont]))
        let natW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let inkWpt = CGFloat(cMaxX - cMinX + 1) / scale
        let kern = max(-bestSize * 0.03, min(bestSize * 0.08, (inkWpt - natW) / CGFloat(max(1, text.count - 1))))

        // 左端点处基线换算（配合倾斜角旋转绘制，确保整行首尾都精准落在原扫描基线上）
        let baselineFromTopPt = (CGFloat(pxY0) + leftBaselinePx + 0.5) / scale
        let baselineY = pageSize.height - baselineFromTopPt
        let inkLeftX = CGFloat(pxX0 + cMinX) / scale

        let style = ScannedGlyphStyle(
            fontSize: bestSize,
            characterSpacing: kern,
            fontPostScriptName: bestPS,
            colorRGBA: colorRGBA,
            baselineDisplayY: baselineY,
            inkLeftDisplayX: inkLeftX,
            inkCapHeightPt: CGFloat(capPx) / scale,
            skewAngleRadians: skewAngleRad,
            backgroundComplexity: complexity,
            styleMatchScore: max(0, min(1, bestScore))
        )
        let bg = medianBackground(canvas: canvas, around: rectDisplay, pageSize: pageSize, scale: scale)
        return (style, bg, erasePatchRect(for: rectDisplay, pageSize: pageSize))
    }

    static func erasePatchRect(for rect: CGRect, pageSize: CGSize) -> CGRect {
        let padX: CGFloat = 2.5, padTop: CGFloat = 1.5, padBottom: CGFloat = 1.2
        let minX = max(0, rect.minX - padX)
        let maxX = min(pageSize.width, rect.maxX + padX)
        let minY = max(0, rect.minY - padBottom)
        let maxY = min(pageSize.height, rect.maxY + padTop)
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    private static func medianBackground(canvas: BitmapCanvas, around dispRect: CGRect, pageSize: CGSize, scale: CGFloat) -> [CGFloat] {
        // 在行框外侧上下 2~5pt 处采样（避开左右表格竖线），取高亮度像素中位数作为纸色
        let leftPt = dispRect.minX + min(12, dispRect.width * 0.1)
        let rightPt = dispRect.maxX - min(12, dispRect.width * 0.1)
        let xs = stride(from: leftPt, through: max(leftPt, rightPt), by: max(2, (rightPt - leftPt) / 20)).map { $0 }
        let sampleRowsTop = [dispRect.maxY + 2.5, dispRect.maxY + 4.5]
        let sampleRowsBottom = [dispRect.minY - 2.5, dispRect.minY - 4.5]
        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        for yPt in sampleRowsTop + sampleRowsBottom where yPt >= 0 && yPt < pageSize.height {
            for xPt in xs {
                let px = Int(xPt * scale), py = Int((pageSize.height - yPt) * scale)
                guard px >= 0, px < canvas.width, py >= 0, py < canvas.height else { continue }
                if lum(canvas.storage, canvas.bytesPerRow, px, py) < 205 { continue }
                let o = py * canvas.bytesPerRow + px * 4
                rs.append(Int(canvas.storage[o]))
                gs.append(Int(canvas.storage[o + 1]))
                bs.append(Int(canvas.storage[o + 2]))
            }
        }
        if rs.isEmpty { return [0.96, 0.96, 0.96, 1] }
        rs.sort(); gs.sort(); bs.sort()
        let m = rs.count / 2
        return [CGFloat(rs[m]) / 255, CGFloat(gs[m]) / 255, CGFloat(bs[m]) / 255, 1]
    }

    // MARK: - 局部背景修复擦除（保护表格线，绝不盖纯白块）

    /// 在给定 300 DPI 整页位图上，就地修复指定显示坐标区域的被替换字形，返回修复后的小块 CGImage 与对应页面框。
    static func makeRepairedPatch(pageCanvas: BitmapCanvas, patchDisplayRect: CGRect, pageDisplaySize: CGSize, scale: CGFloat,
                                  lossless: Bool = false)
        -> (image: CGImage, rect: CGRect)? {
        // 严格删字补丁向内对齐像素，绝不因浮点取整扩到相邻保留字。
        let minRule: FloatingPointRoundingRule = lossless ? .up : .down
        let maxRule: FloatingPointRoundingRule = lossless ? .down : .up
        let epsilon: CGFloat = lossless ? 0.000001 : 0
        let pxX0 = max(0, Int((patchDisplayRect.minX * scale - epsilon).rounded(minRule)))
        let pxY0 = max(0, Int(((pageDisplaySize.height - patchDisplayRect.maxY) * scale - epsilon).rounded(minRule)))
        let pxX1 = min(pageCanvas.width, Int((patchDisplayRect.maxX * scale + epsilon).rounded(maxRule)))
        let pxY1 = min(pageCanvas.height, Int(((pageDisplaySize.height - patchDisplayRect.minY) * scale + epsilon).rounded(maxRule)))
        let w = pxX1 - pxX0, h = pxY1 - pxY0
        guard w >= 4, h >= 4 else { return nil }

        let canvas = BitmapCanvas(width: w, height: h)
        for y in 0..<h {
            memcpy(canvas.storage.advanced(by: y * w * 4),
                   pageCanvas.storage.advanced(by: (pxY0 + y) * pageCanvas.bytesPerRow + pxX0 * 4), w * 4)
        }

        eraseGlyphsInBuffer(buf: canvas.storage, w: w, h: h, globalStorage: pageCanvas.storage,
                            globalWidth: pageCanvas.width, globalHeight: pageCanvas.height,
                            globalRowStride: pageCanvas.bytesPerRow, globalOriginX: pxX0, globalOriginY: pxY0,
                            preserveBackgroundEdges: lossless)
        if lossless {
            // 只覆盖真正修复的墨迹及两源像素抗锯齿外沿。其它背景/规则线透明，避免补丁在
            // 不同缩放下重采样原纸纹；外沿补足 144 DPI 下采样覆盖率，防止弧形笔画透出。
            var changed = [Bool](repeating: false, count: w * h)
            var inkEdge = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let local = (y * w + x) * 4
                    let original = (pxY0 + y) * pageCanvas.bytesPerRow + (pxX0 + x) * 4
                    changed[y * w + x] = canvas.storage[local] != pageCanvas.storage[original]
                        || canvas.storage[local + 1] != pageCanvas.storage[original + 1]
                        || canvas.storage[local + 2] != pageCanvas.storage[original + 2]
                    let before = (Int(pageCanvas.storage[original]) * 299 + Int(pageCanvas.storage[original + 1]) * 587
                                  + Int(pageCanvas.storage[original + 2]) * 114) / 1000
                    let after = (Int(canvas.storage[local]) * 299 + Int(canvas.storage[local + 1]) * 587
                                 + Int(canvas.storage[local + 2]) * 114) / 1000
                    inkEdge[y * w + x] = changed[y * w + x] && after - before >= 20
                }
            }
            for y in 0..<h {
                for x in 0..<w {
                    // 两源像素边带不扩沿；即使几何框不相交，非整数缩放时仍可能
                    // 与相邻保留框落在同一显示像素，必须让未修复的纸纹保持透明。
                    let interior = x >= 2 && x < w - 2 && y >= 2 && y < h - 2
                    let covered = changed[y * w + x] || (interior && ((y - 2)...(y + 2)).contains { row in
                        ((x - 2)...(x + 2)).contains { inkEdge[row * w + $0] }
                    })
                    if !covered {
                        let local = (y * w + x) * 4
                        canvas.storage[local] = 0
                        canvas.storage[local + 1] = 0
                        canvas.storage[local + 2] = 0
                        canvas.storage[local + 3] = 0
                    }
                }
            }
        }

        guard let cg = canvas.makeImage() else { return nil }
        let patchImage: CGImage
        if lossless {
            patchImage = cg
        } else {
            // 整行替换沿用 JPEG；严格局部删除使用无损图，避免边缘重压缩损伤原字。
            guard let jpegData = Rasterizer.encode(cg, format: .jpeg, jpegQuality: 0.94),
                  let src = CGImageSourceCreateWithData(jpegData as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            patchImage = decoded
        }
        // 精确回算实际像素对应显示框，保证 1:1 对齐原底图
        let actualRect = CGRect(
            x: CGFloat(pxX0) / scale,
            y: pageDisplaySize.height - CGFloat(pxY1) / scale,
            width: CGFloat(w) / scale,
            height: CGFloat(h) / scale
        )
        return (patchImage, actualRect)
    }

    static func eraseGlyphsInBuffer(buf: UnsafeMutablePointer<UInt8>, w: Int, h: Int,
                                            globalStorage: UnsafePointer<UInt8>, globalWidth: Int, globalHeight: Int,
                                            globalRowStride: Int, globalOriginX: Int, globalOriginY: Int,
                                            preserveBackgroundEdges: Bool = false) {
        let pitch = w * 4
        func lumLocal(_ x: Int, _ y: Int) -> Int {
            let o = y * pitch + x * 4
            return (Int(buf[o]) * 299 + Int(buf[o + 1]) * 587 + Int(buf[o + 2]) * 114) / 1000
        }
        func lumGlobal(_ gx: Int, _ gy: Int) -> Int {
            guard gx >= 0, gy >= 0, gx < globalWidth, gy < globalHeight else { return 255 }
            let o = gy * globalRowStride + gx * 4
            return (Int(globalStorage[o]) * 299 + Int(globalStorage[o + 1]) * 587 + Int(globalStorage[o + 2]) * 114) / 1000
        }

        var ring: [Int] = []
        for x in 0..<w { ring.append(lumLocal(x, 0)); ring.append(lumLocal(x, h - 1)) }
        for y in 0..<h { ring.append(lumLocal(0, y)); ring.append(lumLocal(w - 1, y)) }
        ring.sort()
        let bgL = ring[ring.count * 3 / 4]
        let hardTh = max(30, bgL - 45)
        let lineTh = max(35, bgL - 20)

        var ink = [Bool](repeating: false, count: w * h)
        var lineCand = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let l = lumLocal(x, y)
                if l < hardTh { ink[y * w + x] = true }
                if l < lineTh { lineCand[y * w + x] = true }
            }
        }
        var protect = [Bool](repeating: false, count: w * h)

        // 逐字补丁只有数十像素宽，D/E/C 的横笔同样可能超过 45px，不能仅靠长度当表格线。
        // 横线必须连通到补丁外继续延伸；允许 ±3° 微倾与 1px 抗锯齿偏移。
        func horizontalLineExtendsOutside(leftX: Int, leftY: Int, rightX: Int, rightY: Int) -> Bool {
            let slope = max(-0.06, min(0.06, Double(rightY - leftY) / Double(max(1, rightX - leftX))))
            func extensionLength(startX: Int, startY: Int, direction: Int) -> Int {
                if direction < 0 && startX > 3 { return 0 }
                if direction > 0 && startX < w - 4 { return 0 }
                var outside = 0
                for distance in 1...28 {
                    let x = startX + distance * direction
                    let gx = globalOriginX + x
                    guard gx >= 0, gx < globalWidth else { break }
                    let expectedY = globalOriginY + startY + Int((slope * Double(distance * direction)).rounded())
                    let hit = (-1...1).contains { delta in lumGlobal(gx, expectedY + delta) < lineTh }
                    guard hit else { break }
                    if x < 0 || x >= w { outside += 1 }
                }
                return outside
            }
            let left = extensionLength(startX: leftX, startY: leftY, direction: -1)
            let right = extensionLength(startX: rightX, startY: rightY, direction: 1)
            return left >= 12 || right >= 12 || (left >= 6 && right >= 6)
        }

        // 1) 水平连续段足够长且在补丁外仍连通才保护。
        // 2) 微倾横线按连通域追踪，再以两端真实行号检查框外延伸。
        for y in 0..<h {
            var x = 0
            while x < w {
                if lineCand[y * w + x] {
                    var e = x; while e < w && lineCand[y * w + e] { e += 1 }
                    if e - x >= max(45, Int(Double(w) * 0.45)),
                       horizontalLineExtendsOutside(leftX: x, leftY: y, rightX: e - 1, rightY: y) {
                        for xx in x..<e {
                            protect[y * w + xx] = true
                            if y > 0 && lineCand[(y - 1) * w + xx] { protect[(y - 1) * w + xx] = true }
                            if y < h - 1 && lineCand[(y + 1) * w + xx] { protect[(y + 1) * w + xx] = true }
                        }
                    }
                    x = e
                } else { x += 1 }
            }
        }
        // 微倾横线追踪（BFS/连通域，识别细长横条：高度小、水平跨度大，避开高大的文字连通域）
        var hVisited = [Bool](repeating: false, count: w * h)
        let minTiltedSpan = max(90, Int(Double(w) * 0.30))
        for sy in 0..<h {
            for sx in 0..<w where lineCand[sy * w + sx] && !hVisited[sy * w + sx] && !protect[sy * w + sx] {
                var stack = [(sx, sy)]
                hVisited[sy * w + sx] = true
                var pixels: [(Int, Int)] = []
                var minX = sx, maxX = sx
                var colMinY: [Int: Int] = [:]
                var colMaxY: [Int: Int] = [:]
                while let (cx, cy) = stack.popLast() {
                    pixels.append((cx, cy))
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    colMinY[cx] = min(colMinY[cx] ?? cy, cy)
                    colMaxY[cx] = max(colMaxY[cx] ?? cy, cy)
                    for dy in -1...1 {
                        for dx in -1...1 where !(dx == 0 && dy == 0) {
                            let nx = cx + dx, ny = cy + dy
                            if nx >= 0 && nx < w && ny >= 0 && ny < h && lineCand[ny * w + nx] && !hVisited[ny * w + nx] {
                                hVisited[ny * w + nx] = true
                                stack.append((nx, ny))
                            }
                        }
                    }
                }
                let span = maxX - minX + 1
                if span >= minTiltedSpan {
                    // 计算各列垂直厚度的中位数：表格横线极细（通常 2~10px），而粘连文字区域会较厚
                    var thicknesses = colMinY.keys.map { (colMaxY[$0] ?? 0) - (colMinY[$0] ?? 0) + 1 }
                    thicknesses.sort()
                    let medianThick = thicknesses.isEmpty ? 99 : thicknesses[thicknesses.count / 2]
                    let leftY = ((colMinY[minX] ?? sy) + (colMaxY[minX] ?? sy)) / 2
                    let rightY = ((colMinY[maxX] ?? sy) + (colMaxY[maxX] ?? sy)) / 2
                    if medianThick <= 14,
                       horizontalLineExtendsOutside(leftX: minX, leftY: leftY, rightX: maxX, rightY: rightY) {
                        for (px, py) in pixels {
                            // 仅保护厚度正常的横线列（若局部某列恰好粘到字母顶部，不保护该列厚突出的字母部分）
                            let colH = (colMaxY[px] ?? py) - (colMinY[px] ?? py) + 1
                            if colH <= 16 {
                                protect[py * w + px] = true
                                if py > 0 { protect[(py - 1) * w + px] = true }
                                if py < h - 1 { protect[(py + 1) * w + px] = true }
                            }
                        }
                    }
                }
            }
        }

        // 纵向规则线：必须是真正贯穿整条 patch 的连续竖线（patch 内部 ≥85% 垂直暗像素且最大断点 ≤2px），
        // 并且紧贴 patch 上边界向上或下边界向下连续延伸 ≥12px（绝不能因为上方有表格横线、下方有下一行字就把字母竖笔画误判为表格竖线！）。
        for x in 0..<w {
            var insideDark = 0
            var maxGap = 0
            var curGap = 0
            for y in 0..<h {
                if lineCand[y * w + x] {
                    insideDark += 1
                    curGap = 0
                } else {
                    curGap += 1
                    if curGap > maxGap { maxGap = curGap }
                }
            }
            guard insideDark * 100 >= h * 82 && maxGap <= 3 else { continue }

            // 检查紧贴上边界向上连续延伸长度（允许 ±1px 微倾偏移）
            var extAbove = 0
            for dy in 1...24 {
                let gy = globalOriginY - dy
                guard gy >= 0 else { break }
                let gx = globalOriginX + x
                let hit = lumGlobal(gx, gy) < 205
                    || (gx > 0 && lumGlobal(gx - 1, gy) < 205)
                    || (gx + 1 < globalWidth && lumGlobal(gx + 1, gy) < 205)
                if hit { extAbove += 1 } else { break }
            }
            // 检查紧贴下边界向下连续延伸长度
            var extBelow = 0
            for dy in 0..<24 {
                let gy = globalOriginY + h + dy
                guard gy < globalHeight else { break }
                let gx = globalOriginX + x
                let hit = lumGlobal(gx, gy) < 205
                    || (gx > 0 && lumGlobal(gx - 1, gy) < 205)
                    || (gx + 1 < globalWidth && lumGlobal(gx + 1, gy) < 205)
                if hit { extBelow += 1 } else { break }
            }
            if extAbove >= 12 || extBelow >= 12 || (extAbove >= 6 && extBelow >= 6) {
                for y in 0..<h where lineCand[y * w + x] {
                    protect[y * w + x] = true
                    if x > 0 { protect[y * w + x - 1] = true }
                    if x < w - 1 { protect[y * w + x + 1] = true }
                }
            }
        }

        var mask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where ink[i] && !protect[i] { mask[i] = true }
        // 清理墨迹周围 4px 半径内的抗锯齿灰晕
        let rad = 4
        var fringe = mask
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                for dy in -rad...rad {
                    for dx in -rad...rad where dx * dx + dy * dy <= rad * rad + 2 {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0 && nx < w && ny >= 0 && ny < h && !protect[ny * w + nx] && lumLocal(nx, ny) < bgL - 4 {
                            // 严格删字的两源像素边带可能与保留框共用一个显示像素；
                            // 仍擦除实墨，但不外扩浅灰晕，避免软掩膜重采样相邻框内的纸纹。
                            if preserveBackgroundEdges && (nx < 2 || nx >= w - 2 || ny < 2 || ny >= h - 2)
                                && !ink[ny * w + nx] { continue }
                            fringe[ny * w + nx] = true
                        }
                    }
                }
            }
        }
        let dil = fringe

        // 纯净背景源像素：非待擦除区、非保护线、亮度 >= bgL - 10
        var src = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                src[i] = !dil[i] && !protect[i] && lumLocal(x, y) >= bgL - 10
            }
        }

        let inf: Float = 1e9
        var lX = [Float](repeating: -1, count: w * h), rX = [Float](repeating: -1, count: w * h)
        var uY = [Float](repeating: -1, count: w * h), dY = [Float](repeating: -1, count: w * h)
        for y in 0..<h {
            var last = -1
            for x in 0..<w {
                if src[y * w + x] { last = x }
                lX[y * w + x] = last >= 0 ? Float(x - last) : inf
            }
            last = -1
            for x in stride(from: w - 1, through: 0, by: -1) {
                if src[y * w + x] { last = x }
                rX[y * w + x] = last >= 0 ? Float(last - x) : inf
            }
        }
        for x in 0..<w {
            var last = -1
            for y in 0..<h {
                if src[y * w + x] { last = y }
                uY[y * w + x] = last >= 0 ? Float(y - last) : inf
            }
            last = -1
            for y in stride(from: h - 1, through: 0, by: -1) {
                if src[y * w + x] { last = y }
                dY[y * w + x] = last >= 0 ? Float(last - y) : inf
            }
        }

        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, srcN: Float = 0
        for i in 0..<(w * h) where src[i] {
            sumR += Float(buf[i * 4]); sumG += Float(buf[i * 4 + 1]); sumB += Float(buf[i * 4 + 2]); srcN += 1
        }
        let meanR = srcN > 0 ? sumR / srcN : 248, meanG = srcN > 0 ? sumG / srcN : 248, meanB = srcN > 0 ? sumB / srcN : 248

        for y in 0..<h {
            for x in 0..<w where dil[y * w + x] {
                let i = y * w + x
                let dL = lX[i], dR = rX[i], dU = uY[i], dD = dY[i]
                var wr: Float = 0, wg: Float = 0, wb: Float = 0, wsum: Float = 0
                let offsets: [(Float, Int, Int)] = [
                    (dL, -Int(dL < inf ? dL : 0), 0),
                    (dR, Int(dR < inf ? dR : 0), 0),
                    (dU, 0, -Int(dU < inf ? dU : 0)),
                    (dD, 0, Int(dD < inf ? dD : 0)),
                ]
                for (d, ox, oy) in offsets where d < inf {
                    let wgt: Float = 1.0 / (d * d + 1.0)
                    let o = ((y + oy) * w + (x + ox)) * 4
                    wr += Float(buf[o]) * wgt; wg += Float(buf[o + 1]) * wgt; wb += Float(buf[o + 2]) * wgt; wsum += wgt
                }
                let o = i * 4
                buf[o] = wsum > 0 ? UInt8(max(0, min(255, (wr / wsum).rounded()))) : UInt8(meanR)
                buf[o + 1] = wsum > 0 ? UInt8(max(0, min(255, (wg / wsum).rounded()))) : UInt8(meanG)
                buf[o + 2] = wsum > 0 ? UInt8(max(0, min(255, (wb / wsum).rounded()))) : UInt8(meanB)
                buf[o + 3] = 255
            }
        }
    }

    // MARK: - 纯删字编辑定位（保留未删原字，仅擦除被删字符区域）

    /// 判断 edited 是否为 original 仅通过删除部分字符得到的非空严格子序列，若是则返回被删除字符的连续下标区间列表。
    static func pureDeletionRanges(original: String, edited: String) -> [Range<Int>]? {
        let orig = Array(original)
        let edit = Array(edited)
        guard edit.count < orig.count else { return nil }
        if edit.isEmpty { return [0..<orig.count] }

        var p = 0
        while p < edit.count && orig[p] == edit[p] { p += 1 }
        var s = 0
        while s < edit.count - p && orig[orig.count - 1 - s] == edit[edit.count - 1 - s] { s += 1 }
        if p + s == edit.count {
            let delStart = p
            let delEnd = orig.count - s
            return delStart < delEnd ? [delStart..<delEnd] : nil
        }

        let origMidEnd = orig.count - s
        let editMidEnd = edit.count - s
        var oi = p
        var ei = p
        var deleted: [Range<Int>] = []
        var runStart: Int? = nil
        while oi < origMidEnd {
            if ei < editMidEnd && orig[oi] == edit[ei] {
                if let rs = runStart { deleted.append(rs..<oi); runStart = nil }
                ei += 1
            } else {
                if runStart == nil { runStart = oi }
            }
            oi += 1
        }
        if let rs = runStart { deleted.append(rs..<origMidEnd) }
        guard ei == editMidEnd, !deleted.isEmpty else { return nil }
        return deleted
    }

    /// 预览兼容入口。写回必须用 validatedDeletionPatchRects，让不可靠定位显式报错。
    static func pureDeletionPatchRects(for block: EditableTextBlock, pageSize: CGSize) -> [CGRect] {
        (try? block.validatedDeletionPatchRects(pageSize: pageSize)) ?? []
    }

    // MARK: - 扫描块矢量文字绘制（精确基线锚定 + 字距 + 无白块）

    /// 可见扫描改字只输出 glyph paths；可搜索文字在独立 GerbeeScanLayerV1 中写入。
    static func drawScannedBlockText(_ block: EditableTextBlock, context ctx: CGContext, invisible: Bool = false) {
        if invisible {
            drawPositionedHiddenText(block, context: ctx)
            return
        }
        let layout = scannedTextLayout(block)
        ctx.saveGState()
        ctx.concatenate(layout.transform)
        let rgba = block.colorRGBA
        ctx.setFillColor(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba.count >= 4 ? rgba[3] : 1)
        for run in CTLineGetGlyphRuns(layout.line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] as! CTFont? else { continue }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
            CTRunGetPositions(run, CFRangeMake(0, 0), &positions)
            for index in 0..<count {
                guard let path = CTFontCreatePathForGlyph(font, glyphs[index], nil) else { continue }
                ctx.saveGState()
                ctx.translateBy(x: positions[index].x, y: positions[index].y)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    private static func scannedTextLayout(_ block: EditableTextBlock) -> (line: CTLine, transform: CGAffineTransform) {
        let size = max(4, block.fontSize)
        let font = NSFont(name: block.selectedFontName, size: size) ?? NSFont.systemFont(ofSize: size)
        // 使用草稿明确的字距，不为了塞进旧行框自动施加负 kern。
        // 自动压字会让 W/X/Y/Z 等真实 glyph 重叠，下一轮无法在保留原字像素时安全删除。
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: block.editedText, attributes: [
            .font: font, .kern: block.characterSpacing,
        ]))
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let movedX = block.editedBoundsDisplay.minX - block.originalBoundsDisplay.minX
        let movedY = block.editedBoundsDisplay.minY - block.originalBoundsDisplay.minY
        let inkLeft = max(block.originalBoundsDisplay.minX, block.originalInkLeftDisplayX ?? block.originalBoundsDisplay.minX) + movedX
        let transform = CGAffineTransform(translationX: inkLeft, y: block.originalBaselineDisplayY + movedY)
            .rotated(by: block.skewAngleRadians)
            .translatedBy(x: -glyphBounds.minX, y: 0)
        return (line, transform)
    }

    /// 对替换/新增文字测量真实 glyph 框，作为下一轮纯删除的原坐标，不重新 OCR 或重排。
    static func drawnCharacterBounds(for block: EditableTextBlock) -> [CGRect] {
        guard !block.editedText.isEmpty else { return [] }
        let layout = scannedTextLayout(block)
        let ranges = block.currentCharacterUTF16Ranges
        var result = [CGRect](repeating: .null, count: ranges.count)
        for run in CTLineGetGlyphRuns(layout.line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] as! CTFont? else { continue }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
            CTRunGetPositions(run, CFRangeMake(0, 0), &positions)
            CTRunGetStringIndices(run, CFRangeMake(0, 0), &indices)
            for index in 0..<count {
                guard let characterIndex = ranges.firstIndex(where: { NSLocationInRange(indices[index], $0) }) else { continue }
                var glyph = glyphs[index]
                var rect = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, &rect, 1)
                if rect.isEmpty { continue }
                rect = rect.offsetBy(dx: positions[index].x, dy: positions[index].y).applying(layout.transform).standardized
                result[characterIndex] = result[characterIndex].union(rect)
            }
        }
        let font = NSFont(name: block.selectedFontName, size: max(4, block.fontSize)) ?? NSFont.systemFont(ofSize: max(4, block.fontSize))
        for (index, range) in ranges.enumerated() where result[index].isNull {
            let x0 = CTLineGetOffsetForStringIndex(layout.line, range.location, nil)
            let x1 = CTLineGetOffsetForStringIndex(layout.line, range.location + range.length, nil)
            result[index] = CGRect(x: min(x0, x1), y: font.descender, width: max(0.1, abs(x1 - x0)), height: font.ascender - font.descender)
                .applying(layout.transform).standardized
        }
        return result
    }

    /// 每个存活字素独立放到其原框与原基线，删首/中/尾和重复字都不改变剩余坐标。
    static func drawPositionedHiddenText(_ block: EditableTextBlock, context ctx: CGContext) {
        guard !block.isDeleted, !block.editedText.isEmpty else { return }
        let characters = Array(block.editedText)
        let rects = block.preservesScannedPixels ? block.currentCharacterBoundsDisplay : drawnCharacterBounds(for: block)
        let font = NSFont(name: block.selectedFontName, size: max(4, block.fontSize)) ?? NSFont.systemFont(ofSize: max(4, block.fontSize))
        for (index, character) in characters.enumerated() {
            guard rects.indices.contains(index), ScannedCharacterMap.validRect(rects[index]) else { continue }
            let rect = rects[index]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [.font: font]))
            let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let naturalWidth = max(0.01, character.isWhitespace ? CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) : glyphBounds.width)
            let movedX = block.preservesScannedPixels ? 0 : block.editedBoundsDisplay.minX - block.originalBoundsDisplay.minX
            let movedY = block.preservesScannedPixels ? 0 : block.editedBoundsDisplay.minY - block.originalBoundsDisplay.minY
            let anchorX = (block.originalInkLeftDisplayX ?? block.originalBoundsDisplay.minX) + movedX
            let baseline = block.originalBaselineDisplayY + movedY + tan(block.skewAngleRadians) * (rect.minX - anchorX)
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: baseline)
            ctx.rotate(by: block.skewAngleRadians)
            // 只缩放当前字，不把删除产生的空隙压缩进其它字符。
            ctx.scaleBy(x: rect.width / naturalWidth, y: 1)
            ctx.setTextDrawingMode(.invisible)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: character.isWhitespace ? 0 : -glyphBounds.minX, y: 0)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

}


/// 供 UI 实时预览复用的局部字形背景修复入口（与 PDF 写回完全同一套算法）。
public enum ScannedGlyphInpainter {
    /// UI 与保存共用 300 DPI 精确补丁；返回实际像素对齐后的页面框，调用方不可再撑大 frame。
    public static func repairedPatch(page: PDFPage, displayRect: CGRect, lossless: Bool = true) -> (image: CGImage, rect: CGRect)? {
        guard let canvas = ScannedTextEditSupport.renderCanvas(page: page, dpi: ScannedTextEditSupport.patchDPI) else { return nil }
        return ScannedTextEditSupport.makeRepairedPatch(
            pageCanvas: canvas, patchDisplayRect: displayRect, pageDisplaySize: page.gerbeeDisplaySize,
            scale: ScannedTextEditSupport.patchDPI / 72, lossless: lossless
        )
    }

    public static func repairRGBABuffer(_ buf: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
                                        globalRGBA: UnsafePointer<UInt8>, globalWidth: Int, globalHeight: Int,
                                        originX: Int, originY: Int) {
        ScannedTextEditSupport.eraseGlyphsInBuffer(
            buf: buf, w: width, h: height, globalStorage: globalRGBA,
            globalWidth: globalWidth, globalHeight: globalHeight,
            globalRowStride: globalWidth * 4, globalOriginX: originX, globalOriginY: originY
        )
    }
}
