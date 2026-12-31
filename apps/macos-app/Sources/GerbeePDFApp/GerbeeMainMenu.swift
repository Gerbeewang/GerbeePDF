// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import AppKit
import Foundation
import PDFCoreKit

/// 纯 AppKit 原生中文主菜单（配合 AppKit 承载主窗口，不依赖 SwiftUI Window/Settings 场景）。
/// 所有功能项复用 ShortcutCenter 的 CommandID 命令入口与快捷键绑定表。
@MainActor
final class GerbeeMenuActionTarget: NSObject {
    static let shared = GerbeeMenuActionTarget()

    @objc func runCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let cmd = CommandID(rawValue: raw) else { return }
        // 标记代表按钮命令来源：工具栏或菜单调用均按当前 key window 的活动标签执行
        _ = ShortcutCenter.shared.perform(cmd)
    }

    @objc func toggleAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppAppearance(rawValue: raw) else { return }
        AppEnvironment.shared.appearance = mode
    }

    @objc func openCustomToolbar(_ sender: Any?) {
        ToolbarCustomizationPanelPresenter.shared.openNative(window: NSApp.keyWindow ?? NSApp.mainWindow)
    }

    @objc func restoreDefaultToolbar(_ sender: Any?) {
        ToolbarLayoutStore.shared.resetToDefault(notify: true)
    }

    @objc func toggleSidebarPanel(_ sender: Any?) {
        NotificationCenter.default.post(name: .gerbeeToggleSidebarPanel, object: nil)
    }

    @objc func enterFullScreen(_ sender: Any?) {
        NSApp.keyWindow?.toggleFullScreen(sender)
    }
}

extension Notification.Name {
    static let gerbeeToggleSidebarPanel = Notification.Name("com.gerbee.GerbeePDF.toggleSidebarPanel")
    static let gerbeeSidebarVisibilityChanged = Notification.Name("com.gerbee.GerbeePDF.sidebarVisibilityChanged")
}

@MainActor
enum GerbeeMainMenuBuilder {
    private static var dispatcherRetained: GerbeeMenuActionTarget?

