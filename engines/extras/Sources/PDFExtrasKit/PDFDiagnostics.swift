// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import Vision
import CoreImage

// MARK: - 诊断模型

/// 诊断问题类型。
public enum DiagnosticKind: String, Codable, Sendable {
    case cannotOpen
    case brokenXRef
    case multipleEOF
    case crossReferenceStream
    case objectStream
    case damagedPageTree
    case unembeddedFont
    case encrypted
    case permissionsRestricted
    case blankPage
    case unrenderablePage
    case skewedScan
    case orphanObjects
    case pageSizeAnomaly

    public var title: String {
        switch self {
        case .cannotOpen: return "无法打开"
        case .brokenXRef: return "交叉引用表（xref）损坏"
        case .multipleEOF: return "存在多个 %%EOF（增量更新残留）"
        case .crossReferenceStream: return "使用交叉引用流（/Type /XRef）"
        case .objectStream: return "使用对象流（/Type /ObjStm）"
        case .damagedPageTree: return "页面树损坏或页数异常"
        case .unembeddedFont: return "字体未嵌入"
        case .encrypted: return "文档已加密"
        case .permissionsRestricted: return "权限限制"
        case .blankPage: return "疑似空白页"
        case .unrenderablePage: return "页面无法渲染"
        case .skewedScan: return "扫描件疑似歪斜"
        case .orphanObjects: return "存在孤立对象"
        case .pageSizeAnomaly: return "页面尺寸异常"
        }
    }
}

public enum DiagnosticSeverity: String, Codable, Sendable, Comparable {
    case info
    case warning
    case error

    public var title: String {
        switch self {
        case .info: return "提示"
        case .warning: return "警告"
        case .error: return "严重"
        }
    }
    private var rank: Int { switch self { case .info: return 0; case .warning: return 1; case .error: return 2 } }
    public static func < (lhs: DiagnosticSeverity, rhs: DiagnosticSeverity) -> Bool { lhs.rank < rhs.rank }
}

public struct DiagnosticIssue: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var kind: DiagnosticKind
    public var severity: DiagnosticSeverity
    /// 涉及页（0-based）
    public var pages: [Int]
    public var detail: String

    public init(kind: DiagnosticKind, severity: DiagnosticSeverity, pages: [Int] = [], detail: String) {
        self.id = "\(kind.rawValue)-\(pages.map(String.init).joined(separator: ","))-\(detail.prefix(16))"
        self.kind = kind
        self.severity = severity
        self.pages = pages
        self.detail = detail
    }
}

public struct DiagnosticsReport: Codable, Sendable, Equatable {
    public var fileURL: String
    public var pageCount: Int
    public var isEncrypted: Bool
    public var isLocked: Bool
    public var usesXRefStream: Bool
    public var usesObjectStream: Bool
    public var eofCount: Int
    public var issues: [DiagnosticIssue]
    public var summary: String

    public init(fileURL: String, pageCount: Int, isEncrypted: Bool, isLocked: Bool,
                usesXRefStream: Bool, usesObjectStream: Bool, eofCount: Int,
                issues: [DiagnosticIssue], summary: String) {
        self.fileURL = fileURL
        self.pageCount = pageCount
        self.isEncrypted = isEncrypted
        self.isLocked = isLocked
        self.usesXRefStream = usesXRefStream
        self.usesObjectStream = usesObjectStream
        self.eofCount = eofCount
        self.issues = issues
        self.summary = summary
    }

