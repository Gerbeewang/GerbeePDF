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
}
