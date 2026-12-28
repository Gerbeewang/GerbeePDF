// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
#if canImport(Combine)
import Combine
#endif

// MARK: - 本地推理参数与推理服务（MainActor，UI 绑定）

@MainActor
public final class LocalLLMService: ObservableObject {
    public static let shared = LocalLLMService()

    @Published public private(set) var runtimeState: LLMHelperProcess.State = .stopped
    @Published public private(set) var backendDescription: String = ""
    @Published public private(set) var lastPromptTokens = 0
    @Published public private(set) var lastGenTokens = 0
    @Published public private(set) var lastTTFTms = 0
    @Published public private(set) var lastTotalMs = 0

    // 推理参数（持久化）
    @Published public var contextLength: Int {
        didSet { UserDefaults.standard.set(contextLength, forKey: "GerbeePDF.llm.contextLength") }
    }
    @Published public var temperature: Double {
        didSet { UserDefaults.standard.set(temperature, forKey: "GerbeePDF.llm.temperature") }
    }
    @Published public var topP: Double {
        didSet { UserDefaults.standard.set(topP, forKey: "GerbeePDF.llm.topP") }
    }
    @Published public var topK: Int {
        didSet { UserDefaults.standard.set(topK, forKey: "GerbeePDF.llm.topK") }
    }
    @Published public var maxTokens: Int {
        didSet { UserDefaults.standard.set(maxTokens, forKey: "GerbeePDF.llm.maxTokens") }
    }
    @Published public var gpuLayers: Int {
        didSet { UserDefaults.standard.set(gpuLayers, forKey: "GerbeePDF.llm.gpuLayers") }
    }
    /// 空闲多少秒后自动退出推理进程并释放内存
    @Published public var idleTimeout: Double {
        didSet {
            UserDefaults.standard.set(idleTimeout, forKey: "GerbeePDF.llm.idleTimeout")
            helper.setIdleTimeout(idleTimeout)
        }
    }

    public let helper: LLMHelperProcess

    private init() {
        let d = UserDefaults.standard
        contextLength = d.object(forKey: "GerbeePDF.llm.contextLength") as? Int ?? 8192
        temperature = d.object(forKey: "GerbeePDF.llm.temperature") as? Double ?? 0.2
        topP = d.object(forKey: "GerbeePDF.llm.topP") as? Double ?? 0.9
        topK = d.object(forKey: "GerbeePDF.llm.topK") as? Int ?? 40
        maxTokens = d.object(forKey: "GerbeePDF.llm.maxTokens") as? Int ?? 2048
        gpuLayers = d.object(forKey: "GerbeePDF.llm.gpuLayers") as? Int ?? -1
        let timeout = d.object(forKey: "GerbeePDF.llm.idleTimeout") as? Double ?? 120
        idleTimeout = timeout
        helper = LLMHelperProcess(idleTimeout: timeout)
        helper.onStateChange = { [weak self] state in
            Task { @MainActor in
                self?.runtimeState = state
                if case .stopped = state {
                    self?.backendDescription = ""
                }
                if case .failed(let msg) = state {
                    self?.backendDescription = msg
                }
            }
        }
        // 启动时扫描一次已安装模型
        LLMModelRegistry.shared.scanDisk()
    }

    public var isReady: Bool {
        runtimeState == .ready || runtimeState == .busy
    }

    public var stateDescription: String {
        switch runtimeState {
        case .stopped: return "未运行（内存已释放）"
        case .launching: return "正在启动…"
        case .ready: return "就绪"
        case .busy: return "推理中…"
        case .failed(let m): return "失败：\(m)"
        }
    }

    /// 生成文本。`modelID` 为空时使用注册表当前选中模型。
    public func generate(system: String, user: String, modelID: String? = nil, maxOutputTokens: Int? = nil,
                         temperatureOverride: Double? = nil) async throws -> String {
        let registry = LLMModelRegistry.shared
        let selected = modelID.map { id in registry.models.first { $0.id == id && $0.exists } } ?? registry.selectedModel
        guard let model = selected else {
            throw NSError(domain: "LocalLLM", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "尚未安装本地模型。请先在 AI 助手中下载或导入 GGUF 模型（或在设置 → AI 助手中安装）。"
            ])
        }
        let loadRequest: [String: Any] = [
            "cmd": "load",
            "model": model.path,
            "n_ctx": contextLength,
            "n_gpu_layers": gpuLayers,
        ]
        let resp = try await helper.request([
            "cmd": "generate",
            "system": system,
            "user": user,
            "n_predict": maxOutputTokens ?? maxTokens,
            "temperature": temperatureOverride ?? temperature,
            "top_p": topP,
            "top_k": topK,
            "disable_thinking": true,
        ], loading: loadRequest, timeout: 300)
        if let b = resp.backend, !b.isEmpty { backendDescription = b }
        lastPromptTokens = resp["prompt_tokens"] as? Int ?? 0
        lastGenTokens = resp["gen_tokens"] as? Int ?? 0
        lastTTFTms = resp["ttft_ms"] as? Int ?? 0
        lastTotalMs = resp["total_ms"] as? Int ?? 0
        let text = resp["text"] as? String ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "LocalLLM", code: 2, userInfo: [NSLocalizedDescriptionKey: "本地模型返回了空内容"])
        }
        // 上下文用尽会让 Helper 在句子中间腰斩输出；此前静默返回，被当作完整结果展示。
        if resp["truncated"] as? Bool == true {
            throw NSError(domain: "LocalLLM", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "输出因上下文长度不足被截断（已生成 \(lastGenTokens) tokens）。请在「AI 设置 → 推理参数」中调大上下文长度后重试。"
            ])
        }
        return trimmed
    }

    /// 重启运行时（切换模型/参数后生效）。
    public func restart() {
        helper.terminateNow()
        runtimeState = .stopped
        backendDescription = ""
    }

    /// 立即释放内存（终止推理进程）。
    public func releaseMemory() {
        helper.terminateNow()
        runtimeState = .stopped
        backendDescription = ""
    }

    /// 把选中的本地模型复制到公开的「本地模型」入口（如 GerbeeTranslate 已下载的同名权重）？
    /// 这里不做跨应用拷贝，保持各应用独立存放。
}
