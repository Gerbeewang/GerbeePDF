// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
#if canImport(Combine)
import Combine
#endif

// MARK: - 本地 GGUF 模型目录（与 GerbeeTranslate 同源，固定版本 Hugging Face 链接 + SHA-256）

/// 可下载的本地 GGUF 模型（角色与 GerbeeTranslate 的 LLM 目录保持一致）。
public struct LLMCatalogModel: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var languages: [String]
    public var license: String
    public var sourceRepo: String
    public var files: [CatalogFile]
    public var recommended: Bool
    /// 磁盘占用（字节，用于展示）
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// 安装目录名（取名称首词，与 GerbeeTranslate 的目录约定一致）
    public var directoryName: String {
        name.components(separatedBy: " ").first ?? "Custom"
    }

    public init(id: String, name: String, summary: String, languages: [String], license: String,
                sourceRepo: String, files: [CatalogFile], recommended: Bool) {
        self.id = id; self.name = name; self.summary = summary; self.languages = languages
        self.license = license; self.sourceRepo = sourceRepo; self.files = files; self.recommended = recommended
    }
}

public struct CatalogFile: Codable, Hashable, Sendable {
    public var filename: String
    public var url: String
    public var size: Int64
    public var sha256: String

    public init(filename: String, url: String, size: Int64, sha256: String) {
        self.filename = filename; self.url = url; self.size = size; self.sha256 = sha256
    }
}

public enum LLMCatalog {
    /// 本地摘要/问答推荐的 GGUF 模型（均为 Apache-2.0）。
    public static let models: [LLMCatalogModel] = [
        LLMCatalogModel(
            id: "qwen3.5-4b-q4km",
            name: "Qwen3.5-4B (Q4_K_M)",
            summary: "推荐入门模型。约 3GB，速度快，适合日常文档总结与问答。",
            languages: ["多语言"],
            license: "Apache-2.0",
            sourceRepo: "ggml-org/Qwen3.5-4B-GGUF",
            files: [
                CatalogFile(
                    filename: "Qwen3.5-4B-Q4_K_M.gguf",
                    url: "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/8d43d974efc48399cb58957ad49c8b26bf5a109c/Qwen3.5-4B-Q4_K_M.gguf",
                    size: 3_032_091_584,
                    sha256: "217002fa8008ef4fc6d548353a3aebef055a96e6ff8e0e2c0953ef8254a89c14")
            ],
            recommended: true
        ),
        LLMCatalogModel(
            id: "qwen3.5-4b-q8",
            name: "Qwen3.5-4B (Q8_0)",
            summary: "4B 高精度量化。质量更好，体积约 4.5GB。",
            languages: ["多语言"],
            license: "Apache-2.0",
            sourceRepo: "ggml-org/Qwen3.5-4B-GGUF",
            files: [
                CatalogFile(
                    filename: "Qwen3.5-4B-Q8_0.gguf",
                    url: "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/8d43d974efc48399cb58957ad49c8b26bf5a109c/Qwen3.5-4B-Q8_0.gguf",
                    size: 4_482_403_264,
                    sha256: "1b19cef95f45262988c3a82319cc0018022ef4a930ee11182425023587cd2ca5")
            ],
            recommended: false
        ),
        LLMCatalogModel(
            id: "qwen3.5-9b-q4km",
            name: "Qwen3.5-9B (Q4_K_M)",
            summary: "更大模型。总结质量更好，需要约 6GB 内存，24GB 设备可流畅运行。",
            languages: ["多语言"],
            license: "Apache-2.0",
            sourceRepo: "unsloth/Qwen3.5-9B-GGUF",
            files: [
                CatalogFile(
                    filename: "Qwen3.5-9B-Q4_K_M.gguf",
                    url: "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/3885219b6810b007914f3a7950a8d1b469d598a5/Qwen3.5-9B-Q4_K_M.gguf",
                    size: 5_680_522_464,
                    sha256: "03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8")
            ],
            recommended: false
        ),
        LLMCatalogModel(
            id: "qwen3-4b-instruct-q4km",
            name: "Qwen3-4B-Instruct-2507 (Q4_K_M)",
            summary: "非思考模式指令模型，响应直接，适合总结与问答。",
            languages: ["多语言"],
            license: "Apache-2.0",
            sourceRepo: "unsloth/Qwen3-4B-Instruct-2507-GGUF",
            files: [
                CatalogFile(
                    filename: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
                    url: "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
                    size: 2_497_281_120,
                    sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597")
            ],
            recommended: false
        ),
    ]
}

// MARK: - 已安装模型

/// 已安装的 GGUF 模型（含 GGUF 头部解析出的上下文长度）。
public struct InstalledLLMModel: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var sizeBytes: Int64
    public var quantization: String
    public var parameterCount: String
    public var contextLength: Int
    public var source: String
    public var installedAt: Date
    public var sha256: String

