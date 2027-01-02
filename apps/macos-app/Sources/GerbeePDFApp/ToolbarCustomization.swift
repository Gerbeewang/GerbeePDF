// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import AppKit
import SwiftUI
import PDFCoreKit

// MARK: - #37 macOS 自定义工具栏：纯数据模型与持久化

/// 工具栏位置项：已有命令动作、搜索框、固定间距或弹性间距。
public enum ToolbarSlotItem: Equatable, Hashable, Sendable {
    case command(CommandID)
    case search
    case space
    case flexibleSpace

    public var persistenceKey: String {
        switch self {
        case .command(let id): return id.rawValue
        case .search: return "toolbar.search"
        case .space: return "toolbar.space"
        case .flexibleSpace: return "toolbar.flexibleSpace"
        }
    }

    public var title: String {
        switch self {
        case .command(let id): return CommandRegistry.title(for: id)
        case .search: return "搜索框"
        case .space: return "固定间距"
        case .flexibleSpace: return "弹性间距"
        }
    }

    public var iconName: String {
        switch self {
        case .command(let id): return ToolbarCatalog.iconName(for: id)
        case .search: return "magnifyingglass"
        case .space: return "arrow.left.and.right"
        case .flexibleSpace: return "arrow.left.and.right.square"
        }
    }

    public var isSpace: Bool {
        switch self {
        case .space, .flexibleSpace: return true
        default: return false
        }
    }

    public var allowsMultipleInstances: Bool { isSpace }

    public var commandID: CommandID? {
        if case .command(let id) = self { return id }
        return nil
    }

    /// 显式简单 JSON 编解码，避免枚举自动编码格式升级产生兼容问题。
    public func encodedObject() -> [String: String] {
        switch self {
        case .command(let id): return ["kind": "command", "value": id.rawValue]
        case .search: return ["kind": "search"]
        case .space: return ["kind": "space"]
        case .flexibleSpace: return ["kind": "flexibleSpace"]
        }
    }

    public static func decode(from obj: [String: String]) -> ToolbarSlotItem? {
        switch obj["kind"] {
        case "command":
            guard let raw = obj["value"], let id = CommandID(rawValue: raw) else { return nil }
            return .command(id)
        case "search": return .search
        case "space": return .space
        case "flexibleSpace": return .flexibleSpace
        default: return nil
        }
    }
}

/// 工具栏「可用工具」分类目录。
public enum ToolbarCategory: String, CaseIterable, Sendable {
    case fileAndEdit = "文件与编辑"
    case viewAndNavigation = "视图与导航"
    case documentTools = "文档工具"
    case aiAndApp = "AI 与应用"

    public var items: [ToolbarSlotItem] {
        switch self {
        case .fileAndEdit:
            return [
                .command(.fileOpen), .command(.fileSave), .command(.fileSaveAs), .command(.filePrint),
                .command(.editUndo), .command(.editRedo), .command(.editTextToggle), .command(.richMediaToggle),
                .command(.moreAnnotation), .command(.moreFormsAndStamp), .command(.moreWatermark), .command(.moreHeaderFooter),
            ]
        case .viewAndNavigation:
            return [
                .search, .command(.pagePrev), .command(.pageNext), .command(.viewZoomIn), .command(.viewZoomOut),
                .command(.viewZoomActual), .command(.viewZoomFitPage), .command(.viewZoomFitWidth),
                .command(.viewToggleHandPan), .command(.viewCycleDisplayMode), .command(.pageOrganizerMode), .command(.viewReaderMode),
            ]
        case .documentTools:
            return [
                .command(.moreOcr), .command(.fileCompress), .command(.fileSplit), .command(.fileMerge),
                .command(.fileExportImages), .command(.fileBatchPrint), .command(.moreCrop), .command(.pageRotate90),
                .command(.moreEncryptDecrypt), .command(.moreRedact), .command(.moreBookmark), .command(.moreExportWord),
            ]
        case .aiAndApp:
            return [
                .command(.appAiAssistant), .command(.appCompare), .command(.fileImportDocument), .command(.fileRepair),
                .command(.appBatchWorkflow), .command(.appSettings), .command(.appCheckUpdate), .command(.appFinderMenu),
                .command(.appAbout), .command(.appMoreTools),
            ]
        }
    }
}

/// 工具栏目录、布局规范化与插入/移动/启用状态规则（纯函数，供单测直接验证）。
public enum ToolbarCatalog {
    public static func iconName(for id: CommandID) -> String {
        if let custom = customIcons[id] { return custom }
        if let icon = CommandRegistry.definition(for: id)?.icon { return icon }
        return fallbackIcons[id] ?? "circle.grid.3x3"
    }

    private static let customIcons: [CommandID: String] = [
        .fileOpen: "folder", .fileSave: "square.and.arrow.down", .fileSaveAs: "square.and.arrow.down.on.square",
        .filePrint: "printer", .editUndo: "arrow.uturn.backward", .editRedo: "arrow.uturn.forward",
        .editTextToggle: "character.cursor.ibeam", .moreOcr: "text.viewfinder", .appMoreTools: "ellipsis.circle",
        .appSettings: "gearshape", .appAbout: "info.circle", .appFinderMenu: "contextualmenu.and.cursorarrow",
        .appCheckUpdate: "arrow.triangle.2.circlepath", .pagePrev: "chevron.left", .pageNext: "chevron.right",
        .viewZoomIn: "plus.magnifyingglass", .viewZoomOut: "minus.magnifyingglass",
        .viewZoomActual: "textformat.size", .viewZoomFitPage: "rectangle",
        .viewZoomFitWidth: "arrow.left.and.right", .viewToggleHandPan: "hand.raised",
        .viewCycleDisplayMode: "eye", .pageOrganizerMode: "square.grid.2x2", .viewReaderMode: "doc.text",
        .richMediaToggle: "film.stack", .fileSplit: "scissors", .fileMerge: "square.stack.3d.up",
        .fileExportImages: "photo.on.rectangle", .fileCompress: "arrow.down.right.and.arrow.up.left",
        .fileBatchPrint: "printer.filled.and.paper", .fileImportDocument: "doc.badge.plus",
        .fileRepair: "wrench.and.screwdriver", .appCompare: "arrow.left.arrow.right",
        .moreFormsAndStamp: "signature", .moreHeaderFooter: "textformat.size", .appAiAssistant: "sparkles",
        .appBatchWorkflow: "gearshape.2",
    ]

    private static let fallbackIcons: [CommandID: String] = [
        .appBatchWorkflow: "gearshape.2",
    ]

    /// 默认工具栏布局（精简留白，让两侧弹性间距在标准窗口宽度下清晰推开左/中/右三组工具）。
    public static var defaultLayout: [ToolbarSlotItem] {
        [
            .command(.fileOpen), .command(.fileSave), .command(.editUndo), .command(.editRedo),
            .flexibleSpace,
            .command(.editTextToggle), .command(.moreAnnotation), .command(.moreOcr), .command(.filePrint),
            .flexibleSpace,
            .command(.appMoreTools), .search,
        ]
    }

    /// 所有可放入工具栏的候选池（分类网格去重）。
    public static var allAllowedCommandIDs: [CommandID] {
        var seen = Set<CommandID>()
        var result: [CommandID] = []
        for cat in ToolbarCategory.allCases {
            for item in cat.items {
                if case .command(let id) = item, !seen.contains(id) {
                    seen.insert(id)
                    result.append(id)
                }
            }
        }
        return result
    }

