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

/// 定制面板「可用工具」分类网格。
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

    /// 默认工具栏布局（沿用原主工具栏的核心动作 + 文本编辑、批注、压缩、更多与全文搜索框）。
    public static var defaultLayout: [ToolbarSlotItem] {
        [
            .command(.fileOpen), .command(.fileSave), .command(.editUndo), .command(.editRedo),
            .flexibleSpace,
            .command(.editTextToggle), .command(.moreAnnotation), .command(.moreOcr), .command(.fileCompress), .command(.filePrint),
            .flexibleSpace,
            .command(.appMoreTools), .search,
        ]
    }

    /// 所有可放入工具栏的候选池（分类网格去重 + 间距）。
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

    /// 规范化布局：剔除非法命令与重复命令/搜索框，去掉首尾多余间距，内部固定/弹性间距允许多个并存。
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
        while let last = result.last, last.isSpace { result.removeLast() }
        while let first = result.first, first.isSpace { result.removeFirst() }
        return result
    }

    /// 插入一项：非间距项已存在时不重复插入并返回 false。
    @discardableResult
    public static func insert(_ item: ToolbarSlotItem, into items: inout [ToolbarSlotItem], at index: Int) -> Bool {
        if !item.allowsMultipleInstances, items.contains(where: { $0.persistenceKey == item.persistenceKey }) {
            return false
        }
        let idx = max(0, min(index, items.count))
        items.insert(item, at: idx)
        return true
    }

    /// 移除指定非间距项（间距按 persistenceKey 一次只移除一个指定匹配项时用 removeOccurrence）。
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
        case .space: return "固定间距（保持 20pt 间隔）"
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

// MARK: - 原生工具栏代理与每窗口附加控制器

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

/// 代理 delegate：包装 SwiftUI 原生 ToolbarPlatformDelegate，保证 SwiftUI BarAppearanceBridge
/// 看到的仍是受支持的 delegate（不会重建或替换 window.toolbar，绝不触发 displayMode KVO 崩溃）。
/// 所有 gerbee.cmd.* / 搜索框 / 固定与弹性间距全部由 owner 直接构建原生 NSToolbarItem，
/// SwiftUI 的 ToolbarPlatformDelegate 只负责更新绿标与原生系统项。
private final class GerbeeToolbarProxyDelegate: NSObject, NSToolbarDelegate {
    weak var original: (any NSToolbarDelegate)?
    weak var owner: GerbeeToolbarAttachment?

    init(original: (any NSToolbarDelegate)?, owner: GerbeeToolbarAttachment) {
        self.original = original
        self.owner = owner
        super.init()
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(toolbar(_:itemForItemIdentifier:willBeInsertedIntoToolbar:)) { return true }
        if aSelector == #selector(toolbarAllowedItemIdentifiers(_:)) { return true }
        if aSelector == #selector(toolbarDefaultItemIdentifiers(_:)) { return true }
        if super.responds(to: aSelector) { return true }
        return original?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = original, orig.responds(to: aSelector) { return orig }
        return super.forwardingTarget(for: aSelector)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let owner else { return nil }
        // 我们托管的命令、搜索框、间距一律由 owner 直接创建原生 NSToolbarItem
        if itemIdentifier == GerbeeToolbarAttachment.searchItemIdentifier
            || itemIdentifier == GerbeeToolbarAttachment.updateBadgeIdentifier
            || itemIdentifier == GerbeeToolbarAttachment.sidebarToggleIdentifier
            || itemIdentifier.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix) {
            if let made = owner.makeToolbarItem(for: itemIdentifier, in: toolbar) { return made }
        }
        if itemIdentifier == .space || itemIdentifier == .flexibleSpace {
            // 返回 nil 让 AppKit 创建原生标准间距（原生支持多个实例并存）
            return nil
        }
        return original?.toolbar?(toolbar, itemForItemIdentifier: itemIdentifier, willBeInsertedIntoToolbar: flag)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        owner?.allowedToolbarItemIdentifiers() ?? (original?.toolbarAllowedItemIdentifiers?(toolbar) ?? [])
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        owner?.defaultToolbarItemIdentifiers() ?? ToolbarCatalog.defaultLayout.map(\.toolbarItemIdentifier)
    }
}

// MARK: - 每个窗口的原生工具栏附加控制器

