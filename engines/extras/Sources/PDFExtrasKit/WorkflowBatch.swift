// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit

/// #10 批量工作流模型与持久化：Workflow 定义（名称、步骤、输出策略）、内置模板、JSON 读写。
public struct WorkflowDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var steps: [PDFWorkflowRunner.Step]
    public var outputNaming: OutputNamingPolicy
    public var continueOnError: Bool
    public var maxConcurrency: Int

    public enum OutputNamingPolicy: String, Codable, Sendable, CaseIterable {
        case keep          // 原文件名
        case suffix        // 原文件名-处理
        case overwrite     // 允许覆盖
        public var displayName: String {
            switch self {
            case .keep: return "保持原名"
            case .suffix: return "追加 -处理 后缀"
            case .overwrite: return "覆盖同名文件"
            }
        }
    }

    public init(id: UUID = UUID(), name: String, steps: [PDFWorkflowRunner.Step],
                outputNaming: OutputNamingPolicy = .suffix, continueOnError: Bool = true,
                maxConcurrency: Int = 1) {
        self.id = id; self.name = name; self.steps = steps
        self.outputNaming = outputNaming; self.continueOnError = continueOnError
        self.maxConcurrency = max(1, maxConcurrency)
    }

    /// 内置模板（发票归档 / 合同脱敏 / 扫描件转可搜索）。
    public static let builtInTemplates: [WorkflowDefinition] = [
        WorkflowDefinition(name: "发票归档（OCR → 提取字段 → 重命名 → 压缩）", steps: [
            .ocr,
            .extractFields(ruleID: "invoice", format: "json"),
            .rename(ruleID: "invoice", template: "{发票号码}_{开票日期:yyyyMMdd}", conflict: "suffix"),
            .compress(preset: .balanced, targetBytes: nil),
        ], outputNaming: .suffix, continueOnError: true),
        WorkflowDefinition(name: "合同脱敏（涂黑 → 拍平 → 改属性）", steps: [
            .redact(page: 1, rect: "40,700,200,40"),
            .flatten,
            .setMetadata(title: "已脱敏", author: "", subject: "", keywords: "脱敏"),
        ], outputNaming: .suffix),
        WorkflowDefinition(name: "扫描件转可搜索并压缩", steps: [
            .ocr,
            .compress(preset: .strong, targetBytes: nil),
        ], outputNaming: .suffix),
        WorkflowDefinition(name: "印前转曲 + 出血检查（转曲）", steps: [
            .outline(missingFont: "approx"),
        ], outputNaming: .suffix),
    ]
}

/// 工作流存储：`~/Library/Application Support/GerbeePDF/Workflows/*.json`。
public enum WorkflowStore {
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("GerbeePDF/Workflows", isDirectory: true)
    }

    public static func save(_ workflow: WorkflowDefinition, directory: URL? = nil) throws {
        let dir = directory ?? defaultDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(workflow)
        let safeName = workflow.name.replacingOccurrences(of: "/", with: "-")
        try data.write(to: dir.appendingPathComponent("\(safeName)-\(workflow.id.uuidString.prefix(8)).json"), options: .atomic)
    }

    public static func loadAll(directory: URL? = nil) -> [WorkflowDefinition] {
        let dir = directory ?? defaultDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let dec = JSONDecoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { try? dec.decode(WorkflowDefinition.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name < $1.name }
    }

    public static func exportJSON(_ workflow: WorkflowDefinition) throws -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(workflow)
    }

    public static func importJSON(_ data: Data) throws -> WorkflowDefinition {
        try JSONDecoder().decode(WorkflowDefinition.self, from: data)
    }
}

/// 批处理事件与结果。
public struct WorkflowRunEvent: Sendable {
    public enum Kind: Sendable {
        case fileStarted(index: Int, total: Int, file: URL)
        case stepStarted(file: URL, stepIndex: Int, stepTitle: String)
        case fileFinished(index: Int, result: WorkflowFileOutcome)
        case finished(summary: WorkflowBatchSummary)
    }
    public var kind: Kind
    public var progress: Double
    public init(kind: Kind, progress: Double) { self.kind = kind; self.progress = progress }
}

public struct WorkflowFileOutcome: Codable, Sendable, Equatable {
    public var inputPath: String
    public var outputPath: String?
    public var success: Bool
    public var error: String?
    public var duration: TimeInterval
    public var producedFiles: [String]
    public var log: [String]
    public var attempts: Int
    public init(inputPath: String, outputPath: String? = nil, success: Bool, error: String? = nil,
                duration: TimeInterval = 0, producedFiles: [String] = [], log: [String] = [], attempts: Int = 1) {
        self.inputPath = inputPath; self.outputPath = outputPath; self.success = success; self.error = error
        self.duration = duration; self.producedFiles = producedFiles; self.log = log; self.attempts = attempts
    }
}