    /// 规范化布局：剔除非法命令与重复的非间距项（命令/搜索框）；
    /// 完整保留用户在任意位置（包括首位、中间、末位）放置的固定间距与弹性间距，支持居中/靠右对齐排布。
    public static func normalize(_ items: [ToolbarSlotItem]) -> [ToolbarSlotItem] {
        var seenUnique = Set<String>()
        var result: [ToolbarSlotItem] = []
        for item in items {
            if let cmd = item.commandID, !allAllowedCommandIDs.contains(cmd) {
                continue
            }
            if item.allowsMultipleInstances {
                result.append(item)
                continue
            }
            let key = item.persistenceKey
            guard !seenUnique.contains(key) else { continue }
            seenUnique.insert(key)
            result.append(item)
        }
        return result
    }

    /// 插入一项：非间距项已存在时不重复插入并返回 false；间距项允许在任意位置重复插入。
    @discardableResult
    public static func insert(_ item: ToolbarSlotItem, into items: inout [ToolbarSlotItem], at index: Int) -> Bool {
        if !item.allowsMultipleInstances, items.contains(where: { $0.persistenceKey == item.persistenceKey }) {
            return false
        }
        let idx = max(0, min(index, items.count))
        items.insert(item, at: idx)
        return true
    }

    /// 移除指定非间距项。
    public static func removeAll(of item: ToolbarSlotItem, from items: inout [ToolbarSlotItem]) {
        items.removeAll { $0.persistenceKey == item.persistenceKey }
    }

    /// 拖拽移动（fromOffsets 与 toOffset 采用 SwiftUI onMove 语义：toOffset 为移除前坐标系）。
    public static func move(in items: inout [ToolbarSlotItem], fromOffsets: IndexSet, toOffset: Int) {
        let moving = fromOffsets.sorted().compactMap { items.indices.contains($0) ? items[$0] : nil }
        for idx in fromOffsets.sorted(by: >) where items.indices.contains(idx) {
            items.remove(at: idx)
        }
        let removedBefore = fromOffsets.filter { $0 < toOffset }.count
        let adjusted = max(0, min(items.count, toOffset - removedBefore))
        for (offset, item) in moving.enumerated() {
            items.insert(item, at: adjusted + offset)
        }
    }

    public static func isEnabled(_ item: ToolbarSlotItem, hasDocument: Bool, needsPassword: Bool, canUndo: Bool, canRedo: Bool) -> Bool {
        let docReady = hasDocument && !needsPassword
        switch item {
        case .search:
            return docReady
        case .space, .flexibleSpace:
            return true
        case .command(let id):
            if let def = CommandRegistry.definition(for: id), def.requiresDocument, !docReady {
                return false
            }
            switch id {
            case .editUndo: return docReady && canUndo
            case .editRedo: return docReady && canRedo
            case .fileSave, .fileSaveAs: return docReady
            default: return true
            }
        }
    }

    public static func tooltip(for item: ToolbarSlotItem, shortcutHint: (CommandID) -> String) -> String {
        switch item {
        case .command(let id):
            let detail = CommandRegistry.definition(for: id)?.detail ?? CommandRegistry.title(for: id)
            return detail + shortcutHint(id)
        case .search: return "搜索文档内容"
        case .space: return "固定间距"
        case .flexibleSpace: return "弹性间距（自动推开两侧工具）"
        }
    }
}

/// 布局与显示模式持久化存储。
public final class ToolbarLayoutStore: @unchecked Sendable {
    public static let shared = ToolbarLayoutStore()
    public static let defaultsKey = "GerbeePDFToolbarLayoutV1"
    public static let displayModeKey = "GerbeePDFToolbarDisplayModeV1"

    public init() {}

    public func load() -> [ToolbarSlotItem] {
        guard let raw = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [[String: String]] else {
            return ToolbarCatalog.defaultLayout
        }
        return ToolbarCatalog.normalize(raw.compactMap { ToolbarSlotItem.decode(from: $0) })
    }

    public func save(_ items: [ToolbarSlotItem], notify: Bool = true) {
        let normalized = ToolbarCatalog.normalize(items)
        UserDefaults.standard.set(normalized.map { $0.encodedObject() }, forKey: Self.defaultsKey)
        if notify {
            NotificationCenter.default.post(name: .gerbeeToolbarLayoutChanged, object: normalized)
        }
    }

    /// 清空自定义配置，恢复为出厂默认布局。
    public func resetToDefault(notify: Bool = true) {
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        if notify {
            NotificationCenter.default.post(name: .gerbeeToolbarLayoutChanged, object: ToolbarCatalog.defaultLayout)
        }
    }

    public var displayMode: NSToolbar.DisplayMode {
        get {
            let raw = UserDefaults.standard.integer(forKey: Self.displayModeKey)
            if raw == NSToolbar.DisplayMode.iconAndLabel.rawValue { return .iconAndLabel }
            if raw == NSToolbar.DisplayMode.labelOnly.rawValue { return .labelOnly }
            return .iconOnly
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.displayModeKey)
        }
    }
}

public extension Notification.Name {
    static let gerbeeToolbarLayoutChanged = Notification.Name("com.gerbee.gerbeepdf.toolbarLayoutChanged")
}

// MARK: - 原生工具栏标识映射

/// 原生 NSToolbar 的纯映射与插槽转换工具（供单测与运行期共用）。
enum ToolbarItemMapping {
    static let commandPrefix = "gerbee.cmd."

    static func identifier(for id: CommandID) -> NSToolbarItem.Identifier {
        NSToolbarItem.Identifier(commandPrefix + id.rawValue)
    }

    static func commandID(from identifier: NSToolbarItem.Identifier) -> CommandID? {
        let raw = identifier.rawValue
        guard raw.hasPrefix(commandPrefix) else { return nil }
        return CommandID(rawValue: String(raw.dropFirst(commandPrefix.count)))
    }

    static func slot(from identifier: NSToolbarItem.Identifier, searchID: NSToolbarItem.Identifier) -> ToolbarSlotItem? {
        if identifier == .space { return .space }
        if identifier == .flexibleSpace { return .flexibleSpace }
        if identifier == searchID { return .search }
        if let cmd = commandID(from: identifier) { return .command(cmd) }
        return nil
    }
}

private extension ToolbarSlotItem {
    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        switch self {
        case .space: return .space
        case .flexibleSpace: return .flexibleSpace
        case .search: return GerbeeToolbarAttachment.searchItemIdentifier
        case .command(let cmd): return ToolbarItemMapping.identifier(for: cmd)
        }
    }
}

// MARK: - 原生 NSToolbarDelegate（纯 AppKit 实现，100% 兼容原生定制面板拖拽）

private final class GerbeeNativeToolbarDelegate: NSObject, NSToolbarDelegate {
    weak var owner: GerbeeToolbarAttachment?

    init(owner: GerbeeToolbarAttachment) {
        self.owner = owner
        super.init()
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let owner else { return nil }
        // .space / .flexibleSpace 返回 nil，由 AppKit 原生创建并允许在工具栏与定制面板中无限次拖入与伸缩
        if itemIdentifier == .space || itemIdentifier == .flexibleSpace {
            return nil
        }
        return owner.makeToolbarItem(for: itemIdentifier, in: toolbar, willBeInsertedIntoToolbar: flag)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        owner?.allowedToolbarItemIdentifiers() ?? []
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        owner?.defaultToolbarItemIdentifiers() ?? []
    }

