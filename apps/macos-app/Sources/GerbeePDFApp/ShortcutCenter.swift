// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import AppKit
import Carbon.HIToolbox
import PDFCoreKit
import PDFConvertKit

// MARK: - 老板键：Carbon 全局热键（RegisterEventHotKey，免辅助功能权限、不改 Info.plist/entitlements）

/// 老板键（隐藏 / 显示窗口）全局热键注册器：只注册 1 个系统热键，冲突返回明确错误信息。
@MainActor
final class BossKeyHotKeyManager {
    /// 全局热键注册结果。
    enum RegisterResult: Equatable {
        case registered
        case occupied(String)
        case failed(String)

        var failureMessage: String? {
            switch self {
            case .registered: return nil
            case .occupied(let msg), .failed(let msg): return msg
            }
        }
    }

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var handlerUPP: EventHandlerUPP?
    /// 当前已注册的键位（用于避免重复注册 / 变更时先注销）。
    private(set) var registeredChord: CommandShortcut?
    var onPressed: (() -> Void)?

    private static let signature: OSType = 0x4750_4446 // 'GPDF'

    init() {}

    deinit {
        // 主线程对象；deinit 直接注销避免退出后遗留热键
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let handler = handlerRef { RemoveEventHandler(handler) }
    }

    /// 注册 / 更换老板键。先注销旧热键，再注册新热键；失败时保留失败信息供 UI 提示。
    @discardableResult
    func register(_ chord: CommandShortcut) -> RegisterResult {
        guard let info = ShortcutKeyCatalog.info(forKeyCode: chord.keyCode) else {
            return .failed("不支持的按键组合")
        }
        if let existing = registeredChord, existing.canonicalID == chord.canonicalID, hotKeyRef != nil {
            return .registered
        }
        unregister()
        ensureHandler()

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(UInt32(chord.keyCode),
                                         chord.modifiers.carbonModifiers,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        if status == OSStatus(eventHotKeyExistsErr) {
            // 被其他应用占用：保持未注册状态并给出明确提示
            return .occupied("「\(chord.displayString)」已被其他程序占用，请换一个组合（例如 ⌃⌥H）")
        }
        if status != noErr || ref == nil {
            return .failed("注册老板键失败（错误码 \(status)），请换一个组合")
        }
        hotKeyRef = ref
        registeredChord = chord
        _ = info
        return .registered
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        registeredChord = nil
    }

    fileprivate func handleHotKey(id: UInt32) {
        guard id == 1 else { return }
        onPressed?()
    }

    private func ensureHandler() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event,
                                        EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID),
                                        nil,
                                        MemoryLayout<EventHotKeyID>.size,
                                        nil,
                                        &hotKeyID)
            if err == noErr {
                let manager = Unmanaged<BossKeyHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    manager.handleHotKey(id: id)
                }
            }
            return noErr
        }
        handlerUPP = callback
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, userData, &handlerRef)
    }
}

// MARK: - 老板键窗口显隐状态机（AppKit）

/// 维护「老板键隐藏 / 显示」状态：隐藏时记录当时可见窗口，恢复时只恢复这些窗口，不复活已关闭窗口（M-08）。
@MainActor
final class WindowVisibilityController {
    static let shared = WindowVisibilityController()

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    private(set) var isBossKeyHidden = false
    private var hiddenWindows: [WeakWindow] = []

    /// 老板键切换：可见 → 隐藏；隐藏 / 最小化 → 恢复并激活。
    func toggle() {
        if isBossKeyHidden || appIsHiddenOrMinimized() {
            showMainWindow()
        } else {
            hideAll()
        }
    }

    func hideAll() {
        // 仅记录隐藏前真实可见且未最小化的非面板窗口，避免恢复时把已关闭的设置/主窗口拉回来
        hiddenWindows = NSApp.orderedWindows
            .filter { $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey && !($0 is NSPanel) }
            .map { WeakWindow(window: $0) }
        isBossKeyHidden = true
        NSApp.hide(nil)
    }

