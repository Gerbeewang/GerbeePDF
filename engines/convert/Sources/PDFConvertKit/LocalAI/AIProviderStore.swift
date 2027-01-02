// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import Security
#if canImport(Combine)
import Combine
#endif

// MARK: - 多个外部 API 配置（参考 GerbeeTranslate 的 APIConfig / APIConfigStore）

/// 一条外部 OpenAI 兼容 API 配置。API Key 只保存到系统钥匙串，不进入 UserDefaults。
public struct AIAPIProvider: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var modelID: String
    public var temperature: Double
    public var maxTokens: Int

    public init(id: UUID = UUID(), name: String, baseURL: String, modelID: String,
                temperature: Double = 0.2, maxTokens: Int = 2048) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.modelID = modelID
        self.temperature = temperature; self.maxTokens = maxTokens
    }

    /// 钥匙串账号（按配置 id 隔离）
    public var keychainAccount: String { "provider.\(id.uuidString)" }

    /// 补全后的 `/chat/completions` 端点
    public var endpoint: URL? { url(for: "/chat/completions") }
    /// `/models` 列表端点（部分服务端支持）
    public var modelsEndpoint: URL? { url(for: "/models") }

    private func url(for path: String) -> URL? {
        guard var components = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else {
            return nil
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        if components.path.hasSuffix("/chat/completions") {
            components.path.removeLast("/chat/completions".count)
        }
        components.path += path
        return components.url
    }
}

/// 主流 OpenAI 兼容服务商预设（选中后自动填充 Base URL / 推荐模型，用户仍可修改）。
public struct AIProviderPreset: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var baseURL: String
    public var defaultModel: String
    public var suggestedModels: [String]
    public var note: String
    public var requiresAPIKey: Bool

    public init(name: String, baseURL: String, defaultModel: String,
                suggestedModels: [String], note: String, requiresAPIKey: Bool = true) {
        self.name = name
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.suggestedModels = suggestedModels
        self.note = note
        self.requiresAPIKey = requiresAPIKey
    }
}

public enum AIProviderPresets {
    /// 当前支持的主流在线大模型（均为 OpenAI 兼容接口）。
    public static let all: [AIProviderPreset] = [
        AIProviderPreset(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            suggestedModels: ["gpt-4o-mini", "gpt-4o", "gpt-4.1", "gpt-4.1-mini", "o4-mini"],
            note: "需要海外网络环境与 OpenAI API Key。"
        ),
        AIProviderPreset(
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            suggestedModels: ["deepseek-chat", "deepseek-reasoner"],
            note: "国内直连，性价比高；深度思考模型可能较慢。"
        ),
        AIProviderPreset(
            name: "通义千问（阿里云百炼）",
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            defaultModel: "qwen-plus",
            suggestedModels: ["qwen-plus", "qwen-max", "qwen-turbo", "qwen-long"],
            note: "阿里云百炼 DashScope 兼容模式。"
        ),
        AIProviderPreset(
            name: "硅基流动 SiliconFlow",
            baseURL: "https://api.siliconflow.cn/v1",
            defaultModel: "deepseek-ai/DeepSeek-V3",
            suggestedModels: ["deepseek-ai/DeepSeek-V3", "Qwen/Qwen2.5-72B-Instruct", "Qwen/Qwen2.5-7B-Instruct"],
            note: "国内聚合平台，模型选择多。"
        ),
        AIProviderPreset(
            name: "智谱 GLM",
            baseURL: "https://open.bigmodel.cn/api/paas/v4",
            defaultModel: "glm-4-flash",
            suggestedModels: ["glm-4-flash", "glm-4-plus", "glm-4-long"],
            note: "智谱开放平台，glm-4-flash 有免费额度。"
        ),
        AIProviderPreset(
            name: "Kimi（月之暗面）",
            baseURL: "https://api.moonshot.cn/v1",
            defaultModel: "moonshot-v1-8k",
            suggestedModels: ["moonshot-v1-8k", "moonshot-v1-32k", "moonshot-v1-128k", "kimi-latest"],
            note: "长上下文友好，适合长文档总结。"
        ),
        AIProviderPreset(
            name: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1",
            defaultModel: "openai/gpt-4o-mini",
            suggestedModels: ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "google/gemini-flash-1.5", "deepseek/deepseek-chat"],
            note: "一个 Key 可调用多家模型（聚合网关）。"
        ),
        AIProviderPreset(
            name: "MiniMax",
            baseURL: "https://api.minimax.chat/v1",
            defaultModel: "MiniMax-Text-01",
            suggestedModels: ["MiniMax-Text-01", "abab6.5s-chat"],
            note: "MiniMax 开放平台。"
        ),
        AIProviderPreset(
            name: "本地 Ollama",
            baseURL: "http://localhost:11434/v1",
            defaultModel: "qwen2.5:7b",
            suggestedModels: ["qwen2.5:7b", "qwen2.5:14b", "llama3.1:8b", "deepseek-r1:8b"],
            note: "本机运行的 Ollama 服务（无需 API Key；需先安装 Ollama 并 pull 模型）。",
            requiresAPIKey: false
        ),
    ]
}