    func toolbarWillAddItem(_ notification: Notification) {
        owner?.handleNativeToolbarMutation()
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        owner?.handleNativeToolbarMutation()
    }
}

// MARK: - 每个窗口的原生工具栏附加控制器

@MainActor
final class GerbeeToolbarAttachment: NSObject, NSToolbarItemValidation, NSMenuItemValidation {
    nonisolated static let searchItemIdentifier = NSToolbarItem.Identifier("gerbee.search")
    nonisolated static let sidebarToggleIdentifier = NSToolbarItem.Identifier("gerbee.sidebar.toggle")
    nonisolated static let updateBadgeIdentifier = NSToolbarItem.Identifier("gerbee.update.badge")
    nonisolated static let allowedExtraIdentifiers: [NSToolbarItem.Identifier] = [
        .space, .flexibleSpace, sidebarToggleIdentifier, searchItemIdentifier, updateBadgeIdentifier
    ]

    weak var window: NSWindow?
    weak private(set) var toolbar: NSToolbar?
    private var toolbarDelegate: GerbeeNativeToolbarDelegate?
    private weak var searchField: NSSearchField?
    private weak var searchToolbarItem: NSSearchToolbarItem?

    var items: [ToolbarSlotItem] {
        get { _items }
        set {
            _items = ToolbarCatalog.normalize(newValue)
            applyLayout()
        }
    }
    private var _items: [ToolbarSlotItem]
    private var observers: [NSObjectProtocol] = []
    private var stateTimer: Timer?
    private var isApplyingLayout = false
    private var pendingSyncWorkItem: DispatchWorkItem?
    private var pendingCallbackGeneration: UInt = 0
    private var isDetached = false
    private var ignoreNativeSyncUntil = Date.distantPast
    private var lastKnownDisplayMode: NSToolbar.DisplayMode = .iconOnly
    private var isOpeningCustomizationPalette = false
    /// 只持有本次打开的 sheet；关闭后仍保留身份直到会话收尾，绝不改动后来挂载的其他 sheet。
    private var customizationSheet: NSWindow?
    private var hasRequestedPaletteEnd = false
    /// 避免跨窗口广播通知导致发出者自己重复重刷。
    private var isBroadcastingChange = false
    /// 打开原生定制面板前的布局与显示模式快照（供点击「取消」或按 Esc 无痕还原）。
    private var snapshotBeforeCustomization: [ToolbarSlotItem]?
    private var displayModeBeforeCustomization: NSToolbar.DisplayMode?
    private var customizationCancelledByUser = false
    private var customizationEscapeMonitor: Any?
    private weak var injectedCancelButton: NSButton?

