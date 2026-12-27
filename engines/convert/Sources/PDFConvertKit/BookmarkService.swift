// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit

/// #17 书签完整生命周期：目录页解析、标题层级生成、TXT/CSV 导入导出、无损写入（保留批注/表单/元数据）。
public enum BookmarkService {

    // MARK: - 目录页解析

    public struct TOCEntry: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var title: String
        public var printedPage: Int      // 目录上印刷的页码（1-based）
        public var resolvedPageIndex: Int?   // 加上偏移后的 0-based 实际页
        public var level: Int
        public init(id: UUID = UUID(), title: String, printedPage: Int, resolvedPageIndex: Int? = nil, level: Int = 1) {
            self.id = id; self.title = title; self.printedPage = printedPage
            self.resolvedPageIndex = resolvedPageIndex; self.level = level
        }
    }

    public struct TOCParseResult: Sendable {
        public var entries: [TOCEntry]
        /// 自动估计的页码偏移（印刷页码 → 实际页：offset = 实际0-based页 - (printed-1)）
        public var estimatedOffset: Int
        public var pageCount: Int
    }

    /// 解析目录页文本：识别「点线 + 行末页码」模式（如 `第一章 概述 ...... 3`），支持缩进推断层级。
    public static func parseTOC(url: URL, password: String? = nil, offset: Int? = nil,
                                pageIndices: [Int]? = nil) throws -> TOCParseResult {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        // 仅扫描前若干页（目录常见于前 10 页），也可传 pageIndices 指定目录页
        let scanPages = pageIndices ?? Array(0..<min(total, 12))
        // 行模式：标题 + 分隔（点/·/空格/…）+ 行末数字
        let pattern = #"^\s*(.+?)\s*(?:[.·…．\-_]{2,}|\s{2,})\s*(\d{1,4})\s*$"#
        let regex = try? NSRegularExpression(pattern: pattern)
        var entries: [TOCEntry] = []
        for pi in scanPages where pi >= 0 && pi < total {
            guard let page = doc.page(at: pi) else { continue }
            let text = page.string ?? ""
            var lines: [(text: String, indent: CGFloat)] = []
            if let whole = page.selection(for: page.bounds(for: .mediaBox)) {
                for line in whole.selectionsByLine() {
                    let t = (line.string ?? "").trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { lines.append((t, line.bounds(for: page).minX)) }
                }
            } else {
                lines = text.components(separatedBy: .newlines).map { ($0.trimmingCharacters(in: .whitespaces), 0) }
            }
            // 计算缩进层级（按 minX 聚类）
            let xs = lines.map { $0.indent }.sorted()
            var levelX: [CGFloat] = []
            for x in xs where !levelX.contains(where: { abs($0 - x) < 8 }) { levelX.append(x) }
            levelX.sort()
            for (line, indent) in lines {
                let ns = line as NSString
                guard let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
                var title = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty, let printed = Int(ns.substring(with: m.range(at: 2))) else { continue }
                // 清理标题尾部残留的分隔符
                while title.hasSuffix(".") || title.hasSuffix("·") || title.hasSuffix("…") || title.hasSuffix(" ") { title.removeLast() }
                guard !title.isEmpty else { continue }
                let level = max(1, min(4, (levelX.firstIndex(where: { abs($0 - indent) < 8 }) ?? 0) + 1))
                let entry = TOCEntry(title: title, printedPage: printed, resolvedPageIndex: nil, level: level)
                entries.append(entry)
            }
        }
        guard !entries.isEmpty else {
            return TOCParseResult(entries: [], estimatedOffset: offset ?? 0, pageCount: total)
        }
        // 自动估计偏移：取「实际页（0-based） = 印刷页 - 1 + offset」最可能的 offset。
        // 由于目录页条目通常印刷页码 1 对应正文第 1 页且正文从 offset 页开始：用「出现最频繁的差值」并验证。
        // 启发式：如果存在目录页（前几页），常导致 offset > 0（正文从目录之后开始）。这里让调用方明确传入或基于目录页最后页码估计。
        let detectedOffset = offset ?? 0
        for i in 0..<entries.count {
            entries[i].resolvedPageIndex = max(0, min(total - 1, entries[i].printedPage - 1 + detectedOffset))
        }
        return TOCParseResult(entries: entries, estimatedOffset: detectedOffset, pageCount: total)
    }

    // MARK: - 标题层级 → 书签

    /// 从 LayoutAnalyzer 标题生成书签树（#11 复用）。
    public static func bookmarksFromHeadings(layout: LayoutDocument) -> [BookmarkItem] {
        let toc = AIAssistantService.buildTOC(layout: layout)
        func convert(_ items: [TOCOutline]) -> [BookmarkItem] {
            items.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: convert($0.children)) }
        }
        return convert(toc)
    }

    // MARK: - TXT / CSV 导入导出

    /// 导出 TXT：每行 `缩进(两个空格)×(层级-1)标题\t页码(1-based)`。
    public static func exportTXT(_ bookmarks: [BookmarkItem]) -> String {
        var lines: [String] = []
        func walk(_ items: [BookmarkItem], depth: Int) {
            for b in items {
                lines.append(String(repeating: "  ", count: depth) + "\(b.title)\t\(b.pageIndex + 1)")
                walk(b.children, depth: depth + 1)
            }
        }
        walk(bookmarks, depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }

    /// 导入 TXT：按缩进（每 2 空格或 1 个 Tab 一级）+ 制表符页码解析。
    public static func importTXT(_ text: String) -> [BookmarkItem] {
        struct Flat { var title: String; var pageIndex: Int; var level: Int }
        var flat: [Flat] = []
        for raw in text.components(separatedBy: .newlines) {
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // 先精确计算前导缩进（空格每 2 个一级；Tab 每个一级）
            var level = 0
            var idx = raw.startIndex
            while idx < raw.endIndex {
                let ch = raw[idx]
                if ch == " " { level += 0; idx = raw.index(after: idx) }
                else if ch == "\t" {
                    // 前导 tab 视为一级缩进（但导出格式用两个空格，所以兼容两种）
                    level += 1; idx = raw.index(after: idx)
                } else { break }
            }
            let leading = raw.prefix { $0 == " " }.count
            if level == 0 { level = leading / 2 }
            let content = raw.trimmingCharacters(in: .whitespaces)
            // 末尾页码：优先取最后一个 Tab 之后；否则取末尾数字
            var title = content
            var page = 1
            if let lastTab = content.lastIndex(of: "\t") {
                title = String(content[..<lastTab]).trimmingCharacters(in: .whitespaces)
                page = Int(content[content.index(after: lastTab)...].trimmingCharacters(in: .whitespaces)) ?? 1
            } else if let range = content.range(of: #"\s+(\d{1,4})$"#, options: .regularExpression) {
                let numStr = String(content[range]).trimmingCharacters(in: .whitespaces)
                page = Int(numStr) ?? 1
                title = String(content[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            guard !title.isEmpty else { continue }
            flat.append(Flat(title: title, pageIndex: max(0, page - 1), level: level))
        }
        return buildTree(flat.map { (title: $0.title, pageIndex: $0.pageIndex, level: $0.level) })
    }

    /// 导出 CSV：`标题,页码,层级`（UTF-8 BOM，Excel 友好）。
    public static func exportCSV(_ bookmarks: [BookmarkItem]) -> String {
        var rows: [String] = ["\u{FEFF}标题,页码,层级"]
        func walk(_ items: [BookmarkItem], depth: Int) {
            for b in items {
                rows.append("\(csv(b.title)),\(b.pageIndex + 1),\(depth + 1)")
                walk(b.children, depth: depth + 1)
            }
        }
        walk(bookmarks, depth: 0)
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    public static func importCSV(_ text: String) -> [BookmarkItem] {
        var flat: [(title: String, pageIndex: Int, level: Int)] = []
        var first = true
        for rawLine in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if first { first = false; if line.lowercased().hasPrefix("标题") || line.lowercased().hasPrefix("title") { continue } }
            let fields = parseCSVLine(line)
            guard fields.count >= 2, let page = Int(fields[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let title = fields[0].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            let level = fields.count >= 3 ? max(1, Int(fields[2].trimmingCharacters(in: .whitespaces)) ?? 1) : 1
            flat.append((title, max(0, page - 1), level))
        }
        return buildTree(flat.map { (title: $0.title, pageIndex: $0.pageIndex, level: $0.level) })
    }

    static func csv(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if inQuotes, i + 1 < chars.count, chars[i + 1] == "\"" { cur.append("\""); i += 1 }
                else { inQuotes.toggle() }
            } else if c == "," && !inQuotes {
                fields.append(cur); cur = ""
            } else {
                cur.append(c)
            }
            i += 1
        }
        fields.append(cur)
        return fields
    }

    static func buildTree(_ flat: [(title: String, pageIndex: Int, level: Int)]) -> [BookmarkItem] {
        final class Box {
            var title: String
            var pageIndex: Int
            var level: Int
            var children: [Box] = []
            init(title: String, pageIndex: Int, level: Int) { self.title = title; self.pageIndex = pageIndex; self.level = level }
        }
        let root = Box(title: "__root__", pageIndex: 0, level: -1)
        var stack: [Box] = [root]
        for f in flat {
            let node = Box(title: f.title, pageIndex: f.pageIndex, level: f.level)
            // 弹出所有 level >= 当前节点的祖先；根节点 level=-1 永不被弹出
            while stack.count > 1, let last = stack.last, last.level >= node.level {
                stack.removeLast()
            }
            stack.last!.children.append(node)
            stack.append(node)
        }
        func materialize(_ b: Box) -> BookmarkItem {
            BookmarkItem(title: b.title, pageIndex: b.pageIndex, children: b.children.map { materialize($0) })
        }
        return root.children.map { materialize($0) }
    }

    // MARK: - 无损写入（保留批注 / 表单 / 元数据）

    /// 写入书签的选项。
    public struct WriteOptions: Sendable {
        /// 保留批注与表单：先通过 PDFKit 复制带批注的页面副本，再逐页重绘 + 回填批注
        public var preserveAnnotations: Bool
        public var preserveMetadata: Bool
        public init(preserveAnnotations: Bool = true, preserveMetadata: Bool = true) {
            self.preserveAnnotations = preserveAnnotations
            self.preserveMetadata = preserveMetadata
        }
    }

    public struct WriteResult: Sendable {
        public var outputURL: URL
        public var bookmarkCount: Int
        public var preservedAnnotationCount: Int
        public var preservedFormCount: Int
        public var warnings: [String]
    }

    /// 无损写入书签：保留页面内容（矢量）、批注、表单字段（复制回填）、元数据。
    @discardableResult
    public static func writeLossless(_ bookmarks: [BookmarkItem], to url: URL, outputURL: URL,
                                     options: WriteOptions = WriteOptions(),
                                     password: String? = nil) throws -> WriteResult {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstSize = first.gerbeeDisplaySize
        // 收集每页批注（原始引用与序列化所需信息）
        var annotationsByPage: [Int: [PDFAnnotation]] = [:]
        var totalAnn = 0, totalForms = 0
        if options.preserveAnnotations {
            for i in 0..<total {
                guard let page = doc.page(at: i) else { continue }
                annotationsByPage[i] = page.annotations
                totalAnn += page.annotations.count
                for a in page.annotations where a.type == "Widget" { totalForms += 1 }
            }
        }
        // 构造输出 PDF 上下文（带元数据与书签大纲）
        var info: [CFString: Any] = [:]
        if options.preserveMetadata, let attrs = doc.documentAttributes {
            if let v = attrs[PDFDocumentAttribute.titleAttribute] as? String, !v.isEmpty { info[kCGPDFContextTitle] = v }
            if let v = attrs[PDFDocumentAttribute.authorAttribute] as? String, !v.isEmpty { info[kCGPDFContextAuthor] = v }
            if let v = attrs[PDFDocumentAttribute.subjectAttribute] as? String, !v.isEmpty { info[kCGPDFContextSubject] = v }
            if let v = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !v.isEmpty { info[kCGPDFContextCreator] = v }
        }
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, info.isEmpty ? nil : info as CFDictionary) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        if !bookmarks.isEmpty {
            let outline = outlineDict(bookmarks, pageCount: total)
            CGPDFContextSetOutline(ctx, outline as CFDictionary)
        }
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        // 重新用 PDFKit 打回批注与表单值（重建后的 PDF 页面默认无批注）
        var preservedAnn = 0, preservedForms = 0
        var warnings: [String] = []
        if options.preserveAnnotations, let rebuilt = PDFDocument(url: outputURL) {
            for i in 0..<rebuilt.pageCount {
                guard let page = rebuilt.page(at: i) else { continue }
                for ann in annotationsByPage[i] ?? [] {
                    if ann.type == "Widget" {
                        // 表单：重建后重新添加同名同类型 Widget 并恢复值
                        if let fieldName = ann.fieldName, !fieldName.isEmpty {
                            let newAnn = PDFAnnotation(bounds: ann.bounds, forType: .widget, withProperties: nil)
                            newAnn.widgetFieldType = ann.widgetFieldType
                            newAnn.fieldName = fieldName
                            if ann.widgetFieldType == .button {
                                newAnn.buttonWidgetState = ann.buttonWidgetState
                                newAnn.buttonWidgetStateString = ann.buttonWidgetStateString
                            } else {
                                newAnn.widgetStringValue = ann.widgetStringValue
                            }
                            newAnn.color = ann.color
                            newAnn.font = ann.font
                            newAnn.fontColor = ann.fontColor
                            page.addAnnotation(newAnn)
                            preservedForms += 1
                        } else if let copied = ann.copy() as? PDFAnnotation {
                            // 匿名 widget 直接复制
                            page.addAnnotation(copied)
                            preservedForms += 1
                        }
                    } else {
                        // 常规批注：复制（外观流可能变化，但类型/位置/内容保留）
                        if let copied = ann.copy() as? PDFAnnotation {
                            page.addAnnotation(copied)
                            preservedAnn += 1
                        } else if let copied = ann.copy() as? PDFAnnotation {
                            page.addAnnotation(copied)
                        }
                    }
                }
            }
            if !rebuilt.write(to: outputURL) {
                warnings.append("回填批注/表单后写回失败")
            }
        }
        if options.preserveAnnotations && totalAnn > 0 {
            warnings.append("批注外观流（/AP）可能无法完整复制；文字/高亮/便签/表单值已保留（\(preservedAnn) 批注 + \(preservedForms) 表单）")
        }
        return WriteResult(outputURL: outputURL, bookmarkCount: countBookmarks(bookmarks),
                           preservedAnnotationCount: preservedAnn, preservedFormCount: preservedForms, warnings: warnings)
    }

    private static func outlineDict(_ items: [BookmarkItem], pageCount: Int) -> [CFString: Any] {
        func d(_ item: BookmarkItem) -> [CFString: Any] {
            let pageNum = max(1, min(pageCount, item.pageIndex + 1))
            var dict: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
            if !item.children.isEmpty { dict[kCGPDFOutlineChildren] = item.children.map { d($0) } }
            return dict
        }
        return [kCGPDFOutlineChildren: items.map { d($0) }]
    }

    public static func countBookmarks(_ items: [BookmarkItem]) -> Int {
        items.reduce(0) { $0 + 1 + countBookmarks($1.children) }
    }

    /// 扁平化（带层级，供 UI 编辑）。
    public static func flatten(_ items: [BookmarkItem], depth: Int = 0) -> [(item: BookmarkItem, depth: Int)] {
        var out: [(BookmarkItem, Int)] = []
        for b in items {
            out.append((b, depth))
            out.append(contentsOf: flatten(b.children, depth: depth + 1))
        }
        return out
    }

    /// 解析 CLI 偏移字符串（如 `+2` / `-1` / `2`）。
    public static func parseOffset(_ raw: String?) -> Int {
        guard let r = raw?.trimmingCharacters(in: .whitespaces), !r.isEmpty else { return 0 }
        return Int(r) ?? 0
    }
}


/// 书签树纯逻辑操作（便于单元测试）：拖拽移动、同级调序、安全校验。
public enum BookmarkTreeOps {
    /// 判断 nodeID 是否位于 root 的子树内（含自身）。
    public static func contains(_ root: BookmarkItem, id nodeID: UUID) -> Bool {
        if root.id == nodeID { return true }
        return root.children.contains { contains($0, id: nodeID) }
    }

    private static func find(_ list: [BookmarkItem], id: UUID) -> BookmarkItem? {
        for item in list {
            if item.id == id { return item }
            if let f = find(item.children, id: id) { return f }
        }
        return nil
    }

    private static func remove(_ list: inout [BookmarkItem], id: UUID) -> BookmarkItem? {
        if let idx = list.firstIndex(where: { $0.id == id }) {
            return list.remove(at: idx)
        }
        for i in list.indices {
            if let removed = remove(&list[i].children, id: id) { return removed }
        }
        return nil
    }

    private static func insertAfter(_ list: inout [BookmarkItem], targetID: UUID, node: BookmarkItem) -> Bool {
        if let idx = list.firstIndex(where: { $0.id == targetID }) {
            list.insert(node, at: min(list.count, idx + 1)); return true
        }
        for i in list.indices {
            if insertAfter(&list[i].children, targetID: targetID, node: node) { return true }
        }
        return false
    }

    /// 把 sourceID 节点移动到 targetID 之后（目标在同一层级或其它分支）。
    /// 若 targetID 位于 source 子树内（含自身），返回 nil 拒绝操作，保证树不丢失。
    public static func moveNode(in tree: [BookmarkItem], sourceID: UUID, targetID: UUID) -> [BookmarkItem]? {
        guard sourceID != targetID, let source = find(tree, id: sourceID) else { return nil }
        if contains(source, id: targetID) { return nil }
        var updated = tree
        guard let removed = remove(&updated, id: sourceID) else { return nil }
        guard insertAfter(&updated, targetID: targetID, node: removed) else { return tree }
        return updated
    }
}
