// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import SwiftUI
import PDFCoreKit

/// 检查更新：请求 GitHub Releases API，对比版本号，展示更新日志与下载进度。
@MainActor
final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String, latest: String)
        case available(UpdateInfo)
        case downloading(UpdateInfo, progress: Double)
        case downloaded(UpdateInfo, fileURL: URL)
        case failed(message: String, manualURL: URL)
    }

    struct UpdateInfo: Equatable, Sendable {
        var version: String
        var name: String
        var notes: String
        var htmlURL: URL
        var publishedAt: Date?
        var assets: [Asset]

        struct Asset: Equatable, Sendable {
            var name: String
            var downloadURL: URL
            var size: Int64
        }
    }

    @Published var state: State = .idle

    private var downloadTask: URLSessionDownloadTask?
    private var session: URLSession?
    private let downloadDelegate = DownloadDelegate()

    private struct ReleaseDTO: Decodable {
        struct AssetDTO: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int64
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let assets: [AssetDTO]?
    }

    /// 检查更新（入口）。
    func check() {
        guard state != .checking else { return }
        state = .checking
        Task { await fetchLatest() }
    }

    private func fetchLatest() async {
        var request = URLRequest(url: GerbeePDFInfo.releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("GerbeePDF/\(GerbeePDFInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                state = .failed(message: "GitHub Releases API 返回状态码 \(code)", manualURL: GerbeePDFInfo.releasesURL)
                return
            }
            let dto = try JSONDecoder().decode(ReleaseDTO.self, from: data)
            let latest = normalize(dto.tag_name)
            let current = normalize(GerbeePDFInfo.version)
            if compareVersions(latest, current) > 0 {
                let info = UpdateInfo(
                    version: latest,
                    name: dto.name ?? "v\(latest)",
                    notes: dto.body ?? "",
                    htmlURL: URL(string: dto.html_url) ?? GerbeePDFInfo.releasesURL,
                    publishedAt: ISO8601DateFormatter().date(from: dto.published_at ?? ""),
                    assets: (dto.assets ?? []).compactMap { a in
                        guard let u = URL(string: a.browser_download_url) else { return nil }
                        return UpdateInfo.Asset(name: a.name, downloadURL: u, size: a.size)
                    }
                )
                state = .available(info)
            } else {
                state = .upToDate(current: GerbeePDFInfo.version, latest: latest)
            }
        } catch {
            state = .failed(message: error.localizedDescription, manualURL: GerbeePDFInfo.releasesURL)
        }
    }

    private func normalize(_ v: String) -> String {
        v.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
    }

    private func compareVersions(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    /// 当前平台可用的 DMG 资产（优先 Universal）。
    static func preferredAsset(from info: UpdateInfo) -> UpdateInfo.Asset? {
        if let universal = info.assets.first(where: { $0.name.lowercased().contains("universal") && $0.name.lowercased().hasSuffix(".dmg") }) {
            return universal
        }
        return info.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) ?? info.assets.first
    }

    /// 开始下载更新包（带进度）。
    func download(_ info: UpdateInfo) {
        guard let asset = Self.preferredAsset(from: info) else {
            state = .failed(message: "该 Release 没有可下载的安装包", manualURL: info.htmlURL)
            return
        }
        downloadTask?.cancel()
        session?.invalidateAndCancel()
        state = .downloading(info, progress: 0)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config, delegate: downloadDelegate, delegateQueue: nil)
        self.session = session
        downloadDelegate.onProgress = { [weak self] p in
            Task { @MainActor in
                if case .downloading(let i, _) = self?.state {
                    self?.state = .downloading(i, progress: p)
                }
            }
        }
        downloadDelegate.onFinish = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.session?.finishTasksAndInvalidate()
                self.session = nil
                self.downloadTask = nil
                // 若用户已取消下载，不覆写 .idle 状态并清理临时文件
                guard case .downloading = self.state else {
                    if case .success(let tmp) = result { try? FileManager.default.removeItem(at: tmp) }
                    return
                }
                switch result {
                case .success(let url):
                    // 移到下载目录
                    let dest = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                        .appendingPathComponent("GerbeePDF-\(info.version).dmg") ?? url
                    try? FileManager.default.removeItem(at: dest)
                    do {
                        try FileManager.default.moveItem(at: url, to: dest)
                        self.state = .downloaded(info, fileURL: dest)
                    } catch {
                        self.state = .downloaded(info, fileURL: url)
                    }
                case .failure(let error):
                    if (error as? URLError)?.code == .cancelled { return }
                    self.state = .failed(message: "下载失败：\(error.localizedDescription)", manualURL: info.htmlURL)
                }
            }
        }
        downloadTask = session.downloadTask(with: asset.downloadURL)
        downloadTask?.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        state = .idle
    }

    /// 打开手动下载地址。
    func openManualURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: ((Double) -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // 校验 HTTP 状态码：避免 404/500 错误页被当作有效 DMG 保存
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            onFinish?(.failure(NSError(domain: "GerbeePDFUpdate", code: http.statusCode,
                                       userInfo: [NSLocalizedDescriptionKey: "下载返回异常状态码 HTTP \(http.statusCode)"])))
            return
        }
        // 移到临时目录防止系统回收
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-download-\(UUID().uuidString).dmg")
        do {
            try FileManager.default.copyItem(at: location, to: tmp)
            onFinish?(.success(tmp))
        } catch {
            onFinish?(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code == .cancelled { return }
            onFinish?(.failure(error))
        }
    }
}