    init(window: NSWindow, toolbar: NSToolbar) {
        self.window = window
        self.toolbar = toolbar
        self._items = ToolbarLayoutStore.shared.load()
        super.init()
        attach(to: toolbar)

        observers.append(NotificationCenter.default.addObserver(
            forName: .gerbeeToolbarLayoutChanged, object: nil, queue: .main
        ) { [weak self] note in
            // queue: .main 的通知同步处理，避免旧 Task 在取消/重开后覆盖新会话快照。
            MainActor.assumeIsolated {
                guard let self, !self.isDetached, !self.isBroadcastingChange,
                      self.snapshotBeforeCustomization == nil,
                      self.toolbar?.customizationPaletteIsRunning == false else { return }
                if let arr = note.object as? [ToolbarSlotItem] {
                    self._items = ToolbarCatalog.normalize(arr)
                } else {
                    self._items = ToolbarLayoutStore.shared.load()
                }
                self.applyLayout()
            }
        })

        // 监听原生用户交互引起的重排/添加/移除（含原生定制面板拖拽与 ⌘+拖动）
        for name in [
            Notification.Name("NSToolbarDidReorderItemNotification"),
            NSToolbar.didRemoveItemNotification,
            NSToolbar.willAddItemNotification,
        ] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: toolbar, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleNativeToolbarMutation() }
            })
        }
        // macOS 14 不保证 customizationPaletteIsRunning 的 KVO；用公开窗口通知 + 周期检查。
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isDetached, self.snapshotBeforeCustomization != nil else { return }
                    self.schedulePendingRefresh()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.detach() }
        })

        // 注册中文右键菜单本地化（保留原生「自定义工具栏…」动作）
        ToolbarContextMenuInterceptor.shared.register(self)

        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicRefresh() }
        }
        timer.tolerance = 0.1
        stateTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    deinit {
        stateTimer?.invalidate()
        pendingSyncWorkItem?.cancel()
        if let monitor = customizationEscapeMonitor {
            NSEvent.removeMonitor(monitor)
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func attach(to toolbar: NSToolbar) {
        self.toolbar = toolbar
        // 绝不私改 KVC identifier；使用原生合法配置
        toolbar.allowsUserCustomization = true
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = true }
        // 由 ToolbarLayoutStore 统一管理持久化，避免 AppKit 私有 key 冲突
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = ToolbarLayoutStore.shared.displayMode
        lastKnownDisplayMode = toolbar.displayMode

        let delegate = GerbeeNativeToolbarDelegate(owner: self)
        toolbarDelegate = delegate
        toolbar.delegate = delegate

        // 立即通过标准 API 填充已保存布局（窗口首帧即完整呈现，无需等定时器补插）
        applyLayout()
        refreshEnabledStates()
    }

    func detach() {
        guard !isDetached else { return }
        isDetached = true
        stateTimer?.invalidate()
        stateTimer = nil
        invalidatePendingRefresh()
        finishCustomizationSession(abandoning: true)
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        ToolbarContextMenuInterceptor.shared.unregister(self)
        if let tb = toolbar, let del = toolbarDelegate, tb.delegate === del {
            tb.delegate = nil
        }
    }

    private func isManagedItemIdentifier(_ id: NSToolbarItem.Identifier) -> Bool {
        if id == .space || id == .flexibleSpace || id == Self.searchItemIdentifier || id == Self.updateBadgeIdentifier || id == Self.sidebarToggleIdentifier {
            return true
        }
        return id.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix)
    }

    /// 原生定制面板「可用工具」网格的候选列表：将可调弹性间距与固定间距置顶方便拖拽，随后为侧栏、搜索框与所有命令。
    func allowedToolbarItemIdentifiers() -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = [
            .flexibleSpace,
            .space,
            Self.sidebarToggleIdentifier,
            Self.searchItemIdentifier,
        ]
        if UpdateChecker.shared.availableUpdate != nil {
            ids.append(Self.updateBadgeIdentifier)
        }
        for cmd in ToolbarCatalog.allAllowedCommandIDs {
            let id = ToolbarItemMapping.identifier(for: cmd)
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// 原生定制面板底部的「默认集合」：把默认集合整条拖到顶部即可一键恢复出厂默认布局！
    func defaultToolbarItemIdentifiers() -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = [Self.sidebarToggleIdentifier]
        if UpdateChecker.shared.availableUpdate != nil {
            ids.append(Self.updateBadgeIdentifier)
        }
        ids.append(contentsOf: ToolbarCatalog.defaultLayout.map(\.toolbarItemIdentifier))
        return ids
    }

    func makeToolbarItem(
        for itemIdentifier: NSToolbarItem.Identifier,
        in toolbar: NSToolbar,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if itemIdentifier == Self.searchItemIdentifier {
            return makeSearchToolbarItem(willBeInsertedIntoToolbar: flag)
        }
        if itemIdentifier == Self.sidebarToggleIdentifier || itemIdentifier == .toggleSidebar {
            let it = NSToolbarItem(itemIdentifier: Self.sidebarToggleIdentifier)
            it.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "侧栏")
            it.label = "侧栏"
            it.paletteLabel = "显示/隐藏侧栏"
            it.toolTip = "显示或隐藏左侧页面侧栏"
            it.target = self
            it.action = #selector(toggleSidebarPanelClicked(_:))
            it.isBordered = true
            it.isNavigational = true
            let menuItem = NSMenuItem(title: "显示/隐藏侧栏", action: #selector(toggleSidebarPanelClicked(_:)), keyEquivalent: "")
            menuItem.target = self
            it.menuFormRepresentation = menuItem
            return it
        }
        if itemIdentifier == Self.updateBadgeIdentifier {
            let it = NSToolbarItem(itemIdentifier: Self.updateBadgeIdentifier)
            it.label = "更新"
            it.paletteLabel = "版本更新提醒"
            let host = NSHostingView(rootView: UpdateToolbarBadgeButton().environmentObject(UpdateChecker.shared))
            host.sizingOptions = []
            it.view = host
            updateBadgeVisibility(on: it)
            it.visibilityPriority = .high
            return it
        }
        if let cmd = ToolbarItemMapping.commandID(from: itemIdentifier), ToolbarCatalog.allAllowedCommandIDs.contains(cmd) {
            let title = CommandRegistry.title(for: cmd)
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = title
            item.paletteLabel = title
            item.image = NSImage(systemSymbolName: ToolbarCatalog.iconName(for: cmd), accessibilityDescription: title)
            item.target = self
            item.action = #selector(commandInvoked(_:))
            item.toolTip = ToolbarCatalog.tooltip(for: .command(cmd)) { ShortcutCenter.shared.keyHint(for: $0) }
            item.isBordered = true

            // 窄窗口折入 » 溢出菜单时的标准中文菜单项
            let overflowMenu = NSMenuItem(title: title, action: #selector(overflowMenuCommandInvoked(_:)), keyEquivalent: "")
            overflowMenu.target = self
            overflowMenu.representedObject = cmd.rawValue
            if let img = NSImage(systemSymbolName: ToolbarCatalog.iconName(for: cmd), accessibilityDescription: title) {
                overflowMenu.image = img
            }
            item.menuFormRepresentation = overflowMenu
            return item
        }
        return nil
    }

    private func updateBadgeVisibility(on item: NSToolbarItem) {
        let hasUpdate = UpdateChecker.shared.availableUpdate != nil
        item.isEnabled = hasUpdate
        item.view?.isHidden = !hasUpdate
        item.view?.frame = NSRect(x: 0, y: 0, width: hasUpdate ? 28 : 0, height: 24)
    }

    private func applyBadgeVisibility() {
        guard !isDetached, snapshotBeforeCustomization == nil,
              let toolbar, !toolbar.customizationPaletteIsRunning else { return }
        let hasUpdate = UpdateChecker.shared.availableUpdate != nil
        let existingIdx = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.updateBadgeIdentifier })
        if hasUpdate {
            if let idx = existingIdx {
                updateBadgeVisibility(on: toolbar.items[idx])
            } else if !isApplyingLayout {
                isApplyingLayout = true
                ignoreNativeSyncUntil = Date().addingTimeInterval(0.6)
                let insertPos = toolbar.items.first?.itemIdentifier == Self.sidebarToggleIdentifier ? 1 : 0
                toolbar.insertItem(withItemIdentifier: Self.updateBadgeIdentifier, at: min(insertPos, toolbar.items.count))
                isApplyingLayout = false
            }
        } else if !isApplyingLayout, let idx = existingIdx {
            isApplyingLayout = true
            ignoreNativeSyncUntil = Date().addingTimeInterval(0.6)
            toolbar.removeItem(at: idx)
            isApplyingLayout = false
        }
    }

    /// 把当前 `items` 布局应用到原生 `NSToolbar`（在定制面板运行期间绝不打断用户拖拽）。
    func applyLayout() {
        guard !isDetached, snapshotBeforeCustomization == nil,
              let toolbar, let window else { return }
        if window.toolbar !== toolbar { return }
        if toolbar.customizationPaletteIsRunning { return }

        // 构建目标 identifier 序列
        var targetIDs: [NSToolbarItem.Identifier] = [Self.sidebarToggleIdentifier]
        if UpdateChecker.shared.availableUpdate != nil {
            targetIDs.append(Self.updateBadgeIdentifier)
        }
        var seenNonSpace = Set<NSToolbarItem.Identifier>([Self.sidebarToggleIdentifier, Self.updateBadgeIdentifier])
        for slot in items {
            let id = slot.toolbarItemIdentifier
            if !slot.allowsMultipleInstances {
                guard !seenNonSpace.contains(id) else { continue }
                seenNonSpace.insert(id)
            }
            targetIDs.append(id)
        }

        // 若当前工具栏顺序已与目标完全一致，不反复拆插，避免闪烁
        let currentIDs = toolbar.items.map(\.itemIdentifier)
        if currentIDs == targetIDs {
            // 布局未变也要接收其他窗口已提交的显示模式，且不能拆插现有工具项。
            let mode = ToolbarLayoutStore.shared.displayMode
            if toolbar.displayMode != mode { toolbar.displayMode = mode }
            lastKnownDisplayMode = toolbar.displayMode
            refreshEnabledStates()
            return
        }

        isApplyingLayout = true
        invalidatePendingRefresh()
        ignoreNativeSyncUntil = Date().addingTimeInterval(0.8)
        defer { isApplyingLayout = false }

        // 用原生 setConfiguration(fromDictionary:) 一次性设置全部项与显示模式，
        // 即使窗口刚创建还未显示也能安全初始化（不会触发 removeItem 越界异常），首帧零闪烁！
        let config: [String: Any] = [
            "TB Item Identifiers": targetIDs.map(\.rawValue),
            "TB Display Mode": ToolbarLayoutStore.shared.displayMode.rawValue,
            "TB Is Shown": true,
        ]
        toolbar.setConfiguration(config)
        lastKnownDisplayMode = toolbar.displayMode
        refreshEnabledStates()
    }

    private func invalidatePendingRefresh() {
        pendingCallbackGeneration &+= 1
        pendingSyncWorkItem?.cancel()
        pendingSyncWorkItem = nil
    }

    /// 复用已有 work item；每次失效递增 generation，已入队/已开始的旧回调也不能串入新会话。
    private func schedulePendingRefresh(after delay: TimeInterval = 0, syncNativeOrder: Bool = false) {
        guard !isDetached else { return }
        invalidatePendingRefresh()
        let generation = pendingCallbackGeneration
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isDetached, self.pendingCallbackGeneration == generation else { return }
                self.pendingSyncWorkItem = nil
                self.periodicRefresh()
                guard syncNativeOrder, self.pendingCallbackGeneration == generation else { return }
                self.syncFromNativeOrderNow()
            }
        }
        pendingSyncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func handleNativeToolbarMutation() {
        guard !isDetached, snapshotBeforeCustomization == nil,
              let toolbar, !toolbar.customizationPaletteIsRunning else { return }
        guard !isApplyingLayout, Date() >= ignoreNativeSyncUntil else { return }
        schedulePendingRefresh(after: 0.12, syncNativeOrder: true)
    }

    /// 把用户通过原生定制面板或 ⌘+拖动 调整后的真实工具栏顺序写回持久化并同步其他窗口。
    func syncFromNativeOrderNow() {
        guard !isDetached, snapshotBeforeCustomization == nil,
              let window, let toolbar, window.toolbar === toolbar,
              !toolbar.customizationPaletteIsRunning,
              Date() >= ignoreNativeSyncUntil, !isApplyingLayout else { return }
        let normalized = nativeSlotItems(in: toolbar)
        // 同步通知会立即让其他窗口重建布局，必须先写入本次显示模式。
        lastKnownDisplayMode = toolbar.displayMode
        let displayModeChanged = toolbar.displayMode != ToolbarLayoutStore.shared.displayMode
        if displayModeChanged {
            ToolbarLayoutStore.shared.displayMode = toolbar.displayMode
        }
        if displayModeChanged || normalized != items || normalized != ToolbarLayoutStore.shared.load() {
            _items = normalized
            isBroadcastingChange = true
            ToolbarLayoutStore.shared.save(normalized, notify: true)
            isBroadcastingChange = false
        }
    }

    private func nativeSlotItems(in toolbar: NSToolbar) -> [ToolbarSlotItem] {
        ToolbarCatalog.normalize(toolbar.items.compactMap {
            ToolbarItemMapping.slot(from: $0.itemIdentifier, searchID: Self.searchItemIdentifier)
        })
    }

    func makeSearchToolbarItem(willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: Self.searchItemIdentifier)
        item.label = "搜索"
        item.paletteLabel = "搜索文档"
        item.toolTip = "搜索文档内容"
        item.visibilityPriority = .low
        item.preferredWidthForSearchField = 165
        item.resignsFirstResponderWithCancel = true

        let field = item.searchField
        field.placeholderString = "搜索文档内容"
        field.target = self
        field.action = #selector(searchSubmitted(_:))
        field.delegate = self

        // 仅当真正插入主工具栏时才绑定引用，绝不被定制面板预览项覆盖！
        if flag {
            searchToolbarItem = item
            searchField = field
            if let q = activeState()?.searchQuery {
                field.stringValue = q
            }
        }
        return item
    }

    private func activeState() -> AppState? {
        if let win = window, let model = WorkspaceCoordinator.shared.windowModel(for: win) {
            return model.activeState
        }
        return WorkspaceCoordinator.shared.activeState
    }

    @objc func toggleSidebarPanelClicked(_ sender: Any?) {
        guard activeState()?.document != nil else { return }
        NotificationCenter.default.post(name: .gerbeeToggleSidebarPanel, object: nil)
    }

    /// AppKit 原生工具栏项校验钩子（NSToolbarItemValidation）
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == .space || item.itemIdentifier == .flexibleSpace {
            return true
        }
        if item.itemIdentifier == Self.sidebarToggleIdentifier {
            return activeState()?.document != nil
        }
        guard let st = activeState() else {
            if let slot = ToolbarItemMapping.slot(from: item.itemIdentifier, searchID: Self.searchItemIdentifier) {
                return ToolbarCatalog.isEnabled(slot, hasDocument: false, needsPassword: false, canUndo: false, canRedo: false)
            }
            return true
        }
        if let slot = ToolbarItemMapping.slot(from: item.itemIdentifier, searchID: Self.searchItemIdentifier) {
            return ToolbarCatalog.isEnabled(
                slot,
                hasDocument: st.document != nil,
                needsPassword: st.needsPassword,
                canUndo: st.canUndo,
                canRedo: st.canRedo
            )
        }
        return item.isEnabled
    }

    /// 窄窗口 » 溢出菜单项校验钩子（NSMenuItemValidation）
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleSidebarPanelClicked(_:)) {
            return activeState()?.document != nil
        }
        if menuItem.action == #selector(overflowMenuCommandInvoked(_:)),
           let raw = menuItem.representedObject as? String,
           let cmd = CommandID(rawValue: raw) {
            let st = activeState()
            return ToolbarCatalog.isEnabled(
                .command(cmd),
                hasDocument: st?.document != nil,
                needsPassword: st?.needsPassword ?? false,
                canUndo: st?.canUndo ?? false,
                canRedo: st?.canRedo ?? false
            )
        }
        return true
    }

    @objc func commandInvoked(_ sender: NSToolbarItem) {
        guard sender.isEnabled else { return }
        if let cmd = ToolbarItemMapping.commandID(from: sender.itemIdentifier) {
            _ = ShortcutCenter.shared.perform(cmd)
        }
    }

    @objc func overflowMenuCommandInvoked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let cmd = CommandID(rawValue: raw) else { return }
        _ = ShortcutCenter.shared.perform(cmd)
    }

    @objc private func searchSubmitted(_ sender: NSSearchField) {
        if let st = activeState() {
            st.searchQuery = sender.stringValue
            st.performSearch()
        }
    }

    func periodicRefresh() {
        guard !isDetached, let toolbar else { return }
        if let win = window, win.toolbar !== toolbar {
            finishCustomizationSession(abandoning: true)
            GerbeeToolbarAttachmentRegistry.reattachIfNeeded(to: win)
            return
        }

        if snapshotBeforeCustomization != nil {
            guard !isOpeningCustomizationPalette else { return }
            if toolbar.customizationPaletteIsRunning {
                // sheet 与 footer 可以晚于 runToolbarCustomizationPalette 返回才就绪，持续按真实布局重试。
                if customizationSheet == nil, let sheet = window?.attachedSheet {
                    customizationSheet = sheet
                }
                if customizationCancelledByUser {
                    endOwnedCustomizationSheetIfNeeded()
                } else {
                    injectCancelButtonIntoNativePaletteSheet()
                }
                return
            }
            finishCustomizationSession()
            if snapshotBeforeCustomization != nil { return }
        }
        guard !toolbar.customizationPaletteIsRunning else { return }

        let cur = toolbar.displayMode
        if cur != lastKnownDisplayMode {
            lastKnownDisplayMode = cur
            ToolbarLayoutStore.shared.displayMode = cur
        }
        applyBadgeVisibility()
        refreshEnabledStates()
    }

    func refreshEnabledStates() {
        guard !isDetached, snapshotBeforeCustomization == nil,
              let toolbar, !toolbar.customizationPaletteIsRunning else { return }
        let st = activeState()
        let hasDoc = st?.document != nil
        let needsPw = st?.needsPassword ?? false
        let canUndo = st?.canUndo ?? false
        let canRedo = st?.canRedo ?? false
        for item in toolbar.items where isManagedItemIdentifier(item.itemIdentifier) {
            if item.itemIdentifier == Self.sidebarToggleIdentifier {
                let en = hasDoc && !needsPw
                if item.isEnabled != en { item.isEnabled = en }
                item.toolTip = "显示或隐藏左侧页面侧栏"
                continue
            }
            guard let slot = ToolbarItemMapping.slot(from: item.itemIdentifier, searchID: Self.searchItemIdentifier) else { continue }
            if !slot.isSpace {
                let shouldEnable = ToolbarCatalog.isEnabled(
                    slot,
                    hasDocument: hasDoc,
                    needsPassword: needsPw,
                    canUndo: canUndo,
                    canRedo: canRedo
                )
                if item.isEnabled != shouldEnable {
                    item.isEnabled = shouldEnable
                }
                if let searchItem = item as? NSSearchToolbarItem {
                    if searchItem.searchField.isEnabled != shouldEnable {
                        searchItem.searchField.isEnabled = shouldEnable
                    }
                }
            }
            if let cid = slot.commandID {
                item.toolTip = ToolbarCatalog.tooltip(for: slot) { _ in ShortcutCenter.shared.keyHint(for: cid) }
            } else {
                item.toolTip = ToolbarCatalog.tooltip(for: slot) { _ in "" }
            }
        }
        if let sf = searchField, let q = activeState()?.searchQuery, sf.stringValue != q, !sf.isCurrentEditor {
            sf.stringValue = q
        }
    }

    /// 供外部或单测调用：在指定索引处插入一项并立即持久化。
    @discardableResult
    func insertSlotFromDrop(_ slot: ToolbarSlotItem, at index: Int) -> Bool {
        guard !isDetached, snapshotBeforeCustomization == nil,
              toolbar?.customizationPaletteIsRunning == false else { return false }
        var draft = items
        let idx = max(0, min(index, draft.count))
        if !slot.allowsMultipleInstances, let existing = draft.firstIndex(of: slot), existing < idx {
            draft.remove(at: existing)
            let adjusted = max(0, min(draft.count, idx - 1))
            draft.insert(slot, at: adjusted)
        } else {
            guard ToolbarCatalog.insert(slot, into: &draft, at: idx) else { return false }
        }
        let normalized = ToolbarCatalog.normalize(draft)
        _items = normalized
        ToolbarLayoutStore.shared.save(normalized, notify: false)
        applyLayout()
        return true
    }

    /// 打开 macOS 原生工具栏自定义面板（同时注入「取消」按钮并拦截 Esc 键放弃本次更改不保存）。
    func openCustomizationPanel() {
        guard !isDetached, let window, let toolbar, window.toolbar === toolbar else { return }
        // 已停止但尚未来得及被 timer 观察到的上一会话，先统一收尾，再决定能否重新打开。
        if snapshotBeforeCustomization != nil {
            periodicRefresh()
            guard snapshotBeforeCustomization == nil else { return }
        }
        guard !toolbar.customizationPaletteIsRunning, window.sheets.isEmpty else { return }
        // 先提交会话之前的原生重排，取消只能回滚本次面板内的改动，不能吞掉待 debounce 的 ⌘+拖动。
        syncFromNativeOrderNow()
        invalidatePendingRefresh()
        if !window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }
        toolbar.isVisible = true
        // 拍下原生真实布局（也覆盖尚未 debounce 写盘的 ⌘+拖动）；重复 open 不覆盖快照。
        _items = nativeSlotItems(in: toolbar)
        snapshotBeforeCustomization = items
        displayModeBeforeCustomization = toolbar.displayMode
        customizationCancelledByUser = false
        hasRequestedPaletteEnd = false
        LiquidGlassWindowCoordinator.shared.setToolbarCustomizationActive(true, for: window)
        installCustomizationEscapeMonitor()
        isOpeningCustomizationPalette = true
        window.runToolbarCustomizationPalette(nil)
        isOpeningCustomizationPalette = false
        periodicRefresh()
        if snapshotBeforeCustomization != nil { schedulePendingRefresh() }
    }

    private func installCustomizationEscapeMonitor() {
        removeCustomizationEscapeMonitor()
        customizationEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let consumed = MainActor.assumeIsolated {
                guard let self, !self.isDetached,
                      self.snapshotBeforeCustomization != nil,
                      self.toolbar?.customizationPaletteIsRunning == true,
                      let eventWindow = event.window, let window = self.window,
                      eventWindow === window || eventWindow === self.customizationSheet else { return false }
                // 本地 monitor 已在主线程；同步标记取消，不能把旧 Esc Task 留给下一次会话。
                self.cancelCustomizationPalette()
                return true
            }
            return consumed ? nil : event
        }
    }

    private func removeCustomizationEscapeMonitor() {
        if let monitor = customizationEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            customizationEscapeMonitor = nil
        }
    }

    static let customizationCancelButtonIdentifier = NSUserInterfaceItemIdentifier("gerbee.toolbar.customization.cancel")

    /// 只使用默认按钮/Return 的公开语义，不依赖系统语言、私有 action 或私有视图类。
    static func nativePaletteDoneButton(in sheet: NSWindow) -> NSButton? {
        guard let content = sheet.contentView else { return nil }
        func buttons(in view: NSView) -> [NSButton] {
            let own = (view as? NSButton).map { [$0] } ?? []
            return own + view.subviews.flatMap { buttons(in: $0) }
        }
        let candidates = buttons(in: content).filter {
            $0.identifier != customizationCancelButtonIdentifier && !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
        }
        if let cell = sheet.defaultButtonCell, let button = candidates.first(where: { $0.cell === cell }) {
            return button
        }
        let returnButtons = candidates.filter { $0.keyEquivalent == "\r" || $0.keyEquivalent == "\n" }
        return returnButtons.count == 1 ? returnButtons.first : nil
    }

    private func injectCancelButtonIntoNativePaletteSheet() {
        guard !isDetached, snapshotBeforeCustomization != nil, !customizationCancelledByUser,
              toolbar?.customizationPaletteIsRunning == true,
              let window, let sheet = customizationSheet, sheet.sheetParent === window,
              let content = sheet.contentView else { return }
        content.layoutSubtreeIfNeeded()
        // footer 被 AppKit 重建时移除旧按钮，再在新 footer 注入；重复检查不会累加按钮。
        if let button = injectedCancelButton {
            if button.window === sheet, button.superview != nil { return }
            removeInjectedCancelButton()
        }
        guard let doneButton = Self.nativePaletteDoneButton(in: sheet), doneButton.window === sheet,
              doneButton.bounds.width > 0, doneButton.bounds.height > 0,
              content.bounds.width > 0, content.bounds.height > 0 else { return }

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelCustomizationButtonClicked(_:)))
        cancel.identifier = Self.customizationCancelButtonIdentifier
        cancel.bezelStyle = doneButton.bezelStyle
        cancel.controlSize = doneButton.controlSize
        cancel.keyEquivalent = "\u{1b}"
        cancel.toolTip = "放弃本次工具栏更改并恢复原布局（Esc）"

        var branch: NSView = doneButton
        while let footer = branch.superview {
            if let stack = footer as? NSStackView, stack.orientation == .horizontal,
               let index = stack.arrangedSubviews.firstIndex(of: branch) {
                stack.insertArrangedSubview(cancel, at: index)
                injectedCancelButton = cancel
                return
            }
            // macOS 14 等版本也可能使用普通 NSView footer；不搬动、不替换原生 Done。
            let doneFrame = doneButton.convert(doneButton.bounds, to: footer)
            if footer.bounds.width > 0, footer.bounds.height > 0,
               doneFrame.minX - footer.bounds.minX >= cancel.fittingSize.width + 8 {
                cancel.translatesAutoresizingMaskIntoConstraints = false
                footer.addSubview(cancel)
                NSLayoutConstraint.activate([
                    cancel.trailingAnchor.constraint(equalTo: doneButton.leadingAnchor, constant: -8),
                    cancel.centerYAnchor.constraint(equalTo: doneButton.centerYAnchor),
                ])
                injectedCancelButton = cancel
                return
            }
            if footer === content { return }
            branch = footer
        }
    }

    private func removeInjectedCancelButton() {
        guard let button = injectedCancelButton else { return }
        button.target = nil
        button.action = nil
        if let stack = button.superview as? NSStackView { stack.removeArrangedSubview(button) }
        button.removeFromSuperview()
        injectedCancelButton = nil
    }

    @objc private func cancelCustomizationButtonClicked(_ sender: NSButton) {
        guard sender === injectedCancelButton else { return }
        cancelCustomizationPalette()
    }

    private func endOwnedCustomizationSheetIfNeeded() {
        guard !hasRequestedPaletteEnd, let window, let sheet = customizationSheet,
              sheet.sheetParent === window else { return }
        hasRequestedPaletteEnd = true
        window.endSheet(sheet, returnCode: .cancel)
    }

    /// 只请求结束本次 sheet；原生 palette 真正停止后才能恢复，不能提前消费快照或保存临时布局。
    func cancelCustomizationPalette() {
        guard !isDetached, snapshotBeforeCustomization != nil else { return }
        guard toolbar?.customizationPaletteIsRunning == true else {
            finishCustomizationSession()
            return
        }
        customizationCancelledByUser = true
        if customizationSheet == nil { customizationSheet = window?.attachedSheet }
        endOwnedCustomizationSheetIfNeeded()
        finishCustomizationSession()
        if snapshotBeforeCustomization != nil { schedulePendingRefresh() }
    }

    /// 唯一、幂等的收尾入口。detach/关窗只清理，不恢复运行中的 toolbar，更不写盘。
    private func finishCustomizationSession(abandoning: Bool = false) {
        guard let restoreItems = snapshotBeforeCustomization else { return }
        if !abandoning {
            guard !isDetached, !isOpeningCustomizationPalette,
                  toolbar?.customizationPaletteIsRunning == false else { return }
        }
        let cancelled = customizationCancelledByUser
        let restoreMode = displayModeBeforeCustomization ?? lastKnownDisplayMode
        if abandoning { endOwnedCustomizationSheetIfNeeded() }
        invalidatePendingRefresh()
        removeCustomizationEscapeMonitor()
        removeInjectedCancelButton()
        snapshotBeforeCustomization = nil
        displayModeBeforeCustomization = nil
        customizationSheet = nil
        customizationCancelledByUser = false
        hasRequestedPaletteEnd = false
        if let window {
            LiquidGlassWindowCoordinator.shared.setToolbarCustomizationActive(false, for: window)
        }
        guard !abandoning, let toolbar else { return }
        if cancelled {
            _items = restoreItems
            ignoreNativeSyncUntil = Date().addingTimeInterval(0.8)
            applyLayout()
            // applyLayout 使用已保存显示模式初始化，所以快照显示模式必须在它之后恢复。
            toolbar.displayMode = restoreMode
            lastKnownDisplayMode = restoreMode
            activeState()?.toast = "已取消工具栏更改"
        } else {
            ignoreNativeSyncUntil = Date.distantPast
            syncFromNativeOrderNow()
        }
    }

    /// 恢复出厂默认工具栏布局并立即应用。
    func restoreDefaultLayout() {
        ToolbarLayoutStore.shared.resetToDefault(notify: true)
    }
}