    func showMainWindow() {
        isBossKeyHidden = false
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        let targets = hiddenWindows.compactMap(\.window)
        hiddenWindows.removeAll()
        if !targets.isEmpty {
            // 倒序恢复，保持原前后 Z 序（targets[0] 为原最前窗口）
            for window in targets.reversed() {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.orderFront(nil)
            }
            targets.first?.makeKeyAndOrderFront(nil)
            return
        }
        // 兜底（外部最小化/隐藏触发恢复）：只恢复工作区中存活的窗口
        let liveWorkspaceWindows = WorkspaceCoordinator.shared.windows.compactMap(\.nsWindow)
        if let first = liveWorkspaceWindows.first {
            for w in liveWorkspaceWindows.reversed() {
                if w.isMiniaturized { w.deminiaturize(nil) }
                w.orderFront(nil)
            }
            first.makeKeyAndOrderFront(nil)
        } else {
            WorkspaceCoordinator.shared.restoreMainWindowIfNeeded()
        }
    }

    /// 系统事件同步：Dock 点击 / applicationDidUnhide 等外部恢复时清掉隐藏标记。
    func noteExternallyShown() {
        isBossKeyHidden = false
        hiddenWindows.removeAll()
    }

    private func appIsHiddenOrMinimized() -> Bool {
        if NSApp.isHidden { return true }
        let candidates = WorkspaceCoordinator.shared.windows.compactMap(\.nsWindow)
        if candidates.isEmpty { return false }
        return candidates.allSatisfy { $0.isMiniaturized || !$0.isVisible }
    }
}

// MARK: - 应用内快捷键中心（集中注册表 + 统一调度 + 老板键注册）

extension Notification.Name {
    static let gerbeeShortcutsChanged = Notification.Name("com.gerbee.GerbeePDF.shortcutsChanged")
    static let gerbeeOpenSettings = Notification.Name("com.gerbee.GerbeePDF.openSettings")
}

/// 快捷键唯一调度中心：
/// - 持有 `CommandShortcutStore`（UserDefaults 持久化，首次启动自动写入推荐预设）；
/// - 统一本地 keyDown 监听查表（`NSEvent.addLocalMonitorForEvents`），文本框内放行文本编辑键；
/// - 通过 `ShortcutExecutor` 执行对应动作；
/// - 管理老板键 Carbon 注册与隐藏/显示状态机。
@MainActor
final class ShortcutCenter: ObservableObject {
    static let shared = ShortcutCenter()

    let store: CommandShortcutStore
    let bossKeyManager = BossKeyHotKeyManager()
    let visibility = WindowVisibilityController.shared

    /// 变更计数（驱动设置页 / 菜单刷新）
    @Published private(set) var revision: Int = 0
    /// 老板键注册失败信息（被其他程序占用等），设置页展示。
    @Published private(set) var bossKeyStatusMessage: String?
    /// 默认注入的 UserDefaults（测试可替换，App 用 .standard）。
    private let defaults: UserDefaults

