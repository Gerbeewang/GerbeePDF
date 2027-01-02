// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFCoreKit
@testable import GerbeePDFApp

final class UpdateCheckerTests: XCTestCase {

    func testUpdaterScriptPassesSyntaxCheckWithSpacesAndQuotes() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gerbee-upd-syntax-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        for needAdmin in [false, true] {
            let script = UpdateChecker.buildMacUpdaterScript(
                pid: 99999,
                sourceApp: URL(fileURLWithPath: "/tmp/Gerbee 'Update' Mount/GerbeePDF.app"),
                targetApp: URL(fileURLWithPath: "/Applications/GerbeePDF Test.app"),
                mountPoint: URL(fileURLWithPath: "/tmp/Gerbee 'Update' Mount"),
                dmgURL: URL(fileURLWithPath: "/tmp/Gerbee 'Update'.dmg"),
                needAdmin: needAdmin,
                maxWaitTicks: 2
            )
            let scriptURL = dir.appendingPathComponent("updater-\(needAdmin).sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-n", scriptURL.path]
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "needAdmin=\(needAdmin) 生成的更新脚本必须通过 sh -n 语法校验")
        }
    }

    func testUpdaterScriptAbortsWithoutOverwritingWhenPidStillAlive() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gerbee-upd-live-\(UUID().uuidString)")
        let srcApp = dir.appendingPathComponent("Source.app")
        let dstApp = dir.appendingPathComponent("Target.app")
        let mountDir = dir.appendingPathComponent("mount")
        let dmgFile = dir.appendingPathComponent("update.dmg")
        let scriptURL = dir.appendingPathComponent("updater.sh")
        try fm.createDirectory(at: srcApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
        try "NEW".write(to: srcApp.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        try "OLD".write(to: dstApp.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        try "DMG".write(to: dmgFile, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: dir) }

        // 使用当前测试进程 PID（脚本执行期间一定存活），验证脚本在等待超时后中止且绝不覆盖运行中 .app
        let myPid = ProcessInfo.processInfo.processIdentifier
        let script = UpdateChecker.buildMacUpdaterScript(
            pid: myPid,
            sourceApp: srcApp,
            targetApp: dstApp,
            mountPoint: mountDir,
            dmgURL: dmgFile,
            needAdmin: false,
            maxWaitTicks: 2
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()

        XCTAssertEqual(proc.terminationStatus, 1, "旧进程未退出时更新脚本应中止并返回非 0")
        let current = try String(contentsOf: dstApp.appendingPathComponent("version.txt"), encoding: .utf8)
        XCTAssertEqual(current, "OLD", "旧进程仍在运行时绝不允许覆盖目标 .app")
        XCTAssertTrue(fm.fileExists(atPath: dmgFile.path), "中止更新时应保留已下载的 DMG")
        XCTAssertFalse(fm.fileExists(atPath: scriptURL.path), "脚本退出时应自清理临时文件")
    }

    func testFetchLatestReleasePrefersGithubAndPopulatesMirrorFallback() async throws {
        let primaryURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest")!
        let mirrorURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json")!
        let payload = """
        {
          "tag_name": "v1.5.0",
          "name": "v1.5.0",
          "body": "notes",
          "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.5.0",
          "assets": [
            {
              "name": "GerbeePDF-macOS-Universal.dmg",
              "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.5.0/GerbeePDF-macOS-Universal.dmg",
              "size": 12345
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.5.0/SHA256SUMS.txt",
              "size": 194
            }
          ]
        }
        """.data(using: .utf8)!

        let info = try await UpdateChecker.fetchLatestRelease(
            primaryURL: primaryURL,
            mirrorURL: mirrorURL,
            dataLoader: { req in
                XCTAssertEqual(req.url, primaryURL)
                XCTAssertEqual(req.timeoutInterval, UpdateChecker.primaryTimeoutSeconds)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (payload, resp)
            }
        )

        XCTAssertEqual(info.source, .github)
        XCTAssertEqual(info.version, "1.5.0")
        XCTAssertEqual(info.tagName, "v1.5.0")
        let dmg = try XCTUnwrap(info.assets.first(where: { $0.name == "GerbeePDF-macOS-Universal.dmg" }))
        XCTAssertEqual(
            dmg.fallbackURL?.absoluteString,
            "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/GerbeePDF-macOS-Universal.dmg"
        )
        let candidates = UpdateChecker.downloadCandidateList(for: dmg, releaseSource: info.source)
        XCTAssertEqual(candidates.map(\.source), [.github, .mirror])
    }

    func testFetchLatestReleaseFallsBackToMirrorOnGithubTimeout() async throws {
        let primaryURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest")!
        let mirrorURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json")!
        let mirrorPayload = """
        {
          "tag_name": "v1.5.0",
          "name": "v1.5.0",
          "body": "mirror notes",
          "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.5.0",
          "assets": [
            {
              "name": "GerbeePDF-macOS-Universal.dmg",
              "browser_download_url": "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/GerbeePDF-macOS-Universal.dmg",
              "size": 12345
            }
          ]
        }
        """.data(using: .utf8)!

        let requestedURLs = LockedBox<[URL]>([])
        let info = try await UpdateChecker.fetchLatestRelease(
            primaryURL: primaryURL,
            mirrorURL: mirrorURL,
            dataLoader: { req in
                let url = req.url!
                requestedURLs.withValue { $0.append(url) }
                if url == primaryURL {
                    throw URLError(.timedOut)
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (mirrorPayload, resp)
            }
        )

        XCTAssertEqual(requestedURLs.snapshot(), [primaryURL, mirrorURL])
        XCTAssertEqual(info.source, .mirror)
        XCTAssertEqual(info.version, "1.5.0")
        let dmg = try XCTUnwrap(info.assets.first)
        XCTAssertEqual(
            dmg.downloadURL.absoluteString,
            "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/GerbeePDF-macOS-Universal.dmg"
        )
        // 检查阶段已走镜像站，下载候选不再重复等待 GitHub 超时
        let candidates = UpdateChecker.downloadCandidateList(for: dmg, releaseSource: info.source)
        XCTAssertEqual(candidates.map(\.source), [.mirror])
    }

    func testDownloadWithFallbackSwitchesToMirrorWhenGithubDownloadFails() async throws {
        let ghURL = URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.5.0/GerbeePDF-macOS-Universal.dmg")!
        let mirrorURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/GerbeePDF-macOS-Universal.dmg")!
        let expectedLocal = URL(fileURLWithPath: "/tmp/mock-mirror.dmg")

        let attempts = LockedBox<[UpdateChecker.ReleaseSource]>([])
        let fallbackSources = LockedBox<[UpdateChecker.ReleaseSource]>([])

        let result = try await UpdateChecker.downloadWithFallback(
            candidates: [(ghURL, .github), (mirrorURL, .mirror)],
            downloader: { url, source in
                attempts.withValue { $0.append(source) }
                if source == .github {
                    throw URLError(.timedOut)
                }
                XCTAssertEqual(url, mirrorURL)
                return expectedLocal
            },
            onFallback: { nextSource, _ in
                fallbackSources.withValue { $0.append(nextSource) }
            }
        )

        XCTAssertEqual(attempts.snapshot(), [.github, .mirror])
        XCTAssertEqual(fallbackSources.snapshot(), [.mirror])
        XCTAssertEqual(result.source, .mirror)
        XCTAssertEqual(result.fileURL, expectedLocal)
    }

    func testVerifyDownloadedFileSHA256MatchesAndEnforcesIntegrityForMirror() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gerbee-sha-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let goodFile = dir.appendingPathComponent("GerbeePDF-macOS-Universal.dmg")
        try Data("hello-gerbee-dmg".utf8).write(to: goodFile)
        let goodHash = try UpdateChecker.fileSHA256(goodFile)

        let dmgAsset = UpdateChecker.UpdateInfo.Asset(
            name: "GerbeePDF-macOS-Universal.dmg",
            downloadURL: URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/GerbeePDF-macOS-Universal.dmg")!,
            size: 16
        )
        let sumsAsset = UpdateChecker.UpdateInfo.Asset(
            name: "SHA256SUMS.txt",
            downloadURL: URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.5.0/SHA256SUMS.txt")!,
            size: 100
        )
        let info = UpdateChecker.UpdateInfo(
            version: "1.5.0",
            tagName: "v1.5.0",
            name: "v1.5.0",
            notes: "",
            htmlURL: URL(string: "http://www.gerbee.top:18888/mirror/")!,
            publishedAt: nil,
            assets: [dmgAsset, sumsAsset],
            source: .mirror
        )

        // 1) 正确的 SHA-256 校验通过
        let sumsData = "\(goodHash)  GerbeePDF-macOS-Universal.dmg\n".data(using: .utf8)!
        try await UpdateChecker.verifyDownloadedFileSHA256(
            fileURL: goodFile,
            asset: dmgAsset,
            info: info,
            downloadedFrom: .mirror,
            dataLoader: { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (sumsData, resp)
            }
        )
        XCTAssertTrue(fm.fileExists(atPath: goodFile.path))

        // 2) 篡改哈希必须拦截并删除安装包
        let badSumsData = "\(String(repeating: "0", count: 64))  GerbeePDF-macOS-Universal.dmg\n".data(using: .utf8)!
        do {
            try await UpdateChecker.verifyDownloadedFileSHA256(
                fileURL: goodFile,
                asset: dmgAsset,
                info: info,
                downloadedFrom: .mirror,
                dataLoader: { req in
                    let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (badSumsData, resp)
                }
            )
            XCTFail("SHA-256 不匹配必须抛出错误")
        } catch {
            XCTAssertFalse(fm.fileExists(atPath: goodFile.path), "校验失败后必须删除疑似损坏的安装包")
        }

        // 3) 镜像源缺少 SHA256SUMS.txt 时必须拒绝安装
        let missingSumsFile = dir.appendingPathComponent("missing-sums.dmg")
        try Data("payload".utf8).write(to: missingSumsFile)
        do {
            try await UpdateChecker.verifyDownloadedFileSHA256(
                fileURL: missingSumsFile,
                asset: dmgAsset,
                info: info,
                downloadedFrom: .mirror,
                dataLoader: { _ in throw URLError(.cannotFindHost) }
            )
            XCTFail("镜像源无法获取 SHA256SUMS 时必须拒绝自动安装")
        } catch {
            XCTAssertFalse(fm.fileExists(atPath: missingSumsFile.path))
        }
    }

    // MARK: - 安全校验回归测试

    func testFetchLatestReleaseRejectsUntrustedURLsAndPathTraversalVersion() async throws {
        let primaryURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest")!
        let mirrorURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json")!

        // 1) 拒绝路径遍历版本号（../evil）
        let evilVersionPayload = """
        {
          "tag_name": "../../evil",
          "name": "evil",
          "body": "",
          "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases",
          "assets": []
        }
        """.data(using: .utf8)!
        do {
            _ = try await UpdateChecker.fetchLatestRelease(
                primaryURL: primaryURL,
                mirrorURL: mirrorURL,
                dataLoader: { req in
                    let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (evilVersionPayload, resp)
                }
            )
            XCTFail("包含路径遍历的版本号必须被拒绝")
        } catch {
            // expected
        }

        XCTAssertFalse(UpdateChecker.isValidVersionString("../evil"))
        XCTAssertFalse(UpdateChecker.isValidVersionString("1.0/../../pwn"))
        XCTAssertTrue(UpdateChecker.isValidVersionString("1.5.1-beta.1"))

        // 2) 过滤掉 file:// / smb:// / 非受信任域名的 html_url 和 browser_download_url
        let untrustedPayload = """
        {
          "tag_name": "v1.6.0",
          "name": "v1.6.0",
          "body": "ok",
          "html_url": "file:///System/Applications/Calculator.app",
          "assets": [
            {
              "name": "GerbeePDF-macOS-Universal.dmg",
              "browser_download_url": "https://evil.example.com/GerbeePDF-macOS-Universal.dmg",
              "size": 100
            },
            {
              "name": "GerbeePDF-macOS-Universal-2.dmg",
              "browser_download_url": "file:///tmp/evil.dmg",
              "size": 100
            },
            {
              "name": "GerbeePDF-Valid.dmg",
              "browser_download_url": "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.6.0/GerbeePDF-Valid.dmg",
              "size": 200
            }
          ]
        }
        """.data(using: .utf8)!

        let info = try await UpdateChecker.fetchLatestRelease(
            primaryURL: primaryURL,
            mirrorURL: mirrorURL,
            dataLoader: { req in
                if req.url == primaryURL { throw URLError(.timedOut) }
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (untrustedPayload, resp)
            }
        )
        XCTAssertEqual(info.source, .mirror)
        XCTAssertEqual(info.htmlURL, GerbeePDFInfo.mirrorPageURL, "不合法的 html_url 必须回退到受信任官方页")
        XCTAssertEqual(info.assets.map(\.name), ["GerbeePDF-Valid.dmg"], "非受信任下载域名与 file:// 必须被过滤")

        XCTAssertFalse(UpdateChecker.isAllowedReleaseHTMLURL(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(UpdateChecker.isAllowedReleaseHTMLURL(URL(string: "smb://10.0.0.1/share")!))
        XCTAssertFalse(UpdateChecker.isAllowedReleaseHTMLURL(URL(string: "https://evil.com/release")!))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseHTMLURL(URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases")!))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseHTMLURL(URL(string: "http://www.gerbee.top:18888/mirror/")!))

        XCTAssertFalse(UpdateChecker.isAllowedDownloadURL(URL(string: "http://github.com/a/b.dmg")!, for: .github))
        XCTAssertTrue(UpdateChecker.isAllowedDownloadURL(URL(string: "https://release-assets.githubusercontent.com/a/b.dmg")!, for: .github))
        XCTAssertFalse(UpdateChecker.isAllowedDownloadURL(URL(string: "http://www.gerbee.top:9999/mirror/a.dmg")!, for: .mirror))
        XCTAssertTrue(UpdateChecker.isAllowedDownloadURL(URL(string: "http://www.gerbee.top:18888/mirror/a.dmg")!, for: .mirror))
    }

    @MainActor
    func testPreferredAssetReturnsNilWhenNoDmgExists() {
        let info = UpdateChecker.UpdateInfo(
            version: "1.6.0",
            name: "v1.6.0",
            notes: "",
            htmlURL: GerbeePDFInfo.releasesURL,
            publishedAt: nil,
            assets: [
                .init(
                    name: "GerbeePDF-Windows-x64-Setup.exe",
                    downloadURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.6.0/GerbeePDF-Windows-x64-Setup.exe")!,
                    size: 1000
                ),
                .init(
                    name: "SHA256SUMS.txt",
                    downloadURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.6.0/SHA256SUMS.txt")!,
                    size: 200
                )
            ],
            source: .github
        )
        XCTAssertNil(UpdateChecker.preferredAsset(from: info), "缺少 .dmg 时绝不能回退选择 .exe 或 SHA256SUMS.txt")
    }

    func testUpdaterScriptAdminQuotesShellMetacharactersSafely() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gerbee-upd-meta-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let trickySource = URL(fileURLWithPath: "/tmp/mnt $HOME `id` \"q\" 's'/GerbeePDF.app")
        let trickyTarget = URL(fileURLWithPath: "/Applications/Gerbee $(echo pwn) `uname` \"App\".app")
        let script = UpdateChecker.buildMacUpdaterScript(
            pid: 99998,
            sourceApp: trickySource,
            targetApp: trickyTarget,
            mountPoint: URL(fileURLWithPath: "/tmp/mnt $HOME `id` \"q\" 's'"),
            dmgURL: URL(fileURLWithPath: "/tmp/pkg $(id).dmg"),
            needAdmin: true,
            maxWaitTicks: 2
        )

        // osascript -e 后必须以单引号包裹 AppleScript，避免 /bin/sh 展开 $() 与反引号
        XCTAssertTrue(script.contains("/usr/bin/osascript -e 'do shell script \""), "needAdmin=true 必须用单引号传给 osascript -e")
        XCTAssertFalse(script.contains("/usr/bin/osascript -e \"do shell script"), "禁止用双引号包裹 osascript 参数（会触发 shell 展开）")

        let scriptURL = dir.appendingPathComponent("updater-meta.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-n", scriptURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "包含 $() / 反引号 / 引号的 needAdmin 脚本必须通过 sh -n 语法校验")
    }

    func testExtractTeamIdentifierParsesRealTeamAndIgnoresAdHoc() {
        let devIDOutput = """
        Executable=/Applications/GerbeePDF.app/Contents/MacOS/GerbeePDF
        Identifier=com.gerbee.GerbeePDF
        TeamIdentifier=ABC123XYZ9
        """
        XCTAssertEqual(UpdateChecker.extractTeamIdentifier(fromCodesignOutput: devIDOutput), "ABC123XYZ9")

        let adHocOutput = """
        Executable=/Applications/GerbeePDF.app/Contents/MacOS/GerbeePDF
        Signature=adhoc
        TeamIdentifier=not set
        """
        XCTAssertNil(UpdateChecker.extractTeamIdentifier(fromCodesignOutput: adHocOutput))
    }

    func testChangelogSummaryAndChineseDateFormatting() {
        let notes = """
        ## v1.5.3 — 2026-12-31

        ### 中文（`[双端]` · 问题修复与字体优化）
        - **修复 Word 转 PDF 乱码**：注入 `FONTCONFIG_FILE` 与中文字体别名
        - **修复 PDF 导出 Word 失败**：补齐 `--infilter=writer_pdf_import`

        ### English (`[Dual-Platform]` · Bug Fixes)
        - Fixed Chinese tofu boxes when converting Word/Excel
        """
        let summary = UpdateChecker.parseChangelogSummary(notes)
        XCTAssertEqual(summary.heading, "问题修复与字体优化")
        XCTAssertEqual(summary.items.count, 2)
        XCTAssertTrue(summary.items[0].contains("修复 Word 转 PDF 乱码"))
        XCTAssertFalse(summary.items[0].contains("**"))
        XCTAssertFalse(summary.items[0].contains("`"))
        XCTAssertFalse(summary.items.joined().contains("Fixed Chinese"))

        let date = ISO8601DateFormatter().date(from: "2026-12-31T03:04:00Z")
        XCTAssertEqual(UpdateChecker.formattedReleaseDate(date), "2026年12月31日")
    }

    @MainActor
    func testAutoPopupDeferAndSkipVersionTransitions() {
        let updater = UpdateChecker.shared
        let prevState = updater.state
        let prevShow = updater.showUpdateSheet
        let prevAutoDl = updater.autoDownloadAndInstall
        let prevSkipped = UserDefaults.standard.string(forKey: "GerbeePDF.update.skippedVersion")
        defer {
            updater.state = prevState
            updater.showUpdateSheet = prevShow
            updater.autoDownloadAndInstall = prevAutoDl
            if let prevSkipped {
                UserDefaults.standard.set(prevSkipped, forKey: "GerbeePDF.update.skippedVersion")
            } else {
                UserDefaults.standard.removeObject(forKey: "GerbeePDF.update.skippedVersion")
            }
        }

        updater.autoDownloadAndInstall = false
        UserDefaults.standard.removeObject(forKey: "GerbeePDF.update.skippedVersion")
        let info = UpdateChecker.UpdateInfo(
            version: "9.9.9",
            name: "v9.9.9",
            notes: "### 中文（问题修复）\n- 修复远程问题",
            htmlURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v9.9.9")!,
            publishedAt: Date(),
            assets: [
                .init(
                    name: "GerbeePDF-macOS-Universal.dmg",
                    downloadURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.9/GerbeePDF-macOS-Universal.dmg")!,
                    size: 12345
                )
            ],
            source: .github
        )

        // 1) 老版本后台静默检查发现新版 -> 自动弹窗 + 顶栏绿色圆标常驻
        updater.applyFetchedRelease(info, currentVersion: "1.5.2", userInitiated: false, allowAutoStartDownload: false)
        XCTAssertEqual(updater.availableUpdate?.version, "9.9.9")
        XCTAssertTrue(updater.showUpdateSheet)

        // 2) 点击「稍后」-> 关闭弹窗，但顶栏绿色圆标仍保持可见
        updater.deferUpdate()
        XCTAssertFalse(updater.showUpdateSheet)
        XCTAssertEqual(updater.availableUpdate?.version, "9.9.9")

        // 3) 点击「跳过此版本」-> 关闭弹窗并隐藏绿标；后续后台静默检查不再打扰
        updater.skipVersion("9.9.9")
        XCTAssertFalse(updater.showUpdateSheet)
        XCTAssertNil(updater.availableUpdate)
        updater.applyFetchedRelease(info, currentVersion: "1.5.2", userInitiated: false, allowAutoStartDownload: false)
        XCTAssertFalse(updater.showUpdateSheet)
        XCTAssertNil(updater.availableUpdate)

        // 4) 用户手动点击「检查更新」仍会弹出
        updater.applyFetchedRelease(info, currentVersion: "1.5.2", userInitiated: true, allowAutoStartDownload: false)
        XCTAssertTrue(updater.showUpdateSheet)
        XCTAssertEqual(updater.availableUpdate?.version, "9.9.9")

        // 5) 缺少 macOS .dmg 的版本（如仅 Windows 发布）不得误弹窗
        let winOnlyInfo = UpdateChecker.UpdateInfo(
            version: "10.0.0",
            name: "v10.0.0",
            notes: "Windows only",
            htmlURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v10.0.0")!,
            publishedAt: Date(),
            assets: [
                .init(
                    name: "GerbeePDF-Windows-x64-Setup.exe",
                    downloadURL: URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases/download/v10.0.0/GerbeePDF-Windows-x64-Setup.exe")!,
                    size: 12345
                )
            ],
            source: .github
        )
        updater.showUpdateSheet = false
        updater.applyFetchedRelease(winOnlyInfo, currentVersion: "1.5.2", userInitiated: false, allowAutoStartDownload: false)
        XCTAssertFalse(updater.showUpdateSheet)
        XCTAssertNil(updater.availableUpdate)
    }

    func testFetchLatestReleaseSelectsOlderMacOSReleaseSkippingDraftPrereleaseAndWindowsOnly() async throws {
        let listURL = GerbeePDFInfo.releasesListAPIURL
        let mirrorMacURL = GerbeePDFInfo.mirrorMacOSReleasesAPIURL
        let payload = """
        [
          {
            "tag_name": "v2.2.0",
            "name": "v2.2.0",
            "body": "draft mac",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.2.0",
            "draft": true,
            "prerelease": false,
            "assets": [
              { "name": "GerbeePDF-macOS-Universal.dmg", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.2.0/GerbeePDF-macOS-Universal.dmg", "size": 1 }
            ]
          },
          {
            "tag_name": "v2.1.0-beta.1",
            "name": "v2.1.0-beta.1",
            "body": "pre mac",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.1.0-beta.1",
            "draft": false,
            "prerelease": true,
            "assets": [
              { "name": "GerbeePDF-macOS-Universal.dmg", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.1.0-beta.1/GerbeePDF-macOS-Universal.dmg", "size": 1 }
            ]
          },
          {
            "tag_name": "v2.0.1",
            "name": "v2.0.1",
            "body": "windows only patch",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.1",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "GerbeePDF-Windows-x64-Setup.exe", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.1/GerbeePDF-Windows-x64-Setup.exe", "size": 200 },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.1/SHA256SUMS.txt", "size": 90 }
            ]
          },
          {
            "tag_name": "v2.0.0",
            "name": "v2.0.0",
            "body": "macOS release notes",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.0",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "GerbeePDF-macOS-Universal.dmg", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.0/GerbeePDF-macOS-Universal.dmg", "size": 500 },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.0/SHA256SUMS.txt", "size": 95 }
            ]
          },
          {
            "tag_name": "v1.5.6",
            "name": "v1.5.6",
            "body": "old dual",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.5.6",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "GerbeePDF-macOS-Universal.dmg", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.5.6/GerbeePDF-macOS-Universal.dmg", "size": 400 }
            ]
          }
        ]
        """.data(using: .utf8)!

        let outcome = try await UpdateChecker.fetchLatestReleaseOutcome(
            primaryURL: listURL,
            mirrorURL: mirrorMacURL,
            dataLoader: { req in
                XCTAssertEqual(req.url, listURL)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (payload, resp)
            }
        )
        guard case .found(let selected) = outcome else {
            return XCTFail("必须跳过草稿、预发布和仅 Windows 版本，并命中 v2.0.0")
        }
        XCTAssertEqual(selected.version, "2.0.0")
        XCTAssertEqual(selected.tagName, "v2.0.0")
        XCTAssertEqual(selected.notes, "macOS release notes")
        XCTAssertEqual(selected.htmlURL.absoluteString, "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.0")
        XCTAssertEqual(UpdateChecker.preferredAsset(from: selected)?.downloadURL.absoluteString,
                       "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.0/GerbeePDF-macOS-Universal.dmg")
        XCTAssertEqual(selected.assets.first(where: { $0.name == "SHA256SUMS.txt" })?.downloadURL.absoluteString,
                       "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.0/SHA256SUMS.txt")
    }

    func testWindowsOnlyListDoesNotAlertMacOSAndMirrorFallsBackToLegacyLatest() async throws {
        let listURL = GerbeePDFInfo.releasesListAPIURL
        let mirrorMacURL = GerbeePDFInfo.mirrorMacOSReleasesAPIURL
        let legacyMirrorURL = GerbeePDFInfo.mirrorReleasesAPIURL

        let winOnlyList = """
        [
          {
            "tag_name": "v2.0.1",
            "name": "v2.0.1",
            "body": "win only",
            "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.1",
            "assets": [
              { "name": "GerbeePDF-Windows-x64-Setup.exe", "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.1/GerbeePDF-Windows-x64-Setup.exe", "size": 200 }
            ]
          }
        ]
        """.data(using: .utf8)!

        let noMac = try await UpdateChecker.fetchLatestReleaseOutcome(
            primaryURL: listURL,
            mirrorURL: mirrorMacURL,
            legacyMirrorURL: legacyMirrorURL,
            dataLoader: { req in
                XCTAssertEqual(req.url, listURL)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (winOnlyList, resp)
            }
        )
        XCTAssertEqual(noMac, .noCompatibleRelease)

        let legacyPayload = """
        {
          "tag_name": "v1.8.0",
          "name": "v1.8.0",
          "body": "mirror legacy mac",
          "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.8.0",
          "assets": [
            { "name": "GerbeePDF-macOS-Universal.dmg", "browser_download_url": "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.8.0/GerbeePDF-macOS-Universal.dmg", "size": 500 }
          ]
        }
        """.data(using: .utf8)!
        let seen = LockedBox<[URL]>([])
        let fallback = try await UpdateChecker.fetchLatestReleaseOutcome(
            primaryURL: listURL,
            mirrorURL: mirrorMacURL,
            legacyMirrorURL: legacyMirrorURL,
            dataLoader: { req in
                let url = req.url!
                seen.withValue { $0.append(url) }
                if url == listURL { throw URLError(.timedOut) }
                if url == mirrorMacURL {
                    return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
                }
                return (legacyPayload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        )
        XCTAssertEqual(seen.snapshot(), [listURL, mirrorMacURL, legacyMirrorURL])
        guard case .found(let selected) = fallback else {
            return XCTFail("latest-macos.json 返回 404 时应回退到旧版 latest.json 并校验 macOS 资产")
        }
        XCTAssertEqual(selected.source, .mirror)
        XCTAssertEqual(selected.version, "1.8.0")
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue(_ body: (inout Value) -> Void) {
        lock.withLock { body(&value) }
    }

    func snapshot() -> Value {
        lock.withLock { value }
    }
}