/// 外部 API 配置存储：列表存 UserDefaults（JSON），每条配置的 API Key 存系统钥匙串。
@MainActor
public final class AIProviderStore: ObservableObject {
    public static let shared: AIProviderStore = {
        if let storage = GerbeeAIPaths.testStorage {
            return AIProviderStore(defaults: storage.defaults, keychainService: storage.suiteName)
        }
        return AIProviderStore()
    }()

    private static let defaultsKey = "GerbeePDF.ai.providers"
    private static let defaultIDKey = "GerbeePDF.ai.defaultProviderID"
    private static let confirmKey = "GerbeePDF.ai.uploadConfirmed"

    @Published public private(set) var configs: [AIAPIProvider] = []
    @Published public private(set) var defaultID: UUID?
    /// 各配置是否已保存 API Key 的缓存。
    /// SwiftUI body 重算时直接读它，避免每次都同步调用 SecItemCopyMatching 阻塞主线程。
    @Published public private(set) var keyPresence: [UUID: Bool] = [:]
    /// 各配置是否已确认上传的响应缓存，确保 SwiftUI 界面即时刷新。
    @Published public private(set) var confirmedProviderIDs: Set<UUID> = []

    private let defaults: UserDefaults
    private let keychainService: String
    private let keychain: KeychainStore

    public init(defaults: UserDefaults = .standard,
                keychainService: String = "com.gerbeepdf.externalai") {
        self.defaults = defaults
        self.keychainService = keychainService
        self.keychain = KeychainStore(service: keychainService, account: "api-key")
        load()
    }

    public var defaultConfig: AIAPIProvider? {
        configs.first(where: { $0.id == defaultID }) ?? configs.first
    }

    public func config(id: UUID) -> AIAPIProvider? {
        configs.first { $0.id == id }
    }

    private func load() {
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([AIAPIProvider].self, from: data) {
            configs = decoded
        } else {
            configs = []
        }
        if let idString = defaults.string(forKey: Self.defaultIDKey), let id = UUID(uuidString: idString),
           configs.contains(where: { $0.id == id }) {
            defaultID = id
        } else {
            defaultID = configs.first?.id
        }
        refreshKeyPresence()
        refreshConfirmedStates()
    }

    /// 重新查询钥匙串并刷新缓存（只在配置或 Key 变化时调用，不在 body 重算时调用）。
    private func refreshKeyPresence() {
        var map: [UUID: Bool] = [:]
        for c in configs { map[c.id] = store(for: c).exists() }
        keyPresence = map
    }

