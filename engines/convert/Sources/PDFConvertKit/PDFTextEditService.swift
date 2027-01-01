// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import CoreText
import AppKit
import PDFCoreKit

// MARK: - 字体匹配结果与系统字体引擎

/// PDF 字体在当前 macOS 系统中的匹配等级。
public enum FontMatchQuality: String, Sendable, Equatable {
    /// 系统已安装原字体（完美匹配）。
    case exact
    /// 系统未安装原字体，已自动匹配视觉最接近的已安装系统字体。
    case approximate

    public var displayBadge: String {
        switch self {
        case .exact: return "完美匹配"
        case .approximate: return "近似匹配"
        }
    }
}

/// 字体匹配结果。
public struct FontMatchResult: Sendable, Equatable {
    public let rawPDFBaseFont: String
    public let cleanPDFFontName: String
    public let matchedFontName: String
    public let matchedFamilyName: String
    public let matchedDisplayName: String
    public let quality: FontMatchQuality
    public let reason: String
    public let isBold: Bool
    public let isItalic: Bool
    public let isMonospace: Bool
    public let isSerif: Bool

    public init(rawPDFBaseFont: String, cleanPDFFontName: String, matchedFontName: String,
                matchedFamilyName: String, matchedDisplayName: String, quality: FontMatchQuality,
                reason: String, isBold: Bool, isItalic: Bool, isMonospace: Bool, isSerif: Bool) {
        self.rawPDFBaseFont = rawPDFBaseFont
        self.cleanPDFFontName = cleanPDFFontName
        self.matchedFontName = matchedFontName
        self.matchedFamilyName = matchedFamilyName
        self.matchedDisplayName = matchedDisplayName
        self.quality = quality
        self.reason = reason
        self.isBold = isBold
        self.isItalic = isItalic
        self.isMonospace = isMonospace
        self.isSerif = isSerif
    }
}

/// 系统已安装字体家族信息（供字体选择器展示）。
public struct SystemFontFamilyOption: Identifiable, Sendable, Equatable {
    public var id: String { familyName }
    public let familyName: String
    public let displayName: String
    public let defaultPostScriptName: String
    public let isRecommended: Bool
}

/// PDF 字体匹配与系统字体查询服务。
public enum PDFFontMatcher {

    /// 常见字体家族别名/跨平台近似映射表（按优先顺序尝试）。
    private static let crossPlatformEquivalents: [(tokens: [String], macCandidates: [String], isCJK: Bool)] = [
        // 中文字体（Windows / Linux / Office / 方正 / 思源 -> macOS 原生对应体）
        (["microsoftyahei", "msyh", "微软雅黑", "simhei", "heiti", "黑体", "notosanscjk", "sourcehansans", "思源黑体", "wenquanyi", "droidsansfallback", "alibaba", "harmonyos"],
         ["PingFangSC-Regular", "HiraginoSansGB-W3", "STHeitiSC-Light", "Heiti SC"], true),
        (["simsun", "nsimsun", "宋体", "新宋体", "songti", "stsong", "notoserifcjk", "sourcehanserif", "思源宋体", "fzshusong", "方正书宋"],
         ["STSongti-SC-Regular", "STSong", "Songti SC"], true),
        (["kaiti", "stkaiti", "楷体", "dfkai", "fzkai", "方正楷体"],
         ["STKaitiSC-Regular", "STKaiti", "Kaiti SC"], true),
        (["fangsong", "stfangsong", "仿宋", "fzfangsong", "方正仿宋"],
         ["STFangsong", "STSongti-SC-Regular"], true),
        // 西文等宽字体
        (["consolas", "cascadia", "firacode", "jetbrains", "dejavusansmono", "liberationmono", "inconsolata", "sourcecodepro", "ubuntumono", "hack", "monaco", "sfmono"],
         ["Menlo-Regular", "SFMono-Regular", "Monaco", "CourierNewPSMT"], false),
        // 西文衬线字体
        (["cambria", "caladea", "georgia", "garamond", "palatino", "liberationserif", "dejavuserif", "notoserif", "baskerville", "minion", "caslon", "century"],
         ["Georgia", "TimesNewRomanPSMT", "Palatino-Roman", "Baskerville"], false),
        // 西文无衬线字体
        (["calibri", "segoeui", "carlito", "roboto", "opensans", "lato", "inter", "notosans", "sourcesans", "tahoma", "verdana", "trebuchet", "liberationsans", "dejavusans", "arial", "helvetica"],
         ["HelveticaNeue", "ArialMT", "Helvetica"], false),
    ]

    /// 常见 PDF 标准 PostScript 名到 macOS 已安装字体名的直连别名。
    private static let exactAliases: [String: [String]] = [
        "times-roman": ["TimesNewRomanPSMT", "Times-Roman"],
        "times-bold": ["TimesNewRomanPS-BoldMT", "Times-Bold"],
        "times-italic": ["TimesNewRomanPS-ItalicMT", "Times-Italic"],
        "times-bolditalic": ["TimesNewRomanPS-BoldItalicMT", "Times-BoldItalic"],
        "timesnewroman": ["TimesNewRomanPSMT"],
        "timesnewromanpsmt": ["TimesNewRomanPSMT"],
        "arial": ["ArialMT"],
        "arial-boldmt": ["Arial-BoldMT"],
        "arial-italicmt": ["Arial-ItalicMT"],
        "arial-bolditalicmt": ["Arial-BoldItalicMT"],
        "courier": ["CourierNewPSMT", "Courier"],
        "courier-bold": ["CourierNewPS-BoldMT", "Courier-Bold"],
        "courier-oblique": ["CourierNewPS-ItalicMT", "Courier-Oblique"],
        "helvetica": ["Helvetica"],
        "helvetica-bold": ["Helvetica-Bold"],
        "helvetica-oblique": ["Helvetica-Oblique"],
        "helvetica-boldoblique": ["Helvetica-BoldOblique"],
        "pingfang-sc-regular": ["PingFangSC-Regular"],
        "pingfang-sc-medium": ["PingFangSC-Medium"],
        "pingfang-sc-semibold": ["PingFangSC-Semibold"],
        "pingfangsc-regular": ["PingFangSC-Regular"],
        "pingfangsc-semibold": ["PingFangSC-Semibold"],
        "stsong": ["STSong", "STSongti-SC-Regular"],
    ]

    /// 剥离 PDF 子集字体的 6 位大写字母前缀（如 `BCDEEE+MicrosoftYaHei` -> `MicrosoftYaHei`）。
    public static func stripSubsetPrefix(_ rawName: String) -> String {
        guard rawName.count > 7 else { return rawName }
        let plusIndex = rawName.index(rawName.startIndex, offsetBy: 6)
        guard rawName[plusIndex] == "+" else { return rawName }
        let prefix = rawName[..<plusIndex]
        if prefix.allSatisfy({ $0 >= "A" && $0 <= "Z" }) {
            return String(rawName[rawName.index(after: plusIndex)...])
        }
        return rawName
    }

