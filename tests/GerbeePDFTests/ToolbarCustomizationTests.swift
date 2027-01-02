// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
@testable import PDFCoreKit
@testable import GerbeePDFApp

/// 只备份/恢复本组涉及的键，不清空 standard 域，更不触碰 API Key 或钥匙串。
class ToolbarDefaultsTestCase: XCTestCase {
    private var savedDefaults: [String: Any] = [:]
    private let toolbarKeys = [ToolbarLayoutStore.defaultsKey, ToolbarLayoutStore.displayModeKey]

    override func setUp() {
        super.setUp()
        for key in toolbarKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in toolbarKeys {
            if let value = savedDefaults[key] { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        savedDefaults.removeAll()
        super.tearDown()
    }
}

/// Issue #37：macOS 自定义工具栏布局持久化、恢复默认、命令映射与取消/完成语义测试。
final class ToolbarCustomizationTests: ToolbarDefaultsTestCase {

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
        _ = NSApplication.shared
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        // 模拟 SwiftUI 已经创建并持有的 window.toolbar（复用同一实例身份）
        let originalTB = NSToolbar(identifier: "test.swiftui.native.toolbar")
        win.toolbar = originalTB
        win.orderFrontRegardless()

        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: originalTB)
        defer { ctrl.detach(); win.orderOut(nil) }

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

private enum PaletteTestError: Error { case timedOut }

/// 仅模拟系统 palette 的就绪/停止时序；sheet、布局、按钮与事件分发仍走 AppKit 公共 API。
@MainActor
private final class PaletteTimingToolbar: NSToolbar {
    var paletteRunning = false
    override var customizationPaletteIsRunning: Bool { paletteRunning }
}

@MainActor
private final class PaletteTimingWindow: NSWindow {
    var onRunPalette: (() -> Void)?
    override func runToolbarCustomizationPalette(_ sender: Any?) { onRunPalette?() }
}

@MainActor
private final class PaletteTimingFixture: NSObject {
    let window: PaletteTimingWindow
    let toolbar: PaletteTimingToolbar
    let sheet: NSWindow
    let attachment: GerbeeToolbarAttachment
    private(set) var doneButton: NSButton?
    var stopOnEndSheet = true

    override init() {
        _ = NSApplication.shared
        let window = PaletteTimingWindow(contentRect: NSRect(x: 120, y: 120, width: 1100, height: 700),
                                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.window = window
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 220),
                             styleMask: [.titled], backing: .buffered, defer: false)
        self.sheet = sheet
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        sheet.isReleasedWhenClosed = false
        let toolbar = PaletteTimingToolbar(identifier: "test.palette.timing.\(UUID().uuidString)")
        self.toolbar = toolbar
        window.toolbar = toolbar
        window.orderFrontRegardless()
        attachment = GerbeeToolbarAttachment(window: window, toolbar: toolbar)
        super.init()
        window.onRunPalette = { [weak self] in
            guard let self else { return }
            self.toolbar.paletteRunning = true
            self.window.beginSheet(self.sheet) { [weak self] _ in
                guard let self, self.stopOnEndSheet else { return }
                self.toolbar.paletteRunning = false
            }
        }
    }

    @discardableResult
    func addFooter(stack: Bool) -> NSButton {
        let content = sheet.contentView!
        let footer: NSView
        if stack {
            let row = NSStackView(frame: NSRect(x: 280, y: 10, width: 300, height: 36))
            row.orientation = .horizontal
            footer = row
        } else {
            footer = NSView(frame: NSRect(x: 280, y: 10, width: 300, height: 36))
        }
        content.addSubview(footer)
        let done = NSButton(title: "Fertig", target: self, action: #selector(doneClicked(_:)))
        done.frame = NSRect(x: 210, y: 3, width: 80, height: 28)
        done.keyEquivalent = "\r"
        if let row = footer as? NSStackView { row.addArrangedSubview(done) }
        else { footer.addSubview(done) }
        sheet.defaultButtonCell = done.cell as? NSButtonCell
        content.layoutSubtreeIfNeeded()
        doneButton = done
        return done
    }

    @objc private func doneClicked(_ sender: NSButton) {
        toolbar.paletteRunning = false
        if sheet.sheetParent === window { window.endSheet(sheet) }
    }

    func cleanup() {
        attachment.detach()
        if sheet.sheetParent === window { window.endSheet(sheet) }
        sheet.orderOut(nil)
        window.close()
    }
}

final class ToolbarNativeAppKitRegressionTests: ToolbarDefaultsTestCase {
    @MainActor private static var hasFinishedLaunchingTestHost = false

    @MainActor
    func testPureAppKitToolbarAttachmentMapsCommandsAndRejectsDuplicateDrop() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.mainToolbar")
        win.toolbar = tb
        win.orderFrontRegardless()

        let ctrl = GerbeeToolbarAttachment(window: win, toolbar: tb)
        defer { ctrl.detach(); win.orderOut(nil) }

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
        defer { ctrl.detach(); win.orderOut(nil) }

        XCTAssertFalse(tb.items.contains(where: { $0.itemIdentifier == .toggleSidebar }), "不得使用系统 toggleSidebar（NSSplitView 专用 action）")
        XCTAssertTrue(tb.items.contains(where: { $0.itemIdentifier == GerbeeToolbarAttachment.sidebarToggleIdentifier }), "必须包含自研侧栏开关 gerbee.sidebar.toggle")
    }

    @MainActor
    func testNativeCustomizationCancelDoneEscapeAndSpaceRoundTrip() throws {
        let initial: [ToolbarSlotItem] = [
            .flexibleSpace, .command(.fileOpen), .space, .flexibleSpace, .command(.filePrint), .flexibleSpace,
        ]
        ToolbarLayoutStore.shared.save(initial, notify: false)
        let fixture = makeFixture()
        let (win, tb, ctrl) = fixture
        defer { ctrl.detach(); win.close() }
        let allowed = ctrl.allowedToolbarItemIdentifiers()
        XCTAssertTrue(allowed.contains(.flexibleSpace))
        XCTAssertTrue(allowed.contains(.space))
        XCTAssertTrue(allowed.contains(GerbeeToolbarAttachment.searchItemIdentifier))
        let before = tb.items.map(\.itemIdentifier)
        let savedMode = ToolbarLayoutStore.shared.displayMode

        // 真正的 AppKit sheet + 真正的注入按钮；等条件就绪，缺失 sheet/按钮必须失败。
        let (sheet, cancel, done) = try openReadyPalette(fixture)
        let nativeAction = done.action
        let nativeTarget = done.target
        let nativeDefault = sheet.defaultButtonCell
        let nativeKey = done.keyEquivalent
        tb.insertItem(withItemIdentifier: ToolbarItemMapping.identifier(for: .moreWatermark), at: 1)
        tb.displayMode = .labelOnly
        ctrl.openCustomizationPanel() // 重复打开不能覆盖最初快照。
        ctrl.periodicRefresh()
        ctrl.syncFromNativeOrderNow()
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), initial)
        XCTAssertEqual(ToolbarLayoutStore.shared.displayMode, savedMode)
        XCTAssertEqual(done.action, nativeAction)
        XCTAssertTrue(done.target === nativeTarget)
        XCTAssertTrue(sheet.defaultButtonCell === nativeDefault)
        XCTAssertEqual(done.keyEquivalent, nativeKey)
        cancel.performClick(nil)
        try waitUntil("取消应真正结束原生 palette 并恢复布局") {
            !tb.customizationPaletteIsRunning && tb.items.map(\.itemIdentifier) == before
        }
        XCTAssertNil(cancel.superview)
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), initial)
        XCTAssertEqual(ToolbarLayoutStore.shared.displayMode, savedMode)
        XCTAssertEqual(tb.displayMode, savedMode)

        // 已打开的另一窗口也必须同时收到布局与显示模式，而不只是新窗口恢复正确。
        let restored = makeFixture()
        defer { restored.2.detach(); restored.0.close() }
        XCTAssertEqual(restored.1.displayMode, savedMode)

        // 不手调 finish；原生 Done target/action 负责退出，通知/timer 统一提交。
        let (_, _, nextDone) = try openReadyPalette(fixture)
        tb.insertItem(withItemIdentifier: .space, at: tb.items.count)
        tb.displayMode = .iconAndLabel
        XCTAssertEqual(tb.displayMode, .iconAndLabel, "提交前原生工具栏须已接受模式")
        let committed: [ToolbarSlotItem] = initial + [.space]
        defer { print(paletteDiagnostics(fixture)) }
        nextDone.performClick(nil)
        print("immediately after Done: \(paletteDiagnostics(fixture))")
        try waitUntil("原生 Done 应保存首中尾间距及显示模式") {
            !tb.customizationPaletteIsRunning && ToolbarLayoutStore.shared.load() == committed
                && ToolbarLayoutStore.shared.displayMode == .iconAndLabel
        }
        XCTAssertEqual(restored.1.items.map(\.itemIdentifier), tb.items.map(\.itemIdentifier))
        XCTAssertEqual(restored.1.displayMode, .iconAndLabel, "已打开窗口不能继续沿用广播前的显示模式")

        // 真正 NSEvent -> NSApplication.sendEvent -> 本地 monitor；另一个窗口的 Esc 不能取消本窗口。
        let (escapeSheet, escapeCancel, _) = try openReadyPalette(fixture)
        tb.insertItem(withItemIdentifier: ToolbarItemMapping.identifier(for: .moreWatermark), at: 1)
        try sendEscape(to: restored.0)
        XCTAssertTrue(tb.customizationPaletteIsRunning)
        try sendEscape(to: escapeSheet)
        try waitUntil("所属 sheet 的 Esc 应取消且不提交临时项") {
            !tb.customizationPaletteIsRunning && !tb.items.contains {
                $0.itemIdentifier == ToolbarItemMapping.identifier(for: .moreWatermark)
            }
        }
        try drainCallbacks()
        XCTAssertNil(escapeCancel.superview)
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), committed)
        XCTAssertEqual(ToolbarLayoutStore.shared.displayMode, .iconAndLabel)
    }

    @MainActor
    func testNativeCustomizationDisplayModeOnlyCancelDoesNotPersistAndDoneSynchronizesWindows() throws {
        let initial: [ToolbarSlotItem] = [.flexibleSpace, .command(.fileOpen), .space, .command(.filePrint), .flexibleSpace]
        let store = ToolbarLayoutStore.shared
        store.save(initial, notify: false)
        XCTAssertNil(UserDefaults.standard.object(forKey: ToolbarLayoutStore.displayModeKey))
        let first = makeFixture()
        let second = makeFixture()
        defer {
            first.2.detach(); first.0.close()
            second.2.detach(); second.0.close()
        }
        let originalIdentifiers = first.1.items.map(\.itemIdentifier)
        XCTAssertEqual(second.1.items.map(\.itemIdentifier), originalIdentifiers)
        XCTAssertEqual(first.1.displayMode, .iconOnly)
        XCTAssertEqual(second.1.displayMode, .iconOnly)

        // 仅改模式、不增删或重排工具；取消后原本不存在的持久键也必须保持不存在。
        let (_, cancel, _) = try openReadyPalette(first)
        first.1.displayMode = .labelOnly
        first.2.periodicRefresh()
        first.2.syncFromNativeOrderNow()
        XCTAssertEqual(store.load(), initial)
        XCTAssertNil(UserDefaults.standard.object(forKey: ToolbarLayoutStore.displayModeKey))
        XCTAssertEqual(second.1.displayMode, .iconOnly, "定制中的模式草稿不能泄漏到其他窗口")
        cancel.performClick(nil)
        try waitUntil("仅改模式后取消应结束面板、恢复显示模式并清理按钮") {
            !first.1.customizationPaletteIsRunning && first.0.sheets.isEmpty
                && first.1.displayMode == .iconOnly && cancel.superview == nil
        }
        try drainCallbacks()
        XCTAssertEqual(store.load(), initial)
        XCTAssertNil(UserDefaults.standard.object(forKey: ToolbarLayoutStore.displayModeKey), "取消不能写入原本缺省的显示模式")
        XCTAssertEqual(second.1.displayMode, .iconOnly)
        XCTAssertEqual(first.1.items.map(\.itemIdentifier), originalIdentifiers)
        XCTAssertEqual(second.1.items.map(\.itemIdentifier), originalIdentifiers)

        let (_, nextCancel, done) = try openReadyPalette(first)
        first.1.displayMode = .iconAndLabel
        XCTAssertEqual(first.1.displayMode, .iconAndLabel, "提交前原生工具栏须已接受模式")
        defer { print(paletteDiagnostics(first)) }
        first.2.periodicRefresh()
        first.2.syncFromNativeOrderNow()
        XCTAssertNil(UserDefaults.standard.object(forKey: ToolbarLayoutStore.displayModeKey))
        XCTAssertEqual(second.1.displayMode, .iconOnly)
        done.performClick(nil)
        try waitUntil("仅改模式后完成也应持久化并结束定制会话") {
            !first.1.customizationPaletteIsRunning && first.0.sheets.isEmpty
                && nextCancel.superview == nil && store.displayMode == .iconAndLabel
        }
        XCTAssertEqual(ToolbarLayoutStore().displayMode, .iconAndLabel)
        XCTAssertEqual(first.1.displayMode, .iconAndLabel)
        XCTAssertEqual(second.1.displayMode, .iconAndLabel, "布局未变时也必须同步到已打开的其他窗口")
        XCTAssertEqual(store.load(), initial)
        XCTAssertEqual(first.1.items.map(\.itemIdentifier), originalIdentifiers)
        XCTAssertEqual(second.1.items.map(\.itemIdentifier), originalIdentifiers)
    }

    @MainActor
    func testNativeDisplayModeWindowStyleDiagnostics() {
        for style in [NSWindow.ToolbarStyle.automatic, .unified, .expanded] {
            for visibility in [NSWindow.TitleVisibility.visible, .hidden] {
                let fixture = makeFixture()
                defer { fixture.2.detach(); fixture.0.close() }
                fixture.0.toolbarStyle = style
                fixture.0.titleVisibility = visibility
                if #available(macOS 15.0, *) {
                    print("mode matrix before: style=\(style.rawValue) title=\(visibility.rawValue) allows=\(fixture.1.allowsDisplayModeCustomization)")
                    fixture.1.allowsDisplayModeCustomization = true
                }
                for mode in [NSToolbar.DisplayMode.labelOnly, .iconAndLabel, .iconOnly] {
                    fixture.1.displayMode = mode
                    print("mode matrix: style=\(style.rawValue) title=\(visibility.rawValue) requested=\(mode.rawValue) effective=\(fixture.1.displayMode.rawValue)")
                }
            }
        }
    }

    @MainActor
    func testApplyLayoutUpdatesDisplayModeWhenItemOrderIsUnchanged() {
        let fixture = makeFixture()
        defer { fixture.2.detach(); fixture.0.close() }
        let originalItems = fixture.1.items.map { ObjectIdentifier($0) }
        XCTAssertEqual(fixture.1.displayMode, .iconOnly)

        ToolbarLayoutStore.shared.displayMode = .labelOnly
        fixture.2.applyLayout()
        XCTAssertEqual(fixture.1.displayMode, .labelOnly, "相同 item 顺序不能跳过已保存的显示模式")
        XCTAssertEqual(fixture.1.items.map { ObjectIdentifier($0) }, originalItems, "仅改模式不得拆插工具项")
        fixture.2.periodicRefresh()
        XCTAssertEqual(ToolbarLayoutStore.shared.displayMode, .labelOnly, "接收模式后须更新本窗跟踪状态，不能被周期刷新写回旧值")
    }

    @MainActor
    func testPendingNativeReorderSurvivesOpenCancelAndReload() throws {
        let initial: [ToolbarSlotItem] = [.command(.fileOpen), .flexibleSpace, .command(.filePrint)]
        ToolbarLayoutStore.shared.save(initial, notify: false)
        let fixture = PaletteTimingFixture()
        defer { fixture.cleanup() }
        let done = fixture.addFooter(stack: false)
        fixture.attachment.openCustomizationPanel()
        done.performClick(nil)
        try waitUntil("先结束初始化会话，建立可接收原生重排的空闲状态") {
            fixture.attachment.periodicRefresh()
            return !fixture.toolbar.paletteRunning && fixture.window.sheets.isEmpty
        }

        // 与真实 ⌘+拖动一样只改原生 toolbar，立即打开面板，不等待 0.12 秒 debounce。
        fixture.toolbar.insertItem(withItemIdentifier: .space, at: fixture.toolbar.items.count)
        fixture.toolbar.displayMode = .labelOnly
        XCTAssertEqual(fixture.toolbar.displayMode, .labelOnly, "打开前应接受原生模式更改")
        defer { print(paletteDiagnostics((fixture.window, fixture.toolbar, fixture.attachment))) }
        fixture.attachment.handleNativeToolbarMutation()
        let reordered = initial + [.space]
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), initial)
        fixture.attachment.openCustomizationPanel()
        try waitUntil("重排后的定制面板应就绪") {
            cancelButtons(in: fixture.sheet.contentView).count == 1
        }
        fixture.toolbar.insertItem(withItemIdentifier: ToolbarItemMapping.identifier(for: .moreWatermark), at: 1)
        fixture.toolbar.displayMode = .iconAndLabel
        let cancel = try XCTUnwrap(cancelButtons(in: fixture.sheet.contentView).first)
        cancel.performClick(nil)
        try waitUntil("取消只回滚本会话内的临时项") {
            fixture.attachment.periodicRefresh()
            return !fixture.toolbar.paletteRunning && fixture.attachment.items == reordered
        }
        try drainCallbacks()
        let reloadedStore = ToolbarLayoutStore()
        XCTAssertEqual(reloadedStore.load(), reordered, "取消不能吞掉打开面板前尚未 debounce 的有效重排")
        XCTAssertEqual(reloadedStore.displayMode, .labelOnly)
        XCTAssertEqual(fixture.toolbar.displayMode, .labelOnly)
    }

    @MainActor
    func testDelayedStackAndPlainViewFooterInjectionIsIdempotent() throws {
        for useStack in [true, false] {
            let fixture = PaletteTimingFixture()
            defer { fixture.cleanup() }
            fixture.window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            try waitUntil("延迟 footer 宿主应真正激活") { NSApp.isActive }
            fixture.window.makeKeyAndOrderFront(nil)
            try waitUntil("延迟 footer 宿主应成为 keyWindow") { NSApp.keyWindow === fixture.window }
            fixture.attachment.openCustomizationPanel()
            try waitUntil("夹具 sheet 应挂载并成为 keyWindow") {
                fixture.sheet.sheetParent === fixture.window && NSApp.keyWindow === fixture.sheet
            }
            fixture.attachment.periodicRefresh()
            XCTAssertTrue(cancelButtons(in: fixture.sheet.contentView).isEmpty)
            // 晚于首次 refresh 才创建 footer，且按钮标题故意不使用 Done/完成。
            let done = fixture.addFooter(stack: useStack)
            let action = done.action
            let target = done.target
            let defaultCell = fixture.sheet.defaultButtonCell
            let nativeKey = done.keyEquivalent
            XCTAssertEqual(nativeKey, "\r", "先核对注入前的原生按键基线；stack=\(useStack)")
            try waitUntil("周期刷新应补注入晚就绪 footer") {
                cancelButtons(in: fixture.sheet.contentView).count == 1
            }
            for _ in 0..<4 { fixture.attachment.periodicRefresh() }
            // AppKit 在 sheet 失去 key 状态时临时清空默认 Return；须在相同激活状态比较。
            fixture.sheet.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            try waitUntil("注入后测试宿主应真正激活") { NSApp.isActive }
            fixture.sheet.makeKeyAndOrderFront(nil)
            try waitUntil("注入后夹具 sheet 应重新成为 keyWindow") { NSApp.keyWindow === fixture.sheet }
            XCTAssertEqual(cancelButtons(in: fixture.sheet.contentView).count, 1)
            XCTAssertEqual(done.action, action)
            XCTAssertTrue(done.target === target)
            XCTAssertTrue(fixture.sheet.defaultButtonCell === defaultCell)
            XCTAssertEqual(done.keyEquivalent, nativeKey, "注入不得改变原生完成按钮的等效键；stack=\(useStack)")
            let cancel = try XCTUnwrap(cancelButtons(in: fixture.sheet.contentView).first)
            fixture.attachment.detach()
            XCTAssertNil(cancel.superview)
            try drainCallbacks()
            XCTAssertTrue(cancelButtons(in: fixture.sheet.contentView).isEmpty)
        }
    }

    @MainActor
    func testFastDoneCancelReopenAndPendingCallbacksDoNotCrossSessions() throws {
        let initial: [ToolbarSlotItem] = [.flexibleSpace, .command(.fileOpen), .space, .command(.filePrint), .flexibleSpace]
        ToolbarLayoutStore.shared.save(initial, notify: false)
        let fixture = PaletteTimingFixture()
        defer { fixture.cleanup() }
        let done = fixture.addFooter(stack: false)
        fixture.attachment.openCustomizationPanel()
        fixture.toolbar.insertItem(withItemIdentifier: .space, at: fixture.toolbar.items.count)
        done.performClick(nil) // timer 尚未来得及看到 running 即完成。
        try waitUntil("快完成应由窗口通知收尾") {
            ToolbarLayoutStore.shared.load() == initial + [.space]
        }
        let committed = ToolbarLayoutStore.shared.load()
        fixture.attachment.openCustomizationPanel()
        try waitUntil("重开应注入取消按钮") { cancelButtons(in: fixture.sheet.contentView).count == 1 }
        let cancel = try XCTUnwrap(cancelButtons(in: fixture.sheet.contentView).first)
        fixture.toolbar.insertItem(withItemIdentifier: ToolbarItemMapping.identifier(for: .moreWatermark), at: 1)
        fixture.stopOnEndSheet = false
        cancel.performClick(nil)
        fixture.attachment.periodicRefresh()
        fixture.attachment.openCustomizationPanel()
        XCTAssertTrue(fixture.toolbar.paletteRunning, "endSheet 后 running 未停止时不能提前消费快照")
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), committed)
        fixture.toolbar.paletteRunning = false
        fixture.attachment.periodicRefresh()
        try waitUntil("取消应保留原来布局") {
            !fixture.toolbar.items.contains { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .moreWatermark) }
        }
        fixture.stopOnEndSheet = true
        try drainCallbacks()
        fixture.attachment.openCustomizationPanel()
        try waitUntil("取消后应可重新打开") { cancelButtons(in: fixture.sheet.contentView).count == 1 }
        try drainCallbacks()
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), committed, "旧 callback 排空不能把新草稿写盘")
        fixture.attachment.detach()
        fixture.attachment.periodicRefresh()
        fixture.attachment.syncFromNativeOrderNow()
        NotificationCenter.default.post(name: .gerbeeToolbarLayoutChanged, object: [ToolbarSlotItem.search])
        try drainCallbacks()
        XCTAssertEqual(ToolbarLayoutStore.shared.load(), committed)
        XCTAssertTrue(cancelButtons(in: fixture.sheet.contentView).isEmpty)
    }

    @MainActor
    func testDetachAndCloseBeforeFooterReadyDoNotInjectOrPersist() throws {
        for closeWindow in [false, true] {
            let fixture = PaletteTimingFixture()
            defer { fixture.cleanup() }
            fixture.attachment.openCustomizationPanel()
            if closeWindow { fixture.window.close() }
            else { fixture.attachment.detach() }
            fixture.addFooter(stack: false)
            fixture.attachment.periodicRefresh()
            fixture.attachment.syncFromNativeOrderNow()
            try drainCallbacks()
            XCTAssertTrue(cancelButtons(in: fixture.sheet.contentView).isEmpty)
            XCTAssertNil(UserDefaults.standard.object(forKey: ToolbarLayoutStore.defaultsKey))
        }
    }

    @MainActor
    private func makeFixture() -> (NSWindow, NSToolbar, GerbeeToolbarAttachment) {
        _ = NSApplication.shared
        if !Self.hasFinishedLaunchingTestHost {
            Self.hasFinishedLaunchingTestHost = true
            XCTAssertTrue(NSApp.setActivationPolicy(.regular))
            NSApp.finishLaunching()
        }
        let win = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 760),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.toolbarStyle = .unified
        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.testPalette.\(UUID().uuidString)")
        win.toolbar = tb
        win.orderFrontRegardless()
        return (win, tb, GerbeeToolbarAttachment(window: win, toolbar: tb))
    }

    @MainActor
    private func openReadyPalette(_ fixture: (NSWindow, NSToolbar, GerbeeToolbarAttachment)) throws -> (NSWindow, NSButton, NSButton) {
        // 先让可见宿主真正激活，再打开系统 sheet，避免首次激活请求滞留在面板跟踪期间。
        fixture.0.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        try waitUntil("打开原生面板前测试宿主应真正激活") { NSApp.isActive }
        fixture.0.makeKeyAndOrderFront(nil)
        try waitUntil("打开原生面板前宿主应成为真正的 keyWindow") { NSApp.keyWindow === fixture.0 }
        fixture.2.openCustomizationPanel()
        try waitUntil("原生 sheet、默认完成按钮及取消按钮应全部就绪") {
            guard fixture.1.customizationPaletteIsRunning, let sheet = fixture.0.attachedSheet else { return false }
            return cancelButtons(in: sheet.contentView).count == 1
                && GerbeeToolbarAttachment.nativePaletteDoneButton(in: sheet) != nil
        }
        let sheet = try XCTUnwrap(fixture.0.attachedSheet)
        let cancel = try XCTUnwrap(cancelButtons(in: sheet.contentView).first)
        let done = try XCTUnwrap(GerbeeToolbarAttachment.nativePaletteDoneButton(in: sheet))
        return (sheet, cancel, done)
    }

    @MainActor
    private func paletteDiagnostics(_ fixture: (NSWindow, NSToolbar, GerbeeToolbarAttachment)) -> String {
        let (window, toolbar, attachment) = fixture
        let sheet = window.attachedSheet
        return "palette diagnostics: os=\(ProcessInfo.processInfo.operatingSystemVersionString) running=\(toolbar.customizationPaletteIsRunning) sheets=\(window.sheets.count) mode=\(toolbar.displayMode.rawValue) storedMode=\(ToolbarLayoutStore.shared.displayMode.rawValue) style=\(window.toolbarStyle.rawValue) nativeItems=\(toolbar.items.map { $0.itemIdentifier.rawValue }) attachmentItems=\(attachment.items) storedItems=\(ToolbarLayoutStore.shared.load()) done=\(String(describing: sheet.flatMap { GerbeeToolbarAttachment.nativePaletteDoneButton(in: $0) }))"
    }

    @MainActor
    private func cancelButtons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        let own = (view as? NSButton).flatMap {
            $0.identifier == GerbeeToolbarAttachment.customizationCancelButtonIdentifier ? $0 : nil
        }
        return own.map { [$0] } ?? view.subviews.flatMap { cancelButtons(in: $0) }
    }

    @MainActor
    private func waitUntil(_ message: String, timeout: TimeInterval = 5,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail(message, file: file, line: line)
                throw PaletteTestError.timedOut
            }
            // XCTest 不运行 NSApplication.run；同时消费 AppKit 事件，激活和 keyWindow 才能真正生效。
            for _ in 0..<32 {
                guard Date() < deadline,
                      let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) else { break }
                NSApp.sendEvent(event)
            }
            RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
        }
    }

    @MainActor
    private func sendEscape(to window: NSWindow) throws {
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        try waitUntil("测试主机应先激活后再切换 keyWindow") { NSApp.isActive }
        window.makeKeyAndOrderFront(nil)
        try waitUntil("Esc 必须发往真正的 keyWindow，而不只是伪造 event.windowNumber；running=\(NSApp.isRunning) active=\(NSApp.isActive) canKey=\(window.canBecomeKey) visible=\(window.isVisible) key=\(String(describing: NSApp.keyWindow))") {
            NSApp.keyWindow === window
        }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        NSApp.sendEvent(event)
    }

    @MainActor
    private func drainCallbacks() throws {
        var reached = false
        // 排在已有 debounce 之后的哨兵；等待条件而非猜固定 sleep 时长。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { reached = true }
        try waitUntil("旧回调应能排空") { reached }
    }
}
