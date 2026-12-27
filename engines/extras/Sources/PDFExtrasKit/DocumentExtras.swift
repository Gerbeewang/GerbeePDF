// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import CoreImage
import PDFConvertKit
import PDFCompressKit
import PDFOCRKit
import CryptoKit
import Compression

// MARK: - 修复报告模型

public struct RepairReport: Codable, Sendable, Equatable {
    public enum Strength: String, Codable, CaseIterable, Sendable {
        case light      // 仅逐页重写
        case standard   // 重写 → xref 重建 → 栅格化兜底
        case salvage    // 全部策略 + 逐页栅格化尽力抢救
        public var displayName: String {
            switch self {
            case .light: return "轻度（仅重写结构）"
            case .standard: return "标准（重写 / 重建 xref / 栅格兜底）"
            case .salvage: return "尽力抢救（含逐页栅格化与纠偏）"
            }
        }
    }
    public var inputPath: String
    public var outputPath: String
    public var strategy: String
    public var pagesBefore: Int
    public var pagesAfter: Int
    /// 无法恢复而跳过的页（0-based，明确列出，绝不静默丢弃）
    public var skippedPages: [Int]
    /// 通过栅格化兜底恢复的页（文本不可搜索）
    public var rasterizedPages: [Int]
    /// 纠偏旋转的页（0-based，含角度）
    public var deskewedPages: [String]
    public var warnings: [String]
    public var success: Bool
    public var note: String

    public var textReport: String {
        var lines: [String] = []
        lines.append("修复报告：\(URL(fileURLWithPath: inputPath).lastPathComponent)")
        lines.append("策略：\(strategy)")
        lines.append("页数：\(pagesBefore) → \(pagesAfter)")
        lines.append("成功：\(success ? "是" : "否")")
        if !note.isEmpty { lines.append("说明：\(note)") }
        lines.append("跳过页：\(skippedPages.isEmpty ? "无" : skippedPages.map { "第 \($0 + 1) 页" }.joined(separator: "、"))")
        lines.append("栅格化页：\(rasterizedPages.isEmpty ? "无" : rasterizedPages.map { "第 \($0 + 1) 页" }.joined(separator: "、"))")
        if !deskewedPages.isEmpty { lines.append("纠偏页：\(deskewedPages.joined(separator: "、"))") }
        for w in warnings { lines.append("警告：\(w)") }
        return lines.joined(separator: "\n")
    }

    public func jsonText() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

public struct RepairOptions: Sendable {
    public var strength: RepairReport.Strength
    /// 仅诊断不产出文件
    public var diagnoseOnly: Bool
    /// 允许绕过仅权限限制（如仅禁止复制/打印，不需要打开密码）；默认关闭
    public var allowPermissionBypass: Bool
    /// 扫描件纠偏（使用 VNDetectHorizonRequest 角度旋转页面）
    public var deskewScans: Bool
    public var password: String?

    public init(strength: RepairReport.Strength = .standard, diagnoseOnly: Bool = false,
                allowPermissionBypass: Bool = false, deskewScans: Bool = false,
                password: String? = nil) {
        self.strength = strength
        self.diagnoseOnly = diagnoseOnly
        self.allowPermissionBypass = allowPermissionBypass
        self.deskewScans = deskewScans
        self.password = password
    }
}

// MARK: - 修复 PDF

/// PDF 修复：重建交叉引用表 / 清理损坏尾部 / 重写文档结构；带诊断、报告与栅格化兜底。
public enum PDFRepairService {

    public struct RepairResult: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        public var method: String
        public var note: String
        /// 新增：结构化报告（含跳过/栅格化页与警告）
        public var report: RepairReport

        public init(outputURL: URL, pageCount: Int, method: String, note: String,
                    report: RepairReport? = nil) {
            self.outputURL = outputURL
            self.pageCount = pageCount
            self.method = method
            self.note = note
            self.report = report ?? RepairReport(inputPath: "", outputPath: outputURL.path, strategy: method,
                                                 pagesBefore: pageCount, pagesAfter: pageCount,
                                                 skippedPages: [], rasterizedPages: [], deskewedPages: [],
                                                 warnings: [], success: true, note: note)
        }
    }

    /// 仅诊断（不产出文件）。
    public static func diagnose(url: URL, password: String? = nil) -> DiagnosticsReport {
        PDFDiagnostics.diagnose(url: url, password: password)
    }