    public init(id: String, name: String, path: String, sizeBytes: Int64, quantization: String,
                parameterCount: String, contextLength: Int, source: String, installedAt: Date, sha256: String) {
        self.id = id; self.name = name; self.path = path; self.sizeBytes = sizeBytes
        self.quantization = quantization; self.parameterCount = parameterCount
        self.contextLength = contextLength; self.source = source
        self.installedAt = installedAt; self.sha256 = sha256
    }

    public var exists: Bool {
        let url = URL(fileURLWithPath: path)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
        return info.isRegularFile == true && Int64(info.fileSize ?? -1) == sizeBytes
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public var pickerTitle: String {
        guard !quantization.isEmpty, !name.localizedCaseInsensitiveContains(quantization) else { return name }
        return "\(name) · \(quantization)"
    }
}

// MARK: - GGUF 元数据读取（仅读头部与张量目录，不加载权重）

public enum LLMGGUFReader {
    public struct Meta: Sendable {
        public var name: String?
        public var quantization: String?
        public var parameterCount: String?
        public var contextLength: Int?
    }

    public static func read(url: URL) -> Meta? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return try? data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var reader = Reader(bytes: bytes)
            return try reader.readHeader()
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var index = 0
        let invalid = CocoaError(.fileReadCorruptFile)

        mutating func skip(_ count: Int) throws {
            guard count >= 0, count <= bytes.count - index else { throw invalid }
            index += count
        }

        mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> Int {
            let start = index
            try skip(MemoryLayout<T>.size)
            let value = bytes.loadUnaligned(fromByteOffset: start, as: type)
            guard let result = Int(exactly: T(littleEndian: value)) else { throw invalid }
            return result
        }