public struct WorkflowBatchSummary: Codable, Sendable, Equatable {
    public var total: Int
    public var succeeded: Int
    public var failed: Int
    public var cancelled: Bool
    public var duration: TimeInterval
    public var outcomes: [WorkflowFileOutcome]
    public init(total: Int, succeeded: Int, failed: Int, cancelled: Bool, duration: TimeInterval, outcomes: [WorkflowFileOutcome]) {
        self.total = total; self.succeeded = succeeded; self.failed = failed
        self.cancelled = cancelled; self.duration = duration; self.outcomes = outcomes
    }

    /// 导出 CSV 报告（UTF-8 BOM）。
    public func csvReport() -> String {
        var lines = ["\u{FEFF}输入文件,状态,输出文件,耗时秒,尝试次数,错误"]
        for o in outcomes {
            let status = o.success ? "成功" : "失败"
            lines.append([URL(fileURLWithPath: o.inputPath).lastPathComponent, status, o.outputPath ?? "", String(format: "%.2f", o.duration), "\(o.attempts)", o.error ?? ""].map(csv).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    public func jsonReport() -> String {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private func csv(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}

/// 批量工作流运行器（#10）：多文件/文件夹批处理、失败策略、单文件重试、dry-run、取消、并发。
public enum WorkflowBatchRunner {

    public struct RunOptions: Sendable {
        public var outputDirectory: URL
        public var naming: WorkflowDefinition.OutputNamingPolicy
        public var continueOnError: Bool
        public var retryFailedOnce: Bool
        public var maxConcurrency: Int
        public var dryRun: Bool
        public var password: String?
        /// 并发调度预占的唯一输出路径（仅内部使用）。
        public var reservedOutput: URL?
        public init(outputDirectory: URL, naming: WorkflowDefinition.OutputNamingPolicy = .suffix,
                    continueOnError: Bool = true, retryFailedOnce: Bool = false,
                    maxConcurrency: Int = 1, dryRun: Bool = false, password: String? = nil) {
            self.outputDirectory = outputDirectory
            self.naming = naming
            self.continueOnError = continueOnError
            self.retryFailedOnce = retryFailedOnce
            self.maxConcurrency = max(1, maxConcurrency)
            self.dryRun = dryRun
            self.password = password
            self.reservedOutput = nil
        }
    }

    /// 收集文件夹内所有 PDF（自然排序；可选递归）。
    public static func collectInputs(paths: [URL], recursive: Bool = false) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for p in paths {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p.path, isDirectory: &isDir), isDir.boolValue {
                if recursive {
                    let enumerator = fm.enumerator(at: p, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                    while let f = enumerator?.nextObject() as? URL {
                        if f.pathExtension.lowercased() == "pdf" { out.append(f) }
                    }
                } else {
                    let contents = (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
                    out.append(contentsOf: contents.filter { $0.pathExtension.lowercased() == "pdf" })
                }
            } else {
                out.append(p)
            }
        }
        return out.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 生成 dry-run 计划（不写任何文件）：每个文件将执行哪些步骤、输出到哪里。
    public static func dryRunPlan(inputs: [URL], workflow: WorkflowDefinition, options: RunOptions) -> [String] {
        var lines: [String] = []
        lines.append("工作流：\(workflow.name)（\(workflow.steps.count) 步）")
        for (i, step) in workflow.steps.enumerated() {
            lines.append("  步骤 \(i + 1)：\(step.title)")
        }
        lines.append("输出目录：\(options.outputDirectory.path)（命名：\(options.naming.displayName)）")
        for input in inputs {
            let out = outputURL(for: input, options: options)
            lines.append("  [将处理] \(input.lastPathComponent) → \(out.lastPathComponent)")
        }
        lines.append("试运行：不会修改或生成任何文件")
        return lines
    }

    public static func outputURL(for input: URL, options: RunOptions) -> URL {
        let base = input.deletingPathExtension().lastPathComponent
        let ext = input.pathExtension.isEmpty ? "pdf" : input.pathExtension
        switch options.naming {
        case .keep:
            if FileManager.default.fileExists(atPath: options.outputDirectory.appendingPathComponent("\(base).\(ext)").path) {
                return PDFDocumentService.uniqueFileURL(directory: options.outputDirectory, baseName: base, ext: ext)
            }
            return options.outputDirectory.appendingPathComponent("\(base).\(ext)")
        case .suffix:
            return PDFDocumentService.uniqueFileURL(directory: options.outputDirectory, baseName: base + "-处理", ext: ext)
        case .overwrite:
            return options.outputDirectory.appendingPathComponent("\(base).\(ext)")
        }
    }

    /// 同步批量运行（CLI 与简单 UI 用）；`isCancelled` 回调可随时中断。
    @discardableResult
    public static func run(inputs: [URL], workflow: WorkflowDefinition, options: RunOptions,
                           isCancelled: (() -> Bool)? = nil,
                           onEvent: ((WorkflowRunEvent) -> Void)? = nil) -> WorkflowBatchSummary {
        let started = Date()
        let fm = FileManager.default
        if !options.dryRun {
            try? fm.createDirectory(at: options.outputDirectory, withIntermediateDirectories: true)
        }
        var outcomes: [WorkflowFileOutcome] = []
        var cancelled = false
        let total = inputs.count
        // 并发：串行默认；maxConcurrency > 1 时用并发执行（保持结果顺序按输入）
        if options.maxConcurrency > 1 && options.continueOnError && !options.dryRun {
            let lock = NSLock()
            var resultsByIndex = [WorkflowFileOutcome?](repeating: nil, count: total)
            var cancelFlag = false
            var stopFlag = false
            var completedCount = 0
            var reservedNames = Set<String>()
            let queue = DispatchQueue(label: "gerbee.workflow.batch", attributes: .concurrent)
            let group = DispatchGroup()
            let sem = DispatchSemaphore(value: options.maxConcurrency)
            for (i, input) in inputs.enumerated() {
                if isCancelled?() == true { cancelFlag = true; break }
                lock.lock()
                let shouldStop = stopFlag
                var fileOptions = options
                if !shouldStop && options.naming != .overwrite,
                   let unique = reserveUniqueOutput(for: input, options: options, reserved: &reservedNames) {
                    fileOptions.reservedOutput = unique
                }
                lock.unlock()
                if shouldStop { break }
                sem.wait()
                group.enter()
                queue.async {
                    defer { sem.signal(); group.leave() }
                    if isCancelled?() == true { lock.lock(); cancelFlag = true; lock.unlock(); return }
                    onEvent?(WorkflowRunEvent(kind: .fileStarted(index: i, total: total, file: input), progress: Double(i) / Double(max(1, total))))
                    let outcome = runOne(input: input, workflow: workflow, options: fileOptions)
                    lock.lock()
                    resultsByIndex[i] = outcome
                    completedCount += 1
                    if !outcome.success && !options.continueOnError { stopFlag = true }
                    let currentProgress = Double(completedCount) / Double(max(1, total))
                    lock.unlock()
                    onEvent?(WorkflowRunEvent(kind: .fileFinished(index: i, result: outcome), progress: currentProgress))
                }
            }
            group.wait()
            outcomes = resultsByIndex.compactMap { $0 }
            if cancelFlag { cancelled = true }
        } else {
            for (i, input) in inputs.enumerated() {
                if isCancelled?() == true { cancelled = true; break }
                onEvent?(WorkflowRunEvent(kind: .fileStarted(index: i, total: total, file: input), progress: Double(i) / Double(max(1, total))))
                if options.dryRun {
                    let out = outputURL(for: input, options: options)
                    let outcome = WorkflowFileOutcome(inputPath: input.path, outputPath: out.path, success: true,
                                                      error: nil, duration: 0,
                                                      producedFiles: [], log: ["dry-run：\(workflow.steps.map { $0.title }.joined(separator: " → "))"], attempts: 0)
                    outcomes.append(outcome)
                    onEvent?(WorkflowRunEvent(kind: .fileFinished(index: i, result: outcome), progress: Double(i + 1) / Double(max(1, total))))
                    continue
                }
                let outcome = runOne(input: input, workflow: workflow, options: options)
                outcomes.append(outcome)
                onEvent?(WorkflowRunEvent(kind: .fileFinished(index: i, result: outcome), progress: Double(i + 1) / Double(max(1, total))))
                if !outcome.success && !options.continueOnError { break }
            }
        }
        let succeeded = outcomes.filter { $0.success }.count
        let summary = WorkflowBatchSummary(total: total, succeeded: succeeded, failed: outcomes.count - succeeded,
                                           cancelled: cancelled, duration: Date().timeIntervalSince(started), outcomes: outcomes)
        onEvent?(WorkflowRunEvent(kind: .finished(summary: summary), progress: 1.0))
        return summary
    }

    /// 单文件执行（含重试）。
    public static func runOne(input: URL, workflow: WorkflowDefinition, options: RunOptions) -> WorkflowFileOutcome {
        let started = Date()
        var attempts = 1
        let out = options.reservedOutput ?? outputURL(for: input, options: options)
        if out.standardizedFileURL == input.standardizedFileURL && options.naming != .overwrite {
            // 防止误覆盖原文件
            return WorkflowFileOutcome(inputPath: input.path, outputPath: nil, success: false,
                                       error: "输出路径与原文件相同，已阻止覆盖", duration: 0)
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lastError: String?
        let maxAttempts = options.retryFailedOnce ? 2 : 1
        for attempt in 1...maxAttempts {
            attempts = attempt
            // 始终先写入临时文件，全部步骤成功后再替换到目标；失败只清理临时文件，绝不删除源文件
            let tmpOut = out.deletingLastPathComponent()
                .appendingPathComponent(".gerbee-wf-\(UUID().uuidString).pdf")
            do {
                let r = try PDFWorkflowRunner.run(inputURL: input, outputURL: tmpOut, steps: workflow.steps, password: options.password)
                // 确定实际输出路径：区分 rename（tmpOut 同目录换名）与 move/copy（runner 已把最终文件移到目标目录）。
                var finalPath = out
                let runnerFinal = r.finalURL
                let runnerDir = runnerFinal.deletingLastPathComponent().standardizedFileURL
                let tmpDir = tmpOut.deletingLastPathComponent().standardizedFileURL
                if runnerFinal.standardizedFileURL != out.standardizedFileURL {
                    if runnerDir != tmpDir {
                        // move / copy 终态：沿用 runner 的最终路径（仍在目标目录）
                        finalPath = runnerFinal
                    } else if runnerFinal.lastPathComponent == tmpOut.lastPathComponent || runnerFinal.lastPathComponent.hasPrefix(".gerbee-wf-") {
                        if fm.fileExists(atPath: out.path) { _ = try? fm.removeItem(at: out) }
                        try fm.moveItem(at: runnerFinal, to: out)
                        finalPath = out
                    } else {
                        // rename 终态：用模板名落盘到输出目录（runner 输出的文件可能已被 rename 步骤移动）
                        let target = out.deletingLastPathComponent().appendingPathComponent(runnerFinal.lastPathComponent)
                        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if runnerFinal.standardizedFileURL == target.standardizedFileURL {
                            // runner 的最终文件已经就是目标路径：无需移动
                            finalPath = target
                        } else if fm.fileExists(atPath: runnerFinal.path) {
                            if fm.fileExists(atPath: target.path) { _ = try? fm.removeItem(at: target) }
                            try fm.moveItem(at: runnerFinal, to: target)
                            finalPath = target
                        } else if fm.fileExists(atPath: out.path) {
                            finalPath = out
                        }
                    }
                }
                if fm.fileExists(atPath: tmpOut.path), tmpOut.standardizedFileURL != finalPath.standardizedFileURL {
                    try? fm.removeItem(at: tmpOut)
                }
                return WorkflowFileOutcome(inputPath: input.path, outputPath: finalPath.path, success: true,
                                           error: nil, duration: Date().timeIntervalSince(started),
                                           producedFiles: r.producedFiles.map { $0.path }, log: r.log, attempts: attempt)
            } catch {
                lastError = error.localizedDescription
                if fm.fileExists(atPath: tmpOut.path) { try? fm.removeItem(at: tmpOut) }
            }
        }
        return WorkflowFileOutcome(inputPath: input.path, outputPath: nil, success: false,
                                   error: lastError, duration: Date().timeIntervalSince(started),
                                   producedFiles: [], log: [], attempts: attempts)
    }

    private static func reserveUniqueOutput(for input: URL, options: RunOptions, reserved: inout Set<String>) -> URL? {
        let base = input.deletingPathExtension().lastPathComponent + (options.naming == .suffix ? "-处理" : "")
        let ext = input.pathExtension.isEmpty ? "pdf" : input.pathExtension
        let dir = options.outputDirectory
        var candidate = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while reserved.contains(candidate.standardizedFileURL.path) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
            n += 1
        }
        reserved.insert(candidate.standardizedFileURL.path)
        return candidate
    }

    /// 单文件重试（失败项重新入队执行一次）。
    public static func retry(outcome: WorkflowFileOutcome, workflow: WorkflowDefinition, options: RunOptions) -> WorkflowFileOutcome {
        runOne(input: URL(fileURLWithPath: outcome.inputPath), workflow: workflow, options: options)
    }
}