    private func refreshConfirmedStates() {
        var set = Set<UUID>()
        for c in configs where defaults.bool(forKey: Self.confirmKey(for: c.id)) {
            set.insert(c.id)
        }
        confirmedProviderIDs = set
    }

    /// 缓存版本的 hasAPIKey（供 UI 使用，不触发钥匙串 IPC）。
    public func hasAPIKeyCached(for provider: AIAPIProvider) -> Bool {
        keyPresence[provider.id] ?? false
    }

    private func save(_ updated: [AIAPIProvider]) {
        configs = updated
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        if let id = defaultID, updated.contains(where: { $0.id == id }) {
            defaults.set(id.uuidString, forKey: Self.defaultIDKey)
        } else {
            defaultID = updated.first?.id
            if let id = defaultID {
                defaults.set(id.uuidString, forKey: Self.defaultIDKey)
            } else {
                defaults.removeObject(forKey: Self.defaultIDKey)
            }
        }
        refreshKeyPresence()
        refreshConfirmedStates()
    }

    // MARK: Keychain 管理

    private func store(for provider: AIAPIProvider) -> KeychainStore {
        KeychainStore(service: keychainService, account: provider.keychainAccount)
    }

    public func setAPIKey(_ key: String, for provider: AIAPIProvider) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            store(for: provider).delete()
            refreshKeyPresence()
            return
        }
        guard store(for: provider).setString(trimmed) else {
            throw NSError(domain: "AIProviderStore", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "无法将 API Key 保存到系统钥匙串，请检查钥匙串访问权限。"
            ])
        }
        refreshKeyPresence()
    }

    public func apiKey(for provider: AIAPIProvider) -> String? {
        guard let s = store(for: provider).string(), !s.isEmpty else { return nil }
        return s
    }

    public func hasAPIKey(for provider: AIAPIProvider) -> Bool {
        store(for: provider).exists()
    }

    @discardableResult
    public func deleteAPIKey(for provider: AIAPIProvider) -> Bool {
        let ok = store(for: provider).delete()
        refreshKeyPresence()
        return ok
    }

    // MARK: CRUD

    public func store(_ provider: AIAPIProvider, apiKey: String) throws {
        // 钥匙串账号只按 provider.id 隔离，与 baseURL 无关；因此更换服务地址时必须清除旧 Key，
        // 否则会把旧服务商的 Key 用 Authorization 头发送到新地址（凭据外泄）。
        let previous = configs.first(where: { $0.id == provider.id })
        let endpointChanged = previous.map {
            $0.endpoint?.absoluteString != provider.endpoint?.absoluteString
        } ?? false
        var updated = configs
        if let index = updated.firstIndex(where: { $0.id == provider.id }) {
            updated[index] = provider
        } else {
            updated.append(provider)
        }
        if configs.isEmpty || defaultID == nil {
            defaultID = provider.id
        }
        save(updated)
        if endpointChanged {
            resetUploadConfirmation(for: provider)
        }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if endpointChanged { deleteAPIKey(for: provider) }
            return
        }
        try setAPIKey(trimmed, for: provider)
    }

    /// 删除配置。返回 false 表示钥匙串里的 API Key 未能删除；
    /// 此时必须保留配置条目，否则该密钥会永久滞留在钥匙串且 UI 再无入口清理。
    @discardableResult
    public func delete(_ provider: AIAPIProvider) -> Bool {
        guard deleteAPIKey(for: provider) else {
            GerbeeAIPaths.log("keychain delete failed for provider \(provider.id)")
            return false
        }
        let updated = configs.filter { $0.id != provider.id }
        resetUploadConfirmation(for: provider)
        if defaultID == provider.id { defaultID = updated.first?.id }
        save(updated)
        return true
    }

    public func setDefault(_ provider: AIAPIProvider) {
        guard configs.contains(where: { $0.id == provider.id }) else { return }
        defaultID = provider.id
        defaults.set(provider.id.uuidString, forKey: Self.defaultIDKey)
    }

    // MARK: 上传确认门禁

    /// 旧版全局单一标记（保留读写以兼容升级用户）。
    /// 新逻辑按 provider 记录：用户为 OpenAI 确认过一次后，新增任何服务商都必须重新确认，
    /// 否则文档全文会在未经确认的情况下发往新的第三方。
    public var uploadConfirmed: Bool {
        get { defaults.bool(forKey: Self.confirmKey) }
        set { defaults.set(newValue, forKey: Self.confirmKey) }
    }

    private static func confirmKey(for id: UUID) -> String {
        "\(confirmKey).\(id.uuidString)"
    }

    /// 该服务商是否已确认上传（严格按 provider.id 隔离，不再被旧版全局标记绕过）。
    public func uploadConfirmed(for provider: AIAPIProvider) -> Bool {
        confirmedProviderIDs.contains(provider.id) || defaults.bool(forKey: Self.confirmKey(for: provider.id))
    }

    public func confirmUpload(for provider: AIAPIProvider) {
        defaults.set(true, forKey: Self.confirmKey(for: provider.id))
        confirmedProviderIDs.insert(provider.id)
    }

    public func confirmUpload() {
        uploadConfirmed = true
        if let cur = defaultConfig { confirmUpload(for: cur) }
    }
    public func resetUploadConfirmation() {
        uploadConfirmed = false
        for c in configs {
            defaults.removeObject(forKey: Self.confirmKey(for: c.id))
        }
        confirmedProviderIDs.removeAll()
    }

    public func resetUploadConfirmation(for provider: AIAPIProvider) {
        defaults.removeObject(forKey: Self.confirmKey(for: provider.id))
        confirmedProviderIDs.remove(provider.id)
    }

    /// 配置齐全 + 已保存 Key 才算就绪（本地 Ollama 等免 Key 服务除外）
    public func isReady(_ provider: AIAPIProvider) -> Bool {
        let keyOptional = Self.keyOptional(provider)
        return provider.endpoint != nil
            && !provider.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (keyOptional || hasAPIKey(for: provider))
    }

    /// 是否是免 Key 的本地服务（如 http://localhost:11434/v1 的 Ollama）。
    public nonisolated static func keyOptional(_ provider: AIAPIProvider) -> Bool {
        if AIProviderPresets.all.first(where: { $0.baseURL == provider.baseURL })?.requiresAPIKey == false {
            return true
        }
        guard let host = URL(string: provider.baseURL)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// 兼容旧版单配置（`GerbeePDF.externalAI.config` + 全局 `api-key`）：首次启动时迁移成第一条 provider。
    public func migrateLegacyIfNeeded() {
        let legacyKey = "GerbeePDF.externalAI.config"
        guard configs.isEmpty,
              let data = defaults.data(forKey: legacyKey),
              let legacy = try? JSONDecoder().decode(LegacyExternalAIConfig.self, from: data),
              !legacy.baseURL.isEmpty, !legacy.model.isEmpty else { return }
        let provider = AIAPIProvider(name: "OpenAI", baseURL: legacy.baseURL, modelID: legacy.model)
        do {
            try store(provider, apiKey: "")
            if let legacySecret = KeychainStore(service: keychainService, account: "api-key").string(),
               !legacySecret.isEmpty {
                try setAPIKey(legacySecret, for: provider)
            }
            uploadConfirmed = false
            if legacy.uploadConfirmed == true { confirmUpload(for: provider) }
            defaults.removeObject(forKey: legacyKey)
            GerbeeAIPaths.log("migrated legacy external AI config")
        } catch {
            GerbeeAIPaths.log("legacy AI config migration failed: \(error.localizedDescription)")
        }
    }

    private struct LegacyExternalAIConfig: Codable {
        var enabled: Bool?
        var baseURL: String
        var model: String
        var uploadConfirmed: Bool?
    }
}