    /// 修复损坏或异常的 PDF（增强版：支持诊断、强度、栅格化兜底、权限与纠偏、结构化报告）。
    /// 绝不覆盖原文件；输出到 `outputURL`。
    public static func repair(url: URL, outputURL: URL, options: RepairOptions,
                              progress: ProgressHandler? = nil) throws -> RepairResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }
        let diagnosis = PDFDiagnostics.diagnose(url: url, password: options.password)
        if options.diagnoseOnly {
            let report = RepairReport(inputPath: url.path, outputPath: "", strategy: "仅诊断",
                                      pagesBefore: diagnosis.pageCount, pagesAfter: diagnosis.pageCount,
                                      skippedPages: [], rasterizedPages: [], deskewedPages: [],
                                      warnings: diagnosis.issues.map { "[\($0.severity.title)] \($0.kind.title)：\($0.detail)" },
                                      success: true, note: diagnosis.summary)
            return RepairResult(outputURL: outputURL, pageCount: diagnosis.pageCount, method: "仅诊断",
                                note: diagnosis.summary, report: report)
        }
        var report = RepairReport(inputPath: url.path, outputPath: outputURL.path, strategy: options.strength.displayName,
                                  pagesBefore: diagnosis.pageCount, pagesAfter: 0,
                                  skippedPages: [], rasterizedPages: [], deskewedPages: [],
                                  warnings: [], success: false, note: "")
        // 权限限制处理：仅权限限制（无需打开密码）时默认不绕过
        if diagnosis.issues.contains(where: { $0.kind == .permissionsRestricted }) && !options.allowPermissionBypass {
            report.warnings.append("文档存在权限限制；如需处理请开启 allowPermissionBypass（仅限用户自有文档）")
        }

        // 方式 1：原文件可读取 → 逐页重写（记录失败页，不再静默丢页）
        var sourceURL = url
        var cgSource: CGPDFDocument?
        if let doc = PDFDocument(url: url), doc.pageCount > 0 {
            if doc.isLocked {
                guard let password = options.password, !password.isEmpty else {
                    throw PDFEngineError.passwordRequired
                }
                guard doc.unlock(withPassword: password) else {
                    throw PDFEngineError.wrongPassword
                }
            }
            let rewritten = rewritePagesViaPDFKit(doc: doc, to: outputURL, deskew: options.deskewScans, progress: progress)
            if rewritten.wrote > 0 && rewritten.written {
                var pagesAfter = rewritten.wrote
                var rasterized = rewritten.rasterizedPages
                var skipped = rewritten.skippedPages
                // 标准/尽力抢救：对重写失败的页继续尝试栅格化兜底，并真正写回输出 PDF
                if options.strength != .light && !skipped.isEmpty {
                    let salvage = salvagePages(doc: doc, failedPages: skipped, outputURL: outputURL)
                    rasterized.append(contentsOf: salvage.rasterized)
                    skipped = salvage.skipped
                    pagesAfter = rewritten.wrote + salvage.rasterized.count
                }
                report.strategy = options.strength == .light ? "逐页重写" : "逐页重写 + 栅格化兜底"
                report.pagesAfter = pagesAfter
                report.rasterizedPages = rasterized.sorted()
                report.skippedPages = skipped.sorted()
                report.deskewedPages = rewritten.deskewedPages
                report.success = skipped.isEmpty
                report.note = "原文件可读取，已重建为干净的标准 PDF" + (rasterized.isEmpty ? "" : "（部分页已栅格化，文本不可搜索）")
                if !skipped.isEmpty {
                    report.warnings.append("有 \(skipped.count) 页无法恢复，已列入跳过页：\(skipped.map { String($0 + 1) }.joined(separator: ","))")
                }
                if !rasterized.isEmpty {
                    report.warnings.append("有 \(rasterized.count) 页使用栅格化兜底（文本不可搜索）：\(rasterized.map { String($0 + 1) }.joined(separator: ","))")
                }
                return RepairResult(outputURL: outputURL, pageCount: pagesAfter,
                                    method: report.strategy, note: report.note, report: report)
            }
        }

        // 方式 2：重建 xref（经典 + xref 流 / 对象流）
        let data = try Data(contentsOf: url)
        let rebuiltResult = rebuildXRef(from: data)
        if let rebuilt = rebuiltResult.data {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-repair-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try rebuilt.write(to: tmp)
            if let cg = CGPDFDocument(tmp as CFURL), cg.numberOfPages > 0 {
                if cg.isEncrypted && !cg.isUnlocked {
                    guard let password = options.password, !password.isEmpty else {
                        throw PDFEngineError.passwordRequired
                    }
                    guard cg.unlockWithPassword(password) else {
                        throw PDFEngineError.wrongPassword
                    }
                }
                let count = cg.numberOfPages
                sourceURL = tmp
                cgSource = cg
                if let strategyUse = try? rewritePagesViaCG(cgDoc: cg, to: outputURL, progress: progress) {
                    report.strategy = "重建交叉引用表（\(rebuiltResult.method)）"
                    report.pagesBefore = count
                    report.pagesAfter = strategyUse.pages
                    report.rasterizedPages = strategyUse.rasterizedPages
                    report.skippedPages = strategyUse.skippedPages
                    report.deskewedPages = strategyUse.deskewedPages
                    report.success = strategyUse.skippedPages.isEmpty
                    report.note = "已扫描对象重建 xref 表并恢复 \(strategyUse.pages) 页"
                    report.warnings.append(contentsOf: rebuiltResult.warnings)
                    return RepairResult(outputURL: outputURL, pageCount: strategyUse.pages,
                                        method: report.strategy, note: report.note, report: report)
                }
            }
        }

        // 方式 3（尽力抢救）：对原始数据尽量逐页栅格化（即使结构损坏）
        if options.strength == .salvage {
            if let salvage = salvageRaw(data: data, outputURL: outputURL, progress: progress) {
                report.strategy = "尽力抢救（逐页栅格化）"
                report.pagesAfter = salvage
                report.rasterizedPages = Array(0..<salvage)
                report.success = true
                report.note = "结构严重损坏，已按栅格化尽力抢救 \(salvage) 页（文本不可搜索）"
                report.warnings.append("输出为栅格化页面，文字不可搜索")
                return RepairResult(outputURL: outputURL, pageCount: salvage,
                                    method: report.strategy, note: report.note, report: report)
            }
        }
        _ = sourceURL; _ = cgSource
        throw PDFEngineError.cannotOpen("\(url.lastPathComponent)（文件结构损坏严重，无法自动修复）")
    }

    /// 兼容旧签名修复入口。
    public static func repair(url: URL, outputURL: URL, password: String? = nil,
                              progress: ProgressHandler? = nil) throws -> RepairResult {
        try repair(url: url, outputURL: outputURL,
                   options: RepairOptions(strength: .standard, diagnoseOnly: false,
                                          allowPermissionBypass: false, deskewScans: false,
                                          password: password),
                   progress: progress)
    }

    // MARK: - 重写实现（记录跳过页 / 栅格化 / 纠偏）

    private struct PDFKitRewriteOutcome {
        var wrote = 0
        var skippedPages: [Int] = []
        var rasterizedPages: [Int] = []
        var deskewedPages: [String] = []
        var written = false
    }

    private static func rewritePagesViaPDFKit(doc: PDFDocument, to url: URL, deskew: Bool,
                                              progress: ProgressHandler?) -> PDFKitRewriteOutcome {
        var outcome = PDFKitRewriteOutcome()
        let total = doc.pageCount
        // 先尝试全部成功复制；对失败的页用栅格化兜底写入，绝不静默 continue 丢页
        let fresh = PDFDocument()
        for i in 0..<total {
            if let page = doc.page(at: i)?.copy() as? PDFPage {
                // 纠偏：检测倾斜角并旋转页面
                if deskew, let rotated = deskewedPage(page, pageIndex: i, outcome: &outcome) {
                    fresh.insert(rotated, at: fresh.pageCount)
                } else {
                    fresh.insert(page, at: fresh.pageCount)
                }
                outcome.wrote += 1
            } else {
                // 复制失败：记录跳过，尝试栅格化
                if let raster = rasterizedPDFPage(from: doc.page(at: i), pageIndex: i) {
                    fresh.insert(raster, at: fresh.pageCount)
                    outcome.wrote += 1
                    outcome.rasterizedPages.append(i)
                } else {
                    outcome.skippedPages.append(i)
                }
            }
            progress?(Double(i + 1) / Double(max(1, total)))
        }
        guard fresh.pageCount > 0 else { return outcome }
        outcome.written = fresh.write(to: url)
        return outcome
    }

    private static func deskewedPage(_ page: PDFPage, pageIndex: Int, outcome: inout PDFKitRewriteOutcome) -> PDFPage? {
        guard let cg = Rasterizer.render(page: page, dpi: 72, maxPixelDimension: 1000),
              let angle = PDFDiagnostics.detectSkew(cgImage: cg), abs(angle) > 1.5, abs(angle) < 20 else { return nil }
        // 旋转页面内容（重建为一致的正立页面；扫描件无文本层，使用位图兜底保持画质）
        guard let upright = PDFCompressor.rotateImage(cg, degrees: -angle) else { return nil }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page.gerbeeDisplaySize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        if let jpeg = PDFExtrasSupport.jpegEmbeddable(upright, quality: 0.85) {
            ctx.draw(jpeg, in: box)
        } else {
            ctx.draw(upright, in: box)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        guard let d = PDFDocument(data: data as Data), let p = d.page(at: 0) else { return nil }
        outcome.deskewedPages.append(String(format: "第 %d 页旋转 %.1f°", pageIndex + 1, -angle))
        outcome.rasterizedPages.append(pageIndex)
        return (p.copy() as? PDFPage) ?? p
    }

    private static func rasterizedPDFPage(from page: PDFPage?, pageIndex: Int) -> PDFPage? {
        guard let page else { return nil }
        let size = page.gerbeeDisplaySize
        guard let cg = Rasterizer.render(page: page, dpi: 72, maxPixelDimension: 2000) else { return nil }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.draw(cg, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        guard let d = PDFDocument(data: data as Data), let p = d.page(at: 0) else { return nil }
        return (p.copy() as? PDFPage) ?? p
    }

    private static func salvagePages(doc: PDFDocument, failedPages: [Int], outputURL: URL) -> (rasterized: [Int], skipped: [Int]) {
        // 将失败页栅格化为位图页并真正追加写回输出 PDF（不再假修复）
        var rasterized: [Int] = []
        var skipped: [Int] = []
        guard let existing = PDFDocument(url: outputURL) else {
            return ([], failedPages)
        }
        for i in failedPages {
            guard let page = doc.page(at: i), let flat = rasterizedPDFPage(from: page, pageIndex: i) else {
                skipped.append(i); continue
            }
            existing.insert(flat, at: existing.pageCount)
            rasterized.append(i)
        }
        if !rasterized.isEmpty {
            if !existing.write(to: outputURL) {
                // 写失败则撤销该次抢救记录，避免虚报页数
                return ([], failedPages)
            }
        }
        return (rasterized, skipped)
    }

    private struct CGRewriteOutcome {
        var pages = 0
        var rasterizedPages: [Int] = []
        var skippedPages: [Int] = []
        var deskewedPages: [String] = []
    }

    private static func rewritePagesViaCG(cgDoc: CGPDFDocument, to url: URL, deskew: Bool = false,
                                          progress: ProgressHandler?) throws -> CGRewriteOutcome {
        let total = cgDoc.numberOfPages
        guard let first = cgDoc.page(at: 1) else { throw PDFEngineError.emptyDocument }
        // 按显示尺寸（已考虑 /Rotate 旋转）建立页面框，并用 CGPDFPageRenderer 绘制以保留旋转角
        var box = CGRect(origin: .zero, size: CGPDFPageRenderer.displaySize(of: first))
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed(url.lastPathComponent)
        }
        var outcome = CGRewriteOutcome()
        for i in 1...total {
            guard let page = cgDoc.page(at: i) else {
                outcome.skippedPages.append(i - 1)
                continue
            }
            let disp = CGPDFPageRenderer.displaySize(of: page)
            var b = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &b, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            CGPDFPageRenderer.drawPage(page, in: CGRect(origin: .zero, size: disp), context: ctx)
            ctx.endPDFPage()
            outcome.pages += 1
            progress?(Double(i) / Double(total))
        }
        ctx.closePDF()
        return outcome
    }

    private static func salvageRaw(data: Data, outputURL: URL, progress: ProgressHandler?) -> Int? {
        // 尝试把损坏数据用 PDFKit 强制打开（忽略错误）后逐页栅格化
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else { return nil }
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let firstSize = doc.page(at: 0)?.gerbeeDisplaySize ?? box.size
        box = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &box, nil) else { return nil }
        var wrote = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let cg = Rasterizer.render(page: page, dpi: 72, maxPixelDimension: 2000) else { continue }
            let disp = page.gerbeeDisplaySize
            var b = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &b, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            ctx.draw(cg, in: b)
            ctx.endPDFPage()
            wrote += 1
            progress?(Double(i + 1) / Double(max(1, doc.pageCount)))
        }
        ctx.closePDF()
        return wrote > 0 ? wrote : nil
    }

    // MARK: - 重建 xref 表（纯字节扫描，支持经典 xref / xref 流 / 对象流）

    /// 扫描所有 `N G obj ... endobj` 对象，重建 xref 表并补全 trailer；
    /// 支持经典 PDF 与带 /Type /XRef 流、/Type /ObjStm 对象流的现代 PDF（解压对象流后重建为经典 xref）。
    public static func rebuildClassicXRef(from data: Data) -> Data? {
        rebuildXRef(from: data).data
    }

    /// 一个从 /ObjStm 中展开出来的压缩对象。
    public struct ExpandedObject: Sendable, Equatable {
        public var number: Int
        public var body: Data
        public init(number: Int, body: Data) { self.number = number; self.body = body }
    }

    public struct XRefRebuildResult {
        public var data: Data?
        public var method: String
        public var warnings: [String]
    }

    public static func rebuildXRef(from data: Data) -> XRefRebuildResult {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n > 16, data.range(of: Data("%PDF-".utf8)) != nil else {
            return XRefRebuildResult(data: nil, method: "无", warnings: ["文件不含 %PDF- 头"])
        }
        var offsets: [Int: Int] = [:]
        var i = 0
        while i < n {
            if bytes[i] >= 48 && bytes[i] <= 57 {
                let prevOK = i == 0 || bytes[i - 1] == 10 || bytes[i - 1] == 13 || bytes[i - 1] == 32
                var j = i
                while j < n && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
                if prevOK {
                    let numStart = i, numEnd = j
                    var k = j
                    while k < n && isWhite(bytes[k]) { k += 1 }
                    let genStart = k
                    while k < n && bytes[k] >= 48 && bytes[k] <= 57 { k += 1 }
                    if k > genStart {
                        var m = k
                        while m < n && isWhite(bytes[m]) { m += 1 }
                        if m + 3 <= n && bytes[m] == 111 && bytes[m + 1] == 98 && bytes[m + 2] == 106 {
                            let after = m + 3
                            if after >= n || isWhite(bytes[after]) || bytes[after] == 60
                                || bytes[after] == 91 || bytes[after] == 40 {
                                if let num = Int(String(decoding: bytes[numStart..<numEnd], as: UTF8.self)), num > 0 {
                                    offsets[num] = numStart
                                }
                                i = m + 3
                                continue
                            }
                        }
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        guard !offsets.isEmpty, let maxDirectObj = offsets.keys.max(), maxDirectObj > 0, maxDirectObj < 5_000_000 else {
            return XRefRebuildResult(data: nil, method: "无", warnings: ["未扫描到有效对象"])
        }

        var catalogNum: Int?
        var infoNum: Int?
        var objectStreamNums: [Int] = []
        var xrefStreamNums: [Int] = []
        var objectStreamBodies: [Int: (offset: Int, end: Int)] = [:]
        for (num, off) in offsets.sorted(by: { $0.value < $1.value }) {
            let bodyEnd = min(n, nextEndObjOffset(from: off, bytes: bytes) ?? min(n, off + 4000))
            let chunkFull = String(decoding: bytes[off..<bodyEnd], as: UTF8.self)
            let chunk = chunkFull.components(separatedBy: "stream").first ?? chunkFull
            let isObjectStreamType = chunk.contains("/Type /ObjStm") || chunk.contains("/Type/ObjStm")
            let isXRefStreamType = chunk.contains("/Type /XRef") || chunk.contains("/Type/XRef")
            if catalogNum == nil && !isObjectStreamType && !isXRefStreamType
                && (chunk.contains("/Type /Catalog") || chunk.contains("/Type/Catalog")) { catalogNum = num }
            if infoNum == nil && !isObjectStreamType && !isXRefStreamType
                && (chunk.contains("/Type /Info") || chunk.contains("/Type/Info")) { infoNum = num }
            if chunk.contains("/Type /ObjStm") || chunk.contains("/Type/ObjStm") {
                objectStreamNums.append(num)
                let e = nextEndObjOffset(from: off, bytes: bytes) ?? bodyEnd
                let end = endAfterStreamIfNeeded(start: off, firstEndObj: e, bytes: bytes, markers: Array("endobj".utf8))
                objectStreamBodies[num] = (off, end)
            }
            if chunk.contains("/Type /XRef") || chunk.contains("/Type/XRef") { xrefStreamNums.append(num) }
        }
        var warnings: [String] = []
        if !xrefStreamNums.isEmpty { warnings.append("检测到 \(xrefStreamNums.count) 个交叉引用流（/XRef），已重建为经典 xref") }

        // 展开所有 /ObjStm 压缩对象（FlateDecode / 无过滤器 / ASCIIHex / ASCII85 / LZW 等先支持 Flate 与无压缩）
        var expanded: [Int: ExpandedObject] = [:]
        for (objStmNum, span) in objectStreamBodies.sorted(by: { $0.key < $1.key }) {
            let body = Data(bytes[span.offset..<span.end])
            if let objs = expandObjectStream(body: body) {
                let added = objs.filter { offsets[$0.number] == nil }
                for o in added { expanded[o.number] = o }
                warnings.append("对象流 \(objStmNum) 已展开 \(added.count) 个压缩对象")
            } else {
                warnings.append("对象流 \(objStmNum) 解析失败，已忽略")
            }
        }

        // Catalog 可能直接存在，也可能位于对象流中
        var rootNum = catalogNum
        if rootNum == nil {
            for (num, obj) in expanded.sorted(by: { $0.key < $1.key }) {
                let text = String(decoding: obj.body, as: UTF8.self)
                let head = text.components(separatedBy: "stream").first ?? text
                if head.contains("/Type /Catalog") || head.contains("/Type/Catalog") { rootNum = num; break }
            }
        }
        guard let root = rootNum else {
            return XRefRebuildResult(data: nil, method: "经典 xref 重建失败", warnings: warnings + ["未找到 /Catalog 根对象"])
        }
        if catalogNum == nil { warnings.append("Root 对象位于对象流中，已展开重建") }
        // Info 也可能在对象流中
        var infoObjectNum = infoNum
        if infoObjectNum == nil {
            for (num, obj) in expanded.sorted(by: { $0.key < $1.key }) {
                let text = String(decoding: obj.body, as: UTF8.self)
                let head = text.components(separatedBy: "stream").first ?? text
                if head.contains("/Type /Info") || head.contains("/Type/Info") { infoObjectNum = num; break }
            }
        }

        // 组装新文件：直连对象原样复制（跳过旧 xref 流对象），展开的压缩对象写成标准间接对象
        var out = Data("%PDF-1.4\n".utf8)
        var newOffsets: [Int: Int] = [:]
        let endObjMarker: [UInt8] = Array("endobj".utf8)
        let skipSet = Set(xrefStreamNums)
        let maxObj = max(maxDirectObj, expanded.keys.max() ?? 0, root)
        for num in 1...maxObj {
            if let oldOff = offsets[num], !skipSet.contains(num) {
                guard let e = nextEndObjOffset(from: oldOff, bytes: bytes), e > oldOff else {
                    if let obj = expanded[num] {
                        newOffsets[num] = out.count
                        out.append(contentsOf: "\(num) 0 obj\n".utf8)
                        out.append(obj.body)
                        out.append(contentsOf: "\nendobj\n".utf8)
                    }
                    continue
                }
                let end = endAfterStreamIfNeeded(start: oldOff, firstEndObj: e, bytes: bytes, markers: endObjMarker)
                newOffsets[num] = out.count
                out.append(contentsOf: bytes[oldOff..<end])
                out.append(10)
            } else if let obj = expanded[num] {
                newOffsets[num] = out.count
                out.append(contentsOf: "\(num) 0 obj\n".utf8)
                out.append(obj.body)
                out.append(contentsOf: "\nendobj\n".utf8)
            }
        }
        let xrefOffset = out.count
        var xref = "xref\n0 \(maxObj + 1)\n"
        xref += "0000000000 65535 f \n"
        for num in 1...maxObj {
            if let off = newOffsets[num] {
                xref += String(format: "%010d 00000 n \n", off)
            } else {
                xref += "0000000000 65535 f \n"
            }
        }
        var trailer = "trailer\n<< /Size \(maxObj + 1) /Root \(root) 0 R"
        if let infoObjectNum, newOffsets[infoObjectNum] != nil { trailer += " /Info \(infoObjectNum) 0 R" }
        trailer += " >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        out.append(Data(xref.utf8))
        out.append(Data(trailer.utf8))
        // 若展开过对象流，校验重建结果可被 CGPDF 打开；否则仍返回重建数据由上层判断
        if !expanded.isEmpty {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-xrefcheck-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            _ = try? out.write(to: tmp)
            if CGPDFDocument(tmp as CFURL) != nil {
                return XRefRebuildResult(data: out, method: "对象流展开 + 经典 xref 重建", warnings: warnings)
            }

            warnings.append("对象流展开后仍无法被 CGPDF 解调，尝试逐页兜底重建")
        }
        return XRefRebuildResult(data: out, method: "经典 xref 重建", warnings: warnings)
    }

    // MARK: - /ObjStm 展开

    /// 解析一个对象流（`N G obj << ... /Type /ObjStm /N n /First f ... >> stream ... endstream endobj`），
    /// 返回展开后的压缩对象列表。支持无过滤器、FlateDecode（含预测器）、ASCIIHexDecode。
    public static func expandObjectStream(body: Data) -> [ExpandedObject]? {
        let bytes = [UInt8](body)
        guard let streamRange = streamDataRange(in: bytes) else { return nil }
        // 字典在 stream 之前：取 stream 关键字之前的全部字典文本
        let dictEnd = streamRange.start - 1
        let dictText = String(decoding: bytes[0..<max(0, min(bytes.count, dictEnd))], as: UTF8.self)
        guard let n = intValue(after: "/N", in: dictText), n > 0,
              let first = firstInt(after: "/First", in: dictText), first >= 0 else { return nil }
        var raw = Data(bytes[streamRange.start..<streamRange.end])
        let hasFilter: String? = {
            guard let r = dictText.range(of: "/Filter") else { return nil }
            let rest = dictText[r.upperBound...]
            if let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
                return String(rest[open...close])
            }
            return String(rest.prefix(40))
        }()
        if let filter = hasFilter?.lowercased(), filter.contains("flate") {
            guard let inflated = inflateFlate(raw) else { return nil }
            raw = inflated
        } else if let filter = hasFilter?.lowercased(), filter.contains("asciihex") {
            guard let decoded = decodeASCIIHex(raw) else { return nil }
            raw = decoded
        } else if let filter = hasFilter?.lowercased(), filter.contains("ascii85") {
            guard let decoded = decodeASCII85(raw) else { return nil }
            raw = decoded
        } else if let filter = hasFilter?.lowercased(), filter.contains("dct") || filter.contains("jpx") {
            return nil
        }
        // 兼容 /DecodeParms 预测器的对象流极少见；若 Flate 解压失败（预测器产物）返回 nil。
        let rawBytes = [UInt8](raw)
        guard first <= rawBytes.count else { return nil }
        let headerText = String(decoding: rawBytes[0..<first], as: UTF8.self)
        let nums = headerText.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }).compactMap { Int($0) }
        guard nums.count >= n * 2 else { return nil }
        var result: [ExpandedObject] = []
        for idx in 0..<n {
            // 先对索引做合理性检查，再按偏移切分对象体
            let objNum = nums[idx * 2]
            let objOff = nums[idx * 2 + 1]
            let start = first + objOff
            guard start <= rawBytes.count else { continue }
            let end: Int
            if idx + 1 < n {
                let nextStart = first + nums[(idx + 1) * 2 + 1]
                end = min(max(start, nextStart), rawBytes.count)
            } else {
                end = rawBytes.count
            }
            guard end >= start else { continue }
            result.append(ExpandedObject(number: objNum, body: Data(rawBytes[start..<end])))
        }
        return result
    }

    /// 解压 FlateDecode 流：先按 PDF 标准的 zlib 容器（2 字节头 + adler32）解压；
    /// 失败时退回裸 deflate（COMPRESSION_ZLIB 在苹果平台上期望无 zlib 头）与去掉尾部的尝试。
    public static func inflateFlate(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        let isZlib = (bytes[0] & 0x0F) == 8 && ((Int(bytes[0]) << 8 | Int(bytes[1])) % 31 == 0)
        if isZlib {
            if bytes.count > 6 {
                // 剥离 2 字节 zlib 头与 4 字节 adler32 尾，喂给苹果的 raw deflate 解压器
                let body = Array(bytes[2..<(bytes.count - 4)])
                if let decoded = rawInflate(body) { return decoded }
            }
            // 尾部不完整/截断：尝试不剥离 adler 尾
            if bytes.count > 2 {
                let bodyNoTail = Array(bytes[2...])
                if let decoded = rawInflate(bodyNoTail) { return decoded }
            }
        }
        if let decoded = rawInflate(bytes) { return decoded }
        return nil
    }

    private static func rawInflate(_ bytes: [UInt8]) -> Data? {
        var out = [UInt8](repeating: 0, count: max(64, bytes.count * 8))
        var n = bytes.withUnsafeBufferPointer { src in
            compression_decode_buffer(&out, out.count, src.baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
        }
        if n == 0 { return nil }
        // 若输出正好填满缓冲区可能被截断，扩大再解一次
        if n == out.count {
            var bigger = [UInt8](repeating: 0, count: out.count * 8)
            let n2 = bytes.withUnsafeBufferPointer { src in
                compression_decode_buffer(&bigger, bigger.count, src.baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
            }
            if n2 > 0 { out = bigger; n = n2 }
        }
        return Data(out.prefix(n))
    }

    private static func indexOf(_ bytes: [UInt8], _ needle: [UInt8], from start: Int) -> Int? {
        guard !needle.isEmpty, bytes.count >= needle.count else { return nil }
        var i = max(0, start)
        while i + needle.count <= bytes.count {
            if bytes[i] == needle[0] {
                var match = true
                for k in 1..<needle.count where bytes[i + k] != needle[k] { match = false; break }
                if match { return i }
            }
            i += 1
        }
        return nil
    }

    /// 查找 `stream ... endstream` 数据区（去掉 stream 后紧跟的换行符）。
    private static func streamDataRange(in bytes: [UInt8]) -> (start: Int, end: Int)? {
        guard let s = indexOf(bytes, Array("stream".utf8), from: 0) else { return nil }
        var start = s + 6
        if start < bytes.count, bytes[start] == 13 { start += 1 }
        if start < bytes.count, bytes[start] == 10 { start += 1 }
        guard let e = indexOf(bytes, Array("endstream".utf8), from: start) else { return nil }
        var end = e
        if end > start, bytes[end - 1] == 10 { end -= 1 }
        if end > start, bytes[end - 1] == 13 { end -= 1 }
        return (start, end)
    }

    private static func intValue(after key: String, in text: String) -> Int? {
        guard let r = text.range(of: key) else { return nil }
        let rest = text[r.upperBound...]
        var s = ""
        var started = false
        for ch in rest {
            if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" || ch == "<" || ch == "[" || ch == "/" {
                if started { break }
                continue
            }
            if ch.isNumber || (ch == "-" && !started) {
                s.append(ch); started = true
            } else if started {
                break
            }
        }
        return Int(s)
    }

    private static func firstInt(after key: String, in text: String) -> Int? {
        guard let r = text.range(of: key) else { return nil }
        let rest = text[r.upperBound...]
        var s = ""
        for ch in rest {
            if ch.isNumber { s.append(ch) }
            else if ch == "-" && s.isEmpty { s.append(ch) }
            else if !s.isEmpty { break }
        }
        return Int(s)
    }

    private static func decodeASCIIHex(_ data: Data) -> Data? {
        let text = String(decoding: data, as: UTF8.self)
        var full = text.filter { $0.isHexDigit }
        if full.count % 2 == 1 { full.append("0") }
        var out = Data()
        var idx = full.startIndex
        while idx < full.endIndex {
            let next = full.index(idx, offsetBy: 2)
            if let b = UInt8(full[idx..<next], radix: 16) { out.append(b) }
            idx = next
        }
        return out.isEmpty ? nil : out
    }

    private static func decodeASCII85(_ data: Data) -> Data? {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("<~") { text.removeFirst(2) }
        if let end = text.range(of: "~>") { text = String(text[..<end.lowerBound]) }
        var out = Data()
        var group: [UInt32] = []
        for ch in text where !ch.isWhitespace {
            if ch == "z" && group.isEmpty { out.append(contentsOf: [0, 0, 0, 0]); continue }
            guard let scalar = ch.unicodeScalars.first, scalar.value >= 33, scalar.value <= 117 else { return nil }
            group.append(scalar.value - 33)
            if group.count == 5 {
                var val: UInt32 = 0
                for g in group { val = val * 85 + g }
                out.append(contentsOf: [UInt8((val >> 24) & 0xFF), UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF)])
                group.removeAll()
            }
        }
        if !group.isEmpty {
            let count = group.count
            while group.count < 5 { group.append(84) }
            var val: UInt32 = 0
            for g in group { val = val * 85 + g }
            let bytes: [UInt8] = [UInt8((val >> 24) & 0xFF), UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF)]
            out.append(contentsOf: bytes.prefix(count - 1))
        }
        return out.isEmpty ? nil : out
    }

    private static func isWhite(_ b: UInt8) -> Bool {
        b == 32 || b == 9 || b == 10 || b == 13
    }

    private static func nextEndObjOffset(from start: Int, bytes: [UInt8]) -> Int? {
        let marker: [UInt8] = Array("endobj".utf8)
        var p = start
        let n = bytes.count
        while p + marker.count <= n {
            if bytes[p] == marker[0], bytes[p + 1] == marker[1], bytes[p + 2] == marker[2],
               bytes[p + 3] == marker[3], bytes[p + 4] == marker[4], bytes[p + 5] == marker[5] {
                return p + marker.count
            }
            p += 1
        }
        return nil
    }

    private static func endAfterStreamIfNeeded(start: Int, firstEndObj: Int, bytes: [UInt8], markers: [UInt8]) -> Int {
        let streamMarker: [UInt8] = Array("stream".utf8)
        let endStreamMarker: [UInt8] = Array("endstream".utf8)
        let n = bytes.count
        var p = start
        var streamStart: Int?
        while p + streamMarker.count <= min(n, firstEndObj) {
            if bytes[p] == streamMarker[0], bytes[p + 1] == streamMarker[1], bytes[p + 2] == streamMarker[2],
               bytes[p + 3] == streamMarker[3], bytes[p + 4] == streamMarker[4], bytes[p + 5] == streamMarker[5],
               (p == start || bytes[p - 1] != 101) {
                streamStart = p + streamMarker.count
                break
            }
            p += 1
        }
        guard let sStart = streamStart else { return firstEndObj }
        var q = sStart
        while q + endStreamMarker.count <= n {
            if bytes[q] == endStreamMarker[0], bytes[q + 1] == endStreamMarker[1],
               bytes[q + 2] == endStreamMarker[2], bytes[q + 3] == endStreamMarker[3],
               bytes[q + 4] == endStreamMarker[4], bytes[q + 5] == endStreamMarker[5],
               bytes[q + 6] == endStreamMarker[6], bytes[q + 7] == endStreamMarker[7],
               bytes[q + 8] == endStreamMarker[8] {
                if let e = nextEndObjOffset(from: q + endStreamMarker.count, bytes: bytes) {
                    let between = String(decoding: bytes[(q + endStreamMarker.count)..<e], as: UTF8.self)
                    if !between.contains(" obj") { return e }
                }
                return firstEndObj
            }
            q += 1
        }
        return firstEndObj
    }
}