    private var keyMonitor: Any?
    private var didStart = false
    private var lastChangeAt: TimeInterval = 0

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Issue #32：首次使用（尚无任何保存配置）自动写入当前平台通用快捷键预设。
        self.store = CommandShortcutStore.load(from: defaults, applyDefaults: true)
        bossKeyManager.onPressed = { [weak self] in
            self?.visibility.toggle()
        }
    }

    // MARK: 启动 / 挂载

    /// App 启动（WorkspaceShellView.onAppear 或 AppDelegate）调用：安装统一本地监听并注册老板键。
    /// #30 多标签：不再绑定单个 AppState，动作执行时始终解析当前 key window 的活动标签。
    func start() {
        installLocalMonitorIfNeeded()
        reapplyBossKey()
        guard !didStart else { return }
        didStart = true
        // 保存后立即生效
        NotificationCenter.default.addObserver(forName: .gerbeeShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.reapplyBossKey()
                self?.refreshMenuKeyEquivalents()
            }
        }
        // 单一全局检查更新监听：避免每个窗口重复触发 updater.check()（M-03）
        NotificationCenter.default.addObserver(forName: .gerbeeCheckUpdate, object: nil, queue: .main) { _ in
            Task { @MainActor in
                AppEnvironment.shared.modalWindowID = WorkspaceCoordinator.shared.keyWindowModel.id
                UpdateChecker.shared.check()
            }
        }
    }

    /// 录制期间临时暂停 Carbon 老板键，避免按下原老板键时把应用隐藏（M-07）。
    func pauseBossKeyForRecording() {
        bossKeyManager.unregister()
    }

    /// 录制结束后恢复 Carbon 老板键。
    func resumeBossKeyAfterRecording() {
        reapplyBossKey()
    }

    /// 依据当前 store 重新注册 / 注销老板键并刷新状态。
    func reapplyBossKey() {
        guard let chord = store.bossKey else {
            bossKeyManager.unregister()
            bossKeyStatusMessage = nil
            return
        }
        let result = bossKeyManager.register(chord)
        bossKeyStatusMessage = result.failureMessage
    }

    // MARK: 修改绑定（统一入口，负责落盘与通知）

    @discardableResult
    func setBinding(_ chord: CommandShortcut, for id: CommandID, replaceConflicts: Bool = false) -> ShortcutMutationResult {
        let result = store.setBinding(chord, for: id, replaceConflicts: replaceConflicts)
        if result == .success {
            persistAndNotify()
            reapplyBossKey()
        }
        return result
    }

    func clearBinding(for id: CommandID) {
        store.clearBinding(for: id)
        persistAndNotify()
    }

    @discardableResult
    func setBossKey(_ chord: CommandShortcut?, replaceConflicts: Bool = false) -> ShortcutMutationResult {
        // 先备份旧快照：若 Carbon 注册被其他应用占用/失败，立即回滚，不覆盖旧可用老板键（M-07）
        let oldSnapshot = store.snapshot
        let result = store.setBossKey(chord, replaceConflicts: replaceConflicts)
        guard result == .success else { return result }
        if let chord {
            let reg = bossKeyManager.register(chord)
            if let failure = reg.failureMessage {
                store.restoreSnapshot(oldSnapshot)
                if let oldBossKey = oldSnapshot.bossKey { _ = bossKeyManager.register(oldBossKey) }
                bossKeyStatusMessage = failure
                return .invalid(reason: failure)
            }
        } else {
            bossKeyManager.unregister()
        }
        bossKeyStatusMessage = nil
        persistAndNotify()
        return .success
    }

    func clearBossKey() {
        store.clearBossKey()
        persistAndNotify()
        reapplyBossKey()
    }

    func resetAll() {
        store.resetAll()
        persistAndNotify()
        reapplyBossKey()
    }

    func applyRecommendedBindings() {
        store.applyRecommendedBindings()
        persistAndNotify()
        reapplyBossKey()
    }

    func displayString(for id: CommandID) -> String? {
        store.displayString(for: id)
    }

    /// Tooltip 用键位提示：未绑定时返回空串（不显示原硬编码键位）。
    func keyHint(for id: CommandID) -> String {
        guard let s = store.displayString(for: id) else { return "" }
        return "（\(s)）"
    }

    private func persistAndNotify() {
        store.save(to: defaults)
        revision += 1
        lastChangeAt = Date().timeIntervalSince1970
        NotificationCenter.default.post(name: .gerbeeShortcutsChanged, object: nil)
    }

    // MARK: 动作执行

    /// 执行动作（菜单 / 按钮 / 快捷键共用）。返回是否实际触发（上下文不满足时给出提示或忽略）。
    @discardableResult
    func perform(_ id: CommandID) -> Bool {
        guard let state = currentAppState() else { return ShortcutExecutor.performGlobal(id) }
        return ShortcutExecutor.perform(id, state: state)
    }

    private func currentAppState() -> AppState? {
        // #30 多标签：不再存在全局 AppState.shared，始终作用于当前 key window 的活动标签
        WorkspaceCoordinator.shared.activeState
    }

    /// 快捷键触发：无文档上下文时静默忽略（与按钮 disabled 逻辑一致）；文本输入框内放行文本编辑键。
    @discardableResult
    func performFromShortcut(_ id: CommandID) -> Bool {
        guard let state = currentAppState() else { return ShortcutExecutor.performGlobal(id) }
        let def = CommandRegistry.definition(for: id)
        if def?.requiresDocument == true, state.document == nil || state.needsPassword {
            return false
        }
        // 已在「更多」面板打开时：先关面板再延迟 0.35s 在原标签上执行目标工具（避免切标签串台，M-09）
        if state.showMetadataSheet, let def, def.morePanelOrder != nil || def.sheetFlag != nil || def.id == .moreClearMetadata {
            state.showMetadataSheet = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak state] in
                guard let state else { return }
                if let def = CommandRegistry.definition(for: id), def.requiresDocument,
                   state.document == nil || state.needsPassword { return }
                _ = ShortcutExecutor.perform(id, state: state)
            }
            return true
        }
        return ShortcutExecutor.perform(id, state: state)
    }

    // MARK: 本地 keyDown 监听（唯一本地调度通道）

    private func installLocalMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        // 与 ContentView 中的 local monitor 保持相同写法（Swift 5 模式；事件回调在主线程）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.handleLocalKeyDown(event)
            }
        }
    }

    /// 返回 nil 表示消费事件，返回 event 表示继续传递。
    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        // 录制控件激活时不拦截（录制控件自己处理按键）
        if ShortcutRecorderState.shared.isRecording { return event }
        // 仅处理带 ⌘/⌃/⌥ 的组合（功能键 F1–F12 可无修饰）
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: ShortcutModifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.shift) { mods.insert(.shift) }
        guard let chord = CommandShortcut(keyCode: event.keyCode, modifiers: mods) else { return event }
        guard let action = store.action(for: chord) else { return event }

        // 文本输入焦点：仅放行普通字符与文本编辑键；带 ⌘/⌃/⌥ 的组合（用户显式绑定的功能键）仍执行
        let hasNonShiftModifier = !mods.intersection([.command, .control, .option]).isEmpty
        if isTextInputFocused() {
            if !hasNonShiftModifier { return event }
            if isTextEditingChord(chord) {
                // 用户把功能键绑到了文本框标准编辑组合上时，优先文本框编辑（直接转发给 firstResponder，
                // 并消费事件，防止菜单 keyEquivalent 再触发一次功能动作）
                forwardTextEditingChord(chord)
                return nil
            }
            // 文本输入焦点：不触发功能动作，仅吞掉已绑定组合（防止菜单 keyEquivalent 误触发）
            return nil
        }
        // 无文档上下文：不执行也不吞键（交给系统默认处理）
        let activeState = currentAppState()
        if let def = CommandRegistry.definition(for: action), def.requiresDocument,
           activeState == nil || activeState?.document == nil || activeState?.needsPassword == true {
            return event
        }
        // Esc 等保留键已在录制阶段过滤，此处直接执行
        if performFromShortcut(action) {
            return nil
        }
        return event
    }

    private func isTextInputFocused() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is NSTextView { return true }
        if let view = responder as? NSView {
            return view.isKind(of: NSTextField.self) || view.enclosingScrollView?.documentView is NSTextView
        }
        return false
    }

    /// 把文本编辑组合直接转发给当前文本框（避免菜单 keyEquivalent 误触发功能动作）。
    /// 注意：NSTextView.responds(to: undo:/redo:) 返回 false，撤销/重做必须直接走 undoManager（M-02）。
    private func forwardTextEditingChord(_ chord: CommandShortcut) {
        guard let responder = NSApp.keyWindow?.firstResponder else { return }
        let key = chord.key.uppercased()
        let mods = chord.modifiers
        if mods == [.command] && key == "Z" {
            if let tv = responder as? NSTextView, let um = tv.undoManager {
                if um.canUndo { um.undo() }
                return
            }
            NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
            return
        }
        if (mods == [.command, .shift] && key == "Z") || (mods == [.command] && key == "Y") {
            if let tv = responder as? NSTextView, let um = tv.undoManager {
                if um.canRedo { um.redo() }
                return
            }
            NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
            return
        }
        let selector: Selector?
        if mods == [.command] {
            switch key {
            case "A": selector = #selector(NSText.selectAll(_:))
            case "C": selector = #selector(NSText.copy(_:))
            case "V": selector = #selector(NSText.paste(_:))
            case "X": selector = #selector(NSText.cut(_:))
            case "LEFT": selector = #selector(NSResponder.moveToBeginningOfLine(_:))
            case "RIGHT": selector = #selector(NSResponder.moveToEndOfLine(_:))
            case "UP": selector = #selector(NSResponder.moveToBeginningOfParagraph(_:))
            case "DOWN": selector = #selector(NSResponder.moveToEndOfParagraph(_:))
            default: selector = nil
            }
        } else if mods == [.command, .shift] {
            switch key {
            case "V": selector = NSSelectorFromString("pasteAsPlainText:")
            default: selector = nil
            }
        } else {
            selector = nil
        }
        guard let selector else { return }
        if responder.responds(to: selector) {
            NSApp.sendAction(selector, to: responder, from: self)
        } else {
            NSApp.sendAction(selector, to: nil, from: self)
        }
    }

    /// 文本输入框自身的标准编辑组合（⌘A/C/V/X/Z/⇧⌘Z/⌘Y 等）：即使与自定义动作绑定相同，也优先文本编辑。
    private func isTextEditingChord(_ chord: CommandShortcut) -> Bool {
        let key = chord.key.uppercased()
        let mods = chord.modifiers
        // 无 ⌘/⌃/⌥ 的纯 Shift 编辑（不应在此路径）
        if mods == [.command] && ["A", "C", "V", "X", "Z", "Y"].contains(key) { return true }
        if mods == [.command, .shift] && ["Z", "V"].contains(key) { return true }
        if mods == [.command] && ["LEFT", "RIGHT", "UP", "DOWN"].contains(key) { return true }
        return false
    }

    /// 同步菜单栏显示的快捷键（按当前绑定；未绑定 → 清空菜单键位）。
    func refreshMenuKeyEquivalents() {
        AppDelegate.refreshMenuShortcuts()
    }

    /// App 退出前卸载本地监听。
    func stop() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        bossKeyManager.unregister()
    }
}

