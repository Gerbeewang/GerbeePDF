// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import Security

// MARK: - Keychain 存取（外部 AI API Key 不写入 UserDefaults / 代码 / 仓库）

/// 轻量 Keychain 通用密码存取器。可传入自定义 service/account 便于单元测试隔离。
public struct KeychainStore: Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    public func setData(_ data: Data) -> Bool {
        let query = baseQuery
        let attrs: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func data() -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let d = out as? Data else { return nil }
        return d
    }

    @discardableResult
    public func delete() -> Bool {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    public func setString(_ value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        return setData(data)
    }

    public func string() -> String? {
        data().flatMap { String(data: $0, encoding: .utf8) }
    }

    public func exists() -> Bool {
        string()?.isEmpty == false
    }
}

// MARK: - 外部 API 配置与首次上传确认

/// 外部 API 配置（默认关闭；API Key 只存 Keychain，UserDefaults 仅存开关 / 端点 / 模型 / 确认标记）。
public struct ExternalAIConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var baseURL: String
    public var model: String
    /// 仅作展示用：读取时由 Keychain 实际状态填充，不持久化密钥本身。
    public var hasAPIKey: Bool
    /// 是否已在首次启用时明确确认「将把文档片段发送到外部服务」。
    public var uploadConfirmed: Bool

    public init(enabled: Bool = false, baseURL: String = "", model: String = "",
                hasAPIKey: Bool = false, uploadConfirmed: Bool = false) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.hasAPIKey = hasAPIKey
        self.uploadConfirmed = uploadConfirmed
    }

    enum CodingKeys: String, CodingKey { case enabled, baseURL, model, hasAPIKey, uploadConfirmed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        hasAPIKey = try c.decodeIfPresent(Bool.self, forKey: .hasAPIKey) ?? false
        uploadConfirmed = try c.decodeIfPresent(Bool.self, forKey: .uploadConfirmed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(model, forKey: .model)
        try c.encode(uploadConfirmed, forKey: .uploadConfirmed)
        // hasAPIKey 不持久化，始终从 Keychain 实时查询
    }
}

/// 首次启用外部 API 的确认门禁（纯逻辑，便于测试）。
public enum ExternalAIUploadGate {
    /// 开启外部 API 前必须确认上传告知。
    public static func needsConfirmation(config: ExternalAIConfig) -> Bool {
        config.enabled && !config.uploadConfirmed
    }

    /// 外部 API 是否已具备可用条件（开启 + 已确认 + 有 Key + 端点/模型非空）。
    public static func isReady(config: ExternalAIConfig, hasAPIKey: Bool) -> Bool {
        config.enabled && config.uploadConfirmed && hasAPIKey
            && !config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 首次开启确认时的告知文案。
    /// 必须与实际外发内容一致：在线 API 走「整份文档提取文字喂给模型」路线（长文档分块上传），
    /// 扫描页默认直接渲染为图片发给视觉 API（免本地 OCR）。
    public static let confirmationMessage = """
    外部 API 默认关闭。开启后，AI 问答与长文档总结会把**当前文档提取出的文字**发送到您配置的外部服务\
    （OpenAI 兼容端点）；对于无文字层的扫描页，默认会把页面渲染为 JPEG 图片直接发给视觉模型（免本地 OCR 等待，可在 AI 助手中关闭改走本地 OCR）。\
    不含原始 PDF 文件本身；长文档会分块上传。API Key 仅保存在本机系统钥匙串中，不会写入偏好设置或仓库。\
    如不同意上传，请保持此功能关闭或改用本地模型；本地模型完全离线，不会上传任何内容。
    """
}

/// 外部 AI 配置存取：配置写 UserDefaults（不含 Key），API Key 读写 Keychain。
public enum ExternalAIConfigStore {
    private static let defaultsKey = "GerbeePDF.externalAI.config"
    static let keychain = KeychainStore(service: "com.gerbeepdf.externalai", account: "api-key")

    public static func load(defaults: UserDefaults = .standard) -> ExternalAIConfig {
        var cfg: ExternalAIConfig
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(ExternalAIConfig.self, from: data) {
            cfg = decoded
        } else {
            cfg = ExternalAIConfig()
        }
        cfg.hasAPIKey = keychain.exists()
        return cfg
    }

    public static func save(_ config: ExternalAIConfig, defaults: UserDefaults = .standard) {
        var cfg = config
        cfg.hasAPIKey = keychain.exists()
        if let data = try? JSONEncoder().encode(cfg) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    /// 保存 API Key 到系统钥匙串。
    @discardableResult
    public static func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { deleteAPIKey(); return true }
        let ok = keychain.setString(trimmed)
        if ok {
            var cfg = load()
            cfg.hasAPIKey = true
            save(cfg)
        }
        return ok
    }

