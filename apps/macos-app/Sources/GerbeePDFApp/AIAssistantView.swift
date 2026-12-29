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
    @State private var pendingActionAfterConfirm: PendingAPIAction = .switchOnly
    /// 在途的问答 / 总结任务句柄，供「停止」按钮真正取消（否则停止后答案仍会被追加）。
    @State private var askTask: Task<Void, Never>?
    @State private var summaryTask: Task<Void, Never>?
    /// 在途的文档文字提取任务；切换文档时必须取消，避免旧文档结果覆盖新文档。
    @State private var extractTask: Task<Void, Never>?
    /// 在线 API 模式下优先直接上传 PDF 原文件给模型阅读（不支持 PDF 文件的接口会自动改为发完整文档内容）
    @AppStorage("GerbeePDF.ai.uploadRawPDFToAPI") private var uploadRawPDFToAPI = true
    /// API 模式下扫描页是否直接发图给视觉模型（免本地 OCR 等待）
    @AppStorage("GerbeePDF.ai.sendScanImagesToAPI") private var sendScanImagesToAPI = true
    /// 本次会话记录已知不支持 PDF 原件直传的服务商 ID，避免每次重复试错
    @State private var pdfUploadUnsupportedProviders: Set<UUID> = []

    private enum PendingAPIAction {
        case switchOnly
        case ask
        case summary
    }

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
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                    Text(lastAIError).font(.caption).foregroundStyle(.orange).lineLimit(3)
                    Spacer()
                    Button("AI 设置") { showSettings = true }.controlSize(.mini)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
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
                pendingActionAfterConfirm = .switchOnly
            }
            Button("同意并启用") {
                // 只确认当前选中的服务商；新增其他服务商仍需重新确认。
                if let cur = currentProvider {
                    providerStore.confirmUpload(for: cur)
                } else {
                    providerStore.confirmUpload()
                }
                let action = pendingActionAfterConfirm
                pendingActionAfterConfirm = .switchOnly
                applyEngineSwitch(to: .api)
                switch action {
                case .ask: ask()
                case .summary: generateSummary()
                case .switchOnly: break
                }
            }
        } message: {
            Text(ExternalAIUploadGate.confirmationMessage)
        }
        .onAppear { prepare() }
        .onChange(of: showSettings) { _, isShown in
            if !isShown { syncEngineStateAfterSettings() }
        }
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
                        set: { newID in
                            providerID = newID
                            if let p = providerStore.config(id: newID) {
                                providerStore.setDefault(p)
                            }
                            lastAIError = ""
                        }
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
        if newValue == .api && !(currentProvider.map { providerStore.uploadConfirmed(for: $0) } ?? false) {
            if providerStore.defaultConfig == nil {
                lastAIError = "还没有 API 配置，请先在「AI 设置」中添加并填写 API Key。"
                return
            }
            pendingActionAfterConfirm = .switchOnly
            showUploadConfirm = true
            return
        }
        applyEngineSwitch(to: newValue)
    }

    private func applyEngineSwitch(to newValue: AIEnginePreference) {
        if newValue == .local && registry.selectedModel == nil {
            lastAIError = "尚未安装本地模型，可在上方点击「下载本地模型…」或切换到「在线 API」。"
        } else {
            lastAIError = ""
        }
        enginePreference = newValue
        enginePreference.savePreference()
        if newValue == .local && registry.selectedModel != nil { localService.restart() }
        // 切换引擎时按策略决定是否需要提取本地文字
        if newValue == .local {
            if text == nil || text?.skippedOCR == true {
                extractText(force: true, forceOCR: true)
            }
        } else if newValue == .api && !canDirectUploadPDF && text == nil {
            extractText(force: false)
        }
    }

    /// 设置页关闭后同步引擎与默认服务商，防止「配置好并测试通过了 API，但 AI 助手仍停留在本地模型」的脱节问题。
    private func syncEngineStateAfterSettings() {
        var pref = AIEnginePreference.loadPreference()
        let hasLocal = registry.selectedModel != nil
        let readyAPI = providerStore.defaultConfig.map { providerStore.isReady($0) } ?? false
        if !hasLocal && readyAPI && pref == .local {
            pref = .api
            pref.savePreference()
        }
        enginePreference = pref
        if let pid = providerID, providerStore.config(id: pid) == nil {
            providerID = providerStore.defaultConfig?.id
        } else if providerID == nil {
            providerID = providerStore.defaultConfig?.id
        }
        if (pref == .api && readyAPI) || (pref == .local && hasLocal) {
            lastAIError = ""
        }
        prepareDocumentIfNeeded()
    }

    /// 当前文档是否满足直接上传 PDF 原件给在线 API 的条件（开启直传、未加密、体积 ≤ 20MB、该服务商未标记不支持）。
    private var canDirectUploadPDF: Bool {
        guard enginePreference == .api, uploadRawPDFToAPI, let url = state.documentURL else { return false }
        if let pw = state.currentPassword, !pw.isEmpty { return false }
        if let pid = currentProvider?.id, pdfUploadUnsupportedProviders.contains(pid) { return false }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
              size > 0, size <= AIPDFAttachment.maxDirectUploadBytes else { return false }
        return true
    }

    // MARK: 文档内容条

    private var documentBar: some View {
        HStack(spacing: 8) {
            if enginePreference == .api {
                Toggle("直接上传 PDF 原件给 API", isOn: $uploadRawPDFToAPI)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: uploadRawPDFToAPI) { _, on in
                        if !on && text == nil { extractText(force: false) }
                    }
                if !canDirectUploadPDF {
                    Toggle("扫描页直传图片", isOn: $sendScanImagesToAPI)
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
            }
            if !canDirectUploadPDF {
                Button("重新提取文字") {
                    extractText(force: true, forceOCR: true)
                }
                .controlSize(.small)
                .disabled(state.documentURL == nil || loadingText)
            }
            if canDirectUploadPDF, let url = state.documentURL {
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                let pages = state.document?.pageCount ?? 0
                Text("将直接上传 \(url.lastPathComponent)（\(pages) 页 · \(sizeStr)）给 API 阅读，无需等待本地提取")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else if loadingText {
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
                Text(enginePreference == .api ? "在线 API 模式：将把文档发送给您配置的在线大模型回答" : "打开 PDF 后会自动提取文字（文本层优先，扫描页自动 OCR）")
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
                        Text(enginePreference == .api
                             ? "在线 API 模式：直接把当前 PDF 上传给您配置的 API 模型，按您的提示词作答（无需本地 OCR）。"
                             : "本地模型模式：输入提示词或问题，由本机 GGUF 模型基于文档内容作答；标注的页码可点击跳转。")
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
                TextField("输入提示词或问题（例如「总结核心内容」「提取所有表格数据」「翻译成英文」）…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { ask() }
                Button("发送") { ask() }.buttonStyle(.borderedProminent)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || generating || (loadingText && !canDirectUploadPDF))
                if !history.isEmpty && !generating {
                    Button("清空") { history = []; lastAIError = "" }.controlSize(.small)
                }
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
                Text(a.isError ? "\(a.engine.displayName) · 失败" : a.engine.displayName)
                    .font(.caption2)
                    .foregroundStyle(a.isError ? .red : .secondary)
            }
            if a.isError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(a.answer).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("打开 AI 设置") { showSettings = true }.controlSize(.small)
                }.padding(.top, 2)
            } else {
                Text(a.answer).font(.callout).textSelection(.enabled)
                if !a.citations.isEmpty {
                    citationList(a.citations)
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(a.isError ? Color.red.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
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
                    state.notifications.post(name: .gerbeeJumpToPage, object: safe)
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
                    .disabled(state.documentURL == nil || (loadingText && !canDirectUploadPDF) || generating)
                if generating {
                    ProgressView().controlSize(.small)
                    Text(progressNote.isEmpty ? "正在生成总结…" : progressNote).font(.caption).foregroundStyle(.secondary)
                    Button("停止") { stopGenerating() }.controlSize(.small)
                }
                if let s = summary, s.errorMessage == nil {
                    Button("导出 Markdown…") { exportSummary(s) }.controlSize(.small)
                    Text("引擎：\(s.engine.displayName)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let s = summary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(s.title).font(.headline)
                        if let err = s.errorMessage, !err.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                    Text("生成总结失败：\(err)").font(.callout).foregroundStyle(.red).textSelection(.enabled)
                                }
                                HStack(spacing: 8) {
                                    Button("打开 AI 设置") { showSettings = true }.controlSize(.small)
                                    Button("重试") { generateSummary() }.controlSize(.small)
                                }
                            }
                            .padding(10)
                            .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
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
                    Text(enginePreference == .api
                         ? "点击「生成总结」，直接把当前 PDF 上传给在线 API 生成：一句话总结、核心要点、分章概述与结论（无需本地 OCR）。"
                         : "点击「生成总结」，把所有页面文字交给本地大模型生成：一句话总结、核心要点、分章概述与结论。")
                        .font(.caption).foregroundStyle(.secondary)
                    if enginePreference == .local {
                        Text("已自动提取文本（含扫描件 OCR）；长文档先分块总结再汇总。").font(.caption2).foregroundStyle(.tertiary)
                    }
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
                    state.notifications.post(name: .gerbeeJumpToPage, object: item.pageIndex)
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
        var pref = AIEnginePreference.loadPreference()
        let hasLocal = registry.selectedModel != nil
        let readyAPI = providerStore.defaultConfig.map { providerStore.isReady($0) } ?? false
        // 若未安装本地模型、但已配置好在线 API，自动切到「在线 API」，防止用户以为配好 API 却在跑本地模型。
        if pref == .local && !hasLocal && readyAPI {
            pref = .api
            pref.savePreference()
        }
        enginePreference = pref
        providerID = providerStore.defaultConfig?.id
        let done = UserDefaults.standard.bool(forKey: onboardingDoneKey)
        let hasEngine = hasLocal || readyAPI
        if !done && !hasEngine {
            showOnboardingSheet = true
        } else if !done && hasEngine {
            // 已有引擎（例如本地模型已安装或配置过 API）直接进入主界面并标记完成
            UserDefaults.standard.set(true, forKey: onboardingDoneKey)
        }
        if enginePreference == .local && !hasLocal && !hasEngine {
            showOnboardingSheet = true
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
        // 在线 API 开启直接上传 PDF 原件时，无需先耗时提取本地文字
        if canDirectUploadPDF { return }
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

    /// 执行提问/总结前的前置门禁校验：确保引擎就绪且在线 API 已通过当前服务商的上传确认。
    /// 若尚未确认上传，弹窗引导确认并在同意后自动继续执行原动作（绝不默默失败回退抽取式）。
    private func ensureEngineReady(for action: PendingAPIAction) -> Bool {
        if enginePreference == .local {
            if registry.selectedModel == nil {
                // 如果用户已经配好了在线 API 但忘了切引擎，帮他自动切过去并走确认流程
                if let def = providerStore.defaultConfig, providerStore.isReady(def) {
                    enginePreference = .api
                    enginePreference.savePreference()
                    providerID = providerID ?? def.id
                    return ensureEngineReady(for: action)
                }
                lastAIError = "尚未安装本地模型，也没有配置在线 API。请先在「AI 设置」中配置在线 API 或下载本地模型。"
                return false
            }
            return true
        }
        // 在线 API 检查
        guard let provider = currentProvider else {
            lastAIError = "尚未配置在线 API，请先点击「AI 设置」添加服务商并填写 API Key。"
            return false
        }
        guard providerStore.isReady(provider) else {
            lastAIError = "在线 API「\(provider.name)」配置未就绪（请检查 Base URL、模型和 API Key）。"
            return false
        }
        if !providerStore.uploadConfirmed(for: provider) {
            pendingActionAfterConfirm = action
            showUploadConfirm = true
            return false
        }
        return true
    }

    private func buildPDFAttachmentIfEligible() -> AIPDFAttachment? {
        guard canDirectUploadPDF, let url = state.documentURL else { return nil }
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              data.count <= AIPDFAttachment.maxDirectUploadBytes else { return nil }
        return AIPDFAttachment(filename: url.lastPathComponent, data: data)
    }

    private func recentChatHistory() -> [ExternalAIClient.ChatMessage] {
        var msgs: [ExternalAIClient.ChatMessage] = []
        for item in history.filter({ !$0.isError }).suffix(6) {
            msgs.append(.init(role: "user", content: item.question))
            msgs.append(.init(role: "assistant", content: item.answer))
        }
        return msgs
    }

    private func ask() {
        let q = question
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, !generating else { return }
        guard ensureEngineReady(for: .ask) else { return }
        generating = true
        lastAIError = ""
        let pref = enginePreference
        let pid = currentProvider?.id
        let pdfAttachment = buildPDFAttachmentIfEligible()
        let chatHistory = recentChatHistory()
        progressNote = pdfAttachment != nil
            ? "正在上传 PDF 原件给在线 API 分析…"
            : (pref == .local ? "正在加载本地模型并生成回答…" : "正在发送文档给在线 API 生成回答…")
        let initialDocText = text
        let pageCount = initialDocText?.pageCount ?? (state.document?.pageCount ?? 1)
        let title = documentTitle
        let docURL = state.documentURL
        let password = state.currentPassword
        let allowScanImages = sendScanImagesToAPI
        askTask = Task {
            let errorBox = AIErrorBox()
            var a: AIAnswer?

            // 1) 优先尝试直接上传 PDF 原件给在线 API
            if let pdf = pdfAttachment {
                let fileUnsupported = AIBoolBox()
                let res = await AIAssistantService.answerDocumentAsync(
                    question: q, text: initialDocText?.fullText ?? "", title: title,
                    preference: .api, providerID: pid, pageCount: pageCount,
                    pdfAttachment: pdf, history: chatHistory,
                    onError: { msg in errorBox.append(msg) },
                    onFileUploadUnsupported: { fileUnsupported.value = true })
                if fileUnsupported.value && !Task.isCancelled {
                    if let pid {
                        await MainActor.run { _ = pdfUploadUnsupportedProviders.insert(pid) }
                    }
                    await MainActor.run {
                        progressNote = "该 API 不支持直接上传 PDF 原件，正在提取文档内容发送给该 API…"
                    }
                } else {
                    a = res
                }
            }

            // 2) 本地模型路径，或不支持 PDF 原件直传时的在线 API 完整文本/视觉图片路径
            if a == nil && !Task.isCancelled {
                var currentDocText = initialDocText
                if currentDocText == nil, let url = docURL {
                    let allowOCR = pref == .local || !allowScanImages
                    currentDocText = try? await Task.detached(priority: .userInitiated, operation: {
                        try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: allowOCR)
                    }).value
                    if let extracted = currentDocText {
                        await MainActor.run {
                            if state.documentURL == url { text = extracted; textSourceURL = url }
                        }
                    }
                }
                let docText = currentDocText?.fullText ?? ""
                let actualPages = currentDocText?.pageCount ?? pageCount
                let useVision = pref == .api && allowScanImages && !(currentDocText?.emptyPages.isEmpty ?? true)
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
                var res = await AIAssistantService.answerDocumentAsync(
                    question: q, text: docText, title: title,
                    preference: pref, providerID: pid, pageCount: actualPages,
                    history: chatHistory, scanImages: scanImgs,
                    onError: { msg in errorBox.append(msg) },
                    onVisionUnsupported: { visionFailed.value = true })
                // 若 API 不支持看图，自动回退本地 OCR 后仍发给同一在线 API 重试一次
                if visionFailed.value, let url = docURL, !Task.isCancelled {
                    await MainActor.run { progressNote = "API 不支持看图，正在自动本地 OCR 并重试发送给该 API…" }
                    if let ocrResult = try? await Task.detached(priority: .userInitiated, operation: {
                        try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: true)
                    }).value {
                        await MainActor.run {
                            if state.documentURL == url { text = ocrResult; textSourceURL = url }
                        }
                        res = await AIAssistantService.answerDocumentAsync(
                            question: q, text: ocrResult.fullText, title: title,
                            preference: pref, providerID: pid, pageCount: ocrResult.pageCount,
                            history: chatHistory,
                            onError: { msg in errorBox.append(msg) })
                    }
                }
                a = res
            }

            await MainActor.run {
                // 用户已点「停止」时丢弃结果，避免答案在停止后仍被追加。
                if !Task.isCancelled, let finalAns = a, finalAns.answer != "已取消" {
                    history.append(finalAns)
                    if !finalAns.isError { question = "" }
                }
                generating = false
                progressNote = ""
                if a?.isError == true {
                    lastAIError = errorBox.text.isEmpty ? (a?.answer ?? "") : errorBox.text
                } else {
                    lastAIError = ""
                }
                askTask = nil
            }
        }
    }

    private func generateSummary() {
        guard !generating else { return }
        guard ensureEngineReady(for: .summary) else { return }
        let pref = enginePreference
        let pid = currentProvider?.id
        let pdfAttachment = buildPDFAttachmentIfEligible()
        let initialDocText = text
        let pageCount = initialDocText?.pageCount ?? (state.document?.pageCount ?? 1)
        let title = state.summary?.title ?? state.documentURL?.deletingPathExtension().lastPathComponent ?? "文档"
        let docURL = state.documentURL
        let password = state.currentPassword
        let allowScanImages = sendScanImagesToAPI
        guard docURL != nil else {
            lastAIError = "请先打开一个 PDF 文档。"
            return
        }
        generating = true
        lastAIError = ""
        progressNote = pdfAttachment != nil ? "正在上传 PDF 原件给在线 API 生成总结…" : "正在准备文档…"
        summaryTask = Task {
            let errorBox = AIErrorBox()
            var s: AISummary?

            // 1) 优先直接上传 PDF 原件给在线 API 总结
            if let pdf = pdfAttachment {
                let fileUnsupported = AIBoolBox()
                let res = await AIAssistantService.summarizeDocumentAsync(
                    text: initialDocText?.fullText ?? "", title: title, pageCount: pageCount,
                    preference: .api, providerID: pid, pdfAttachment: pdf,
                    onError: { msg in errorBox.append(msg) },
                    onProgress: { msg in Task { @MainActor in progressNote = msg } },
                    onFileUploadUnsupported: { fileUnsupported.value = true })
                if fileUnsupported.value && !Task.isCancelled {
                    if let pid {
                        await MainActor.run { _ = pdfUploadUnsupportedProviders.insert(pid) }
                    }
                    await MainActor.run {
                        progressNote = "该 API 不支持直接上传 PDF 原件，正在提取文档内容发送给该 API…"
                    }
                } else {
                    s = res
                }
            }

            // 2) 本地模型路径，或不支持 PDF 原件直传时的在线 API 完整文本/视觉图片路径
            if s == nil && !Task.isCancelled {
                var currentDocText = initialDocText
                if currentDocText == nil, let url = docURL {
                    let allowOCR = pref == .local || !allowScanImages
                    currentDocText = try? await Task.detached(priority: .userInitiated, operation: {
                        try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: allowOCR)
                    }).value
                    if let extracted = currentDocText {
                        await MainActor.run {
                            if state.documentURL == url { text = extracted; textSourceURL = url }
                        }
                    }
                }
                let docText = currentDocText?.fullText ?? ""
                let actualPages = currentDocText?.pageCount ?? pageCount
                let useVision = pref == .api && allowScanImages && !(currentDocText?.emptyPages.isEmpty ?? true)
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
                var res = await AIAssistantService.summarizeDocumentAsync(
                    text: docText, title: title, pageCount: actualPages,
                    preference: pref, providerID: pid, scanImages: scanImgs,
                    onError: { msg in errorBox.append(msg) },
                    onProgress: { msg in Task { @MainActor in progressNote = msg } },
                    onVisionUnsupported: { visionFailed.value = true })
                if visionFailed.value, let url = docURL, !Task.isCancelled {
                    await MainActor.run { progressNote = "API 不支持看图，正在自动本地 OCR 并重试发送给该 API…" }
                    if let ocrResult = try? await Task.detached(priority: .userInitiated, operation: {
                        try AIDocumentTextExtractor.extract(url: url, password: password, allowOCR: true)
                    }).value {
                        await MainActor.run {
                            if state.documentURL == url { text = ocrResult; textSourceURL = url }
                        }
                        res = await AIAssistantService.summarizeDocumentAsync(
                            text: ocrResult.fullText, title: title, pageCount: ocrResult.pageCount,
                            preference: pref, providerID: pid,
                            onError: { msg in errorBox.append(msg) },
                            onProgress: { msg in Task { @MainActor in progressNote = msg } })
                    }
                }
                s = res
            }

            await MainActor.run {
                // 用户已点「停止」时丢弃结果，避免残缺总结覆盖界面。
                if !Task.isCancelled, let finalSummary = s {
                    summary = finalSummary
                    if let err = finalSummary.errorMessage, !err.isEmpty {
                        lastAIError = err
                    } else {
                        lastAIError = ""
                    }
                }
                generating = false
                progressNote = ""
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