// MARK: - 设置窗口唤起（SwiftUI Settings 场景优先，sheet 兜底）

@MainActor
enum SettingsPresenter {
    /// 打开设置窗口（菜单 / 工具栏 / 快捷键统一入口）：默认定位到「快捷键」Tab 并弹出设置面板（M-14），也可指定 Tab（如 "appearance"）。
    static func open(tab: String = "shortcuts") {
        AppEnvironment.shared.requestedSettingsTab = tab
        NotificationCenter.default.post(name: .gerbeeOpenSettings, object: tab)
        AppEnvironment.shared.present(\.showSettings)
    }
}

// MARK: - 动作执行器（CommandID → AppState 现有动作）

@MainActor
enum ShortcutExecutor {
    /// 无活动标签（主窗口空态）时仍可执行的应用级动作（不依赖具体文档标签，M-04）。
    static func performGlobal(_ id: CommandID) -> Bool {
        switch id {
        case .fileOpen:
            OpenPanel.openDocuments(for: nil)
            return true
        case .fileImportDocument:
            AppEnvironment.shared.present(\.showImportSheet)
            return true
        case .fileBatchPrint:
            AppEnvironment.shared.present(\.showBatchPrintSheet)
            return true
        case .fileMerge:
            AppEnvironment.shared.present(\.showMergeSheet)
            return true
        case .fileRename:
            AppEnvironment.shared.present(\.showRenameSheet)
            return true
        case .fileRepair:
            AppEnvironment.shared.present(\.showRepairSheet)
            return true
        case .appBatchWorkflow:
            AppEnvironment.shared.present(\.showWorkflowBatchSheet)
            return true
        case .appSettings:
            SettingsPresenter.open()
            return true
        case .appAbout:
            AppEnvironment.shared.present(\.showAbout)
            return true
        case .appCheckUpdate:
            NotificationCenter.default.post(name: .gerbeeCheckUpdate, object: nil)
            return true
        case .appFinderMenu:
            AppEnvironment.shared.present(\.showFinderGuide)
            return true
        default:
            return false
        }
    }