    /// 匹配 PDF 字体到当前 macOS 系统字体（优先完美匹配，系统缺失时按风格/字重/语种智能近似匹配）。
    public static func match(pdfFontName: String,
                             descriptorFlags: Int? = nil,
                             italicAngle: Double? = nil,
                             fontWeight: Double? = nil,
                             sampleText: String = "",
                             size: CGFloat = 14) -> FontMatchResult {
        let raw = pdfFontName.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = stripSubsetPrefix(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSize = max(6, size)
        let lower = clean.lowercased()
        let normalizedKey = lower.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "-")

        let hasCJK = containsCJK(sampleText)
        let isBold = inferBold(nameLower: lower, flags: descriptorFlags, fontWeight: fontWeight)
        let isItalic = inferItalic(nameLower: lower, flags: descriptorFlags, italicAngle: italicAngle)
        let isMono = inferMonospace(nameLower: lower, flags: descriptorFlags)
        let isSerif = inferSerif(nameLower: lower, flags: descriptorFlags, isMono: isMono)

        // 1. 先尝试直接/别名完美匹配系统已安装字体（跳过苹果内部隐藏 UI 字体 `.SF*`，CoreText 写 PDF 会拒绝该私有字体名）
        var exactCandidates: [String] = []
        if !clean.isEmpty && !clean.hasPrefix(".") {
            exactCandidates.append(clean)
            exactCandidates.append(clean.replacingOccurrences(of: ",", with: "-"))
        }
        if let mapped = exactAliases[normalizedKey] {
            exactCandidates.append(contentsOf: mapped)
        }
        // 尝试剥离末尾字重名当家族名查
        for candidate in exactCandidates where !candidate.isEmpty {
            if let font = NSFont(name: candidate, size: effectiveSize),
               canRender(font: font, text: sampleText) {
                let family = font.familyName ?? candidate
                let disp = font.displayName ?? font.fontName
                return FontMatchResult(
                    rawPDFBaseFont: raw.isEmpty ? candidate : raw,
                    cleanPDFFontName: clean.isEmpty ? candidate : clean,
                    matchedFontName: font.fontName,
                    matchedFamilyName: family,
                    matchedDisplayName: disp,
                    quality: .exact,
                    reason: "系统已安装原字体（\(disp)）",
                    isBold: isBold || NSFontManager.shared.traits(of: font).contains(.boldFontMask),
                    isItalic: isItalic || NSFontManager.shared.traits(of: font).contains(.italicFontMask),
                    isMonospace: isMono,
                    isSerif: isSerif
                )
            }
        }

        // 2. 再按家族名精确匹配（如 "Helvetica Neue" 或 "PingFang SC"）
        let strippedFamilyGuess = clean
            .components(separatedBy: CharacterSet(charactersIn: "-_,"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !strippedFamilyGuess.isEmpty {
            let matchingFamily = NSFontManager.shared.availableFontFamilies.first {
                $0.caseInsensitiveCompare(strippedFamilyGuess) == .orderedSame
                || $0.replacingOccurrences(of: " ", with: "").caseInsensitiveCompare(strippedFamilyGuess.replacingOccurrences(of: " ", with: "")) == .orderedSame
            }
            if let family = matchingFamily,
               let baseFont = NSFontManager.shared.font(withFamily: family, traits: traitsMask(bold: isBold, italic: isItalic), weight: isBold ? 9 : 5, size: effectiveSize),
               canRender(font: baseFont, text: sampleText) {
                let disp = baseFont.displayName ?? baseFont.fontName
                return FontMatchResult(
                    rawPDFBaseFont: raw.isEmpty ? clean : raw,
                    cleanPDFFontName: clean,
                    matchedFontName: baseFont.fontName,
                    matchedFamilyName: family,
                    matchedDisplayName: disp,
                    quality: .exact,
                    reason: "系统已安装同家族字体（\(disp)）",
                    isBold: isBold,
                    isItalic: isItalic,
                    isMonospace: isMono,
                    isSerif: isSerif
                )
            }
        }

        // 3. 系统未安装：按跨平台映射表 + 风格/字重/斜体/CJK 特征找最接近的系统字体
        let compactLower = lower.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        var approxFont: NSFont?
        for rule in crossPlatformEquivalents {
            if rule.tokens.contains(where: { compactLower.contains($0) }) {
                if hasCJK && !rule.isCJK { continue }
                for cand in rule.macCandidates {
                    if let base = NSFont(name: cand, size: effectiveSize) {
                        let styled = applyTraits(to: base, bold: isBold, italic: isItalic)
                        if canRender(font: styled, text: sampleText) {
                            approxFont = styled
                            break
                        }
                    }
                }
                if approxFont != nil { break }
            }
        }

        // 通用兜底特征匹配（无对照表命中时按 CJK/等宽/衬线/无衬线 + 粗斜体挑选）
        if approxFont == nil {
            let fallbackCandidates: [String]
            if hasCJK {
                if isSerif {
                    fallbackCandidates = ["STSongti-SC-Regular", "STSong", "PingFangSC-Regular"]
                } else if lower.contains("kai") || lower.contains("楷") {
                    fallbackCandidates = ["STKaitiSC-Regular", "STKaiti", "PingFangSC-Regular"]
                } else {
                    fallbackCandidates = ["PingFangSC-Regular", "HiraginoSansGB-W3", "STHeitiSC-Light"]
                }
            } else if isMono {
                fallbackCandidates = ["Menlo-Regular", "CourierNewPSMT", "Monaco"]
            } else if isSerif {
                fallbackCandidates = ["TimesNewRomanPSMT", "Georgia", "Palatino-Roman"]
            } else {
                fallbackCandidates = ["HelveticaNeue", "ArialMT", "Helvetica"]
            }
            for cand in fallbackCandidates {
                if let base = NSFont(name: cand, size: effectiveSize) {
                    let styled = applyTraits(to: base, bold: isBold, italic: isItalic)
                    if canRender(font: styled, text: sampleText) {
                        approxFont = styled
                        break
                    }
                }
            }
        }

        let resolved = approxFont ?? NSFont.systemFont(ofSize: effectiveSize)
        let disp = resolved.displayName ?? resolved.fontName
        let family = resolved.familyName ?? disp
        let styleDesc = hasCJK ? (isSerif ? "宋体" : "黑体") : (isMono ? "等宽体" : (isSerif ? "衬线体" : "无衬线体"))
        let originalLabel = clean.isEmpty ? "未知字体" : clean
        return FontMatchResult(
            rawPDFBaseFont: raw.isEmpty ? originalLabel : raw,
            cleanPDFFontName: originalLabel,
            matchedFontName: resolved.fontName,
            matchedFamilyName: family,
            matchedDisplayName: disp,
            quality: .approximate,
            reason: "系统未安装「\(originalLabel)」，已近似匹配\(styleDesc)：\(disp)",
            isBold: isBold,
            isItalic: isItalic,
            isMonospace: isMono,
            isSerif: isSerif
        )
    }

    /// 对任意指定 PostScript 字体应用粗体/斜体变体（尽量保留同家族字体）。
    public static func fontByApplyingTraits(fontName: String, size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let base = NSFont(name: fontName, size: max(6, size)) ?? NSFont.systemFont(ofSize: max(6, size))
        return applyTraits(to: base, bold: bold, italic: italic)
    }

    /// 返回当前系统可用字体家族列表（常用中/英文字体置顶推荐）。
    public static func availableSystemFontFamilies() -> [SystemFontFamilyOption] {
        let recommendedFamilies = [
            "PingFang SC", "Songti SC", "Kaiti SC", "STFangsong", "Hiragino Sans GB",
            "Helvetica Neue", "Helvetica", "Arial", "Times New Roman", "Georgia",
            "Courier New", "Menlo", "SF Pro", "Palatino"
        ]
        let allFamilies = NSFontManager.shared.availableFontFamilies
        var seen = Set<String>()
        var options: [SystemFontFamilyOption] = []

        func makeOption(family: String, recommended: Bool) -> SystemFontFamilyOption? {
            guard !seen.contains(family) else { return nil }
            guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 14) else {
                return nil
            }
            seen.insert(family)
            let localized = NSFontManager.shared.localizedName(forFamily: family, face: nil)
            return SystemFontFamilyOption(
                familyName: family,
                displayName: localized,
                defaultPostScriptName: font.fontName,
                isRecommended: recommended
            )
        }

        for rec in recommendedFamilies where allFamilies.contains(rec) {
            if let opt = makeOption(family: rec, recommended: true) {
                options.append(opt)
            }
        }
        for fam in allFamilies.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            if let opt = makeOption(family: fam, recommended: false) {
                options.append(opt)
            }
        }
        return options
    }

    /// 返回某个字体家族下的所有字重/字型（如 Regular / Medium / Semibold / Bold / Italic）。
    public static func members(ofFamily family: String) -> [(postScriptName: String, faceName: String)] {
        guard let raw = NSFontManager.shared.availableMembers(ofFontFamily: family) else { return [] }
        return raw.compactMap { arr in
            guard arr.count >= 2,
                  let ps = arr[0] as? String,
                  let face = arr[1] as? String else { return nil }
            return (ps, face)
        }
    }

    // MARK: 内部特征判断