    static func installMainMenu() {
        // 彻底移除 SwiftUI 自动创建的 Settings/Window 场景菜单，重建原生中文菜单栏
        dispatcherRetained = GerbeeMenuActionTarget.shared
        let menu = NSMenu(title: "MainMenu")
        let target = GerbeeMenuActionTarget.shared

        // 1. 应用菜单（Apple 菜单右侧第一个，标准 macOS App 菜单）
        let appItem = NSMenuItem(title: "GerbeePDF", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "GerbeePDF")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        appMenu.addItem(makeItem("关于 GerbeePDF", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), key: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(commandItem("设置…", .appSettings, target: target, key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(commandItem("检查更新…", .appCheckUpdate, target: target))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("隐藏 GerbeePDF", action: #selector(NSApplication.hide(_:)), key: "h"))
        let hideOthers = NSMenuItem(title: "隐藏其他应用", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(makeItem("全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), key: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("退出 GerbeePDF", action: #selector(NSApplication.terminate(_:)), key: "q"))

        // 2. 文件菜单
        let fileMenu = addSubmenu("文件", to: menu)
        fileMenu.addItem(commandItem("打开…", .fileOpen, target: target))
        fileMenu.addItem(commandItem("新建标签页", .fileOpen, target: target, key: "t"))
        fileMenu.addItem(makeItem("关闭标签页", action: #selector(WindowCloseActions.closeActiveTab(_:)), key: "w"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(commandItem("保存", .fileSave, target: target))
        fileMenu.addItem(commandItem("另存为…", .fileSaveAs, target: target))
        fileMenu.addItem(commandItem("打印…", .filePrint, target: target))
        fileMenu.addItem(commandItem("打印排版 / 另存为 PDF…", .filePrint, target: target, key: ""))
        fileMenu.addItem(commandItem("批量打印…", .fileBatchPrint, target: target))
        fileMenu.addItem(.separator())
        fileMenu.addItem(commandItem("合并…", .fileMerge, target: target))
        fileMenu.addItem(commandItem("拆分…", .fileSplit, target: target))
        fileMenu.addItem(commandItem("导入文档并转为 PDF…", .fileImportDocument, target: target))
        fileMenu.addItem(commandItem("批量工作流…", .appBatchWorkflow, target: target))
        fileMenu.addItem(commandItem("对比两个 PDF…", .appCompare, target: target))
        fileMenu.addItem(commandItem("修复 PDF…", .fileRepair, target: target))

        // 3. 编辑菜单（标准文本编辑 + 撤销/重做走命令中心）
        let editMenu = addSubmenu("编辑", to: menu)
        editMenu.addItem(commandItem("撤销", .editUndo, target: target))
        editMenu.addItem(commandItem("重做", .editRedo, target: target))
        editMenu.addItem(.separator())
        let cut = NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(cut)
        let copy = NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(copy)
        let paste = NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(paste)
        let selectAll = NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(selectAll)
        editMenu.addItem(.separator())
        editMenu.addItem(commandItem("编辑 PDF 文字", .editTextToggle, target: target))
        editMenu.addItem(commandItem("富媒体（视频 / 声音 / 3D / 按钮）", .richMediaToggle, target: target))
        editMenu.addItem(commandItem("批注…", .moreAnnotation, target: target))
        editMenu.addItem(commandItem("更多工具…", .appMoreTools, target: target))
        editMenu.addItem(commandItem("AI 助手…", .appAiAssistant, target: target))

        // 4. 显示菜单（含自定义工具栏…与外观）
        let viewMenu = addSubmenu("显示", to: menu)
        viewMenu.addItem(commandItem("放大", .viewZoomIn, target: target))
        viewMenu.addItem(commandItem("缩小", .viewZoomOut, target: target))
        viewMenu.addItem(commandItem("实际大小（100%）", .viewZoomActual, target: target))
        viewMenu.addItem(commandItem("适合窗口", .viewZoomFitPage, target: target))
        viewMenu.addItem(commandItem("适合宽度", .viewZoomFitWidth, target: target))
        viewMenu.addItem(.separator())
        viewMenu.addItem(commandItem("上一页", .pagePrev, target: target))
        viewMenu.addItem(commandItem("下一页", .pageNext, target: target))
        viewMenu.addItem(commandItem("组织页面", .pageOrganizerMode, target: target))
        viewMenu.addItem(commandItem("阅读模式", .viewReaderMode, target: target))
        viewMenu.addItem(.separator())
        viewMenu.addItem(commandItem("下一个匹配", .viewSearchNext, target: target))
        viewMenu.addItem(commandItem("上一个匹配", .viewSearchPrev, target: target))
        viewMenu.addItem(.separator())
        let sidebarToggle = NSMenuItem(title: "显示/隐藏侧栏", action: #selector(GerbeeMenuActionTarget.toggleSidebarPanel(_:)), keyEquivalent: "")
        sidebarToggle.target = target
        viewMenu.addItem(sidebarToggle)
        viewMenu.addItem(makeItem("进入全屏幕", action: #selector(GerbeeMenuActionTarget.enterFullScreen(_:)), key: "f", modifiers: [.command, .control], target: target))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("自定义工具栏…", action: #selector(GerbeeMenuActionTarget.openCustomToolbar(_:)), key: "", target: target))
        viewMenu.addItem(makeItem("恢复默认工具栏", action: #selector(GerbeeMenuActionTarget.restoreDefaultToolbar(_:)), key: "", target: target))

        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: "外观")
        for mode in AppAppearance.allCases {
            let mi = NSMenuItem(title: mode.displayName, action: #selector(GerbeeMenuActionTarget.toggleAppearance(_:)), keyEquivalent: "")
            mi.target = target
            mi.representedObject = mode.rawValue
            mi.tag = mode == .liquidGlass ? 1001 : (mode == .dark ? 1002 : (mode == .light ? 1003 : 1004))
            appearanceMenu.addItem(mi)
        }
        appearanceItem.submenu = appearanceMenu
        viewMenu.addItem(appearanceItem)

        // 5. 窗口菜单
        let winMenu = addSubmenu("窗口", to: menu)
        winMenu.addItem(makeItem("最小化", action: #selector(NSWindow.miniaturize(_:)), key: "m", target: nil))
        winMenu.addItem(makeItem("缩放", action: #selector(NSWindow.performZoom(_:)), key: "", target: nil))
        winMenu.addItem(.separator())
        winMenu.addItem(makeItem("前置全部窗口", action: #selector(NSApplication.arrangeInFront(_:)), key: "", target: nil))

        // 6. 帮助菜单
        let helpMenu = addSubmenu("帮助", to: menu)
        helpMenu.addItem(commandItem("检查更新…", .appCheckUpdate, target: target, key: ""))
        helpMenu.addItem(commandItem("设置…", .appSettings, target: target, key: ""))

        NSApp.mainMenu = menu
        NSApp.windowsMenu = winMenu
        NSApp.helpMenu = helpMenu
        AppDelegate.refreshMenuShortcuts()
        // 修复「新建标签页」误映射到 fileOpen 的问题：单独绑定新建标签页动作
        if let newTabItem = fileMenu.items.first(where: { $0.title == "新建标签页" }) {
            newTabItem.action = #selector(WindowCloseActions.openNewTabFromMenu(_:))
            newTabItem.target = WindowCloseActions.shared
            newTabItem.representedObject = nil
            newTabItem.keyEquivalent = "t"
            newTabItem.keyEquivalentModifierMask = [.command]
        }
        AppDelegate.refreshMenuShortcuts()
    }

    private static func addSubmenu(_ title: String, to menu: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        item.submenu = sub
        menu.addItem(item)
        return sub
    }

    private static func makeItem(_ title: String, action: Selector?, key: String, modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { it.keyEquivalentModifierMask = modifiers }
        if let target { it.target = target }
        return it
    }

    private static func commandItem(_ title: String, _ id: CommandID, target: GerbeeMenuActionTarget, key: String? = nil, titleOverrideKey: Bool = false) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(GerbeeMenuActionTarget.runCommand(_:)), keyEquivalent: key ?? "")
        it.target = target
        it.representedObject = id.rawValue
        return it
    }
}

/// 菜单中的标签页操作动作（纯 AppKit target）。
@MainActor
final class WindowCloseActions: NSObject {
    static let shared = WindowCloseActions()

    @objc func closeActiveTab(_ sender: Any?) {
        let coord = WorkspaceCoordinator.shared
        if let tab = coord.keyWindowModel.activeTab {
            _ = coord.closeTab(tab, in: coord.keyWindowModel)
        }
    }

    @objc func openNewTabFromMenu(_ sender: Any?) {
        OpenPanel.openDocuments(for: WorkspaceCoordinator.shared.keyWindowModel)
    }
}

@MainActor
extension GerbeeMainMenuBuilder {
    /// 定时同步外观子菜单勾选态与动态标题（与 App 当前状态一致）。
    static func syncDynamicMenuState() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let currentAppearance = AppEnvironment.shared.appearance
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let sub = item.submenu {
                    if sub.title == "外观" {
                        for mi in sub.items {
                            let isCurrent = (mi.tag == 1001 && currentAppearance == .liquidGlass)
                                || (mi.tag == 1002 && currentAppearance == .dark)
                                || (mi.tag == 1003 && currentAppearance == .light)
                                || (mi.tag == 1004 && currentAppearance == .system)
                            mi.state = isCurrent ? .on : .off
                        }
                    }
                    walk(sub)
                }
            }
        }
        walk(mainMenu)
        AppDelegate.refreshMenuShortcuts()
    }
}