    /// 读取 API Key（仅运行时从钥匙串读取）。
    public static func apiKey() -> String? {
        guard let s = keychain.string(), !s.isEmpty else { return nil }
        return s
    }

    public static func deleteAPIKey() {
        keychain.delete()
        var cfg = load()
        cfg.hasAPIKey = false
        save(cfg)
    }

    public static func hasAPIKey() -> Bool {
        keychain.exists()
    }

    /// 用户确认上传告知后调用：置 uploadConfirmed = true 并持久化。
    public static func confirmUpload(defaults: UserDefaults = .standard) {
        var cfg = load(defaults: defaults)
        cfg.uploadConfirmed = true
        save(cfg, defaults: defaults)
    }

    /// 关闭并重置确认状态（下次重新开启需再次确认）。
    public static func disableAndResetConfirmation(defaults: UserDefaults = .standard) {
        var cfg = load(defaults: defaults)
        cfg.enabled = false
        cfg.uploadConfirmed = false
        save(cfg, defaults: defaults)
    }
}

// MARK: - OpenAI 兼容 Chat Completions 客户端

public enum ExternalAIError: LocalizedError {
    case notConfigured
    case invalidURL(String)
    case httpStatus(Int, String)
    case visionUnsupported(String)
    case emptyResponse
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "外部 API 未就绪（需开启、确认上传并配置端点 / 模型 / Key）"
        case .invalidURL(let s): return "外部 API 地址无效：\(s)"
        case .httpStatus(let code, let body): return "外部 API 返回 HTTP \(code)：\(body.prefix(200))"
        case .visionUnsupported(let msg): return "当前 API 模型不支持直接看图（\(msg)），将尝试本地 OCR 后重试。"
        case .emptyResponse: return "外部 API 返回空内容"
        case .transport(let msg): return "外部 API 请求失败：\(msg)"
        }
    }
}

public enum ExternalAIClient {
    public struct ChatMessage: Codable, Sendable, Equatable {
        public var role: String
        public var content: String
        public init(role: String, content: String) { self.role = role; self.content = content }
    }

