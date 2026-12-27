// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit

// MARK: - 模板引擎

/// 文件名模板引擎：支持 `{字段名}`、`{原文件名}`、`{序号}`、`{序号:3}`（补零）、`{日期:yyyyMMdd}`、`{ext}`。
public enum FileNameTemplate {

    /// 渲染模板。
    /// - Parameters:
    ///   - template: 如 `{发票号码}_{开票日期:yyyyMMdd}_{序号:3}`
    ///   - fields: 字段名 → 值
    ///   - originalBaseName: 原文件名（不含扩展名）
    ///   - index: 序号（1-based）
    public static func render(template: String, fields: [String: String],
                              originalBaseName: String = "", index: Int = 1) -> String {
        var out = template
        out = out.replacingOccurrences(of: "{原文件名}", with: originalBaseName)
        out = out.replacingOccurrences(of: "{original}", with: originalBaseName)
        // `{字段名:格式}` 与 `{字段名}`
        let pattern = #"\{([^{}:]+)(?::([^{}]+))?\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = out as NSString
        let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            let name = ns.substring(with: m.range(at: 1))
            let format = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let replacement: String
            if name == "序号" || name.lowercased() == "index" || name == "n" {
                let width = Int(format ?? "") ?? 0
                replacement = String(format: "%0\(max(1, width))d", index)
            } else {
                let raw = fields[name] ?? ""
                if let fmt = format, name.contains("日期") || name.contains("日期") || name == "date" {
                    replacement = formatDate(raw, format: fmt)
                } else if let fmt = format, let width = Int(fmt) {
                    // 数字补零
                    replacement = String(format: "%0\(max(1, width))d", Int(raw) ?? index)
                } else {
                    replacement = raw
                }
            }
            out = (out as NSString).replacingCharacters(in: m.range, with: replacement)
        }
        return out
    }

    /// 把日期文本转为指定格式（支持 `yyyyMMdd` / `yyyy-MM-dd` / `yyyy年MM月dd日` 输入）。
    public static func formatDate(_ raw: String, format: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-").replacingOccurrences(of: "日", with: "")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: " ", with: "")
        let parts = cleaned.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return raw }
        var comps = DateComponents()
        comps.year = parts[0]; comps.month = parts[1]; comps.day = parts[2]
        guard let date = Calendar(identifier: .gregorian).date(from: comps) else { return raw }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: date)
    }

    /// 清洗非法字符：`/ \ : * ? " < > |` 与控制字符全部替换为 `-`（或自定义字符），并压缩空白/首尾点号。
    public static func sanitizeFileName(_ name: String, replacement: String = "-") -> String {
        var out = ""
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t\0")
        for scalar in name.unicodeScalars {
            if illegal.contains(scalar) || scalar.value < 0x20 {
                out.append(replacement)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        // 合并连续替换符
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix(".") { out.removeFirst() }
        while out.hasSuffix(".") || out.hasSuffix(" ") || out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty { out = "未命名" }
        return out
    }

    /// 按 UTF-8 字节截断文件名主干，保证不超过 maxBytes（中文按 3 字节计），不截断多字节字符。
    public static func truncate(_ name: String, maxBytes: Int = 200) -> String {
        guard maxBytes > 0 else { return "" }
        var out = ""
        var bytes = 0
        for ch in name {
            let s = String(ch)
            let b = s.utf8.count
            if bytes + b > maxBytes { break }
            out.append(ch)
            bytes += b
        }
        return out.isEmpty ? String(name.prefix(1)) : out
    }

    /// 完整生成新文件名主干（含清洗与长度截断，不含扩展名）。
    public static func makeBaseName(template: String, fields: [String: String], originalBaseName: String,
                                    index: Int, maxBytes: Int = 200) -> String {
        let rendered = render(template: template, fields: fields, originalBaseName: originalBaseName, index: index)
        return truncate(sanitizeFileName(rendered), maxBytes: maxBytes)
    }
}

// MARK: - 重命名模型

/// 重命名冲突处理策略。
public enum RenameConflictPolicy: String, Codable, Sendable, CaseIterable {
    case appendSuffix   // 重名追加 -2 / -3
    case skip           // 冲突标记并跳过
    public var displayName: String { self == .appendSuffix ? "重名自动追加 -2/-3" : "冲突跳过不重命名" }
}

/// 单个文件的重命名计划项。
public struct RenamePlanItem: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var originalURL: URL
    public var originalName: String
    public var newName: String
    public var newURL: URL
    /// 缺失字段（非空 → 待确认，不自动改名）
    public var missingFields: [String]
    /// 是否冲突（与其它计划项或磁盘已有文件重名）
    public var conflict: Bool
    /// 是否跳过（用户勾选或字段缺失/冲突）
    public var skipped: Bool
    /// 跳过/待确认原因
    public var reason: String
    /// 字段来源摘要（字段=值）
    public var fieldSummary: String
    public var extraction: DocumentFieldExtraction?

    public var isReady: Bool { !skipped && missingFields.isEmpty && !conflict && originalURL != newURL }
}