    public func jsonText() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    public var textReport: String {
        var lines: [String] = []
        lines.append("文件：\(fileURL)")
        lines.append("页数：\(pageCount)  加密：\(isEncrypted ? "是" : "否")  锁定：\(isLocked ? "是" : "否")")
        lines.append("xref 流：\(usesXRefStream ? "是" : "否")  对象流：\(usesObjectStream ? "是" : "否")  %%EOF 数量：\(eofCount)")
        lines.append("诊断结论：\(summary)")
        if issues.isEmpty {
            lines.append("未发现问题。")
        } else {
            for issue in issues {
                let pages = issue.pages.isEmpty ? "" : "（第 \(issue.pages.map { String($0 + 1) }.joined(separator: ",")) 页）"
                lines.append("[\(issue.severity.title)] \(issue.kind.title)\(pages)：\(issue.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 诊断器

public enum PDFDiagnostics {

    /// 对 PDF 做只读诊断（不修改文件、不产出文件）。
    public static func diagnose(url: URL, password: String? = nil) -> DiagnosticsReport {
        var issues: [DiagnosticIssue] = []
        let data = (try? Data(contentsOf: url)) ?? Data()
        let bytes = [UInt8](data)
        let text = String(decoding: data, as: UTF8.self)
        let eofCount = countOccurrences(of: Data("%%EOF".utf8), in: data)
        let usesXRefStream = text.contains("/Type /XRef") || text.contains("/Type/XRef")
        let usesObjectStream = text.contains("/Type /ObjStm") || text.contains("/Type/ObjStm")

        if eofCount > 1 {
            issues.append(DiagnosticIssue(kind: .multipleEOF, severity: .warning,
                                          detail: "检测到 \(eofCount) 个 %%EOF，文件可能包含增量更新残留历史"))
        }
        if usesXRefStream {
            issues.append(DiagnosticIssue(kind: .crossReferenceStream, severity: .info,
                                          detail: "文档使用交叉引用流（/Type /XRef），经典 xref 重建需升级支持"))
        }
        if usesObjectStream {
            issues.append(DiagnosticIssue(kind: .objectStream, severity: .info,
                                          detail: "文档使用对象流（/Type /ObjStm），对象压缩在流内"))
        }

        // 能否用 PDFKit 打开
        let doc = PDFDocument(url: url)
        var pageCount = 0
        var isEncrypted = false
        if let doc {
            isEncrypted = doc.isEncrypted
            if doc.isLocked {
                issues.append(DiagnosticIssue(kind: .encrypted, severity: .warning, detail: "文档已加密，需要打开密码"))
                if let password, !password.isEmpty {
                    if !doc.unlock(withPassword: password) {
                        issues.append(DiagnosticIssue(kind: .encrypted, severity: .error, detail: "提供的密码无法解锁文档"))
                    }
                }
            }
            if !doc.isLocked {
                pageCount = doc.pageCount
                if pageCount == 0 {
                    issues.append(DiagnosticIssue(kind: .damagedPageTree, severity: .error, detail: "页数为 0，页面树可能损坏"))
                } else {
                    diagnosePages(doc: doc, issues: &issues)
                }
            }
        } else {
            // PDFKit 打不开：检查是否能重建 xref
            issues.append(DiagnosticIssue(kind: .brokenXRef, severity: .error,
                                          detail: "PDFKit 无法打开文档；xref/trailer 可能损坏"))
            if PDFRepairService.rebuildClassicXRef(from: data) == nil {
                issues.append(DiagnosticIssue(kind: .damagedPageTree, severity: .error, detail: "无法扫描出有效对象与 Root Catalog"))
            }
        }

        // 字节级对象扫描：孤立对象（无 page 引用的 xobject 等）近似统计
        diagnoseStructure(data: data, bytesCount: bytes.count, issues: &issues)

        let hasError = issues.contains { $0.severity == .error }
        let summary: String
        if hasError { summary = "检测到严重问题（\(issues.filter { $0.severity == .error }.count) 项），建议修复" }
        else if issues.isEmpty { summary = "文档结构正常，未发现明显问题" }
        else { summary = "文档可打开，存在 \(issues.count) 项提示/警告" }
        return DiagnosticsReport(fileURL: url.path, pageCount: pageCount, isEncrypted: isEncrypted,
                                 isLocked: doc?.isLocked ?? true, usesXRefStream: usesXRefStream,
                                 usesObjectStream: usesObjectStream, eofCount: eofCount,
                                 issues: issues, summary: summary)
    }

    // MARK: - 页级诊断

    private static func diagnosePages(doc: PDFDocument, issues: inout [DiagnosticIssue]) {
        var unembeddedFonts: Set<String> = []
        var unembeddedPages: Set<Int> = []
        var blankPages: [Int] = []
        var unrenderable: [Int] = []
        var skewedPages: [(Int, CGFloat)] = []
        var sizeAnomalies: [Int] = []
        var sizes: [Int: (CGSize, CGSize)] = [:]

        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else {
                unrenderable.append(i)
                continue
            }
            let disp = page.gerbeeDisplaySize
            sizes[i] = (disp, disp)
            // 尺寸异常：0 或极大/极小
            if disp.width < 36 || disp.height < 36 || disp.width > 20000 || disp.height > 20000 {
                sizeAnomalies.append(i)
            }
            // 渲染检测
            let cg = Rasterizer.render(page: page, dpi: 36, maxPixelDimension: 300)
            if cg == nil { unrenderable.append(i) }
            // 空白页：无文字且渲染全白（低 DPI 采样）
            let rawText = page.string ?? ""
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, let cg {
                if isNearlyBlank(cg) { blankPages.append(i) }
            }
            // 未嵌入字体检测（通过 CGPDF 页面字典读取）
            if let ref = page.pageRef {
                if let missing = unembeddedFontNames(of: ref), !missing.isEmpty {
                    unembeddedFonts.formUnion(missing)
                    unembeddedPages.insert(i)
                }
                // 扫描件倾斜检测（仅对无文字页做，避免耗时）
                if text.isEmpty, let cg, i < 20 {
                    if let angle = detectSkew(cgImage: cg), abs(angle) > 1.0 {
                        skewedPages.append((i, angle))
                    }
                }
            }
        }
        if !unembeddedFonts.isEmpty {
            issues.append(DiagnosticIssue(kind: .unembeddedFont, severity: .warning,
                                          pages: Array(unembeddedPages).sorted(),
                                          detail: "未嵌入字体：\(unembeddedFonts.sorted().joined(separator: ", "))（在其他设备可能被替换跑版）"))
        }
        if !blankPages.isEmpty {
            issues.append(DiagnosticIssue(kind: .blankPage, severity: .warning, pages: blankPages,
                                          detail: "共 \(blankPages.count) 页疑似空白页（无文本且渲染为空白）"))
        }
        if !unrenderable.isEmpty {
            issues.append(DiagnosticIssue(kind: .unrenderablePage, severity: .error, pages: unrenderable,
                                          detail: "共 \(unrenderable.count) 页无法渲染"))
        }
        for (p, angle) in skewedPages {
            issues.append(DiagnosticIssue(kind: .skewedScan, severity: .info, pages: [p],
                                          detail: String(format: "扫描页倾斜约 %.1f°（可使用纠偏修复）", angle)))
        }
        if !sizeAnomalies.isEmpty {
            issues.append(DiagnosticIssue(kind: .pageSizeAnomaly, severity: .warning, pages: sizeAnomalies,
                                          detail: "页面尺寸异常（过小或过大）"))
        }
    }

    private static func isNearlyBlank(_ image: CGImage) -> Bool {
        guard let rep = NSBitmapImageRep(cgImage: image).bitmapData else { return false }
        let bpr = image.bytesPerRow
        let bpp = max(1, image.bitsPerPixel / 8)
        var dark = 0, total = 0
        let stepX = max(1, image.width / 60), stepY = max(1, image.height / 60)
        var y = 0
        while y < image.height {
            var x = 0
            while x < image.width {
                let p = rep + y * bpr + x * bpp
                var lum = 255
                if bpp >= 4 {
                    // RGBA：alpha 为 0 时视为空白
                    let alpha = Int(p[3])
                    if alpha > 8 {
                        lum = (Int(p[0]) * 299 + Int(p[1]) * 587 + Int(p[2]) * 114) / 1000
                    }
                } else {
                    lum = bpp > 1 ? (Int(p[0]) * 299 + Int(p[1]) * 587 + Int(p[2]) * 114) / 1000 : Int(p[0])
                }
                if lum < 220 { dark += 1 }
                total += 1
                x += stepX
            }
            y += stepY
        }
        return total > 0 && Double(dark) / Double(total) < 0.002
    }

    // MARK: - 字体嵌入检查（/FontFile*）

    private static func unembeddedFontNames(of page: CGPDFPage) -> [String]? {
        guard let dict = page.dictionary else { return nil }
        var resources: CGPDFDictionaryRef?
        var current: CGPDFDictionaryRef? = dict
        var depth = 0
        while let d = current, depth < 32 {
            if CGPDFDictionaryGetDictionary(d, "Resources", &resources), resources != nil { break }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Parent", &parent), let p = parent {
                current = p; depth += 1
            } else { break }
        }
        guard let resources else { return nil }
        var fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { return nil }
        let box = FontCheckBox()
        CGPDFDictionaryApplyFunction(fonts, { key, obj, info in
            guard let info else { return }
            let b = Unmanaged<FontCheckBox>.fromOpaque(info).takeUnretainedValue()
            var fontDict: CGPDFDictionaryRef?
            if let d = CGPDFObjectGetDictionary(obj), CGPDFDictionaryGetDictionary(d, "FontDescriptor", &fontDict) {
                // Type0 字体：FontDescriptor 在 DescendantFonts[0] 中
            }
            b.checkFont(name: String(cString: key), obj: obj)
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.missing.isEmpty ? nil : Array(box.missing)
    }

    private final class FontCheckBox {
        var missing = Set<String>()
        func checkFont(name: String, obj: CGPDFObjectRef) {
            // 解析字体字典（可能为字典或引用）
            guard let dict = CGPDFObjectGetDictionary(obj) else { return }
            var subtypePtr: UnsafePointer<CChar>?
            var subtype = ""
            if CGPDFDictionaryGetName(dict, "Subtype", &subtypePtr), let s = subtypePtr { subtype = String(cString: s) }
            var baseFontPtr: UnsafePointer<CChar>?
            var baseFont = name
            if CGPDFDictionaryGetName(dict, "BaseFont", &baseFontPtr), let b = baseFontPtr { baseFont = String(cString: b) }
            // Type3 字体无 FontDescriptor，不检查
            if subtype == "Type3" { return }
            // Type0 → DescendantFonts[0] 再查 FontDescriptor
            var descriptor: CGPDFDictionaryRef?
            if subtype == "Type0" {
                var descFonts: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dict, "DescendantFonts", &descFonts), let arr = descFonts {
                    var childObj: CGPDFObjectRef?
                    if CGPDFArrayGetObject(arr, 0, &childObj), let childObj, let child = CGPDFObjectGetDictionary(childObj) {
                        CGPDFDictionaryGetDictionary(child, "FontDescriptor", &descriptor)
                    }
                }
            } else {
                CGPDFDictionaryGetDictionary(dict, "FontDescriptor", &descriptor)
            }
            guard let fd = descriptor else {
                // 标准 14 字体（Helvetica/Times 等）不需要 FontDescriptor；基本字体名判断
                let base = baseFont.split(separator: "+").last.map(String.init) ?? baseFont
                let standard: Set<String> = ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
                                             "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
                                             "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
                                             "Symbol", "ZapfDingbats"]
                if standard.contains(base) || base.hasPrefix("Helvetica") || base.hasPrefix("Times") || base.hasPrefix("Courier") { return }
                missing.insert(baseFont)
                return
            }
            // FontDescriptor 中是否有 FontFile/FontFile2/FontFile3
            var hasFile = false
            for key in ["FontFile", "FontFile2", "FontFile3"] {
                var stream: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(fd, key, &stream), stream != nil { hasFile = true; break }
                var refObj: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(fd, key, &refObj), let refObj {
                    var s2: CGPDFStreamRef?
                    if CGPDFObjectGetValue(refObj, .stream, &s2), s2 != nil { hasFile = true; break }
                }
            }
            if !hasFile { missing.insert(baseFont) }
        }
    }

    // MARK: - 倾斜检测（VNDetectHorizonRequest）

    public static func detectSkew(cgImage: CGImage) -> CGFloat? {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else { return nil }
            // 返回弧度，转角度（顺时针为正；接近 0 表示水平）
            return CGFloat(obs.angle) * 180 / .pi
        } catch {
            return nil
        }
    }

    // MARK: - 结构扫描

    private static func diagnoseStructure(data: Data, bytesCount: Int, issues: inout [DiagnosticIssue]) {
        // 统计对象数与 /Type /Page 数，粗略判断孤立对象
        let text = String(decoding: data, as: UTF8.self)
        // PDF 规范中 endobj 前多为换行而非空格：同时统计 "endobj" 并排除关键字误计
        let objCount = countOccurrences(of: Data("endobj".utf8), in: data)
        let pageObjs = countOccurrences(of: Data("/Type /Page".utf8), in: data) + countOccurrences(of: Data("/Type/Page".utf8), in: data)
        if objCount > 0 && pageObjs == 0 {
            issues.append(DiagnosticIssue(kind: .orphanObjects, severity: .warning,
                                          detail: "对象数 \(objCount) 但未发现 /Type /Page 页面对象"))
        }
        _ = text; _ = bytesCount
    }

    private static func countOccurrences(of pattern: Data, in data: Data) -> Int {
        guard !pattern.isEmpty, data.count >= pattern.count else { return 0 }
        var count = 0
        var start = data.startIndex
        while let r = data.range(of: pattern, options: [], in: start..<data.endIndex) {
            count += 1
            start = r.upperBound
        }
        return count
    }
}

private extension CGPDFObjectRef {
    /// 将对象解析为字典（若是字典直接返回；若是间接引用也由 CGPDF 函数自动解引用，CGPDFDictionaryGetDictionary 可处理）
    var dictionaryValue: CGPDFDictionaryRef? {
        var d: CGPDFDictionaryRef?
        if CGPDFObjectGetValue(self, .dictionary, &d) { return d }
        return nil
    }
}

private func CGPDFObjectGetDictionary(_ obj: CGPDFObjectRef) -> CGPDFDictionaryRef? {
    var d: CGPDFDictionaryRef?
    if CGPDFObjectGetValue(obj, .dictionary, &d), let d { return d }
    return nil
}
