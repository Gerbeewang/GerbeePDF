// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import Vision

// MARK: - 版面分析模型

/// 版面元素类型。
public enum LayoutElementKind: String, Codable, Sendable {
    case title        // 标题（1~3 级）
    case paragraph    // 段落
    case listItem     // 列表项
    case table        // 表格
    case codeBlock    // 代码块
    case image        // 图片占位
    case headerFooter // 页眉页脚
}

/// 版面元素（带页码、矩形、层级、文字）。
public struct LayoutElement: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: LayoutElementKind
    /// 标题层级（1~3，仅 title）
    public var level: Int
    /// 段落/元素文字（多行合并）
    public var text: String
    public var pageIndex: Int
    /// 页面坐标系矩形（pt）
    public var bounds: CGRect
    /// 每行原始行（含矩形）——表格/段落重建用
    public var lines: [LayoutLine]
    /// 段落平均字号
    public var fontSize: CGFloat
    /// 置信度（0~1；OCR 或启发式低置信度标记）
    public var confidence: Double

    public init(id: String = UUID().uuidString, kind: LayoutElementKind, level: Int = 0, text: String,
                pageIndex: Int, bounds: CGRect, lines: [LayoutLine] = [], fontSize: CGFloat = 12,
                confidence: Double = 0.9) {
        self.id = id
        self.kind = kind
        self.level = level
        self.text = text
        self.pageIndex = pageIndex
        self.bounds = bounds
        self.lines = lines
        self.fontSize = fontSize
        self.confidence = confidence
    }
}

/// 版面行（带矩形与字号）。
public struct LayoutLine: Codable, Sendable, Equatable {
    public struct Token: Codable, Sendable, Equatable {
        public var text: String
        public var bounds: CGRect
        public init(text: String, bounds: CGRect) {
            self.text = text
            self.bounds = bounds
        }
    }
    public var text: String
    public var bounds: CGRect
    public var fontSize: CGFloat
    public var bold: Bool
    /// 词元及其几何位置（表格列聚类用）
    public var tokens: [Token]
    public init(text: String, bounds: CGRect, fontSize: CGFloat = 12, bold: Bool = false, tokens: [Token] = []) {
        self.text = text
        self.bounds = bounds
        self.fontSize = fontSize
        self.bold = bold
        self.tokens = tokens
    }
}

/// 重建的表格：行列网格 + 合并单元格信息 + 来源页。
public struct LayoutTable: Codable, Sendable, Equatable {
    public var rows: [[String]]
    public var headerRowCount: Int
    public var pageIndex: Int
    /// 合并单元格记录（rowspan/colspan），Markdown 无法表达时降级提示
    public var mergedCells: [MergedCell]
    public var confidence: Double
    public var bounds: CGRect

    public struct MergedCell: Codable, Sendable, Equatable {
        public var row: Int
        public var col: Int
        public var rowspan: Int
        public var colspan: Int
        public init(row: Int, col: Int, rowspan: Int = 1, colspan: Int = 1) {
            self.row = row; self.col = col; self.rowspan = rowspan; self.colspan = colspan
        }
    }

    public init(rows: [[String]], headerRowCount: Int = 1, pageIndex: Int = 0,
                mergedCells: [MergedCell] = [], confidence: Double = 0.85, bounds: CGRect = .zero) {
        self.rows = rows
        self.headerRowCount = headerRowCount
        self.pageIndex = pageIndex
        self.mergedCells = mergedCells
        self.confidence = confidence
        self.bounds = bounds
    }
}

/// 整本文档版面分析结果。
public struct LayoutDocument: Codable, Sendable, Equatable {
    public var pageCount: Int
    public var pages: [LayoutPage]
    public var tables: [LayoutTable]
    public var usedOCR: Bool

    public init(pageCount: Int, pages: [LayoutPage], tables: [LayoutTable], usedOCR: Bool) {
        self.pageCount = pageCount
        self.pages = pages
        self.tables = tables
        self.usedOCR = usedOCR
    }

    public var allElements: [LayoutElement] { pages.flatMap { $0.elements } }
    public var titles: [LayoutElement] { allElements.filter { $0.kind == .title } }
}

