// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #18 按外部清单批量改名与编号：CSV/TSV（GBK 自动探测，XLS 提示另存为 CSV）→ 匹配方式（顺序/关键字/字段）→ 模板 → 预览 → 执行 → 撤销。
struct RenameFromListSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var listURL: URL?
    @State private var table: RenameFromListService.ListTable?
    @State private var files: [URL] = []
    @State private var mode: RenameFromListService.MatchMode = .order
    @State private var keyColumn = ""
    @State private var fieldColumn = ""
    @State private var fieldRuleID = "invoice"
    @State private var fieldName = "发票号码"
    @State private var template = "{序号:3}_{客户}"
    @State private var conflictPolicy: RenameConflictPolicy = .appendSuffix
    @State private var allowOCR = true
    @State private var sortColumn = ""
    @State private var groupColumn = ""
    @State private var items: [RenamePlanItem] = []
    @State private var message = ""
    @State private var working = false
    @State private var canUndo = RenameEngine.latestLog() != nil

    private var ruleSets: [FieldRuleSet] { FieldRuleSet.builtIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按外部清单批量改名与编号").font(.title2.bold())
            Text("用 CSV / TSV 清单（或直接粘贴 Excel 表格）驱动批量改名：按顺序 / 关键字 / 提取字段匹配，模板支持 `{列名}`、`{序号:3}`、`{原文件名}`。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("选择清单 CSV/TSV…") { pickList() }
                Button("粘贴 Excel 表格") { pasteFromClipboard() }.controlSize(.small)
                Text(listURL?.lastPathComponent ?? "未选择清单").font(.caption).foregroundStyle(.secondary)
                if let t = table {
                    Text("（\(t.headers.count) 列 / \(t.rows.count) 行）").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("添加 PDF/文件夹…") { pickFiles() }
                Text(files.isEmpty ? "未选择文件" : "已选 \(files.count) 个文件").font(.caption).foregroundStyle(.secondary)
            }
            Picker("匹配方式", selection: $mode) {
                ForEach(RenameFromListService.MatchMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented).frame(width: 360)
            HStack {
                if mode == .key {
                    Text("匹配列")
                    Picker("", selection: $keyColumn) {
                        ForEach(table?.headers ?? [], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(width: 130)
                }
                if mode == .field {
                    Text("规则")
                    Picker("", selection: $fieldRuleID) {
                        ForEach(ruleSets, id: \.id) { Text($0.displayName).tag($0.id) }
                    }.labelsHidden().frame(width: 170)
                    Text("字段")
                    Picker("", selection: $fieldName) {
                        ForEach(ruleSets.first { $0.id == fieldRuleID }?.rules.map { $0.name } ?? ["发票号码"], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(width: 100)
                    Text("清单列")
                    Picker("", selection: $fieldColumn) {
                        ForEach(table?.headers ?? [], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(width: 100)
                    Toggle("OCR", isOn: $allowOCR)
                }
                Text("模板")
                TextField("{序号:3}_{客户}", text: $template).textFieldStyle(.roundedBorder).frame(width: 180)
                Picker("冲突", selection: $conflictPolicy) {
                    ForEach(RenameConflictPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 160)
            }.font(.callout)
            HStack {
                Text("排序")
                Picker("", selection: $sortColumn) {
                    Text("不排序").tag("")
                    ForEach(table?.headers ?? [], id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 120)
                Text("分组编号")
                Picker("", selection: $groupColumn) {
                    Text("不分组").tag("")
                    ForEach(table?.headers ?? [], id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 120)
                Text("（分组时可用 {分组序号} / {组内序号}）").font(.caption2).foregroundStyle(.secondary)
            }.font(.caption)
            if let t = table, !t.headers.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 6) {
                        ForEach(t.headers, id: \.self) { h in
                            Button("{\(h)}") { template += "{\(h)}" }.controlSize(.mini)
                        }
                        Button("{序号:3}") { template += "{序号:3}" }.controlSize(.mini)
                    }
                }
            }
            HStack {
                Button("生成预览") { generatePlan() }.disabled(table == nil || files.isEmpty || working)
                if working { ProgressView().controlSize(.small) }
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("撤销上次重命名") { undo() }.controlSize(.small).disabled(!canUndo)
                Button("取消") { dismiss() }
                Button("执行重命名") { applyPlan() }.buttonStyle(.borderedProminent)
                    .disabled(items.filter { !$0.skipped && $0.missingFields.isEmpty && !$0.conflict }.isEmpty)
            }
            if items.isEmpty {
                Text("选择清单与文件后点「生成预览」；未匹配项会标记「待确认」不会改名。").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items) { it in
                    HStack {
                        Text(it.missingFields.isEmpty ? (it.conflict ? "冲突" : "就绪") : "待确认")
                            .font(.caption2).foregroundStyle(it.missingFields.isEmpty ? (it.conflict ? .orange : .green) : .red)
                            .frame(width: 44, alignment: .leading)
                        Text(it.originalName).font(.caption).lineLimit(1).frame(width: 180, alignment: .leading)
                        Text("→").foregroundStyle(.secondary)
                        Text(it.newName).font(.caption).lineLimit(1)
                        Spacer()
                        Text(it.reason.isEmpty ? it.fieldSummary : it.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(minHeight: 200)
            }
        }.padding(22).frame(width: 800, height: 600)
            .onChange(of: fieldRuleID) { _, new in
                if let first = FieldRuleSet.byID(new)?.rules.first?.name { fieldName = first }
            }
    }

    private func pickList() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.commaSeparatedText, .plainText, .text]
        if let xls = UTType(filenameExtension: "xls") { types.append(xls) }
        if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let u = panel.url else { return }
        listURL = u
        do {
            let t = try RenameFromListService.loadList(from: u)
            table = t
            keyColumn = t.headers.first ?? ""
            fieldColumn = t.headers.first ?? ""
            sortColumn = ""
            groupColumn = ""
            message = "已读取清单：\(t.headers.count) 列 / \(t.rows.count) 行"
        } catch {
            table = nil
            message = error.localizedDescription
            state.errorMessage = error.localizedDescription
        }
    }

    private func pasteFromClipboard() {
        let pb = NSPasteboard.general
        guard let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state.errorMessage = "剪贴板中没有表格文本（请先在 Excel/WPS 中复制单元格区域）"
            return
        }
        let t = RenameFromListService.parseDelimited(text, delimiter: "\t")
        guard !t.headers.isEmpty else {
            state.errorMessage = "剪贴板文本无法解析为表格"
            return
        }
        table = t
        listURL = nil
        keyColumn = t.headers.first ?? ""
        fieldColumn = t.headers.first ?? ""
        sortColumn = ""
        groupColumn = ""
        message = "已从剪贴板粘贴：\(t.headers.count) 列 / \(t.rows.count) 行"
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { files = panel.urls }
    }

    private func generatePlan() {
        guard let t = table, !files.isEmpty else { return }
        let ruleSet = FieldRuleSet.byID(fieldRuleID) ?? .invoice
        let opts = RenameFromListService.Options(matchMode: mode,
                                                 keyColumn: keyColumn.isEmpty ? nil : keyColumn,
                                                 ruleSet: ruleSet,
                                                 fieldColumn: fieldColumn.isEmpty ? nil : fieldColumn,
                                                 fieldName: fieldName,
                                                 template: template, conflictPolicy: conflictPolicy,
                                                 allowOCR: allowOCR,
                                                 sortByColumn: sortColumn.isEmpty ? nil : sortColumn,
                                                 groupByColumn: groupColumn.isEmpty ? nil : groupColumn)
        let inputs = files
        let pw = state.currentPassword
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let planned = try RenameFromListService.plan(files: inputs, table: t, options: opts, password: pw)
                DispatchQueue.main.async {
                    working = false
                    items = planned
                    let ready = planned.filter { !$0.skipped && $0.missingFields.isEmpty }.count
                    message = "可安全改名 \(ready) / \(planned.count)"
                }
            } catch {
                DispatchQueue.main.async {
                    working = false
                    state.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func applyPlan() {
        let toApply = items
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = RenameEngine.apply(items: toApply)
            let ok = r.results.filter { $0.success }.count
            DispatchQueue.main.async {
                working = false
                message = "完成：成功 \(ok) 个，失败 \(r.results.count - ok) 个"
                canUndo = RenameEngine.latestLog() != nil
                state.showToast(message)
                items = []
                files = []
            }
        }
    }

    private func undo() {
        let r = RenameEngine.undoLast()
        canUndo = RenameEngine.latestLog() != nil
        message = "撤销完成：恢复 \(r.restored) 个" + (r.failed.isEmpty ? "" : "，失败 \(r.failed.count) 个")
        state.showToast(message)
    }
}