@MainActor
final class GerbeeToolbarAttachment: NSObject {
    nonisolated static let searchItemIdentifier = NSToolbarItem.Identifier("gerbee.search")
    nonisolated static let sidebarToggleIdentifier = NSToolbarItem.Identifier("gerbee.sidebar.toggle")
    nonisolated static let updateBadgeIdentifier = NSToolbarItem.Identifier("gerbee.update.badge")
    nonisolated static let allowedExtraIdentifiers: [NSToolbarItem.Identifier] = [.space, .flexibleSpace, .toggleSidebar, searchItemIdentifier, updateBadgeIdentifier]

    weak var window: NSWindow?
    weak private(set) var toolbar: NSToolbar?
    private var proxyDelegate: GerbeeToolbarProxyDelegate?
    private weak var originalDelegate: (any NSToolbarDelegate)?
    private weak var searchField: NSSearchField?
    var items: [ToolbarSlotItem] {
        get { _items }
        set { _items = ToolbarCatalog.normalize(newValue); applyLayout() }
    }
    private var _items: [ToolbarSlotItem]
    private var observers: [NSObjectProtocol] = []
    private var stateTimer: Timer?
    private var isApplyingLayout = false
    private var needsApplyWhenVisible = false
    private var pendingSync = false
    private var pendingSyncWorkItem: DispatchWorkItem?
    /// 在此时间戳之前的原生顺序同步一律忽略：防止 applyLayout / resetToDefault 触发的异步通知把旧顺序写回 UserDefaults。
    private var ignoreNativeSyncUntil = Date.distantPast
    private var lastKnownDisplayMode: NSToolbar.DisplayMode = .iconOnly

    init(window: NSWindow, toolbar: NSToolbar) {
        self.window = window
        self.toolbar = toolbar
        self._items = ToolbarLayoutStore.shared.load()
        super.init()
        attach(to: toolbar)

        observers.append(NotificationCenter.default.addObserver(
            forName: .gerbeeToolbarLayoutChanged, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self else { return }
                if let arr = note.object as? [ToolbarSlotItem] {
                    self._items = ToolbarCatalog.normalize(arr)
                } else {
                    self._items = ToolbarLayoutStore.shared.load()
                }
                self.applyLayout()
            }
        })

