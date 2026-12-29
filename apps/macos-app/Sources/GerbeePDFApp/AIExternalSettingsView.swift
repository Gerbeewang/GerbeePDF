// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// 设置 → AI 助手（参考 GerbeeTranslate 的「本地 LLM 设置 + API 配置」合一）：
/// - 默认引擎选择（本地模型 / 在线 API）；
/// - 本地 GGUF 模型：下载目录（内置 4 个开源模型，含推荐）、已安装列表、导入 GGUF、选择、删除；
/// - 在线 API：多配置增删改、默认配置、测试连接、获取模型列表、首次上传确认、Key 存系统钥匙串；
/// - 推理参数与内存管理（空闲自动释放 / 立即释放）。
struct AIExternalSettingsView: View {
    @ObservedObject private var registry = LLMModelRegistry.shared
    @ObservedObject private var service = LocalLLMService.shared
    @ObservedObject private var downloads = LLMDownloadManager.shared
    @ObservedObject private var providerStore = AIProviderStore.shared

    @State private var enginePreference: AIEnginePreference = AIEnginePreference.loadPreference()
    @State private var showImporter = false
    @State private var errorMessage: String?
    /// 正在导入 GGUF（拷贝数 GB 文件，主线程不可阻塞）
    @State private var importingModel = false
    @State private var showError = false
    @State private var pendingDeletion: InstalledLLMModel?
    @State private var editingProvider: AIAPIProvider?
    @State private var editingPreset: AIProviderPreset?
    @State private var showUploadConfirm = false
    @State private var testResults: [UUID: String] = [:]
    @State private var localTestResult = ""
    @State private var testingLocal = false
    @State private var testingID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                engineSection
                localModelSection
                installedSection
                downloadCatalogSection
                importSection
                apiSection
                inferenceParamsSection
                memorySection
                pathSection
            }
            .padding(12)
        }
        .sheet(item: $editingProvider) { provider in
            AIProviderEditorView(provider: provider,
                                 preset: editingPreset,
                                 isNew: !providerStore.configs.contains(where: { $0.id == provider.id })) { updated, key in
                try providerStore.store(updated, apiKey: key)
                testResults[updated.id] = nil
                // 本机未安装本地模型时，保存可用在线 API 后自动将默认引擎切换为「在线 API」，
                // 避免用户填好 Key 回去使用却因默认仍停在「本地模型」而报错。
                if registry.selectedModel == nil && providerStore.isReady(updated) {
                    enginePreference = .api
                    enginePreference.savePreference()
                }
                editingProvider = nil
                editingPreset = nil
            } onCancel: {
                editingProvider = nil
                editingPreset = nil
            }
        }
        .confirmationDialog("删除模型文件？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { model in
            Button("删除模型文件", role: .destructive) { deleteModel(model) }
            Button("取消", role: .cancel) {}
        } message: { model in
            Text("将从磁盘删除 \(URL(fileURLWithPath: model.path).lastPathComponent)，无法恢复。")
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { importModel(url) }
            case .failure(let error):
                errorMessage = error.localizedDescription
                showError = true
            }
        }
        .alert("操作失败", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
        .alert("确认启用在线 API？", isPresented: $showUploadConfirm) {
            Button("取消", role: .cancel) {}
            Button("同意并启用") {
                if let cur = providerStore.defaultConfig {
                    providerStore.confirmUpload(for: cur)
                } else {
                    providerStore.confirmUpload()
                }
                enginePreference = .api
                enginePreference.savePreference()
            }
        } message: {
            Text(ExternalAIUploadGate.confirmationMessage)
        }
        .onAppear {
            registry.scanDisk()
            providerStore.migrateLegacyIfNeeded()
        }
    }

    // MARK: 引擎选择

    private var engineSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("默认 AI 引擎").font(.headline)
                Picker("默认 AI 引擎", selection: Binding(
                    get: { enginePreference },
                    set: { newValue in
                        let cur = providerStore.defaultConfig
                        if newValue == .api && !(cur.map { providerStore.uploadConfirmed(for: $0) } ?? false) {
                            showUploadConfirm = true
                            return
                        }
                        enginePreference = newValue
                        enginePreference.savePreference()
                    }
                )) {
                    ForEach(AIEnginePreference.allCases, id: \.self) { p in
                        Label(p.displayName, systemImage: p.iconName).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                Text("「本地模型」使用已安装的 GGUF 模型（离线）；「在线 API」优先直接把 PDF 原件上传给您配置的在线大模型（不支持原件的接口自动改为发送提取文本/扫描图）。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    statusPill(ok: registry.selectedModel != nil,
                               text: registry.selectedModel.map { "本地模型：\($0.name)" } ?? "未安装本地模型")
                    statusPill(ok: providerStore.defaultConfig.map { providerStore.isReady($0) } ?? false,
                               text: providerStore.defaultConfig.map { "在线 API：\($0.name)" } ?? "未配置在线 API")
                }
                .font(.caption)
            }.padding(4)
        }
    }

    private func statusPill(ok: Bool, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? .green : .secondary)
            Text(text).foregroundStyle(ok ? .primary : .secondary).lineLimit(1)
        }
    }

    // MARK: 本地模型

    private var localModelSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("本地大模型（GGUF，全程离线）").font(.headline)
                Text("运行状态：\(service.stateDescription)").font(.callout)
                    .foregroundStyle(service.isReady ? .green : .secondary)
                if !service.backendDescription.isEmpty {
                    Text("推理后端：\(service.backendDescription)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if service.lastGenTokens > 0 {
                    Text("上次推理：\(service.lastGenTokens) tokens · \(service.lastTotalMs)ms · 首字 \(service.lastTTFTms)ms")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                HStack {
                    Text("模型文件独立于应用存放，升级/删除 App 不会丢失模型（路径见下方）。").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    if registry.selectedModel != nil {
                        Button(testingLocal ? "测试中…" : "测试本地模型") { testLocalModel() }
                            .controlSize(.small)
                            .disabled(testingLocal || service.runtimeState == .busy || service.runtimeState == .launching)
                    }
                }
                if !localTestResult.isEmpty {
                    Text(localTestResult).font(.caption2).foregroundStyle(localTestResult.hasPrefix("测试通过") ? .green : .orange)
                }
            }.padding(4)
        }
    }

    private var installedSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已安装的本地模型").font(.headline)
                    Spacer()
                    Button("重新扫描") { registry.scanDisk() }.controlSize(.small)
                }
                if registry.models.filter(\.exists).isEmpty {
                    Text("尚未安装本地模型。请在下方「下载模型」中下载，或导入 GGUF 文件；也可以切换到「在线 API」。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(registry.models.filter(\.exists)) { model in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name).font(.system(size: 13, weight: .medium))
                                HStack(spacing: 8) {
                                    Text(model.parameterCount)
                                    Text(model.quantization)
                                    Text(model.sizeText)
                                    Text("上下文 \(model.contextLength)")
                                }.font(.caption2).foregroundStyle(.secondary)
                                Text(model.path).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            if model.id == registry.selectedModelID {
                                Text("当前使用").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 4))
                            } else {
                                Button("使用") {
                                    registry.selectedModelID = model.id
                                    service.restart()
                                }.controlSize(.small)
                            }
                            Button(role: .destructive) { pendingDeletion = model } label: { Image(systemName: "trash") }
                                .controlSize(.small).buttonStyle(.borderless)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }.padding(4)
        }
    }

    private var downloadCatalogSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("下载模型（开源 GGUF）").font(.headline)
                ForEach(LLMCatalog.models) { model in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(model.name).font(.system(size: 13, weight: .medium))
                                if model.recommended {
                                    Text("推荐").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.green.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                            }
                            Text(model.summary).font(.caption).foregroundStyle(.secondary)
                            Text("\(ByteCountFormatter.string(fromFileByteCount: model.totalBytes)) · \(model.license)").font(.caption2).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        if registry.isInstalled(model) {
                            Label("已安装", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        } else if let task = downloads.task(for: model.id) {
                            VStack(alignment: .trailing, spacing: 3) {
                                ProgressView(value: task.progress).frame(width: 110)
                                Text(task.stateText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                Button("取消") { task.cancel() }.controlSize(.mini)
                            }
                        } else {
                            Button("下载") {
                                Task { await download(model) }
                            }.controlSize(.small)
                        }
                    }
                    .padding(.vertical, 3)
                }
                if !downloads.tasks.isEmpty {
                    HStack {
                        Spacer()
                        Button("清除已完成") { downloads.clearFinished() }.controlSize(.small)
                    }
                }
            }.padding(4)
        }
    }

    private var importSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text("导入模型").font(.headline)
                HStack {
                    Button("导入 GGUF 模型文件…") { showImporter = true }
                    Text("任何 llama.cpp 支持的 GGUF 模型都可以导入使用（复制到 LLMModels 目录）。").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(4)
        }
    }

    // MARK: 在线 API

    private var apiSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("在线 API 配置（OpenAI 兼容）").font(.headline)
                    Spacer()
                    if let cur = providerStore.defaultConfig {
                        if !providerStore.uploadConfirmed(for: cur) {
                            Text("当前默认服务商需先确认上传").font(.caption).foregroundStyle(.orange)
                        }
                    } else if !providerStore.uploadConfirmed {
                        Text("首次使用需确认上传").font(.caption).foregroundStyle(.orange)
                    }
                }
                if providerStore.configs.isEmpty {
                    Text("还没有 API 配置。点击下方「添加配置」，支持 OpenAI / DeepSeek / 通义千问 / 硅基流动 / 本地 Ollama 等任意兼容接口。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(providerStore.configs) { provider in
                        providerRow(provider)
                    }
                }
                HStack {
                    Menu {
                        ForEach(AIProviderPresets.all) { preset in
                            Button {
                                editingProvider = AIAPIProvider(name: preset.name, baseURL: preset.baseURL, modelID: preset.defaultModel, maxTokens: 4096)
                                editingPreset = preset
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(preset.name)
                                    Text(preset.defaultModel).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Divider()
                        Button("自定义 OpenAI 兼容接口…") {
                            editingProvider = AIAPIProvider(name: "自定义 API", baseURL: "https://api.example.com/v1", modelID: "", maxTokens: 4096)
                            editingPreset = nil
                        }
                    } label: {
                        Label("添加配置…", systemImage: "plus")
                    }
                    Spacer()
                    Button("前往上传确认") {
                        showUploadConfirm = true
                    }.disabled(providerStore.defaultConfig.map { providerStore.uploadConfirmed(for: $0) } ?? false)
                }
                Text("已内置主流服务商预设：" + AIProviderPresets.all.map { $0.name }.joined(separator: " / ")).font(.caption2).foregroundStyle(.tertiary)
                Text("API Key 仅保存到系统钥匙串，不写入偏好设置文件；首次使用在线 API 会明确告知并征得确认，之后不会再弹窗。")
                    .font(.caption2).foregroundStyle(.tertiary)
            }.padding(4)
        }
    }

    private func providerRow(_ provider: AIAPIProvider) -> some View {
        let isDefault = providerStore.defaultConfig?.id == provider.id
        // 读缓存而非同步查钥匙串：body 重算时每次 SecItemCopyMatching 会阻塞主线程。
        let hasKey = providerStore.hasAPIKeyCached(for: provider)
        let keyOptional = AIProviderStore.keyOptional(provider)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(provider.name).font(.system(size: 13, weight: .medium))
                if isDefault {
                    Text("默认").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 4))
                }
                if !keyOptional {
                    Image(systemName: "key.fill").font(.caption2).foregroundStyle(hasKey ? .green : .orange)
                    if !hasKey { Text("未配置 Key").font(.caption2).foregroundStyle(.orange) }
                } else {
                    Text("本地服务 · 无需 Key").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if !isDefault {
                    Button("设为默认") { providerStore.setDefault(provider) }.controlSize(.small)
                }
                Button("测试连接") { testProvider(provider) }
                    .controlSize(.small).disabled(testingID == provider.id || (!hasKey && !keyOptional))
                Button("编辑") { editingProvider = provider }.controlSize(.small)
                Button(role: .destructive) {
                    // 钥匙串删除失败时保留配置条目，让用户能重试；
                    // 否则该 API Key 会永久滞留在钥匙串且 UI 再无入口清理。
                    if !providerStore.delete(provider) {
                        errorMessage = "无法从系统钥匙串删除该配置的 API Key，请检查钥匙串访问权限后重试。"
                        showError = true
                    }
                } label: { Image(systemName: "trash") }
                    .controlSize(.small).buttonStyle(.borderless)
            }
            Text("\(provider.baseURL) · \(provider.modelID)").font(.caption2.monospaced()).foregroundStyle(.secondary)
            if testingID == provider.id {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在测试连接…").font(.caption2) }
            }
            if let r = testResults[provider.id] {
                Text(r).font(.caption2).foregroundStyle(r.hasPrefix("连接成功") ? .green : .orange)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: 推理参数与内存

    private var inferenceParamsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("推理参数").font(.headline)
                LabeledContent("上下文长度") {
                    HStack {
                        Slider(value: Binding(get: { Double(service.contextLength) },
                                              set: { service.contextLength = Int($0); service.restart() }),
                               in: 2048...32768, step: 1024)
                        Text("\(service.contextLength)").font(.caption.monospaced()).frame(width: 56, alignment: .trailing)
                    }
                }
                LabeledContent("温度") {
                    HStack {
                        Slider(value: $service.temperature, in: 0...1, step: 0.05)
                        Text(String(format: "%.2f", service.temperature)).font(.caption.monospaced()).frame(width: 40, alignment: .trailing)
                    }
                }
                LabeledContent("最大输出 tokens") {
                    HStack {
                        Slider(value: Binding(get: { Double(service.maxTokens) },
                                              set: { service.maxTokens = Int($0) }),
                               in: 256...8192, step: 256)
                        Text("\(service.maxTokens)").font(.caption.monospaced()).frame(width: 56, alignment: .trailing)
                    }
                }
                LabeledContent("GPU 层数") {
                    HStack {
                        Slider(value: Binding(get: { Double(service.gpuLayers) },
                                              set: { service.gpuLayers = Int($0); service.restart() }),
                               in: -1...100, step: 1)
                        Text(service.gpuLayers < 0 ? "全部" : "\(service.gpuLayers)").font(.caption.monospaced()).frame(width: 40, alignment: .trailing)
                    }
                }
                Text("建议上下文 4096~8192；修改上下文/GPU 层数后会自动重启推理进程并重新加载模型。")
                    .font(.caption2).foregroundStyle(.tertiary)
            }.padding(4)
        }
    }

    private var memorySection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("内存管理").font(.headline)
                LabeledContent("空闲自动释放（秒）") {
                    HStack {
                        Slider(value: $service.idleTimeout, in: 10...600, step: 10)
                        Text("\(Int(service.idleTimeout)) 秒").font(.caption.monospaced()).frame(width: 60, alignment: .trailing)
                    }
                }
                Text("生成完成后空闲超过该时间会自动退出推理进程，释放统一内存与 Metal 资源；下次使用时自动重新加载模型。")
                    .font(.caption2).foregroundStyle(.tertiary)
                HStack {
                    Button("立即释放内存") { service.releaseMemory() }
                    Button("重启运行时") { service.restart() }
                }
            }.padding(4)
        }
    }

    private var pathSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text("模型保存位置").font(.headline)
                Text(GerbeeAIPaths.llmModels.path).font(.caption.monospaced()).textSelection(.enabled)
                Button("打开模型文件夹") {
                    GerbeeAIPaths.ensureDirectories()
                    NSWorkspace.shared.open(GerbeeAIPaths.llmModels)
                }
                Text("模型文件独立于应用程序：软件升级不会删除模型，删除应用也不会删除模型。")
                    .font(.caption2).foregroundStyle(.tertiary)
            }.padding(4)
        }
    }

    // MARK: 操作

    private func download(_ model: LLMCatalogModel) async {
        guard !downloads.isDownloading(modelID: model.id) else { return }
        let dir = GerbeeAIPaths.llmModels.appendingPathComponent(model.directoryName, isDirectory: true)
        let ok = await downloads.download(model: model, to: dir)
        if ok {
            registry.scanDisk()
            if registry.selectedModelID.isEmpty, let installed = registry.models.first(where: \.exists) {
                registry.selectedModelID = installed.id
            }
            if !registry.isInstalled(model) {
                errorMessage = "无法读取下载的 GGUF 模型信息。"
                showError = true
            }
        } else if let task = downloads.task(for: model.id), case .failed(let msg) = task.state {
            errorMessage = "下载失败：\(msg)"
            showError = true
        }
    }

    private func importModel(_ url: URL) {
        let needsScope = url.startAccessingSecurityScopedResource()
        importingModel = true
        // 拷贝 3~5.7GB 模型必须离开主线程：registry 是 @MainActor，
        // 同步 copyItem 会冻结 UI 数十秒且无进度、无取消。
        Task.detached(priority: .userInitiated) {
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            do {
                let m = try await LLMModelRegistry.shared.importModelAsync(from: url)
                await MainActor.run {
                    GerbeeAIPaths.log("imported GGUF: \(m.name)")
                    importingModel = false
                }
            } catch {
                await MainActor.run {
                    importingModel = false
                    errorMessage = error.localizedDescription
                    showError = true
                }
            }
        }
    }

    private func deleteModel(_ model: InstalledLLMModel) {
        do {
            try registry.delete(model)
            service.restart()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func testLocalModel() {
        testingLocal = true
        localTestResult = "正在加载模型并测试…"
        Task {
            do {
                let reply = try await service.generate(system: "你是连接测试助手。", user: "请只回复 OK。", maxOutputTokens: 32)
                await MainActor.run {
                    testingLocal = false
                    localTestResult = "测试通过：" + String(reply.prefix(60))
                }
            } catch {
                await MainActor.run {
                    testingLocal = false
                    localTestResult = "测试失败：" + error.localizedDescription
                }
            }
        }
    }

    private func testProvider(_ provider: AIAPIProvider) {
        let keyOptional = AIProviderStore.keyOptional(provider)
        let key: String
        if let saved = providerStore.apiKey(for: provider) {
            key = saved
        } else if keyOptional {
            key = ""
        } else {
            testResults[provider.id] = "尚未在钥匙串中保存 API Key"
            return
        }
        testingID = provider.id
        testResults[provider.id] = nil
        Task {
            let config = ExternalAIConfig(enabled: true,
                                          baseURL: provider.endpoint?.absoluteString ?? provider.baseURL,
                                          model: provider.modelID, hasAPIKey: true, uploadConfirmed: true)
            do {
                let reply = try await ExternalAIClient.chat(config: config, apiKey: key,
                                                            system: "你是连接测试助手。", user: "请只回复 OK。",
                                                            temperature: 0, maxTokens: 64)
                await MainActor.run {
                    testingID = nil
                    testResults[provider.id] = "连接成功：" + String(reply.prefix(40))
                    // 测试连接通过后，若本机未安装本地模型则自动切换默认引擎为在线 API
                    if registry.selectedModel == nil {
                        providerStore.setDefault(provider)
                        enginePreference = .api
                        enginePreference.savePreference()
                    }
                }
            } catch {
                await MainActor.run {
                    testingID = nil
                    testResults[provider.id] = "连接失败：" + error.localizedDescription
                }
            }
        }
    }
}

// MARK: - API 配置编辑器（参考 GerbeeTranslate 的 APIConfigEditor）

struct AIProviderEditorView: View {
    @State var provider: AIAPIProvider
    var preset: AIProviderPreset? = nil
    let isNew: Bool
    let onSave: (AIAPIProvider, String) throws -> Void
    let onCancel: () -> Void

    @State private var apiKey: String = ""
    @State private var fetchingModels = false
    @State private var modelList: [String] = []
    @State private var errorText: String?
    @State private var presetKey: String = "__custom__"

    private var activePreset: AIProviderPreset? {
        AIProviderPresets.all.first(where: { $0.name == presetKey })
    }

    private var hasSavedKey: Bool {
        guard let saved = AIProviderStore.shared.config(id: provider.id) else { return false }
        return AIProviderStore.shared.hasAPIKey(for: saved)
    }

    /// 编辑器里的服务地址是否与已保存的配置不同。
    /// 地址变更后旧 Key 已不再对应该服务商，不得复用（否则会把旧 Key 发到新地址）。
    private var endpointChanged: Bool {
        guard let saved = AIProviderStore.shared.config(id: provider.id) else { return false }
        return saved.endpoint?.absoluteString != provider.endpoint?.absoluteString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "添加 API 配置" : "编辑 API 配置").font(.headline).padding()
            Divider()
            Form {
                Section("服务商") {
                    Picker("服务商预设", selection: $presetKey) {
                        ForEach(AIProviderPresets.all) { p in
                            Text(p.name).tag(p.name)
                        }
                        Text("自定义").tag("__custom__")
                    }
                    .onChange(of: presetKey) { _, newKey in
                        guard let p = AIProviderPresets.all.first(where: { $0.name == newKey }) else { return }
                        provider.name = p.name
                        provider.baseURL = p.baseURL
                        provider.modelID = p.defaultModel
                        modelList = []
                    }
                    if let note = activePreset?.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("基本信息") {
                    TextField("API 名称", text: $provider.name)
                    TextField("Base URL", text: $provider.baseURL).font(.system(size: 12, design: .monospaced))
                    Text("示例：https://api.openai.com/v1 或其他 OpenAI 兼容接口")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("认证") {
                    SecureField(hasSavedKey ? "已保存到钥匙串（输入新 Key 可替换）" : "API Key", text: $apiKey)
                    Text("API Key 保存在 macOS 钥匙串中，不会写入偏好设置文件。").font(.caption).foregroundStyle(.secondary)
                }
                Section("模型") {
                    HStack {
                        TextField("Model ID", text: $provider.modelID).font(.system(size: 12, design: .monospaced))
                        Button {
                            fetchModels()
                        } label: {
                            if fetchingModels { ProgressView().controlSize(.small) } else { Text("获取列表") }
                        }
                        .disabled(fetchingModels || provider.modelsEndpoint == nil
                                  || (apiKey.isEmpty && (!hasSavedKey || endpointChanged)))
                    }
                    let suggestions = modelList.isEmpty ? (activePreset?.suggestedModels ?? []) : modelList
                    if !suggestions.isEmpty {
                        Picker("选择模型", selection: $provider.modelID) {
                            ForEach(suggestions, id: \.self) { m in Text(m).tag(m) }
                        }
                    }
                }
                Section("参数") {
                    LabeledContent("温度") {
                        HStack {
                            Slider(value: $provider.temperature, in: 0...1, step: 0.05)
                            Text(String(format: "%.2f", provider.temperature)).font(.system(size: 11, design: .monospaced)).frame(width: 40, alignment: .trailing)
                        }
                    }
                    LabeledContent("最大 tokens") {
                        TextField("", value: $provider.maxTokens, format: .number).frame(width: 100)
                    }
                }
                if let err = errorText {
                    Section { Text(err).foregroundStyle(.red).font(.system(size: 11)) }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消") { onCancel() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding()
        }
        .frame(minWidth: 560, minHeight: 480)
        .onAppear {
            presetKey = preset?.name ?? AIProviderPresets.all.first(where: { $0.baseURL == provider.baseURL })?.name ?? "__custom__"
        }
    }

    private func save() {
        var c = provider
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.modelID = c.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        c.baseURL = c.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.name.isEmpty { errorText = "请填写 API 名称"; return }
        if c.endpoint == nil { errorText = "请输入包含 http 或 https 的有效 Base URL"; return }
        if c.modelID.isEmpty { errorText = "请填写 Model ID"; return }
        guard c.maxTokens > 0 else { errorText = "最大 tokens 必须大于 0"; return }
        let keyOptional = (activePreset?.requiresAPIKey == false) || AIProviderStore.keyOptional(c)
        guard !key.isEmpty || (hasSavedKey && !endpointChanged) || keyOptional else {
            errorText = endpointChanged
                ? "已更换服务地址，必须重新填写该服务商的 API Key（旧 Key 会被清除，避免误发到新地址）。"
                : "新增配置或更换服务地址后，请填写对应的 API Key。"
            return
        }
        do {
            try onSave(c, key)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func fetchModels() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // 地址已改但没填新 Key 时，绝不能把旧服务商的 Key 发到新地址。
        guard !endpointChanged || !key.isEmpty else {
            errorText = "服务地址已修改，请先填写新地址对应的 API Key 再获取列表。"
            return
        }
        fetchingModels = true
        errorText = nil
        let resolvedKey = key.isEmpty ? (AIProviderStore.shared.apiKey(for: provider) ?? "") : key
        Task {
            let config = ExternalAIConfig(enabled: true, baseURL: provider.baseURL, model: "x",
                                          hasAPIKey: true, uploadConfirmed: true)
            let list = await ExternalAIClient.listModels(config: config, apiKey: resolvedKey)
            await MainActor.run {
                modelList = list
                if list.isEmpty {
                    errorText = "未能获取模型列表（该服务端可能不支持 /models 接口），请手动填写 Model ID。"
                }
                fetchingModels = false
            }
        }
    }
}

private extension ByteCountFormatter {
    static func string(fromFileByteCount bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
