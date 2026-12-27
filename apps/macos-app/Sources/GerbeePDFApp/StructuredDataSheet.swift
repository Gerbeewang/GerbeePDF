// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #12 表格与键值结构化导出面板：表格识别预览（可改列名/删行）、格式（CSV/XLS/JSON）、跨页合并、键值提取。
struct StructuredDataSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var mode = 0 // 0 表格 1 键值
    @State private var format: TabularExport.ExportFormat = .csv
    @State private var mergePages = true
    @State private var useOCR = false
    @State private var tables: [LayoutTable] = []
    @State private var kvs: [TabularExport.KeyValue] = []
    @State private var ruleID = "invoice"
    @State private var scope = 0 // 0 全部 1 当前页
    @State private var working = false
    @State private var stats = ""
    @State private var selectedTable = 0
    @State private var editableRows: [[String]] = []
    @State private var sheetPerTable = false

    private var pageIndices: [Int]? { scope == 1 ? [state.currentPageIndex] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("表格与键值结构化导出").font(.title2.bold())
            Text("自动识别 PDF 中的表格并重建行列，导出 CSV / Excel(.xls) / JSON；也可提取发票/合同/运单等键值对。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("模式", selection: $mode) {
                Text("表格导出").tag(0); Text("键值对导出").tag(1)
            }.pickerStyle(.segmented).frame(width: 280)
            HStack {
                Picker("格式", selection: $format) {
                    ForEach(TabularExport.ExportFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 260)
                Picker("范围", selection: $scope) {
                    Text("全部页").tag(0); Text("当前页").tag(1)
                }.frame(width: 150)
                Toggle("OCR 扫描件", isOn: $useOCR)
                if mode == 0 { Toggle("跨页合并", isOn: $mergePages) }
                if mode == 1 {
                    Picker("规则", selection: $ruleID) {
                        Text("自动扫描").tag("auto")
                        ForEach(FieldRuleSet.builtIn, id: \.id) { Text($0.displayName).tag($0.id) }
                    }.frame(width: 180)
                }
            }.font(.callout)
            HStack {
                Button(mode == 0 ? "识别表格" : "提取键值") { runExtract() }.disabled(state.documentURL == nil || working)
                if working { ProgressView().controlSize(.small) }
                if mode == 0 { Toggle("每张表导出独立文件", isOn: $sheetPerTable).font(.caption2) }
                Text(stats).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button("导出…") { export() }.buttonStyle(.borderedProminent)
                    .disabled(mode == 0 ? tables.isEmpty : kvs.isEmpty)
            }
            if mode == 0 {
                if tables.isEmpty {
                    Text("点击「识别表格」查看网格预览（可修改列名/单元格）。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if tables.count > 1 {
                        Picker("选择表格", selection: Binding(
                            get: { min(selectedTable, tables.count - 1) },
                            set: { selectedTable = $0; editableRows = tables[$0].rows })) {
                            ForEach(Array(tables.enumerated()), id: \.offset) { i, t in
                                Text("表 \(i + 1)（第 \(t.pageIndex + 1) 页，\(t.rows.count) 行）").tag(i)
                            }
                        }.frame(width: 260)
                    }
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(editableRows.enumerated()), id: \.offset) { ri, row in
                                HStack(spacing: 0) {
                                    ForEach(Array(row.enumerated()), id: \.offset) { ci, cell in
                                        TextField("", text: Binding(
                                            get: { editableRows.indices.contains(ri) && editableRows[ri].indices.contains(ci) ? editableRows[ri][ci] : "" },
                                            set: { newVal in
                                                if editableRows.indices.contains(ri), editableRows[ri].indices.contains(ci) {
                                                    editableRows[ri][ci] = newVal
                                                    syncEditableToTables()
                                                }
                                            }))
                                        .textFieldStyle(.plain).font(.caption)
                                        .frame(width: 90, alignment: .leading)
                                        .padding(4)
                                        .background(ri == 0 ? Color.accentColor.opacity(0.12) : Color.clear)
                                        .border(Color.secondary.opacity(0.3), width: 0.5)
                                    }
                                    if ri > 0 {
                                        Button { deleteRow(ri) } label: { Image(systemName: "trash").font(.caption2) }
                                            .buttonStyle(.borderless).padding(.leading, 4)
                                    }
                                }
                            }
                        }.padding(4)
                    }.frame(minHeight: 220)
                        .background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 4))
                }
            } else {
                if kvs.isEmpty {
                    Text("点击「提取键值」查看结果（带来源页码与置信度）。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(kvs) {
                        TableColumn("键", value: \.key)
                        TableColumn("值", value: \.value)
                        TableColumn("页码") { kv in Text("\(kv.pageIndex + 1)") }
                        TableColumn("置信度") { kv in Text(String(format: "%.0f%%", kv.confidence * 100)) }
                    }.frame(minHeight: 220)
                }
            }
        }.padding(22).frame(width: 760, height: 600)
    }

    private func syncEditableToTables() {
        guard tables.indices.contains(selectedTable) else { return }
        tables[selectedTable].rows = editableRows
    }

    private func deleteRow(_ index: Int) {
        guard editableRows.indices.contains(index), index > 0 else { return }
        editableRows.remove(at: index)
        syncEditableToTables()
    }

    private func runExtract() {
        guard let url = state.documentURL else { return }
        let pageList = pageIndices
        let ocr = useOCR
        let fmt = format
        let merge = mergePages
        let modeV = mode
        let rule = ruleID
        let password = state.currentPassword
        working = true
        Task.detached(priority: .userInitiated) {
            do {
                if modeV == 0 {
                    let opts = TabularExport.Options(format: fmt, mergeAcrossPages: merge, pageIndices: pageList, useOCR: ocr)
                    let t = try TabularExport.extractTables(url: url, options: opts, password: password)
                    await MainActor.run {
                        working = false
                        tables = t
                        selectedTable = 0
                        editableRows = t.first?.rows ?? []
                        let rowCount = t.reduce(0) { $0 + $1.rows.count }
                        stats = "识别 \(t.count) 张表，共 \(rowCount) 行"
                    }
                } else {
                    let ruleSet: FieldRuleSet? = rule == "auto" ? nil : FieldRuleSet.byID(rule)
                    let k = try TabularExport.extractKeyValues(url: url, ruleSet: ruleSet, pageIndices: pageList,
                                                               password: password, allowOCR: ocr)
                    await MainActor.run {
                        working = false
                        kvs = k
                        stats = "提取 \(k.count) 项键值"
                    }
                }
            } catch {
                await MainActor.run {
                    working = false
                    state.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func export() {
        if mode == 0 && sheetPerTable {
            // 每张表导出独立文件（按所选格式）到目录
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "导出到此目录"
            if let dir = state.outputAnchorURL?.deletingLastPathComponent() { panel.directoryURL = dir }
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            do {
                let ext = format.fileExtension
                let base = state.outputAnchorURL?.deletingPathExtension().lastPathComponent ?? "data"
                for (i, table) in tables.enumerated() {
                    let out = PDFDocumentService.uniqueFileURL(directory: dir, baseName: "\(base)-表\(i + 1)", ext: ext)
                    switch format {
                    case .csv: try TabularExport.csvString(rows: table.rows).write(to: out, atomically: true, encoding: .utf8)
                    case .xls: try TabularExport.spreadsheetML(tables: [table]).write(to: out, atomically: true, encoding: .utf8)
                    case .json: try TabularExport.jsonData(tables: [table]).write(to: out)
                    }
                }
                state.showToast("已导出 \(tables.count) 个表格文件到 \(dir.lastPathComponent)")
                dismiss()
            } catch { state.errorMessage = error.localizedDescription }
            return
        }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let ext = format.fileExtension
        if let t = UTType(filenameExtension: ext) { panel.allowedContentTypes = [t] }
        panel.nameFieldStringValue = (state.outputAnchorURL?.deletingPathExtension().lastPathComponent ?? "data") + (mode == 0 ? "-表格" : "-键值") + "." + ext
        if let dir = state.outputAnchorURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do {
            if mode == 0 {
                switch format {
                case .csv: try TabularExport.csvString(rows: tables.flatMap { $0.rows }).write(to: out, atomically: true, encoding: .utf8)
                case .xls: try TabularExport.spreadsheetML(tables: tables).write(to: out, atomically: true, encoding: .utf8)
                case .json: try TabularExport.jsonData(tables: tables).write(to: out)
                }
            } else {
                try TabularExport.exportKeyValues(kvs, to: out, format: format)
            }
            state.showToast("已导出：\(out.lastPathComponent)")
            dismiss()
        } catch { state.errorMessage = error.localizedDescription }
    }
}