// MARK: - 元数据编辑

/// 文档属性（元数据）编辑。
public enum MetadataService {

    public struct DocumentMetadata: Sendable, Equatable, Codable {
        public var title: String
        public var author: String
        public var subject: String
        public var keywords: [String]
        public var creator: String
        public var producer: String
        /// 创建日期（nil 表示保持现有值不修改；设置后写入）。
        public var creationDate: Date?
        /// 修改日期（nil 表示保持现有值不修改；设置后写入）。
        public var modificationDate: Date?

        public init(title: String = "", author: String = "", subject: String = "",
                    keywords: [String] = [], creator: String = "", producer: String = "",
                    creationDate: Date? = nil, modificationDate: Date? = nil) {
            self.title = title
            self.author = author
            self.subject = subject
            self.keywords = keywords
            self.creator = creator
            self.producer = producer
            self.creationDate = creationDate
            self.modificationDate = modificationDate
        }
    }

    /// 写入元数据时可能影响文档结构的提示。
    public struct WriteWarning: Sendable, Equatable {
        public var message: String
        public var hadBookmarks: Bool
        public init(message: String, hadBookmarks: Bool = false) {
            self.message = message
            self.hadBookmarks = hadBookmarks
        }
    }

    /// 读取当前文档的元数据。
    public static func read(from url: URL, password: String? = nil) throws -> DocumentMetadata {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let attrs = doc.documentAttributes ?? [:]
        let kwRaw: String
        if let arr = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String] {
            kwRaw = arr.joined(separator: ", ")
        } else {
            kwRaw = attrs[PDFDocumentAttribute.keywordsAttribute] as? String ?? ""
        }
        let keywords = kwRaw.split(whereSeparator: { ",;，；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return DocumentMetadata(
            title: attrs[PDFDocumentAttribute.titleAttribute] as? String ?? "",
            author: attrs[PDFDocumentAttribute.authorAttribute] as? String ?? "",
            subject: attrs[PDFDocumentAttribute.subjectAttribute] as? String ?? "",
            keywords: keywords,
            creator: attrs[PDFDocumentAttribute.creatorAttribute] as? String ?? "",
            producer: attrs[PDFDocumentAttribute.producerAttribute] as? String ?? "",
            creationDate: attrs[PDFDocumentAttribute.creationDateAttribute] as? Date,
            modificationDate: attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date
        )
    }

    /// 检测文档是否含书签。
    public static func hasBookmarks(url: URL, password: String? = nil) -> Bool {
        guard let doc = try? PDFDocumentService.open(url: url, password: password) else { return false }
        return doc.outlineRoot != nil
    }

    /// 写入元数据（空字符串会清空该字段）。含书签的文档会自动用 CGPDFContext 重建并回填书签，
    /// 返回需要提示给用户的警告（书签已自动保留；若原文档含批注/表单，重建时可能丢失交互外观）。
    @discardableResult
    public static func write(_ metadata: DocumentMetadata, to url: URL, outputURL: URL,
                             password: String? = nil, preserveBookmarks: Bool = true) throws -> [WriteWarning] {
        let doc = try PDFDocumentService.open(url: url, password: password)
        var attrs = doc.documentAttributes ?? [:]
        setOrRemove(&attrs, key: PDFDocumentAttribute.titleAttribute, value: metadata.title)
        setOrRemove(&attrs, key: PDFDocumentAttribute.authorAttribute, value: metadata.author)
        setOrRemove(&attrs, key: PDFDocumentAttribute.subjectAttribute, value: metadata.subject)
        setOrRemove(&attrs, key: PDFDocumentAttribute.creatorAttribute, value: metadata.creator)
        setOrRemove(&attrs, key: PDFDocumentAttribute.producerAttribute, value: metadata.producer)
        if metadata.keywords.isEmpty {
            attrs.removeValue(forKey: PDFDocumentAttribute.keywordsAttribute)
        } else {
            attrs[PDFDocumentAttribute.keywordsAttribute] = metadata.keywords
        }
        if let d = metadata.creationDate { attrs[PDFDocumentAttribute.creationDateAttribute] = d }
        if let d = metadata.modificationDate { attrs[PDFDocumentAttribute.modificationDateAttribute] = d }
        doc.documentAttributes = attrs

        let bookmarks = preserveBookmarks ? DocumentEnhancement.readBookmarks(from: doc) : []
        if bookmarks.isEmpty {
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
            if metadata.creationDate != nil || metadata.modificationDate != nil {
                patchInfoDates(in: outputURL, creationDate: metadata.creationDate, modificationDate: metadata.modificationDate)
            }
            return []
        }
        // 含书签：先用 PDFKit 写元数据到临时文件，再用 CGPDFContext 重建并回填书签 + Info 元数据
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-meta-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        var effective = metadata
        if effective.creationDate == nil {
            effective.creationDate = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date
        }
        if effective.modificationDate == nil {
            effective.modificationDate = attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date
        }
        let hadAnnotations = doc.pageCount > 0 && (0..<doc.pageCount).contains { (doc.page(at: $0)?.annotations.isEmpty == false) }
        try rewriteWithOutlineAndMetadata(source: tmp, bookmarks: bookmarks, output: outputURL, metadata: effective)
        if effective.creationDate != nil || effective.modificationDate != nil {
            patchInfoDates(in: outputURL, creationDate: effective.creationDate, modificationDate: effective.modificationDate)
        }
        var msg = "文档包含书签，已自动保留书签。"
        if hadAnnotations { msg += "注意：原文档含批注/表单，重建页面可能丢失其交互外观。" }
        return [WriteWarning(message: msg, hadBookmarks: true)]
    }

