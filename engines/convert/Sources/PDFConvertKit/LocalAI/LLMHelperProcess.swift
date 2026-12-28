// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

// MARK: - Helper 响应

public struct LLMHelperResponse: @unchecked Sendable {
    public let dict: [String: Any]
    public subscript(_ key: String) -> Any? { dict[key] }
    public var error: String? { dict["error"] as? String }
    public var backend: String? { dict["backend"] as? String }
    public var ok: Bool { dict["ok"] as? Bool ?? false }
}

// MARK: - Helper 进程管理（参考 GerbeeTranslate HelperProcess 设计）

/// 独立 LLMHelper 子进程：
/// - 通过 stdin/stdout 的行分隔 JSON 通信，不开放任何网络端口；
/// - 空闲超时后真正终止进程，释放统一内存与 Metal 资源；
/// - 模型/上下文配置变化时自动重启加载。
public final class LLMHelperProcess: @unchecked Sendable {
    public enum State: Equatable {
        case stopped
        case launching
        case ready
        case busy
        case failed(String)
    }

    public enum HelperError: LocalizedError {
        case notFound(String)
        case loadFailed(String)
        case remote(String)
        case stopped
        case timeout(Int)
        case badResponse(String)
        case crashed(String)

        public var errorDescription: String? {
            switch self {
            case .notFound(let p): return "找不到本地推理组件：\(p)。请重新安装/打包应用，或执行 scripts/build-llm-helper.sh。"
            case .loadFailed(let m): return "模型加载失败：\(m)"
            case .remote(let m): return m
            case .stopped: return "推理进程未运行"
            case .timeout(let s): return "推理超时（\(s) 秒）"
            case .badResponse(let s): return "推理组件返回了无法解析的内容：\(s)"
            case .crashed(let n): return "\(n) 进程意外退出"
            }
        }
    }

    private let lock = NSLock()
    private var currentState: State = .stopped
    public var state: State { lock.lock(); defer { lock.unlock() }; return currentState }
    public var onStateChange: ((State) -> Void)?

    public private(set) var backend: String = ""
    public private(set) var loadMilliseconds: Int = 0

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var readBuffer = Data()
    private var idleTimer: DispatchSourceTimer?
    private var idleGeneration = UUID()
    private var activeRequests = 0
    private var loadedConfiguration: Data?
    private var shuttingDown = false
    /// 用户主动点了「立即释放内存」：在途 request 失败时不应把状态覆盖成 .failed。
    private var terminating = false
    private let queue: DispatchQueue
    private let ioQueue: DispatchQueue
    private var idleTimeout: TimeInterval

