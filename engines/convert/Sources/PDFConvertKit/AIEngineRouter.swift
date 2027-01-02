// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

// MARK: - AI 引擎选择（本地 GGUF / Apple 设备端模型 / 外部 API / 抽取式兜底）

/// 用户在 AI 助手顶部切换的引擎模式。
public enum AIEnginePreference: String, Codable, CaseIterable, Sendable {
    case local
    case api

    public var displayName: String {
        switch self {
        case .local: return "本地模型"
        case .api: return "在线 API"
        }
    }

    public var iconName: String {
        switch self {
        case .local: return "cpu"
        case .api: return "network"
        }
    }

    public static let defaultsKey = "GerbeePDF.ai.enginePreference"

    public static func loadPreference() -> AIEnginePreference {
        if let raw = GerbeeAIPaths.defaults.string(forKey: defaultsKey),
           let p = AIEnginePreference(rawValue: raw) { return p }
        return .local
    }

    public func savePreference() {
        GerbeeAIPaths.defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

public enum AIEngineKind: String, Codable, Sendable {
    case localLLM
    case externalAPI
    case extractive

    public var displayName: String {
        switch self {
        case .localLLM: return "本地大模型（GGUF）"
        case .externalAPI: return "在线 API"
        case .extractive: return "本地抽取式兜底"
        }
    }
}

/// 引擎调用统一接口：每次 AI 请求由 Router 决定用哪个引擎。
public struct AIGenerateRequest: Sendable {
    public var system: String
    public var user: String
    /// 附带给视觉 API 的 JPEG 页面图片（仅 `.externalAPI` 路径发送；本地 GGUF 忽略）。
    public var images: [Data]
    /// 直接上传给在线 API 的 PDF 原件（仅 `.externalAPI` 路径发送；本地 GGUF 忽略）。
    public var pdfAttachment: AIPDFAttachment?
    /// 多轮对话历史（仅在问答场景传入）。
    public var history: [ExternalAIClient.ChatMessage]
    public var temperature: Double
    public var maxTokens: Int
    public var providerID: UUID?

    public init(system: String, user: String, images: [Data] = [],
                pdfAttachment: AIPDFAttachment? = nil,
                history: [ExternalAIClient.ChatMessage] = [],
                temperature: Double = 0.2, maxTokens: Int = 2048, providerID: UUID? = nil) {
        self.system = system; self.user = user; self.images = images
        self.pdfAttachment = pdfAttachment; self.history = history
        self.temperature = temperature; self.maxTokens = maxTokens; self.providerID = providerID
    }
}

public struct AIGenerateResult: Sendable {
    public var text: String
    public var engine: AIEngineKind
    public init(text: String, engine: AIEngineKind) { self.text = text; self.engine = engine }
}

public struct AIEngineStatus: Sendable, Equatable {
    public var preference: AIEnginePreference
    public var localModelName: String?
    public var localModelInstalled: Bool
    public var apiProviderName: String?
    public var apiReady: Bool
    public var uploadConfirmed: Bool

    public init(preference: AIEnginePreference, localModelName: String?, localModelInstalled: Bool,
                apiProviderName: String?, apiReady: Bool, uploadConfirmed: Bool) {
        self.preference = preference
        self.localModelName = localModelName
        self.localModelInstalled = localModelInstalled
        self.apiProviderName = apiProviderName
        self.apiReady = apiReady
        self.uploadConfirmed = uploadConfirmed
    }

    /// 是否至少有一个可用的生成引擎（不含抽取式兜底）
    public var hasAnyGenerationEngine: Bool {
        localModelInstalled || apiReady
    }
}

public enum AIEngineError: LocalizedError {
    case localModelNotInstalled
    case localModelFailed(String)
    case apiNotConfigured
    case apiNeedsUploadConfirmation
    case apiFileUploadUnsupported(String)
    case apiVisionUnsupported(String)
    case apiFailed(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .localModelNotInstalled:
            return "尚未安装本地模型。请在 AI 助手中点击「下载本地模型」安装（或导入 GGUF 文件），也可以切换到「在线 API」。"
        case .localModelFailed(let m): return "本地模型调用失败：\(m)"
        case .apiNotConfigured:
            return "尚未配置在线 API。请在设置 → AI 助手中添加 API 配置（Base URL / 模型 / API Key）。"
        case .apiNeedsUploadConfirmation:
            return "首次使用该在线 API 服务商需要确认：PDF 文档或文档内容会发送到您配置的外部服务。请确认后再试。"
        case .apiFileUploadUnsupported(let m): return m
        case .apiVisionUnsupported(let m): return m
        case .apiFailed(let m): return "在线 API 调用失败：\(m)"
        case .emptyResponse: return "模型返回了空内容"
        }
    }
}

// MARK: - 引擎路由（非 MainActor 的静态入口，内部 hop 到 MainActor 读取 ObservableObject）

public enum AIEngineRouter {