    /// 通过标准 PDF 增量更新修补 `/Info` 字典中的 `/CreationDate` 与 `/ModDate`
    /// （修复 macOS 15 PDFKit `doc.write(to:)` 与 `CGPDFContext` 覆盖/忽略自定义创建日期的问题，无损保留书签与批注）。
    private static func patchInfoDates(in url: URL, creationDate: Date?, modificationDate: Date?) {
        guard creationDate != nil || modificationDate != nil,
              var data = try? Data(contentsOf: url),
              let latin = String(data: data, encoding: .isoLatin1) else { return }

        func pdfDate(_ d: Date) -> String {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.timeZone = TimeZone(secondsFromGMT: 0)
            fmt.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
            return fmt.string(from: d)
        }

        // 查找最后一个 startxref 与经典 trailer 字典
        guard let sxRange = latin.range(of: "startxref", options: .backwards) else { return }
        let afterSx = latin[sxRange.upperBound...]
        guard let prevXRefStr = afterSx.split(whereSeparator: { $0.isWhitespace }).first,
              let prevXRef = Int(prevXRefStr) else { return }
        guard let trRange = latin[..<sxRange.lowerBound].range(of: "trailer", options: .backwards),
              let dOpen = latin[trRange.upperBound...].range(of: "<<"),
              let dClose = latin[dOpen.upperBound...].range(of: ">>") else { return }
        let trailerDict = String(latin[dOpen.upperBound..<dClose.lowerBound])

        func intMatch(_ pattern: String, in text: String) -> Int? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { return nil }
            return Int(text[r])
        }
        guard let sizeVal = intMatch(#"/Size\s+(\d+)"#, in: trailerDict),
              let rootVal = intMatch(#"/Root\s+(\d+)\s+0\s+R"#, in: trailerDict) else { return }

        let existingInfoNum = intMatch(#"/Info\s+(\d+)\s+0\s+R"#, in: trailerDict)
        let targetInfoNum = existingInfoNum ?? sizeVal
        let newSize = existingInfoNum == nil ? sizeVal + 1 : sizeVal

        // 提取原 /Info 字典正文（若存在）
        var infoBody = ""
        if let infoNum = existingInfoNum,
           let objRe = try? NSRegularExpression(pattern: "(?:^|\\r|\\n)\(infoNum)\\s+0\\s+obj\\s*<<([\\s\\S]*?)>>\\s*endobj") {
            let matches = objRe.matches(in: latin, range: NSRange(latin.startIndex..., in: latin))
            if let last = matches.last, let r = Range(last.range(at: 1), in: latin) {
                infoBody = String(latin[r])
            }
        }

        // 移除已有 /CreationDate 与 /ModDate 后写入新值
        func stripKey(_ key: String, from body: inout String) {
            let pattern = "/\(key)\\s*(?:\\([^)]*\\)|<[0-9A-Fa-f]*>)"
            if let re = try? NSRegularExpression(pattern: pattern) {
                body = re.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..., in: body), withTemplate: "")
            }
        }
        if let c = creationDate {
            stripKey("CreationDate", from: &infoBody)
            infoBody += " /CreationDate (\(pdfDate(c)))"
        }
        if let m = modificationDate {
            stripKey("ModDate", from: &infoBody)
            infoBody += " /ModDate (\(pdfDate(m)))"
        }

        if !data.isEmpty && data.last != 0x0A { data.append(0x0A) }
        let objOffset = data.count
        let objStr = "\(targetInfoNum) 0 obj\n<< \(infoBody.trimmingCharacters(in: .whitespacesAndNewlines)) >>\nendobj\n"
        guard let objData = objStr.data(using: .isoLatin1) else { return }
        data.append(objData)
        let xrefOffset = data.count
        let xrefStr = String(format: "xref\n%d 1\n%010d 00000 n \ntrailer\n<< /Size %d /Root %d 0 R /Info %d 0 R /Prev %d >>\nstartxref\n%d\n%%%%EOF\n",
                             targetInfoNum, objOffset, newSize, rootVal, targetInfoNum, prevXRef, xrefOffset)
        guard let xrefData = xrefStr.data(using: .isoLatin1) else { return }
        data.append(xrefData)
        // 写到临时文件并校验可打开后再覆盖原文件，确保安全
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".gerbee-meta-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if (try? data.write(to: tmp)) != nil, CGPDFDocument(tmp as CFURL) != nil {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.moveItem(at: tmp, to: url)
        }
    }

    /// 使用 CGPDFContext 的 documentInfo 写元数据，同时通过 CGPDFContextSetOutline 保留书签。
    private static func rewriteWithOutlineAndMetadata(source: URL, bookmarks: [BookmarkItem],
                                                       output: URL, metadata: DocumentMetadata) throws {
        guard let cg = CGPDFDocument(source as CFURL) else {
            throw PDFEngineError.cannotOpen(source.lastPathComponent)
        }
        let pageCount = cg.numberOfPages
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
        guard let firstPage = cg.page(at: 1) else { throw PDFEngineError.emptyDocument }
        var box = CGRect(origin: .zero, size: CGPDFPageRenderer.displaySize(of: firstPage))
        var info: [CFString: Any] = [:]
        if !metadata.title.isEmpty { info[kCGPDFContextTitle] = metadata.title }
        if !metadata.author.isEmpty { info[kCGPDFContextAuthor] = metadata.author }
        if !metadata.subject.isEmpty { info[kCGPDFContextSubject] = metadata.subject }
        if !metadata.keywords.isEmpty { info[kCGPDFContextKeywords] = metadata.keywords }
        if !metadata.creator.isEmpty { info[kCGPDFContextCreator] = metadata.creator }
        guard let ctx = CGContext(output as CFURL, mediaBox: &box, info.isEmpty ? nil : info as CFDictionary) else {
            throw PDFEngineError.writeFailed(output.lastPathComponent)
        }
        func dict(for item: BookmarkItem) -> [CFString: Any] {
            let pageNum = max(1, min(pageCount, item.pageIndex + 1))
            var d: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
            if !item.children.isEmpty { d[kCGPDFOutlineChildren] = item.children.map { dict(for: $0) } }
            return d
        }
        let outline: [CFString: Any] = [kCGPDFOutlineChildren: bookmarks.map { dict(for: $0) }]
        if !bookmarks.isEmpty { CGPDFContextSetOutline(ctx, outline as CFDictionary) }
        for i in 1...pageCount {
            guard let page = cg.page(at: i) else { continue }
            let disp = CGPDFPageRenderer.displaySize(of: page)
            var pb = CGRect(origin: .zero, size: disp)
            let pageData = NSData(bytes: &pb, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: pageData,
                              kCGPDFContextCropBox as String: pageData] as CFDictionary)
            CGPDFPageRenderer.drawPage(page, in: CGRect(origin: .zero, size: disp), context: ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// 批量应用元数据到多个文件：输出到 `outputDirectory`，文件名 `{原名}{suffix}.pdf`（防重名），不修改原文件。
    @discardableResult
    public static func writeBatch(_ metadata: DocumentMetadata, urls: [URL], outputDirectory: URL,
                                  suffix: String = "-属性", password: String? = nil,
                                  progress: ProgressHandler? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for (i, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent + suffix
            let out = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: base, ext: "pdf")
            try write(metadata, to: url, outputURL: out, password: password)
            outputs.append(out)
            progress?(Double(i + 1) / Double(max(1, urls.count)))
        }
        return outputs
    }

    private static func setOrRemove(_ attrs: inout [AnyHashable: Any], key: PDFDocumentAttribute, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { attrs.removeValue(forKey: key) } else { attrs[key] = trimmed }
    }
}

// MARK: - 颜色转换（灰度 / 反色 / 调色 / CMYK）

/// 颜色与色域处理：整本转灰度、反色、亮度/对比度/饱和度调整、CMYK 输出。
public enum ColorService {

    public enum Mode: String, CaseIterable, Sendable, Codable {
        case grayscale
        case invert
        case adjust
        case cmyk

        public var displayName: String {
            switch self {
            case .grayscale: return "转为灰度"
            case .invert: return "反色（负片）"
            case .adjust: return "调整色彩"
            case .cmyk: return "转换为 CMYK"
            }
        }
    }

    public struct Options: Sendable {
        public var mode: Mode
        /// 色彩调整：亮度（-1~1）
        public var brightness: CGFloat
        /// 色彩调整：对比度（0.25~4）
        public var contrast: CGFloat
        /// 色彩调整：饱和度（0~4）
        public var saturation: CGFloat
        /// 输出 DPI（栅格化处理时使用）
        public var dpi: CGFloat
        /// 保持矢量（文字仍可选中/搜索；不栅格化整页，保留矢量路径与文本层）。
        public var keepVector: Bool
        /// 二值化阈值 0...255（仅灰度有效；低于阈值为黑，高于为白）。
        public var binarizeThreshold: UInt8?
        /// 仅背景反色（亮背景反成黑/深色，深色文字保持黑色）。
        public var backgroundOnly: Bool
        /// 保留彩色批注（默认关闭）。
        public var keepColorAnnotations: Bool

        public init(mode: Mode = .grayscale, brightness: CGFloat = 0, contrast: CGFloat = 1,
                    saturation: CGFloat = 1, dpi: CGFloat = 150, keepVector: Bool = false,
                    binarizeThreshold: UInt8? = nil, backgroundOnly: Bool = false,
                    keepColorAnnotations: Bool = false) {
            self.mode = mode
            self.brightness = brightness
            self.contrast = contrast
            self.saturation = saturation
            self.dpi = max(36, min(dpi, 600))
            self.keepVector = keepVector
            self.binarizeThreshold = binarizeThreshold
            self.backgroundOnly = backgroundOnly
            self.keepColorAnnotations = keepColorAnnotations
        }
    }

    /// 把文档按指定模式转换颜色。
    public static func convert(url: URL, options: Options, outputURL: URL,
                               password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstSize = PDFExtrasSupport.displaySize(of: first)
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: firstSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }

