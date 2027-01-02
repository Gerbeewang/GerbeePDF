// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// AI 助手相关本地目录与 Helper 路径解析。
/// 模型独立于应用程序存放：删除/升级 App 不会丢失模型（与 GerbeeTranslate 设计一致）。
public enum GerbeeAIPaths {
    /// 真实 GGUF 测试只在进程启动时显式设置模型变量且加载 XCTest 时隔离。
    /// 不在 setUp 中切换全局状态：同一执行器中其他测试可能更早访问 shared。
    static let testStorage: TestStorage? = {
        guard ProcessInfo.processInfo.environment["GERBEE_LLM_TEST_MODEL"] != nil,
              NSClassFromString("XCTestCase") != nil else { return nil }
        let storage = TestStorage()
        atexit { GerbeeAIPaths.testStorage?.cleanUp() }
        return storage
    }()

    static var defaults: UserDefaults { testStorage?.defaults ?? .standard }

    final class TestStorage: @unchecked Sendable {
        let suiteName: String
        let defaults: UserDefaults
        let root: URL
        let appSupport: URL
        fileprivate var cleanedUp = false // 由 logLock 保护，防止 Helper 的延迟日志重建目录。

        init() {
            let id = UUID().uuidString
            suiteName = "GerbeePDF.tests.localLLM.\(id)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                preconditionFailure("无法创建本地模型测试专用 defaults suite")
            }
            self.defaults = defaults
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-llm-storage-\(id)", isDirectory: true)
            appSupport = root.appendingPathComponent("Application Support/GerbeePDF", isDirectory: true)
        }

        func cleanUp() {
            GerbeeAIPaths.logLock.lock()
            defer { GerbeeAIPaths.logLock.unlock() }
            cleanedUp = true
            defaults.removePersistentDomain(forName: suiteName)
            _ = defaults.synchronize()
            try? FileManager.default.removeItem(at: root)
        }
    }

    public static let appSupport: URL = {
        if let storage = testStorage { return storage.appSupport }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("GerbeePDF", isDirectory: true)
    }()

    public static var llmModels: URL { appSupport.appendingPathComponent("LLMModels", isDirectory: true) }
    public static var config: URL { appSupport.appendingPathComponent("Config", isDirectory: true) }
    public static var logs: URL { appSupport.appendingPathComponent("Logs", isDirectory: true) }
    public static var cache: URL { appSupport.appendingPathComponent("Cache", isDirectory: true) }
    public static var llmRegistry: URL { config.appendingPathComponent("llm_models.json") }

    public static func ensureDirectories() {
        for dir in [appSupport, llmModels, config, logs, cache] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// 打包位置 / 开发位置候选 Helper 目录。
    /// 打包后位于 App.app/Contents/Helpers/LLMHelper；CLI 位于 Contents/MacOS/gerbeepdf-cli 时可向上找到 Contents/Helpers。
    private static var helperCandidates: [URL] {
        var list: [URL] = []
        let bundleURL = Bundle.main.bundleURL
        list.append(bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true))
        if let res = Bundle.main.resourceURL {
            list.append(res.appendingPathComponent("Helpers", isDirectory: true))
        }
        if let exe = Bundle.main.executableURL {
            let parent = exe.deletingLastPathComponent()
            list.append(parent.appendingPathComponent("Helpers", isDirectory: true))
            list.append(parent.deletingLastPathComponent().appendingPathComponent("Contents/Helpers", isDirectory: true))
            list.append(parent.appendingPathComponent("helpers", isDirectory: true))
        }
        // 开发期：仓库根目录 build/helpers（swift run / swift test 时 cwd 通常是仓库根）
        list.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/helpers", isDirectory: true))
        return list
    }

    private static var frameworkCandidates: [URL] {
        var list: [URL] = []
        let bundleURL = Bundle.main.bundleURL
        list.append(bundleURL.appendingPathComponent("Contents/Frameworks", isDirectory: true))
        if let exe = Bundle.main.executableURL {
            let parent = exe.deletingLastPathComponent()
            list.append(parent.appendingPathComponent("Frameworks", isDirectory: true))
            list.append(parent.deletingLastPathComponent().appendingPathComponent("Frameworks", isDirectory: true))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        list.append(cwd.appendingPathComponent("build/Frameworks", isDirectory: true))
        // 兜底：开发机未执行打包脚本时直接使用 bootstrap 下载的 arm64 运行库
        list.append(cwd.appendingPathComponent("Vendor/llm-lib/lib-arm64", isDirectory: true))
        return list
    }

    public static func helper(_ name: String) -> URL? {
        let fm = FileManager.default
        for dir in helperCandidates {
            let candidate = dir.appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// 供 LLMHelper 进程加载 llama.cpp / ggml 动态库的路径（DYLD_LIBRARY_PATH / DYLD_FALLBACK_LIBRARY_PATH）。
    public static func runtimeLibraryPaths() -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for dir in frameworkCandidates where FileManager.default.fileExists(atPath: dir.path) {
            if seen.insert(dir.path).inserted { out.append(dir.path) }
        }
        return out
    }

    private static let logLock = NSLock()

    public static func log(_ message: String) {
        let storage = testStorage
        logLock.lock()
        defer { logLock.unlock() }
        guard storage?.cleanedUp != true else { return }
        ensureDirectories()
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        let url = logs.appendingPathComponent("ai.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
