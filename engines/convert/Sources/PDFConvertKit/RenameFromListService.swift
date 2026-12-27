// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit

/// #18 按外部清单批量改名与编号：读取 CSV/TSV（UTF-8 / GBK 探测；XLS 提示另存为 CSV），
/// 匹配方式 order（顺序）/ key（按列匹配文件名）/ field（按 #2 提取字段匹配），
/// 复用 RenameEngine 的模板引擎、冲突/缺失检查、执行与撤销日志。
public enum RenameFromListService {

    public struct ListTable: Sendable, Equatable {
        public var headers: [String]
        public var rows: [[String]]
        public init(headers: [String], rows: [[String]]) {
            self.headers = headers; self.rows = rows
        }
    }

    public enum MatchMode: String, CaseIterable, Sendable, Codable {
        case order
        case key
        case field
        public var displayName: String {
            switch self {
            case .order: return "按顺序一一对应"
            case .key: return "按关键字匹配文件名"
            case .field: return "按内容提取字段匹配"
            }
        }
    }

    public struct Options: Sendable {
        public var matchMode: MatchMode
        /// key 模式下：清单中用于匹配的列名（如 名称/客户）
        public var keyColumn: String?
        /// field 模式下：使用哪套字段规则（invoice/contract/...）
        public var ruleSet: FieldRuleSet
        /// field 模式下：清单中与字段值匹配的列名
        public var fieldColumn: String?
        /// field 模式下：匹配的字段名（如 发票号码）
        public var fieldName: String
        public var template: String
        public var conflictPolicy: RenameConflictPolicy
        public var allowOCR: Bool
        public var maxNameBytes: Int
        /// 按清单某列排序（如日期列）；nil = 保持清单/文件顺序。
        public var sortByColumn: String?
        /// 按某列分组编号（`{分组序号}` / 组内 `{组内序号}`）；nil = 不分组。
        public var groupByColumn: String?

        public init(matchMode: MatchMode = .order, keyColumn: String? = nil, ruleSet: FieldRuleSet = .invoice,
                    fieldColumn: String? = nil, fieldName: String = "发票号码",
                    template: String = "{序号:3}_{客户}", conflictPolicy: RenameConflictPolicy = .appendSuffix,
                    allowOCR: Bool = true, maxNameBytes: Int = 200,
                    sortByColumn: String? = nil, groupByColumn: String? = nil) {
            self.matchMode = matchMode
            self.keyColumn = keyColumn
            self.ruleSet = ruleSet
            self.fieldColumn = fieldColumn
            self.fieldName = fieldName
            self.template = template
            self.conflictPolicy = conflictPolicy
            self.allowOCR = allowOCR
            self.maxNameBytes = maxNameBytes
            self.sortByColumn = sortByColumn
            self.groupByColumn = groupByColumn
        }
    }

    // MARK: - 清单解析

    /// 读取 CSV / TSV 文件（自动探测 UTF-8 / UTF-16 / GBK/GB18030；xls/xlsx 提示另存为 CSV）。
    public static func loadList(from url: URL) throws -> ListTable {
        let ext = url.pathExtension.lowercased()
        if ext == "xls" || ext == "xlsx" || ext == "numbers" {
            throw PDFEngineError.unsupported("暂不支持直接解析 \(ext.uppercased())，请在 Excel/WPS 中「另存为 CSV（UTF-8）」后再导入")
        }
        let data = try Data(contentsOf: url)
        let text = decodeText(data)
        let delimiter: Character = text.contains("\t") ? "\t" : ","
        return parseDelimited(text, delimiter: delimiter)
    }

