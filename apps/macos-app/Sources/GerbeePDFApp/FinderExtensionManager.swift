// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import AppKit
import FinderSync
import PDFCoreKit

/// Finder 扩展状态检测与系统设置引导。
enum FinderExtensionManager {
    static let extensionBundleID = GerbeePDFInfo.finderExtensionBundleIdentifier

    /// 是否已在系统设置中勾选启用。
    static func isExtensionEnabled() -> Bool {
        FIFinderSyncController.isExtensionEnabled
    }

    /// 扩展是否已被系统发现（已安装并被 pkd 记录）。
    static func isExtensionInstalled() -> Bool {
        if isExtensionEnabled() { return true }
        // 通过 pluginkit 查询（对未签名/调试包也有效）
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-m", "-i", extensionBundleID]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try? p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.contains(extensionBundleID)
    }

    /// 打开“系统设置 → 隐私与安全性 → 扩展 → 已添加的扩展”（macOS 14+ 的深层链接）。
    @MainActor
    static func openExtensionSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Extensions.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
        ]
        for c in candidates {
            if let url = URL(string: c), NSWorkspace.shared.open(url) { return }
        }
    }

    /// 打开“系统设置 → 通用 → 登录项与扩展”。
    @MainActor
    static func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 让系统重新注册 Finder 扩展（用于“右键菜单未刷新”的兜底），并可选重启 Finder。
    @MainActor
    static func reregisterExtension(restartFinder: Bool = false) -> String {
        var messages: [String] = []
        // 1) 通过插件路径调用 pluginkit -a（若主 App 已打包）
        if let plugIns = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "appex" {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
                p.arguments = ["-a", item.path]
                try? p.run()
                p.waitUntilExit()
                messages.append("pluginkit -a \(item.lastPathComponent): exit \(p.terminationStatus)")
            }
        }
        // 2) 启用本扩展标识
        let p2 = Process()
        p2.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p2.arguments = ["-e", "use", "-i", extensionBundleID]
        try? p2.run()
        p2.waitUntilExit()
        messages.append("pluginkit -e use: exit \(p2.terminationStatus)")
        // 3) 可选重启 Finder
        if restartFinder {
            let p3 = Process()
            p3.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            p3.arguments = ["Finder"]
            try? p3.run()
            p3.waitUntilExit()
            messages.append("已请求重启 Finder")
        }
        return messages.joined(separator: "\n")
    }

    /// 安装 Quick Action（快速操作）兜底：运行打包内置脚本，在 ~/Library/Services 创建
    /// “GerbeePDF：快速合并为 PDF”与“GerbeePDF：压缩 PDF”两个工作流。
    @MainActor
    static func installQuickAction() -> String {
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("scripts/create-quick-action.sh"),
              FileManager.default.fileExists(atPath: script.path) else {
            return "未找到内置快速操作脚本（请使用打包后的 App，或运行 packaging/macos/create-quick-action.sh）"
        }
        let cli = Bundle.main.executableURL?
            .deletingLastPathComponent().appendingPathComponent("gerbeepdf-cli").path ?? "/Applications/GerbeePDF.app/Contents/MacOS/gerbeepdf-cli"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path, cli]
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return p.terminationStatus == 0 ? "快速操作已安装到 ~/Library/Services（在 Finder 右键 → 快速操作中使用）\n\(out)" : "安装失败：\(out)"
        } catch {
            return "安装失败：\(error.localizedDescription)"
        }
    }

    /// 兜底方案说明（未启用扩展时使用 Quick Action / 服务）。
    static let fallbackInstructions: [(title: String, detail: String)] = [
        ("快速操作（Quick Action）", "在 Finder 选中 PDF/图片 → 右键 → 快速操作 → 新建“运行 Shell 脚本”快速操作，调用 GerbeePDF 的命令行工具 gerbeepdf-cli merge ... 即可实现快速合并。"),
        ("服务菜单（Services）", "打开“自动操作”App → 新建“快速操作” → 工作流程接收“访达中的文件或文件夹” → 运行 Shell 脚本调用 /Applications/GerbeePDF.app/Contents/MacOS/gerbeepdf-cli。"),
        ("拖拽到 Dock / 主窗口", "直接把选中的 PDF/图片拖到 GerbeePDF 主窗口或 Dock 图标即可打开/合并（主窗口支持多文件拖入合并）。"),
        ("再次尝试启用扩展", "打开系统设置 → 通用 → 登录项与扩展 → 文件扩展 → 勾选 GerbeePDF，若未出现在列表，点击“重新注册扩展”后重启 Finder。"),
    ]
}

// 占位：避免未使用导入警告（PlugInKit 保留给未来深度查询）
private let _pluginKitAvailable = true
