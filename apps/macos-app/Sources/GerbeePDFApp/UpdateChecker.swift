// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import SwiftUI
import CryptoKit
import AppKit
import PDFCoreKit

/// 检查更新（Issue #27 增强版 + 白名单镜像自动回退）：
/// - 优先连接 GitHub Releases API（10 秒超时）；超时或失败自动切换至国内镜像站；
/// - 下载安装包时优先从 GitHub 下载（10 秒无响应或下载失败自动切换镜像站）；
/// - 下载完成后校验 SHA-256（镜像源强制要求 SHA-256 校验通过）与 codesign 签名；
/// - 挂载 DMG 并后台脚本原子替换当前运行中的 `.app`、自动重启（无需手动拖拽覆盖）；
/// - 若运行在开发目录或只读卷无法自动替换，则平滑回退为「在访达中显示」。
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    nonisolated static let primaryTimeoutSeconds: TimeInterval = 10
    nonisolated static let mirrorTimeoutSeconds: TimeInterval = 10

    enum ReleaseSource: String, Equatable, Sendable {
        case github
        case mirror

        var displayName: String {
            switch self {
            case .github: return "GitHub"
            case .mirror: return "国内镜像站"
            }
        }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String, latest: String)
        case available(UpdateInfo)
        case downloading(UpdateInfo, progress: Double, note: String)
        case installing(UpdateInfo, message: String)
        case downloaded(UpdateInfo, fileURL: URL, note: String)
        case failed(message: String, manualURL: URL)
    }

    struct UpdateInfo: Equatable, Sendable {
        var version: String
        var tagName: String
        var name: String
        var notes: String
        var htmlURL: URL
        var publishedAt: Date?
        var assets: [Asset]
        var source: ReleaseSource

        struct Asset: Equatable, Sendable {
            var name: String
            var downloadURL: URL
            var size: Int64
            var fallbackURL: URL?

            init(name: String, downloadURL: URL, size: Int64, fallbackURL: URL? = nil) {
                self.name = name
                self.downloadURL = downloadURL
                self.size = size
                self.fallbackURL = fallbackURL
            }
        }

        init(
            version: String,
            tagName: String? = nil,
            name: String,
            notes: String,
            htmlURL: URL,
            publishedAt: Date?,
            assets: [Asset],
            source: ReleaseSource = .github
        ) {
            self.version = version
            self.tagName = tagName ?? "v\(version)"
            self.name = name
            self.notes = notes
            self.htmlURL = htmlURL
            self.publishedAt = publishedAt
            self.assets = assets
            self.source = source
        }
    }

    @Published var state: State = .idle
    /// 发现新版本后自动弹出更新说明弹窗（由用户决定是否下载）
    @Published var showUpdateSheet = false
    /// 启动时自动静默检查更新（默认开启）
    @Published var autoCheckOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoCheckOnLaunch, forKey: Self.autoCheckOnLaunchKey) }
    }
    /// 勾选「以后自动下载并安装更新」后，后台检测到新版自动拉包校验并更新
    @Published var autoDownloadAndInstall: Bool {
        didSet { UserDefaults.standard.set(autoDownloadAndInstall, forKey: Self.autoDownloadAndInstallKey) }
    }

    private static let skippedVersionKey = "GerbeePDF.update.skippedVersion"
    private static let autoCheckOnLaunchKey = "GerbeePDF.update.autoCheckOnLaunch"
    private static let autoDownloadAndInstallKey = "GerbeePDF.update.autoDownloadAndInstall"
    private static let automaticCheckIntervalSeconds: UInt64 = 12 * 3600

    private var downloadWorkTask: Task<Void, Never>?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var autoCheckTask: Task<Void, Never>?
    private var hasStartedAutomaticChecks = false

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.autoCheckOnLaunchKey) == nil {
            self.autoCheckOnLaunch = true
        } else {
            self.autoCheckOnLaunch = defaults.bool(forKey: Self.autoCheckOnLaunchKey)
        }
        self.autoDownloadAndInstall = defaults.bool(forKey: Self.autoDownloadAndInstallKey)
    }

    /// 当前有可用或进行中的更新时返回对应信息，用于顶栏绿色更新圆标与悬停日志浮层。
    var availableUpdate: UpdateInfo? {
        switch state {
        case .available(let info),
             .downloading(let info, _, _),
             .installing(let info, _),
             .downloaded(let info, _, _):
            return info
        default:
            return nil
        }
    }

    /// 下载进度（用于顶栏绿色圆标外圈进度环）。
    var activeDownloadProgress: Double? {
        if case .downloading(_, let progress, _) = state { return progress }
        return nil
    }

    /// 供主窗口首次出现时启动一次后台自动检查（启动 2.5 秒后首检，之后每 12 小时静默巡检）。
    func startAutomaticChecksIfNeeded() {
        guard !hasStartedAutomaticChecks else { return }
        // 单元测试进程中不发起真实网络自动检测
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        hasStartedAutomaticChecks = true
        autoCheckTask?.cancel()
        autoCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if self.autoCheckOnLaunch {
                    self.check(userInitiated: false)
                }
                try? await Task.sleep(nanoseconds: Self.automaticCheckIntervalSeconds * 1_000_000_000)
            }
        }
    }

    /// 弹出更新窗口并绑定到当前活跃窗口，避免多窗口重复弹出。
    func presentUpdateSheet() {
        AppEnvironment.shared.modalWindowID = WorkspaceCoordinator.shared.keyWindowModel.id
        showUpdateSheet = true
    }

    /// 点击「稍后」：关闭弹窗但保留 `state = .available`，让顶栏左上角绿色更新圆标继续常驻提醒。
    func deferUpdate() {
        showUpdateSheet = false
    }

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
        let draft: Bool?
        let prerelease: Bool?
        let assets: [AssetDTO]?
    }

    enum FetchReleaseOutcome: Equatable, Sendable {
        case found(UpdateInfo)
        case noCompatibleRelease
    }

    /// 跳过此版本（仅对后台自动检查生效；用户手动点「检查更新」仍会弹出）。
    func skipVersion(_ version: String) {
        UserDefaults.standard.set(Self.normalize(version), forKey: Self.skippedVersionKey)
        showUpdateSheet = false
        state = .idle
    }

    /// 检查更新（入口）。
    func check(userInitiated: Bool = true) {
        switch state {
        case .checking, .downloading, .installing:
            return
        default:
            break
        }
        state = .checking
        Task { await fetchLatest(userInitiated: userInitiated) }
    }

    /// 校验版本号字符串：仅允许安全字符，严禁路径遍历（`..`、`/`、`\`）。
    nonisolated static func isValidVersionString(_ version: String) -> Bool {
        guard !version.isEmpty, version.count <= 64 else { return false }
        if version.contains("..") || version.contains("/") || version.contains("\\") {
            return false
        }
        let pattern = #"^[0-9A-Za-z][0-9A-Za-z._-]*$"#
        return version.range(of: pattern, options: .regularExpression) != nil
    }

    /// 校验 Release 展示页 URL：仅允许 `https://github.com/...` 或官方镜像站同域同端口地址。
    nonisolated static func isAllowedReleaseHTMLURL(
        _ url: URL,
        mirrorBaseURL: URL = GerbeePDFInfo.mirrorBaseURL
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https", host == "github.com" {
            return true
        }
        if (scheme == "http" || scheme == "https"),
           let mirrorHost = mirrorBaseURL.host?.lowercased(),
           host == mirrorHost,
           url.port == mirrorBaseURL.port {
            return true
        }
        return false
    }

    /// 校验资产下载 URL：GitHub 源仅允许 HTTPS 的 github.com / *.githubusercontent.com；
    /// 镜像源仅允许与 mirrorBaseURL 同主机且同端口的 http/https 地址。
    nonisolated static func isAllowedDownloadURL(
        _ url: URL,
        for source: ReleaseSource,
        mirrorBaseURL: URL = GerbeePDFInfo.mirrorBaseURL
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        switch source {
        case .github:
            guard scheme == "https" else { return false }
            return host == "github.com"
                || host == "githubusercontent.com"
                || host.hasSuffix(".githubusercontent.com")
        case .mirror:
            guard scheme == "http" || scheme == "https" else { return false }
            guard let mirrorHost = mirrorBaseURL.host?.lowercased() else { return false }
            return host == mirrorHost && url.port == mirrorBaseURL.port
        }
    }

    /// 从 `codesign -dvv` 输出提取真实 TeamIdentifier（排除 `"not set"`）。
    nonisolated static func extractTeamIdentifier(fromCodesignOutput output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("TeamIdentifier=") else { continue }
            let val = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
            if !val.isEmpty && val.lowercased() != "not set" {
                return val
            }
            return nil
        }
        return nil
    }

    /// 读取指定 `.app` 的 TeamIdentifier（ad-hoc 签名返回 nil）。
    nonisolated static func readTeamIdentifier(of appURL: URL) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dvv", appURL.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let combined = (String(data: errData, encoding: .utf8) ?? "") + "\n" + (String(data: outData, encoding: .utf8) ?? "")
            return extractTeamIdentifier(fromCodesignOutput: combined)
        } catch {
            return nil
        }
    }

    /// 构造国内镜像站的指定 Release 资产 URL。
    nonisolated static func mirrorAssetURL(
        tag: String,
        assetName: String,
        owner: String = GerbeePDFInfo.githubOwner,
        repo: String = GerbeePDFInfo.githubRepo,
        mirrorBase: URL = GerbeePDFInfo.mirrorBaseURL
    ) -> URL? {
        let base = mirrorBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedAsset = assetName.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "\(base)/\(owner)/\(repo)/releases/\(encodedTag)/\(encodedAsset)")
    }

    /// 使用硬超时会话加载请求（默认用于 GitHub 10 秒超时与镜像站 10 秒超时）。
    nonisolated private static func performDataRequest(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    /// 从单个 Release DTO 构造并校验 `UpdateInfo`；自动跳过 Draft 与 Prerelease。
    nonisolated private static func buildUpdateInfo(
        from dto: ReleaseDTO,
        source: ReleaseSource,
        mirrorBaseURL: URL
    ) throws -> UpdateInfo? {
        if dto.draft == true || dto.prerelease == true {
            return nil
        }
        let latest = normalize(dto.tag_name)
        guard isValidVersionString(latest) else {
            throw NSError(
                domain: "GerbeePDFUpdate",
                code: 1003,
                userInfo: [NSLocalizedDescriptionKey: "\(source.displayName) 返回了不合法的版本号：\(dto.tag_name)"]
            )
        }
        let assets: [UpdateInfo.Asset] = (dto.assets ?? []).compactMap { a in
            guard let primaryAssetURL = URL(string: a.browser_download_url),
                  isAllowedDownloadURL(primaryAssetURL, for: source, mirrorBaseURL: mirrorBaseURL) else {
                return nil
            }
            let fallback: URL?
            if source == .github {
                let candidate = mirrorAssetURL(tag: dto.tag_name, assetName: a.name, mirrorBase: mirrorBaseURL)
                fallback = (candidate == primaryAssetURL) ? nil : candidate
            } else {
                fallback = nil
            }
            return UpdateInfo.Asset(name: a.name, downloadURL: primaryAssetURL, size: a.size, fallbackURL: fallback)
        }
        let fallbackHTMLURL = source == .mirror ? GerbeePDFInfo.mirrorPageURL : GerbeePDFInfo.releasesURL
        let validatedHTMLURL: URL
        if let parsedHTML = URL(string: dto.html_url),
           isAllowedReleaseHTMLURL(parsedHTML, mirrorBaseURL: mirrorBaseURL) {
            validatedHTMLURL = parsedHTML
        } else {
            validatedHTMLURL = fallbackHTMLURL
        }
        return UpdateInfo(
            version: latest,
            tagName: dto.tag_name,
            name: dto.name ?? "v\(latest)",
            notes: dto.body ?? "",
            htmlURL: validatedHTMLURL,
            publishedAt: ISO8601DateFormatter().date(from: dto.published_at ?? ""),
            assets: assets,
            source: source
        )
    }

    /// 在候选稳定版列表中选出「含本平台可用 macOS DMG」且版本号最高的那一个 Release。
    nonisolated static func selectLatestCompatibleRelease(from releases: [UpdateInfo]) -> UpdateInfo? {
        let eligible = releases.filter { preferredAsset(from: $0) != nil }
        return eligible.max { lhs, rhs in
            let cmp = compareVersions(lhs.version, rhs.version)
            if cmp != 0 { return cmp < 0 }
            let ld = lhs.publishedAt ?? .distantPast
            let rd = rhs.publishedAt ?? .distantPast
            return ld < rd
        }
    }

    /// 解析 GitHub / 镜像返回的 Release JSON（兼容 `[ReleaseDTO]` 列表与单个 `ReleaseDTO` 对象），
    /// 跳过 Draft / Prerelease 与缺少 macOS `.dmg` 的版本；单对象遇非法版本号时报错。
    nonisolated private static func decodePlatformReleaseOutcome(
        data: Data,
        source: ReleaseSource,
        mirrorBaseURL: URL
    ) throws -> FetchReleaseOutcome {
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([ReleaseDTO].self, from: data) {
            var parsed: [UpdateInfo] = []
            var invalidError: Error?
            for dto in list {
                do {
                    if let info = try buildUpdateInfo(from: dto, source: source, mirrorBaseURL: mirrorBaseURL) {
                        parsed.append(info)
                    }
                } catch {
                    invalidError = invalidError ?? error
                }
            }
            if let best = selectLatestCompatibleRelease(from: parsed) {
                return .found(best)
            }
            if parsed.isEmpty, let invalidError {
                throw invalidError
            }
            return .noCompatibleRelease
        }

        let single = try decoder.decode(ReleaseDTO.self, from: data)
        guard let info = try buildUpdateInfo(from: single, source: source, mirrorBaseURL: mirrorBaseURL) else {
            return .noCompatibleRelease
        }
        guard preferredAsset(from: info) != nil else {
            return .noCompatibleRelease
        }
        return .found(info)
    }

    /// 拉取含 macOS 安装包的最新稳定 Release：
    /// 优先 GitHub 列表接口（10 秒超时），失败切国内镜像 `latest-macos.json`（缺失再回退旧版 `latest.json` 并同样过滤平台资产）。
    nonisolated static func fetchLatestReleaseOutcome(
        primaryURL: URL = GerbeePDFInfo.releasesListAPIURL,
        mirrorURL: URL = GerbeePDFInfo.mirrorMacOSReleasesAPIURL,
        legacyMirrorURL: URL? = GerbeePDFInfo.mirrorReleasesAPIURL,
        mirrorBaseURL: URL = GerbeePDFInfo.mirrorBaseURL,
        primaryTimeout: TimeInterval = primaryTimeoutSeconds,
        mirrorTimeout: TimeInterval = mirrorTimeoutSeconds,
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async throws -> FetchReleaseOutcome {
        func requestOutcome(from url: URL, source: ReleaseSource, timeout: TimeInterval) async throws -> FetchReleaseOutcome {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("GerbeePDF/\(GerbeePDFInfo.version)", forHTTPHeaderField: "User-Agent")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = timeout

            let (data, response): (Data, URLResponse)
            if let dataLoader {
                (data, response) = try await dataLoader(request)
            } else {
                (data, response) = try await performDataRequest(request, timeout: timeout)
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw NSError(
                    domain: "GerbeePDFUpdate",
                    code: code,
                    userInfo: [NSLocalizedDescriptionKey: "\(source.displayName) 返回状态码 HTTP \(code)"]
                )
            }
            return try decodePlatformReleaseOutcome(data: data, source: source, mirrorBaseURL: mirrorBaseURL)
        }

        let primaryError: Error
        do {
            return try await requestOutcome(from: primaryURL, source: .github, timeout: primaryTimeout)
        } catch {
            primaryError = error
        }

        var mirrorErrors: [String] = []
        var mirrorURLs: [URL] = [mirrorURL]
        if let legacyMirrorURL, legacyMirrorURL != mirrorURL {
            mirrorURLs.append(legacyMirrorURL)
        }
        for url in mirrorURLs {
            do {
                return try await requestOutcome(from: url, source: .mirror, timeout: mirrorTimeout)
            } catch {
                mirrorErrors.append(error.localizedDescription)
            }
        }

        throw NSError(
            domain: "GerbeePDFUpdate",
            code: -1,
            userInfo: [
                NSLocalizedDescriptionKey: "GitHub 连接失败（\(primaryError.localizedDescription)），备用国内镜像站也无法访问（\(mirrorErrors.joined(separator: "；"))）"
            ]
        )
    }

    /// 兼容旧调用点：返回命中的 macOS 稳定版；若全部候选均不含 macOS `.dmg` 则抛出错误。
    nonisolated static func fetchLatestRelease(
        primaryURL: URL = GerbeePDFInfo.releasesListAPIURL,
        mirrorURL: URL = GerbeePDFInfo.mirrorMacOSReleasesAPIURL,
        legacyMirrorURL: URL? = GerbeePDFInfo.mirrorReleasesAPIURL,
        mirrorBaseURL: URL = GerbeePDFInfo.mirrorBaseURL,
        primaryTimeout: TimeInterval = primaryTimeoutSeconds,
        mirrorTimeout: TimeInterval = mirrorTimeoutSeconds,
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async throws -> UpdateInfo {
        let outcome = try await fetchLatestReleaseOutcome(
            primaryURL: primaryURL,
            mirrorURL: mirrorURL,
            legacyMirrorURL: legacyMirrorURL,
            mirrorBaseURL: mirrorBaseURL,
            primaryTimeout: primaryTimeout,
            mirrorTimeout: mirrorTimeout,
            dataLoader: dataLoader
        )
        switch outcome {
        case .found(let info):
            return info
        case .noCompatibleRelease:
            throw NSError(
                domain: "GerbeePDFUpdate",
                code: 1005,
                userInfo: [NSLocalizedDescriptionKey: "暂未找到包含 macOS 安装包的稳定版本"]
            )
        }
    }

    private func fetchLatest(userInitiated: Bool) async {
        do {
            let outcome = try await Self.fetchLatestReleaseOutcome()
            switch outcome {
            case .found(let info):
                applyFetchedRelease(info, currentVersion: GerbeePDFInfo.version, userInitiated: userInitiated)
            case .noCompatibleRelease:
                state = .upToDate(current: GerbeePDFInfo.version, latest: GerbeePDFInfo.version)
                if userInitiated { presentUpdateSheet() }
            }
        } catch {
            if userInitiated {
                state = .failed(message: error.localizedDescription, manualURL: GerbeePDFInfo.mirrorPageURL)
                presentUpdateSheet()
            } else {
                // 后台静默检查遇离线/网络错误不打扰用户，也不残留报错状态
                state = .idle
            }
        }
    }

    /// 根据拉取到的最新版本信息决定状态迁移、自动弹窗或自动下载（抽离为可单测方法）。
    func applyFetchedRelease(
        _ info: UpdateInfo,
        currentVersion: String = GerbeePDFInfo.version,
        userInitiated: Bool,
        skippedVersionOverride: String? = nil,
        allowAutoStartDownload: Bool = true
    ) {
        let current = Self.normalize(currentVersion)
        // 更新提示前再次核对存在本平台可用 DMG，防止无包版本误报提醒。
        guard Self.preferredAsset(from: info) != nil else {
            state = .upToDate(current: currentVersion, latest: currentVersion)
            if userInitiated { presentUpdateSheet() }
            return
        }
        if Self.compareVersions(info.version, current) > 0 {
            let skipped = skippedVersionOverride ?? UserDefaults.standard.string(forKey: Self.skippedVersionKey)
            if !userInitiated && skipped == info.version {
                state = .idle
                showUpdateSheet = false
                return
            }
            state = .available(info)
            if !userInitiated && autoDownloadAndInstall && allowAutoStartDownload {
                presentUpdateSheet()
                download(info)
            } else {
                presentUpdateSheet()
            }
        } else {
            state = .upToDate(current: currentVersion, latest: info.version)
            if userInitiated { presentUpdateSheet() }
        }
    }

    /// 格式化发布日期为中文日期（如「2026年12月31日」）。
    nonisolated static func formattedReleaseDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return "\(y)年\(m)月\(d)日"
    }

    /// 从 Release Markdown 文本中提取面向中文用户的精简更新摘要（供悬停更新日志浮层与弹窗展示）。
    nonisolated static func parseChangelogSummary(_ rawNotes: String) -> (heading: String, items: [String]) {
        let normalized = rawNotes.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return ("更新内容", ["性能优化与问题修复"]) }

        // 若为双语日志，优先截取「### 中文」到「### English」之间的中文段
        var section = normalized
        if let zhRange = normalized.range(of: "### 中文") {
            let afterZh = normalized[zhRange.lowerBound...]
            if let enRange = afterZh.range(of: "\n### English") {
                section = String(afterZh[..<enRange.lowerBound])
            } else {
                section = String(afterZh)
            }
        }

        var heading = "更新内容"
        var items: [String] = []
        for rawLine in section.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("## ") { continue }
            if trimmed.hasPrefix("### ") {
                let title = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
                if title.hasPrefix("中文") {
                    if let dot = title.range(of: "·") {
                        let sub = title[dot.upperBound...].replacingOccurrences(of: "）", with: "").trimmingCharacters(in: .whitespaces)
                        if !sub.isEmpty { heading = sub }
                    }
                } else if !title.isEmpty {
                    heading = title
                }
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                var body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                // 清理常见 Markdown 粗体与行内反引号标记
                body = body.replacingOccurrences(of: "**", with: "")
                body = body.replacingOccurrences(of: "`", with: "")
                if !body.isEmpty {
                    items.append(body)
                }
            }
        }

        if items.isEmpty {
            let plainLines = section
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "") }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            items = Array(plainLines.prefix(6))
        }
        return (heading, items.isEmpty ? ["性能优化与问题修复"] : items)
    }

    nonisolated static func normalize(_ v: String) -> String {
        v.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
    }

    nonisolated static func compareVersions(_ a: String, _ b: String) -> Int {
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

    /// 生成下载候选列表：GitHub 源优先 GitHub、失败切镜像；镜像源直接走镜像。
    nonisolated static func downloadCandidateList(for asset: UpdateInfo.Asset, releaseSource: ReleaseSource) -> [(url: URL, source: ReleaseSource)] {
        if releaseSource == .mirror {
            return [(asset.downloadURL, .mirror)]
        }
        var list: [(url: URL, source: ReleaseSource)] = [(asset.downloadURL, .github)]
        if let fallback = asset.fallbackURL, fallback != asset.downloadURL {
            list.append((fallback, .mirror))
        }
        return list
    }

    /// 按候选顺序执行下载，首个源失败时自动切换至下一个备用源（如国内镜像站）。
    nonisolated static func downloadWithFallback(
        candidates: [(url: URL, source: ReleaseSource)],
        downloader: @Sendable (URL, ReleaseSource) async throws -> URL,
        onFallback: (@Sendable (ReleaseSource, Error) -> Void)? = nil
    ) async throws -> (fileURL: URL, source: ReleaseSource) {
        guard !candidates.isEmpty else {
            throw NSError(domain: "GerbeePDFUpdate", code: -1, userInfo: [NSLocalizedDescriptionKey: "没有可用的下载地址"])
        }
        var lastError: Error?
        for (idx, candidate) in candidates.enumerated() {
            do {
                let fileURL = try await downloader(candidate.url, candidate.source)
                return (fileURL, candidate.source)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                lastError = error
                if idx + 1 < candidates.count {
                    onFallback?(candidates[idx + 1].source, error)
                }
            }
        }
        throw lastError ?? NSError(domain: "GerbeePDFUpdate", code: -1, userInfo: [NSLocalizedDescriptionKey: "所有下载源均失败"])
    }

    /// 拉取期望的 SHA-256（支持 GitHub → 国内镜像站回退）。
    nonisolated static func resolveExpectedSHA256(
        for asset: UpdateInfo.Asset,
        in info: UpdateInfo,
        downloadedFrom: ReleaseSource,
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async -> String? {
        guard let sumsAsset = info.assets.first(where: { $0.name.lowercased() == "sha256sums.txt" }) else {
            return nil
        }
        var urls: [(URL, TimeInterval)] = []
        if info.source == .github {
            // 优先从 GitHub 获取官方校验文件（即使安装包来自镜像站，也优先拿 GitHub 校验值以增强可信度），失败则切镜像站
            urls.append((sumsAsset.downloadURL, downloadedFrom == .mirror ? 5 : primaryTimeoutSeconds))
            if let fb = sumsAsset.fallbackURL, fb != sumsAsset.downloadURL {
                urls.append((fb, mirrorTimeoutSeconds))
            }
        } else {
            urls.append((sumsAsset.downloadURL, mirrorTimeoutSeconds))
        }

        for (url, timeout) in urls {
            var req = URLRequest(url: url)
            req.setValue("GerbeePDF/\(GerbeePDFInfo.version)", forHTTPHeaderField: "User-Agent")
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = timeout
            do {
                let (data, resp): (Data, URLResponse)
                if let dataLoader {
                    (data, resp) = try await dataLoader(req)
                } else {
                    (data, resp) = try await performDataRequest(req, timeout: timeout)
                }
                if let http = resp as? HTTPURLResponse, http.statusCode == 200,
                   let text = String(data: data, encoding: .utf8),
                   let expected = parseExpectedSHA256(from: text, assetName: asset.name) {
                    return expected
                }
            } catch {
                continue
            }
        }
        return nil
    }

    /// 校验已下载文件的 SHA-256；镜像源强制要求校验值存在且匹配。
    nonisolated static func verifyDownloadedFileSHA256(
        fileURL: URL,
        asset: UpdateInfo.Asset,
        info: UpdateInfo,
        downloadedFrom: ReleaseSource,
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async throws {
        let expected = await resolveExpectedSHA256(
            for: asset,
            in: info,
            downloadedFrom: downloadedFrom,
            dataLoader: dataLoader
        )
        if let expected {
            let actual = try await Task.detached(priority: .utility) {
                try Self.fileSHA256(fileURL)
            }.value
            if actual != expected {
                try? FileManager.default.removeItem(at: fileURL)
                throw NSError(
                    domain: "GerbeePDFUpdate",
                    code: 1001,
                    userInfo: [NSLocalizedDescriptionKey: "安装包 SHA-256 校验不匹配（文件可能损坏或被篡改），已取消安装。"]
                )
            }
        } else if downloadedFrom == .mirror {
            try? FileManager.default.removeItem(at: fileURL)
            throw NSError(
                domain: "GerbeePDFUpdate",
                code: 1002,
                userInfo: [NSLocalizedDescriptionKey: "无法获取镜像站安装包的 SHA-256 校验值，为保证安全已取消自动安装。"]
            )
        }
    }

    /// 当前平台可用的 DMG 资产（优先 Universal；绝不回退到 Windows .exe 或 SHA256SUMS.txt）。
    nonisolated static func preferredAsset(from info: UpdateInfo) -> UpdateInfo.Asset? {
        if let universal = info.assets.first(where: { $0.name.lowercased().contains("universal") && $0.name.lowercased().hasSuffix(".dmg") }) {
            return universal
        }
        return info.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
    }

    /// 从 SHA256SUMS.txt 文本中提取指定资产名的期望 SHA-256。
    nonisolated static func parseExpectedSHA256(from sumsText: String, assetName: String) -> String? {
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

    private func downloadSingleURL(_ url: URL, source: ReleaseSource, info: UpdateInfo) async throws -> URL {
        guard Self.isAllowedDownloadURL(url, for: source) else {
            throw NSError(
                domain: "GerbeePDFUpdate",
                code: 1004,
                userInfo: [NSLocalizedDescriptionKey: "下载地址未通过安全域名校验：\(url.absoluteString)"]
            )
        }
        let timeout: TimeInterval = (source == .github) ? Self.primaryTimeoutSeconds : 30
        let delegate = DownloadDelegate()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let cancelBox = DownloadCancelBox(session: session)
        self.activeSession = session

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ContinuationGate()
                delegate.onProgress = { [weak self] p in
                    Task { @MainActor in
                        if case .downloading(let i, _, let note) = self?.state {
                            self?.state = .downloading(i, progress: p, note: note)
                        }
                    }
                }
                delegate.onFinish = { [weak self] result in
                    guard gate.tryFinish() else {
                        if case .success(let tmp) = result { try? FileManager.default.removeItem(at: tmp) }
                        return
                    }
                    Task { @MainActor in
                        if self?.activeSession === session {
                            self?.activeSession = nil
                            self?.activeDownloadTask = nil
                        }
                    }
                    session.finishTasksAndInvalidate()
                    switch result {
                    case .success(let tmpURL):
                        continuation.resume(returning: tmpURL)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
                var req = URLRequest(url: url)
                req.setValue("GerbeePDF/\(GerbeePDFInfo.version)", forHTTPHeaderField: "User-Agent")
                req.timeoutInterval = timeout
                let task = session.downloadTask(with: req)
                self.activeDownloadTask = task
                cancelBox.attach(task)
                task.resume()
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    /// 下载并自动覆盖安装更新包（GitHub 优先 + 10 秒超时/失败切国内镜像 + SHA-256 + 签名校验 + 原子替换重启）。
    func download(_ info: UpdateInfo) {
        guard Self.isValidVersionString(info.version) else {
            state = .failed(message: "更新版本号格式不合法，已中止下载", manualURL: GerbeePDFInfo.mirrorPageURL)
            return
        }
        guard let asset = Self.preferredAsset(from: info) else {
            state = .failed(message: "当前版本暂未提供 macOS 安装包", manualURL: info.htmlURL)
            return
        }
        cancelDownload()
        let initialNote = info.source == .mirror
            ? "正通过国内镜像站下载（下载并校验完成后将自动覆盖更新并重启）"
            : "正从 GitHub 下载（10 秒超时或失败将自动切换至国内镜像站）"
        state = .downloading(info, progress: 0, note: initialNote)
        // 关于页与设置页已内嵌 UpdateStatusSectionView，避免同窗口叠放兄弟 .sheet 造成 SwiftUI 弹窗冲突
        if !AppEnvironment.shared.showAbout && !AppEnvironment.shared.showSettings {
            showUpdateSheet = true
        }

        let candidates = Self.downloadCandidateList(for: asset, releaseSource: info.source)
        downloadWorkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (tmpURL, downloadedFrom) = try await Self.downloadWithFallback(
                    candidates: candidates,
                    downloader: { url, source in
                        try await self.downloadSingleURL(url, source: source, info: info)
                    },
                    onFallback: { nextSource, _ in
                        Task { @MainActor in
                            if case .downloading(let i, _, _) = self.state {
                                self.state = .downloading(
                                    i,
                                    progress: 0,
                                    note: "GitHub 下载超时或失败，已自动切换至\(nextSource.displayName)重新下载…"
                                )
                            }
                        }
                    }
                )
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: tmpURL)
                    return
                }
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
                await self.verifyAndInstall(info: info, asset: asset, dmgURL: dmgURL, downloadedFrom: downloadedFrom)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                self.state = .failed(message: "下载失败：\(error.localizedDescription)", manualURL: GerbeePDFInfo.mirrorPageURL)
            }
        }
    }

    private func verifyAndInstall(info: UpdateInfo, asset: UpdateInfo.Asset, dmgURL: URL, downloadedFrom: ReleaseSource) async {
        // 1) SHA-256 完整性校验（镜像源强制要求通过）
        state = .installing(info, message: "正在校验安装包完整性（SHA-256）…")
        do {
            try await Self.verifyDownloadedFileSHA256(
                fileURL: dmgURL,
                asset: asset,
                info: info,
                downloadedFrom: downloadedFrom
            )
        } catch {
            state = .failed(message: error.localizedDescription, manualURL: GerbeePDFInfo.mirrorPageURL)
            return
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
                // 校验签名 TeamIdentifier 连续性（正式 Developer ID 签名包必须保持相同团队标识；本地 ad-hoc 兼容放行）
                if let currentTeam = Self.readTeamIdentifier(of: appURL) {
                    let candidateTeam = Self.readTeamIdentifier(of: candidateApp)
                    guard candidateTeam == currentTeam else {
                        Self.detach(mountPoint)
                        throw NSError(domain: "GerbeeUpdate", code: 5, userInfo: [NSLocalizedDescriptionKey: "新应用签名团队标识与当前应用不一致，已中止更新。"])
                    }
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
            let appleEsc = inner
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScript = "do shell script \"\(appleEsc)\" with administrator privileges"
            replaceCmd = "/usr/bin/osascript -e \(esc(appleScript))"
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
        downloadWorkTask?.cancel()
        downloadWorkTask = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        state = .idle
    }

    /// 打开手动下载地址（仅放行受信任的 GitHub / 官方镜像站地址）。
    func openManualURL(_ url: URL) {
        guard Self.isAllowedReleaseHTMLURL(url) else { return }
        NSWorkspace.shared.open(url)
    }
}

private final class DownloadCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private let session: URLSession
    private weak var task: URLSessionDownloadTask?
    private var cancelled = false

    init(session: URLSession) {
        self.session = session
    }

    func attach(_ task: URLSessionDownloadTask) {
        lock.lock()
        self.task = task
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            task.cancel()
            session.invalidateAndCancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
        session.invalidateAndCancel()
    }
}

private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func tryFinish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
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
            onFinish?(.failure(error))
        }
    }
}