    static func perform(_ id: CommandID, state: AppState) -> Bool {
        switch id {
        case .fileOpen:
            OpenPanel.openDocuments(for: state.windowModel)
        case .fileMerge:
            state.showMergeSheet = true
        case .fileRename:
            state.showRenameSheet = true
        case .fileSplit:
            guard state.document != nil else { return false }
            state.showSplitSheet = true
        case .fileExportImages:
            guard state.document != nil else { return false }
            state.showExportImagesSheet = true
        case .fileCompress:
            guard state.document != nil else { return false }
            state.showCompressSheet = true
        case .fileSave:
            guard state.document != nil, !state.needsPassword else { return false }
            state.saveDocument()
        case .fileSaveAs:
            guard state.document != nil, !state.needsPassword else { return false }
            state.saveDocumentAs()
        case .filePrint:
            guard state.document != nil else { return false }
            PrintService.Console.shared.printCurrentDocument(nil, state: state)
        case .fileBatchPrint:
            state.showBatchPrintSheet = true
        case .fileImportDocument:
            if state.document != nil { state.showImportSheet = true }
            else { AppEnvironment.shared.present(\.showImportSheet) }
        case .fileRepair:
            state.showRepairSheet = true

        case .editUndo:
            state.performUndoCommand()
        case .editRedo:
            state.performRedoCommand()
        case .editTextToggle:
            guard state.document != nil else { return false }
            if state.isRichMediaMode {
                guard state.confirmLeaveRichMediaModeIfNeeded() else { return false }
            }
            state.isSelectionMode = false
            state.isTextEditMode.toggle()
        case .richMediaToggle:
            guard state.document != nil else { return false }
            if state.isRichMediaMode {
                return state.confirmLeaveRichMediaModeIfNeeded()
            }
            state.isSelectionMode = false
            state.isTextEditMode = false
            state.isRichMediaMode = true
            state.richMediaActiveTool = .select

        case .pageOrganizerMode:
            guard state.document != nil else { return false }
            if state.isRichMediaMode {
                guard state.confirmLeaveRichMediaModeIfNeeded() else { return false }
            }
            state.isSelectionMode = true
            state.isTextEditMode = false
        case .viewReaderMode:
            if state.isRichMediaMode {
                guard state.confirmLeaveRichMediaModeIfNeeded() else { return false }
            }
            state.isSelectionMode = false
            state.isTextEditMode = false
        case .pageSelectAll:
            guard state.document != nil else { return false }
            state.selectAllPages()
        case .pageClearSelection:
            state.clearSelection()
        case .pageRotate90:
            guard state.document != nil else { return false }
            PageOrganizer.rotate(pages: state.effectiveSelection, degrees: 90, state: state)
        case .pageExtract:
            guard state.document != nil else { return false }
            PageOrganizer.extract(pages: state.effectiveSelection, state: state)
        case .pageDelete:
            guard let doc = state.document else { return false }
            let targets = state.effectiveSelection
            guard doc.pageCount > 1, targets.count < doc.pageCount else { return false }
            PageOrganizer.delete(pages: targets, state: state)
        case .pagePrev:
            guard let doc = state.document, doc.pageCount > 0 else { return false }
            let target = max(0, state.currentPageIndex - 1)
            state.currentPageIndex = target
            state.notifications.post(name: .gerbeeJumpToPage, object: target)
        case .pageNext:
            guard let doc = state.document, doc.pageCount > 0 else { return false }
            let target = min(doc.pageCount - 1, state.currentPageIndex + 1)
            state.currentPageIndex = target
            state.notifications.post(name: .gerbeeJumpToPage, object: target)
        case .viewZoomIn:
            guard state.document != nil else { return false }
            state.zoomIn()
        case .viewZoomOut:
            guard state.document != nil else { return false }
            state.zoomOut()
        case .viewZoomActual:
            guard state.document != nil else { return false }
            state.zoomActualSize()
        case .viewZoomFitPage:
            guard state.document != nil else { return false }
            state.zoomFitPage()
        case .viewZoomFitWidth:
            guard state.document != nil else { return false }
            state.zoomFitWidth()
        case .viewToggleHandPan:
            state.isHandPanTool.toggle()
        case .viewCycleDisplayMode:
            let env = AppEnvironment.shared
            let all = GerbeePDFDisplayMode.allCases
            if let idx = all.firstIndex(of: env.pdfDisplayMode) {
                env.pdfDisplayMode = all[(idx + 1) % all.count]
            } else {
                env.pdfDisplayMode = .original
            }
        case .viewSearchNext:
            guard !state.searchHits.isEmpty else { return false }
            state.stepSearchHit(1)
        case .viewSearchPrev:
            guard !state.searchHits.isEmpty else { return false }
            state.stepSearchHit(-1)
        case .viewSearchClear:
            state.searchQuery = ""
            state.searchHits = []
            state.activeSearchHit = nil

        // MARK: 工具 · 批注 / 表单 / 印章
        case .moreAnnotation:
            guard state.document != nil else { return false }
            state.showAnnotationPanel = true
        case .moreFormsAndStamp:
            guard state.document != nil else { return false }
            state.showFormSheet = true
        case .moreWatermark:
            guard state.document != nil else { return false }
            state.showWatermarkSheet = true
        case .moreHeaderFooter:
            guard state.document != nil else { return false }
            state.showHeaderFooterSheet = true
        case .moreBookmark:
            guard state.document != nil else { return false }
            state.showBookmarkSheet = true
        case .moreFlatten:
            guard state.document != nil else { return false }
            state.showFlattenSheet = true

        // MARK: 工具 · 页面版面
        case .moreCrop:
            guard state.document != nil else { return false }
            state.showCropSheet = true
        case .morePageSize:
            guard state.document != nil else { return false }
            state.showPageSizeSheet = true
        case .moreNUp:
            guard state.document != nil else { return false }
            state.showNUpSheet = true
        case .moreBooklet:
            guard state.document != nil else { return false }
            state.showBookletSheet = true
        case .morePoster:
            guard state.document != nil else { return false }
            state.showPosterSheet = true
        case .moreHalve:
            guard state.document != nil else { return false }
            state.showHalveSheet = true
        case .moreColor:
            guard state.document != nil else { return false }
            state.showColorSheet = true
        case .morePrepressChain:
            guard state.document != nil else { return false }
            state.showPrepressChainSheet = true

        // MARK: 工具 · 安全与隐私
        case .moreEncryptDecrypt:
            guard state.document != nil else { return false }
            state.showEncryptSheet = true
        case .moreRedact:
            guard state.document != nil else { return false }
            state.showRedactSheet = true
        case .moreClearMetadata:
            guard state.documentURL != nil else { return false }
            MetadataActions.runClearMetadata(state)
        case .moreEditMetadata:
            guard state.document != nil else { return false }
            state.showEditMetadataSheet = true
        case .moreOcr:
            guard state.document != nil else { return false }
            state.showOCRCSheet = true

        // MARK: 工具 · 转换、提取与批量
        case .moreExportWord:
            guard state.document != nil else { return false }
            state.showWordExportSheet = true
        case .moreExtractImages:
            guard state.document != nil else { return false }
            state.showExtractImagesSheet = true
        case .moreVolume:
            guard state.document != nil else { return false }
            state.showVolumeSheet = true
        case .moreInterleave:
            guard state.document != nil else { return false }
            state.showInterleaveSheet = true
        case .moreMarkdownExport:
            guard state.document != nil else { return false }
            state.showMarkdownExportSheet = true
        case .moreBleed:
            guard state.document != nil else { return false }
            state.showBleedSheet = true
        case .moreStraddleSeal:
            guard state.document != nil else { return false }
            state.showStraddleSealSheet = true
        case .moreBatchStamp:
            guard state.document != nil else { return false }
            state.showBatchStampSheet = true
        case .moreStructuredData:
            guard state.document != nil else { return false }
            state.showStructuredDataSheet = true
        case .moreInvoicePack:
            guard state.document != nil else { return false }
            state.showInvoicePackSheet = true
        case .moreRenameFromList:
            guard state.document != nil else { return false }
            state.showRenameFromListSheet = true
        case .moreOutline:
            guard state.document != nil else { return false }
            state.showOutlineSheet = true
        case .moreSignature:
            guard state.document != nil else { return false }
            state.showSignatureSheet = true
        case .moreWorkflowLegacy:
            guard state.document != nil else { return false }
            state.showWorkflowSheet = true

        // MARK: 应用
        case .appSettings:
            SettingsPresenter.open()
        case .appAbout:
            AppEnvironment.shared.present(\.showAbout)
        case .appCheckUpdate:
            NotificationCenter.default.post(name: .gerbeeCheckUpdate, object: nil)
        case .appFinderMenu:
            AppEnvironment.shared.present(\.showFinderGuide)
        case .appAiAssistant:
            guard state.document != nil else { return false }
            state.showAIAssistantSheet = true
        case .appBatchWorkflow:
            state.showWorkflowBatchSheet = true
        case .appCompare:
            guard state.document != nil else { return false }
            state.showCompareSheet = true
        case .appMoreTools:
            guard state.document != nil else { return false }
            state.showMetadataSheet = true
        }
        return true
    }
}

