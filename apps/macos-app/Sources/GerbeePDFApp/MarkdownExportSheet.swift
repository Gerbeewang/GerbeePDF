// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #11 PDF → Markdown 导出面板：范围、OCR、表格格式、页码注释、左侧原文右侧 Markdown 预览。
struct MarkdownExportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var scopeKind = 0 // 0 全部 1 当前页 2 自定义
    @State private var customRange = ""
    @State private var useOCR = false
    @State private var tableMode: LayoutOptions.TableExportMode = .markdown
    @State private var pageComments = true
    @State private var markdown = ""
    @State private var originalText = ""
    @State private var statsLine = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("导出为 Markdown（结构化提取）").font(.title2.bold())
            Text("分析 PDF 版面（标题层级 / 段落 / 列表 / 表格 / 代码块），还原为 Markdown，每段保留来源页码注释。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Picker("页范围", selection: $scopeKind) {
                    Text("全部").tag(0); Text("当前页").tag(1); Text("自定义").tag(2)
                }.frame(width: 220)
                if scopeKind == 2 { TextField("1-3,5", text: $customRange).textFieldStyle(.roundedBorder).frame(width: 100) }
                Picker("表格", selection: $tableMode) {
                    ForEach(LayoutOptions.TableExportMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 200)
                Toggle("扫描件 OCR", isOn: $useOCR)
                Toggle("页码注释", isOn: $pageComments)
            }.font(.callout)
            HStack {
                Button("生成预览") { generate() }.disabled(state.documentURL == nil || working)
                if working { ProgressView().controlSize(.small) }
                Text(statsLine).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button("导出 .md…") { export() }.buttonStyle(.borderedProminent).disabled(markdown.isEmpty)
            }
            if markdown.isEmpty {
                Text("点击「生成预览」查看左原文 / 右 Markdown 对照。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("原文文本").font(.caption.bold()).foregroundStyle(.secondary)
                        ScrollView { Text(originalText).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }
                            .padding(6).background(Color(nsColor: .textBackgroundColor))
                    }.frame(minWidth: 240)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Markdown 预览").font(.caption.bold()).foregroundStyle(.secondary)
                        ScrollView { Text(markdown).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                            .padding(6).background(Color(nsColor: .textBackgroundColor))
                    }.frame(minWidth: 300)
                }.frame(minHeight: 300)
            }
        }.padding(22).frame(width: 820, height: 640)
    }

    private func pages() -> [Int]? {
        switch scopeKind {
        case 1: return [state.currentPageIndex]
        case 2: return (try? PDFDocumentService.parsePageRanges(customRange).flatMap { $0 })
        default: return nil
        }
    }

    private func generate() {
        guard let url = state.documentURL else { return }
        let opts = LayoutOptions(useOCR: useOCR, tableMode: tableMode)
        let mdOpts = MarkdownWriter.Options(tableMode: tableMode, includePageComments: pageComments)
        let pageList = pages()
        let password = state.currentPassword
        working = true
        Task.detached(priority: .userInitiated) {
            do {
                let imgPage = try? PDFDocumentService.open(url: url, password: password).page(at: 0)
                let pageText = imgPage?.string ?? ""
                let doc = try LayoutAnalyzer.analyze(url: url, options: opts, password: password, pageIndices: pageList)
                let md = MarkdownWriter.render(doc, options: mdOpts)
                let titles = doc.allElements.filter { $0.kind == .title }.count
                let paras = doc.allElements.filter { $0.kind == .paragraph }.count
                let lists = doc.allElements.filter { $0.kind == .listItem }.count
                let stats = "标题 \(titles) · 段落 \(paras) · 列表 \(lists) · 表格 \(doc.tables.count)\(doc.usedOCR ? " · OCR" : "")"
                await MainActor.run {
                    working = false
                    markdown = md
                    originalText = pageText
                    statsLine = stats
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
        let panel = NSSavePanel()
        if let md = UTType(filenameExtension: "md") { panel.allowedContentTypes = [md, .plainText] }
        panel.nameFieldStringValue = (state.outputAnchorURL?.deletingPathExtension().lastPathComponent ?? "document") + ".md"
        panel.canCreateDirectories = true
        if let dir = state.outputAnchorURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do {
            try markdown.write(to: out, atomically: true, encoding: .utf8)
            state.showToast("Markdown 已导出：\(out.lastPathComponent)")
            dismiss()
        } catch { state.errorMessage = error.localizedDescription }
    }
}
