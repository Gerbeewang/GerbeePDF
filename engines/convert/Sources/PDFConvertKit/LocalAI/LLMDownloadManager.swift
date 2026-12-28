// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CryptoKit

private enum LLMDownloadError: LocalizedError {
    case http(Int)
    case invalidFile

    var errorDescription: String? {
        switch self {
        case .http(let code): return "HTTP \(code)"
        case .invalidFile: return "模型文件大小或 SHA256 校验失败，请重试。"
        }
    }
}

// MARK: - 单文件传输（URLSessionDownloadDelegate，支持断点续传）

final class LLMFileTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let partialURL: URL
    let validate: @Sendable (HTTPURLResponse) throws -> Void
    let progress: @Sendable (Int64) -> Void
    let completion: CheckedContinuation<Void, Error>
    private var result: Result<Void, Error> = .failure(URLError(.cannotCreateFile))

    init(partialURL: URL,
         validate: @escaping @Sendable (HTTPURLResponse) throws -> Void,
         progress: @escaping @Sendable (Int64) -> Void,
         completion: CheckedContinuation<Void, Error>) {
        self.partialURL = partialURL
        self.validate = validate
        self.progress = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        result = Result {
            guard let response = downloadTask.response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            try validate(response)
            try FileManager.default.moveItem(at: location, to: partialURL)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completion.resume(throwing: error)
        } else {
            completion.resume(with: result)
        }
    }
}

// MARK: - 下载任务

@MainActor
public final class LLMDownloadTask: ObservableObject, Identifiable {
    public let id = UUID()
    public let modelID: String
    public var fileLabel: String
    public let destination: URL
    private let file: CatalogFile

    @Published public private(set) var progress: Double = 0
    @Published public private(set) var downloadedBytes: Int64 = 0
    @Published public private(set) var speed: Double = 0
    @Published public private(set) var state: State = .waiting

    public enum State: Equatable {
        case waiting, downloading, verifying, completed, cancelled
        case failed(String)
    }

    private var request: URLSessionDownloadTask?
    private var verifier: Task<Bool, Error>?
    private var startTime = Date()
    private var startBytes: Int64?
    private var resumeURL: URL { destination.appendingPathExtension("partial.resume") }

    public init(model: LLMCatalogModel, file: CatalogFile, directory: URL) {
        modelID = model.id
        fileLabel = model.name
        self.file = file
        destination = directory.appendingPathComponent(file.filename)
    }

    public var isActive: Bool {
        state == .waiting || state == .downloading || state == .verifying
    }

    public var sizeText: String {
        let done = ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
        return "\(done) / \(total)"
    }

    public func cancel() {
        guard isActive else { return }
        state = .cancelled
        verifier?.cancel()
        // resume data 由闭包交付（不在 error.userInfo 里）；此前用 `{ _ in }` 丢弃，
        // 导致用户点「取消」后下次下载必须从头开始，文件头声明的断点续传形同虚设。
        // 提前在 @MainActor 上捕获值，避免在 @Sendable 闭包内跨隔离域访问 self.resumeURL。
        let resumeTarget = self.resumeURL
        request?.cancel(byProducingResumeData: { data in
            guard let data else { return }
            try? data.write(to: resumeTarget, options: .atomic)
        })
    }

    private func checkCancellation() throws {
        try Task.checkCancellation()
        if state == .cancelled { throw CancellationError() }
    }

    private func updateProgress(_ bytes: Int64) {
        guard state == .downloading, bytes > downloadedBytes else { return }
        if startBytes == nil { startBytes = bytes }
        downloadedBytes = bytes
        progress = min(1, Double(bytes) / Double(max(1, file.size)))
        let elapsed = Date().timeIntervalSince(startTime)
        if elapsed > 0.5 { speed = Double(bytes - (startBytes ?? 0)) / elapsed }
    }

