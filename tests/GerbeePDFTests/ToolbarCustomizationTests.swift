// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
@testable import PDFCoreKit
@testable import GerbeePDFApp

/// Issue #37：macOS 自定义工具栏布局持久化、恢复默认、命令映射与取消/完成语义测试。
final class ToolbarCustomizationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.defaultsKey)
        UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.displayModeKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.defaultsKey)
        UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.displayModeKey)
        super.tearDown()
    }

    func testDefaultLayoutAndAllAllowedCommandsAreMapped() {
        let defaults = ToolbarCatalog.defaultLayout
        XCTAssertFalse(defaults.isEmpty)
        XCTAssertTrue(defaults.contains(.command(.fileOpen)))
        XCTAssertTrue(defaults.contains(.command(.fileSave)))
        XCTAssertTrue(defaults.contains(.command(.filePrint)))
        XCTAssertTrue(defaults.contains(.command(.editTextToggle)))
        XCTAssertTrue(defaults.contains(.search))
        XCTAssertTrue(defaults.contains(.flexibleSpace))

        for id in ToolbarCatalog.allAllowedCommandIDs {
            XCTAssertNotNil(CommandRegistry.definition(for: id), "命令 \(id) 必须在 CommandRegistry 登记")
            XCTAssertFalse(ToolbarCatalog.iconName(for: id).isEmpty)
        }
        for cat in ToolbarCategory.allCases {
            XCTAssertFalse(cat.items.isEmpty, "分类 \(cat) 不能为空")
        }
    }

    func testNormalizeRemovesDuplicatesAndUnknownCommandsButKeepsSpaces() {
        let input: [ToolbarSlotItem] = [
            .flexibleSpace, // 首位弹性间距（居中/靠右排布）也应保留
            .command(.fileOpen), .command(.fileOpen), .command(.fileOpen),
            .search, .search,
            .space, .space, .flexibleSpace, .space,
            .command(.fileSave), .flexibleSpace,
        ]
        let norm = ToolbarCatalog.normalize(input)
        XCTAssertEqual(norm.filter { $0 == .command(.fileOpen) }.count, 1)
        XCTAssertEqual(norm.filter { $0 == .search }.count, 1)
        XCTAssertNil(ToolbarSlotItem.decode(from: ["kind": "command", "value": "nonexistent.unknown"]))
        XCTAssertNil(ToolbarSlotItem.decode(from: ["kind": "weirdKind"]))
        // 全部 6 个固定/弹性间距完整保留（含首尾）
        XCTAssertEqual(norm.filter { $0.isSpace }.count, 6)
        XCTAssertEqual(norm.first, .flexibleSpace)
        XCTAssertEqual(norm.last, .flexibleSpace)
    }

    func testInsertMoveAndRemoveRules() {
        var items: [ToolbarSlotItem] = [.command(.fileOpen), .command(.fileSave)]
        // 非间距项重复插入被拒绝
        XCTAssertFalse(ToolbarCatalog.insert(.command(.fileOpen), into: &items, at: 0))
        XCTAssertEqual(items.count, 2)

        // 固定间距允许重复插入
        XCTAssertTrue(ToolbarCatalog.insert(.space, into: &items, at: 1))
        XCTAssertTrue(ToolbarCatalog.insert(.space, into: &items, at: 1))
        XCTAssertEqual(items.filter { $0 == .space }.count, 2)

        // 移动 [A, B, C] -> 把 C(2) 移到 B 前面
        var arr: [ToolbarSlotItem] = [.command(.fileOpen), .command(.fileSave), .command(.filePrint)]
        ToolbarCatalog.move(in: &arr, fromOffsets: IndexSet(integer: 2), toOffset: 1)
        XCTAssertEqual(arr, [.command(.fileOpen), .command(.filePrint), .command(.fileSave)])

        ToolbarCatalog.removeAll(of: .command(.filePrint), from: &arr)
        XCTAssertEqual(arr, [.command(.fileOpen), .command(.fileSave)])
    }

    func testPersistenceRoundTripResetAndSave() {
        let store = ToolbarLayoutStore.shared
        XCTAssertEqual(store.load(), ToolbarCatalog.defaultLayout, "未自定义时应返回出厂默认")

        let custom: [ToolbarSlotItem] = [
            .command(.moreOcr), .flexibleSpace, .space, .command(.filePrint), .command(.editTextToggle),
        ]
        store.save(custom)
        XCTAssertEqual(store.load(), custom)

        // 新实例读取同一 UserDefaults（模拟重启）
        let freshStore = ToolbarLayoutStore()
        XCTAssertEqual(freshStore.load(), custom)

        store.resetToDefault()
        XCTAssertEqual(store.load(), ToolbarCatalog.defaultLayout)
        XCTAssertNil(UserDefaults.standard.array(forKey: ToolbarLayoutStore.defaultsKey))
    }

    func testEnabledStateMappingForDocumentCommands() {
        XCTAssertFalse(ToolbarCatalog.isEnabled(.command(.fileSave), hasDocument: false, needsPassword: false, canUndo: true, canRedo: true))
        XCTAssertFalse(ToolbarCatalog.isEnabled(.command(.fileSave), hasDocument: true, needsPassword: true, canUndo: true, canRedo: true))
        XCTAssertTrue(ToolbarCatalog.isEnabled(.command(.fileSave), hasDocument: true, needsPassword: false, canUndo: false, canRedo: false))

        // 打开/批量打印不依赖当前打开文档
        XCTAssertTrue(ToolbarCatalog.isEnabled(.command(.fileOpen), hasDocument: false, needsPassword: false, canUndo: false, canRedo: false))
        XCTAssertTrue(ToolbarCatalog.isEnabled(.command(.fileBatchPrint), hasDocument: false, needsPassword: false, canUndo: false, canRedo: false))

        // 撤销/重做绑定栈状态
        XCTAssertFalse(ToolbarCatalog.isEnabled(.command(.editUndo), hasDocument: true, needsPassword: false, canUndo: false, canRedo: true))
        XCTAssertTrue(ToolbarCatalog.isEnabled(.command(.editUndo), hasDocument: true, needsPassword: false, canUndo: true, canRedo: false))
        XCTAssertFalse(ToolbarCatalog.isEnabled(.command(.editRedo), hasDocument: true, needsPassword: false, canUndo: true, canRedo: false))

        // 间距始终可用
        XCTAssertTrue(ToolbarCatalog.isEnabled(.flexibleSpace, hasDocument: false, needsPassword: true, canUndo: false, canRedo: false))
    }

    @MainActor
    func testDraftModelCancelDoesNotPersistAndCommitDoes() {
        let store = ToolbarLayoutStore.shared
        let initial: [ToolbarSlotItem] = [.command(.fileOpen), .flexibleSpace, .command(.filePrint)]
        store.save(initial)
        let displayBefore = ToolbarLayoutStore.shared.displayMode

        // 1. 草稿修改后取消 -> 持久化存储不变
        let draft = ToolbarCustomizationModel(initialItems: store.load(), displayMode: displayBefore)
        draft.appendOrInsert(.command(.moreOcr))
        draft.appendOrInsert(.command(.moreOcr)) // 重复追加忽略
        XCTAssertEqual(draft.draftItems.filter { $0 == .command(.moreOcr) }.count, 1)
        draft.restoreDefaultsInDraft()
        XCTAssertEqual(draft.draftItems, ToolbarCatalog.defaultLayout)
        draft.cancel()
        XCTAssertEqual(store.load(), initial, "取消不得改变已保存布局")

        // 2. 恢复默认草稿后点完成 -> 生效并持久化
        let draft2 = ToolbarCustomizationModel(initialItems: store.load(), displayMode: displayBefore)
        draft2.restoreDefaultsInDraft()
        draft2.commit()
        XCTAssertEqual(store.load(), ToolbarCatalog.defaultLayout)

        // 3. 拖拽负载编解码往返
        let payload = ToolbarDragPayload(palette: .space).jsonString
        let decoded = ToolbarDragPayload.decode(payload)
        XCTAssertEqual(decoded?.slotItem, .space)
        XCTAssertEqual(ToolbarDragPayload(palette: .command(.fileOpen)).jsonString.isEmpty, false)
    }

    @MainActor
    func testNativeToolbarItemMappingAndAttachmentOnWindowToolbar() throws {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        // 模拟 SwiftUI 已经创建并持有的 window.toolbar（复用同一实例身份）
        let originalTB = NSToolbar(identifier: "test.swiftui.native.toolbar")
        win.toolbar = originalTB
        win.orderFrontRegardless()

        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: originalTB)
        defer { ctrl.detach() }

        // 1. 复用现有 toolbar 实例，开启原生定制且不私改 KVC identifier
        XCTAssertTrue(win.toolbar === originalTB, "必须复用原有 toolbar 实例，不得替换指针")
        XCTAssertTrue(originalTB.allowsUserCustomization)
        XCTAssertEqual(originalTB.identifier, "test.swiftui.native.toolbar")

        // 2. 映射与原生 NSSearchToolbarItem 存在性
        let cmdItems = originalTB.items.filter { $0.itemIdentifier.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix) }
        XCTAssertFalse(cmdItems.isEmpty)
        for it in cmdItems {
            XCTAssertFalse(it.label.isEmpty)
            XCTAssertNotNil(it.image, "工具项 \(it.label) 应有 SF Symbol 图标")
            XCTAssertNotNil(it.menuFormRepresentation, "工具项 \(it.label) 应配置窄窗口溢出菜单项")
        }
        XCTAssertTrue(originalTB.items.contains(where: { $0 is NSSearchToolbarItem }), "搜索框应使用原生 NSSearchToolbarItem")

        // 3. 固定/弹性间距允许在首尾和中间多次插入，普通命令不重复
        ctrl.items = [.flexibleSpace, .command(.fileOpen), .space, .space, .flexibleSpace, .search]
        ctrl.applyLayout()
        XCTAssertEqual(originalTB.items.filter { $0.itemIdentifier == .space }.count, 2)
        XCTAssertEqual(originalTB.items.filter { $0.itemIdentifier == .flexibleSpace }.count, 2)
        XCTAssertEqual(originalTB.items.filter { $0.itemIdentifier.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix) }.count, 1)

        // 4. 映射纯函数往返
        let testCmd = CommandID.fileCompress
        XCTAssertEqual(ToolbarItemMapping.commandID(from: ToolbarItemMapping.identifier(for: testCmd)), testCmd)
        XCTAssertNil(ToolbarItemMapping.commandID(from: NSToolbarItem.Identifier("other.prefix")))
    }
}

