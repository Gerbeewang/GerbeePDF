// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit

/// #13 AI 助手面板：
/// - 首次使用引导安装本地模型（不强制，可切换在线 API 或先跳过）；
/// - 自动提取 PDF 文本（文本层优先，扫描页自动 OCR）喂给大模型；
/// - 本地 GGUF 模型与在线 API 一键切换；
/// - 问答 / 长文档总结（真实大模型）/ 智能目录。
struct AIAssistantSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var registry = LLMModelRegistry.shared
    @ObservedObject private var localService = LocalLLMService.shared
    @ObservedObject private var downloads = LLMDownloadManager.shared
    @ObservedObject private var providerStore = AIProviderStore.shared

    @State private var tab = 0 // 0 问答 1 总结 2 目录
    @State private var enginePreference: AIEnginePreference = AIEnginePreference.loadPreference()
    @State private var providerID: UUID?
    @State private var text: AIDocumentText?
    @State private var textSourceURL: URL?
    @State private var loadingText = false
    @State private var loadingProgress: Double = 0
    @State private var question = ""
    @State private var history: [AIAnswer] = []
    @State private var summary: AISummary?
    @State private var toc: [TOCOutline] = []
    @State private var exportMessage = ""
    @State private var generating = false
    @State private var progressNote = ""
    @State private var lastAIError = ""
    @State private var showOnboardingSheet = false
    @State private var showSettings = false
    @State private var showUploadConfirm = false
    @State private var pendingSwitchToAPI = false
    /// 在途的问答 / 总结任务句柄，供「停止」按钮真正取消（否则停止后答案仍会被追加）。
    @State private var askTask: Task<Void, Never>?
    @State private var summaryTask: Task<Void, Never>?
    /// 在途的文档文字提取任务；切换文档时必须取消，避免旧文档结果覆盖新文档。
    @State private var extractTask: Task<Void, Never>?
    /// API 模式下扫描页是否直接发图给视觉模型（免本地 OCR 等待）
    @AppStorage("GerbeePDF.ai.sendScanImagesToAPI") private var sendScanImagesToAPI = true

    private let onboardingDoneKey = "GerbeePDF.ai.onboardingDone"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            engineBar
            documentBar
            Picker("功能", selection: $tab) {
                Text("AI 问答").tag(0)
                Text("长文档总结").tag(1)
                Text("智能目录").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(width: 340)
            .labelsHidden()
            if !lastAIError.isEmpty {
                Text(lastAIError).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
            Divider()
            switch tab {
            case 0: qaView
            case 1: summaryView
            default: tocView
            }
        }
        .padding(22)
        .frame(width: 860, height: 680)
        .sheet(isPresented: $showSettings) {
            AISettingsSheet()
                .environmentObject(state)
        }
        .sheet(isPresented: $showOnboardingSheet) {
            AIOnboardingSheet(
                onDownloadLocal: { downloadRecommended() },
                onConfigureAPI: {
                    UserDefaults.standard.set(true, forKey: onboardingDoneKey)
                    showOnboardingSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showSettings = true
                    }
                },
                onQuickExtract: {
                    UserDefaults.standard.set(true, forKey: onboardingDoneKey)
                    showOnboardingSheet = false
                            },
                onClose: {
                    UserDefaults.standard.set(true, forKey: onboardingDoneKey)
                    showOnboardingSheet = false
                            }
            )
        }
        .alert("确认使用在线 API？", isPresented: $showUploadConfirm) {
            Button("取消", role: .cancel) {
                pendingSwitchToAPI = false
            }
            Button("同意并启用") {
                // 只确认当前选中的服务商；新增其他服务商仍需重新确认。
                if let cur = providerID.flatMap({ providerStore.config(id: $0) }) ?? providerStore.defaultConfig {
                    providerStore.confirmUpload(for: cur)
                } else {
                    providerStore.confirmUpload()
                }
                pendingSwitchToAPI = false
                applyEngineSwitch(to: .api)
            }
        } message: {
            Text(ExternalAIUploadGate.confirmationMessage)
        }
        .onAppear { prepare() }
        .onChange(of: state.documentURL) { _, _ in resetForNewDocument() }
    }

    // MARK: 顶部

    private var header: some View {
        HStack {
            Text("AI 助手").font(.title2.bold())
            Text(activeEngineLabel).font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Capsule())
            Spacer()
            Button { showSettings = true } label: { Label("AI 设置", systemImage: "gearshape") }
                .controlSize(.small)
            Button("关闭") { dismiss() }
        }
    }

    private var activeEngineLabel: String {
        switch enginePreference {
        case .local:
            return registry.selectedModel.map { "本地模型：\($0.name)" } ?? "本地模型（未安装）"
        case .api:
            if let p = currentProvider {
                return "在线 API：\(p.name) / \(p.modelID)"
            }
            return "在线 API（未配置）"
        }
    }

    // MARK: 首次使用引导弹窗

    // MARK: 引擎切换条

    /// 文档标题：优先 PDF 元数据标题，其次提取文本首行（非页标记），最后文件名。
    private var documentTitle: String {
        if let t = state.summary?.title, !t.trimmingCharacters(in: .whitespaces).isEmpty { return t }
        if let t = text, let first = t.fullText.split(separator: "\n")
            .map({ String($0).trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty && !$0.hasPrefix("【第") }) {
            return String(first.prefix(40))
        }
        return state.documentURL?.deletingPathExtension().lastPathComponent ?? "文档"
    }

    private var currentProvider: AIAPIProvider? {
        providerID.flatMap { providerStore.config(id: $0) } ?? providerStore.defaultConfig
    }

    private var engineBar: some View {
        HStack(spacing: 8) {
            Picker("引擎", selection: Binding(
                get: { enginePreference },
                set: { switchEngine(to: $0) }
            )) {
                ForEach(AIEnginePreference.allCases, id: \.self) { p in
                    Label(p.displayName, systemImage: p.iconName).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 420)
            .labelsHidden()

            switch enginePreference {
            case .local:
                if registry.selectedModel != nil {
                    Picker("模型", selection: Binding(
                        get: { registry.selectedModelID },
                        set: { registry.selectedModelID = $0; localService.restart() }
                    )) {
                        ForEach(registry.models.filter(\.exists)) { m in
                            Text(m.pickerTitle).tag(m.id)
                        }
                    }
                    .frame(width: 220)
                } else {
                    Button("下载本地模型…") {
                        showOnboardingSheet = true
                        UserDefaults.standard.set(false, forKey: onboardingDoneKey)
                    }.controlSize(.small)
                }
            case .api:
                if !providerStore.configs.isEmpty {
                    Picker("API", selection: Binding(
                        get: { providerID ?? providerStore.defaultConfig?.id ?? UUID() },
                        set: { providerID = $0 }
                    )) {
                        ForEach(providerStore.configs) { p in
                            Text("\(p.name) · \(p.modelID)").tag(p.id)
                        }
                    }
                    .frame(width: 220)
                } else {
                    Button("配置在线 API…") { showSettings = true }.controlSize(.small)
                }
            }
            Spacer()
            if localService.isReady && enginePreference == .local {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill").foregroundStyle(.green)
                    Text(localService.stateDescription).font(.caption2)
                }
            }
        }
    }

    private func switchEngine(to newValue: AIEnginePreference) {
        // 按当前选中的服务商判断是否已确认上传（新增服务商必须重新确认）。
        let currentProvider = providerID.flatMap { providerStore.config(id: $0) } ?? providerStore.defaultConfig
        if newValue == .api && !(currentProvider.map { providerStore.uploadConfirmed(for: $0) } ?? false) {
            if providerStore.defaultConfig == nil {
                lastAIError = "还没有 API 配置，请先在「AI 设置」中添加并填写 API Key。"
                return
            }
            pendingSwitchToAPI = true
            showUploadConfirm = true
            return
        }
        applyEngineSwitch(to: newValue)
    }

    private func applyEngineSwitch(to newValue: AIEnginePreference) {
        if newValue == .local && registry.selectedModel == nil {
            lastAIError = "尚未安装本地模型，可在上方点击「下载本地模型…」或到 AI 设置中安装。"
        } else {
            lastAIError = ""
        }
        enginePreference = newValue
        enginePreference.savePreference()
        if newValue == .local && registry.selectedModel != nil { localService.restart() }
        // 切换引擎时若文档尚未做 OCR（或需要补做 OCR），自动按当前引擎策略重新提取
        if newValue == .local, let t = text, t.skippedOCR {
            extractText(force: true, forceOCR: true)
        } else if newValue == .api, sendScanImagesToAPI, text == nil {
            extractText(force: false)
        }
    }

    // MARK: 文档内容条

    private var documentBar: some View {
        HStack(spacing: 8) {
            Button("重新提取文字") {
                extractText(force: true, forceOCR: true)
            }
            .controlSize(.small)
            .disabled(state.documentURL == nil || loadingText)
            if enginePreference == .api {
                Toggle("扫描页直传图片（免 OCR）", isOn: $sendScanImagesToAPI)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: sendScanImagesToAPI) { _, on in
                        if !on, let t = text, t.skippedOCR {
                            extractText(force: true, forceOCR: true)
                        } else if on {
                            extractText(force: true, forceOCR: false)
                        }
                    }
            }
            if loadingText {
                ProgressView(value: loadingProgress).frame(width: 100).controlSize(.small)
                Text("正在读取文档 \(Int(loadingProgress * 100))%…").font(.caption).foregroundStyle(.secondary)
            } else if let t = text {
                if t.skippedOCR && enginePreference == .api && sendScanImagesToAPI {
                    Text("已秒读 \(t.characterCount) 字 · \(t.pageCount) 页 · \(t.emptyPages.count) 页扫描件将直传 API 看图（免 OCR）")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("已提取 \(t.characterCount) 字 · \(t.pageCount) 页" + (t.usedOCR ? " · 其中 \(t.ocrPages.count) 页自动 OCR" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if !t.emptyPages.isEmpty {
                        Text("· \(t.emptyPages.count) 页无文字").font(.caption).foregroundStyle(.orange)
                    }
                }
            } else {
                Text(enginePreference == .api ? "打开 PDF 后直接秒读文本层；扫描页免 OCR 直传 API 看图" : "打开 PDF 后会自动提取文字（文本层优先，扫描页自动 OCR）")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: 问答

    private var qaView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if history.isEmpty {
                        Text("输入问题（例如「这份文档的核心结论是什么？」）。回答由当前引擎基于全文内容生成，扫描件也会自动 OCR 后交给模型；标注的页码可点击跳转。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(history.enumerated()), id: \.offset) { _, a in
                        answerCard(a)
                    }
                    if generating {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(progressNote.isEmpty ? "正在生成回答…" : progressNote).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.frame(maxHeight: .infinity)
            HStack {
                TextField("针对当前文档提问…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { ask() }
                Button("发送") { ask() }.buttonStyle(.borderedProminent)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || generating || loadingText)
                if generating {
                    Button("停止") { stopGenerating() }.controlSize(.small)
                }
            }
        }
    }

    private func answerCard(_ a: AIAnswer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("问：" + a.question).font(.callout.bold())
                Spacer()
                Text(a.engine.displayName).font(.caption2).foregroundStyle(.secondary)
            }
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
                    // 钳制到文档实际页数内：模型幻觉的越界页码不得写入 currentPageIndex
                    // （否则缩略图高亮丢失、页码 HUD 显示不存在的页）。
                    let pageCount = state.document?.pageCount ?? 1
                    let safe = min(max(0, c.pageIndex), max(0, pageCount - 1))
                    state.currentPageIndex = safe
                    NotificationCenter.default.post(name: .gerbeeJumpToPage, object: safe)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.magnifyingglass").font(.caption2)
                        Text("第 \(c.pageIndex + 1) 页：" + c.snippet).font(.caption2).lineLimit(1)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
        }
    }

    // MARK: 总结

    private var summaryView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("生成总结") { generateSummary() }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || loadingText || generating)
                if generating {
                    ProgressView().controlSize(.small)
                    Text(progressNote.isEmpty ? "正在生成总结…" : progressNote).font(.caption).foregroundStyle(.secondary)
                    Button("停止") { stopGenerating() }.controlSize(.small)
                }
                if let s = summary {
                    Button("导出 Markdown…") { exportSummary(s) }.controlSize(.small)
                    Text("引擎：\(s.engine.displayName)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let s = summary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(s.title).font(.headline)
                        if s.engine == .extractive {
                            Text("当前为内部抽取式兜底（未成功调用本地模型或在线 API），请检查模型是否已安装、API 是否已配置并确认上传。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if !s.abstract.isEmpty {
                            Text("全文摘要").font(.callout.bold())
                            Text(s.abstract).font(.callout).textSelection(.enabled)
                        }
                        if !s.keyPoints.isEmpty {
                            Text("核心要点").font(.callout.bold())
                            ForEach(Array(s.keyPoints.enumerated()), id: \.offset) { _, p in
                                Text("• \(p)").font(.callout).textSelection(.enabled)
                            }
                        }
                        if !s.sections.isEmpty {
                            Text("分章概述").font(.callout.bold())
                            ForEach(Array(s.sections.enumerated()), id: \.offset) { _, sec in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sec.heading).font(.callout.bold())
                                    Text(sec.summary).font(.callout).textSelection(.enabled)
                                    ForEach(sec.keyPoints, id: \.self) { p in
                                        Text("• \(p)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("点击「生成总结」，把所有页面文字交给大模型生成：一句话总结、核心要点、分章概述与结论。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("已自动提取文本（含扫描件 OCR）；长文档先分块总结再汇总。").font(.caption2).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: 目录

    private var tocView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("识别目录") { generateTOC() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil || loadingText)
                Button("写入书签并另存为…") { writeBookmarks() }.disabled(toc.isEmpty)
                if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
            if toc.isEmpty {
                Text("点击「识别目录」，从版面标题层级生成目录树，可写入 PDF 书签。").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(toc) { item in tocEditableRows(item, depth: 0) }
                    }
                }.frame(maxHeight: .infinity)
            }
        }
    }

    private func tocEditableRows(_ item: TOCOutline, depth: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Spacer().frame(width: CGFloat(depth) * 14)
                TextField("标题", text: bindingForTitle(id: item.id, value: item.title))
                    .textFieldStyle(.plain).font(depth == 0 ? .callout.bold() : .caption)
                Text("第")
                TextField("页", text: bindingForPage(id: item.id, value: "\(item.pageIndex + 1)"))
                    .textFieldStyle(.roundedBorder).font(.caption2).frame(width: 40)
                Text("页").font(.caption2)
                Button {
                    state.currentPageIndex = item.pageIndex
                    NotificationCenter.default.post(name: .gerbeeJumpToPage, object: item.pageIndex)
                } label: { Image(systemName: "arrow.right.circle") }.buttonStyle(.borderless).font(.caption2)
            }
            ForEach(item.children) { child in tocEditableRows(child, depth: depth + 1) }
        })
    }

    private func bindingForTitle(id: UUID, value: String) -> Binding<String> {
        Binding(get: { findTOC(id, in: toc)?.title ?? value }, set: { newValue in updateTOC(id) { $0.title = newValue } })
    }

    private func bindingForPage(id: UUID, value: String) -> Binding<String> {
        Binding(get: {
            if let t = findTOC(id, in: toc) { return "\(t.pageIndex + 1)" }
            return value
        }, set: { newValue in
            if let p = Int(newValue) { updateTOC(id) { $0.pageIndex = max(0, p - 1) } }
        })
    }

    private func findTOC(_ id: UUID, in items: [TOCOutline]) -> TOCOutline? {
        for it in items {
            if it.id == id { return it }
            if let f = findTOC(id, in: it.children) { return f }
        }
        return nil
    }

    private func updateTOC(_ id: UUID, _ mutate: (inout TOCOutline) -> Void) {
        func walk(_ list: inout [TOCOutline]) -> Bool {
            for i in list.indices {
                if list[i].id == id { mutate(&list[i]); return true }
                if walk(&list[i].children) { return true }
            }
            return false
        }
        var copy = toc
        if walk(&copy) { toc = copy }
    }

    // MARK: 流程

    private func stopGenerating() {
        askTask?.cancel()
        askTask = nil
        summaryTask?.cancel()
        summaryTask = nil
        generating = false
        progressNote = ""
        // 本地模型：取消令牌会让 Helper 的 poll 循环抛 CancellationError；再立即终止进程释放内存。
        if enginePreference == .local { localService.releaseMemory() }
    }

    private func prepare() {
        providerStore.migrateLegacyIfNeeded()
        enginePreference = AIEnginePreference.loadPreference()
        let done = UserDefaults.standard.bool(forKey: onboardingDoneKey)
        let hasEngine = registry.selectedModel != nil || (providerStore.defaultConfig.map { providerStore.isReady($0) } ?? false)
        if !done && !hasEngine {
            showOnboardingSheet = true
        } else if !done && hasEngine {
            // 已有引擎（例如本地模型已安装或配置过 API）直接进入主界面并标记完成
            UserDefaults.standard.set(true, forKey: onboardingDoneKey)
        }
        if enginePreference == .local && registry.selectedModel == nil {
            if !hasEngine {
                showOnboardingSheet = true
            }
        }
        prepareDocumentIfNeeded()
    }

    private func resetForNewDocument() {
        text = nil
        textSourceURL = nil
        history = []
        summary = nil
        toc = []
        lastAIError = ""
        prepareDocumentIfNeeded()
    }

    private func prepareDocumentIfNeeded() {
        guard state.documentURL != nil else { return }
        extractText(force: false)
    }

    private func extractText(force: Bool, forceOCR: Bool = false) {
        guard let url = state.documentURL else { return }
        if !force, text != nil, textSourceURL == url { return }
        loadingText = true
        loadingProgress = 0
        let password = state.currentPassword
        // Issue #25：在线 API + 开启「扫描页直传图片」时跳过慢速本地 OCR，仅秒读文本层！
        let allowOCR = forceOCR || enginePreference == .local || !sendScanImagesToAPI
        // 取消上一次提取：否则切换文档时旧文档的提取结果可能后完成并覆盖 text，
        // 导致随后提问把「旧文档全文」发送给在线 API（隐私风险）。
        extractTask?.cancel()
        extractTask = Task.detached(priority: .userInitiated) {
            do {
                let result = try AIDocumentTextExtractor.extract(url: url, password: password,
                                                                  allowOCR: allowOCR,
                                                                  progress: { p in
                    Task { @MainActor in loadingProgress = p }
                })
                await MainActor.run {
                    // 复核文档未切换且任务未被取消，才允许写回。
                    guard state.documentURL == url, !Task.isCancelled else { return }
                    text = result
                    textSourceURL = url
                    loadingText = false
                }
            } catch {
                await MainActor.run {
                    guard state.documentURL == url, !Task.isCancelled else { return }
                    loadingText = false
                    lastAIError = error.localizedDescription
                }
            }
        }
    }

    private var recommendedModel: LLMCatalogModel? {
        LLMCatalog.models.first(where: \.recommended) ?? LLMCatalog.models.first
    }

    private func downloadRecommended() {
        guard let model = recommendedModel, !downloads.isDownloading(modelID: model.id) else { return }
        Task {
            let dir = GerbeeAIPaths.llmModels.appendingPathComponent(model.directoryName, isDirectory: true)
            let ok = await downloads.download(model: model, to: dir)
            await MainActor.run {
                registry.scanDisk()
                if ok {
                    if let installed = registry.models.first(where: \.exists) {
                        if registry.selectedModelID.isEmpty { registry.selectedModelID = installed.id }
                    }
                    enginePreference = .local
                    enginePreference.savePreference()
                    UserDefaults.standard.set(true, forKey: onboardingDoneKey)
                                showOnboardingSheet = false
                    prepareDocumentIfNeeded()
                    lastAIError = ""
                } else if let task = downloads.task(for: model.id), case .failed(let msg) = task.state {
                    lastAIError = "下载失败：\(msg)"
                }
            }
        }
    }

    private func ask() {
        let q = question
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, !generating else { return }
        generating = true
        progressNote = enginePreference == .local ? "正在加载本地模型并生成回答…" : "正在生成回答…"
        lastAIError = ""
        let pref = enginePreference
        let pid = providerID
        let currentDocText = text
        let docText = currentDocText?.fullText ?? ""
        let pageCount = currentDocText?.pageCount ?? (state.document?.pageCount ?? 1)
        let title = documentTitle
        let docURL = state.documentURL
        let password = state.currentPassword
        let useVision = pref == .api && sendScanImagesToAPI && !(currentDocText?.emptyPages.isEmpty ?? true)
        askTask = Task {
            let errorBox = AIErrorBox()
            var scanImgs: [(pageIndex: Int, jpeg: Data)] = []
            if useVision {
                await MainActor.run { progressNote = "正在渲染扫描页直传 API 看图…" }
                scanImgs = await Task.detached(priority: .userInitiated) {
                    guard let url = docURL, let empty = currentDocText?.emptyPages else { return [(Int, Data)]() }
                    return empty.prefix(8).compactMap { idx in
                        AIDocumentTextExtractor.renderPageJPEG(url: url, pageIndex: idx, password: password).map { (idx, $0) }
                    }
                }.value
            }
            let visionFailed = AIBoolBox()
            var a = await AIAssistantService.answerDocumentAsync(
                question: q, text: docText, title: title,
                preference: pref, providerID: pid, pageCount: pageCount, scanImages: scanImgs,
                onError: { msg in errorBox.append(msg) },
                onVisionUnsupported: { visionFailed.value = true })
            // 若 API 不支持看图，自动回退本地 OCR + 重试一次
            if visionFailed.value, let url = docURL, !Task.isCancelled {
                await MainActor.run { progressNote = "API 不支持看图，正在自动回退本地 OCR 并重试…" }
                if let ocrResult = try? await Task.detached(priority: .userInitiated, operation: {
                    try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: true)
                }).value {
                    await MainActor.run {
                        if state.documentURL == url { text = ocrResult; textSourceURL = url }
                    }
                    a = await AIAssistantService.answerDocumentAsync(
                        question: q, text: ocrResult.fullText, title: title,
                        preference: pref, providerID: pid, pageCount: ocrResult.pageCount,
                        onError: { msg in errorBox.append(msg) })
                }
            }
            await MainActor.run {
                // 用户已点「停止」时丢弃结果，避免答案在停止后仍被追加。
                if !Task.isCancelled && a.answer != "已取消" { history.append(a) }
                question = ""
                generating = false
                progressNote = ""
                lastAIError = errorBox.text
                askTask = nil
            }
        }
    }

    private func generateSummary() {
        guard !generating else { return }
        let pref = enginePreference
        let pid = providerID
        let currentDocText = text
        let docText = currentDocText?.fullText ?? ""
        let pageCount = currentDocText?.pageCount ?? (state.document?.pageCount ?? 1)
        let title = state.summary?.title ?? state.documentURL?.deletingPathExtension().lastPathComponent ?? "文档"
        let docURL = state.documentURL
        let password = state.currentPassword
        let useVision = pref == .api && sendScanImagesToAPI && !(currentDocText?.emptyPages.isEmpty ?? true)
        guard !docText.isEmpty || useVision else {
            lastAIError = "文档文字尚未提取完成或没有可提取的文字。"
            return
        }
        generating = true
        lastAIError = ""
        progressNote = ""
        summaryTask = Task {
            let errorBox = AIErrorBox()
            var scanImgs: [(pageIndex: Int, jpeg: Data)] = []
            if useVision {
                await MainActor.run { progressNote = "正在渲染扫描页直传 API 看图…" }
                scanImgs = await Task.detached(priority: .userInitiated) {
                    guard let url = docURL, let empty = currentDocText?.emptyPages else { return [(Int, Data)]() }
                    return empty.compactMap { idx in
                        AIDocumentTextExtractor.renderPageJPEG(url: url, pageIndex: idx, password: password).map { (idx, $0) }
                    }
                }.value
            }
            let visionFailed = AIBoolBox()
            var s = await AIAssistantService.summarizeDocumentAsync(
                text: docText, title: title, pageCount: pageCount,
                preference: pref, providerID: pid, scanImages: scanImgs,
                onError: { msg in errorBox.append(msg) },
                onProgress: { msg in Task { @MainActor in progressNote = msg } },
                onVisionUnsupported: { visionFailed.value = true })
            if visionFailed.value, let url = docURL, !Task.isCancelled {
                await MainActor.run { progressNote = "API 不支持看图，正在自动回退本地 OCR 并重试…" }
                if let ocrResult = try? await Task.detached(priority: .userInitiated, operation: {
                    try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: true)
                }).value {
                    await MainActor.run {
                        if state.documentURL == url { text = ocrResult; textSourceURL = url }
                    }
                    s = await AIAssistantService.summarizeDocumentAsync(
                        text: ocrResult.fullText, title: title, pageCount: ocrResult.pageCount,
                        preference: pref, providerID: pid,
                        onError: { msg in errorBox.append(msg) },
                        onProgress: { msg in Task { @MainActor in progressNote = msg } })
                }
            }
            await MainActor.run {
                // 用户已点「停止」时丢弃结果，避免残缺总结覆盖界面。
                if !Task.isCancelled { summary = s }
                generating = false
                progressNote = ""
                lastAIError = errorBox.text
                summaryTask = nil
            }
        }
    }

    private func generateTOC() {
        guard let url = state.documentURL else { return }
        let opts = LayoutOptions(useOCR: true)
        loadingText = true
        let pw = state.currentPassword
        Task.detached(priority: .userInitiated) {
            do {
                let doc = try LayoutAnalyzer.analyze(url: url, options: opts, password: pw)
                let t = AIAssistantService.buildTOC(layout: doc)
                await MainActor.run { loadingText = false; toc = t }
            } catch {
                await MainActor.run { loadingText = false; state.errorMessage = error.localizedDescription }
            }
        }
    }

    private func exportSummary(_ s: AISummary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (state.documentURL?.deletingPathExtension().lastPathComponent ?? "summary") + "-总结.md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let md = AIAssistantService.markdown(s)
        do {
            try md.write(to: out, atomically: true, encoding: .utf8)
            exportMessage = "总结已导出：\(out.lastPathComponent)"
            state.showToast(exportMessage)
        } catch {
            // 写入失败（磁盘满、目录无写权限、外接盘已拔出）必须如实报错，不能仍提示成功。
            exportMessage = "导出失败：\(error.localizedDescription)"
            state.errorMessage = error.localizedDescription
        }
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
        let pw = state.currentPassword
        do {
            let r = try BookmarkService.writeLossless(toItems(toc), to: url, outputURL: out, password: pw)
            exportMessage = "书签已写入：\(out.lastPathComponent)（\(r.bookmarkCount) 条，保留批注 \(r.preservedAnnotationCount)）"
            state.showToast(exportMessage)
        } catch { state.errorMessage = error.localizedDescription }
    }
}

/// 收集异步生成过程中的降级/失败提示（线程安全）。
final class AIErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func append(_ msg: String) { lock.lock(); messages.append(msg); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return Array(Set(messages)).sorted().joined(separator: "；") }
}

private final class AIBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); defer { lock.unlock() }; flag = newValue }
    }
}


/// AI 设置独立弹窗（本地模型管理 + 在线 API 配置 + 预设服务商 + 推理参数）。
struct AISettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("AI 设置", systemImage: "sparkles").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            AIExternalSettingsView()
        }
        .frame(width: 760, height: 640)
    }
}