    /// 编码探测：UTF-8 BOM / UTF-16 → UTF-8 → GB18030（兼容中文旧表格）。
    public static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            if let s = String(data: data.dropFirst(3), encoding: .utf8) { return s }
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let s = String(data: data, encoding: .utf16) { return s }
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    /// 解析分隔文本为表格（支持引号转义与换行）。
    public static func parseDelimited(_ text: String, delimiter: Character = ",") -> ListTable {
        var rows: [[String]] = []
        var curRow: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(text.replacingOccurrences(of: "\u{FEFF}", with: ""))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { cur.append("\""); i += 1 }
                    else { inQuotes = false }
                } else { cur.append(c) }
            } else if c == "\"" {
                inQuotes = true
            } else if c == delimiter {
                curRow.append(cur); cur = ""
            } else if c == "\n" {
                curRow.append(cur); cur = ""
                rows.append(curRow); curRow = []
            } else if c != "\r" {
                cur.append(c)
            }
            i += 1
        }
        if !cur.isEmpty || !curRow.isEmpty {
            curRow.append(cur)
            rows.append(curRow)
        }
        rows = rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let first = rows.first else { return ListTable(headers: [], rows: []) }
        let headers = first.map { $0.trimmingCharacters(in: .whitespaces) }
        let dataRows = rows.dropFirst().map { row in row.map { $0.trimmingCharacters(in: .whitespaces) } }
        return ListTable(headers: headers, rows: dataRows)
    }

    /// 表格转字典行（列名 → 值；表头为空用 "列N"）。
    public static func records(_ table: ListTable) -> [[String: String]] {
        let headers = table.headers.enumerated().map { idx, h in h.isEmpty ? "列\(idx + 1)" : h }
        return table.rows.map { row in
            var d: [String: String] = [:]
            for (i, h) in headers.enumerated() where i < row.count { d[h] = row[i] }
            return d
        }
    }

    // MARK: - 匹配与计划

    /// 生成改名计划。
    public static func plan(files: [URL], table: ListTable, options: Options,
                            password: String? = nil, progress: ProgressHandler? = nil) throws -> [RenamePlanItem] {
        var rows = records(table)
        // 按指定列排序（如日期/编号列）
        if let sortCol = options.sortByColumn, !sortCol.isEmpty {
            let colIdx = normalized(sortCol, in: table.headers)
            let header = colIdx >= 0 && colIdx < table.headers.count ? table.headers[colIdx] : sortCol
            rows.sort { a, b in
                let av = a[header] ?? a.first { $0.key == sortCol }?.value ?? ""
                let bv = b[header] ?? b.first { $0.key == sortCol }?.value ?? ""
                return av.localizedStandardCompare(bv) == .orderedAscending
            }
        }
        // 文件名自然排序
        let sortedFiles = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var items: [RenamePlanItem] = []
        var seenTargets = Set<String>()
        // 预先加载文件扩展名等
        // 分组编号：按分组列在每个分组内维护独立计数，并写入 {分组序号} / {组内序号}
        var groupCounters: [String: Int] = [:]
        var groupOrder: [String] = []
        func makeItem(file: URL, matchedRow: [String: String]?, index: Int, reasonExtra: String = "") -> RenamePlanItem {
            let base = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension
            var fields = matchedRow ?? [:]
            var effectiveIndex = index
            if let groupCol = options.groupByColumn, !groupCol.isEmpty {
                let g = fields[groupCol] ?? ""
                if let existing = groupCounters[g] {
                    groupCounters[g] = existing + 1
                    effectiveIndex = existing + 1
                } else {
                    groupCounters[g] = 1
                    groupOrder.append(g)
                    effectiveIndex = 1
                }
                fields["分组序号"] = String(groupOrder.firstIndex(of: g).map { $0 + 1 } ?? 1)
                fields["组内序号"] = String(effectiveIndex)
            }
            let newBase = FileNameTemplate.makeBaseName(template: options.template, fields: fields,
                                                        originalBaseName: base, index: effectiveIndex,
                                                        maxBytes: options.maxNameBytes)
            let newName = ext.isEmpty ? newBase : "\(newBase).\(ext)"
            let dir = file.deletingLastPathComponent()
            var target = dir.appendingPathComponent(newName)
            var conflict = false
            var reasons: [String] = []
            if reasonExtra.isEmpty == false { reasons.append(reasonExtra) }
            if matchedRow == nil { reasons.append("未匹配到清单行（待确认）") }
            if target.standardizedFileURL == file.standardizedFileURL {
                conflict = true; reasons.append("新名称与原名称相同")
            } else if seenTargets.contains(target.standardizedFileURL.path) || FileManager.default.fileExists(atPath: target.path) {
                if options.conflictPolicy == .appendSuffix {
                    var n = 2
                    while true {
                        let candidate = dir.appendingPathComponent("\(newBase)-\(n).\(ext)")
                        if !FileManager.default.fileExists(atPath: candidate.path) && !seenTargets.contains(candidate.standardizedFileURL.path) {
                            target = candidate; break
                        }
                        n += 1
                    }
                    reasons.append("重名已自动追加序号")
                } else {
                    conflict = true; reasons.append("目标名称已存在（冲突，跳过）")
                }
            }
            seenTargets.insert(target.standardizedFileURL.path)
            let skipped = matchedRow == nil || conflict
            return RenamePlanItem(id: UUID(), originalURL: file, originalName: file.lastPathComponent,
                                  newName: target.lastPathComponent, newURL: target,
                                  missingFields: matchedRow == nil ? ["清单匹配"] : [],
                                  conflict: conflict, skipped: skipped,
                                  reason: reasons.joined(separator: "；"),
                                  fieldSummary: (matchedRow ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "),
                                  extraction: nil)
        }
        switch options.matchMode {
        case .order:
            if rows.isEmpty { throw PDFEngineError.invalidSelection("清单为空") }
            // 顺序一一对应：按清单行顺序，第 N 行 ↔ 第 N 个文件（文件自然排序）
            for (i, file) in sortedFiles.enumerated() {
                let row: [String: String]? = i < rows.count ? rows[i] : nil
                items.append(makeItem(file: file, matchedRow: row, index: i + 1,
                                      reasonExtra: row == nil ? "清单行数不足（文件多于清单）" : ""))
                progress?(Double(i + 1) / Double(max(1, sortedFiles.count)))
            }
            // 清单多出的行在结果中提示（不产生文件项）
        case .key:
            let keyCol = options.keyColumn ?? table.headers.first ?? ""
            guard !keyCol.isEmpty else { throw PDFEngineError.invalidSelection("请指定清单用于匹配的列（--key-col）") }
            let keyIndex = normalized(keyCol, in: table.headers)
            let keyHeader = keyIndex >= 0 && keyIndex < table.headers.count ? table.headers[keyIndex] : keyCol
            let rowKeys = rows.map { row -> String in
                let key = row[keyHeader] ?? (row.first { $0.key == keyCol }?.value ?? "")
                return normalizeKey(key)
            }
            for (i, file) in sortedFiles.enumerated() {
                let base = file.deletingPathExtension().lastPathComponent
                let normFile = normalizeKey(base)
                // 精确 / 忽略空白大小写数字前导零的包含匹配
                var found: [String: String]? = nil
                if let idx = rowKeys.firstIndex(where: { $0 == normFile }) { found = rows[idx] }
                else if let idx = rowKeys.firstIndex(where: { !$0.isEmpty && (normFile.contains($0) || $0.contains(normFile)) }) { found = rows[idx] }
                items.append(makeItem(file: file, matchedRow: found, index: i + 1))
                progress?(Double(i + 1) / Double(max(1, sortedFiles.count)))
            }
        case .field:
            // 从文件内容提取字段值，与清单某列匹配
            let fieldCol = options.fieldColumn ?? options.ruleSet.rules.first?.name ?? "发票号码"
            let colIndex = normalized(fieldCol, in: table.headers)
            let colHeader = colIndex >= 0 && colIndex < table.headers.count ? table.headers[colIndex] : fieldCol
            var rowMap: [String: [String: String]] = [:]
            for row in rows {
                let v = row[colHeader] ?? (row.first { $0.key == fieldCol }?.value ?? "")
                let k = normalizeKey(v)
                if !k.isEmpty { rowMap[k] = row }
            }
            for (i, file) in sortedFiles.enumerated() {
                let extraction = try? ContentFieldExtractor.extract(url: file, rules: options.ruleSet.rules,
                                                                    password: password, allowOCRFallback: options.allowOCR)
                var found: [String: String]? = nil
                if let ext = extraction?.fields[options.fieldName]?.value {
                    found = rowMap[normalizeKey(ext)]
                }
                items.append(makeItem(file: file, matchedRow: found, index: i + 1))
                progress?(Double(i + 1) / Double(max(1, sortedFiles.count)))
            }
        }
        progress?(1.0)
        return items
    }

    static func normalized(_ column: String, in headers: [String]) -> Int {
        if let i = headers.firstIndex(of: column) { return i }
        if let i = headers.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == column.lowercased() }) { return i }
        // 表头可能为空，按「列N」形式
        if let n = Int(column), n >= 1, n <= headers.count { return n - 1 }
        return -1
    }

    /// 规范化匹配键：去空白、忽略大小写、去掉数字前导零。
    public static func normalizeKey(_ s: String) -> String {
        let lower = s.lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
        // 去掉前导零的数字段（如 00123 → 123）
        var out = ""
        var buf = ""
        for ch in lower {
            if ch.isNumber { buf.append(ch) }
            else {
                if !buf.isEmpty {
                    let stripped = String(buf.drop(while: { $0 == "0" }))
                    out += stripped.isEmpty ? "0" : stripped
                    buf = ""
                }
                out.append(ch)
            }
        }
        if !buf.isEmpty {
            let stripped = String(buf.drop(while: { $0 == "0" }))
            out += stripped.isEmpty ? "0" : stripped
        }
        return out
    }

    /// 序号编号模板辅助：按日期排序后编号等可用模板占位符 `{序号:3}` 与清单列。
    public static func exportMappingCSV(items: [RenamePlanItem]) -> String {
        RenameEngine.exportMappingCSV(items: items)
    }
}
