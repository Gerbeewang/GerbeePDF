// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #2 & Issue #26 按内文规则/AI 批量重命名面板：
/// - 入口前置（欢迎页「合并多个文件」旁即可直接打开，无需先打开单个 PDF）；
/// - 支持规则提取 / AI 识别（本地 GGUF 或在线 API，API 模式下扫描件直传图片免 OCR）；
/// - 内置 9 套多行业预设，默认发票格式 `{发票类型}-{发票号码}-{销售方名称}-{价税合计}元`；
/// - 默认保存到源目录下新建的「已重命名」子文件夹（可自选目录），保留原文件；亦可切换原地改名（支持撤销）。
struct RenameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var ruleID: String = "invoice"
    @State private var template: String = FieldRuleSet.invoice.defaultTemplate
    @State private var recognitionMode: RenameRecognitionMode = .autoAI
    @State private var aiPreference: AIEnginePreference = AIEnginePreference.loadPreference()
    @State private var customRegex: String = ""
    @State private var customRegexName: String = "自定义"
    @State private var conflictPolicy: RenameConflictPolicy = .appendSuffix
    @State private var allowOCR = true
    @State private var copyToOutputDir = true
    @State private var outputDirectory: URL?
    @State private var items: [RenamePlanItem] = []
    @State private var editableNames: [UUID: String] = [:]
    @State private var included: [UUID: Bool] = [:]
    @State private var planning = false
    @State private var planProgress: Double = 0
    @State private var applying = false
    @State private var resultMessage = ""
    @State private var canUndo = RenameEngine.latestLog() != nil

    private var ruleSets: [FieldRuleSet] { FieldRuleSet.builtIn }
    private var currentRuleSet: FieldRuleSet { ruleSets.first { $0.id == ruleID } ?? .invoice }

    private var placeholderNames: [String] {
        var names = currentRuleSet.rules.map { $0.name }
        if !customRegex.isEmpty { names.append(customRegexName.isEmpty ? "自定义" : customRegexName) }
        names.append(contentsOf: ["原文件名", "序号"])
        return Array(NSOrderedSet(array: names)) as? [String] ?? names
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("批量重命名（AI / 多行业预设）").font(.title2.bold())
            Text("支持发票报销、合同、运单、银行回单、学术论文、医疗单据、工程图纸、HR 档案等预设，自动调用 AI 或规则提取字段；默认保存到新建「已重命名」子文件夹保留原文件。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("添加文件夹…") { pickFolder() }.buttonStyle(.borderedProminent)
                Button("添加文件…") { pickFiles() }
                Text(files.isEmpty ? "未选择文件" : "已选 \(files.count) 个文件").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("撤销上次原地重命名") { undo() }.disabled(!canUndo).controlSize(.small)
            }
            HStack(spacing: 10) {
                Text("场景预设")
                Picker("", selection: $ruleID) {
                    ForEach(ruleSets, id: \.id) { Text($0.displayName).tag($0.id) }
                }.labelsHidden().frame(width: 210)
                .onChange(of: ruleID) { _, newID in
                    if let rs = ruleSets.first(where: { $0.id == newID }) {
                        template = rs.defaultTemplate
                    }
                }
                Text("识别方式")
                Picker("", selection: $recognitionMode) {
                    ForEach(RenameRecognitionMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 190)
                if recognitionMode != .ruleOnly {
                    Picker("", selection: $aiPreference) {
                        ForEach(AIEnginePreference.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 110)
                }
            }.font(.callout)
            HStack(spacing: 10) {
                Text("冲突")
                Picker("", selection: $conflictPolicy) {
                    ForEach(RenameConflictPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 170)
                Toggle("扫描件 OCR 兜底", isOn: $allowOCR)
                Spacer()
                Toggle("保存到指定文件夹（保留原文件）", isOn: $copyToOutputDir)
            }.font(.callout)
            if copyToOutputDir {
                HStack {
                    Text("保存位置")
                    Text(outputDirectory?.path ?? "选择文件/文件夹后默认新建「已重命名」子目录")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("更改…") { pickOutputDirectory() }.controlSize(.small)
                }.font(.callout)
            }
            HStack {
                Text("自定义正则")
                TextField("字段名", text: $customRegexName).frame(width: 80)
                Text("=")
                TextField("正则（可带捕获组）", text: $customRegex).frame(width: 180)
            }.font(.callout)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("命名模板")
                    TextField(FieldRuleSet.invoice.defaultTemplate, text: $template).textFieldStyle(.roundedBorder)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(placeholderNames, id: \.self) { name in
                            Button("{\(name)}") { template += "{\(name)}" }.controlSize(.mini)
                        }
                        Button("{日期:yyyyMMdd}") { template += "{日期:yyyyMMdd}" }.controlSize(.mini)
                        Button("{序号:3}") { template += "{序号:3}" }.controlSize(.mini)
                    }
                }
            }.font(.callout)
            HStack {
                Button("生成预览") { generatePlan() }.disabled(files.isEmpty || planning || applying)
                if planning {
                    ProgressView(value: planProgress).frame(width: 90).controlSize(.small)
                    Text("\(Int(planProgress * 100))%").font(.caption2).foregroundStyle(.secondary)
                }
                if !items.isEmpty {
                    Text("就绪 \(items.filter { isIncluded($0) && $0.missingFields.isEmpty && !$0.conflict }.count) / \(items.count)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !resultMessage.isEmpty { Text(resultMessage).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Button("取消") { dismiss() }
                Button(copyToOutputDir ? "导出重命名副本" : "执行原地重命名") { applyPlan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(items.isEmpty || applying || items.filter { isIncluded($0) && $0.missingFields.isEmpty && !$0.conflict }.isEmpty)
            }
            if items.isEmpty {
                Text("点击「生成预览」查看「原名 → 新名」对照表；缺失字段的文件会标记「待确认」不会自动处理，也可直接手改新名。")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(items) {
                    TableColumn("") { item in
                        Toggle("", isOn: Binding(
                            get: { included[item.id] ?? item.isReady },
                            set: { included[item.id] = $0 }))
                            .labelsHidden()
                            .disabled(item.conflict)
                    }.width(28)
                    TableColumn("原名") { item in
                        Text(item.originalName).font(.caption).lineLimit(1)
                    }
                    TableColumn("新名") { item in
                        TextField("", text: Binding(
                            get: { editableNames[item.id] ?? item.newName },
                            set: { editableNames[item.id] = $0 }))
                            .textFieldStyle(.plain).font(.caption)
                    }
                    TableColumn("状态") { item in
                        Text(statusText(item))
                            .font(.caption2)
                            .foregroundStyle(item.missingFields.isEmpty ? (item.conflict ? .orange : .green) : .red)
                    }.width(56)
                    TableColumn("字段来源") { item in
                        Text(item.fieldSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    TableColumn("置信度") { item in
                        let conf = item.extraction?.fields.values.map { $0.confidence }.min() ?? 0
                        Text(String(format: "%.0f%%", conf * 100)).font(.caption2).foregroundStyle(.secondary)
                    }.width(44)
                }.frame(minHeight: 220)
            }
        }.padding(22).frame(width: 880, height: 680)
        .onAppear {
            if files.isEmpty, !state.pendingRenameURLs.isEmpty {
                files = state.pendingRenameURLs
                state.pendingRenameURLs = []
                assignDefaultOutputDir(from: files.first?.deletingLastPathComponent())
            }
        }
    }

    private func isIncluded(_ item: RenamePlanItem) -> Bool { included[item.id] ?? item.isReady }

    private func statusText(_ item: RenamePlanItem) -> String {
        if !item.missingFields.isEmpty { return "待确认" }
        if item.conflict { return "冲突" }
        if item.originalName == item.newName { return "未变" }
        return "就绪"
    }

    private func assignDefaultOutputDir(from folder: URL?) {
        guard let folder else { return }
        outputDirectory = folder.appendingPathComponent("已重命名", isDirectory: true)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            files = panel.urls
            if outputDirectory == nil { assignDefaultOutputDir(from: files.first?.deletingLastPathComponent()) }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "选择包含 PDF 的文件夹"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        files = contents.filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        assignDefaultOutputDir(from: dir)
    }

    private func pickOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.directoryURL = outputDirectory?.deletingLastPathComponent() ?? files.first?.deletingLastPathComponent()
        if panel.runModal() == .OK, let dir = panel.url {
            outputDirectory = dir
        }
    }

    private func generatePlan() {
        guard !files.isEmpty else { return }
        let ruleSet = currentRuleSet
        let tpl = template
        let policy = conflictPolicy
        let mode = recognitionMode
        let pref = aiPreference
        let outDir = copyToOutputDir ? (outputDirectory ?? files.first?.deletingLastPathComponent().appendingPathComponent("已重命名", isDirectory: true)) : nil
        if copyToOutputDir && outputDirectory == nil { outputDirectory = outDir }
        var custom: [FieldRule] = []
        if !customRegex.isEmpty {
            custom.append(FieldRule(name: customRegexName.isEmpty ? "自定义" : customRegexName, pattern: customRegex, position: .regex))
        }
        let opts = RenameEngine.PreviewOptions(ruleSet: ruleSet, template: tpl, conflictPolicy: policy,
                                               customRules: custom, allowOCRFallback: allowOCR,
                                               outputDirectory: outDir,
                                               recognitionMode: mode,
                                               aiPreference: pref)
        let urls = files
        let password = state.currentPassword
        planning = true
        planProgress = 0
        Task {
            let planned: [RenamePlanItem]
            if mode == .ruleOnly {
                planned = await Task.detached(priority: .userInitiated) {
                    (try? RenameEngine.plan(urls: urls, options: opts, password: password, progress: { p in
                        Task { @MainActor in planProgress = p }
                    })) ?? []
                }.value
            } else {
                planned = await RenameEngine.planWithAI(urls: urls, options: opts, password: password, progress: { p in
                    Task { @MainActor in planProgress = p }
                })
            }
            let names = Dictionary(uniqueKeysWithValues: planned.map { ($0.id, $0.newName) })
            let inc = Dictionary(uniqueKeysWithValues: planned.map { ($0.id, $0.isReady) })
            await MainActor.run {
                planning = false
                planProgress = 1
                items = planned
                editableNames = names
                included = inc
                if planned.isEmpty { resultMessage = "未能生成预览（请检查文件）" }
            }
        }
    }

    private func applyPlan() {
        guard !items.isEmpty else { return }
        let outDir = copyToOutputDir ? (outputDirectory ?? files.first?.deletingLastPathComponent().appendingPathComponent("已重命名", isDirectory: true)) : nil
        let isCopy = copyToOutputDir && outDir != nil
        var finalItems: [RenamePlanItem] = []
        for var it in items {
            var newName = (editableNames[it.id] ?? it.newName).trimmingCharacters(in: .whitespacesAndNewlines)
            if !newName.isEmpty {
                if !newName.lowercased().hasSuffix(".pdf") { newName += ".pdf" }
                newName = FileNameTemplate.sanitizeFileName((newName as NSString).deletingPathExtension) + ".pdf"
                it.newName = newName
                let dir = outDir ?? it.originalURL.deletingLastPathComponent()
                it.newURL = dir.appendingPathComponent(newName)
                it.missingFields = []
            }
            let on = included[it.id] ?? it.isReady
            if !on { it.skipped = true; if it.reason.isEmpty { it.reason = "用户取消勾选" } }
            finalItems.append(it)
        }
        let toApply = finalItems
        applying = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = RenameEngine.apply(items: toApply, copyMode: isCopy)
            let ok = result.results.filter { $0.success }.count
            let fail = result.results.count - ok
            DispatchQueue.main.async {
                applying = false
                resultMessage = "完成：成功 \(ok) 个，失败 \(fail) 个" + (isCopy ? "（原文件未改动）" : "（可撤销）")
                canUndo = RenameEngine.latestLog() != nil
                state.showToast(resultMessage)
                if isCopy, let outDir, ok > 0 {
                    NSWorkspace.shared.activateFileViewerSelecting([outDir])
                }
                items = []
                files = []
            }
        }
    }

    private func undo() {
        let r = RenameEngine.undoLast()
        canUndo = RenameEngine.latestLog() != nil
        resultMessage = "撤销完成：恢复 \(r.restored) 个" + (r.failed.isEmpty ? "" : "，失败 \(r.failed.count) 个")
        state.showToast(resultMessage)
    }
}