        mutating func string() throws -> String {
            let length = try number(UInt64.self)
            guard length <= 1 << 20 else { throw invalid }
            let start = index
            try skip(length)
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        mutating func skipValues(type: Int, count: Int) throws {
            if type == 8 {
                for _ in 0..<count {
                    let length = try number(UInt64.self)
                    try skip(length)
                }
            } else {
                let width: Int
                switch type {
                case 0, 1, 7: width = 1
                case 2, 3: width = 2
                case 4, 5, 6: width = 4
                case 10, 11, 12: width = 8
                default: throw invalid
                }
                guard count <= (bytes.count - index) / width else { throw invalid }
                try skip(count * width)
            }
        }

        mutating func readHeader() throws -> Meta {
            guard bytes.starts(with: Array("GGUF".utf8)) else { throw invalid }
            try skip(4)
            guard try (2...3).contains(number(UInt32.self)) else { throw invalid }
            let tensorCount = try number(UInt64.self)
            let kvCount = try number(UInt64.self)
            guard tensorCount > 0 else { throw invalid }

            var meta = Meta()
            var alignment = 32
            for _ in 0..<kvCount {
                let key = try string()
                let type = try number(UInt32.self)
                switch type {
                case 4, 5:
                    let value = try number(UInt32.self)
                    if key.hasSuffix(".context_length") { meta.contextLength = value }
                    if key == "general.alignment" { alignment = value }
                case 8 where key == "general.name": meta.name = try string()
                case 8 where key == "general.size_label": meta.parameterCount = try string()
                case 9:
                    let elementType = try number(UInt32.self)
                    let count = try number(UInt64.self)
                    try skipValues(type: elementType, count: count)
                default: try skipValues(type: type, count: 1)
                }
            }

            var required = 0
            for _ in 0..<tensorCount {
                try skipValues(type: 8, count: 1)
                let dimensions = try number(UInt32.self)
                guard (1...4).contains(dimensions) else { throw invalid }
                var elements = 1
                for _ in 0..<dimensions {
                    let length = try number(UInt64.self)
                    guard length > 0, length <= Int.max / elements else { throw invalid }
                    elements *= length
                }
                let type = try number(UInt32.self)
                let offset = try number(UInt64.self)
                let width = type == 0 ? 4 : (type == 1 || type == 30 ? 2 : 0)
                let (length, overflow) = elements.multipliedReportingOverflow(by: width)
                guard !overflow, offset <= bytes.count - max(1, length) else { throw invalid }
                required = max(required, offset + max(1, length))
            }
            guard alignment > 0 else { throw invalid }
            try skip((alignment - index % alignment) % alignment)
            try skip(required)
            return meta
        }
    }
}

// MARK: - 模型注册表

/// 已安装模型注册表（扫描 Application Support/GerbeePDF/LLMModels 与导入文件）。
@MainActor
public final class LLMModelRegistry: ObservableObject {
    public static let shared = LLMModelRegistry()

    @Published public private(set) var models: [InstalledLLMModel] = []
    @Published public var selectedModelID: String {
        didSet { defaults.set(selectedModelID, forKey: Self.selectedKey) }
    }

    static let selectedKey = "GerbeePDF.llm.selectedModelID"
    private static let registryKey = "GerbeePDF.llm.registry"
    private let defaults: UserDefaults

    private init() {
        let defaults = GerbeeAIPaths.defaults
        self.defaults = defaults
        selectedModelID = defaults.string(forKey: Self.selectedKey) ?? ""
        load()
        if selectedModel == nil {
            selectedModelID = models.first(where: \.exists)?.id ?? ""
        }
    }

    public var selectedModel: InstalledLLMModel? {
        models.first { $0.id == selectedModelID && $0.exists }
    }

    public func isInstalled(_ catalog: LLMCatalogModel) -> Bool {
        guard let file = catalog.files.first else { return false }
        return models.contains {
            $0.sizeBytes == file.size && URL(fileURLWithPath: $0.path).lastPathComponent == file.filename && $0.exists
        }
    }

    public func load() {
        GerbeeAIPaths.ensureDirectories()
        if let data = defaults.data(forKey: Self.registryKey),
           let decoded = try? JSONDecoder().decode([InstalledLLMModel].self, from: data) {
            models = decoded.compactMap { stored in
                guard FileManager.default.fileExists(atPath: stored.path) else { return nil }
                var model = stored
                if let meta = LLMGGUFReader.read(url: URL(fileURLWithPath: stored.path)) {
                    if let ctx = meta.contextLength { model.contextLength = ctx }
                    if let params = meta.parameterCount { model.parameterCount = params }
                }
                return model
            }
        } else {
            models = []
        }
        scanDisk()
    }