    private static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0x3000...0x303F).contains(v) {
                return true
            }
        }
        return false
    }

    private static func canRender(font: NSFont, text: String) -> Bool {
        let nonSpace = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        guard !nonSpace.isEmpty else { return true }
        let sample = String(String.UnicodeScalarView(nonSpace.prefix(24)))
        let utf16 = Array(sample.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let ctFont = font as CTFont
        // 先检查主字体；若仅含少量标点缺失但主字符覆盖 >= 75%，仍认为可渲染
        _ = CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count)
        let hitCount = glyphs.filter { $0 != 0 }.count
        return Double(hitCount) / Double(max(1, utf16.count)) >= 0.75
    }

    private static func inferBold(nameLower: String, flags: Int?, fontWeight: Double?) -> Bool {
        if let fw = fontWeight, fw >= 600 { return true }
        if let fl = flags, (fl & (1 << 18)) != 0 { return true }
        return nameLower.contains("bold") || nameLower.contains("semibold")
            || nameLower.contains("demibold") || nameLower.contains("heavy")
            || nameLower.contains("black") || nameLower.contains("w6") || nameLower.contains("w7")
    }

    private static func inferItalic(nameLower: String, flags: Int?, italicAngle: Double?) -> Bool {
        if let ang = italicAngle, abs(ang) > 1.0 { return true }
        if let fl = flags, (fl & (1 << 6)) != 0 { return true }
        return nameLower.contains("italic") || nameLower.contains("oblique") || nameLower.contains("slant")
    }

    private static func inferMonospace(nameLower: String, flags: Int?) -> Bool {
        if let fl = flags, (fl & 1) != 0 { return true }
        return nameLower.contains("mono") || nameLower.contains("courier")
            || nameLower.contains("consolas") || nameLower.contains("code") || nameLower.contains("menlo")
    }

    private static func inferSerif(nameLower: String, flags: Int?, isMono: Bool) -> Bool {
        if isMono { return false }
        if let fl = flags, (fl & (1 << 1)) != 0 { return true }
        return nameLower.contains("serif") || nameLower.contains("times")
            || nameLower.contains("georgia") || nameLower.contains("song")
            || nameLower.contains("宋体") || nameLower.contains("cambria")
            || nameLower.contains("garamond") || nameLower.contains("palatino")
            || nameLower.contains("baskerville") || nameLower.contains("minion")
    }

    private static func traitsMask(bold: Bool, italic: Bool) -> NSFontTraitMask {
        var mask: NSFontTraitMask = []
        if bold { mask.insert(.boldFontMask) }
        if italic { mask.insert(.italicFontMask) }
        return mask
    }

    private static func applyTraits(to font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var cur = font
        let fm = NSFontManager.shared
        cur = bold ? fm.convert(cur, toHaveTrait: .boldFontMask) : fm.convert(cur, toNotHaveTrait: .boldFontMask)
        cur = italic ? fm.convert(cur, toHaveTrait: .italicFontMask) : fm.convert(cur, toNotHaveTrait: .italicFontMask)
        return cur
    }
}

// MARK: - PDF 底层字体资源扫描（捕获未安装字体的原始 BaseFont 与 FontDescriptor）

private struct PDFRawFontResource {
    let baseFont: String
    let flags: Int?
    let italicAngle: Double?
    let fontWeight: Double?
}

private struct PDFRawTextDrawEvent {
    let displayPoint: CGPoint
    let font: PDFRawFontResource
    let fontSize: CGFloat
}

private enum PDFRawFontScanner {
    private final class ScanState {
        var resourceFonts: [String: PDFRawFontResource] = [:]
        var ctmStack: [CGAffineTransform] = []
        var ctm: CGAffineTransform = .identity
        var textMatrix: CGAffineTransform = .identity
        var lineMatrix: CGAffineTransform = .identity
        var textLeading: CGFloat = 0
        var currentFontKey: String = ""
        var currentFontSize: CGFloat = 12
        var pageToDisplayTransform: CGAffineTransform = .identity
        var events: [PDFRawTextDrawEvent] = []
        let maxEvents = 15000
    }