        // 仅监听原生用户交互引起的重排/移除通知（Cmd+拖拽、右键菜单等）并回写持久化
        for name in [Notification.Name("NSToolbarDidReorderItemNotification"), NSToolbar.didRemoveItemNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                Task { @MainActor in
                    guard let self, let tb = note.object as? NSToolbar, tb === self.toolbar else { return }
                    self.scheduleSyncFromNativeOrder()
                }
            })
        }

        // 拦截原生右键菜单「Customize Toolbar…」菜单项，改指到自研分类定制面板
        ToolbarContextMenuInterceptor.shared.register(self)

        stateTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.periodicRefresh() }
        }
        stateTimer?.tolerance = 0.1
    }

    deinit {
        stateTimer?.invalidate()
        pendingSyncWorkItem?.cancel()
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func attach(to toolbar: NSToolbar) {
        self.toolbar = toolbar
        // 给 toolbar 设置「每窗口唯一」的 identifier（开启原生 allowsUserCustomization 的前提）：
        // 若多个 NSToolbar 共用同一 identifier，AppKit 会在它们之间自动同步 items，导致我们手动插入时二次插入抛重复崩溃。
        // 跨窗口布局同步由我们自己的 ToolbarLayoutStore + 通知统一完成。
        let uniqueTbID = "com.gerbee.gerbeepdf.mainToolbar.\(ObjectIdentifier(toolbar).hashValue)"
        toolbar.setValue(uniqueTbID, forKey: "identifier")
        toolbar.allowsUserCustomization = true
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = true }
        // 自己管理持久化，避免 AppKit 把 Candidate 池或系统临时态写回其私有 key
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = ToolbarLayoutStore.shared.displayMode
        lastKnownDisplayMode = toolbar.displayMode

        // 若原 delegate 已被我们的代理替换（重挂接场景），取回最原始 delegate
        let orig = (toolbar.delegate as? GerbeeToolbarProxyDelegate)?.original ?? toolbar.delegate
        originalDelegate = orig
        let proxy = GerbeeToolbarProxyDelegate(original: orig, owner: self)
        proxyDelegate = proxy
        toolbar.delegate = proxy

        applyLayout()
        refreshEnabledStates()
    }

    func detach() {
        stateTimer?.invalidate()
        stateTimer = nil
        pendingSyncWorkItem?.cancel()
        pendingSyncWorkItem = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        ToolbarContextMenuInterceptor.shared.unregister(self)
        if let tb = toolbar, let proxy = proxyDelegate, tb.delegate === proxy {
            tb.delegate = originalDelegate
        }
    }

    /// 系统固定前缀项（侧栏开关）保持最左，更新绿标保持最右；其余受管项按 items 顺序排列。
    private func isManagedItemIdentifier(_ id: NSToolbarItem.Identifier) -> Bool {
        if id == .space || id == .flexibleSpace || id == Self.searchItemIdentifier || id == Self.updateBadgeIdentifier || id == Self.sidebarToggleIdentifier { return true }
        return id.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix)
    }

    private func ourSidebarItem(in toolbar: NSToolbar) -> NSToolbarItem {
        makeToolbarItem(for: Self.sidebarToggleIdentifier, in: toolbar) ?? {
            let it = NSToolbarItem(itemIdentifier: Self.sidebarToggleIdentifier)
            it.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "侧栏")
            it.label = "侧栏"
            it.target = self
            it.action = #selector(toggleSidebarPanelClicked(_:))
            return it
        }()
    }

    func allowedToolbarItemIdentifiers() -> [NSToolbarItem.Identifier] {
        // 包含自研侧栏开关与所有命令、间距
        var ids: [NSToolbarItem.Identifier] = [Self.sidebarToggleIdentifier, .space, .flexibleSpace, Self.searchItemIdentifier, Self.updateBadgeIdentifier]
        for cmd in ToolbarCatalog.allAllowedCommandIDs {
            let id = ToolbarItemMapping.identifier(for: cmd)
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    func defaultToolbarItemIdentifiers() -> [NSToolbarItem.Identifier] {
        ToolbarCatalog.defaultLayout.map(\.toolbarItemIdentifier)
    }

    func makeToolbarItem(for itemIdentifier: NSToolbarItem.Identifier, in toolbar: NSToolbar) -> NSToolbarItem? {
        if itemIdentifier == Self.searchItemIdentifier {
            return makeSearchToolbarItem()
        }
        if itemIdentifier == Self.sidebarToggleIdentifier || itemIdentifier == .toggleSidebar {
            let id: NSToolbarItem.Identifier = itemIdentifier == Self.sidebarToggleIdentifier ? Self.sidebarToggleIdentifier : itemIdentifier
            let it = NSToolbarItem(itemIdentifier: id)
            it.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "侧栏")
            it.label = "侧栏"
            it.paletteLabel = "侧栏"
            it.toolTip = "显示或隐藏侧栏"
            it.target = self
            it.action = #selector(toggleSidebarPanelClicked(_:))
            it.isEnabled = true
            return it
        }
        if itemIdentifier == Self.updateBadgeIdentifier {
            if let fromOrig = originalDelegate?.toolbar?(toolbar, itemForItemIdentifier: itemIdentifier, willBeInsertedIntoToolbar: false),
               fromOrig.itemIdentifier == Self.updateBadgeIdentifier {
                fromOrig.label = "更新"
                updateBadgeVisibility(on: fromOrig)
                return fromOrig
            }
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
            return item
        }
        return nil
    }

    private func updateBadgeVisibility(on item: NSToolbarItem) {
        let hasUpdate = UpdateChecker.shared.availableUpdate != nil
        item.minSize = hasUpdate ? NSSize(width: 28, height: 24) : NSSize(width: 0, height: 24)
        item.maxSize = hasUpdate ? NSSize(width: 28, height: 24) : NSSize(width: 0, height: 24)
        item.isEnabled = hasUpdate
        item.view?.isHidden = !hasUpdate
        item.view?.frame = NSRect(x: 0, y: 0, width: hasUpdate ? 28 : 0, height: 24)
    }

    private func applyBadgeVisibility() {
        guard let toolbar else { return }
        let hasUpdate = UpdateChecker.shared.availableUpdate != nil
        if hasUpdate {
            for item in toolbar.items where item.itemIdentifier == Self.updateBadgeIdentifier {
                updateBadgeVisibility(on: item)
            }
        } else if !isApplyingLayout {
            for i in stride(from: toolbar.items.count - 1, through: 0, by: -1) where toolbar.items[i].itemIdentifier == Self.updateBadgeIdentifier {
                toolbar.removeItem(at: i)
            }
        }
    }

    func applyLayout() {
        guard let toolbar, let window else { return }
        // 若窗口 toolbar 被外部替换，由定时器统一跟随重挂接，绝不反写 window.toolbar
        if window.toolbar !== toolbar { return }
        // AppKit 防御：当工具栏尚未显示（窗口隐藏或工具栏隐藏）时，insertItem 进入延迟队列而不更新 _currentItems，
        // 此时调用 removeItem 会因索引越界抛 NSInternalInconsistencyException。必须等工具栏可见后再应用。
        guard window.isVisible && toolbar.isVisible else {
            needsApplyWhenVisible = true
            return
        }

        isApplyingLayout = true
        pendingSyncWorkItem?.cancel()
        pendingSyncWorkItem = nil
        pendingSync = false
        ignoreNativeSyncUntil = Date().addingTimeInterval(1.0)
        defer { isApplyingLayout = false }

        // 移除当前所有受管项（保留 com.apple.SwiftUI.* 系统前缀项如侧栏开关与分隔线）
        for i in stride(from: toolbar.items.count - 1, through: 0, by: -1) {
            if isManagedItemIdentifier(toolbar.items[i].itemIdentifier) {
                toolbar.removeItem(at: i)
            }
        }

        // 移除旧版遗留的系统 toggleSidebar / splitViewSeparator（现使用自有可折叠 HStack 侧栏，工具栏内放自研中文侧栏开关）
        for i in stride(from: toolbar.items.count - 1, through: 0, by: -1) {
            let rid = toolbar.items[i].itemIdentifier
            if rid == .toggleSidebar || rid.rawValue.contains("toggleSidebar") || rid.rawValue.contains("splitViewSeparator") {
                toolbar.removeItem(at: i)
            }
        }
        toolbar.insertItemKeepingSidebar(ourSidebarItem(in: toolbar), at: 0)
        var insertAt = 1

        // 更新绿标仅在有可用更新时插入（避免无更新时产生 0 宽占位死区与闪烁）
        if UpdateChecker.shared.availableUpdate != nil {
            toolbar.insertItem(withItemIdentifier: Self.updateBadgeIdentifier, at: insertAt)
            insertAt += 1
        }

        for slot in items {
            let id = slot.toolbarItemIdentifier
            if !slot.allowsMultipleInstances, toolbar.items.contains(where: { $0.itemIdentifier == id }) {
                continue
            }
            toolbar.insertItem(withItemIdentifier: id, at: min(insertAt, toolbar.items.count))
            insertAt += 1
        }
        applyBadgeVisibility()
        refreshEnabledStates()
    }

    private func scheduleSyncFromNativeOrder() {
        guard !isApplyingLayout, Date() >= ignoreNativeSyncUntil else { return }
        pendingSync = true
        pendingSyncWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSyncWorkItem = nil
            self.pendingSync = false
            guard !self.isApplyingLayout, Date() >= self.ignoreNativeSyncUntil else { return }
            self.syncFromNativeOrderNow()
        }
        pendingSyncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func syncFromNativeOrderNow() {
        guard let toolbar, Date() >= ignoreNativeSyncUntil, !isApplyingLayout else { return }
        var parsed: [ToolbarSlotItem] = []
        for it in toolbar.items where isManagedItemIdentifier(it.itemIdentifier) {
            if let s = ToolbarItemMapping.slot(from: it.itemIdentifier, searchID: Self.searchItemIdentifier) {
                parsed.append(s)
            }
        }
        let normalized = ToolbarCatalog.normalize(parsed)
        if normalized != items {
            _items = normalized
            ToolbarLayoutStore.shared.save(normalized, notify: false)
        }
    }

    func makeSearchToolbarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.searchItemIdentifier)
        item.label = "搜索"
        item.paletteLabel = "搜索文档"
        item.toolTip = "搜索文档内容"
        item.visibilityPriority = .low
        let field = NSSearchField(frame: NSRect(x: 0, y: 0, width: 170, height: 24))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.placeholderString = "搜索文档内容"
        field.target = self
        field.action = #selector(searchSubmitted(_:))
        field.delegate = self
        item.view = field
        item.minSize = NSSize(width: 120, height: 26)
        field.widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        searchField = field
        if let q = activeState()?.searchQuery { field.stringValue = q }
        return item
    }

    private func activeState() -> AppState? {
        if let win = window, let model = WorkspaceCoordinator.shared.windowModel(for: win) {
            return model.activeState
        }
        return WorkspaceCoordinator.shared.activeState
    }

    @objc func toggleSidebarPanelClicked(_ sender: NSToolbarItem) {
        guard activeState()?.document != nil else { return }
        NotificationCenter.default.post(name: .gerbeeToggleSidebarPanel, object: nil)
    }

    /// AppKit 原生启用态校验钩子：返回我们计算好的启用状态，避免 AppKit 默认自动校验反复改写 isEnabled 引起闪烁。
    @objc func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == .space || item.itemIdentifier == .flexibleSpace {
            if !item.isEnabled { item.isEnabled = true }
            return true
        }
        if item.itemIdentifier == Self.sidebarToggleIdentifier { return (activeState()?.document != nil) }
        guard let st = activeState() else { return item.isEnabled }
        if let slot = ToolbarItemMapping.slot(from: item.itemIdentifier, searchID: Self.searchItemIdentifier) {
            return ToolbarCatalog.isEnabled(slot, hasDocument: st.document != nil, needsPassword: st.needsPassword, canUndo: st.canUndo, canRedo: st.canRedo)
        }
        return item.isEnabled
    }

    @objc func commandInvoked(_ sender: NSToolbarItem) {
        guard sender.isEnabled else { return }
        if let cmd = ToolbarItemMapping.commandID(from: sender.itemIdentifier) {
            _ = ShortcutCenter.shared.perform(cmd)
        }
    }

    @objc private func searchSubmitted(_ sender: NSSearchField) {
        if let st = activeState() {
            st.searchQuery = sender.stringValue
            st.performSearch()
        }
    }

    func periodicRefresh() {
        if needsApplyWhenVisible, window?.isVisible == true, toolbar?.isVisible == true {
            needsApplyWhenVisible = false
            applyLayout()
            return
        }
        if let win = window, win.toolbar !== toolbar {

            GerbeeToolbarAttachmentRegistry.reattachIfNeeded(to: win)
            return
        }
        if let toolbar {
            let cur = toolbar.displayMode
            if cur != lastKnownDisplayMode {
                lastKnownDisplayMode = cur
                ToolbarLayoutStore.shared.displayMode = cur
            }
        }
        applyBadgeVisibility()
        refreshEnabledStates()
    }

    func refreshEnabledStates() {
        guard let toolbar else { return }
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
                let shouldEnable = ToolbarCatalog.isEnabled(slot, hasDocument: hasDoc, needsPassword: needsPw, canUndo: canUndo, canRedo: canRedo)
                if item.isEnabled != shouldEnable {
                    item.isEnabled = shouldEnable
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

    /// 供外部拖放（如从定制面板直接拖到顶部原生工具栏）调用：在指定索引处插入一项并立即持久化。
    @discardableResult
    func insertSlotFromDrop(_ slot: ToolbarSlotItem, at index: Int) -> Bool {
        var draft = items
        let idx = max(0, min(index, draft.count))
        // 移除非间距已有项时先移除原位置，方便直接换位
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
        if window?.isVisible == true, toolbar?.isVisible == true {
            applyLayout()
        } else {
            needsApplyWhenVisible = true
        }
        return true
    }

    func openCustomizationPanel() {
        ToolbarCustomizationPanelPresenter.shared.open(
            initialItems: ToolbarLayoutStore.shared.load(),
            window: window,
            displayMode: toolbar?.displayMode ?? ToolbarLayoutStore.shared.displayMode
        )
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

/// 原生工具栏右键菜单跟踪钩子：在用户右键菜单显示前即时中文化全部菜单项，并接入中文「自定义工具栏…」面板与显示模式切换。
@MainActor
final class ToolbarContextMenuInterceptor {
    static let shared = ToolbarContextMenuInterceptor()
    private var observer: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?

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
        // 识别是否工具栏原生右键菜单（包含 Customize Toolbar / Icon and Text 等系统 action）
        let actions = menu.items.compactMap { $0.action.map { String(describing: $0) } }
        let isToolbarMenu = actions.contains(where: { $0.contains("runToolbarCustomizationPalette") })
        guard isToolbarMenu else { return }

        // 直接重建为纯中文菜单内容（保留 menu 对象身份，避免系统窗口级别上下文菜单残留遮挡）
        menu.removeAllItems()
        let target = ToolbarContextMenuTarget.shared

        let iconText = NSMenuItem(title: "图标与文字", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        iconText.target = target
        iconText.representedObject = NSToolbar.DisplayMode.iconAndLabel.rawValue
        iconText.state = ToolbarLayoutStore.shared.displayMode == .iconAndLabel ? .on : .off
        menu.addItem(iconText)

        let iconOnly = NSMenuItem(title: "仅图标", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        iconOnly.target = target
        iconOnly.representedObject = NSToolbar.DisplayMode.iconOnly.rawValue
        iconOnly.state = ToolbarLayoutStore.shared.displayMode == .iconOnly ? .on : .off
        menu.addItem(iconOnly)

        let textOnly = NSMenuItem(title: "仅文字", action: #selector(ToolbarContextMenuTarget.setDisplayMode(_:)), keyEquivalent: "")
        textOnly.target = target
        textOnly.representedObject = NSToolbar.DisplayMode.labelOnly.rawValue
        textOnly.state = ToolbarLayoutStore.shared.displayMode == .labelOnly ? .on : .off
        menu.addItem(textOnly)

        menu.addItem(.separator())

        let sidebar = NSMenuItem(title: "显示/隐藏侧栏", action: #selector(ToolbarContextMenuTarget.toggleSidebar(_:)), keyEquivalent: "")
        sidebar.target = target
        menu.addItem(sidebar)

        let customize = NSMenuItem(title: "自定义工具栏…", action: #selector(ToolbarContextMenuTarget.openCustomization(_:)), keyEquivalent: "")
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

    private var menuTargetKey: UInt8 = 0
}


@MainActor
private final class ToolbarContextMenuTarget: NSObject {
    static let shared = ToolbarContextMenuTarget()

    @objc func setDisplayMode(_ sender: NSMenuItem) {
        let raw = sender.representedObject as? UInt ?? UInt(NSToolbar.DisplayMode.iconOnly.rawValue)
        let mode: NSToolbar.DisplayMode = raw == NSToolbar.DisplayMode.iconAndLabel.rawValue ? .iconAndLabel : (raw == NSToolbar.DisplayMode.labelOnly.rawValue ? .labelOnly : .iconOnly)
        ToolbarLayoutStore.shared.displayMode = mode
        // 应用到所有存活窗口的工具栏
        for win in NSApp.windows {
            if let tb = win.toolbar {
                tb.displayMode = mode
                if let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: win) {
                    ctrl.periodicRefresh()
                }
            }
        }
    }

    @objc func toggleSidebar(_ sender: Any?) {
        NotificationCenter.default.post(name: .gerbeeToggleSidebarPanel, object: nil)
    }

    @objc func openCustomization(_ sender: Any?) {
        ToolbarCustomizationPanelPresenter.shared.open(
            initialItems: ToolbarLayoutStore.shared.load(),
            window: NSApp.keyWindow
        )
    }
}

private struct GerbeeToolbarContextMenu {
    static let sharedIdentifier = "com.gerbee.gerbeepdf.mainToolbar"
}

// MARK: - 定制面板事务状态（支持取消与恢复默认仅在草稿上操作）

struct ToolbarDraftSlot: Identifiable, Equatable {
    let id: UUID
    var item: ToolbarSlotItem
    init(id: UUID = UUID(), item: ToolbarSlotItem) {
        self.id = id
        self.item = item
    }
}

struct ToolbarDragPayload: Codable {
    /// "existing" 表示拖的是预览条中已有的某项； "palette" 表示从下方工具网格拖入新项。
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
            // 若末尾是弹性间距/间距，附加在其后更符合直觉；追加到最前弹性间距之前如果末尾没有空间项
        }
        trimOuterSpaces()
    }

    private func trimOuterSpaces() {
        while draftSlots.first?.item.isSpace == true { draftSlots.removeFirst() }
        while draftSlots.last?.item.isSpace == true { draftSlots.removeLast() }
    }

    func removeDraftSlot(id: UUID) {
        draftSlots.removeAll { $0.id == id }
        trimOuterSpaces()
    }

    func moveDraftSlot(id: UUID, to targetID: UUID) {
        guard id != targetID,
              let fromIdx = draftSlots.firstIndex(where: { $0.id == id }),
              let toIdx = draftSlots.firstIndex(where: { $0.id == targetID }) else { return }
        let slot = draftSlots.remove(at: fromIdx)
        let insertIdx = fromIdx < toIdx ? max(0, toIdx - 1) : toIdx
        draftSlots.insert(slot, at: insertIdx)
    }

    /// 处理拖放：返回是否成功放置（false 表示目标已存在同类命令，不重复插入）。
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
            trimOuterSpaces()
            return true
        default:
            appendOrInsert(item, before: targetID)
            return true
        }
    }

    /// 拖出到工具栏区域之外移除（仅 existing 类型有效）。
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

    /// 完成：把草稿保存并应用到真实工具栏与 UserDefaults。
    func commit() {
        let normalized = ToolbarCatalog.normalize(draftItems)
        ToolbarLayoutStore.shared.displayMode = displayMode
        ToolbarLayoutStore.shared.save(normalized)
    }

    /// 取消：不写入任何配置，保证原工具栏保持不变（显式恢复以确保原生拖拽中间态也被还原）。
    func cancel() {
        // 取消时不修改 UserDefaults；若原生面板曾被短暂预览过草稿，则通过通知还原
        NotificationCenter.default.post(name: .gerbeeToolbarLayoutChanged, object: originalItems)
    }
}

// MARK: - 定制面板窗口展示器

@MainActor
final class ToolbarCustomizationPanelPresenter: NSObject, NSWindowDelegate {
    static let shared = ToolbarCustomizationPanelPresenter()

    private var panel: NSWindow?
    private var hosting: NSHostingController<ToolbarCustomizationView>?

    func open(initialItems: [ToolbarSlotItem], window anchorWindow: NSWindow?, displayMode: NSToolbar.DisplayMode? = nil) {
        // 若已打开，先关闭旧的（放弃未保存草稿）
        if let existing = panel {
            existing.delegate = nil
            existing.close()
            panel = nil
            hosting = nil
        }

        let mode = displayMode ?? ToolbarLayoutStore.shared.displayMode
        let model = ToolbarCustomizationModel(initialItems: initialItems, displayMode: mode)
        let view = ToolbarCustomizationView(
            model: model,
            onCancel: { [weak self] in self?.closePanel(commit: false) },
            onDone: { [weak self] in self?.closePanel(commit: true) }
        )
        let hc = NSHostingController(rootView: view)
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "自定义工具栏"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentViewController = hc
        w.contentMinSize = NSSize(width: 680, height: 520)
        w.level = .normal

        if let anchor = anchorWindow, anchor.isVisible {
            let af = anchor.frame
            let wf = w.frame
            let x = max(40, af.midX - wf.width / 2)
            let y = max(80, af.maxY - wf.height - 40)
            w.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            w.center()
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = w
        self.hosting = hc
        self.pendingModel = model
    }

    private var pendingModel: ToolbarCustomizationModel?

    private func closePanel(commit: Bool) {
        guard let w = panel else { return }
        if commit {
            pendingModel?.commit()
        } else {
            // 只在用户曾打开定制面板期间执行原生拖拽（外部同步导致 UserDefaults 改变）时才需要回滚；
            // 纯面板内草稿未提交前从未写入 UserDefaults，取消保持原布局即可。
            ToolbarLayoutStore.shared.save(pendingModel?.originalItems ?? ToolbarCatalog.defaultLayout)
        }
        w.delegate = nil
        w.close()
        panel = nil
        hosting = nil
        pendingModel = nil
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            // 用户点击窗口左上角红叉关闭等同于「取消」
            if self.panel != nil {
                self.closePanel(commit: false)
            }
        }
    }
}

// MARK: - SwiftUI 定制面板视图

struct ToolbarCustomizationView: View {
    @ObservedObject var model: ToolbarCustomizationModel
    let onCancel: () -> Void
    let onDone: () -> Void

    @State private var dropTargetID: UUID?
    @State private var isDropAtEnd = false
    @State private var outsideHover = false

    var body: some View {
        VStack(spacing: 0) {
            // 上半部：当前工具栏预览与可编辑布局条
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("当前工具栏")
                        .font(.headline)
                    Text("拖动调整顺序；拖出下方或点 × 移除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("显示", selection: $model.displayMode) {
                        Text("仅图标").tag(NSToolbar.DisplayMode.iconOnly)
                        Text("图标和文字").tag(NSToolbar.DisplayMode.iconAndLabel)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)

                previewStrip
                    .frame(minHeight: 92)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isDropAtEnd ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isDropAtEnd ? 2 : 1)
                    )
                    .padding(.horizontal, 20)

                Divider().padding(.horizontal, 20)
            }

            // 下半部：分类可用工具网格
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("可用工具")
                        .font(.headline)
                    Spacer()
                    Text("双击或拖入上方添加；支持固定间距与弹性间距")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ToolbarCategory.allCases, id: \.self) { cat in
                            Button {
                                model.selectedCategory = cat
                            } label: {
                                Text(cat.rawValue)
                                    .font(.callout.weight(model.selectedCategory == cat ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(
                                        model.selectedCategory == cat ? Color.accentColor.opacity(0.16) : Color.clear,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Divider().frame(height: 18).padding(.horizontal, 4)
                        ForEach([ToolbarSlotItem.space, ToolbarSlotItem.flexibleSpace], id: \.self) { space in
                            Button {
                                model.appendOrInsert(space)
                            } label: {
                                Label(space.title, systemImage: space.iconName)
                                    .font(.callout)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.secondary.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .draggable(ToolbarDragPayload(palette: space).jsonString)
                            .help("点击或拖入上方添加\(space.title)")
                        }
                    }
                    .padding(.horizontal, 20)
                }

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                        ForEach(model.selectedCategory.items, id: \.self) { item in
                            paletteTile(item)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }
            }

            Divider()

            HStack {
                Button("恢复默认") {
                    model.restoreDefaultsInDraft()
                }
                .help("把草稿还原为初始布局（点击「完成」后生效，点击「取消」则不改变当前布局）")

                Spacer()

                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("完成") {
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 680, minHeight: 520)
        // 拖出到下方工具网格区域松手时，从当前工具栏中移除该项（拖出移除）
        .dropDestination(for: String.self) { payloads, _ in
            guard let first = payloads.first else { return false }
            return model.handleDropOutsideToolbarStrip(payloadJSON: first)
        } isTargeted: { hovering in
            outsideHover = hovering
        }
    }

    private var previewStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.draftSlots) { slot in
                    draftChip(slot)
                }
                Color.clear
                    .frame(width: 40, height: 56)
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self) { payloads, _ in
                        guard let first = payloads.first else { return false }
                        let ok = model.handleDrop(payloadJSON: first, before: nil)
                        isDropAtEnd = false
                        return ok
                    } isTargeted: { targeted in
                        isDropAtEnd = targeted
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(outsideHover ? Color.accentColor.opacity(0.03) : Color.clear)
    }

    @ViewBuilder
    private func draftChip(_ slot: ToolbarDraftSlot) -> some View {
        let isTarget = dropTargetID == slot.id
        let labelContent = HStack(spacing: 4) {
            if slot.item.isSpace {
                Image(systemName: slot.item.iconName)
                    .foregroundStyle(.secondary)
                Text(slot.item.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: slot.item.iconName)
                    .font(.body)
                    .frame(width: 20, height: 20)
                if model.displayMode != .iconOnly {
                    Text(slot.item.title)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            if !slot.item.isSpace {
                Button {
                    model.removeDraftSlot(id: slot.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("从工具栏移除")
            }
        }
        .padding(.horizontal, slot.item.isSpace ? 10 : 8)
        .frame(minWidth: slot.item.isSpace ? 66 : 38, minHeight: 50)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(slot.item.isSpace ? Color.secondary.opacity(0.06) : Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isTarget ? Color.accentColor : (slot.item.isSpace ? Color.secondary.opacity(0.3) : Color.primary.opacity(0.12)),
                    style: StrokeStyle(lineWidth: isTarget ? 2 : 1, dash: slot.item.isSpace && !isTarget ? [3, 2] : [])
                )
        )

        labelContent
            .draggable(ToolbarDragPayload(existing: slot).jsonString)
            .dropDestination(for: String.self) { payloads, _ in
                guard let first = payloads.first else { return false }
                dropTargetID = nil
                return model.handleDrop(payloadJSON: first, before: slot.id)
            } isTargeted: { targeted in
                dropTargetID = targeted ? slot.id : (dropTargetID == slot.id ? nil : dropTargetID)
            }
            .contextMenu {
                Button("从工具栏移除", role: .destructive) {
                    model.removeDraftSlot(id: slot.id)
                }
            }
            .help(slot.item.title)
    }

    private func paletteTile(_ item: ToolbarSlotItem) -> some View {
        let alreadyIn = model.containsInDraft(item)
        return VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: item.iconName)
                    .font(.system(size: 24, weight: .regular))
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(alreadyIn ? Color.secondary : Color.primary)
                if alreadyIn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            Text(item.title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(alreadyIn ? Color.secondary : Color.primary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 68)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(alreadyIn ? Color.secondary.opacity(0.04) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            model.appendOrInsert(item)
        }
        .draggable(ToolbarDragPayload(palette: item).jsonString)
        .opacity(alreadyIn ? 0.6 : 1)
        .help(alreadyIn ? "\(item.title) 已在工具栏中" : "\(item.title)：拖入上方工具栏或双击添加")
    }
}


private extension NSToolbar {
    func insertItemKeepingSidebar(_ item: NSToolbarItem, at index: Int) {
        let id = item.itemIdentifier
        // 先删除同 id 项（除当前循环刚插入的外）
        for i in stride(from: self.items.count - 1, through: 0, by: -1) where self.items[i].itemIdentifier == id {
            removeItem(at: i)
        }
        insertItem(withItemIdentifier: id, at: min(index, self.items.count))
    }
}