private extension NSSearchField {
    var isCurrentEditor: Bool {
        guard let tv = window?.firstResponder as? NSTextView else { return false }
        return currentEditor() === tv
    }
}

extension GerbeeToolbarAttachment: NSSearchFieldDelegate {
    nonisolated func controlTextDidChange(_ obj: Notification) {
        MainActor.assumeIsolated {
            guard let field = obj.object as? NSSearchField else { return }
            if let st = activeState() {
                st.searchQuery = field.stringValue
                st.performSearch()
            }
        }
    }
}

/// 原生工具栏右键菜单跟踪钩子：确保右键菜单项全中文，同时调用 100% 原生「自定义工具栏…」面板。
@MainActor
final class ToolbarContextMenuInterceptor {
    static let shared = ToolbarContextMenuInterceptor()
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let menu = note.object as? NSMenu else { return }
                self.handleMenuTracking(menu)
            }
        }
    }

    private func handleMenuTracking(_ menu: NSMenu) {
        let actions = menu.items.compactMap { $0.action.map { String(describing: $0) } }
        let isToolbarMenu = actions.contains(where: { $0.contains("runToolbarCustomizationPalette") })
        guard isToolbarMenu else { return }

        menu.removeAllItems()
        let target = ToolbarContextMenuTarget.shared

        let currentMode = NSApp.keyWindow?.toolbar?.displayMode ?? ToolbarLayoutStore.shared.displayMode

        let iconText = NSMenuItem(title: "图标与文字", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        iconText.target = target
        iconText.representedObject = NSToolbar.DisplayMode.iconAndLabel.rawValue
        iconText.state = currentMode == .iconAndLabel ? .on : .off
        menu.addItem(iconText)

        let iconOnly = NSMenuItem(title: "仅图标", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        iconOnly.target = target
        iconOnly.representedObject = NSToolbar.DisplayMode.iconOnly.rawValue
        iconOnly.state = currentMode == .iconOnly ? .on : .off
        menu.addItem(iconOnly)

        let textOnly = NSMenuItem(title: "仅文字", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        textOnly.target = target
        textOnly.representedObject = NSToolbar.DisplayMode.labelOnly.rawValue
        textOnly.state = currentMode == .labelOnly ? .on : .off
        menu.addItem(textOnly)

        menu.addItem(.separator())

        let sidebar = NSMenuItem(title: "显示/隐藏侧栏", action: #selector(ToolbarContextMenuTarget.toggleSidebar(_:)), keyEquivalent: "")
        sidebar.target = target
        menu.addItem(sidebar)

        let resetDefault = NSMenuItem(title: "恢复默认工具栏", action: #selector(ToolbarContextMenuTarget.restoreDefaults(_:)), keyEquivalent: "")
        resetDefault.target = target
        menu.addItem(resetDefault)

        menu.addItem(.separator())

        let customize = NSMenuItem(title: "自定义工具栏…", action: #selector(ToolbarContextMenuTarget.openNativeCustomization(_:)), keyEquivalent: "")
        customize.target = target
        menu.addItem(customize)
    }

    private var activeAttachments: [GerbeeToolbarAttachment] = []

    func register(_ attachment: GerbeeToolbarAttachment) {
        if !activeAttachments.contains(where: { $0 === attachment }) {
            activeAttachments.append(attachment)
        }
    }

    func unregister(_ attachment: GerbeeToolbarAttachment) {
        activeAttachments.removeAll { $0 === attachment }
    }
}

@MainActor
private final class ToolbarContextMenuTarget: NSObject {
    static let shared = ToolbarContextMenuTarget()

    @objc func setDisplayMode(_ sender: NSMenuItem) {
        let raw = sender.representedObject as? UInt ?? UInt(NSToolbar.DisplayMode.iconOnly.rawValue)
        let mode: NSToolbar.DisplayMode = raw == NSToolbar.DisplayMode.iconAndLabel.rawValue
            ? .iconAndLabel
            : (raw == NSToolbar.DisplayMode.labelOnly.rawValue ? .labelOnly : .iconOnly)
        ToolbarLayoutStore.shared.displayMode = mode
        for win in NSApp.windows {
            if let tb = win.toolbar {
                tb.displayMode = mode
                GerbeeToolbarAttachmentRegistry.controller(for: win)?.periodicRefresh()
            }
        }
    }

    @objc func toggleSidebar(_ sender: Any?) {
        NotificationCenter.default.post(name: .gerbeeToggleSidebarPanel, object: nil)
    }

    @objc func restoreDefaults(_ sender: Any?) {
        ToolbarLayoutStore.shared.resetToDefault(notify: true)
    }

    @objc func openNativeCustomization(_ sender: Any?) {
        ToolbarCustomizationPanelPresenter.shared.openNative(window: NSApp.keyWindow ?? NSApp.mainWindow)
    }
}

// MARK: - 定制草稿事务模型与展示器（保留单测兼容与按需回退）

struct ToolbarDraftSlot: Identifiable, Equatable {
    let id: UUID
    var item: ToolbarSlotItem
    init(id: UUID = UUID(), item: ToolbarSlotItem) {
        self.id = id
        self.item = item
    }
}

struct ToolbarDragPayload: Codable {
    let source: String
    let id: String?
    let item: EncodedSlot

    struct EncodedSlot: Codable {
        let kind: String
        let value: String?
    }

    init(existing slot: ToolbarDraftSlot) {
        self.source = "existing"
        self.id = slot.id.uuidString
        self.item = EncodedSlot(kind: Self.kind(of: slot.item), value: Self.value(of: slot.item))
    }

    init(palette item: ToolbarSlotItem) {
        self.source = "palette"
        self.id = nil
        self.item = EncodedSlot(kind: Self.kind(of: item), value: Self.value(of: item))
    }

    private static func kind(of item: ToolbarSlotItem) -> String {
        switch item {
        case .command: return "command"
        case .search: return "search"
        case .space: return "space"
        case .flexibleSpace: return "flexibleSpace"
        }
    }

    private static func value(of item: ToolbarSlotItem) -> String? {
        if case .command(let id) = item { return id.rawValue }
        return nil
    }

    var slotItem: ToolbarSlotItem? {
        ToolbarSlotItem.decode(from: item.value.map { ["kind": item.kind, "value": $0] } ?? ["kind": item.kind])
    }

    var jsonString: String {
        guard let data = try? JSONEncoder().encode(self), let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }

    static func decode(_ text: String) -> ToolbarDragPayload? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ToolbarDragPayload.self, from: data)
    }
}

@MainActor
final class ToolbarCustomizationModel: ObservableObject {
    @Published var draftSlots: [ToolbarDraftSlot]
    @Published var displayMode: NSToolbar.DisplayMode
    @Published var selectedCategory: ToolbarCategory = .fileAndEdit
    let originalItems: [ToolbarSlotItem]
    let originalDisplayMode: NSToolbar.DisplayMode

    init(initialItems: [ToolbarSlotItem], displayMode: NSToolbar.DisplayMode) {
        self.originalItems = ToolbarCatalog.normalize(initialItems)
        self.originalDisplayMode = displayMode
        self.draftSlots = self.originalItems.map { ToolbarDraftSlot(item: $0) }
        self.displayMode = displayMode
    }

    var draftItems: [ToolbarSlotItem] { draftSlots.map(\.item) }

    func containsInDraft(_ item: ToolbarSlotItem) -> Bool {
        draftItems.contains { $0.persistenceKey == item.persistenceKey }
    }

    func appendOrInsert(_ item: ToolbarSlotItem, before targetID: UUID? = nil) {
        if !item.allowsMultipleInstances, containsInDraft(item) { return }
        if let targetID, let idx = draftSlots.firstIndex(where: { $0.id == targetID }) {
            draftSlots.insert(ToolbarDraftSlot(item: item), at: idx)
        } else {
            draftSlots.append(ToolbarDraftSlot(item: item))
        }
    }

    func removeDraftSlot(id: UUID) {
        draftSlots.removeAll { $0.id == id }
    }

    func moveDraftSlot(id: UUID, to targetID: UUID) {
        guard id != targetID,
              let fromIdx = draftSlots.firstIndex(where: { $0.id == id }),
              let toIdx = draftSlots.firstIndex(where: { $0.id == targetID }) else { return }
        let slot = draftSlots.remove(at: fromIdx)
        let insertIdx = fromIdx < toIdx ? max(0, toIdx - 1) : toIdx
        draftSlots.insert(slot, at: insertIdx)
    }

    func handleDrop(payloadJSON: String, before targetID: UUID?) -> Bool {
        guard let payload = ToolbarDragPayload.decode(payloadJSON), let item = payload.slotItem else { return false }
        switch payload.source {
        case "existing":
            guard let rawID = payload.id, let uuid = UUID(uuidString: rawID),
                  let fromIdx = draftSlots.firstIndex(where: { $0.id == uuid }) else { return false }
            if let targetID, uuid == targetID { return true }
            let moving = draftSlots.remove(at: fromIdx)
            let insertIdx: Int
            if let targetID, let idx = draftSlots.firstIndex(where: { $0.id == targetID }) {
                insertIdx = idx
            } else {
                insertIdx = draftSlots.count
            }
            draftSlots.insert(moving, at: min(insertIdx, draftSlots.count))
            return true
        default:
            appendOrInsert(item, before: targetID)
            return true
        }
    }

    func handleDropOutsideToolbarStrip(payloadJSON: String) -> Bool {
        guard let payload = ToolbarDragPayload.decode(payloadJSON),
              payload.source == "existing",
              let raw = payload.id, let uuid = UUID(uuidString: raw) else { return false }
        removeDraftSlot(id: uuid)
        return true
    }

    func restoreDefaultsInDraft() {
        draftSlots = ToolbarCatalog.defaultLayout.map { ToolbarDraftSlot(item: $0) }
        displayMode = .iconOnly
    }

    func commit() {
        let normalized = ToolbarCatalog.normalize(draftItems)
        ToolbarLayoutStore.shared.displayMode = displayMode
        ToolbarLayoutStore.shared.save(normalized)
    }

    func cancel() {
        // 取消绝不写 UserDefaults，仅通知工具栏保持原状
        NotificationCenter.default.post(name: .gerbeeToolbarLayoutChanged, object: originalItems)
    }
}

/// 统一入口：优先调用 macOS 原生 `window.runToolbarCustomizationPalette(nil)`，让用户像在 Pixelmator / Finder 中一样
/// 直接把工具和弹性间距拖到窗口顶部真实工具栏。
@MainActor
final class ToolbarCustomizationPanelPresenter: NSObject {
    static let shared = ToolbarCustomizationPanelPresenter()

    func openNative(window anchorWindow: NSWindow?) {
        let targetWin = anchorWindow
            ?? NSApp.keyWindow
            ?? NSApp.mainWindow
            ?? WorkspaceCoordinator.shared.mainWindow.nsWindow
            ?? MainWindowController.shared.ensureMainWindow()

        if !targetWin.isVisible {
            targetWin.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: targetWin) {
            ctrl.openCustomizationPanel()
        } else {
            targetWin.toolbar?.isVisible = true
            targetWin.runToolbarCustomizationPalette(nil)
        }
    }

    /// 兼容旧调用签名：直接启动原生定制面板。
    func open(initialItems: [ToolbarSlotItem], window anchorWindow: NSWindow?, displayMode: NSToolbar.DisplayMode? = nil) {
        openNative(window: anchorWindow)
    }
}