/// 重命名执行结果项。
public struct RenameResultItem: Codable, Sendable, Equatable {
    public var originalPath: String
    public var newPath: String
    public var success: Bool
    public var error: String?
    public init(originalPath: String, newPath: String, success: Bool, error: String? = nil) {
        self.originalPath = originalPath
        self.newPath = newPath
        self.success = success
        self.error = error
    }
}

/// 重命名日志（JSON 持久化，用于撤销）。
public struct RenameLogEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var items: [RenameResultItem]
    public init(id: UUID = UUID(), timestamp: Date = Date(), items: [RenameResultItem]) {
        self.id = id
        self.timestamp = timestamp
        self.items = items
    }
}

/// 撤销结果。
public struct RenameUndoResult: Sendable {
    public var restored: Int
    public var failed: [String]
}

// MARK: - 重命名引擎

/// 批量重命名引擎：内容字段抽取 → 模板渲染 → 冲突/缺失检查 → 预览 → 执行（只改文件名不改内容）→ 日志 → 撤销。
/// #2 与 #18 共用。
public enum RenameEngine {

    public struct PreviewOptions: Sendable {
        public var ruleSet: FieldRuleSet
        public var template: String
        public var conflictPolicy: RenameConflictPolicy
        /// 自定义正则字段（追加到规则集）
        public var customRules: [FieldRule]
        public var allowOCRFallback: Bool
        public var maxNameBytes: Int
        public init(ruleSet: FieldRuleSet = .invoice, template: String = "{发票号码}_{开票日期:yyyyMMdd}",
                    conflictPolicy: RenameConflictPolicy = .appendSuffix, customRules: [FieldRule] = [],
                    allowOCRFallback: Bool = true, maxNameBytes: Int = 200) {
            self.ruleSet = ruleSet
            self.template = template
            self.conflictPolicy = conflictPolicy
            self.customRules = customRules
            self.allowOCRFallback = allowOCRFallback
            self.maxNameBytes = maxNameBytes
        }
    }

    /// 生成重命名预览计划（不修改任何文件）。
    public static func plan(urls: [URL], options: PreviewOptions, password: String? = nil,
                            progress: ProgressHandler? = nil) throws -> [RenamePlanItem] {
        let rules = options.ruleSet.rules + options.customRules
        var items: [RenamePlanItem] = []
        var seenTargets = Set<String>()
        for (i, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            var extraction: DocumentFieldExtraction?
            var missing: [String] = []
            var summary = ""
            do {
                let result = try ContentFieldExtractor.extract(url: url, rules: rules, password: password,
                                                               allowOCRFallback: options.allowOCRFallback) { p in
                    progress?((Double(i) + p) / Double(max(1, urls.count)))
                }
                extraction = result
                if !result.isComplete {
                    missing = result.missingFields
                    // 自然语言兜底：把缺失字段尽量补上（但置信度较低仍视为待确认？此处按规则缺失直接待确认）
                }
                summary = result.fields.values.sorted { $0.name < $1.name }
                    .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            } catch {
                missing = rules.filter { $0.required }.map { $0.name }
                summary = "读取失败：\(error.localizedDescription)"
            }
            let newBase = FileNameTemplate.makeBaseName(template: options.template,
                                                        fields: extraction?.valuesByName ?? [:],
                                                        originalBaseName: base, index: i + 1,
                                                        maxBytes: options.maxNameBytes)
            let newName = ext.isEmpty ? newBase : "\(newBase).\(ext)"
            let dir = url.deletingLastPathComponent()
            var target = dir.appendingPathComponent(newName)
            var conflict = false
            var reasonParts: [String] = []
            if !missing.isEmpty {
                reasonParts.append("缺少字段：\(missing.joined(separator: "、"))（待确认）")
            }
            if target.standardizedFileURL == url.standardizedFileURL {
                conflict = true
                reasonParts.append("新名称与原名称相同")
            } else if seenTargets.contains(target.standardizedFileURL.path) ||
                        (FileManager.default.fileExists(atPath: target.path)) {
                if options.conflictPolicy == .appendSuffix {
                    var n = 2
                    while true {
                        let candidateBase = "\(newBase)-\(n)"
                        let candidate = dir.appendingPathComponent("\(candidateBase).\(ext)")
                        if !FileManager.default.fileExists(atPath: candidate.path) && !seenTargets.contains(candidate.standardizedFileURL.path) {
                            target = candidate
                            break
                        }
                        n += 1
                    }
                    reasonParts.append("重名已自动追加序号")
                } else {
                    conflict = true
                    reasonParts.append("目标名称已存在（冲突，跳过）")
                }
            }
            seenTargets.insert(target.standardizedFileURL.path)
            let skipped = !missing.isEmpty || conflict
            items.append(RenamePlanItem(id: UUID(), originalURL: url, originalName: url.lastPathComponent,
                                        newName: target.lastPathComponent, newURL: target,
                                        missingFields: missing, conflict: conflict, skipped: skipped,
                                        reason: reasonParts.joined(separator: "；"), fieldSummary: summary,
                                        extraction: extraction))
        }
        progress?(1.0)
        return items
    }