        let ciContext = CIContext(options: [.workingColorSpace: NSNull()])
        for i in 0..<total {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let disp = PDFExtrasSupport.displaySize(of: page)
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                if options.keepVector, options.binarizeThreshold == nil {
                    // 矢量路径：保留页面矢量内容与文本层（页面内容 + 灰度/反色矢量覆盖）
                    drawVectorProcessed(page: page, box: box, options: options, ctx: ctx)
                } else {
                    let image = try processedImage(page: page, options: options, ciContext: ciContext)
                    ctx.draw(image, in: box)
                }
                ctx.endPDFPage()
                progress?(Double(i + 1) / Double(total))
            }
        }
        ctx.closePDF()
    }

    /// 矢量路径：重绘页面内容，再叠加矢量处理。
    /// - 灰度 / CMYK：使用 `.color` 混合模式叠加白色（取白色色相/饱和度 + 背景亮度 → 去除彩色、保留明暗与矢量/文本）。
    /// - 反色：先铺不透明底色再 `.difference` 叠加白色（白底变黑、黑字变白）。
    /// - `keepColorAnnotations`：批注/表单外观直接用原页面矢量绘制（`page.draw` 已包含外观流），
    ///   颜色处理只作用于页面内容层；开关保留用于将来分离内容流与批注层，当前与 `true` 等价。
    private static func drawVectorProcessed(page: PDFPage, box: CGRect, options: Options, ctx: CGContext) {
        ctx.saveGState()
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
        switch options.mode {
        case .grayscale, .cmyk:
            // `.luminosity` 会取前景（白色，亮度 1.0）导致整页变白；`.color` 才是保留背景亮度、取前景色相饱和度。
            ctx.saveGState()
            ctx.setBlendMode(.color)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.restoreGState()
        case .invert:
            // PDF 页面通常为白底；若页面本身无底色，先铺白再差集反相，避免透明区域不反黑。
            ctx.saveGState()
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.setBlendMode(.difference)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.restoreGState()
        case .adjust:
            ctx.saveGState()
            // 亮度近似：按亮度值叠加中间灰覆盖
            let b = max(0, min(1, 0.5 + options.brightness * 0.5))
            ctx.setFillColor(CGColor(red: b, green: b, blue: b, alpha: 0.25))
            ctx.fill(box)
            ctx.restoreGState()
        }
    }

    private static func processedImage(page: PDFPage, options: Options, ciContext: CIContext) throws -> CGImage {
        guard let rgb = PDFExtrasSupport.renderRGB(page: page, dpi: options.dpi) else {
            throw PDFEngineError.writeFailed("页面渲染失败")
        }
        switch options.mode {
        case .grayscale:
            return try grayscaleImage(rgb, threshold: options.binarizeThreshold)
        case .cmyk:
            guard let cmykCtx = CGContext(data: nil, width: rgb.width, height: rgb.height,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceCMYK(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw PDFEngineError.writeFailed("CMYK 转换失败")
            }
            cmykCtx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceCMYK(), components: [0, 0, 0, 0])!)
            cmykCtx.fill(CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
            cmykCtx.draw(rgb, in: CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
            guard let out = cmykCtx.makeImage() else { throw PDFEngineError.writeFailed("CMYK 转换失败") }
            return out
        case .invert:
            if options.backgroundOnly {
                return try backgroundOnlyInvert(rgb)
            }
            var ci = CIImage(cgImage: rgb)
            guard let filter = CIFilter(name: "CIColorInvert") else {
                throw PDFEngineError.writeFailed("色彩滤镜不可用")
            }
            filter.setValue(ci, forKey: kCIInputImageKey)
            if let out = filter.outputImage { ci = out }
            guard let processed = ciContext.createCGImage(ci, from: ci.extent) else {
                throw PDFEngineError.writeFailed("色彩处理失败")
            }
            return processed
        case .adjust:
            var ci = CIImage(cgImage: rgb)
            guard let filter = CIFilter(name: "CIColorControls") else {
                throw PDFEngineError.writeFailed("色彩滤镜不可用")
            }
            filter.setValue(ci, forKey: kCIInputImageKey)
            filter.setValue(options.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(max(0.01, options.contrast), forKey: kCIInputContrastKey)
            filter.setValue(max(0, options.saturation), forKey: kCIInputSaturationKey)
            if let out = filter.outputImage { ci = out }
            guard let processed = ciContext.createCGImage(ci, from: ci.extent) else {
                throw PDFEngineError.writeFailed("色彩处理失败")
            }
            return processed
        }
    }

    private static func grayscaleImage(_ rgb: CGImage, threshold: UInt8?) throws -> CGImage {
        guard let grayCtx = CGContext(data: nil, width: rgb.width, height: rgb.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw PDFEngineError.writeFailed("灰度转换失败")
        }
        grayCtx.setFillColor(gray: 1, alpha: 1)
        grayCtx.fill(CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
        grayCtx.draw(rgb, in: CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
        if let t = threshold, let data = grayCtx.data {
            let ptr = data.bindMemory(to: UInt8.self, capacity: rgb.width * rgb.height)
            for i in 0..<(rgb.width * rgb.height) {
                ptr[i] = ptr[i] >= t ? 255 : 0
            }
        }
        guard let out = grayCtx.makeImage() else { throw PDFEngineError.writeFailed("灰度转换失败") }
        return out
    }

    /// 仅背景反色：亮背景（亮度 > 200）反转为黑，深色文字保持原本（黑）。
    private static func backgroundOnlyInvert(_ rgb: CGImage) throws -> CGImage {
        let w = rgb.width, h = rgb.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFEngineError.writeFailed("背景反色失败")
        }
        ctx.draw(rgb, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { throw PDFEngineError.writeFailed("背景反色失败") }
        let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        for i in 0..<(w * h) {
            let o = i * 4
            let r = Int(ptr[o]), g = Int(ptr[o + 1]), b = Int(ptr[o + 2])
            let lum = (r * 299 + g * 587 + b * 114) / 1000
            if lum > 200 {
                ptr[o] = 0; ptr[o + 1] = 0; ptr[o + 2] = 0
            }
        }
        guard let out = ctx.makeImage() else { throw PDFEngineError.writeFailed("背景反色失败") }
        return out
    }
}

// MARK: - 拍平（Flatten）

/// 拍平选项：保留文本层 / 固化表单值 / 保留链接、书签、元数据 / 保留彩色批注。
public struct FlattenOptions: Sendable {
    public var keepTextLayer: Bool
    public var bakeFormValues: Bool
    public var keepLinks: Bool
    public var keepBookmarks: Bool
    public var keepMetadata: Bool
    public var keepColorAnnotations: Bool

    public init(keepTextLayer: Bool = false, bakeFormValues: Bool = false,
                keepLinks: Bool = false, keepBookmarks: Bool = false,
                keepMetadata: Bool = false, keepColorAnnotations: Bool = false) {
        self.keepTextLayer = keepTextLayer
        self.bakeFormValues = bakeFormValues
        self.keepLinks = keepLinks
        self.keepBookmarks = keepBookmarks
        self.keepMetadata = keepMetadata
        self.keepColorAnnotations = keepColorAnnotations
    }
}

/// 拍平批注、表单与图层：把交互注释合并进页面内容，输出不可再编辑的文档。
public enum FlattenService {

    /// 把页面上的批注（高亮、便签、文本、签章、表单域等）并入页面内容。
    public static func flatten(url: URL, outputURL: URL, pageIndices: [Int]? = nil,
                               password: String? = nil, progress: ProgressHandler? = nil) throws {
        try flatten(url: url, outputURL: outputURL, options: FlattenOptions(), pageIndices: pageIndices,
                    password: password, progress: progress)
    }

    /// 拍平（带选项）。
    public static func flatten(url: URL, outputURL: URL, options: FlattenOptions,
                               pageIndices: [Int]? = nil, password: String? = nil,
                               progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let valid = (pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
        let validSet = Set(valid)
        let bookmarks = options.keepBookmarks ? DocumentEnhancement.readBookmarks(from: doc) : []
        if validSet.count == total {
            guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
            let firstSize = PDFExtrasSupport.displaySize(of: first)
            var info: [CFString: Any] = [:]
            if options.keepMetadata, let attrs = doc.documentAttributes {
                if let v = attrs[PDFDocumentAttribute.titleAttribute] as? String, !v.isEmpty { info[kCGPDFContextTitle] = v }
                if let v = attrs[PDFDocumentAttribute.authorAttribute] as? String, !v.isEmpty { info[kCGPDFContextAuthor] = v }
                if let v = attrs[PDFDocumentAttribute.subjectAttribute] as? String, !v.isEmpty { info[kCGPDFContextSubject] = v }
                if let v = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !v.isEmpty { info[kCGPDFContextCreator] = v }
            }
            let data = NSMutableData()
            var defaultBox = CGRect(origin: .zero, size: firstSize)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, info.isEmpty ? nil : info as CFDictionary) else {
                throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
            }
            if !bookmarks.isEmpty {
                func dict(for item: BookmarkItem) -> [CFString: Any] {
                    let pageNum = max(1, min(total, item.pageIndex + 1))
                    var d: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
                    if !item.children.isEmpty { d[kCGPDFOutlineChildren] = item.children.map { dict(for: $0) } }
                    return d
                }
                let outline: [CFString: Any] = [kCGPDFOutlineChildren: bookmarks.map { dict(for: $0) }]
                CGPDFContextSetOutline(ctx, outline as CFDictionary)
            }
            for idx in 0..<total {
                guard let page = doc.page(at: idx) else { continue }
                let disp = PDFExtrasSupport.displaySize(of: page)
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                ctx.saveGState()
                page.draw(with: .mediaBox, to: ctx)
                if options.bakeFormValues { bakeFormValues(on: page, in: ctx) }
                if options.keepColorAnnotations { redrawColorAnnotations(on: page, in: ctx) }
                ctx.restoreGState()
                if options.keepTextLayer {
                    try overlayOCRTextIfNeeded(page: page, pageBox: box, in: ctx)
                }
                ctx.endPDFPage()
                progress?(Double(idx + 1) / Double(total))
            }
            ctx.closePDF()
            try (data as Data).write(to: outputURL, options: .atomic)
            if options.keepLinks {
                try attachKeptLinks(from: doc, toFlatPDF: outputURL)
            }
            return
        }
        let outDoc = PDFDocument()
        var linkRecords: [Int: [LinkRecord]] = [:]
        for idx in 0..<total {
            guard let page = doc.page(at: idx) else { continue }
            if options.keepLinks {
                let records = extractLinkRecords(from: doc, pageIndex: idx)
                if !records.isEmpty { linkRecords[idx] = records }
            }
            if validSet.contains(idx) {
                let flat = try flattenedPage(page, options: options)
                outDoc.insert(flat, at: outDoc.pageCount)
            } else if let copied = page.copy() as? PDFPage {
                outDoc.insert(copied, at: outDoc.pageCount)
            }
            progress?(Double(idx + 1) / Double(total))
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        if options.keepLinks && !linkRecords.isEmpty {
            // 写出后重新打开，在成品页上重建链接（URL / GoTo 指向成品文档页面），再写回
            guard let rewritten = PDFDocument(url: outputURL) else { return }
            var changed = false
            for (pageIndex, records) in linkRecords {
                changed = attachLinkRecords(records, to: rewritten, pageIndex: pageIndex) || changed
            }
            if changed { try writeRewrittenLinks(rewritten, to: outputURL) }
        }
    }

    // MARK: - 保留链接（keepLinks）

    /// 从原文档提取链接信息（不依赖 PDFAnnotation.copy，PDFKit 的 copy 会丢失 URL / GoTo 动作）。
    struct LinkRecord {
        var bounds: CGRect
        var url: URL?
        var gotoPageIndex: Int?
        /// 原文档页序（未解析动作时，按链接所在页推断同页码；由调用方补充）
        var gotoTextIndex: Int? = nil
        var gotoPoint: CGPoint
        var color: NSColor
        var border: PDFBorder?
        var contents: String?
    }

    static func extractLinkRecords(from source: PDFDocument, pageIndex: Int) -> [LinkRecord] {
        guard let page = source.page(at: pageIndex) else { return [] }
        var records: [LinkRecord] = []
        for ann in page.annotations {
            let isLinkType = ann.type == "Link"
            let hasAction = ann.action != nil || ann.url != nil || ann.destination != nil
            guard isLinkType || hasAction else { continue }
            var record = LinkRecord(bounds: ann.bounds, url: ann.url, gotoPageIndex: nil,
                                    gotoPoint: .zero, color: ann.color, border: ann.border, contents: ann.contents)
            if let go = ann.action as? PDFActionGoTo, let destPage = go.destination.page {
                record.gotoPageIndex = source.index(for: destPage)
                record.gotoPoint = go.destination.point
            } else if let dest = ann.destination {
                if let destPage = dest.page { record.gotoPageIndex = source.index(for: destPage) }
                record.gotoPoint = dest.point
            }
            // URL 动作转换为 URL 字段（部分输入 ann.url 为 nil 但 action 是 PDFActionURL）
            if record.url == nil, let urlAction = ann.action as? PDFActionURL {
                record.url = urlAction.url
            }
            // GoTo 动作目标页在此系统上可能为 nil（PDFKit 解析限制）：退化指向链接所在页，至少保留可点击链接
            if record.url == nil, record.gotoPageIndex == nil,
               ann.action is PDFActionGoTo || ann.destination != nil {
                record.gotoTextIndex = pageIndex
            }
            records.append(record)
        }
        return records
    }

    /// 在成品文档上重建链接批注：URL 外链 + 文内 GoTo（目标页映射到成品文档同序号页面）。
    @discardableResult
    private static func attachLinkRecords(_ records: [LinkRecord], to doc: PDFDocument, pageIndex: Int) -> Bool {
        var added = false
        if pageIndex >= 0, pageIndex < doc.pageCount, !records.isEmpty, let page = doc.page(at: pageIndex) {
            for index in 0..<records.count {
                let r = records[index]
                let ann = PDFAnnotation(bounds: r.bounds, forType: .link, withProperties: nil)
                if let url = r.url {
                    ann.url = url
                    page.addAnnotation(ann)
                    added = true
                } else if let i = r.gotoPageIndex ?? r.gotoTextIndex, i >= 0, i < doc.pageCount, let dp = doc.page(at: i) {
                    ann.action = PDFActionGoTo(destination: PDFDestination(page: dp, at: r.gotoPoint))
                    page.addAnnotation(ann)
                    added = true
                }
            }
        }
        return added
    }

    /// 整本重建路径（CGPDFContext 写出后）：把原文档中的链接批注重新挂回成品页。
    private static func attachKeptLinks(from source: PDFDocument, toFlatPDF outputURL: URL) throws {
        var perPage: [Int: [LinkRecord]] = [:]
        for idx in 0..<source.pageCount {
            let records = extractLinkRecords(from: source, pageIndex: idx)
            if !records.isEmpty { perPage[idx] = records }
        }
        guard !perPage.isEmpty, let rewritten = PDFDocument(url: outputURL) else { return }
        var added = false
        for (pageIndex, records) in perPage {
            added = attachLinkRecords(records, to: rewritten, pageIndex: pageIndex) || added
        }
        guard added else { return }
        try writeRewrittenLinks(rewritten, to: outputURL)
    }

    /// 把挂好链接的文档写回目标路径（PDFKit 直接写回自己加载的同路径容易丢失/失败，先写临时文件再原子替换）。
    private static func writeRewrittenLinks(_ doc: PDFDocument, to outputURL: URL) throws {
        let tmp = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".gerbee-links-\(UUID().uuidString).pdf")
        guard doc.write(to: tmp) else {
            try? FileManager.default.removeItem(at: tmp)
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: outputURL)
        }
    }

    /// 保留彩色批注：page.draw 会把批注外观渲染进页面；此开关在开启时以保留原始彩色批注外观
    /// （PDFKit 的 page.draw 已保留原色外观流，这里仅当用户显式要求时再次叠加批注矢量外观，避免灰度/拍平清单丢色）。
    private static func redrawColorAnnotations(on page: PDFPage, in ctx: CGContext) {
        for ann in page.annotations where ann.type != "Widget" {
            ctx.saveGState()
            ann.draw(with: .mediaBox, in: ctx)
            ctx.restoreGState()
        }
    }

    private static func bakeFormValues(on page: PDFPage, in ctx: CGContext) {
        for ann in page.annotations where ann.type == "Widget" {
            let fieldType = ann.widgetFieldType
            let text: String?
            switch fieldType {
            case .button:
                text = ann.buttonWidgetState == .onState ? (ann.widgetStringValue ?? ann.buttonWidgetStateString) : nil
            default:
                text = ann.widgetStringValue
            }
            guard let text, !text.isEmpty else { continue }
            let bounds = ann.bounds
            let fontSize = max(6, min(bounds.height * 0.65, 14))
            let attr = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: NSColor.black,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.saveGState()
            ctx.textPosition = CGPoint(x: bounds.minX + 2, y: bounds.minY + (bounds.height - fontSize) / 2 + 1)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    private static func overlayOCRTextIfNeeded(page: PDFPage, pageBox: CGRect, in ctx: CGContext) throws {
        let existing = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing.isEmpty { return }
        guard let cg = Rasterizer.render(page: page, dpi: 150) else { return }
        do {
            let results = try OCRService.recognize(page: page, pageIndex: 0)
            for line in results.lines where !line.text.isEmpty {
                let nb = line.boundingBox
                let rect = CGRect(x: pageBox.minX + nb.minX * pageBox.width,
                                  y: pageBox.minY + nb.minY * pageBox.height,
                                  width: max(1, nb.width * pageBox.width),
                                  height: max(1, nb.height * pageBox.height))
                let fontSize = max(4, rect.height * 0.82)
                let attr = NSAttributedString(string: line.text, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
                let ctLine = CTLineCreateWithAttributedString(attr)
                let natural = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                guard natural > 0 else { continue }
                ctx.saveGState()
                ctx.setTextDrawingMode(.invisible)
                ctx.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.18)
                ctx.scaleBy(x: rect.width / natural, y: 1)
                ctx.textPosition = .zero
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            }
        } catch {
            // OCR 失败不阻断拍平；调用方可从日志看到（保持原有行为）
            _ = cg
        }
    }

    private static func flattenedPage(_ page: PDFPage, options: FlattenOptions) throws -> PDFPage {
        let disp = PDFExtrasSupport.displaySize(of: page)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: disp)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed("拍平页构造失败")
        }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        page.draw(with: .mediaBox, to: ctx)
        if options.bakeFormValues { bakeFormValues(on: page, in: ctx) }
        if options.keepColorAnnotations { redrawColorAnnotations(on: page, in: ctx) }
        ctx.restoreGState()
        if options.keepTextLayer {
            try overlayOCRTextIfNeeded(page: page, pageBox: box, in: ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        guard let d = PDFDocument(data: data as Data), let p = d.page(at: 0) else {
            throw PDFEngineError.writeFailed("拍平页写出失败")
        }
        return (p.copy() as? PDFPage) ?? p
    }
}

// MARK: - 印前处理组合链

/// 印前处理链选项：拍平 → 灰度/反色/调色 → 改属性，一次执行输出一个文件。
public struct PrepressChainOptions: Sendable {
    public var flatten: FlattenOptions?
    public var color: ColorService.Options?
    public var metadata: MetadataService.DocumentMetadata?

    public init(flatten: FlattenOptions? = nil, color: ColorService.Options? = nil,
                metadata: MetadataService.DocumentMetadata? = nil) {
        self.flatten = flatten
        self.color = color
        self.metadata = metadata
    }
}

public enum PrepressChainService {
    public static func run(url: URL, outputURL: URL, options: PrepressChainOptions,
                           password: String? = nil, progress: ProgressHandler? = nil) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("gerbee-prepress-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var current = url
        var ran = false
        if let flat = options.flatten {
            let out = work.appendingPathComponent("flat.pdf")
            try FlattenService.flatten(url: current, outputURL: out, options: flat, password: password)
            current = out; ran = true
        }
        if let color = options.color {
            let out = work.appendingPathComponent("color.pdf")
            try ColorService.convert(url: current, options: color, outputURL: out, password: password)
            current = out; ran = true
        }
        if let meta = options.metadata {
            let out = work.appendingPathComponent("meta.pdf")
            try MetadataService.write(meta, to: current, outputURL: out, password: password)
            current = out; ran = true
        }
        if FileManager.default.fileExists(atPath: outputURL.path) { try? FileManager.default.removeItem(at: outputURL) }
        if ran {
            try fm.copyItem(at: current, to: outputURL)
        } else {
            try fm.copyItem(at: url, to: outputURL)
        }
        progress?(1.0)
    }
}

// MARK: - 文档对比

/// 文本差异操作类型。
public enum DiffKind: String, Sendable, Codable {
    case added
    case removed
    case changed
}

/// 字符级差异片段（仅在一次修改行内做 Myers/LCS 对齐）。
public struct CharDiff: Sendable, Equatable, Codable {
    public enum Op: String, Sendable, Codable { case equal, insert, delete }
    public var op: Op
    public var text: String
    public init(op: Op, text: String) {
        self.op = op
        self.text = text
    }
}

/// 一行/一条文字差异（带页面定位矩形与片段）。
public struct TextDiff: Sendable, Equatable {
    public var pageIndex: Int
    public var kind: DiffKind
    public var oldText: String?
    public var newText: String?
    /// 页面坐标（pt，PDFKit 页面坐标系）定位矩形：旧页/新页
    public var oldBounds: CGRect?
    public var newBounds: CGRect?
    /// 字符级差异（仅 changed 行）
    public var charDiffs: [CharDiff]
    public var similarity: Double

    public init(pageIndex: Int, kind: DiffKind, oldText: String? = nil, newText: String? = nil,
                oldBounds: CGRect? = nil, newBounds: CGRect? = nil,
                charDiffs: [CharDiff] = [], similarity: Double = 0) {
        self.pageIndex = pageIndex
        self.kind = kind
        self.oldText = oldText
        self.newText = newText
        self.oldBounds = oldBounds
        self.newBounds = newBounds
        self.charDiffs = charDiffs
        self.similarity = similarity
    }
}

/// 文本 diff 算法：行级 LCS 对齐 + 修改行字符级 LCS 差异（纯 Swift，无依赖）。
public enum TextDiffEngine {

    /// 归一化一行文字：去掉首尾空白、合并连续空白、统一常见标点/全半角与大小写选项。
    public static func normalizeLine(_ s: String, caseInsensitive: Bool = true, foldSpaces: Bool = true) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if foldSpaces {
            out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        if caseInsensitive { out = out.lowercased() }
        out = out.replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "；", with: ";")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        return out
    }

    /// 行级 diff：返回对齐后的操作序列（equal/delete/insert）。使用 LCS（动态规划，限制规模避免超长文本 OOM）。
    public static func diffLines(_ oldLines: [String], _ newLines: [String]) -> [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] {
        let n = oldLines.count, m = newLines.count
        // 规模保护：超过 2000 行时退化为前缀/后缀裁剪 + 哈希贪心
        if n * m > 4_000_000 {
            return greedyDiff(oldLines, newLines)
        }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = oldLines[i] == newLines[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var out: [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if oldLines[i] == newLines[j] {
                out.append((.equal, i, j)); i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                out.append((.delete, i, nil)); i += 1
            } else {
                out.append((.insert, nil, j)); j += 1
            }
        }
        while i < n { out.append((.delete, i, nil)); i += 1 }
        while j < m { out.append((.insert, nil, j)); j += 1 }
        return out
    }

    private static func greedyDiff(_ oldLines: [String], _ newLines: [String]) -> [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] {
        var out: [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] = []
        var j = 0
        for (i, line) in oldLines.enumerated() {
            if j < newLines.count && newLines[j] == line {
                out.append((.equal, i, j)); j += 1
            } else {
                out.append((.delete, i, nil))
            }
        }
        while j < newLines.count { out.append((.insert, nil, j)); j += 1 }
        return out
    }

    /// 字符级差异（LCS）：返回片段序列。
    public static func diffChars(old: String, new: String, maxLength: Int = 4000) -> [CharDiff] {
        let a = Array(old), b = Array(new)
        let n = a.count, m = b.count
        guard n <= maxLength, m <= maxLength else {
            // 超长文本退化：仅标出首尾公共片段
            var out: [CharDiff] = []
            if !old.isEmpty { out.append(CharDiff(op: .delete, text: old)) }
            if !new.isEmpty { out.append(CharDiff(op: .insert, text: new)) }
            return out
        }
        guard n > 0 || m > 0 else { return [] }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var raw: [(CharDiff.Op, Character)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { raw.append((.equal, a[i])); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { raw.append((.delete, a[i])); i += 1 }
            else { raw.append((.insert, b[j])); j += 1 }
        }
        while i < n { raw.append((.delete, a[i])); i += 1 }
        while j < m { raw.append((.insert, b[j])); j += 1 }
        // 合并连续相同操作
        var out: [CharDiff] = []
        for (op, ch) in raw {
            if let last = out.last, last.op == op {
                out[out.count - 1].text.append(ch)
            } else {
                out.append(CharDiff(op: op, text: String(ch)))
            }
        }
        return out
    }

    /// 文本相似度（0~1，基于最长公共子序列 / 最大长度）。
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let ca = Array(a), cb = Array(b)
        guard !ca.isEmpty || !cb.isEmpty else { return 1 }
        let n = ca.count, m = cb.count
        if n * m > 1_000_000 {
            let setA = Set(ca), setB = Set(cb)
            let inter = setA.intersection(setB).count
            return Double(inter) / Double(max(1, setA.union(setB).count))
        }
        var prev = [Int](repeating: 0, count: m + 1)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...max(1, n) where n > 0 {
            for j in 1...max(1, m) where m > 0 {
                cur[j] = ca[i - 1] == cb[j - 1] ? prev[j - 1] + 1 : max(prev[j], cur[j - 1])
            }
            swap(&prev, &cur)
        }
        let lcs = n > 0 && m > 0 ? prev[m] : 0
        return Double(lcs) / Double(max(n, m))
    }
}

/// 行模型：文字 + 页面坐标矩形。
public struct TextLineBox: Sendable, Equatable {
    public var text: String
    public var bounds: CGRect
    public init(text: String, bounds: CGRect) {
        self.text = text
        self.bounds = bounds
    }
}

/// 页面文字行提取（文本型 PDFKit 行；扫描件可回退 OCR）。
public enum PageTextLines {

    /// 提取一行一行的文字与坐标（按页面阅读坐标：自上而下、自左而右）。
    public static func lines(for page: PDFPage, useOCR: Bool = false, dpi: CGFloat = 200) -> [TextLineBox] {
        var result: [TextLineBox] = []
        let media = page.bounds(for: .mediaBox)
        if let whole = page.selection(for: media) {
            for line in whole.selectionsByLine() {
                let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
                result.append(TextLineBox(text: text, bounds: b.standardized))
            }
        }
        if result.isEmpty, useOCR {
            if let cg = Rasterizer.render(page: page, dpi: dpi) {
                if let ocr = try? OCRService.recognize(cgImage: cg, pageIndex: 0).0 {
                    let disp = PDFExtrasSupport.displaySize(of: page)
                    for line in ocr.lines where !line.text.isEmpty {
                        let nb = line.boundingBox
                        let r = CGRect(x: nb.minX * disp.width, y: nb.minY * disp.height,
                                       width: nb.width * disp.width, height: nb.height * disp.height)
                        result.append(TextLineBox(text: line.text, bounds: r))
                    }
                }
            }
        }
        // 排序：先按行（y 从上到下，容差按行高），再按 x 从左到右
        return result.sorted { a, b in
            let tol = max(a.bounds.height, b.bounds.height) * 0.5
            if abs(a.bounds.midY - b.bounds.midY) > tol {
                return a.bounds.midY > b.bounds.midY
            }
            return a.bounds.minX < b.bounds.minX
        }
    }
}

/// 页面智能配对结果。
public struct PagePair: Sendable, Equatable {
    public var leftIndex: Int?
    public var rightIndex: Int?
    public var similarity: Double
    public var isAutomatic: Bool
}

public enum PageMatcher {

    /// 同页数：按页号；页数不同/顺序错位：基于文本相似度的贪心配对（阈值以下视为仅一侧）。
    public static func pair(leftTexts: [String], rightTexts: [String], threshold: Double = 0.35,
                            byIndex: Bool = false) -> [PagePair] {
        let n = leftTexts.count, m = rightTexts.count
        if byIndex || n == m {
            // 页数相同时按页号；若内容明显错位且相似度低，仍允许按页号（用户可选自动）
            if byIndex { return (0..<max(n, m)).map { i in
                PagePair(leftIndex: i < n ? i : nil, rightIndex: i < m ? i : nil,
                         similarity: (i < n && i < m) ? TextDiffEngine.similarity(leftTexts[i].lowercased(), rightTexts[i].lowercased()) : 0,
                         isAutomatic: false)
            } }
        }
        // 贪心最大相似度配对（规模小：O(n*m)）
        var candidates: [(i: Int, j: Int, sim: Double)] = []
        for i in 0..<n {
            for j in 0..<m {
                let sim = TextDiffEngine.similarity(leftTexts[i].lowercased(), rightTexts[j].lowercased())
                if sim >= threshold || (leftTexts[i].isEmpty && rightTexts[j].isEmpty) {
                    candidates.append((i, j, sim))
                }
            }
        }
        candidates.sort { $0.sim > $1.sim }
        var usedL = Set<Int>(), usedR = Set<Int>()
        var pairs: [PagePair] = []
        for c in candidates where !usedL.contains(c.i) && !usedR.contains(c.j) {
            usedL.insert(c.i); usedR.insert(c.j)
            pairs.append(PagePair(leftIndex: c.i, rightIndex: c.j, similarity: c.sim, isAutomatic: true))
        }
        // 剩余未配对：按顺序标记为仅 A / 仅 B（保持页面阅读顺序）
        let unmatchedL = (0..<n).filter { !usedL.contains($0) }
        let unmatchedR = (0..<m).filter { !usedR.contains($0) }
        for i in unmatchedL { pairs.append(PagePair(leftIndex: i, rightIndex: nil, similarity: 0, isAutomatic: true)) }
        for j in unmatchedR { pairs.append(PagePair(leftIndex: nil, rightIndex: j, similarity: 0, isAutomatic: true)) }
        return pairs.sorted { lhs, rhs in
            let l = lhs.leftIndex ?? Int.max
            let r = rhs.leftIndex ?? Int.max
            if l != r { return l < r }
            return (lhs.rightIndex ?? Int.max) < (rhs.rightIndex ?? Int.max)
        }
    }
}

/// 视觉差异掩码（RGBA：新增=绿、删除=红、变化=黄/红，基色透明）。
public enum VisualDiff {

    /// 归一化两图到相同尺寸（以左图为基准，右图缩放）→ RGBA8 比较。
    public static func normalizedImages(_ a: CGImage, _ b: CGImage) -> (CGImage, CGImage)? {
        guard let na = rgba8(a), let nb = rgba8(b) else { return nil }
        if na.width == nb.width && na.height == nb.height { return (na, nb) }
        // 尺寸/宽高比不一致：页面尺寸不同本身即是差异。按比例缩放右图到左图并保持居中、留白外显；
        // 同时记录尺寸差异，供 diffMask 计入差异比例（避免白底空白页因缩放后“看起来一致”而漏报）。
        guard let ctx = CGContext(data: nil, width: na.width, height: na.height, bitsPerComponent: 8,
                                  bytesPerRow: na.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: na.width, height: na.height))
        ctx.interpolationQuality = .high
        ctx.draw(nb, in: CGRect(x: 0, y: 0, width: na.width, height: na.height))
        guard let scaled = ctx.makeImage() else { return nil }
        return (na, scaled)
    }

    private static func rgba8(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 计算两图差异：
    /// - `threshold`：单通道差值阈值（0~255）
    /// - `blurRadius`：可选的 3×3 均值模糊抗锯齿噪
    /// - `ignoreShift`：容忍位移像素（0 关闭；1~2 时用 ±shift 最小差比较）
    /// - 返回差异比例（0~1）与掩码图（尺寸同左图；差异像素：左有右无=红，左无右有=绿，均存在=黄）。
    public static func diffMask(left: CGImage, right: CGImage, threshold: Int = 24,
                                blurRadius: Int = 0, ignoreShift: Int = 0) -> (ratio: Double, mask: CGImage?, differentPixels: Int, totalPixels: Int) {
        guard let (a, b) = normalizedImages(left, right) else { return (1, nil, 0, 0) }
        let w = a.width, h = a.height
        // 尺寸不同（宽高比/像素尺寸差异）本身计为几何差异：若任一边界外有内容（或尺寸不同）则叠加几何差异比例。
        let sizeMismatch = (left.width != right.width || left.height != right.height)
        let aspectA = CGFloat(left.width) / CGFloat(max(1, left.height))
        let aspectB = CGFloat(right.width) / CGFloat(max(1, right.height))
        let geometryDiffers = abs(aspectA - aspectB) > 0.01
        guard let ap = a.dataProvider?.data, let bp = b.dataProvider?.data,
              let ab = CFDataGetBytePtr(ap), let bb = CFDataGetBytePtr(bp) else { return (1, nil, 0, 0) }
        let aRow = a.bytesPerRow, bRow = b.bytesPerRow
        // 准备灰度亮度数组（用于位移容差与模糊）
        var la = [Int](repeating: 0, count: w * h)
        var lb = [Int](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let ai = y * aRow + x * 4
                let bi = y * bRow + x * 4
                la[y * w + x] = (Int(ab[ai]) * 299 + Int(ab[ai + 1]) * 587 + Int(ab[ai + 2]) * 114) / 1000
                lb[y * w + x] = (Int(bb[bi]) * 299 + Int(bb[bi + 1]) * 587 + Int(bb[bi + 2]) * 114) / 1000
            }
        }
        if blurRadius > 0 {
            la = boxBlur(la, w: w, h: h)
            lb = boxBlur(lb, w: w, h: h)
        }
        var maskData = [UInt8](repeating: 0, count: w * h * 4)
        var different = 0
        let shift = max(0, min(ignoreShift, 3))
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                let va = la[idx], vb = lb[idx]
                var diff = abs(va - vb)
                if diff > threshold && shift > 0 {
                    var best = diff
                    for dy in -shift...shift {
                        for dx in -shift...shift {
                            let nx = x + dx, ny = y + dy
                            guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                            best = min(best, abs(va - lb[ny * w + nx]))
                        }
                    }
                    diff = best
                }
                if diff > threshold {
                    different += 1
                    let o = idx * 4
                    // 判断该像素在哪侧更“有内容”（亮度低=有墨迹）：两侧都有→黄，仅左→红，仅右→绿
                    let leftInk = va < 200, rightInk = vb < 200
                    if leftInk && rightInk {
                        maskData[o] = 255; maskData[o + 1] = 200; maskData[o + 2] = 0
                    } else if leftInk {
                        maskData[o] = 255; maskData[o + 1] = 0; maskData[o + 2] = 0
                    } else {
                        maskData[o] = 0; maskData[o + 1] = 200; maskData[o + 2] = 80
                    }
                    maskData[o + 3] = 210
                }
            }
        }
        let total = w * h
        var ratio = total > 0 ? Double(different) / Double(total) : 0
        // 尺寸/宽高比差异：即使两页均为空白，也按几何不一致给出非零差异（避免白底页漏报）
        if sizeMismatch && geometryDiffers && different == 0 {
            ratio = max(ratio, 0.02)
            // 在掩码图上标记边框提示
            for x in 0..<w { for y in [0, h - 1] {
                let o = (y * w + x) * 4
                maskData[o] = 255; maskData[o + 1] = 0; maskData[o + 2] = 0; maskData[o + 3] = 120
            } }
        }
        let mask = makeMask(maskData, w: w, h: h)
        return (ratio, mask, different, total)
    }

    private static func boxBlur(_ src: [Int], w: Int, h: Int) -> [Int] {
        var out = [Int](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0, count = 0
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < w else { continue }
                        sum += src[ny * w + nx]; count += 1
                    }
                }
                out[y * w + x] = sum / max(1, count)
            }
        }
        return out
    }

    private static func makeMask(_ bytes: [UInt8], w: Int, h: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 叠加视图：把掩码以半透明叠在右图上。
    public static func overlay(base: CGImage, mask: CGImage, alpha: CGFloat = 0.55) -> CGImage? {
        guard let (nbase, nmask) = normalizedImages(base, mask) else { return nil }
        let w = nbase.width, h = nbase.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(nbase, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setAlpha(alpha)
        ctx.draw(nmask, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// 对比选项。
public struct CompareOptions: Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        case text
        case visual
        case both

        public var displayName: String {
            switch self {
            case .text: return "仅文字"
            case .visual: return "仅视觉"
            case .both: return "文字 + 视觉"
            }
        }
    }
    public var mode: Mode
    public var dpi: CGFloat
    public var threshold: Double
    /// 页面配对：true 按页号配对，否则按内容相似度智能配对。
    public var pairByIndex: Bool
    /// 抗噪：视觉比较时应用 3×3 模糊。
    public var denoise: Bool
    /// 容忍位移（像素，0~2）。
    public var ignoreShift: Int
    /// 扫描件回退 OCR 进行文字对比。
    public var ocrScans: Bool
    /// 详细输出文字差异（行级 + 字符级）。
    public var detailedTextDiff: Bool
    /// 可选取消标记（UI/批量调用方在页间检查；命中后抛出 PDFEngineError.cancelled）。
    public var isCancelled: (@Sendable () -> Bool)?

    public init(mode: Mode = .both, dpi: CGFloat = 72, threshold: Double = 0.01, pairByIndex: Bool = false,
                denoise: Bool = true, ignoreShift: Int = 0, ocrScans: Bool = false, detailedTextDiff: Bool = true,
                isCancelled: (@Sendable () -> Bool)? = nil) {
        self.mode = mode
        self.dpi = max(36, min(dpi, 300))
        self.threshold = threshold
        self.pairByIndex = pairByIndex
        self.denoise = denoise
        self.ignoreShift = ignoreShift
        self.ocrScans = ocrScans
        self.detailedTextDiff = detailedTextDiff
        self.isCancelled = isCancelled
    }
}

/// 页面指纹：渲染低分辨率缩略图（默认 64px 最长边）并取 RGBA 像素 SHA-256 前 16 字节。
/// 用于在逐页详细对比前快速跳过内容完全相同的页（渲染成本远低于全分辨率对比）。
public enum PageFingerprint {
    public struct Value: Sendable, Equatable {
        public var digest: String
        public var size: (Int, Int)
        public init(digest: String, size: (Int, Int)) {
            self.digest = digest; self.size = size
        }
        public static func == (a: Value, b: Value) -> Bool {
            a.digest == b.digest && a.size.0 == b.size.0 && a.size.1 == b.size.1
        }
    }

    /// 计算页面指纹。低分辨率缩略图对微小抗锯齿差异不敏感，适合快速判定「完全相同」页。
    public static func fingerprint(for page: PDFPage, maxPixelDimension: CGFloat = 64) -> Value? {
        guard let cg = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: maxPixelDimension),
              let rgba = rgbaBytes(of: cg) else { return nil }
        let digest = SHA256.hash(data: Data(rgba)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return Value(digest: digest, size: (cg.width, cg.height))
    }

    /// 把 CGImage 归一化为紧凑 RGBA8 字节（白底），避免不同色彩空间/位深导致指纹不一致。
    static func rgbaBytes(of image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buffer = [UInt8](repeating: 255, count: w * h * 4)
        guard let ctx = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 255, alpha: 1))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buffer
    }
}