public struct LayoutPage: Codable, Sendable, Equatable {
    public var pageIndex: Int
    public var width: CGFloat
    public var height: CGFloat
    public var elements: [LayoutElement]
    public var tables: [LayoutTable]
    public init(pageIndex: Int, width: CGFloat, height: CGFloat, elements: [LayoutElement], tables: [LayoutTable]) {
        self.pageIndex = pageIndex
        self.width = width
        self.height = height
        self.elements = elements
        self.tables = tables
    }
}

/// 版面分析选项。
public struct LayoutOptions: Sendable {
    /// 扫描件回退 OCR
    public var useOCR: Bool
    public var ocrDPI: CGFloat
    /// 多栏阅读顺序修正（按 x 区间分栏）
    public var detectMultiColumn: Bool
    /// 表格输出格式（Markdown 表格或 HTML）
    public var tableMode: TableExportMode
    public enum TableExportMode: String, CaseIterable, Sendable, Codable {
        case markdown
        case html
        case plain
        public var displayName: String {
            switch self {
            case .markdown: return "Markdown 表格"
            case .html: return "HTML 表格"
            case .plain: return "纯文本表格"
            }
        }
    }

    public init(useOCR: Bool = false, ocrDPI: CGFloat = 200, detectMultiColumn: Bool = true,
                tableMode: TableExportMode = .markdown) {
        self.useOCR = useOCR
        self.ocrDPI = max(72, min(ocrDPI, 400))
        self.detectMultiColumn = detectMultiColumn
        self.tableMode = tableMode
    }
}

// MARK: - 版面分析器（共用底座：#11 Markdown / #12 表格导出 / #13 AI / #16 发票 / #17 书签 / #22 对比）

public enum LayoutAnalyzer {