    static func scan(page: PDFPage) -> [PDFRawTextDrawEvent] {
        guard let cgPage = page.pageRef, let pageDict = cgPage.dictionary else { return [] }
        let state = ScanState()
        state.pageToDisplayTransform = page.transform(for: .mediaBox)
        collectFonts(fromPageOrXObjectDict: pageDict, into: &state.resourceFonts, visitedDepth: 0)
        guard !state.resourceFonts.isEmpty else { return [] }

        let stream = CGPDFContentStreamCreateWithPage(cgPage)
        defer { CGPDFContentStreamRelease(stream) }
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }

        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            if st.ctmStack.count < 128 { st.ctmStack.append(st.ctm) }
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            if let last = st.ctmStack.popLast() { st.ctm = last }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            guard let m = PDFRawFontScanner.popMatrix(scanner) else { return }
            st.ctm = m.concatenating(st.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "BT") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.textMatrix = .identity
            st.lineMatrix = .identity
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var sz: CGPDFReal = 12
            var namePtr: UnsafePointer<Int8>?
            guard CGPDFScannerPopNumber(scanner, &sz),
                  CGPDFScannerPopName(scanner, &namePtr),
                  let namePtr else { return }
            st.currentFontKey = String(cString: namePtr)
            st.currentFontSize = abs(CGFloat(sz))
        }
        CGPDFOperatorTableSetCallback(table, "TL") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var leading: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &leading) {
                st.textLeading = CGFloat(leading)
            }
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            guard let m = PDFRawFontScanner.popMatrix(scanner) else { return }
            st.textMatrix = m
            st.lineMatrix = m
        }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var ty: CGPDFReal = 0, tx: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &ty), CGPDFScannerPopNumber(scanner, &tx) else { return }
            let next = CGAffineTransform(translationX: CGFloat(tx), y: CGFloat(ty)).concatenating(st.lineMatrix)
            st.lineMatrix = next
            st.textMatrix = next
        }
        CGPDFOperatorTableSetCallback(table, "TD") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var ty: CGPDFReal = 0, tx: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &ty), CGPDFScannerPopNumber(scanner, &tx) else { return }
            st.textLeading = -CGFloat(ty)
            let next = CGAffineTransform(translationX: CGFloat(tx), y: CGFloat(ty)).concatenating(st.lineMatrix)
            st.lineMatrix = next
            st.textMatrix = next
        }
        CGPDFOperatorTableSetCallback(table, "T*") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let next = CGAffineTransform(translationX: 0, y: -st.textLeading).concatenating(st.lineMatrix)
            st.lineMatrix = next
            st.textMatrix = next
        }

        CGPDFOperatorTableSetCallback(table, "Tj") { _, info in PDFRawFontScanner.recordDraw(info) }
        CGPDFOperatorTableSetCallback(table, "TJ") { _, info in PDFRawFontScanner.recordDraw(info) }
        CGPDFOperatorTableSetCallback(table, "'") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let next = CGAffineTransform(translationX: 0, y: -st.textLeading).concatenating(st.lineMatrix)
            st.lineMatrix = next
            st.textMatrix = next
            PDFRawFontScanner.recordDraw(info)
        }
        CGPDFOperatorTableSetCallback(table, "\"") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let next = CGAffineTransform(translationX: 0, y: -st.textLeading).concatenating(st.lineMatrix)
            st.lineMatrix = next
            st.textMatrix = next
            PDFRawFontScanner.recordDraw(info)
        }

        let ptr = Unmanaged.passUnretained(state).toOpaque()
        let scanner = CGPDFScannerCreate(stream, table, ptr)
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        return state.events
    }

    private static func recordDraw(_ info: UnsafeMutableRawPointer?) {
        guard let info else { return }
        let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
        guard st.events.count < st.maxEvents,
              let resFont = st.resourceFonts[st.currentFontKey] else { return }
        let combined = st.textMatrix.concatenating(st.ctm).concatenating(st.pageToDisplayTransform)
        let pt = CGPoint(x: combined.tx, y: combined.ty)
        let scaleY = hypot(combined.b, combined.d)
        let effSize = max(1, st.currentFontSize * max(0.1, scaleY))
        st.events.append(PDFRawTextDrawEvent(displayPoint: pt, font: resFont, fontSize: effSize))
    }

    private static func popMatrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
        var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0, c: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
        guard CGPDFScannerPopNumber(scanner, &f),
              CGPDFScannerPopNumber(scanner, &e),
              CGPDFScannerPopNumber(scanner, &d),
              CGPDFScannerPopNumber(scanner, &c),
              CGPDFScannerPopNumber(scanner, &b),
              CGPDFScannerPopNumber(scanner, &a) else { return nil }
        return CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d), tx: CGFloat(e), ty: CGFloat(f))
    }

    private static func collectFonts(fromPageOrXObjectDict dict: CGPDFDictionaryRef,
                                     into map: inout [String: PDFRawFontResource],
                                     visitedDepth: Int) {
        guard visitedDepth < 6 else { return }
        var resDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &resDict), let res = resDict else { return }

        var fontDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "Font", &fontDict), let fonts = fontDict {
            let box = FontMapBox()
            let ptr = Unmanaged.passUnretained(box).toOpaque()
            CGPDFDictionaryApplyFunction(fonts, { key, obj, info in
                guard let info else { return }
                let b = Unmanaged<FontMapBox>.fromOpaque(info).takeUnretainedValue()
                var fd: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(obj, .dictionary, &fd), let fontRef = fd else { return }
                if let parsed = PDFRawFontScanner.parseFontDictionary(fontRef) {
                    b.items[String(cString: key)] = parsed
                }
            }, ptr)
            for (k, v) in box.items {
                map[k] = v
            }
        }

        var xobjDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "XObject", &xobjDict), let xobjs = xobjDict {
            let xBox = XObjectBox()
            let ptr = Unmanaged.passUnretained(xBox).toOpaque()
            CGPDFDictionaryApplyFunction(xobjs, { _, obj, info in
                guard let info else { return }
                let b = Unmanaged<XObjectBox>.fromOpaque(info).takeUnretainedValue()
                var streamRef: CGPDFStreamRef?
                if CGPDFObjectGetValue(obj, .stream, &streamRef), let st = streamRef,
                   let stDict = CGPDFStreamGetDictionary(st) {
                    b.dicts.append(stDict)
                }
            }, ptr)
            for sub in xBox.dicts {
                collectFonts(fromPageOrXObjectDict: sub, into: &map, visitedDepth: visitedDepth + 1)
            }
        }
    }

    private final class FontMapBox { var items: [String: PDFRawFontResource] = [:] }
    private final class XObjectBox { var dicts: [CGPDFDictionaryRef] = [] }

    private static func parseFontDictionary(_ dict: CGPDFDictionaryRef) -> PDFRawFontResource? {
        var basePtr: UnsafePointer<Int8>?
        CGPDFDictionaryGetName(dict, "BaseFont", &basePtr)
        var baseFont = basePtr.map { String(cString: $0) } ?? ""

        var descDict: CGPDFDictionaryRef?
        if !CGPDFDictionaryGetDictionary(dict, "FontDescriptor", &descDict) {
            // Type0 CID 字体：Descriptor 常在 DescendantFonts[0]
            var descArr: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "DescendantFonts", &descArr),
               let arr = descArr, CGPDFArrayGetCount(arr) > 0 {
                var childDict: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(arr, 0, &childDict), let cd = childDict {
                    if baseFont.isEmpty {
                        var childBase: UnsafePointer<Int8>?
                        CGPDFDictionaryGetName(cd, "BaseFont", &childBase)
                        baseFont = childBase.map { String(cString: $0) } ?? ""
                    }
                    CGPDFDictionaryGetDictionary(cd, "FontDescriptor", &descDict)
                }
            }
        }
        guard !baseFont.isEmpty else { return nil }

        var flags: Int?
        var italicAngle: Double?
        var fontWeight: Double?
        if let dd = descDict {
            var fl: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(dd, "Flags", &fl) { flags = Int(fl) }
            var ang: CGPDFReal = 0
            if CGPDFDictionaryGetNumber(dd, "ItalicAngle", &ang) { italicAngle = Double(ang) }
            var fw: CGPDFReal = 0
            if CGPDFDictionaryGetNumber(dd, "FontWeight", &fw) { fontWeight = Double(fw) }
        }
        return PDFRawFontResource(baseFont: baseFont, flags: flags, italicAngle: italicAngle, fontWeight: fontWeight)
    }
}

// MARK: - 可编辑文本块模型与 PDF 文本编辑服务