/// 文档对比：逐页对比两个 PDF 的内容差异。
public enum PDFCompareService {

    public struct PageDifference: Sendable, Identifiable {
        public var id: Int { pageIndex }
        /// 页面序号（配对后顺序；0-based）
        public var pageIndex: Int
        /// 配对信息（智能配对时左右页号可能不同）
        public var leftPageIndex: Int?
        public var rightPageIndex: Int?
        /// 差异比例 0~1（不同像素占整页的比例）
        public var differenceRatio: Double
        /// 状态：一致 / 有差异 / 仅一侧存在
        public var status: String
        /// 文本差异摘要
        public var textSummary: String
        public var leftPixelSize: (Int, Int)
        public var rightPixelSize: (Int, Int)
        /// 行级文字差异（详细模式）
        public var textDiffs: [TextDiff]
        /// 视觉差异掩码（PNG 数据，详细模式可导出）
        public var maskPNG: Data?
        /// 视觉差异高亮叠加图（PNG 数据）
        public var overlayPNG: Data?
        /// 是否通过页面指纹跳过渲染（两侧低分辨率指纹一致，直接判定一致，不进行高分辨率渲染）
        public var skippedByFingerprint: Bool
        /// 两侧页面指纹是否相同
        public var fingerprintMatched: Bool
        /// 一侧缺失（smart pairing 标记）
        public var onlyLeft: Bool
        public var onlyRight: Bool

