// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import FinderSync
import AppKit
import PDFCoreKit
import UserNotifications

/// Finder Sync 扩展。
///
/// 设计说明（重要）：
/// - 扩展运行在系统沙盒中（pkd 强制要求 app-sandbox 权限），无法直接读取“选中文件”的内容。
/// - 因此扩展只负责：展示右键菜单、收集选中文件路径、把请求写入 App Group 共享容器，
///   并发送分布式通知唤起主 App；真正的文件处理由主 App（非沙盒）完成。
/// - 主 App 处理完成后会自行弹通知；扩展侧对“快速合并”等操作不直接读文件，避免权限问题。
@objc(GerbeePDFFinderSync)
final class GerbeePDFFinderSync: FIFinderSync {

    override init() {
        super.init()
        // 监听选中项变化，以便菜单可用状态更新（FIFinderSync 由系统回调）
    }

    // MARK: - 右键菜单

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let items = Self.menuItems(for: menuKind, selectedURLs: selectedFileURLs())
        guard !items.isEmpty else { return nil }
        let menu = NSMenu(title: "GerbeePDF")
        for item in items {
            let mi = NSMenuItem(title: item.title, action: #selector(handleAction(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = item.action
            mi.image = item.image
            menu.addItem(mi)
        }
        return menu
    }

    /// 允许的扩展名/类型过滤（PDF / JPG / PNG）。
    static let allowedExtensions: Set<String> = ["pdf", "jpg", "jpeg", "png"]

    static func isSupported(_ url: URL) -> Bool {
        allowedExtensions.contains(url.pathExtension.lowercased())
    }

    private func selectedFileURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        let urls = controller.selectedItemURLs() ?? []
        return urls.filter { Self.isSupported($0) }
    }

    struct MenuItemSpec {
        let title: String
        let action: GerbeeShared.Request.Action
        let image: NSImage?
    }

    static func menuItems(for menuKind: FIMenuKind, selectedURLs: [URL]) -> [MenuItemSpec] {
        let urls = selectedURLs.filter { Self.isSupported($0) }
        guard !urls.isEmpty else { return [] }

        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        let images = urls.filter { $0.pathExtension.lowercased() != "pdf" }
        var specs: [MenuItemSpec] = []

        // 用 GerbeePDF 打开：任意支持文件 ≥1
        specs.append(MenuItemSpec(title: "用 GerbeePDF 打开", action: .open, image: NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)))

        // 快速合并为 PDF：至少 2 个文件，或单个图片
        if urls.count >= 2 || (urls.count == 1 && images.count == 1) {
            specs.append(MenuItemSpec(title: "快速合并为 PDF", action: .quickMerge, image: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)))
        }

        // 压缩 PDF：仅当以 PDF 为主（至少一个 PDF）
        if !pdfs.isEmpty {
            specs.append(MenuItemSpec(title: "压缩 PDF", action: .compress, image: NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)))
        }

        // 导出为图片：至少一个 PDF
        if !pdfs.isEmpty {
            specs.append(MenuItemSpec(title: "导出为图片", action: .exportImages, image: NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)))
        }

        // 按内容批量重命名（PDF ≥ 1）
        if !pdfs.isEmpty {
            specs.append(MenuItemSpec(title: "按内容批量重命名…", action: .renameBatch, image: NSImage(systemSymbolName: "pencil.and.outline", accessibilityDescription: nil)))
        }
        return specs
    }

    // MARK: - 菜单动作

    @objc private func handleAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? GerbeeShared.Request.Action else { return }
        let urls = selectedFileURLs()
        guard !urls.isEmpty else { return }

        let sorted = Self.sortURLs(urls)
        let paths = sorted.map { $0.path }
        let request = GerbeeShared.Request(action: action, urls: paths)
        // 通道 1：URL Scheme（最可靠：唤起/启动主 App 并携带动作、文件路径与请求 ID，主 App 按 ID 去重）
        if let url = GerbeeShared.URLScheme.makeURL(action: action, paths: paths, id: request.id) {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
        }
        // 通道 2：App Group 共享容器（已签名的正式包可用）
        _ = GerbeeShared.writeRequest(request)
        // 通道 3：分布式通知（已运行的主 App 即时收到）
        DistributedNotificationCenter.default().postNotificationName(
            GerbeeShared.distributedNotification,
            object: request.id,
            userInfo: ["action": action.rawValue, "paths": paths],
            deliverImmediately: true
        )
        // 通知中心给用户即时反馈（沙盒扩展内可能被系统抑制，主 App 收到请求后会再提示一次）
        Self.postNotification(title: "GerbeePDF", body: Self.notificationBody(for: action, count: sorted.count))
    }

    static func notificationBody(for action: GerbeeShared.Request.Action, count: Int) -> String {
        switch action {
        case .open: return "正在用 GerbeePDF 打开 \(count) 个文件"
        case .quickMerge: return "正在合并 \(count) 个文件为 PDF…"
        case .compress: return "正在压缩 PDF…"
        case .exportImages: return "正在导出图片…"
        case .renameBatch: return "正在按内容批量重命名…"
        }
    }

    /// 自然排序（数字按数值排序，保证 file2 在 file10 前）。
    static func sortURLs(_ urls: [URL]) -> [URL] {
        urls.sorted { a, b in
            a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
    }

    static func isMainAppRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: GerbeePDFInfo.bundleIdentifier).isEmpty
    }

    static func mainAppURL() -> URL? {
        // 扩展位于 GerbeePDF.app/Contents/PlugIns/GerbeePDF-finder.appex
        // 向上 3 级到 GerbeePDF.app（appex -> PlugIns -> Contents -> GerbeePDF.app）
        var url = Bundle.main.bundleURL
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func postNotification(title: String, body: String) {
        // 使用 UserNotifications 需在沙盒扩展中申请授权，可能静默失败；改为尽力而为
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { _ in }
    }
}
