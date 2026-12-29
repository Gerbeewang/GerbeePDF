// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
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