    /// 与配置界面及 API 测试共用同一实例；shared 自身负责真实 GGUF 测试的存储隔离。
    @MainActor
    static var providerStore: AIProviderStore { AIProviderStore.shared }

    @MainActor
    public static func status(preference: AIEnginePreference = AIEnginePreference.loadPreference(),
                              providerID: UUID? = nil) -> AIEngineStatus {
        let localModel = LLMModelRegistry.shared.selectedModel
        // 本地状态不需要在线配置；尤其不能因此初始化 shared 并同步查询钥匙串。
        if preference == .local {
            return AIEngineStatus(preference: preference, localModelName: localModel?.name,
                                  localModelInstalled: localModel != nil, apiProviderName: nil,
                                  apiReady: false, uploadConfirmed: false)
        }
        let store = providerStore
        let provider = providerID.flatMap { store.config(id: $0) } ?? store.defaultConfig
        return AIEngineStatus(
            preference: preference,
            localModelName: localModel?.name,
            localModelInstalled: localModel != nil,
            apiProviderName: provider?.name,
            apiReady: provider.map { store.isReady($0) } ?? false,
            uploadConfirmed: provider.map { store.uploadConfirmed(for: $0) } ?? false
        )
    }

    /// 按用户偏好解析实际可尝试的引擎顺序（首选在前；未配置或未安装的会被跳过，不会静默联网）。
    @MainActor
    public static func resolutionOrder(preference: AIEnginePreference,
                                       providerID: UUID? = nil) -> [AIEngineKind] {
        if preference == .local {
            return LLMModelRegistry.shared.selectedModel != nil ? [.localLLM] : []
        }
        let store = providerStore
        let provider = providerID.flatMap { store.config(id: $0) } ?? store.defaultConfig
        // 按 provider 判断确认状态：新增服务商必须重新确认上传，不能沿用旧服务商的确认。
        let apiReady = (provider.map { store.uploadConfirmed(for: $0) } ?? false)
            && (provider.map { store.isReady($0) } ?? false)
        return apiReady ? [.externalAPI] : []
    }

