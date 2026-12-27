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
    public var text: String
    public var bounds: CGRect
    public var fontSize: CGFloat
    public var bold: Bool
    public init(text: String, bounds: CGRect, fontSize: CGFloat = 12, bold: Bool = false) {
        self.text = text
        self.bounds = bounds
        self.fontSize = fontSize
        self.bold = bold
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

    static func extractLines(page: PDFPage, options: LayoutOptions) -> [LayoutLine] {
        var out: [LayoutLine] = []
        let media = page.bounds(for: .mediaBox)
        if let whole = page.selection(for: media) {
            for line in whole.selectionsByLine() {
                let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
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
                out.append(LayoutLine(text: text, bounds: b.standardized, fontSize: max(4, fontSize), bold: bold))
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
        for (r, text, conf) in merged {
            out.append(LayoutLine(text: text, bounds: r, fontSize: max(4, r.height * 0.75), bold: false))
        }
        return out
    }


    // MARK: - 页眉页脚 / 阅读顺序

    static func splitHeaderFooter(lines: [LayoutLine], pageHeight: CGFloat) -> (body: [LayoutLine], margin: [LayoutLine]) {
        var body: [LayoutLine] = [], margin: [LayoutLine] = []
        for l in lines {
            let nearTop = l.bounds.minY >= pageHeight * 0.93
            let nearBottom = l.bounds.maxY <= pageHeight * 0.07
            if (nearTop || nearBottom) && l.text.count <= 40 && l.bounds.height < pageHeight * 0.05 {
                // 纯页码（数字 / 第N页 / Page N）或短页眉
                let digits = l.text.filter { $0.isNumber }
                let isPageNumber = digits == l.text.trimmingCharacters(in: .whitespaces) || l.text.contains("第") && l.text.contains("页") || l.text.lowercased().hasPrefix("page")
                if isPageNumber || nearTop || nearBottom {
                    margin.append(l)
                    continue
                }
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
        guard lines.count >= 4 else { return ([], 0) }
        // 将行按 y 聚类（列表项不参与表格识别）
        let sorted = lines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespaces)
            return !(t.hasPrefix("• ") || t.hasPrefix("· ") || t.hasPrefix("- ") || t.hasPrefix("* ")
                     || t.matches(pattern: #"^\d+[.)、]\s"#))
        }.sorted { $0.bounds.midY > $1.bounds.midY }
        var rowGroups: [[LayoutLine]] = []
        for l in sorted {
            if let last = rowGroups.last, let ref = last.first,
               abs(l.bounds.midY - ref.bounds.midY) <= max(l.bounds.height, ref.bounds.height) * 0.5 {
                rowGroups[rowGroups.count - 1].append(l)
            } else {
                rowGroups.append([l])
            }
        }
        // 表特征：连续 ≥3 行，每行有 ≥2 个按 x 分离的文字块（由空格分隔或 PDFKit 行被拆成多段——这里用行内用多个空格/大间隔切分）
        // 由于 PDFKit 可能把整行文字作为一整行返回，另做：将每行按「2+ 连续空格或制表符」切分为单元格；并统计列数
        func splitCells(_ line: LayoutLine) -> [String] {
            // 1) 两个及以上空格 / 制表符视为列分隔
            let multi = line.text.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if multi.count > 1 { return multi }
            // 2) PDFKit 把多列合并为单空格文本：按单个空白切词，若连续多行词数一致且 ≥2 则视为表格列
            let tokens = line.text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if tokens.count >= 2 { return tokens }
            return [line.text]
        }
        // 排除列表项 / 标题样式行（避免把「• 列表项」误判为表格行）
        func isListLike(_ line: LayoutLine) -> Bool {
            let t = line.text.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("• ") || t.hasPrefix("· ") || t.hasPrefix("- ") || t.hasPrefix("* ")
                || t.matches(pattern: #"^\d+[.)、]\s"#)
        }
        // 识别候选连续行块（≥3 行、列数一致且 ≥2）
        var tables: [LayoutTable] = []
        var idx = 0
        while idx < rowGroups.count {
            let start = idx
            // 尝试从当前行开始找连续相同列数的块
            var rowsText: [[String]] = []
            var blockLines: [LayoutLine] = []
            while idx < rowGroups.count {
                let rl = rowGroups[idx]
                // 一个视觉行可能由多个 line 组成；逐 line 切 cells 并合并
                var cells: [String] = []
                for l in rl { cells.append(contentsOf: splitCells(l)) }
                if cells.count >= 2 {
                    rowsText.append(cells)
                    blockLines.append(contentsOf: rl)
                    idx += 1
                } else {
                    break
                }
            }
            if rowsText.count >= 3 {
                let colCounts = rowsText.map { $0.count }
                let maxCols = colCounts.max() ?? 0
                // 列数稳定性：多数行等于 maxCols
                let stable = colCounts.filter { $0 == maxCols }.count >= max(2, rowsText.count / 2)
                // 单元格简短性：表格行通常每格文字较短（避免把正文段落误判为表格）
                let avgTokenLen = Double(rowsText.flatMap { $0 }.map { $0.count }.reduce(0, +)) / Double(max(1, rowsText.flatMap { $0 }.count))
                let shortCells = maxCols >= 2 && avgTokenLen <= 14
                // 位置密度：这些行应在垂直方向连续（行间距正常）
                if maxCols >= 2 && stable && shortCells {
                    // 补齐短行到 maxCols
                    let padded = rowsText.map { $0 + Array(repeating: "", count: max(0, maxCols - $0.count)) }
                    let bounds = blockLines.map { $0.bounds }.reduce(CGRect.null) { $0.union($1) }
                    // 合并单元格启发式：空单元格若左右/上下有相同内容 → 标记（保守：仅空单元格跨列合并）
                    var merged: [LayoutTable.MergedCell] = []
                    for (ri, row) in padded.enumerated() {
                        var ci = 0
                        while ci < row.count {
                            if row[ci].isEmpty {
                                var span = 1
                                while ci + span < row.count && row[ci + span].isEmpty { span += 1 }
                                if span > 1 { merged.append(.init(row: ri, col: ci, colspan: span)) }
                                ci += span
                            } else { ci += 1 }
                        }
                    }
                    tables.append(LayoutTable(rows: padded, headerRowCount: 1, pageIndex: pageIndex,
                                              mergedCells: merged, confidence: 0.8, bounds: bounds))
                    continue
                }
            }
            if idx == start { idx += 1 }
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