    /// 试运行：返回将改名的列表（不修改任何文件）。
    public static func dryRun(urls: [URL], options: PreviewOptions, password: String? = nil,
                              progress: ProgressHandler? = nil) throws -> [(from: URL, to: URL, ready: Bool)] {
        let items = try plan(urls: urls, options: options, password: password, progress: progress)
        return items.map { ($0.originalURL, $0.newURL, $0.isReady) }
    }

    /// 执行重命名（仅 `FileManager.moveItem`，不修改文件内容与时间信息；失败继续并汇总）。
    /// 写入撤销日志到 `logDirectory`（默认 `~/Library/Application Support/GerbeePDF/rename-log/`）。
    @discardableResult
    public static func apply(items: [RenamePlanItem], logDirectory: URL? = nil,
                             progress: ProgressHandler? = nil) -> (results: [RenameResultItem], logEntry: RenameLogEntry) {
        let fm = FileManager.default
        var results: [RenameResultItem] = []
        let candidates = items.filter { !$0.skipped && $0.missingFields.isEmpty && !$0.conflict && $0.originalURL != $0.newURL }
        for (i, item) in candidates.enumerated() {
            // 重新检查目标是否被占用（执行前状态可能变化）
            var target = item.newURL
            if fm.fileExists(atPath: target.path) {
                let dir = target.deletingLastPathComponent()
                let base = target.deletingPathExtension().lastPathComponent
                let ext = target.pathExtension
                var n = 2
                while true {
                    let candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
                    if !fm.fileExists(atPath: candidate.path) { target = candidate; break }
                    n += 1
                }
            }
            do {
                try fm.moveItem(at: item.originalURL, to: target)
                results.append(RenameResultItem(originalPath: item.originalURL.path, newPath: target.path, success: true))
            } catch {
                results.append(RenameResultItem(originalPath: item.originalURL.path, newPath: target.path,
                                                success: false, error: error.localizedDescription))
            }
            progress?(Double(i + 1) / Double(max(1, candidates.count)))
        }
        let entry = RenameLogEntry(items: results)
        if !results.contains(where: { $0.success }) == false {
            try? saveLog(entry, directory: logDirectory)
        }
        return (results, entry)
    }

    public static func defaultLogDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("GerbeePDF/rename-log", isDirectory: true)
    }

    public static func saveLog(_ entry: RenameLogEntry, directory: URL?) throws {
        let dir = directory ?? defaultLogDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = ISO8601DateFormatter().string(from: entry.timestamp).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("rename-\(f)-\(entry.id.uuidString.prefix(8)).json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(entry).write(to: url, options: .atomic)
    }

    public static func latestLog(directory: URL? = nil) -> RenameLogEntry? {
        let dir = directory ?? defaultLogDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let sorted = files.filter { $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
                      ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        guard let latest = sorted.first, let data = try? Data(contentsOf: latest) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(RenameLogEntry.self, from: data)
    }

    /// 撤销上次重命名（按日志逆序 moveItem 回原路径）；成功后删除该日志文件。
    @discardableResult
    public static func undoLast(directory: URL? = nil) -> RenameUndoResult {
        let dir = directory ?? defaultLogDirectory()
        guard let entry = latestLog(directory: dir) else { return RenameUndoResult(restored: 0, failed: ["没有可撤销的重命名记录"]) }
        var restored = 0
        var failed: [String] = []
        for item in entry.items.reversed() where item.success {
            let fm = FileManager.default
            guard fm.fileExists(atPath: item.newPath) else {
                failed.append("\(URL(fileURLWithPath: item.newPath).lastPathComponent)（文件已不存在）")
                continue
            }
            guard !fm.fileExists(atPath: item.originalPath) else {
                failed.append("\(URL(fileURLWithPath: item.originalPath).lastPathComponent)（原路径已有同名文件）")
                continue
            }
            do {
                try fm.moveItem(atPath: item.newPath, toPath: item.originalPath)
                restored += 1
            } catch {
                failed.append("\(URL(fileURLWithPath: item.newPath).lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if failed.isEmpty {
            // 删除已消费的日志（只删最新一条）
            if let latest = latestLogFile(directory: dir) { try? FileManager.default.removeItem(at: latest) }
        }
        return RenameUndoResult(restored: restored, failed: failed)
    }

    private static func latestLogFile(directory: URL) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        return files.filter { $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
                      ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .first
    }

    /// 导出改名对照表 CSV（UTF-8 BOM，Excel 兼容中文）。
    public static func exportMappingCSV(items: [RenamePlanItem]) -> String {
        var lines = ["原名,新名,状态,缺失字段,字段来源,原因"]
        for it in items {
            let status: String
            if it.isReady { status = "待执行" }
            else if !it.missingFields.isEmpty { status = "待确认" }
            else if it.conflict { status = "冲突" }
            else { status = "跳过" }
            lines.append([it.originalName, it.newName, status, it.missingFields.joined(separator: "|"),
                          it.fieldSummary, it.reason].map(csvEscape).joined(separator: ","))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n")
    }

    static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}
