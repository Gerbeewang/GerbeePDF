// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import SwiftUI
import CryptoKit
import AppKit
import PDFCoreKit

/// 检查更新（Issue #27 增强版）：
/// - 检查后先弹出更新内容窗口，由用户决定是否下载；
/// - 下载完成后自动校验 SHA-256（若 Release 含 SHA256SUMS.txt）与 codesign 签名；
/// - 挂载 DMG 并后台脚本原子替换当前运行中的 `.app`、自动重启（无需手动拖拽覆盖）；
/// - 若运行在开发目录或只读卷无法自动替换，则平滑回退为「在访达中显示」。
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String, latest: String)
        case available(UpdateInfo)
        case downloading(UpdateInfo, progress: Double)
        case installing(UpdateInfo, message: String)
        case downloaded(UpdateInfo, fileURL: URL, note: String)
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
    /// 发现新版本后自动弹出更新说明弹窗（由用户决定是否下载）
    @Published var showUpdateSheet = false

    private static let skippedVersionKey = "GerbeePDF.update.skippedVersion"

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

    /// 跳过此版本（仅对后台自动检查生效；用户手动点「检查更新」仍会弹出）。
    func skipVersion(_ version: String) {
        UserDefaults.standard.set(normalize(version), forKey: Self.skippedVersionKey)
        showUpdateSheet = false
        state = .idle
    }

    /// 检查更新（入口）。
    func check(userInitiated: Bool = true) {
        guard state != .checking else { return }
        state = .checking
        Task { await fetchLatest(userInitiated: userInitiated) }
    }

    private func fetchLatest(userInitiated: Bool) async {
        var request = URLRequest(url: GerbeePDFInfo.releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("GerbeePDF/\(GerbeePDFInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                state = .failed(message: "GitHub Releases API 返回状态码 \(code)", manualURL: GerbeePDFInfo.releasesURL)
                if userInitiated { showUpdateSheet = true }
                return
            }
            let dto = try JSONDecoder().decode(ReleaseDTO.self, from: data)
            let latest = normalize(dto.tag_name)
            let current = normalize(GerbeePDFInfo.version)
            if compareVersions(latest, current) > 0 {
                let skipped = UserDefaults.standard.string(forKey: Self.skippedVersionKey)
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
                if userInitiated || skipped != latest {
                    showUpdateSheet = true
                }
            } else {
                state = .upToDate(current: GerbeePDFInfo.version, latest: latest)
                if userInitiated { showUpdateSheet = true }
            }
        } catch {
            state = .failed(message: error.localizedDescription, manualURL: GerbeePDFInfo.releasesURL)
            if userInitiated { showUpdateSheet = true }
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

    /// 从 SHA256SUMS.txt 文本中提取指定资产名的期望 SHA-256。
    static func parseExpectedSHA256(from sumsText: String, assetName: String) -> String? {
        for rawLine in sumsText.split(whereSeparator: \.isNewline) {
            let parts = rawLine.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*./"))
            if hash.count == 64 && (file == assetName || file.hasSuffix("/" + assetName)) {
                return hash
            }
        }
        return nil
    }

    /// 计算文件 SHA-256（十六进制小写）。
    nonisolated static func fileSHA256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 下载并自动覆盖安装更新包（带进度 + SHA-256 校验 + 签名校验 + 原子替换重启）。
    func download(_ info: UpdateInfo) {
        guard let asset = Self.preferredAsset(from: info) else {
            state = .failed(message: "该 Release 没有可下载的安装包", manualURL: info.htmlURL)
            return
        }
        downloadTask?.cancel()
        session?.invalidateAndCancel()
        state = .downloading(info, progress: 0)
        // 关于页与设置页已内嵌 UpdateStatusSectionView，避免同窗口叠放兄弟 .sheet 造成 SwiftUI 弹窗冲突
        if !AppEnvironment.shared.showAbout && !AppEnvironment.shared.showSettings {
            showUpdateSheet = true
        }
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
                guard case .downloading = self.state else {
                    if case .success(let tmp) = result { try? FileManager.default.removeItem(at: tmp) }
                    return
                }
                switch result {
                case .success(let tmpURL):
                    let dest = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                        .appendingPathComponent("GerbeePDF-\(info.version).dmg") ?? tmpURL
                    try? FileManager.default.removeItem(at: dest)
                    let dmgURL: URL
                    do {
                        try FileManager.default.moveItem(at: tmpURL, to: dest)
                        dmgURL = dest
                    } catch {
                        dmgURL = tmpURL
                    }
                    await self.verifyAndInstall(info: info, asset: asset, dmgURL: dmgURL)
                case .failure(let error):
                    if (error as? URLError)?.code == .cancelled { return }
                    self.state = .failed(message: "下载失败：\(error.localizedDescription)", manualURL: info.htmlURL)
                }
            }
        }
        downloadDelegate.assetName = asset.name
        downloadTask = session.downloadTask(with: asset.downloadURL)
        downloadTask?.resume()
    }

    private func verifyAndInstall(info: UpdateInfo, asset: UpdateInfo.Asset, dmgURL: URL) async {
        // 1) 若存在 SHA256SUMS.txt 则先做完整性校验
        state = .installing(info, message: "正在校验安装包完整性…")
        if let sumsAsset = info.assets.first(where: { $0.name.lowercased() == "sha256sums.txt" }) {
            do {
                let (data, resp) = try await URLSession.shared.data(from: sumsAsset.downloadURL)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200,
                   let text = String(data: data, encoding: .utf8),
                   let expected = Self.parseExpectedSHA256(from: text, assetName: asset.name) {
                    let actual = try await Task.detached(priority: .utility) {
                        try Self.fileSHA256(dmgURL)
                    }.value
                    if actual != expected {
                        try? FileManager.default.removeItem(at: dmgURL)
                        state = .failed(message: "安装包 SHA-256 校验不匹配（文件可能损坏或被篡改），已取消安装。", manualURL: info.htmlURL)
                        return
                    }
                }
            } catch {
                // SHA256SUMS 拉取失败时不强行阻塞，但继续做签名校验
            }
        }

        // 2) 判断当前是否适合自动覆盖安装（必须是 .app bundle 且非 AppTranslocation / 非只读路径）
        let appURL = Bundle.main.bundleURL.standardizedFileURL
        guard appURL.pathExtension == "app",
              !appURL.path.contains("/AppTranslocation/"),
              !appURL.path.contains("/.build/") else {
            state = .downloaded(info, fileURL: dmgURL, note: "当前运行于开发/临时路径，无法自动覆盖，请在访达中打开安装包手动替换。")
            return
        }

        // 3) 挂载 DMG 并校验新 App 的 bundle ID 与 codesign
        state = .installing(info, message: "正在挂载并验证新版本应用…")
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-update-mount-\(UUID().uuidString)", isDirectory: true)
        let installResult = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
            do {
                try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
                let attach = Process()
                attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                attach.arguments = ["attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountPoint.path, dmgURL.path]
                try attach.run()
                attach.waitUntilExit()
                guard attach.terminationStatus == 0 else {
                    throw NSError(domain: "GerbeeUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: "挂载 DMG 失败（hdiutil exit \(attach.terminationStatus)）"])
                }
                let candidateApp = mountPoint.appendingPathComponent("GerbeePDF.app")
                guard FileManager.default.fileExists(atPath: candidateApp.path) else {
                    Self.detach(mountPoint)
                    throw NSError(domain: "GerbeeUpdate", code: 2, userInfo: [NSLocalizedDescriptionKey: "安装包内未找到 GerbeePDF.app"])
                }
                // 验证 bundle ID
                let newBundle = Bundle(url: candidateApp)
                guard newBundle?.bundleIdentifier == GerbeePDFInfo.bundleIdentifier else {
                    Self.detach(mountPoint)
                    throw NSError(domain: "GerbeeUpdate", code: 3, userInfo: [NSLocalizedDescriptionKey: "新应用 Bundle ID 不匹配，已中止更新。"])
                }
                // 校验代码签名完整性
                let verify = Process()
                verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                verify.arguments = ["--verify", "--deep", "--strict", candidateApp.path]
                try verify.run()
                verify.waitUntilExit()
                guard verify.terminationStatus == 0 else {
                    Self.detach(mountPoint)
                    throw NSError(domain: "GerbeeUpdate", code: 4, userInfo: [NSLocalizedDescriptionKey: "新应用签名校验失败，已中止更新。"])
                }
                return .success(candidateApp)
            } catch {
                return .failure(error)
            }
        }.value

        switch installResult {
        case .failure(let error):
            state = .downloaded(info, fileURL: dmgURL, note: "自动安装预检失败：\(error.localizedDescription)。已保存到下载目录，请手动替换。")
        case .success(let sourceApp):
            // 4) 先在退出前确认未保存修改（避免取消退出后后台脚本仍超时覆盖运行中的 .app）
            guard WorkspaceCoordinator.shared.confirmAllBeforeTerminate() else {
                Self.detach(mountPoint)
                state = .downloaded(info, fileURL: dmgURL, note: "已取消自动重启更新（存在未保存的修改）。请先保存或关闭文档后再重新安装。")
                return
            }
            WorkspaceCoordinator.shared.markTerminateConfirmed()

            // 5) 拉起独立更新脚本：等待当前进程完全退出 → 原子替换 .app → 卸载 DMG → 启动新版本
            state = .installing(info, message: "即将重启并自动完成覆盖更新…")
            do {
                try Self.launchMacUpdater(sourceApp: sourceApp, targetApp: appURL, mountPoint: mountPoint, dmgURL: dmgURL)
                // AppKit 坑：当窗口仍挂载任意 sheet（如 UpdatePromptSheet / AboutView / SettingsView）时，
                // 调用 NSApp.terminate(nil) 会静默返回、永不触发 applicationShouldTerminate，导致应用卡死！
                // 必须在 terminate 前关闭全部更新/关于/设置弹窗并递归 endSheet，等待全部 attachedSheet 清空。
                await Self.dismissAllSheetsBeforeTerminate()
                NSApp.terminate(nil)
            } catch {
                _ = WorkspaceCoordinator.shared.consumeTerminateConfirmed()
                Self.detach(mountPoint)
                state = .downloaded(info, fileURL: dmgURL, note: "无法启动自动覆盖脚本：\(error.localizedDescription)。已保存到下载目录，请手动替换。")
            }
        }
    }

    private static func endAttachedSheets(on window: NSWindow) {
        for sheet in window.sheets.reversed() {
            endAttachedSheets(on: sheet)
            window.endSheet(sheet)
        }
        if let attached = window.attachedSheet {
            endAttachedSheets(on: attached)
            window.endSheet(attached)
        }
    }

    private static func dismissAllSheetsBeforeTerminate() async {
        UpdateChecker.shared.showUpdateSheet = false
        AppEnvironment.shared.showAbout = false
        AppEnvironment.shared.showSettings = false
        // 给 SwiftUI 一个 RunLoop 周期收起绑定弹窗，再兜底结束仍挂载的 AppKit sheet
        try? await Task.sleep(nanoseconds: 100_000_000)
        for window in NSApp.windows {
            endAttachedSheets(on: window)
        }
        for _ in 0..<24 {
            let hasSheet = NSApp.windows.contains { $0.attachedSheet != nil || !$0.sheets.isEmpty }
            if !hasSheet { break }
            for window in NSApp.windows {
                endAttachedSheets(on: window)
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    private nonisolated static func detach(_ mountPoint: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["detach", "-quiet", "-force", mountPoint.path]
        try? p.run()
        p.waitUntilExit()
        try? FileManager.default.removeItem(at: mountPoint)
    }

    /// 生成独立更新脚本（供单测校验语法与超时保护行为）。
    nonisolated static func buildMacUpdaterScript(
        pid: Int32,
        sourceApp: URL,
        targetApp: URL,
        mountPoint: URL,
        dmgURL: URL,
        needAdmin: Bool,
        maxWaitTicks: Int = 240
    ) -> String {
        let esc = { (s: String) -> String in
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let backupPath = targetApp.path + ".gerbee-backup-\(pid)"
        let replaceCmd: String
        if needAdmin {
            let inner = "rm -rf \(esc(backupPath)) && mv \(esc(targetApp.path)) \(esc(backupPath)) && /usr/bin/ditto \(esc(sourceApp.path)) \(esc(targetApp.path)) && rm -rf \(esc(backupPath)) || (rm -rf \(esc(targetApp.path)) && mv \(esc(backupPath)) \(esc(targetApp.path)) && exit 1)"
            let appleEsc = inner.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            replaceCmd = "/usr/bin/osascript -e \"do shell script \\\"\(appleEsc)\\\" with administrator privileges\""
        } else {
            replaceCmd = """
            rm -rf \(esc(backupPath))
            if mv \(esc(targetApp.path)) \(esc(backupPath)); then
                if /usr/bin/ditto \(esc(sourceApp.path)) \(esc(targetApp.path)); then
                    rm -rf \(esc(backupPath))
                else
                    rm -rf \(esc(targetApp.path))
                    mv \(esc(backupPath)) \(esc(targetApp.path))
                    exit 1
                fi
            else
                exit 1
            fi
            """
        }
        let ticks = max(1, maxWaitTicks)
        return """
        #!/bin/sh
        PID=\(pid)
        EXITED=0
        for i in $(seq 1 \(ticks)); do
            if ! kill -0 "$PID" 2>/dev/null; then
                EXITED=1
                break
            fi
            sleep 0.25
        done
        if [ "$EXITED" -ne 1 ]; then
            /usr/bin/hdiutil detach -quiet -force \(esc(mountPoint.path)) >/dev/null 2>&1 || true
            rmdir \(esc(mountPoint.path)) >/dev/null 2>&1 || true
            rm -f "$0" >/dev/null 2>&1 || true
            exit 1
        fi
        \(replaceCmd)
        STATUS=$?
        /usr/bin/hdiutil detach -quiet -force \(esc(mountPoint.path)) >/dev/null 2>&1 || true
        rmdir \(esc(mountPoint.path)) >/dev/null 2>&1 || true
        if [ "$STATUS" -eq 0 ]; then
            rm -f \(esc(dmgURL.path)) >/dev/null 2>&1 || true
            /usr/bin/open -n \(esc(targetApp.path))
        fi
        rm -f "$0" >/dev/null 2>&1 || true
        """
    }

    private nonisolated static func launchMacUpdater(sourceApp: URL, targetApp: URL, mountPoint: URL, dmgURL: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-updater-\(UUID().uuidString).sh")
        let parentDir = targetApp.deletingLastPathComponent().path
        let needAdmin = !FileManager.default.isWritableFile(atPath: parentDir)
        let script = buildMacUpdaterScript(
            pid: pid,
            sourceApp: sourceApp,
            targetApp: targetApp,
            mountPoint: mountPoint,
            dmgURL: dmgURL,
            needAdmin: needAdmin
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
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
    var assetName: String = ""

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            onFinish?(.failure(NSError(domain: "GerbeePDFUpdate", code: http.statusCode,
                                       userInfo: [NSLocalizedDescriptionKey: "下载返回异常状态码 HTTP \(http.statusCode)"])))
            return
        }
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