    private func transfer(to partialURL: URL) async throws {
        guard let url = URL(string: file.url) else { throw URLError(.badURL) }
        state = .downloading
        startTime = Date()
        let resume = try? Data(contentsOf: resumeURL)
        try? FileManager.default.removeItem(at: resumeURL)
        defer { request = nil }
        do {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = LLMFileTransfer(partialURL: partialURL, validate: { response in
                    guard (200...299).contains(response.statusCode) else {
                        throw LLMDownloadError.http(response.statusCode)
                    }
                }, progress: { [weak self] bytes in
                    Task { @MainActor in self?.updateProgress(bytes) }
                }, completion: continuation)
                let config = URLSessionConfiguration.default
                config.waitsForConnectivity = true
                config.timeoutIntervalForResource = 7200
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                let download = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
                request = download
                download.resume()
                session.finishTasksAndInvalidate()
            }
        } catch {
            if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                try? data.write(to: resumeURL, options: .atomic)
            }
            throw error
        }
    }

    private func verify(_ url: URL) async throws -> Bool {
        state = .verifying
        let expected = file.sha256.lowercased()
        let expectedSize = file.size
        let check = Task.detached(priority: .utility) { [url] in
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard (attrs[.size] as? Int64) == expectedSize else { return false }
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                try Task.checkCancellation()
                guard let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return digest == expected
        }
        verifier = check
        defer { verifier = nil }
        let valid = try await check.value
        try checkCancellation()
        return valid
    }

    public func run() async {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        let partialURL = folder.appendingPathComponent(".\(id).partial")
        defer { try? fm.removeItem(at: partialURL) }
        do {
            try checkCancellation()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var valid = false
            if fm.fileExists(atPath: destination.path) {
                valid = try await verify(destination)
            }
            if !valid {
                try await transfer(to: partialURL)
                try checkCancellation()
                guard try await verify(partialURL) else { throw LLMDownloadError.invalidFile }
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: partialURL)
                } else {
                    try fm.moveItem(at: partialURL, to: destination)
                }
            }
            try? fm.removeItem(at: resumeURL)
            downloadedBytes = file.size
            progress = 1
            state = .completed
        } catch {
            if state != .cancelled {
                state = (error is CancellationError) ? .cancelled : .failed(error.localizedDescription)
            }
        }
    }
}

// MARK: - 下载管理器

@MainActor
public final class LLMDownloadManager: ObservableObject {
    public static let shared = LLMDownloadManager()
    @Published public private(set) var tasks: [LLMDownloadTask] = []
    @Published private var activeModelIDs: Set<String> = []

    private init() {}

    public var hasActiveDownloads: Bool { !activeModelIDs.isEmpty }

    public func clearFinished() {
        tasks.removeAll { !$0.isActive }
    }

    public func isDownloading(modelID: String) -> Bool {
        activeModelIDs.contains(modelID)
    }

    public func task(for modelID: String) -> LLMDownloadTask? {
        tasks.first { $0.modelID == modelID && $0.isActive }
    }

    /// 下载并校验一个模型（同一个模型同一时间只允许一个下载入口）。
    /// 返回 true 表示全部文件校验通过。下载完成后自动登记到模型注册表。
    @discardableResult
    public func download(model: LLMCatalogModel, to directory: URL) async -> Bool {
        guard !model.files.isEmpty, activeModelIDs.insert(model.id).inserted else { return false }
        defer { activeModelIDs.remove(model.id) }
        tasks.removeAll { $0.modelID == model.id }
        for index in model.files.indices {
            let file = model.files[index]
            let task = LLMDownloadTask(model: model, file: file, directory: directory)
            task.fileLabel = "\(model.name) (\(index + 1)/\(model.files.count))"
            tasks.append(task)
            await withTaskCancellationHandler {
                await task.run()
            } onCancel: {
                Task { @MainActor in task.cancel() }
            }
            guard task.state == .completed else { return false }
        }
        LLMModelRegistry.shared.scanDisk()
        return true
    }
}

extension LLMDownloadTask {
    /// 下载状态的一行文字描述（供引导页与设置页复用）。
    public var stateText: String {
        switch state {
        case .waiting: return "等待中…"
        case .downloading:
            let pct = Int(progress * 100)
            let speed = speed > 0 ? " · \(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s" : ""
            return "下载中 \(pct)%\(speed)"
        case .verifying: return "校验文件中…"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .failed(let msg): return "失败：\(msg)"
        }
    }
}