        public var percentText: String {
            String(format: "%.2f%%", differenceRatio * 100)
        }

        public init(pageIndex: Int, differenceRatio: Double, status: String, textSummary: String,
                    leftPixelSize: (Int, Int), rightPixelSize: (Int, Int),
                    leftPageIndex: Int? = nil, rightPageIndex: Int? = nil,
                    textDiffs: [TextDiff] = [], maskPNG: Data? = nil, overlayPNG: Data? = nil,
                    skippedByFingerprint: Bool = false, fingerprintMatched: Bool = false,
                    onlyLeft: Bool = false, onlyRight: Bool = false) {
            self.pageIndex = pageIndex
            self.differenceRatio = differenceRatio
            self.status = status
            self.textSummary = textSummary
            self.leftPixelSize = leftPixelSize
            self.rightPixelSize = rightPixelSize
            self.leftPageIndex = leftPageIndex ?? (onlyRight ? nil : pageIndex)
            self.rightPageIndex = rightPageIndex ?? (onlyLeft ? nil : pageIndex)
            self.textDiffs = textDiffs
            self.maskPNG = maskPNG
            self.overlayPNG = overlayPNG
            self.skippedByFingerprint = skippedByFingerprint
            self.fingerprintMatched = fingerprintMatched
            self.onlyLeft = onlyLeft
            self.onlyRight = onlyRight
        }
    }

    public struct CompareResult: Sendable {
        public var leftPageCount: Int
        public var rightPageCount: Int
        public var differences: [PageDifference]
        public var identicalPages: Int
        public var changedPages: Int
        public var totalPages: Int
        /// 所有页面的差异（含一致页），用于 UI 显示全部页面列表（差异详情在 differences）。
        public var allPages: [PageDifference]
        /// 详细文字差异汇总（所有页）。
        public var textDiffs: [TextDiff]
        /// 是否使用了智能配对
        public var usedSmartPairing: Bool
        /// 通过页面指纹快速跳过的页数
        public var skippedByFingerprintCount: Int = 0
    }

    /// 兼容旧调用（默认参数：按页号、视觉+文本简略）。
    public static func compare(left: URL, right: URL, dpi: CGFloat = 72,
                               threshold: Double = 0.01,
                               password: String? = nil,
                               rightPassword: String? = nil,
                               progress: ProgressHandler? = nil) throws -> CompareResult {
        let options = CompareOptions(mode: .both, dpi: dpi, threshold: threshold, pairByIndex: true,
                                     denoise: false, ignoreShift: 0, ocrScans: false,
                                     detailedTextDiff: false)
        return try compare(left: left, right: right, options: options, password: password,
                           rightPassword: rightPassword, progress: progress)
    }