    private func save() {
        GerbeeAIPaths.ensureDirectories()
        if let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: Self.registryKey)
        }
    }

    /// 扫描 LLMModels 目录，自动登记所有 .gguf 文件（跳过 mmproj / mtp 辅助文件）。
    public func scanDisk() {
        defer {
            if selectedModel == nil {
                selectedModelID = models.first(where: \.exists)?.id ?? ""
            }
        }
        let fm = FileManager.default
        GerbeeAIPaths.ensureDirectories()
        guard let enumerator = fm.enumerator(at: GerbeeAIPaths.llmModels,
                                             includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { return }
        var found: [String] = []
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "gguf" else { continue }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            let n = url.lastPathComponent.lowercased()
            if n.hasPrefix("mmproj") || n.hasPrefix("mtp-") { continue }
            found.append(url.path)
        }
        let before = models.count
        models.removeAll { !$0.exists }
        var changed = models.count != before
        for path in found where !models.contains(where: { $0.path == path }) {
            if let m = Self.inspect(gguf: URL(fileURLWithPath: path)) {
                models.append(m)
                changed = true
            }
        }
        if changed {
            models.sort { $0.name < $1.name }
            save()
        }
    }

    /// 解析 GGUF 头部元数据并生成模型记录。
    public static func inspect(gguf url: URL) -> InstalledLLMModel? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else { return nil }
        let filename = url.lastPathComponent
        guard let meta = LLMGGUFReader.read(url: url) else { return nil }
        let name = meta.name ?? filename.replacingOccurrences(of: ".gguf", with: "")
        let quant = meta.quantization ?? inferQuantization(filename)
        let params = meta.parameterCount ?? inferParams(name)
        return InstalledLLMModel(
            id: url.path,
            name: name,
            path: url.path,
            sizeBytes: size,
            quantization: quant,
            parameterCount: params,
            contextLength: meta.contextLength ?? 4096,
            source: "本地文件",
            installedAt: (attrs[.creationDate] as? Date) ?? Date(),
            sha256: ""
        )
    }

    public nonisolated static func inferQuantization(_ filename: String) -> String {
        let upper = filename.uppercased()
        for q in ["IQ1_S", "IQ1_M", "IQ2_XXS", "IQ2_XS", "IQ2_M", "IQ3_XXS", "IQ3_XS", "IQ3_M",
                  "IQ4_NL", "IQ4_XS", "Q2_K", "Q3_K_S", "Q3_K_M", "Q3_K_L", "Q4_0", "Q4_1",
                  "Q4_K_S", "Q4_K_M", "Q5_0", "Q5_1", "Q5_K_S", "Q5_K_M", "Q6_K", "Q8_0",
                  "BF16", "F16", "F32"] {
            if upper.contains(q) { return q }
        }
        return "未知"
    }

    public nonisolated static func inferParams(_ name: String) -> String {
        let lower = name.lowercased()
        if let range = lower.range(of: #"[0-9]+(?:\.[0-9]+)?b\b"#, options: .regularExpression) {
            return lower[range].uppercased()
        }
        return "未知"
    }

    public func register(_ model: InstalledLLMModel) {
        models.removeAll { $0.path == model.path }
        models.append(model)
        models.sort { $0.name < $1.name }
        if selectedModel == nil { selectedModelID = model.id }
        save()
    }

    /// 仅供测试 / 恢复用：同时恢复内存和当前 defaults，避免 register 留下持久条目。
    public func setModelsForTesting(_ models: [InstalledLLMModel], selectedID: String?) {
        self.models = models
        self.selectedModelID = selectedID ?? models.first(where: \.exists)?.id ?? ""
        save()
    }

    public func delete(_ model: InstalledLLMModel) throws {
        if FileManager.default.fileExists(atPath: model.path) {
            try FileManager.default.removeItem(atPath: model.path)
        }
        // 清理空目录（仅当位于 LLMModels 下）
        let parent = URL(fileURLWithPath: model.path).deletingLastPathComponent()
        if parent.path.hasPrefix(GerbeeAIPaths.llmModels.path),
           let items = try? FileManager.default.contentsOfDirectory(atPath: parent.path), items.isEmpty {
            try? FileManager.default.removeItem(at: parent)
        }
        models.removeAll { $0.id == model.id }
        if selectedModel == nil { selectedModelID = models.first(where: \.exists)?.id ?? "" }
        save()
    }

    /// 导入 GGUF 文件的异步版本：拷贝与 GGUF 头解析都在后台线程完成。
    /// 同步版 `importModel` 会冻结 UI 数十秒（3~5.7GB 文件）。
    public func importModelAsync(from url: URL) async throws -> InstalledLLMModel {
        let fm = FileManager.default
        guard url.pathExtension.lowercased() == "gguf" else {
            throw NSError(domain: "LLMModelRegistry", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "只支持 .gguf 格式的模型文件"
            ])
        }
        let folder = url.deletingLastPathComponent().lastPathComponent
        let destDir: URL
        if folder != "LLMModels" && !folder.isEmpty && folder != "Custom" {
            destDir = GerbeeAIPaths.llmModels.appendingPathComponent(folder, isDirectory: true)
        } else {
            destDir = GerbeeAIPaths.llmModels.appendingPathComponent("Custom", isDirectory: true)
        }
        let dest = destDir.appendingPathComponent(url.lastPathComponent)
        // 拷贝 + 头解析整体放到后台线程
        let inspected: InstalledLLMModel? = try await Task.detached(priority: .userInitiated) {
            GerbeeAIPaths.ensureDirectories()
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                throw NSError(domain: "LLMModelRegistry", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "同名模型文件已存在：\(url.lastPathComponent)"
                ])
            }
            try fm.copyItem(at: url, to: dest)
            // inspect 是 @MainActor 隔离的静态方法；这里只需要它的非隔离部分
            // （读文件属性 + 解析 GGUF 头），用 LLMGGUFReader 自行组装。
            guard let meta = LLMGGUFReader.read(url: dest),
                  let attrs = try? fm.attributesOfItem(atPath: dest.path),
                  let size = attrs[.size] as? Int64 else {
                try? fm.removeItem(at: dest)
                throw NSError(domain: "LLMModelRegistry", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "无法读取 GGUF 模型信息"
                ])
            }
            let filename = dest.lastPathComponent
            let name = meta.name ?? filename.replacingOccurrences(of: ".gguf", with: "")
            return InstalledLLMModel(
                id: dest.path,
                name: name,
                path: dest.path,
                sizeBytes: size,
                quantization: meta.quantization ?? Self.inferQuantization(filename),
                parameterCount: meta.parameterCount ?? Self.inferParams(name),
                contextLength: meta.contextLength ?? 4096,
                source: "本地文件",
                installedAt: (attrs[.creationDate] as? Date) ?? Date(),
                sha256: ""
            )
        }.value
        guard let m = inspected else {
            throw NSError(domain: "LLMModelRegistry", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "无法读取 GGUF 模型信息"
            ])
        }
        register(m)
        return m
    }

    /// 导入 GGUF 文件（复制到 LLMModels/Custom 或同名目录）。
    public func importModel(from url: URL) throws -> InstalledLLMModel {
        let fm = FileManager.default
        guard url.pathExtension.lowercased() == "gguf" else {
            throw NSError(domain: "LLMModelRegistry", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "只支持 .gguf 格式的模型文件"
            ])
        }
        GerbeeAIPaths.ensureDirectories()
        let folder = url.deletingLastPathComponent().lastPathComponent
        let destDir: URL
        if folder != "LLMModels" && !folder.isEmpty && folder != "Custom" {
            destDir = GerbeeAIPaths.llmModels.appendingPathComponent(folder, isDirectory: true)
        } else {
            destDir = GerbeeAIPaths.llmModels.appendingPathComponent("Custom", isDirectory: true)
        }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let dest = destDir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            throw NSError(domain: "LLMModelRegistry", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "同名模型文件已存在：\(url.lastPathComponent)"
            ])
        }
        try fm.copyItem(at: url, to: dest)
        guard let m = Self.inspect(gguf: dest) else {
            try? fm.removeItem(at: dest)
            throw NSError(domain: "LLMModelRegistry", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "无法读取 GGUF 模型信息"
            ])
        }
        register(m)
        return m
    }
}