    public init(idleTimeout: TimeInterval = 120) {
        self.idleTimeout = max(10, idleTimeout)
        self.queue = DispatchQueue(label: "com.gerbeepdf.llmhelper.state")
        self.ioQueue = DispatchQueue(label: "com.gerbeepdf.llmhelper.io")
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    // MARK: 生命周期

    /// 发一次生成请求；若需要加载/切换模型，先加载再生成（同一串行队列保证并发安全）。
    /// - Parameters:
    ///   - timeout: 生成阶段超时（默认 300 秒）。
    ///   - loadTimeout: 模型加载阶段超时。5~6GB GGUF 冷盘读取 + 首次 Metal shader 编译常超过 120 秒，
    ///     必须给足，否则用户会看到「推理超时」但实际是加载超时，且没有重试机会。
    public func request(_ payload: [String: Any], loading loadRequest: [String: Any],
                        timeout: TimeInterval = 300,
                        loadTimeout: TimeInterval = 900) async throws -> LLMHelperResponse {
        try Task.checkCancellation()
        let configuration = try JSONSerialization.data(withJSONObject: loadRequest, options: .sortedKeys)
        let requestData = try JSONSerialization.data(withJSONObject: payload)
        let cancellation = RequestCancellation()
        beginRequest()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ioQueue.async {
                    let result = Result { () -> LLMHelperResponse in
                        try cancellation.check()
                        do {
                            if !self.isRunning || self.loadedConfiguration != configuration {
                                if self.isRunning { self.terminateOnQueue() }
                                self.setState(.launching)
                                try self.launch()
                                let loaded = try self.send(configuration, cancellation: cancellation, timeout: loadTimeout)
                                if let error = loaded.error { throw HelperError.loadFailed(error) }
                                self.backend = loaded.backend ?? ""
                                self.loadMilliseconds = loaded["load_ms"] as? Int ?? 0
                                self.loadedConfiguration = configuration
                            }
                            try cancellation.check()
                            self.setState(.busy)
                            let response = try self.send(requestData, cancellation: cancellation, timeout: timeout)
                            if let error = response.error { throw HelperError.remote(error) }
                            try cancellation.check()
                            self.setState(.ready)
                            var fields = response.dict
                            if fields["backend"] == nil, !self.backend.isEmpty { fields["backend"] = self.backend }
                            return LLMHelperResponse(dict: fields)
                        } catch is CancellationError {
                            if self.isRunning { self.setState(.ready) }
                            throw CancellationError()
                        } catch {
                            self.terminateOnQueue()
                            // 主动终止导致在途请求失败时保持 stopped，不显示「失败」。
                            let intentional = self.lock.withLock { self.terminating }
                            if !intentional { self.setState(.failed(error.localizedDescription)) }
                            throw error
                        }
                    }
                    self.endRequest()
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// 异步终止（排队，不打断其它在途推理）。
    public func terminate() {
        ioQueue.async { self.terminateOnQueue() }
    }

    /// 立即终止（释放内存按钮用）。
    public func terminateNow() {
        lock.lock()
        terminating = true
        let p = process
        lock.unlock()
        if let p, p.isRunning {
            if let input = p.standardInput as? Pipe {
                try? input.fileHandleForWriting.write(contentsOf: Data("{\"cmd\":\"quit\"}\n".utf8))
            }
            p.terminate()
        }
        ioQueue.async {
            self.terminateOnQueue(interrupt: true)
            self.lock.lock()
            self.terminating = false
            self.lock.unlock()
            self.setState(.stopped)
        }
    }

    /// 应用退出回调不能等待长推理，直接终止子进程。
    public func shutdownForAppExit() {
        let child = lock.withLock {
            shuttingDown = true
            return process
        }
        if let child, child.isRunning {
            child.terminate()
        }
    }

    public func setIdleTimeout(_ seconds: TimeInterval) {
        lock.lock()
        idleTimeout = max(10, seconds)
        lock.unlock()
        scheduleIdleExit()
    }

    private func terminateOnQueue(ifIdle generation: UUID? = nil, interrupt: Bool = false) {
        lock.lock()
        if let generation,
           idleGeneration != generation || activeRequests != 0 {
            lock.unlock()
            return
        }
        cancelIdleTimerLocked()
        let p = process
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        readBuffer.removeAll()
        loadedConfiguration = nil
        backend = ""
        loadMilliseconds = 0
        lock.unlock()

        if generation != nil { GerbeeAIPaths.log("LLMHelper idle → exiting to free memory") }
        if let p, p.isRunning {
            if !interrupt, let input = p.standardInput as? Pipe {
                try? input.fileHandleForWriting.write(contentsOf: Data("{\"cmd\":\"quit\"}\n".utf8))
            }
            let deadline = Date().addingTimeInterval(interrupt ? 0 : 1.5)
            while p.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if p.isRunning {
                p.terminate()
                let hard = Date().addingTimeInterval(1.0)
                while p.isRunning && Date() < hard {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        setState(.stopped)
        GerbeeAIPaths.log("LLMHelper terminated; memory released")
    }

    // MARK: 空闲退出

    private func scheduleIdleExit() {
        lock.lock()
        cancelIdleTimerLocked()
        guard process != nil, activeRequests == 0 else { lock.unlock(); return }
        let generation = idleGeneration
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + idleTimeout)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.ioQueue.async {
                self.terminateOnQueue(ifIdle: generation)
            }
        }
        idleTimer = timer
        timer.resume()
        lock.unlock()
    }

    private func cancelIdleTimerLocked() {
        idleTimer?.cancel()
        idleTimer = nil
        idleGeneration = UUID()
    }

    private final class RequestCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        func check() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }
    }

    // MARK: 进程通信

    private func launch() throws {
        guard let exe = GerbeeAIPaths.helper("LLMHelper") else {
            throw HelperError.notFound("LLMHelper")
        }
        let p = Process()
        p.executableURL = exe
        p.arguments = []
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        // 丢弃 stderr（llama.cpp 的初始化/推理日志），避免管道写满阻塞
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
        var env = ProcessInfo.processInfo.environment
        // 让 dylib 从 Frameworks / 开发目录解析
        let libs = GerbeeAIPaths.runtimeLibraryPaths()
        if !libs.isEmpty {
            env["DYLD_LIBRARY_PATH"] = libs.joined(separator: ":")
            env["DYLD_FALLBACK_LIBRARY_PATH"] = libs.joined(separator: ":")
        }
        p.environment = env

        lock.lock()
        defer { lock.unlock() }
        guard !shuttingDown else { throw HelperError.stopped }
        try p.run()
        process = p
        stdinPipe = inPipe
        stdoutPipe = outPipe
        readBuffer.removeAll()
        GerbeeAIPaths.log("LLMHelper launched pid=\(p.processIdentifier)")
    }

    private func send(_ payload: Data, cancellation: RequestCancellation, timeout: TimeInterval = 120) throws -> LLMHelperResponse {
        lock.lock()
        guard let inHandle = stdinPipe?.fileHandleForWriting,
              let outHandle = stdoutPipe?.fileHandleForReading else {
            lock.unlock()
            throw HelperError.stopped
        }
        lock.unlock()

        var line = payload
        line.append(0x0A)
        try inHandle.write(contentsOf: line)

        let deadline = Date().addingTimeInterval(timeout)
        let newline = Data([0x0A])
        while true {
            if let range = readBuffer.range(of: newline) {
                let lineData = readBuffer.subdata(in: 0..<range.lowerBound)
                readBuffer.removeSubrange(0..<range.upperBound)
                if lineData.isEmpty { continue }
                guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    throw HelperError.badResponse(String(data: lineData.prefix(200), encoding: .utf8) ?? "?")
                }
                return LLMHelperResponse(dict: obj)
            }
            let milliseconds = Int32(max(0, deadline.timeIntervalSinceNow * 1_000))
            guard milliseconds > 0 else { throw HelperError.timeout(Int(timeout)) }
            var descriptor = pollfd(fd: outHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            do {
                try cancellation.check()
            } catch {
                terminateOnQueue(interrupt: true)
                throw error
            }
            let available = poll(&descriptor, 1, min(milliseconds, 100))
            if available == 0 { continue }
            if available < 0 {
                if errno == EINTR { continue }
                throw HelperError.crashed("LLMHelper")
            }
            let chunk = outHandle.availableData
            if chunk.isEmpty {
                throw HelperError.crashed("LLMHelper")
            }
            readBuffer.append(chunk)
        }
    }

    private func beginRequest() {
        lock.lock()
        activeRequests += 1
        cancelIdleTimerLocked()
        lock.unlock()
    }

    private func endRequest() {
        lock.lock()
        activeRequests -= 1
        lock.unlock()
        scheduleIdleExit()
    }

    private func setState(_ new: State) {
        lock.lock()
        currentState = new
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(new)
        }
    }
}