/// 单页内可交互编辑的一块文字（源自现有 PDF 文本行或用户新增文本框）。
public struct EditableTextBlock: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let pageIndex: Int
    public let originalText: String
    public var editedText: String
    /// 页面显示坐标系（原点左下角，单位 pt，已考虑 /Rotate）下的原始矩形。
    public let originalBoundsDisplay: CGRect
    /// 页面显示坐标系下的目标矩形（支持拖拽调整位置/宽度）。
    public var editedBoundsDisplay: CGRect
    public let originalPDFFontName: String
    public let fontMatch: FontMatchResult
    /// 当前选中用于重绘的系统字体 PostScript 名称。
    public var selectedFontName: String
    public let originalFontSize: CGFloat
    public var fontSize: CGFloat
    public let originalColorRGBA: [CGFloat]
    public var colorRGBA: [CGFloat]
    /// 初始自动采样的背景色 RGBA。
    public let originalBackgroundColorRGBA: [CGFloat]?
    /// 覆盖原文字用的背景色 RGBA（nil 表示透明，如新建文本框）。
    public var backgroundColorRGBA: [CGFloat]?
    public let isNewBlock: Bool
    public var isDeleted: Bool
    /// 是否来自扫描页/图像区域 OCR 识别（Issue #36）。
    public let isScannedBlock: Bool
    /// OCR 识别置信度（0~1，非扫描块为 nil）。
    public let ocrConfidence: Float?
    /// 扫描字原基线 Y（显示坐标系左下原点）。
    public var originalBaselineDisplayY: CGFloat
    /// 扫描字原墨迹左边缘 X。
    public var originalInkLeftDisplayX: CGFloat?
    /// 字距（CoreText kern，单位 pt）。
    public var characterSpacing: CGFloat
    public var originalCharacterSpacing: CGFloat
    /// 扫描行相对水平方向的轻微倾斜角（弧度，逆时针为正，用于贴合原扫描稿倾斜角度）。
    public var skewAngleRadians: CGFloat
    /// 背景复杂度估计（印章/彩底，0~1）。
    public let estimatedBackgroundComplexity: Float
    /// 局部背景修复补丁矩形（显示坐标系）。
    public var erasePatchRectDisplay: CGRect?
    /// 扫描 OCR 逐个扩展字素（Swift Character）的原始显示坐标框。
    public let ocrCharBoundsDisplay: [CGRect]
    // 映射属于草稿值本身，复制/撤销/重做不会丢失重复字符的实际删除位置。
    var mappedEditedText: String
    var mappedOriginalCharacterIndices: [Int?]
    let originalSkewAngleRadians: CGFloat
    let originalBaselineForPixelPreservation: CGFloat
    let originalInkLeftForPixelPreservation: CGFloat?

    /// 是否需要提示用户复核（低置信度或复杂背景）。
    public var needsManualReview: Bool {
        if let c = ocrConfidence, c < 0.65 { return true }
        return estimatedBackgroundComplexity > 0.35
    }

    public var isModified: Bool {
        if isNewBlock { return !isDeleted && !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if isDeleted { return true }
        if isScannedBlock {
            return editedText != originalText
                || !hasUnchangedScannedGeometryAndStyle
                || effectiveOriginalCharacterMapping != (0..<originalText.count).map { Optional($0) }
        }
        return editedText != originalText
            || abs(editedBoundsDisplay.minX - originalBoundsDisplay.minX) > 0.5
            || abs(editedBoundsDisplay.minY - originalBoundsDisplay.minY) > 0.5
            || abs(editedBoundsDisplay.width - originalBoundsDisplay.width) > 0.5
            || abs(editedBoundsDisplay.height - originalBoundsDisplay.height) > 0.5
            || abs(skewAngleRadians - originalSkewAngleRadians) > 0.0001
            || abs(originalBaselineDisplayY - originalBaselineForPixelPreservation) > 0.0001
            || originalInkLeftDisplayX != originalInkLeftForPixelPreservation
            || (selectedFontName != originalPDFFontName && selectedFontName != fontMatch.matchedFontName)
            || abs(fontSize - originalFontSize) > 0.2
            || abs(characterSpacing - originalCharacterSpacing) > 0.1
            || colorRGBA != originalColorRGBA
            || backgroundColorRGBA != originalBackgroundColorRGBA
    }

    /// 未改或仅删除（包括清空）且样式/位置未变时，保留仍存活的原扫描像素。
    /// UI 必须使用 replaceText(inUTF16Range:with:) 记录真实编辑范围；直接赋 editedText 仅兼容旧调用。
    public var preservesScannedPixels: Bool {
        guard isScannedBlock, !isNewBlock, hasUnchangedScannedGeometryAndStyle else { return false }
        if isDeleted { return true }
        return retainedOriginalCharacterIndices != nil
    }

    /// 纯删除也包括整行清空；未修改块由 preservesScannedPixels 单独涵盖。
    public var isPureDeletionEdit: Bool {
        preservesScannedPixels && (isDeleted || editedText != originalText)
    }

    /// 计算纯删字编辑中需要局部背景修复擦除的显示坐标矩形列表（未删除字符区域绝不触碰）。
    public func pureDeletionPatchRects(pageSize: CGSize) -> [CGRect] {
        guard isPureDeletionEdit else { return [] }
        return ScannedTextEditSupport.pureDeletionPatchRects(for: self, pageSize: pageSize)
    }

    public init(id: UUID = UUID(), pageIndex: Int, originalText: String, editedText: String,
                originalBoundsDisplay: CGRect, editedBoundsDisplay: CGRect,
                originalPDFFontName: String, fontMatch: FontMatchResult, selectedFontName: String,
                originalFontSize: CGFloat, fontSize: CGFloat,
                originalColorRGBA: [CGFloat], colorRGBA: [CGFloat],
                backgroundColorRGBA: [CGFloat]?, isNewBlock: Bool, isDeleted: Bool = false,
                isScannedBlock: Bool = false, ocrConfidence: Float? = nil,
                originalBaselineDisplayY: CGFloat = 0, characterSpacing: CGFloat = 0,
                originalCharacterSpacing: CGFloat = 0, skewAngleRadians: CGFloat = 0,
                estimatedBackgroundComplexity: Float = 0,
                erasePatchRectDisplay: CGRect? = nil, originalInkLeftDisplayX: CGFloat? = nil,
                ocrCharBoundsDisplay: [CGRect] = []) {
        self.id = id
        self.pageIndex = pageIndex
        self.originalText = originalText
        self.editedText = editedText
        self.originalBoundsDisplay = originalBoundsDisplay
        self.editedBoundsDisplay = editedBoundsDisplay
        self.originalPDFFontName = originalPDFFontName
        self.fontMatch = fontMatch
        self.selectedFontName = selectedFontName
        self.originalFontSize = originalFontSize
        self.fontSize = fontSize
        self.originalColorRGBA = originalColorRGBA
        self.colorRGBA = colorRGBA
        self.originalBackgroundColorRGBA = backgroundColorRGBA
        self.backgroundColorRGBA = backgroundColorRGBA
        self.isNewBlock = isNewBlock
        self.isDeleted = isDeleted
        self.isScannedBlock = isScannedBlock
        self.ocrConfidence = ocrConfidence
        self.originalBaselineDisplayY = originalBaselineDisplayY
        self.originalInkLeftDisplayX = originalInkLeftDisplayX
        self.characterSpacing = characterSpacing
        self.originalCharacterSpacing = originalCharacterSpacing
        self.skewAngleRadians = skewAngleRadians
        self.estimatedBackgroundComplexity = estimatedBackgroundComplexity
        self.erasePatchRectDisplay = erasePatchRectDisplay
        self.ocrCharBoundsDisplay = ScannedCharacterMap.characterRects(ocrCharBoundsDisplay, for: originalText)
        self.mappedEditedText = originalText
        self.mappedOriginalCharacterIndices = (0..<originalText.count).map { Optional($0) }
        self.originalSkewAngleRadians = skewAngleRadians
        self.originalBaselineForPixelPreservation = originalBaselineDisplayY
        self.originalInkLeftForPixelPreservation = originalInkLeftDisplayX
    }
}

/// Adobe 风格「编辑 PDF 文字」服务：提取页内可编辑文本行 + 匹配字体 + 重写页面输出。
public enum PDFTextEditService {

