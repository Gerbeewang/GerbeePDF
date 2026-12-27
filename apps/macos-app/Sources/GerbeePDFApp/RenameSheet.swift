// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #2 按内文规则批量重命名面板：选文件/文件夹 → 选规则模板 → 模板编辑（占位符按钮）→
/// 预览表格（可勾选跳过/手改新名/查看字段来源与置信度）→ 执行 → 撤销上次重命名。
struct RenameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var ruleID: String = "invoice"
    @State private var template: String = "{发票号码}_{开票日期:yyyyMMdd}"
    @State private var customRegex: String = ""
    @State private var customRegexName: String = "自定义"
    @State private var conflictPolicy: RenameConflictPolicy = .appendSuffix
    @State private var allowOCR = true
    @State private var items: [RenamePlanItem] = []
    @State private var editableNames: [UUID: String] = [:]
    @State private var included: [UUID: Bool] = [:]
    @State private var planning = false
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
            Text("按内文规则批量重命名").font(.title2.bold())
            Text("读取 PDF 内文自动提取字段（发票号码 / 日期 / 金额 / 标题等），按模板生成新文件名。先预览、后执行；只改文件名不改内容，支持撤销。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("添加文件…") { pickFiles() }
                Button("添加文件夹…") { pickFolder() }
                Text(files.isEmpty ? "未选择文件" : "已选 \(files.count) 个文件").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("撤销上次重命名") { undo() }.disabled(!canUndo).controlSize(.small)
            }
            HStack {
                Text("规则模板")
                Picker("", selection: $ruleID) {
                    ForEach(ruleSets, id: \.id) { Text($0.displayName).tag($0.id) }
                }.labelsHidden().frame(width: 240)
                Text("冲突")
                Picker("", selection: $conflictPolicy) {
                    ForEach(RenameConflictPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 180)
                Toggle("扫描件 OCR", isOn: $allowOCR)
            }.font(.callout)
            HStack {
                Text("自定义正则")
                TextField("字段名", text: $customRegexName).frame(width: 80)
                Text("=")
                TextField("正则（可带捕获组）", text: $customRegex).frame(width: 180)
            }.font(.callout)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("命名模板")
                    TextField("{发票号码}_{开票日期:yyyyMMdd}_{序号:3}", text: $template).textFieldStyle(.roundedBorder)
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
                if planning { ProgressView().controlSize(.small) }
                if !items.isEmpty {
                    Text("就绪 \(items.filter { isIncluded($0) && $0.missingFields.isEmpty && !$0.conflict }.count) / \(items.count)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !resultMessage.isEmpty { Text(resultMessage).font(.caption).foregroundStyle(.secondary) }
                Button("取消") { dismiss() }
                Button("执行重命名") { applyPlan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(items.isEmpty || applying || items.filter { isIncluded($0) && $0.missingFields.isEmpty && !$0.conflict }.isEmpty)
            }
            if items.isEmpty {
                Text("点击「生成预览」查看「原名 → 新名」对照表；缺失字段的文件会标记「待确认」不会自动改名。")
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
        }.padding(22).frame(width: 820, height: 620)
        .onAppear {
            if files.isEmpty, !state.pendingRenameURLs.isEmpty {
                files = state.pendingRenameURLs
                state.pendingRenameURLs = []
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

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { files = panel.urls }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "选择包含 PDF 的文件夹"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        files = contents.filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func generatePlan() {
        guard !files.isEmpty else { return }
        let ruleSet = currentRuleSet
        let tpl = template
        let policy = conflictPolicy
        var custom: [FieldRule] = []
        if !customRegex.isEmpty {
            custom.append(FieldRule(name: customRegexName.isEmpty ? "自定义" : customRegexName, pattern: customRegex, position: .regex))
        }
        let opts = RenameEngine.PreviewOptions(ruleSet: ruleSet, template: tpl, conflictPolicy: policy,
                                               customRules: custom, allowOCRFallback: allowOCR)
        let urls = files
        let password = state.currentPassword
        planning = true
        Task.detached(priority: .userInitiated) {
            let planned = (try? RenameEngine.plan(urls: urls, options: opts, password: password)) ?? []
            let names = Dictionary(uniqueKeysWithValues: planned.map { ($0.id, $0.newName) })
            let inc = Dictionary(uniqueKeysWithValues: planned.map { ($0.id, $0.isReady) })
            await MainActor.run {
                planning = false
                items = planned
                editableNames = names
                included = inc
                if planned.isEmpty { resultMessage = "未能生成预览（请检查文件）" }
            }
        }
    }

    private func applyPlan() {
        guard !items.isEmpty else { return }
        // 应用用户手改的新名与勾选
        var finalItems: [RenamePlanItem] = []
        for var it in items {
            var newName = (editableNames[it.id] ?? it.newName).trimmingCharacters(in: .whitespacesAndNewlines)
            if !newName.isEmpty {
                if !newName.lowercased().hasSuffix(".pdf") { newName += ".pdf" }
                newName = FileNameTemplate.sanitizeFileName((newName as NSString).deletingPathExtension) + ".pdf"
                it.newName = newName
                it.newURL = it.originalURL.deletingLastPathComponent().appendingPathComponent(newName)
                it.missingFields = []
            }
            let on = included[it.id] ?? it.isReady
            if !on { it.skipped = true; if it.reason.isEmpty { it.reason = "用户取消勾选" } }
            finalItems.append(it)
        }
        let toApply = finalItems
        applying = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = RenameEngine.apply(items: toApply)
            let ok = result.results.filter { $0.success }.count
            let fail = result.results.count - ok
            DispatchQueue.main.async {
                applying = false
                resultMessage = "完成：成功 \(ok) 个，失败 \(fail) 个（可撤销）"
                canUndo = RenameEngine.latestLog() != nil
                state.showToast("重命名完成：成功 \(ok) 个，失败 \(fail) 个")
                // 刷新预览状态（重新读取文件名）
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
