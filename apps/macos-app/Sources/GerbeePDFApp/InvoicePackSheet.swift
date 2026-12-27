// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import PDFExtrasKit
import AppKit
import UniformTypeIdentifiers

/// #16 发票识别与拼版面板：选文件 → 识别列表（可手工修正金额/号码）→ 排版选项（每张张数/纸张/排序/裁白边/汇总）→ 拼版输出。
struct InvoicePackSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var invoices: [InvoiceService.InvoiceInfo] = []
    @State private var perSheet = 4
    @State private var paper = 0 // 0 A4 1 A5
    @State private var landscape = false
    @State private var sort: InvoiceService.SortOrder = .order
    @State private var trimWhitespace = true
    @State private var showSummary = true
    @State private var showLabel = true
    @State private var recognizeOCR = true
    @State private var working = false
    @State private var status = ""

    private var totalAmount: Double { invoices.compactMap { $0.amount }.reduce(0, +) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("发票 / 单据识别与拼版").font(.title2.bold())
            Text("自动识别增值税发票 / 电子发票 / 行程单等类型与关键字段（发票号、日期、金额），按每张 N 张拼版到 A4/A5，自动旋转、裁白边并汇总金额。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("添加 PDF（可多选）…") { pickFiles() }
                Button("添加文件夹…") { pickFolder() }.controlSize(.small)
                Text(files.isEmpty ? "未选择文件" : "已选 \(files.count) 个文件").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("识别发票") { recognize() }.disabled(files.isEmpty || working)
                if working { ProgressView().controlSize(.small) }
            }
            HStack {
                Text("每张张数")
                Picker("", selection: $perSheet) {
                    Text("2").tag(2); Text("4").tag(4); Text("6").tag(6); Text("8").tag(8)
                }.labelsHidden().frame(width: 70)
                Picker("纸张", selection: $paper) {
                    Text("A4").tag(0); Text("A5").tag(1)
                }.labelsHidden().frame(width: 80)
                Toggle("横向", isOn: $landscape)
                Picker("排序", selection: $sort) {
                    ForEach(InvoiceService.SortOrder.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 150)
                Toggle("裁白边", isOn: $trimWhitespace)
                Toggle("汇总行", isOn: $showSummary)
                Toggle("发票标签", isOn: $showLabel)
                Toggle("OCR", isOn: $recognizeOCR)
            }.font(.callout)
            if !invoices.isEmpty {
                Text("已识别 \(invoices.count) 张，合计金额 ¥\(String(format: "%.2f", totalAmount))（可双击/编辑修正金额）").font(.caption).foregroundStyle(.secondary)
                List($invoices) { $inv in
                    HStack(spacing: 6) {
                        Text("第 \(inv.pageIndex + 1) 页").font(.caption2).frame(width: 50, alignment: .leading)
                        Text(inv.kind.displayName).font(.caption2).frame(width: 100, alignment: .leading)
                        TextField("发票号", text: $inv.invoiceNumber).textFieldStyle(.plain).font(.caption).frame(width: 130)
                        TextField("日期", text: $inv.date).textFieldStyle(.plain).font(.caption).frame(width: 80)
                        TextField("金额", value: Binding(
                            get: { inv.amount ?? 0 },
                            set: { inv.amount = $0 > 0 ? $0 : nil }), format: .number)
                            .textFieldStyle(.plain).font(.caption).frame(width: 70)
                        Text(URL(fileURLWithPath: inv.sourcePath).lastPathComponent).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Text(String(format: "%.0f%%", inv.confidence * 100)).font(.caption2).foregroundStyle(.secondary)
                    }
                }.frame(minHeight: 200)
            } else {
                Text(status.isEmpty ? "点击「识别发票」查看识别结果与金额汇总。" : status).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("生成拼版 PDF…") { pack() }.buttonStyle(.borderedProminent)
                    .disabled(invoices.isEmpty)
            }
        }.padding(22).frame(width: 800, height: 600)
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
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let c = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        files = c.filter { $0.pathExtension.lowercased() == "pdf" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func recognize() {
        let inputs = files
        let ocr = recognizeOCR
        let pw = state.currentPassword
        working = true
        status = "识别中…"
        Task.detached(priority: .userInitiated) {
            do {
                let r = try InvoiceService.recognize(urls: inputs, allowOCR: ocr, password: pw)
                await MainActor.run {
                    working = false
                    invoices = r
                    status = "识别完成：\(r.count) 张"
                }
            } catch {
                await MainActor.run {
                    working = false
                    state.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func pack() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "发票拼版.pdf"
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let paperSize = paper == 1 ? CGSize(width: 419.53, height: 595.28) : CGSize(width: 595.28, height: 841.89)
        let opts = InvoiceService.PackOptions(perSheet: perSheet, paperSize: paperSize, landscape: landscape,
                                              sort: sort, trimWhitespace: trimWhitespace,
                                              showSummary: showSummary, showInvoiceLabel: showLabel,
                                              allowOCR: recognizeOCR)
        let list = invoices
        let pw = state.currentPassword
        dismiss()
        state.runTask("正在生成发票拼版…") { progress in
            let r = try InvoiceService.pack(invoices: list, outputURL: out, options: opts, password: pw, progress: progress)
            return "发票拼版完成：\(r.invoiceCount) 张 -> \(r.sheetCount) 张纸，总计 ¥\(String(format: "%.2f", r.totalAmount))"
        }
    }
}