    /// 提取指定页上的可编辑文本块（自动识别扫描页/混合页并运行本地 OCR；返回扫描识别附加信息）。
    public static func extractEditableBlocksWithScanInfo(url: URL, pageIndex: Int, password: String? = nil) throws -> (blocks: [EditableTextBlock], scanInfo: ScannedPageEditInfo) {
        let native = try extractNativeEditableBlocks(url: url, pageIndex: pageIndex, password: password)
        let doc = try PDFDocumentService.open(url: url, password: password)
        guard pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) else {
            return (native, .none)
        }
        if let restored = try ScannedEditPersistence.storedBlocks(page: page, pageIndex: pageIndex) {
            let mixed = !native.isEmpty
            return (native + restored, ScannedPageEditInfo(
                isScannedPage: !mixed, isMixedPage: mixed, ocrLineCount: restored.filter { !$0.originalText.isEmpty }.count,
                lowConfidenceCount: restored.filter { ($0.ocrConfidence ?? 1) < 0.65 }.count,
                complexBackgroundCount: restored.filter { $0.estimatedBackgroundComplexity > 0.35 }.count,
                failureMessage: nil
            ))
        }
        let nativeChars = native.reduce(0) { $0 + $1.originalText.filter { !$0.isWhitespace }.count }
        let coverage = ScannedTextEditSupport.imageCoverageRatio(page: page)
        let isScannedPage = nativeChars < 8
        let isMixedPage = !isScannedPage && coverage > 0.25
        guard ScannedTextEditSupport.shouldRunOCR(page: page, nativeCharCount: nativeChars) else {
            return (native, .none)
        }
        // 调用扫描 OCR 并去掉内部重复的原生提取（ScannedTextEditSupport.extractScannedBlocks 内部已按框去重）
        let (scanned, scanInfoRaw) = try ScannedTextEditSupport.extractScannedBlocks(url: url, pageIndex: pageIndex, password: password, precomputedNativeBlocks: native)
        let merged = native + scanned
        let info = ScannedPageEditInfo(
            isScannedPage: isScannedPage,
            isMixedPage: isMixedPage,
            ocrLineCount: scanned.count,
            lowConfidenceCount: scanInfoRaw.lowConfidenceCount,
            complexBackgroundCount: scanInfoRaw.complexBackgroundCount,
            failureMessage: scanInfoRaw.failureMessage
        )
        return (merged, info)
    }

    /// 提取指定页上的可编辑文本块（含原始 PDF 字体匹配结果与周围背景色采样；扫描区域自动附带 OCR 块）。
    public static func extractEditableBlocks(url: URL, pageIndex: Int, password: String? = nil) throws -> [EditableTextBlock] {
        try extractEditableBlocksWithScanInfo(url: url, pageIndex: pageIndex, password: password).blocks
    }

    /// 提取页面原生 PDF 文本层文本块（不执行 OCR）。
    public static func extractNativeEditableBlocks(url: URL, pageIndex: Int, password: String? = nil) throws -> [EditableTextBlock] {
        let doc = try PDFDocumentService.open(url: url, password: password)
        guard pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) else {
            throw PDFEngineError.invalidSelection("页码超出范围")
        }
        let unlocked = try ScannedEditPersistence.editableInput(url: url, document: doc, password: password)
        defer { if let unlocked { try? FileManager.default.removeItem(at: unlocked) } }
        let workingURL = unlocked ?? url
        let extractionCopy = try ScannedEditPersistence.nativeExtractionCopy(url: workingURL, pageIndex: pageIndex, page: page, password: nil)
        defer { if let extractionCopy { try? FileManager.default.removeItem(at: extractionCopy) } }
        if let extractionCopy {
            let nativeDocument = try PDFDocumentService.open(url: extractionCopy)
            guard let nativePage = nativeDocument.page(at: pageIndex) else { throw PDFEngineError.invalidPageIndex(pageIndex) }
            return extractNativeEditableBlocks(page: nativePage, pageIndex: pageIndex)
        }
        return extractNativeEditableBlocks(page: page, pageIndex: pageIndex)
    }

    private static func extractNativeEditableBlocks(page: PDFPage, pageIndex: Int) -> [EditableTextBlock] {
        let dispSize = page.gerbeeDisplaySize
        let pageTransform = page.transform(for: .mediaBox)
        let crop = page.bounds(for: .cropBox)
        guard let fullSel = page.selection(for: crop) else { return [] }
        let lineSelections = fullSel.selectionsByLine()
        guard !lineSelections.isEmpty else { return [] }

        let rawEvents = PDFRawFontScanner.scan(page: page)
        let sampleImage = Rasterizer.render(page: page, dpi: 144)

        var blocks: [EditableTextBlock] = []
        for sel in lineSelections {
            let rawStr = (sel.string ?? "").precomposedStringWithCanonicalMapping
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let rawBounds = sel.bounds(for: page)
            var dispBounds = rawBounds.applying(pageTransform).standardized
            dispBounds.origin.x = max(0, dispBounds.origin.x)
            dispBounds.origin.y = max(0, dispBounds.origin.y)
            guard dispBounds.width >= 2, dispBounds.height >= 2 else { continue }

            let (kitFont, kitColor) = primaryAttributes(in: sel.attributedString)
            let fallbackFontName = kitFont?.fontName ?? "Helvetica"
            let fontSize = max(6, kitFont?.pointSize ?? max(8, dispBounds.height * 0.78))

            // 用 CGPDFScanner 定位的原始字体补全（捕捉 PDFKit 已经降级掉的真实 BaseFont）
            let nearestRaw = findNearestRawFont(for: dispBounds, in: rawEvents)
            let rawFontName = nearestRaw?.font.baseFont ?? fallbackFontName
            let match = PDFFontMatcher.match(
                pdfFontName: rawFontName,
                descriptorFlags: nearestRaw?.font.flags,
                italicAngle: nearestRaw?.font.italicAngle,
                fontWeight: nearestRaw?.font.fontWeight,
                sampleText: trimmed,
                size: fontSize
            )

            let colorRGBA = rgbaComponents(of: kitColor)
            let bgRGBA = sampleBackgroundColor(around: dispBounds, pageDisplaySize: dispSize, image: sampleImage)

            blocks.append(EditableTextBlock(
                pageIndex: pageIndex,
                originalText: trimmed,
                editedText: trimmed,
                originalBoundsDisplay: dispBounds,
                editedBoundsDisplay: dispBounds,
                originalPDFFontName: match.cleanPDFFontName,
                fontMatch: match,
                selectedFontName: match.matchedFontName,
                originalFontSize: fontSize,
                fontSize: fontSize,
                originalColorRGBA: colorRGBA,
                colorRGBA: colorRGBA,
                backgroundColorRGBA: bgRGBA,
                isNewBlock: false,
                isDeleted: false
            ))
        }
        return blocks
    }

    /// 把跨多页的所有文字修改写回生成新的 PDF（未改动页原样矢量复制；改动页支持纯矢量叠加或清除旧字底稿模式）。
    public static func applyEdits(url: URL,
                                  editsByPage: [Int: [EditableTextBlock]],
                                  removeUnderlyingText: Bool = false,
                                  outputURL: URL,
                                  password: String? = nil,
                                  progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }

        let activePages = editsByPage.filter { _, list in list.contains(where: { $0.isModified }) }
        guard !activePages.isEmpty else {
            // 无改动保留原始字节与自定义扫描状态，不经 PDFKit 重写。
            if url.standardizedFileURL != outputURL.standardizedFileURL {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                try data.write(to: outputURL, options: .atomic)
            }
            progress?(1)
            return
        }

        let containsScannedEdits = activePages.contains { index, blocks in
            blocks.contains(where: \.isScannedBlock)
                || (index >= 0 && index < total && doc.page(at: index).map { (try? ScannedEditPersistence.storedBlocks(page: $0, pageIndex: index)) != nil } == true)
        }
        if containsScannedEdits {
            try applyScannedEditsIncrementally(url: url, document: doc, activePages: activePages,
                                              removeUnderlyingText: removeUnderlyingText, outputURL: outputURL,
                                              password: password, progress: progress)
            return
        }

        let outDoc = PDFDocument()
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            if let pageEdits = activePages[i], !pageEdits.isEmpty {
                let rewritten = try rewritePage(page, blocks: pageEdits, removeUnderlyingText: removeUnderlyingText)
                outDoc.insert(rewritten, at: outDoc.pageCount)
            } else if let copied = page.copy() as? PDFPage {
                outDoc.insert(copied, at: outDoc.pageCount)
            }
            progress?(Double(i + 1) / Double(total))
        }
        guard outDoc.write(to: outputURL) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
    }

    // MARK: - 扫描页增量事务（可见补丁/路径与专用隐藏层完全隔离）

    private static func applyScannedEditsIncrementally(url: URL, document: PDFDocument,
                                                       activePages: [Int: [EditableTextBlock]],
                                                       removeUnderlyingText: Bool, outputURL: URL,
                                                       password: String?, progress: ProgressHandler?) throws {
        let unlocked = try ScannedEditPersistence.editableInput(url: url, document: document, password: password)
        defer { if let unlocked { try? FileManager.default.removeItem(at: unlocked) } }
        let updater = try PDFIncrementalUpdater(url: unlocked ?? url)
        let references = updater.pageReferences()
        guard references.count == document.pageCount else {
            throw PDFEngineError.unsupported("扫描编辑页面树无法完整解析，未写入不完整文档。")
        }
        let pageIndices = activePages.keys.sorted()
        for (ordinal, index) in pageIndices.enumerated() {
            guard references.indices.contains(index), let page = document.page(at: index), let submitted = activePages[index] else {
                throw PDFEngineError.invalidPageIndex(index)
            }
            let stored = try ScannedEditPersistence.storedBlocks(page: page, pageIndex: index)
            let hasScan = stored != nil || submitted.contains(where: \.isScannedBlock)
            if !hasScan {
                // 同一次跨页事务中的普通原生页沿用原有重绘行为，但不重拼整个 PDF。
                let rewritten = try rewritePage(page, blocks: submitted, removeUnderlyingText: removeUnderlyingText)
                let onePage = PDFDocument()
                onePage.insert(rewritten, at: 0)
                guard let data = onePage.dataRepresentation() else { throw PDFEngineError.writeFailed("创建原生文字编辑页失败") }
                updater.updateDictionary(references[index], updates: ["Contents": .array([])])
                try ScannedEditPersistence.appendOverlay(data, to: references[index], page: page, hidden: false, updater: updater)
                progress?(Double(ordinal + 1) / Double(pageIndices.count))
                continue
            }
            var blocks = submitted
            let originals: [EditableTextBlock]
            if let stored { originals = stored }
            else {
                originals = try extractEditableBlocks(url: url, pageIndex: index, password: password).filter(\.isScannedBlock)
            }
            // 调用方可只提交改动块；其余已存活扫描块仍必须写入新的唯一隐藏层。
            for original in originals {
                let alreadySubmitted = blocks.contains { candidate in
                    guard candidate.isScannedBlock else { return false }
                    if candidate.id == original.id { return true }
                    // 已保存状态的身份稳定；不同 ID 即使行框相交也不能互相吞掉。
                    // 首次 OCR 重取会生成新 ID，才用同文且同位的原块匹配本次提交。
                    guard stored == nil, candidate.originalText == original.originalText else { return false }
                    let intersection = candidate.originalBoundsDisplay.intersection(original.originalBoundsDisplay)
                    let smaller = min(candidate.originalBoundsDisplay.width * candidate.originalBoundsDisplay.height,
                                      original.originalBoundsDisplay.width * original.originalBoundsDisplay.height)
                    return !intersection.isNull && smaller > 0 && intersection.width * intersection.height / smaller > 0.8
                }
                if !alreadySubmitted { blocks.append(original) }
            }
            let size = page.gerbeeDisplaySize
            let state = try ScannedEditPersistence.encodedState(blocks: blocks, pageSize: size)
            // 所有验证和补丁生成先完成；任一步失败都不会触碰 outputURL。
            let visual = try scannedVisualOverlay(page: page, blocks: blocks)
            let hidden = try makeScannedOverlay(size: size) { context in
                for block in blocks where block.isScannedBlock && !block.isDeleted && !block.editedText.isEmpty {
                    ScannedTextEditSupport.drawPositionedHiddenText(block, context: context)
                }
            }
            #if DEBUG
            if let directory = ProcessInfo.processInfo.environment["GERBEE_SCAN_DEBUG_DIR"] {
                let debugURL = URL(fileURLWithPath: directory, isDirectory: true)
                try? FileManager.default.createDirectory(at: debugURL, withIntermediateDirectories: true)
                try? visual.write(to: debugURL.appendingPathComponent("page-\(index)-visual.pdf"))
                try? hidden.write(to: debugURL.appendingPathComponent("page-\(index)-hidden.pdf"))
            }
            #endif
            try ScannedEditPersistence.removeHiddenText(from: references[index], updater: updater)
            try ScannedEditPersistence.appendOverlay(visual, to: references[index], page: page, hidden: false, updater: updater)
            try ScannedEditPersistence.appendOverlay(hidden, to: references[index], page: page, hidden: true, updater: updater)
            updater.updateDictionary(references[index], updates: [ScannedEditPersistence.pageKey: state])
            progress?(Double(ordinal + 1) / Double(pageIndices.count))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = outputURL.deletingLastPathComponent().appendingPathComponent(".gerbee-scan-result-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: temporary) }
        _ = try updater.writeIncremental(outputURL: temporary)
        #if DEBUG
        if let directory = ProcessInfo.processInfo.environment["GERBEE_SCAN_DEBUG_DIR"] {
            let destination = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(outputURL.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.copyItem(at: temporary, to: destination)
        }
        #endif
        guard let verified = PDFDocument(url: temporary), !verified.isLocked, verified.pageCount == document.pageCount else {
            throw PDFEngineError.writeFailed("扫描编辑后 PDF 校验失败，未覆盖输出文件")
        }
        if fm.fileExists(atPath: outputURL.path) { _ = try fm.replaceItemAt(outputURL, withItemAt: temporary) }
        else { try fm.moveItem(at: temporary, to: outputURL) }
        progress?(1)
    }

    private static func makeScannedOverlay(size: CGSize, draw: (CGContext) throws -> Void) throws -> Data {
        var mediaBox = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw PDFEngineError.writeFailed("创建扫描编辑叠层失败")
        }
        context.beginPDFPage(nil)
        do { try draw(context) }
        catch { context.endPDFPage(); context.closePDF(); throw error }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private static func scannedVisualOverlay(page: PDFPage, blocks: [EditableTextBlock]) throws -> Data {
        let size = page.gerbeeDisplaySize
        let modified = blocks.filter(\.isModified)
        let scanned = modified.filter { $0.isScannedBlock && !$0.isNewBlock }
        var patches: [(CGImage, CGRect)] = []
        if !scanned.isEmpty {
            guard let canvas = ScannedTextEditSupport.renderCanvas(page: page, dpi: ScannedTextEditSupport.patchDPI) else {
                throw PDFEngineError.writeFailed("扫描页渲染失败，无法安全修复被删字符背景")
            }
            for block in scanned {
                let strictDeletion = block.isPureDeletionEdit
                let rectangles = strictDeletion
                    ? try block.validatedDeletionPatchRects(pageSize: size)
                    : [block.erasePatchRectDisplay ?? ScannedTextEditSupport.erasePatchRect(for: block.originalBoundsDisplay, pageSize: size)]
                for rect in rectangles {
                    if strictDeletion {
                        for other in blocks where other.id != block.id && !other.isDeleted {
                            let protected: [CGRect]
                            if other.isScannedBlock {
                                protected = zip(other.editedText, other.currentCharacterBoundsDisplay).compactMap { character, bounds in
                                    !character.isWhitespace && ScannedCharacterMap.validRect(bounds) ? bounds : nil
                                }
                            } else { protected = other.isModified ? [] : [other.originalBoundsDisplay] }
                            if let conflict = protected.first(where: { $0.intersects(rect) && !$0.intersection(rect).isEmpty }) {
                                if ProcessInfo.processInfo.environment["GERBEE_SCAN_TEST_DIAGNOSTICS"] == "1" {
                                    print("[SCAN_CROSS_GEOMETRY] deleting=\(block.originalText) patch=\(rect) preserved=\(other.originalText) bounds=\(conflict)")
                                }
                                throw PDFEngineError.invalidSelection("被删字符与相邻保留文字框重叠，无法安全擦除；未应用此次修改。")
                            }
                        }
                    }
                    guard let patch = ScannedTextEditSupport.makeRepairedPatch(
                        pageCanvas: canvas, patchDisplayRect: rect, pageDisplaySize: size,
                        scale: ScannedTextEditSupport.patchDPI / 72, lossless: strictDeletion
                    ) else { throw PDFEngineError.writeFailed("无法生成安全的扫描字符背景补丁，未回退为整行擦除") }
                    patches.append((patch.image, patch.rect))
                }
            }
        }
        return try makeScannedOverlay(size: size) { context in
            for (image, rect) in patches {
                context.saveGState()
                context.clip(to: rect)
                context.interpolationQuality = .none
                context.draw(image, in: rect)
                context.restoreGState()
            }
            for block in modified where !block.isScannedBlock && !block.isNewBlock {
                let rgba = block.backgroundColorRGBA ?? [1, 1, 1, 1]
                context.setFillColor(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba.count >= 4 ? rgba[3] : 1)
                context.fill(block.originalBoundsDisplay.insetBy(dx: -1.5, dy: -1.5))
            }
            for block in modified where !block.isDeleted && !block.editedText.isEmpty {
                if block.isScannedBlock {
                    if !block.preservesScannedPixels { ScannedTextEditSupport.drawScannedBlockText(block, context: context) }
                } else { drawVectorTextBlock(block, in: size, context: context) }
            }
        }
    }

    // MARK: 页面重绘细节

    private static func rewritePage(_ page: PDFPage, blocks: [EditableTextBlock], removeUnderlyingText: Bool) throws -> PDFPage {
        let dispSize = page.gerbeeDisplaySize
        var mediaBox = CGRect(origin: .zero, size: dispSize)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw PDFEngineError.writeFailed("创建文字编辑输出页失败")
        }

        let pageData = NSData(bytes: &mediaBox, length: MemoryLayout<CGRect>.size)
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: pageData,
                          kCGPDFContextCropBox as String: pageData] as CFDictionary)

        let scannedModified = blocks.filter { $0.isScannedBlock && $0.isModified }
        let nativeModified = blocks.filter { !$0.isScannedBlock && $0.isModified }
        // 若混合页同时修改了原生矢量文本，且未显式开启「清除旧字底稿」，仍保留原矢量内容以避免 300 DPI 栅格化降清晰度；
        // 被改的扫描块用局部背景修复补丁覆盖，被改的原生文本用采样背景色遮盖；纯扫描页或开启清除底稿时整页用 300 DPI 原图。
        let useFullRaster = removeUnderlyingText

        if useFullRaster {
            if let bgCG = Rasterizer.render(page: page, dpi: 300, maxPixelDimension: 9000) {
                ctx.draw(bgCG, in: mediaBox)
            } else if let cgPage = page.pageRef {
                CGPDFPageRenderer.drawPage(cgPage, in: mediaBox, context: ctx)
            }
        } else if let cgPage = page.pageRef {
            // 纯矢量原页 + 局部扫描修复补丁（未编辑区域零重采样）
            CGPDFPageRenderer.drawPage(cgPage, in: mediaBox, context: ctx)
        }

        // 1. 扫描块背景修复补丁（纯删字编辑仅擦除被删字符矩形并 100% 保留未删原字；其余修改/整行删除擦除整行）
        if !scannedModified.isEmpty {
            let patchDPI: CGFloat = 300
            let scale = patchDPI / 72.0
            if let canvas = ScannedTextEditSupport.renderCanvas(page: page, dpi: patchDPI) {
                for block in scannedModified {
                    let targetRects: [CGRect]
                    if block.isPureDeletionEdit {
                        targetRects = block.pureDeletionPatchRects(pageSize: dispSize)
                    } else {
                        targetRects = [block.erasePatchRectDisplay ?? ScannedTextEditSupport.erasePatchRect(for: block.originalBoundsDisplay, pageSize: dispSize)]
                    }
                    for baseRect in targetRects {
                        if let (patchImg, patchRect) = ScannedTextEditSupport.makeRepairedPatch(
                            pageCanvas: canvas, patchDisplayRect: baseRect, pageDisplaySize: dispSize, scale: scale
                        ) {
                            ctx.saveGState()
                            ctx.draw(patchImg, in: patchRect)
                            ctx.restoreGState()
                        } else {
                            let bg = block.backgroundColorRGBA ?? [0.95, 0.95, 0.95, 1]
                            ctx.saveGState()
                            ctx.setFillColor(red: bg[0], green: bg[1], blue: bg[2], alpha: bg.count >= 4 ? bg[3] : 1)
                            ctx.fill(baseRect)
                            ctx.restoreGState()
                        }
                    }
                }
            }
        }

        // 2. 覆盖被修改或被删除的原生文字块矩形（原生文本型编辑沿用）
        for block in nativeModified where !block.isNewBlock {
            let coverRect = block.originalBoundsDisplay.insetBy(dx: -1.5, dy: -1.5)
            let bg = block.backgroundColorRGBA ?? [1, 1, 1, 1]
            ctx.saveGState()
            ctx.setFillColor(red: bg[0], green: bg[1], blue: bg[2], alpha: bg.count >= 4 ? bg[3] : 1)
            ctx.fill(coverRect)
            ctx.restoreGState()
        }

        // 3. 用 CoreText 写出修改后 / 新增的矢量文字（纯删字扫描块仅写不可见可搜索文字层，保留未删原扫描字形）
        for block in blocks where block.isModified && !block.isDeleted {
            guard !block.editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if block.isScannedBlock {
                ScannedTextEditSupport.drawScannedBlockText(block, context: ctx, invisible: block.isPureDeletionEdit)
            } else {
                drawVectorTextBlock(block, in: dispSize, context: ctx)
            }
        }

        ctx.endPDFPage()
        ctx.closePDF()

        guard let singleDoc = PDFDocument(data: data as Data), let newPage = singleDoc.page(at: 0) else {
            throw PDFEngineError.writeFailed("解析编辑后页面失败")
        }
        return (newPage.copy() as? PDFPage) ?? newPage
    }

    private static func drawVectorTextBlock(_ block: EditableTextBlock, in pageSize: CGSize, context ctx: CGContext) {
        let font = NSFont(name: block.selectedFontName, size: max(4, block.fontSize))
            ?? NSFont.systemFont(ofSize: max(4, block.fontSize))
        let rgba = block.colorRGBA
        let color = NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba.count >= 4 ? rgba[3] : 1)
        let attr = NSAttributedString(string: block.editedText, attributes: [
            .font: font,
            .foregroundColor: color,
        ])

        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let targetW = max(24, block.editedBoundsDisplay.width + 6)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, attr.length),
            nil,
            CGSize(width: targetW, height: .greatestFiniteMagnitude),
            nil
        )
        let drawW = max(targetW, ceil(suggested.width) + 2)
        let drawH = max(block.editedBoundsDisplay.height + 2, ceil(suggested.height) + 2)

        // 顶部对齐锚定：加长多行文本时向下延展，保持首行位置不漂移
        let topY = min(pageSize.height, block.editedBoundsDisplay.maxY)
        let originY = max(0, topY - drawH)
        let drawRect = CGRect(x: block.editedBoundsDisplay.minX, y: originY, width: drawW, height: drawH)

        ctx.saveGState()
        ctx.textMatrix = .identity
        let path = CGPath(rect: drawRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attr.length), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    private static func primaryAttributes(in attr: NSAttributedString?) -> (NSFont?, NSColor?) {
        guard let attr, attr.length > 0 else { return (nil, nil) }
        var bestLen = -1
        var bestFont: NSFont?
        var bestColor: NSColor?
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length)) { attrs, range, _ in
            if range.length > bestLen {
                bestLen = range.length
                bestFont = attrs[.font] as? NSFont
                bestColor = attrs[.foregroundColor] as? NSColor
            }
        }
        return (bestFont, bestColor)
    }

    private static func findNearestRawFont(for rect: CGRect, in events: [PDFRawTextDrawEvent]) -> PDFRawTextDrawEvent? {
        guard !events.isEmpty else { return nil }
        let expanded = rect.insetBy(dx: -8, dy: -max(6, rect.height * 0.5))
        var best: PDFRawTextDrawEvent?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for ev in events {
            let p = ev.displayPoint
            guard expanded.contains(p) else { continue }
            let dist = hypot(p.x - rect.minX, p.y - rect.minY)
            if dist < bestScore {
                bestScore = dist
                best = ev
            }
        }
        return best
    }

    private static func rgbaComponents(of color: NSColor?) -> [CGFloat] {
        guard let color, let rgb = color.usingColorSpace(.sRGB) else {
            return [0, 0, 0, 1]
        }
        return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
    }

    /// 采样文本块外圈 2px 边缘像素的中位数颜色，自动适配浅底、表格底色或深色横幅。
    private static func sampleBackgroundColor(around dispRect: CGRect, pageDisplaySize: CGSize, image: CGImage?) -> [CGFloat] {
        guard let image, let provider = image.dataProvider, let cfData = provider.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return [1, 1, 1, 1]
        }
        let imgW = image.width, imgH = image.height
        let bytesPerPixel = max(1, image.bitsPerPixel / 8)
        let bytesPerRow = image.bytesPerRow
        let dataLen = CFDataGetLength(cfData)
        guard bytesPerPixel >= 3, imgW > 0, imgH > 0, pageDisplaySize.width > 0, pageDisplaySize.height > 0 else {
            return [1, 1, 1, 1]
        }

        let sx = CGFloat(imgW) / pageDisplaySize.width
        let sy = CGFloat(imgH) / pageDisplaySize.height
        // CGImage 像素坐标系原点在左上角
        let pxMinX = max(0, min(imgW - 1, Int(floor(dispRect.minX * sx)) - 2))
        let pxMaxX = max(0, min(imgW - 1, Int(ceil(dispRect.maxX * sx)) + 2))
        let pxMinY = max(0, min(imgH - 1, Int(floor((pageDisplaySize.height - dispRect.maxY) * sy)) - 2))
        let pxMaxY = max(0, min(imgH - 1, Int(ceil((pageDisplaySize.height - dispRect.minY) * sy)) + 2))

        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        func samplePixel(x: Int, y: Int) {
            let offset = y * bytesPerRow + x * bytesPerPixel
            guard offset >= 0, offset + 2 < dataLen else { return }
            rs.append(ptr[offset])
            gs.append(ptr[offset + 1])
            bs.append(ptr[offset + 2])
        }

        let stepX = max(1, (pxMaxX - pxMinX) / 16)
        for x in stride(from: pxMinX, through: pxMaxX, by: stepX) {
            samplePixel(x: x, y: pxMinY)
            samplePixel(x: x, y: pxMaxY)
        }
        let stepY = max(1, (pxMaxY - pxMinY) / 8)
        for y in stride(from: pxMinY, through: pxMaxY, by: stepY) {
            samplePixel(x: pxMinX, y: y)
            samplePixel(x: pxMaxX, y: y)
        }

        guard !rs.isEmpty else { return [1, 1, 1, 1] }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        return [CGFloat(rs[mid]) / 255.0, CGFloat(gs[mid]) / 255.0, CGFloat(bs[mid]) / 255.0, 1.0]
    }
}