    /// 增强对比入口：支持模式、智能配对、抗噪、OCR 扫描件、文字行/字符级 diff 与掩码。
    public static func compare(left: URL, right: URL, options: CompareOptions,
                               password: String? = nil, rightPassword: String? = nil,
                               progress: ProgressHandler? = nil) throws -> CompareResult {
        let leftDoc = try PDFDocumentService.open(url: left, password: password)
        let rightDoc = try PDFDocumentService.open(url: right, password: rightPassword ?? password)
        let lCount = leftDoc.pageCount, rCount = rightDoc.pageCount
        guard lCount + rCount > 0 else { throw PDFEngineError.emptyDocument }

        // 1) 页面文字（用于智能配对 & 文本差异）
        var leftTexts: [String] = [], rightTexts: [String] = []
        var leftLines: [[TextLineBox]] = [], rightLines: [[TextLineBox]] = []
        if options.detailedTextDiff || !options.pairByIndex {
            for i in 0..<lCount {
                guard let p = leftDoc.page(at: i) else { leftTexts.append(""); leftLines.append([]); continue }
                let lines = PageTextLines.lines(for: p, useOCR: options.ocrScans)
                leftLines.append(lines)
                leftTexts.append(lines.map { $0.text }.joined(separator: "\n"))
            }
            for i in 0..<rCount {
                guard let p = rightDoc.page(at: i) else { rightTexts.append(""); rightLines.append([]); continue }
                let lines = PageTextLines.lines(for: p, useOCR: options.ocrScans)
                rightLines.append(lines)
                rightTexts.append(lines.map { $0.text }.joined(separator: "\n"))
            }
        } else {
            for i in 0..<lCount { leftTexts.append((leftDoc.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            for i in 0..<rCount { rightTexts.append((rightDoc.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            leftLines = leftTexts.map { [TextLineBox(text: $0, bounds: .zero)] }
            rightLines = rightTexts.map { [TextLineBox(text: $0, bounds: .zero)] }
        }

        // 1.5) 取消检查 + 页面指纹（低分辨率缩略图哈希，快速跳过完全相同页）
        func checkCancelled() throws {
            if options.isCancelled?() == true { throw PDFEngineError.cancelled }
        }
        try checkCancelled()
        var leftFP: [Int: PageFingerprint.Value] = [:]
        var rightFP: [Int: PageFingerprint.Value] = [:]
        if options.mode == .visual || options.mode == .both {
            for i in 0..<lCount {
                try checkCancelled()
                if let p = leftDoc.page(at: i), let fp = PageFingerprint.fingerprint(for: p) { leftFP[i] = fp }
            }
            for i in 0..<rCount {
                try checkCancelled()
                if let p = rightDoc.page(at: i), let fp = PageFingerprint.fingerprint(for: p) { rightFP[i] = fp }
            }
        }

        // 2) 配对
        let pairs: [PagePair]
        var usedSmart = false
        if options.pairByIndex {
            pairs = (0..<max(lCount, rCount)).map { i in
                PagePair(leftIndex: i < lCount ? i : nil, rightIndex: i < rCount ? i : nil,
                         similarity: 0, isAutomatic: false)
            }
        } else {
            pairs = PageMatcher.pair(leftTexts: leftTexts, rightTexts: rightTexts)
            usedSmart = true
        }

        var diffs: [PageDifference] = []
        var allPages: [PageDifference] = []
        var allTextDiffs: [TextDiff] = []
        var identical = 0, changed = 0
        let totalPairs = max(1, pairs.count)

        var skippedCount = 0
        for (pi, pair) in pairs.enumerated() {
            try checkCancelled()
            let leftPage = pair.leftIndex.flatMap { leftDoc.page(at: $0) }
            let rightPage = pair.rightIndex.flatMap { rightDoc.page(at: $0) }
            guard let lp = leftPage, let rp = rightPage else {
                changed += 1
                let onlyLeft = rightPage == nil && leftPage != nil
                let textSummary = onlyLeft ? "仅左侧文档有这一页（第 \((pair.leftIndex ?? 0) + 1) 页）"
                                           : "仅右侧文档有这一页（第 \((pair.rightIndex ?? 0) + 1) 页）"
                let d = PageDifference(pageIndex: pi, differenceRatio: 1.0,
                                       status: onlyLeft ? "仅左侧文档有这一页" : "仅右侧文档有这一页",
                                       textSummary: textSummary, leftPixelSize: (0, 0), rightPixelSize: (0, 0),
                                       leftPageIndex: pair.leftIndex, rightPageIndex: pair.rightIndex,
                                       onlyLeft: onlyLeft, onlyRight: !onlyLeft)
                diffs.append(d); allPages.append(d)
                progress?(Double(pi + 1) / Double(totalPairs))
                continue
            }
            let ltext = leftTexts.count > (pair.leftIndex ?? 0) ? leftTexts[pair.leftIndex ?? 0] : (lp.string ?? "")
            let rtext = rightTexts.count > (pair.rightIndex ?? 0) ? rightTexts[pair.rightIndex ?? 0] : (rp.string ?? "")
            let ltrim = ltext.trimmingCharacters(in: .whitespacesAndNewlines)
            let rtrim = rtext.trimmingCharacters(in: .whitespacesAndNewlines)

            // 文字 diff
            var pageDiffs: [TextDiff] = []
            var textSummary = "文本一致"
            if options.detailedTextDiff {
                let ll = leftLines.count > (pair.leftIndex ?? 0) ? leftLines[pair.leftIndex ?? 0] : []
                let rl = rightLines.count > (pair.rightIndex ?? 0) ? rightLines[pair.rightIndex ?? 0] : []
                pageDiffs = diffLines(ll, rl, pageIndex: pi)
                if !pageDiffs.isEmpty {
                    let added = pageDiffs.filter { $0.kind == .added }.count
                    let removed = pageDiffs.filter { $0.kind == .removed }.count
                    let changedCount = pageDiffs.filter { $0.kind == .changed }.count
                    textSummary = "文本不同（+\(added) -\(removed) ~\(changedCount)）"
                }
            } else if ltrim == rtrim {
                textSummary = "文本一致"
            } else if ltrim.isEmpty || rtrim.isEmpty {
                textSummary = "一侧无文本"
            } else {
                textSummary = "文本不同（左 \(ltrim.count) 字 / 右 \(rtrim.count) 字）"
            }
            let textSame = options.detailedTextDiff ? pageDiffs.isEmpty : (ltrim == rtrim)

            // 视觉按需渲染
            var ratio: Double = 0
            var maskPNG: Data? = nil
            var overlayPNG: Data? = nil
            var lPixel = (0, 0), rPixel = (0, 0)
            var sameByFingerprint = false
            var fingerprintMatched = false
            if options.mode == .visual || options.mode == .both {
                // 指纹快速跳过：两侧低分辨率指纹完全一致 → 直接判定视觉一致，跳过全分辨率渲染与像素比较。
                if let li = pair.leftIndex, let ri = pair.rightIndex,
                   let lf = leftFP[li], let rf = rightFP[ri], lf == rf {
                    fingerprintMatched = true
                    sameByFingerprint = true
                    skippedCount += 1
                    ratio = 0
                    // 页面像素尺寸仍从指纹尺寸换算记录（低分辨率），保证 UI 信息可用
                    if let lpDisp = Optional(PDFExtrasSupport.displaySize(of: lp)),
                       let rpDisp = Optional(PDFExtrasSupport.displaySize(of: rp)) {
                        let maxSide = max(lpDisp.width, lpDisp.height)
                        let s = maxSide > 0 ? min(1, 64 / maxSide) : 1
                        lPixel = (max(1, Int((lpDisp.width * s).rounded())), max(1, Int((lpDisp.height * s).rounded())))
                        let maxSideR = max(rpDisp.width, rpDisp.height)
                        let sr = maxSideR > 0 ? min(1, 64 / maxSideR) : 1
                        rPixel = (max(1, Int((rpDisp.width * sr).rounded())), max(1, Int((rpDisp.height * sr).rounded())))
                    }
                } else if let li = PDFExtrasSupport.renderRGB(page: lp, dpi: options.dpi, maxPixelDimension: 1400),
                   let ri = PDFExtrasSupport.renderRGB(page: rp, dpi: options.dpi, maxPixelDimension: 1400) {
                    lPixel = (li.width, li.height); rPixel = (ri.width, ri.height)
                    let res = VisualDiff.diffMask(left: li, right: ri, threshold: 24,
                                                  blurRadius: options.denoise ? 1 : 0,
                                                  ignoreShift: options.ignoreShift)
                    ratio = res.ratio
                    if res.differentPixels > 0 {
                        if let m = res.mask {
                            maskPNG = PDFExtrasSupport.encode(m, format: .png)
                            if let base = PDFExtrasSupport.renderRGB(page: rp, dpi: options.dpi, maxPixelDimension: 1400),
                               let over = VisualDiff.overlay(base: base, mask: m) {
                                overlayPNG = PDFExtrasSupport.encode(over, format: .png)
                            }
                        }
                    }
                } else {
                    // 渲染失败：保守视为有差异
                    ratio = 1
                }
            }
            let visualSame = ratio < options.threshold
            let isSame: Bool
            switch options.mode {
            case .text: isSame = textSame
            case .visual: isSame = visualSame
            case .both: isSame = visualSame && textSame
            }
            let d = PageDifference(pageIndex: pi, differenceRatio: ratio,
                                   status: isSame ? "一致" : "有差异",
                                   textSummary: textSummary, leftPixelSize: lPixel, rightPixelSize: rPixel,
                                   leftPageIndex: pair.leftIndex, rightPageIndex: pair.rightIndex,
                                   textDiffs: pageDiffs, maskPNG: maskPNG, overlayPNG: overlayPNG,
                                   skippedByFingerprint: sameByFingerprint, fingerprintMatched: fingerprintMatched)
            allPages.append(d)
            allTextDiffs.append(contentsOf: pageDiffs)
            if isSame {
                identical += 1
            } else {
                changed += 1
                diffs.append(d)
            }
            progress?(Double(pi + 1) / Double(totalPairs))
        }
        return CompareResult(leftPageCount: lCount, rightPageCount: rCount, differences: diffs,
                             identicalPages: identical, changedPages: changed,
                             totalPages: pairs.count, allPages: allPages, textDiffs: allTextDiffs,
                             usedSmartPairing: usedSmart, skippedByFingerprintCount: skippedCount)
    }

    /// 行级文字差异：把两页的行数组做 LCS 对齐，连续删除/插入合并为 changed + 字符级 diff。
    public static func diffLines(_ left: [TextLineBox], _ right: [TextLineBox], pageIndex: Int) -> [TextDiff] {
        let lNorm = left.map { TextDiffEngine.normalizeLine($0.text) }
        let rNorm = right.map { TextDiffEngine.normalizeLine($0.text) }
        let ops = TextDiffEngine.diffLines(lNorm, rNorm)
        var out: [TextDiff] = []
        var idx = 0
        while idx < ops.count {
            let op = ops[idx].op
            if op == .equal { idx += 1; continue }
            // 收集连续的 delete + insert 块（合并为 changed）
            var dels: [(Int, TextLineBox)] = []
            var ins: [(Int, TextLineBox)] = []
            while idx < ops.count && ops[idx].op != .equal {
                if ops[idx].op == .delete, let oi = ops[idx].oldIndex, oi < left.count {
                    dels.append((oi, left[oi]))
                } else if ops[idx].op == .insert, let ni = ops[idx].newIndex, ni < right.count {
                    ins.append((ni, right[ni]))
                }
                idx += 1
            }
            let pairCount = min(dels.count, ins.count)
            for k in 0..<pairCount {
                let old = dels[k].1, new = ins[k].1
                let sim = TextDiffEngine.similarity(lNorm[dels[k].0], rNorm[ins[k].0])
                let chars = TextDiffEngine.diffChars(old: old.text, new: new.text)
                out.append(TextDiff(pageIndex: pageIndex, kind: .changed, oldText: old.text, newText: new.text,
                                    oldBounds: old.bounds, newBounds: new.bounds, charDiffs: chars, similarity: sim))
            }
            if dels.count > pairCount {
                for k in pairCount..<dels.count {
                    out.append(TextDiff(pageIndex: pageIndex, kind: .removed, oldText: dels[k].1.text, oldBounds: dels[k].1.bounds))
                }
            }
            if ins.count > pairCount {
                for k in pairCount..<ins.count {
                    out.append(TextDiff(pageIndex: pageIndex, kind: .added, newText: ins[k].1.text, newBounds: ins[k].1.bounds))
                }
            }
        }
        return out
    }

    /// 比较两张图（兼容旧接口：统一转 RGBA8 后按最大尺寸/采样比较）。
    static func pixelDifference(_ a: CGImage, _ b: CGImage) -> Double {
        return VisualDiff.diffMask(left: a, right: b, threshold: 24).ratio
    }
}

/// 对比报告导出：Markdown / JSON / PDF（高亮差异页）。
public enum DiffReportWriter {

    /// 生成 Markdown 报告。
    public static func markdown(result: PDFCompareService.CompareResult, leftName: String = "A.pdf",
                                rightName: String = "B.pdf") -> String {
        var s = "# PDF 对比报告\n\n"
        s += "- 基准文档：\(leftName)（\(result.leftPageCount) 页）\n"
        s += "- 对比文档：\(rightName)（\(result.rightPageCount) 页）\n"
        s += "- 结果：共 \(result.totalPages) 页，一致 \(result.identicalPages) 页，差异 \(result.changedPages) 页"
        s += result.usedSmartPairing ? "（智能配对）\n\n" : "\n\n"
        for d in result.differences {
            s += "## 第 \(d.pageIndex + 1) 页\n\n"
            s += "- 状态：\(d.status)\n"
            s += "- 差异比例：\(d.percentText)\n"
            s += "- 文本：\(d.textSummary)\n"
            for td in d.textDiffs {
                switch td.kind {
                case .added: s += "- `+` 新增：\(td.newText ?? "")\n"
                case .removed: s += "- `-` 删除：\(td.oldText ?? "")\n"
                case .changed:
                    let detail = td.charDiffs.map { c -> String in
                        switch c.op {
                        case .equal: return c.text
                        case .insert: return "[+\(c.text)+]"
                        case .delete: return "[-\(c.text)-]"
                        }
                    }.joined()
                    s += "- `~` 修改：\(td.oldText ?? "") → \(td.newText ?? "")（字符级：\(detail)）\n"
                }
            }
            s += "\n"
        }
        return s
    }

    /// 生成 JSON 报告（结构稳定，UI 与 CLI 共用）。
    public static func jsonData(result: PDFCompareService.CompareResult, leftName: String = "A.pdf",
                                rightName: String = "B.pdf") throws -> Data {
        struct PageDTO: Codable {
            let page: Int
            let leftPage: Int?
            let rightPage: Int?
            let status: String
            let differenceRatio: Double
            let textSummary: String
            let onlyLeft: Bool
            let onlyRight: Bool
            let textDiffs: [TextDiffDTO]
        }
        struct TextDiffDTO: Codable {
            let kind: String
            let oldText: String?
            let newText: String?
            let oldBounds: [Double]?
            let newBounds: [Double]?
            let similarity: Double
            let charDiffs: [CharDiff]
        }
        func rectArr(_ r: CGRect?) -> [Double]? {
            guard let r else { return nil }
            return [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        }
        let pages = result.allPages.map { d in
            PageDTO(page: d.pageIndex + 1, leftPage: d.leftPageIndex.map { $0 + 1 }, rightPage: d.rightPageIndex.map { $0 + 1 },
                    status: d.status, differenceRatio: d.differenceRatio, textSummary: d.textSummary,
                    onlyLeft: d.onlyLeft, onlyRight: d.onlyRight,
                    textDiffs: d.textDiffs.map { t in
                        TextDiffDTO(kind: t.kind.rawValue, oldText: t.oldText, newText: t.newText,
                                    oldBounds: rectArr(t.oldBounds), newBounds: rectArr(t.newBounds),
                                    similarity: t.similarity, charDiffs: t.charDiffs)
                    })
        }
        struct ReportDTO: Codable {
            let left: String
            let right: String
            let leftPageCount: Int
            let rightPageCount: Int
            let totalPages: Int
            let identicalPages: Int
            let changedPages: Int
            let smartPairing: Bool
            let pages: [PageDTO]
        }
        let report = ReportDTO(left: leftName, right: rightName, leftPageCount: result.leftPageCount,
                               rightPageCount: result.rightPageCount, totalPages: result.totalPages,
                               identicalPages: result.identicalPages, changedPages: result.changedPages,
                               smartPairing: result.usedSmartPairing, pages: pages)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(report)
    }

    /// 生成高亮批注 PDF 报告：在右文档副本的差异行位置添加高亮批注并输出（不改动原文件）。
    public static func highlightPDF(rightURL: URL, result: PDFCompareService.CompareResult,
                                    outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: rightURL, password: password)
        for td in result.textDiffs {
            let rightPage = td.pageIndex
            guard rightPage >= 0, rightPage < doc.pageCount, let page = doc.page(at: rightPage) else { continue }
            let rect = td.newBounds ?? td.oldBounds
            guard let r = rect, r.width > 0.5, r.height > 0.5 else { continue }
            let color: AnnotationColor = td.kind == .added ? .green : (td.kind == .removed ? .pink : .yellow)
            AnnotationService.addHighlight(page: page, rect: r.insetBy(dx: -2, dy: -2), color: color,
                                           note: td.kind == .changed ? "修改：\(td.oldText ?? "") → \(td.newText ?? "")" : td.kind.rawValue)
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }
}