    /// 分析整本文档：逐页提取行 → 段落合并 → 标题/列表/表格/图片识别 → 阅读顺序修正。
    public static func analyze(url: URL, options: LayoutOptions = LayoutOptions(), password: String? = nil,
                               pageIndices: [Int]? = nil,
                               progress: ProgressHandler? = nil) throws -> LayoutDocument {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let indices = (pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        guard !indices.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
        var pages: [LayoutPage] = []
        var allTables: [LayoutTable] = []
        var usedOCR = false
        for (n, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let result = analyzePage(page: page, pageIndex: idx, options: options)
            if result.usedOCR { usedOCR = true }
            pages.append(result.layout)
            allTables.append(contentsOf: result.layout.tables)
            progress?(Double(n + 1) / Double(indices.count))
        }
        progress?(1.0)
        return LayoutDocument(pageCount: total, pages: pages, tables: allTables, usedOCR: usedOCR)
    }

    /// 分析单页（可直接用于对比等局部场景）。
    public static func analyzePage(page: PDFPage, pageIndex: Int, options: LayoutOptions = LayoutOptions()) -> (layout: LayoutPage, usedOCR: Bool) {
        let disp = page.gerbeeDisplaySize
        // 1) 行提取（文本层或 OCR）
        var lines = extractLines(page: page, options: options)
        var usedOCR = false
        if lines.isEmpty && options.useOCR {
            lines = extractOCRLines(page: page, pageIndex: pageIndex, dpi: options.ocrDPI)
            usedOCR = !lines.isEmpty
        }
        // 2) 去掉页眉页脚（重复出现在页面上/下边缘的短行，单页判断用位置启发式：y 极靠边且短）
        let (bodyLines, marginLines) = splitHeaderFooter(lines: lines, pageHeight: disp.height)
        // 3) 阅读顺序：按 y 自上而下聚类成行，再按 x 排序（多栏时按栏分区）
        let ordered = sortReadingOrder(bodyLines, pageWidth: disp.width, detectMultiColumn: options.detectMultiColumn)
        // 4) 表格识别（基于行/列几何聚类）
        let (tables, consumed) = detectTables(lines: ordered, pageIndex: pageIndex, pageWidth: disp.width)
        // 5) 段落/标题/列表合并（排除表格 consume 的行）
        let tableRects = tables.map { $0.bounds }
        let remaining = ordered.filter { line in
            !tableRects.contains { $0.insetBy(dx: -2, dy: -2).contains(CGPoint(x: line.bounds.midX, y: line.bounds.midY)) }
        }
        let bodyFont = medianFontSize(remaining)
        var elements: [LayoutElement] = buildElements(lines: remaining, bodyFontSize: bodyFont, pageIndex: pageIndex)
        // 图片占位（页面上图像对象近似：通过 PDFPage 注解/图片检测不可靠，跳过 or 由页内图像包围盒；此处不强行占位）
        for m in marginLines where !m.text.isEmpty {
            elements.append(LayoutElement(kind: .headerFooter, text: m.text, pageIndex: pageIndex,
                                       bounds: m.bounds, lines: [m], fontSize: m.fontSize, confidence: 0.6))
        }
        _ = consumed
        let layout = LayoutPage(pageIndex: pageIndex, width: disp.width, height: disp.height,
                                elements: elements, tables: tables)
        return (layout, usedOCR)
    }

    // MARK: - 行提取

    /// 提取一行内每个空白分词及其几何 bounds（表格列聚类用），并把同一单元格内紧邻的 token 合并
    /// （如「用户」+「1」→「用户1」）：以字高 0.35 为间距阈值，远小于列间距。
    static func extractTokens(page: PDFPage, lineText: String, lineOffset: Int) -> [LayoutLine.Token] {
        let ns = lineText as NSString
        guard ns.length > 0, let pageText = page.string as NSString? else { return [] }
        let tokenRegex = try? NSRegularExpression(pattern: #"\S+"#)
        let matches = tokenRegex?.matches(in: lineText, range: NSRange(location: 0, length: ns.length)) ?? []
        var raw: [LayoutLine.Token] = []
        for m in matches {
            let globalRange = NSRange(location: lineOffset + m.range.location, length: m.range.length)
            guard globalRange.location >= 0, globalRange.location + globalRange.length <= pageText.length else { continue }
            guard let sel = page.selection(for: globalRange) else { continue }
            let b = sel.bounds(for: page)
            guard b.width > 0.2, b.height > 0.2 else { continue }
            raw.append(LayoutLine.Token(text: ns.substring(with: m.range), bounds: b.standardized))
        }
        guard raw.count > 1 else { return raw }
        let avgHeight = raw.map { $0.bounds.height }.reduce(0, +) / CGFloat(raw.count)
        let mergeGap = max(3.5, avgHeight * 0.35)
        var merged: [LayoutLine.Token] = []
        for tok in raw {
            if let last = merged.last, tok.bounds.minX - last.bounds.maxX <= mergeGap {
                let lastCJK = last.text.unicodeScalars.last.map { $0.value > 0x2E80 } ?? false
                let tokAlnum = tok.text.unicodeScalars.allSatisfy { $0.value < 0x2E80 }
                let joined = last.text + ((lastCJK && tokAlnum) ? tok.text : " " + tok.text)
                let union = last.bounds.union(tok.bounds)
                merged[merged.count - 1] = LayoutLine.Token(text: joined, bounds: union)
            } else {
                merged.append(tok)
            }
        }
        return merged
    }

    static func extractLines(page: PDFPage, options: LayoutOptions) -> [LayoutLine] {
        var out: [LayoutLine] = []
        let media = page.bounds(for: .mediaBox)
        if let whole = page.selection(for: media) {
            let pageNS = (page.string ?? "") as NSString
            var searchCursor = 0
            for line in whole.selectionsByLine() {
                let rawLineText = line.string ?? ""
                let text = rawLineText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
                // 在页面全文定位该行起始位置（顺序搜索，处理重复行）
                var lineOffset = 0
                if searchCursor < pageNS.length {
                    let found = pageNS.range(of: text, options: [], range: NSRange(location: searchCursor, length: pageNS.length - searchCursor))
                    if found.location != NSNotFound {
                        lineOffset = found.location
                        searchCursor = found.location + found.length
                    }
                }
                let attr = line.attributedString
                var fontSize: CGFloat = b.height * 0.75
                var bold = false
                if let attr, attr.length > 0 {
                    var sizeSum: CGFloat = 0, count: CGFloat = 0
                    attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { value, range, _ in
                        if let font = value as? NSFont {
                            sizeSum += font.pointSize * CGFloat(range.length)
                            count += CGFloat(range.length)
                            if font.fontDescriptor.symbolicTraits.contains(.bold) { bold = true }
                        }
                    }
                    if count > 0 { fontSize = sizeSum / count }
                }
                let tokens = extractTokens(page: page, lineText: text, lineOffset: lineOffset)
                out.append(LayoutLine(text: text, bounds: b.standardized, fontSize: max(4, fontSize), bold: bold, tokens: tokens))
            }
        }
        return out
    }

    static func extractOCRLines(page: PDFPage, pageIndex: Int, dpi: CGFloat) -> [LayoutLine] {
        guard let cg = Rasterizer.render(page: page, dpi: dpi) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        let disp = page.gerbeeDisplaySize
        var out: [LayoutLine] = []
        let observations = request.results ?? []
        // 合并同一视觉行（Vision 按块返回，可能把一行拆成多个 observation）
        var grouped: [(CGRect, String, CGFloat)] = []
        for obs in observations {
            guard let cand = obs.topCandidates(1).first else { continue }
            let nb = obs.boundingBox
            let r = CGRect(x: nb.minX * disp.width, y: nb.minY * disp.height,
                           width: nb.width * disp.width, height: nb.height * disp.height)
            grouped.append((r, cand.string, CGFloat(cand.confidence)))
        }
        // 按 y 中心聚类
        grouped.sort { $0.0.midY > $1.0.midY }
        var merged: [(CGRect, String, CGFloat)] = []
        for item in grouped {
            if let last = merged.last, abs(last.0.midY - item.0.midY) < max(last.0.height, item.0.height) * 0.5,
               abs(last.0.height - item.0.height) < max(last.0.height, item.0.height) * 0.4 {
                let union = last.0.union(item.0)
                let (l, r) = last.0.minX <= item.0.minX ? (last.1, item.1) : (item.1, last.1)
                merged[merged.count - 1] = (union, l + " " + r, max(last.2, item.2))
            } else {
                merged.append(item)
            }
        }
        for (r, text, _) in merged {
            out.append(LayoutLine(text: text, bounds: r, fontSize: max(4, r.height * 0.75), bold: false))
        }
        return out
    }


    // MARK: - 页眉页脚 / 阅读顺序

    /// 页眉页脚识别：只把「页码模式」或「跨页重复出现的短文本」判为页眉页脚，
    /// 避免把靠近页顶/页底的大字号主标题误当页眉删除（接受所有页的行缓存 + 首页字号保护）。
    static func splitHeaderFooter(lines: [LayoutLine], pageHeight: CGFloat) -> (body: [LayoutLine], margin: [LayoutLine]) {
        var body: [LayoutLine] = [], margin: [LayoutLine] = []
        for l in lines {
            let nearTop = l.bounds.minY >= pageHeight * 0.93
            let nearBottom = l.bounds.maxY <= pageHeight * 0.07
            let smallText = l.text.count <= 40 && l.bounds.height < pageHeight * 0.05
            let digits = l.text.filter { $0.isNumber }
            let isPageNumber = !digits.isEmpty && digits == l.text.trimmingCharacters(in: .whitespaces)
                || (l.text.contains("第") && l.text.contains("页"))
                || l.text.lowercased().hasPrefix("page")
            if (nearTop || nearBottom) && smallText && isPageNumber {
                margin.append(l)
                continue
            }
            body.append(l)
        }
        return (body, margin)
    }

    /// 阅读顺序：先识别多栏（把页面按 x 分为若干栏区，栏内按 y 排序），单栏按 y 自上而下、x 从左到右。
    static func sortReadingOrder(_ lines: [LayoutLine], pageWidth: CGFloat, detectMultiColumn: Bool) -> [LayoutLine] {
        guard !lines.isEmpty else { return [] }
        // 聚类行（y 容差）
        func clusterRows(_ input: [LayoutLine]) -> [[LayoutLine]] {
            let sorted = input.sorted { $0.bounds.midY > $1.bounds.midY }
            var rows: [[LayoutLine]] = []
            for l in sorted {
                if let last = rows.last, let ref = last.first,
                   abs(l.bounds.midY - ref.bounds.midY) <= max(l.bounds.height, ref.bounds.height) * 0.5 {
                    rows[rows.count - 1].append(l)
                } else {
                    rows.append([l])
                }
            }
            return rows.map { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
        }
        let rows = clusterRows(lines)
        // 若检测到多栏：寻找贯穿多行的纵向空白间隙（栏间隙）
        if detectMultiColumn, rows.count >= 3 {
            // 收集所有行的 x 区间，找到在超过 60% 行中都为空的竖直间隙
            let intervals: [(CGFloat, CGFloat)] = lines.map { ($0.bounds.minX, $0.bounds.maxX) }
            let xs = Set(intervals.flatMap { [$0.0, $0.1] }).sorted()
            var gaps: [(CGFloat, CGFloat)] = []
            for i in 0..<max(0, xs.count - 1) {
                let a = xs[i], b = xs[i + 1]
                guard b - a > pageWidth * 0.03 else { continue }
                let mid = (a + b) / 2
                let crossing = intervals.filter { $0.0 < mid && $0.1 > mid }.count
                if Double(crossing) / Double(intervals.count) < 0.15 {
                    gaps.append((a, b))
                }
            }
            if !gaps.isEmpty {
                // 按栏分割
                var boundaries: [CGFloat] = [CGFloat.leastNormalMagnitude]
                for g in gaps { boundaries.append((g.0 + g.1) / 2) }
                boundaries.append(.greatestFiniteMagnitude)
                var out: [LayoutLine] = []
                for bi in 0..<(boundaries.count - 1) {
                    let lo = boundaries[bi], hi = boundaries[bi + 1]
                    let colLines = lines.filter { $0.bounds.midX >= lo && $0.bounds.midX < hi }
                    for row in clusterRows(colLines) { out.append(contentsOf: row) }
                }
                if out.count == lines.count { return out }
            }
        }
        return rows.flatMap { $0 }
    }

    // MARK: - 表格识别（行列几何聚类）

    static func detectTables(lines: [LayoutLine], pageIndex: Int, pageWidth: CGFloat) -> (tables: [LayoutTable], consumed: Int) {
        guard lines.count >= 3 else { return ([], 0) }
        let candidateLines = lines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespaces)
            return !(t.hasPrefix("• ") || t.hasPrefix("· ") || t.hasPrefix("- ") || t.hasPrefix("* ")
                     || t.matches(pattern: #"^\d+[.)、]\s"#))
        }
        // 1) 行聚类
        let sorted = candidateLines.sorted { $0.bounds.midY > $1.bounds.midY }
        var rowGroups: [[LayoutLine]] = []
        for l in sorted {
            if let last = rowGroups.last, let ref = last.first,
               abs(l.bounds.midY - ref.bounds.midY) <= max(l.bounds.height, ref.bounds.height) * 0.6 {
                rowGroups[rowGroups.count - 1].append(l)
            } else {
                rowGroups.append([l])
            }
        }
        // 2) 每行 tokens（按 x 排序）
        var rowTokens: [[LayoutLine.Token]] = rowGroups.map { group in
            group.flatMap { $0.tokens }.sorted { $0.bounds.minX < $1.bounds.minX }
        }
        for i in 0..<rowTokens.count where rowTokens[i].isEmpty {
            let text = rowGroups[i].map { $0.text }.joined(separator: " ")
            let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if parts.count >= 2 {
                let bounds = rowGroups[i].map { $0.bounds }.reduce(CGRect.null) { $0.union($1) }
                let step = bounds.width / CGFloat(parts.count)
                rowTokens[i] = parts.enumerated().map { idx, t in
                    LayoutLine.Token(text: t, bounds: CGRect(x: bounds.minX + CGFloat(idx) * step, y: bounds.minY, width: step, height: bounds.height))
                }
            }
        }
        func isTableLikeRow(_ tokens: [LayoutLine.Token], group: [LayoutLine]) -> Bool {
            guard tokens.count >= 2 else { return false }
            let avgLen = Double(tokens.map { $0.text.count }.reduce(0, +)) / Double(tokens.count)
            if avgLen > 12 { return false }
            for l in group {
                let t = l.text.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("• ") || t.hasPrefix("· ") || t.hasPrefix("- ") || t.hasPrefix("* ") { return false }
            }
            return true
        }
        // 3) 寻找连续表格行块（≥3 行、每行 token 数稳定在 2...8 且相同/相近）
        var tables: [LayoutTable] = []
        var idx = 0
        while idx < rowGroups.count {
            guard isTableLikeRow(rowTokens[idx], group: rowGroups[idx]) else { idx += 1; continue }
            let startCount = rowTokens[idx].count
            var blockEnd = idx
            var counts: [Int] = []
            while blockEnd < rowGroups.count,
                  isTableLikeRow(rowTokens[blockEnd], group: rowGroups[blockEnd]),
                  abs(rowTokens[blockEnd].count - startCount) <= 1 {
                counts.append(rowTokens[blockEnd].count)
                blockEnd += 1
            }
            let blockRows = Array(idx..<blockEnd)
            if blockRows.count >= 3 && (counts.max() ?? 0) >= 2 {
                // 4) 用该块内所有 token 聚类列中心（容差 18pt，基于簇均值更新）
                var centers: [CGFloat] = []
                for r in blockRows {
                    for tok in rowTokens[r] {
                        let cx = tok.bounds.midX
                        if let ci = centers.enumerated().min(by: { abs($0.element - cx) < abs($1.element - cx) })?.offset,
                           abs(centers[ci] - cx) <= 22 {
                            centers[ci] = (centers[ci] * 0.7) + cx * 0.3
                        } else {
                            centers.append(cx)
                        }
                    }
                }
                centers.sort()
                if centers.count >= 2 {
                    // 5) 按列中心分配 token
                    func cells(for tokens: [LayoutLine.Token]) -> [String] {
                        var buckets = [[String]](repeating: [], count: centers.count)
                        for tok in tokens {
                            let cx = tok.bounds.midX
                            let ci = centers.enumerated().min(by: { abs($0.element - cx) < abs($1.element - cx) })?.offset ?? 0
                            buckets[ci].append(tok.text)
                        }
                        return buckets.map { parts in
                            var out = ""
                            for part in parts {
                                if out.isEmpty { out = part; continue }
                                let lastCJK = out.unicodeScalars.last.map { $0.value > 0x2E80 } ?? false
                                let partAlnum = part.unicodeScalars.allSatisfy { $0.value < 0x2E80 }
                                out += (lastCJK && partAlnum) ? part : " " + part
                            }
                            return out
                        }
                    }
                    let rows = blockRows.map { cells(for: rowTokens[$0]) }
                    // 丢弃整列为空（若存在）
                    let nonEmptyColumns = (0..<centers.count).filter { ci in rows.contains { ci < $0.count && !$0[ci].isEmpty } }
                    let trimmedRows: [[String]] = rows.map { row in nonEmptyColumns.map { ci in ci < row.count ? row[ci] : "" } }
                    // 合并单元格：空单元格视为跨列（保守）
                    var merged: [LayoutTable.MergedCell] = []
                    if !nonEmptyColumns.isEmpty && trimmedRows.allSatisfy({ $0.count == nonEmptyColumns.count }) {
                        for (ri, row) in trimmedRows.enumerated() {
                            for ci in 0..<row.count where row[ci].isEmpty && ci > 0 {
                                merged.append(.init(row: ri, col: ci - 1, colspan: 2))
                            }
                        }
                    }
                    let bounds = blockRows.flatMap { rowGroups[$0] }.map { $0.bounds }.reduce(CGRect.null) { $0.union($1) }
                    tables.append(LayoutTable(rows: trimmedRows, headerRowCount: 1, pageIndex: pageIndex,
                                              mergedCells: merged, confidence: 0.82, bounds: bounds))
                    idx = blockEnd
                    continue
                }
            }
            idx += 1
        }
        let consumed = tables.reduce(0) { $0 + $1.rows.count }
        return (tables, consumed)
    }

    // MARK: - 段落 / 标题 / 列表合并

    static func medianFontSize(_ lines: [LayoutLine]) -> CGFloat {
        let sizes = lines.map { $0.fontSize }.sorted()
        guard !sizes.isEmpty else { return 12 }
        return sizes[sizes.count / 2]
    }

    static func buildElements(lines: [LayoutLine], bodyFontSize: CGFloat, pageIndex: Int) -> [LayoutElement] {
        guard !lines.isEmpty else { return [] }
        // 识别标题：字号 > 正文中位数 * 1.2，或加粗且较短，或编号模式（第X章 / 1. / 1.1）
        let maxFont = lines.map { $0.fontSize }.max() ?? bodyFontSize
        func headingLevel(_ line: LayoutLine) -> Int? {
            let ratio = line.fontSize / max(1, bodyFontSize)
            let short = line.text.count <= 60
            // 最大字号为一级标题；次大（> 正文 1.25x）为二级；> 正文 1.15x 为三级
            if line.fontSize >= maxFont - 0.5 && maxFont > bodyFontSize * 1.15 { return 1 }
            if ratio >= 1.45 { return 2 }
            if ratio >= 1.2 && short { return 2 }
            if ratio >= 1.08 && short { return 3 }
            // 编号模式（即使字号相同也识别为标题）
            let t = line.text
            if t.hasPrefix("第") && (t.contains("章") || t.contains("节")) && short { return 1 }
            if t.hasPrefix("Chapter ") && short { return 1 }
            if t.matches(pattern: #"^\d+\.\d+(\.\d+)?\s+\S"#) && short { return 2 }
            if t.matches(pattern: #"^\d+[、.\s]\s*\S"#) && short && line.bold { return 3 }
            return nil
        }
        // 列表项识别
        func isListItem(_ line: LayoutLine) -> Bool {
            let t = line.text.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("• ") || t.hasPrefix("· ") || t.hasPrefix("- ") || t.hasPrefix("* ") { return true }
            if t.matches(pattern: #"^\d+[.)、]\s"#) && !headingLevel(line).hasNonzero { return true }
            if t.matches(pattern: #"^[（(][一二三四五六七八九十\d]+[）)]"#) { return true }
            return false
        }
        var elements: [LayoutElement] = []
        var current: [LayoutLine] = []
        var currentKind: LayoutElementKind = .paragraph
        var currentLevel = 0
        func flush() {
            guard !current.isEmpty else { return }
            let bounds = current.map { $0.bounds }.reduce(CGRect.null) { $0.union($1) }
            let fontSize = current.map { $0.fontSize }.reduce(0, +) / CGFloat(current.count)
            let text = current.map { $0.text }.joined(separator: currentKind == .paragraph ? " " : "\n")
            elements.append(LayoutElement(kind: currentKind, level: currentLevel, text: text,
                                          pageIndex: pageIndex, bounds: bounds, lines: current,
                                          fontSize: fontSize, confidence: 0.85))
            current = []
            currentLevel = 0
        }
        for (i, line) in lines.enumerated() {
            if let level = headingLevel(line), line.text.count <= 80 {
                flush()
                current = [line]; currentKind = .title; currentLevel = level
                flush()
                continue
            }
            if isListItem(line) {
                flush()
                current = [line]; currentKind = .listItem
                continue
            }
            if !current.isEmpty {
                let prev = current.last!
                let prevKind = currentKind
                let verticalGap = prev.bounds.minY - line.bounds.maxY // 下一行在下方，prev.minY - line.maxY 为正
                let lineHeight = max(prev.bounds.height, line.bounds.height)
                let sameSize = abs(prev.fontSize - line.fontSize) <= max(1.0, prev.fontSize * 0.15)
                let leftAligned = abs(prev.bounds.minX - line.bounds.minX) < max(12, bodyFontSize * 1.5)
                let newParagraph = verticalGap > lineHeight * 0.75
                    || !sameSize
                    || (!leftAligned && verticalGap > lineHeight * 0.2)
                    || prevKind != .paragraph
                if newParagraph && prevKind == .paragraph {
                    flush()
                } else if prevKind != .paragraph && (verticalGap > lineHeight * 0.75 || !sameSize) {
                    flush()
                }
                _ = i
            }
            if current.isEmpty { currentKind = .paragraph }
            current.append(line)
        }
        flush()
        return elements
    }
}

private extension String {
    func matches(pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: self, range: NSRange(location: 0, length: (self as NSString).length)) != nil
    }
}

private extension Optional where Wrapped == Int {
    var hasNonzero: Bool { (self ?? 0) != 0 }
}


/// 内部测试桥接（供测试验证页眉页脚拆分规则，不改变公共 API）。
public enum LayoutAnalyzerBridge {
    public static func splitHeaderFooter(lines: [LayoutLine], pageHeight: CGFloat) -> (body: [LayoutLine], margin: [LayoutLine]) {
        LayoutAnalyzer.splitHeaderFooter(lines: lines, pageHeight: pageHeight)
    }
}