extension Notification.Name {
    static let gerbeeCheckUpdate = Notification.Name("com.gerbee.GerbeePDF.checkUpdate")
}

@MainActor
enum MetadataActions {
    /// 清理元数据（「更多」按钮 / 快捷键共用）：在当前页上下文执行并标记未保存，复用既有撤销栈。
    static func runClearMetadata(_ st: AppState) {
        guard let url = st.documentURL else { return }
        let out = st.makeWorkingSnapshotURL(prefix: "cleanmeta")
        let password = st.currentPassword
        let page = st.currentPageIndex
        st.runTask("正在清理元数据…", onSuccess: { _ in
            Task { @MainActor in
                st.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "清理元数据",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.clearMetadata(url: url, outputURL: out, password: password)
            progress(1)
            return "元数据已清理（⌘Z 撤销，⌘S 保存）"
        }
    }
}


// MARK: - 菜单栏键位显示（AppKit 运行时同步）

extension AppDelegate {
    /// 菜单项标题 → CommandID 映射（按前缀/精确匹配；只处理本应用自定义的功能菜单项）。
    private static let menuTitleMap: [(title: String, id: CommandID, prefix: Bool)] = [
        ("打开…", .fileOpen, false),
        ("合并…", .fileMerge, false),
        ("拆分…", .fileSplit, false),
        ("保存", .fileSave, false),
        ("另存为…", .fileSaveAs, false),
        ("撤销", .editUndo, true),
        ("重做", .editRedo, true),
        ("检查更新…", .appCheckUpdate, false),
        ("设置…", .appSettings, false),
        ("打印…", .filePrint, false),
        ("批量打印…", .fileBatchPrint, false),
        ("导入文档并转为 PDF…", .fileImportDocument, false),
        ("AI 助手…", .appAiAssistant, false),
        ("批量工作流…", .appBatchWorkflow, false),
        ("对比两个 PDF…", .appCompare, false),
        ("修复 PDF…", .fileRepair, false),
        ("下一个匹配", .viewSearchNext, false),
        ("上一个匹配", .viewSearchPrev, false),
        ("批注…", .moreAnnotation, false),
        ("更多工具…", .appMoreTools, false),
        ("放大", .viewZoomIn, false),
        ("缩小", .viewZoomOut, false),
        ("实际大小（100%）", .viewZoomActual, false),
        ("适合窗口", .viewZoomFitPage, false),
        ("适合宽度", .viewZoomFitWidth, false),
        ("上一页", .pagePrev, false),
        ("下一页", .pageNext, false),
        ("组织页面", .pageOrganizerMode, false),
        ("编辑 PDF 文字", .editTextToggle, false),
        ("退出文字编辑", .editTextToggle, false),
        ("富媒体（视频 / 声音 / 3D / 按钮）", .richMediaToggle, false),
        ("退出富媒体", .richMediaToggle, false),
    ]

    /// 在 SwiftUI 重建菜单后补写 keyEquivalent（显示当前绑定，默认空则清空）。
    /// 实际触发由 ShortcutCenter 的本地 keyDown 查表统一处理，不会双触发。
    @MainActor
    static func refreshMenuShortcuts() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let store = ShortcutCenter.shared.store
        var stack: [NSMenuItem] = []
        for item in mainMenu.items { stack.append(item) }
        while let item = stack.popLast() {
            if let submenu = item.submenu {
                for sub in submenu.items { stack.append(sub) }
            }
            let title = item.title
            guard !title.isEmpty else { continue }
            guard let match = menuTitleMap.first(where: { $0.prefix ? title.hasPrefix($0.title) : title == $0.title }) else { continue }
            if let chord = store.binding(for: match.id), let key = menuKeyEquivalent(for: chord) {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = menuModifierMask(for: chord.modifiers)
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }

    private static func menuModifierMask(for mods: ShortcutModifiers) -> NSEvent.ModifierFlags {
        var out: NSEvent.ModifierFlags = []
        if mods.contains(.command) { out.insert(.command) }
        if mods.contains(.control) { out.insert(.control) }
        if mods.contains(.option) { out.insert(.option) }
        if mods.contains(.shift) { out.insert(.shift) }
        return out
    }

    private static func menuKeyEquivalent(for chord: CommandShortcut) -> String? {
        switch chord.key {
        case "Return": return "\r"
        case "Tab": return "\t"
        case "Space": return " "
        case "Escape": return "\u{1b}"
        case "Delete": return "\u{8}"
        case "ForwardDelete": return "\u{7f}"
        case "Left": return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case "Right": return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case "Up": return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case "Down": return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case "Home": return String(UnicodeScalar(NSHomeFunctionKey)!)
        case "End": return String(UnicodeScalar(NSEndFunctionKey)!)
        case "PageUp": return String(UnicodeScalar(NSPageUpFunctionKey)!)
        case "PageDown": return String(UnicodeScalar(NSPageDownFunctionKey)!)
        default:
            return chord.key.count == 1 ? chord.key.lowercased() : nil
        }
    }
}