    /// 统一生成入口：
    /// - 按 `preference` 排序尝试引擎；
    /// - 在线 API 必须通过「首次上传确认」与配置齐全才会被调用；
    /// - 任何引擎失败都会通过 `onError` 上报并尝试下一个，最终抛出汇总错误（由上层决定是否降级抽取式）。
    public static func generate(_ request: AIGenerateRequest,
                                preference: AIEnginePreference,
                                providerID: UUID? = nil,
                                onError: (@Sendable (String) -> Void)? = nil) async throws -> AIGenerateResult {
        let order = await MainActor.run { resolutionOrder(preference: preference, providerID: providerID) }
        guard !order.isEmpty else {
            // 给出最明确的错误提示
            let status = await MainActor.run { self.status(preference: preference, providerID: providerID) }
            switch preference {
            case .local:
                if !status.localModelInstalled { throw AIEngineError.localModelNotInstalled }
            case .api:
                if status.apiProviderName == nil { throw AIEngineError.apiNotConfigured }
                if !status.uploadConfirmed { throw AIEngineError.apiNeedsUploadConfirmation }
                if !status.apiReady { throw AIEngineError.apiNotConfigured }
            }
            throw AIEngineError.emptyResponse
        }
        var errors: [String] = []
        for engine in order {
            do {
                switch engine {
                case .localLLM:
                    let text = try await generateWithLocal(request)
                    return AIGenerateResult(text: text, engine: .localLLM)
                case .externalAPI:
                    let text = try await generateWithAPI(request, providerID: providerID)
                    return AIGenerateResult(text: text, engine: .externalAPI)
                case .extractive:
                    break
                }
            } catch {
                if error is CancellationError { throw error }
                if let engineErr = error as? AIEngineError {
                    if case .apiFileUploadUnsupported = engineErr {
                        onError?(engineErr.localizedDescription)
                        throw engineErr
                    }
                    if case .apiVisionUnsupported = engineErr {
                        onError?(engineErr.localizedDescription)
                        throw engineErr
                    }
                }
                let msg = "\(engine.displayName)：\(error.localizedDescription)"
                errors.append(msg)
                onError?(msg)
            }
        }
        if errors.count == order.count {
            // 按实际尝试的引擎归类：preference == .api 时报「本地模型调用失败」自相矛盾。
            switch order.first {
            case .externalAPI: throw AIEngineError.apiFailed(errors.joined(separator: "；"))
            default: throw AIEngineError.localModelFailed(errors.joined(separator: "；"))
            }
        }
        throw AIEngineError.emptyResponse
    }

    // MARK: 单引擎实现

    static func generateWithLocal(_ request: AIGenerateRequest) async throws -> String {
        // 直接 await（不再包非结构化 Task），取消才能沿调用链传导到 Helper 的 poll 循环。
        let service = await MainActor.run { LocalLLMService.shared }
        let userMaxTokens = await MainActor.run { service.maxTokens }
        // 用户在「推理参数」里设的「最大输出 tokens」是上限；请求自带的值不得超过它。
        return try await service.generate(system: request.system,
                                          user: request.user,
                                          maxOutputTokens: min(request.maxTokens, userMaxTokens),
                                          temperatureOverride: nil) // nil = 用设置里的温度
    }

    static func generateWithAPI(_ request: AIGenerateRequest, providerID: UUID?) async throws -> String {
        let snapshot = await MainActor.run { () -> (provider: AIAPIProvider?, key: String?, confirmed: Bool, store: AIProviderStore) in
            let store = providerStore
            let provider = providerID.flatMap { store.config(id: $0) } ?? store.defaultConfig
            let key = provider.flatMap { store.apiKey(for: $0) }
            let confirmed = provider.map { store.uploadConfirmed(for: $0) } ?? false
            return (provider, key, confirmed, store)
        }
        guard let provider = snapshot.provider else { throw AIEngineError.apiNotConfigured }
        guard snapshot.confirmed else { throw AIEngineError.apiNeedsUploadConfirmation }
        let keyOptional = AIProviderStore.keyOptional(provider)
        let key = snapshot.key ?? ""
        guard keyOptional || !key.isEmpty else { throw AIEngineError.apiNotConfigured }
        let config = ExternalAIConfig(enabled: true,
                                      baseURL: provider.endpoint?.absoluteString ?? provider.baseURL,
                                      model: provider.modelID,
                                      hasAPIKey: true,
                                      uploadConfirmed: true)
        do {
            // 使用该 API 配置里用户设定的温度 / 最大 tokens（请求自带的值仅作上限）。
            return try await ExternalAIClient.chat(
                config: config, apiKey: key,
                system: request.system, user: request.user,
                images: request.images,
                pdfAttachment: request.pdfAttachment,
                history: request.history,
                temperature: provider.temperature,
                maxTokens: min(request.maxTokens, max(64, provider.maxTokens)))
        } catch let e as ExternalAIError {
            if case .fileUploadUnsupported = e {
                throw AIEngineError.apiFileUploadUnsupported(e.localizedDescription)
            }
            if case .visionUnsupported = e {
                throw AIEngineError.apiVisionUnsupported(e.localizedDescription)
            }
            throw AIEngineError.apiFailed(e.localizedDescription)
        } catch {
            throw AIEngineError.apiFailed(error.localizedDescription)
        }
    }
}