    /// 推理系列模型（o1 / o3 / o4）要求 `max_completion_tokens` 且通常不支持自定义 temperature。
    public static func isReasoningModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lower.split(separator: "/").last.map(String.init) ?? lower
        return base.hasPrefix("o1") || base.hasPrefix("o3") || base.hasPrefix("o4")
    }

    /// 判断 HTTP 错误体是否表明当前模型不支持多模态图片输入。
    public static func looksLikeVisionUnsupported(statusCode: Int, body: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let lower = body.lowercased()
        let hasImageWord = lower.contains("image") || lower.contains("vision") || lower.contains("multimodal")
            || lower.contains("image_url") || lower.contains("content must be a string")
        let hasRejectWord = lower.contains("not support") || lower.contains("unsupported")
            || lower.contains("invalid") || lower.contains("expected string") || lower.contains("not allowed")
            || lower.contains("does not support") || lower.contains("cannot process")
            || lower.contains("only support") || lower.contains("text-only") || lower.contains("multi_modal")
        return hasImageWord && hasRejectWord
    }

    private struct ChatResponse: Codable {
        struct Choice: Codable {
            struct Message: Codable { var content: String? }
            var message: Message?
            var text: String?
        }
        var choices: [Choice]?
    }

    /// 组装 OpenAI 兼容 `/chat/completions` POST 请求（纯函数，支持纯文本与多模态 JPEG 图片）。
    public static func makeRequest(config: ExternalAIConfig, apiKey: String,
                                   system: String, user: String,
                                   images: [Data] = [],
                                   temperature: Double = 0.2,
                                   maxTokens: Int = 1024,
                                   timeout: TimeInterval = 30) throws -> URLRequest {
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExternalAIError.notConfigured
        }
        let endpoint: String
        if base.hasSuffix("/chat/completions") {
            endpoint = base
        } else {
            endpoint = base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        }
        guard let url = URL(string: endpoint), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw ExternalAIError.invalidURL(base)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        let userContent: Any
        if images.isEmpty {
            userContent = user
        } else {
            var parts: [[String: Any]] = [["type": "text", "text": user]]
            for imgData in images {
                let b64 = imgData.base64EncodedString()
                parts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
                ])
            }
            userContent = parts
        }
        var payload: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userContent]
            ],
            "stream": false
        ]
        if isReasoningModel(config.model) {
            payload["max_completion_tokens"] = max(16, maxTokens)
        } else {
            payload["temperature"] = temperature
            payload["max_tokens"] = max(16, maxTokens)
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    /// 解析 OpenAI 兼容响应中的首条回复内容（纯函数，便于单元测试）。
    /// 兼容 OpenAI choices[].message.content / choices[].text，以及 Ollama 风格 message.content / content。
    public static func parseContent(from data: Data) throws -> String {
        if let decoded = try? JSONDecoder().decode(ChatResponse.self, from: data) {
            let text = decoded.choices?.first?.message?.content ?? decoded.choices?.first?.text ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        // 兼容 Ollama 风格：{"message":{"role":"assistant","content":"..."}} 或 {"content":"..."}
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let msg = obj["message"] as? [String: Any], let c = msg["content"] as? String {
                let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let c = obj["content"] as? String {
                let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let choices = obj["choices"] as? [[String: Any]], let first = choices.first,
               let msg = first["message"] as? [String: Any], let c = msg["content"] as? String {
                let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        throw ExternalAIError.emptyResponse
    }

    /// 获取 OpenAI 兼容服务端的模型列表（GET /models）。服务端不支持时返回空数组。
    public static func listModels(config: ExternalAIConfig, apiKey: String) async -> [String] {
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let url = modelsURL(base: base) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let arr = obj["data"] as? [[String: Any]] {
            return arr.compactMap { $0["id"] as? String }.sorted()
        }
        if let arr = obj["models"] as? [[String: Any]] {
            return arr.compactMap { $0["name"] as? String ?? $0["id"] as? String }.sorted()
        }
        return []
    }

    /// 由 Base URL 推导 /models 端点。
    public static func modelsURL(base: String) -> URL? {
        guard let comps = URLComponents(string: base) else { return nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") { path.removeLast("/chat/completions".count) }
        var out = comps
        out.path = path + "/models"
        return out.url
    }

    /// 发起请求并返回模型文本（支持附带 JPEG 页面图片直传多模态视觉模型）。仅在调用方已确认上传且配置就绪时使用。
    public static func chat(config: ExternalAIConfig, apiKey: String,
                            system: String, user: String,
                            images: [Data] = [],
                            temperature: Double = 0.2,
                            maxTokens: Int = 1024,
                            timeout: TimeInterval? = nil) async throws -> String {
        // 按请求规模与图片数量放宽超时：长文档或视觉请求常需 30~120 秒。
        let textBonus = Double(system.count + user.count) / 200.0
        let tokenBonus = Double(maxTokens) / 4.0
        let imageBonus = Double(images.count) * 10.0
        let estimated = timeout ?? min(600.0, max(60.0, 60.0 + textBonus + tokenBonus + imageBonus))
        let req = try makeRequest(config: config, apiKey: apiKey, system: system, user: user,
                                  images: images, temperature: temperature, maxTokens: maxTokens, timeout: estimated)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let body = String(data: data, encoding: .utf8) ?? ""
                if !images.isEmpty && looksLikeVisionUnsupported(statusCode: http.statusCode, body: body) {
                    throw ExternalAIError.visionUnsupported("HTTP \(http.statusCode): \(body.prefix(160))")
                }
                throw ExternalAIError.httpStatus(http.statusCode, body)
            }
            return try parseContent(from: data)
        } catch let e as ExternalAIError {
            throw e
        } catch {
            throw ExternalAIError.transport(error.localizedDescription)
        }
    }
}

// MARK: - 提示词模板（问答 / 总结）

public enum AIAssistantPrompts {
    public static let qaInstructions = """
    你是文档问答助手。只能依据用户提供的文档片段回答，禁止使用片段之外的知识。
    回答末尾必须用 [p页码] 标注依据的片段页码（页码从 1 开始）；若片段中没有答案，直接回答「文档中未找到相关内容」。
    保持简洁，使用与问题相同的语言。
    """

    public static let summaryInstructions = """
    你是文档摘要助手。只能依据提供的文档内容，用与原文相同的语言输出简洁摘要，不要编造原文没有的信息。
    """

    public static func qaPrompt(question: String, hits: [RetrievalHit]) -> String {
        var out = "文档片段：\n"
        for (i, h) in hits.enumerated() {
            out += "[p\(h.chunk.pageIndex + 1)]\(h.chunk.heading.isEmpty ? "" : "（\(h.chunk.heading)）"): \(h.snippet)\n"
            if i >= 5 { break }
        }
        out += "\n问题：\(question)\n请只依据以上片段回答，并标注 [p页码]。"
        return out
    }

    public static func summaryPrompt(text: String, maxChars: Int = 120) -> String {
        "请用不超过 \(maxChars) 字总结以下文档内容：\n\n\(text)"
    }

    public static func sectionPrompt(heading: String, text: String) -> String {
        "请用 1-2 句话总结「\(heading)」这一节的核心内容（只依据以下文本）：\n\n\(text)"
    }

    /// 截断文本到 maxChars（避免超出设备端模型上下文）。
    public static func truncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let end = text.index(text.startIndex, offsetBy: maxChars)
        return String(text[..<end]) + "…"
    }
}
