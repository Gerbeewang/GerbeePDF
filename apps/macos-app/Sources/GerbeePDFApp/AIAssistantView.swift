// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import NaturalLanguage

/// #13 AI 助手面板：问答 / 长文档总结 / 智能目录生成，本地优先（FoundationModels 可用时用系统模型，否则抽取式兜底）。
struct AIAssistantSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var tab = 0 // 0 问答 1 总结 2 目录
    @State private var availability: AIAvailability = AIAssistantService.availability()
    @State private var chunks: [DocumentChunk] = []
    @State private var loading = false
    @State private var question = ""
    @State private var history: [AIAnswer] = []
    @State private var summary: AISummary?
    @State private var toc: [TOCOutline] = []
    @State private var exportMessage = ""
    @State private var useOCR = false
    @State private var generating = false
    @State private var externalReady = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AI 助手（本地优先）").font(.title2.bold())
                Spacer()
                let eff = externalReady && availability.engine != .foundationModels ? AIEngineKind.externalAPI : availability.engine
                Label(eff.displayName, systemImage: availability.available || externalReady ? "checkmark.seal.fill" : "cpu")
                    .font(.caption).foregroundStyle(availability.available || externalReady ? .green : .secondary)
            }
            Text(engineReason).font(.caption).foregroundStyle(.secondary)
            Picker("功能", selection: $tab) {
                Text("AI 问答").tag(0); Text("长文档总结").tag(1); Text("智能目录").tag(2)
            }.pickerStyle(.segmented).frame(width: 320)
            HStack {
                Toggle("扫描件 OCR 文本层", isOn: $useOCR)
                Button("加载/索引文档内容") { loadChunks() }.controlSize(.small)
                    .disabled(state.documentURL == nil || loading)
                if loading { ProgressView().controlSize(.small) }
                Text(chunks.isEmpty ? "尚未加载" : "已索引 \(chunks.count) 片段").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
            }.font(.callout)
            Divider()
            switch tab {
            case 0: qaView
            case 1: summaryView
            default: tocView
            }
        }.padding(22).frame(width: 760, height: 620)
            .onAppear { refreshAvailability() }
    }

    private var engineReason: String {
        let cfg = ExternalAIConfigStore.load()
        if availability.engine == .foundationModels { return availability.reason }
        if ExternalAIUploadGate.isReady(config: cfg, hasAPIKey: ExternalAIConfigStore.hasAPIKey()) {
            return "Apple 本地模型不可用（\(availability.reason)）；将使用已确认的外部 API"
        }
        if ExternalAIUploadGate.needsConfirmation(config: cfg) {
            return availability.reason + "；外部 API 尚未确认上传，暂不使用"
        }
        return availability.reason
    }

    private func refreshAvailability() {
        availability = AIAssistantService.availability()
        let cfg = ExternalAIConfigStore.load()
        externalReady = availability.engine != .foundationModels
            && ExternalAIUploadGate.isReady(config: cfg, hasAPIKey: ExternalAIConfigStore.hasAPIKey())
    }

    // MARK: 问答
    private var qaView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if history.isEmpty {
                        Text("输入问题（例如「合同的金额是多少？」），回答只依据文档片段并附页码出处；文档中找不到时会明确说明。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(history.enumerated()), id: \.offset) { _, a in
                        answerCard(a)
                    }
                }
            }.frame(maxHeight: .infinity)
            HStack {
                TextField("针对当前文档提问…", text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit { ask() }
                Button("发送") { ask() }.buttonStyle(.borderedProminent)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || generating)
                if generating { ProgressView().controlSize(.small) }
            }
        }
    }

    // MARK: 总结
    private var summaryView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("生成摘要") { generateSummary() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil || loading || generating)
                if generating { ProgressView().controlSize(.small) }
                if let s = summary {
                    Button("导出 Markdown…") { exportSummary(s) }.controlSize(.small)
                    Text("引擎：\(s.engine.displayName)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let s = summary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("全文摘要").font(.headline)
                        Text(s.abstract).font(.callout).textSelection(.enabled)
                        ForEach(Array(s.sections.enumerated()), id: \.offset) { _, sec in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(sec.heading)（第 \(sec.pageIndex + 1) 页）").font(.callout.bold())
                                Text(sec.summary).font(.caption)
                                ForEach(sec.keyPoints, id: \.self) { p in Text("• \(p)").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.frame(maxHeight: .infinity)
            } else {
                Text("点击「生成摘要」对当前文档按章节生成抽取式摘要（长文档自动分块）。").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: 目录
    private var tocView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("识别目录") { generateTOC() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil || loading)
                Button("写入书签并另存为…") { writeBookmarks() }.disabled(toc.isEmpty)
                if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
            if toc.isEmpty {
                Text("点击「识别目录」，从版面标题层级生成目录树，可写入 PDF 书签。").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(toc.enumerated()), id: \.offset) { _, item in
                    outlineRows(item, depth: 0)
                }.frame(maxHeight: .infinity)
            }
        }
    }

    private func outlineRows(_ item: TOCOutline, depth: Int) -> AnyView {
        var rows: [AnyView] = []
        rows.append(AnyView(HStack {
            Spacer().frame(width: CGFloat(depth) * 16)
            Text(item.title).font(depth == 0 ? .callout.bold() : .caption)
            Spacer()
            Text("第 \(item.pageIndex + 1) 页").font(.caption2).foregroundStyle(.secondary)
        }.contentShape(Rectangle()).onTapGesture {
            state.currentPageIndex = item.pageIndex
            NotificationCenter.default.post(name: .gerbeeJumpToPage, object: item.pageIndex)
        }))
        for child in item.children {
            rows.append(outlineRows(child, depth: depth + 1))
        }
        return AnyView(VStack(alignment: .leading, spacing: 2) { ForEach(0..<rows.count, id: \.self) { rows[$0] } })
    }

    private func answerCard(_ a: AIAnswer) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("问：" + a.question).font(.callout.bold())
            Text(a.answer).font(.callout).textSelection(.enabled)
            if !a.citations.isEmpty {
                citationList(a.citations)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func citationList(_ citations: [AIAnswer.Citation]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(citations.enumerated()), id: \.offset) { _, c in
                Button {
                    state.currentPageIndex = c.pageIndex
                    NotificationCenter.default.post(name: .gerbeeJumpToPage, object: c.pageIndex)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.magnifyingglass").font(.caption2)
                        Text("第 \(c.pageIndex + 1) 页：" + c.snippet).font(.caption2).lineLimit(1)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
        }
    }

    private func loadChunks() {
        guard let url = state.documentURL else { return }
        let opts = LayoutOptions(useOCR: useOCR)
        let password = state.currentPassword
        loading = true
        Task.detached(priority: .userInitiated) {
            do {
                let doc = try LayoutAnalyzer.analyze(url: url, options: opts, password: password)
                let c = DocumentIndexer.chunk(layout: doc)
                await MainActor.run { loading = false; chunks = c }
            } catch {
                await MainActor.run { loading = false; state.errorMessage = error.localizedDescription }
            }
        }
    }

    private func ensureChunks(_ completion: @escaping () -> Void) {
        if !chunks.isEmpty { completion(); return }
        guard let url = state.documentURL else { return }
        let opts = LayoutOptions(useOCR: useOCR)
        let password = state.currentPassword
        loading = true
        Task.detached(priority: .userInitiated) {
            do {
                let doc = try LayoutAnalyzer.analyze(url: url, options: opts, password: password)
                let c = DocumentIndexer.chunk(layout: doc)
                await MainActor.run { loading = false; chunks = c; completion() }
            } catch {
                await MainActor.run { loading = false; state.errorMessage = error.localizedDescription }
            }
        }
    }

    private func ask() {
        let q = question
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, !generating else { return }
        ensureChunks {
            generating = true
            let snapshot = chunks
            Task {
                let a = await AIAssistantService.answerAsync(question: q, chunks: snapshot)
                await MainActor.run {
                    history.append(a)
                    question = ""
                    generating = false
                    refreshAvailability()
                }
            }
        }
    }

    private func generateSummary() {
        guard !generating else { return }
        ensureChunks {
            generating = true
            let snapshot = chunks
            Task {
                let s = await AIAssistantService.summarizeAsync(chunks: snapshot)
                await MainActor.run {
                    summary = s
                    generating = false
                    refreshAvailability()
                }
            }
        }
    }

    private func generateTOC() {
        guard let url = state.documentURL else { return }
        let opts = LayoutOptions(useOCR: useOCR)
        let password = state.currentPassword
        loading = true
        Task.detached(priority: .userInitiated) {
            do {
                let doc = try LayoutAnalyzer.analyze(url: url, options: opts, password: password)
                let t = AIAssistantService.buildTOC(layout: doc)
                await MainActor.run { loading = false; toc = t }
            } catch {
                await MainActor.run { loading = false; state.errorMessage = error.localizedDescription }
            }
        }
    }

    private func exportSummary(_ s: AISummary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "summary.md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let out = panel.url else { return }
        try? AIAssistantService.markdown(s).write(to: out, atomically: true, encoding: .utf8)
        exportMessage = "摘要已导出：\(out.lastPathComponent)"
        state.showToast(exportMessage)
    }

    private func writeBookmarks() {
        guard let url = state.documentURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-目录书签.pdf"
        panel.directoryURL = url.deletingLastPathComponent()
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let out = panel.url else { return }
        func toItems(_ items: [TOCOutline]) -> [BookmarkItem] {
            items.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: toItems($0.children)) }
        }
        do {
            try DocumentEnhancement.writeBookmarks(toItems(toc), to: url, outputURL: out, password: state.currentPassword)
            exportMessage = "书签已写入：\(out.lastPathComponent)"
            state.showToast(exportMessage)
        } catch { state.errorMessage = error.localizedDescription }
    }
}