// MARK: - #37 纯 AppKit 主窗口原生工具栏回归（防闪烁、中文右键菜单、外部拖入、防异步污染）

final class ToolbarNativeAppKitRegressionTests: XCTestCase {
    @MainActor
    func testPureAppKitToolbarAttachmentMapsCommandsAndRejectsDuplicateDrop() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.mainToolbar")
        win.toolbar = tb
        win.orderFrontRegardless()

        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: tb)
        defer { ctrl.detach() }

        // 1. 代理驱动原生命令映射：每个受管命令都有图标、label、isBordered 与 target/action
        ctrl.items = [.command(.fileOpen), .command(.fileSaveAs), .flexibleSpace, .search]
        ctrl.applyLayout()
        let managed = tb.items.filter { $0.itemIdentifier.rawValue.hasPrefix("gerbee.cmd.") }
        XCTAssertEqual(managed.count, 2)
        for it in managed {
            XCTAssertNotNil(it.image)
            XCTAssertFalse(it.label.isEmpty)
            XCTAssertNotNil(it.target)
            XCTAssertNotNil(it.action)
        }

        // 2. 外部面板拖入插入（不重复插入同一非间距命令）
        let inserted = ctrl.insertSlotFromDrop(.command(.filePrint), at: 1)
        XCTAssertTrue(inserted)
        XCTAssertTrue(tb.items.contains(where: { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .filePrint) }))
        _ = ctrl.insertSlotFromDrop(.command(.filePrint), at: 2)
        let printCount = tb.items.filter { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .filePrint) }.count
        XCTAssertEqual(printCount, 1, "非间距命令多次拖入不得产生重复 itemIdentifier")

        // 3. 间距允许多个实例并存
        _ = ctrl.insertSlotFromDrop(.space, at: 1)
        _ = ctrl.insertSlotFromDrop(.space, at: 3)
        ctrl.items = [.command(.fileOpen), .space, .space, .command(.filePrint)]
        ctrl.applyLayout()
        XCTAssertEqual(tb.items.filter { $0.itemIdentifier == .space }.count, 2, "中间连续两个固定间距应并存")
    }

    @MainActor
    func testToolbarContextMenuInterceptorProducesChineseItems() {
        let fakeMenu = NSMenu(title: "System Toolbar Menu")
        let sysItem = NSMenuItem(title: "Customize Toolbar...", action: NSSelectorFromString("runToolbarCustomizationPalette:"), keyEquivalent: "")
        fakeMenu.addItem(sysItem)

        // 触发跟踪通知，拦截器同步替换菜单项为中文
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: fakeMenu)
        // Run loop tick in case observer dispatches
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        let titles = fakeMenu.items.map { $0.title }.filter { !$0.isEmpty }
        XCTAssertTrue(titles.contains("自定义工具栏…"), "实际菜单项：\(titles)")
        XCTAssertTrue(titles.contains("仅图标"))
        XCTAssertTrue(titles.allSatisfy { $0.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF } }, "工具栏右键菜单不应残留英文：\(titles)")
    }

    @MainActor
    func testSidebarToggleIsCustomManagedIdentifierNotSystemToggleSidebar() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.mainToolbar")
        win.toolbar = tb
        win.orderFrontRegardless()
        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: tb)
        defer { ctrl.detach() }

        XCTAssertFalse(tb.items.contains(where: { $0.itemIdentifier == .toggleSidebar }), "不得使用系统 toggleSidebar（NSSplitView 专用 action）")
        XCTAssertTrue(tb.items.contains(where: { $0.itemIdentifier == GerbeeToolbarAttachment.sidebarToggleIdentifier }), "必须包含自研侧栏开关 gerbee.sidebar.toggle")
    }

    @MainActor
    func testNativeCustomizationPaletteAndFlexibleSpacePersistenceRoundTrip() {
        _ = NSApplication.shared
        UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.defaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: ToolbarLayoutStore.defaultsKey) }

        let win = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 760),
                           styleMask: [.titled, .closable, .resizable],
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.testPalette.\(UUID().uuidString)")
        win.toolbar = tb
        win.orderFrontRegardless()

        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: tb)
        defer { ctrl.detach(); win.orderOut(nil) }

        // 1. 允许项必须包含原生固定间距、弹性间距与搜索框
        let allowed = ctrl.allowedToolbarItemIdentifiers()
        XCTAssertTrue(allowed.contains(.flexibleSpace), "allowed 必须包含原生弹性间距")
        XCTAssertTrue(allowed.contains(.space), "allowed 必须包含原生固定间距")
        XCTAssertTrue(allowed.contains(GerbeeToolbarAttachment.searchItemIdentifier))

        // 2. 模拟用户在原生工具栏首、中、尾插入多个弹性间距与固定间距
        ctrl.items = [.flexibleSpace, .command(.fileOpen), .space, .flexibleSpace, .command(.filePrint), .flexibleSpace]
        ctrl.applyLayout()
        let idsBefore = tb.items.map(\.itemIdentifier)
        XCTAssertEqual(idsBefore.filter { $0 == .flexibleSpace }.count, 3, "首、中、尾 3 个弹性间距必须完整呈现")
        XCTAssertEqual(idsBefore.filter { $0 == .space }.count, 1)

        // 3. 保存并在新窗口/新工具栏模拟重启恢复
        ToolbarLayoutStore.shared.save(ctrl.items, notify: false)
        let win2 = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 1200, height: 760),
                            styleMask: [.titled, .closable, .resizable],
                            backing: .buffered, defer: false)
        win2.isReleasedWhenClosed = false
        let tb2 = NSToolbar(identifier: "com.gerbee.gerbeepdf.testPalette2.\(UUID().uuidString)")
        win2.toolbar = tb2
        win2.orderFrontRegardless()
        let ctrl2 = GerbeeToolbarAttachment(window: win2, toolbar: tb2)
        defer { ctrl2.detach(); win2.orderOut(nil) }

        XCTAssertEqual(tb2.items.filter { $0.itemIdentifier == .flexibleSpace }.count, 3, "重启后首、中、尾 3 个弹性间距必须保持")
        XCTAssertEqual(tb2.items.filter { $0.itemIdentifier == .space }.count, 1)

        // 4. 呼出 macOS 原生定制面板：验证注入了「取消」按钮，且取消后 100% 恢复原布局不保存
        let savedBeforeOpen = ToolbarLayoutStore.shared.load()
        ctrl.openCustomizationPanel()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        XCTAssertTrue(tb.customizationPaletteIsRunning, "应弹出 macOS 原生 NSToolbar 定制面板")

        // 验证原生 sheet 底部栏已注入「取消」按钮
        if let sheetContent = win.attachedSheet?.contentView {
            func hasCancelBtn(_ v: NSView) -> Bool {
                if let b = v as? NSButton, b.title == "取消" { return true }
                return v.subviews.contains(where: hasCancelBtn)
            }
            XCTAssertTrue(hasCancelBtn(sheetContent), "原生定制面板底部应注入「取消」按钮")
        }

        // 模拟用户在面板打开期间改动了工具栏，随后点击「取消」/ 按 Esc
        tb.insertItem(withItemIdentifier: ToolbarItemMapping.identifier(for: .moreWatermark), at: 1)
        ctrl.cancelCustomizationPalette()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(tb.customizationPaletteIsRunning, "取消后应关闭定制面板")
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), savedBeforeOpen, "点击取消/Esc 后绝不能保存临时改动")
        XCTAssertFalse(tb.items.contains(where: { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .moreWatermark) }), "取消后工具栏应恢复为打开前快照")
    }
}
