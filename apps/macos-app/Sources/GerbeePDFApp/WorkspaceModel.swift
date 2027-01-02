// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import Combine
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFKit
import PDFCoreKit
import PDFCompressKit
import PDFExtrasKit

// MARK: - #30 多文档标签页：应用级环境（跨窗口/标签共享）

/// 应用级共享状态：外观、页面显示模式、访达扩展状态、全局面板开关。
/// 与 `AppState`（文档级状态）拆分，多个标签/窗口共用同一个实例。
@MainActor
final class AppEnvironment: ObservableObject {
    static let shared = AppEnvironment()

    // 外观与页面显示模式（#14 / #35）
    @Published var appearance: AppAppearance = AppAppearance.load() {
        didSet { appearance.save(); appearance.apply() }
    }
    @Published var liquidGlassOpacity: Double = AppAppearance.loadLiquidGlassOpacity() {
        didSet {
            let clamped = AppAppearance.clampLiquidGlassOpacity(liquidGlassOpacity)
            if liquidGlassOpacity != clamped { liquidGlassOpacity = clamped }
            AppAppearance.saveLiquidGlassOpacity(clamped)
            NotificationCenter.default.post(name: .gerbeeAppearanceChanged, object: appearance)
        }
    }
    @Published var liquidGlassTintHex: String? = AppAppearance.loadLiquidGlassTintHex() {
        didSet {
            let normalized = AppAppearance.normalizeLiquidGlassTintHex(liquidGlassTintHex)
            if normalized != liquidGlassTintHex { liquidGlassTintHex = normalized }
            AppAppearance.saveLiquidGlassTintHex(normalized)
            NotificationCenter.default.post(name: .gerbeeAppearanceChanged, object: appearance)
        }
    }
    func resetLiquidGlassAppearance() {
        liquidGlassTintHex = nil
        liquidGlassOpacity = AppAppearance.defaultLiquidGlassOpacity
    }

    @Published var pdfDisplayMode: GerbeePDFDisplayMode = GerbeePDFDisplayMode.load() {
        didSet {
            pdfDisplayMode.save()
            NotificationCenter.default.post(name: .gerbeeDisplayModeChanged, object: pdfDisplayMode)
        }
    }

    // 访达扩展状态
    @Published var extensionEnabled: Bool = FinderExtensionManager.isExtensionEnabled()
    @Published var extensionNote: String?

    // 全局面板（由壳层呈现，与具体标签无关）
    @Published var showAbout = false
    @Published var showSettings = false
    @Published var showFinderGuide = false
    /// 无活动标签时由菜单/快捷键触发的面板请求
    @Published var showImportSheet = false
    @Published var showBatchPrintSheet = false
    @Published var showMergeSheet = false
    @Published var showRenameSheet = false
    @Published var showRepairSheet = false
    @Published var showWorkflowBatchSheet = false
    /// 指定由哪一个窗口承接应用级弹窗，避免多窗口同时弹出重复 sheet（M-03）
    @Published var modalWindowID: UUID?
    /// 打开设置面板时预选的 Tab（例如 "shortcuts"，避免首次弹窗漏收通知，M-14）
    @Published var requestedSettingsTab: String?

    func present(_ flag: ReferenceWritableKeyPath<AppEnvironment, Bool>) {
        modalWindowID = WorkspaceCoordinator.shared.keyWindowModel.id
        self[keyPath: flag] = true
    }

    private init() {}
}

/// 新生成文档的独立暂存目录；不借用来源标签的历史目录，接管失败时只清理本次结果。
struct GeneratedDocumentOutput: Sendable {
    let directoryURL: URL
    let fileURL: URL

    init(displayName: String) throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-generated-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        fileURL = directoryURL.appendingPathComponent(URL(fileURLWithPath: displayName).lastPathComponent)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

// MARK: - #30 多文档标签页：标签模型

/// 一个打开的文档标签：拥有独立 `AppState`，切换标签/拖出窗口时整个对象原样迁移，不重建文档状态。
@MainActor
final class DocumentTab: ObservableObject, Identifiable {
    let id = UUID()
    let state: AppState
    /// 标签所在窗口模型（弱引用，窗口模型强持有 tabs）
    weak var windowModel: WorkspaceWindowModel?

    private var stateCancellable: AnyCancellable?

    init(state: AppState) {
        self.state = state
        // 转发文档状态变化，让标签标题/脏标记/锁图标实时刷新
        stateCancellable = state.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    convenience init() {
        self.init(state: AppState())
    }

    /// 标签显示标题：使用原始文件名（临时转换文档显示原文件名，而非随机临时名）。
    var title: String {
        state.displayFileName
    }

    var isDirty: Bool {
        state.hasUnsavedChanges || state.hasUnappliedTextEdits || state.hasUnappliedRichMediaEdits
    }

    var hasDocument: Bool {
        state.document != nil || state.needsPassword
    }
}

// MARK: - #30 多文档标签页：窗口级标签集合

/// 一个窗口（主窗口或拖出的独立窗口）的标签集合与活动标签。
@MainActor
final class WorkspaceWindowModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published var tabs: [DocumentTab] = []
    @Published var activeTabID: UUID?
    /// 后台拖入转换图片 / Office 文档时的轻量进度提示（Issue #34）。
    @Published var importProgressMessage: String?
    /// 进行中的后台导入任务计数，防止连续多次拖入时先结束的任务过早清掉进度提示。
    var activeImportCount: Int = 0
    /// 空窗口工具任务的承载状态由壳层登记，关闭/退出也必须检查其任务队列。
    weak var fallbackState: AppState?
    var hasPendingTasks: Bool {
        activeImportCount > 0 || fallbackState?.hasPendingTasks == true || tabs.contains { $0.state.hasPendingTasks }
    }
    /// 标签栏真实几何追踪器（仅保存弱引用 NSView，拖放结束时实时读取 window 坐标系 frame）。
    let tabBarGeometry = TabBarGeometryTracker()
    weak var nsWindow: NSWindow?
    /// 主窗口标记（SwiftUI 单 `Window` 场景创建的那个窗口）
    let isMain: Bool

    private var activeTabCancellable: AnyCancellable?

    nonisolated init(isMain: Bool = false) {
        self.isMain = isMain
    }

    var activeTab: DocumentTab? {
        if let id = activeTabID, let tab = tabs.first(where: { $0.id == id }) { return tab }
        return tabs.first
    }

    var activeState: AppState? { activeTab?.state }

    var activeIndex: Int? {
        guard let id = activeTabID ?? tabs.first?.id else { return nil }
        return tabs.firstIndex(where: { $0.id == id })
    }

    func tab(withID id: UUID) -> DocumentTab? {
        tabs.first(where: { $0.id == id })
    }

    /// 转发当前活动标签的状态变化，使菜单栏禁用态与标题实时同步（M-01）。
    func rebindActiveTabObserver() {
        activeTabCancellable = activeTab?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// 追加标签并激活。
    @discardableResult
    func append(_ tab: DocumentTab, activate: Bool = true) -> DocumentTab {
        tab.windowModel = self
        tab.state.windowModel = self
        tabs.append(tab)
        if activate { activeTabID = tab.id }
        rebindActiveTabObserver()
        return tab
    }

    func remove(_ tab: DocumentTab) {
        guard let idx = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasActive = (activeTabID == tab.id) || activeTabID == nil
        tabs.remove(at: idx)
        tab.windowModel = nil
        tab.state.windowModel = nil
        if wasActive {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                activeTabID = tabs[min(idx, tabs.count - 1)].id
            }
        }
        rebindActiveTabObserver()
    }
}

// MARK: - #30 多文档标签页：协调器

/// 应用级标签协调器：管理所有窗口的标签生命周期、多文件打开、拖出/合并、关闭/退出确认。
@MainActor
final class WorkspaceCoordinator: ObservableObject {
    static let shared = WorkspaceCoordinator()

    /// 所有窗口模型（主窗口排在首位）。
    @Published var windows: [WorkspaceWindowModel] = []
    /// 独立窗口的 NSWindow 强引用（关闭时移除）
    private var detachedWindows: [UUID: NSWindow] = [:]
    private var windowDelegates: [UUID: DetachedWindowDelegate] = [:]
    /// 转发各窗口的 tabs / activeTab / activeState 变更，让 SwiftUI `.commands` 实时刷新并同步快捷键（M-01）
    private var windowCancellables: [UUID: AnyCancellable] = [:]
    private var keyWindowObserver: NSObjectProtocol?
    private var menuRefreshWork: DispatchWorkItem?
    /// NSAlert/NSSavePanel 会重入主事件循环；关闭确认期间拒绝再次关闭，且结束前检查集合是否变化。
    private var isConfirmingClose = false

    private init() {
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.notifyCommandsStateChanged()
            }
        }
    }

    private func observeWindowModel(_ model: WorkspaceWindowModel) {
        guard windowCancellables[model.id] == nil else { return }
        windowCancellables[model.id] = model.objectWillChange.sink { [weak self] _ in
            self?.notifyCommandsStateChanged()
        }
    }

    private func unobserveWindowModel(_ model: WorkspaceWindowModel) {
        windowCancellables.removeValue(forKey: model.id)
    }

    /// 通知 SwiftUI `.commands` 刷新菜单启用态，并在重建后补写 AppKit 快捷键显示（防止被 SwiftUI 清空，M-01）。
    func notifyCommandsStateChanged() {
        objectWillChange.send()
        scheduleMenuShortcutRefresh()
    }

    func scheduleMenuShortcutRefresh() {
        menuRefreshWork?.cancel()
        let work = DispatchWorkItem {
            Task { @MainActor in
                AppDelegate.refreshMenuShortcuts()
            }
        }
        menuRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    // MARK: 窗口注册

    /// 主窗口模型（不存在则创建）。
    var mainWindow: WorkspaceWindowModel {
        if let existing = windows.first(where: { $0.isMain }) { return existing }
        let model = WorkspaceWindowModel(isMain: true)
        windows.insert(model, at: 0)
        observeWindowModel(model)
        return model
    }

    func register(mainWindow window: NSWindow) {
        let model = mainWindow
        if model.nsWindow !== window {
            model.nsWindow = window
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            installMainCloseIntercept(on: window, model: model)
        }
    }

    func windowModel(for window: NSWindow) -> WorkspaceWindowModel? {
        windows.first(where: { $0.nsWindow === window })
    }

    /// 当前 key window 对应的窗口模型；没有时回退主窗口（命令行测试尚未启动 NSApp 时安全跳过）。
    var keyWindowModel: WorkspaceWindowModel {
        if let app = NSApp {
            if let key = app.keyWindow, let model = windowModel(for: key) { return model }
            if let main = app.mainWindow, let model = windowModel(for: main) { return model }
        }
        return mainWindow
    }

    var activeState: AppState? {
        keyWindowModel.activeState
    }

    var activeTab: DocumentTab? {
        keyWindowModel.activeTab
    }

    // MARK: 打开文档为标签

    /// 把一个已准备好的文件打开为新标签（PDF / 图片 / 可转换文档统一入口）。
    @discardableResult
    func openFile(_ url: URL, in window: WorkspaceWindowModel? = nil,
                  activate: Bool = true, password: String? = nil,
                  displayName: String? = nil) -> DocumentTab? {
        let target = window ?? keyWindowModel
        let state = AppState()
        if let displayName { state.originalDisplayName = displayName }
        let tab = DocumentTab(state: state)
        target.append(tab, activate: false)
        state.open(url: url, password: password)
        if state.document == nil && !state.needsPassword {
            // 打开失败（非密码态）：移除空标签并保留错误提示
            let err = state.openError
            target.remove(tab)
            if let err {
                if activate { WorkStatusPresenter.showError(err, in: target) }
            }
            return nil
        }
        if state.needsPassword && state.originalDisplayName == nil {
            state.originalDisplayName = url.lastPathComponent
        }
        if activate {
            target.activeTabID = tab.id
            target.rebindActiveTabObserver()
        }
        return tab
    }

    /// 把工具新生成的 PDF 作为未保存文档打开；目录归结果标签，关闭来源/兄弟标签不会删除它。
    @discardableResult
    func openGeneratedDocument(_ output: GeneratedDocumentOutput,
                               in window: WorkspaceWindowModel? = nil,
                               displayName: String,
                               outputAnchorURL: URL? = nil,
                               password: String? = nil) -> DocumentTab? {
        guard let tab = openFile(output.fileURL, in: window, activate: true,
                                 password: password, displayName: displayName) else {
            output.cleanup()
            return nil
        }
        guard tab.state.document != nil else {
            tab.state.dispose()
            tab.windowModel?.remove(tab)
            output.cleanup()
            return nil
        }
        tab.state.adoptGeneratedDocument(output, displayName: displayName,
                                         outputAnchorURL: outputAnchorURL)
        return tab
    }

    /// 打开多个文件：每个可打开文件创建一个标签（不再自动合并）。
    /// 支持扩展图片（含多页 TIFF、ICO、SVG、HEIC、WebP 等）与 Office 文档（自动检测 LibreOffice），
    /// 转换期间显示 Loading Toast，失败/不支持时给出明确原因。
    func openDocuments(_ urls: [URL], in window: WorkspaceWindowModel? = nil) {
        guard !urls.isEmpty else { return }
        let target = window ?? keyWindowModel
        let batch = urls
        Task { @MainActor [weak self] in
            guard let self else { return }
            var failures: [(String, String)] = []
            var firstOpened: DocumentTab?
            target.activeImportCount += 1
            defer {
                target.activeImportCount = max(0, target.activeImportCount - 1)
                if target.activeImportCount == 0 {
                    target.importProgressMessage = nil
                }
            }

            for (idx, url) in batch.enumerated() {
                let name = url.lastPathComponent
                guard FileManager.default.fileExists(atPath: url.path) else {
                    failures.append((name, "文件不存在"))
                    continue
                }
                let ext = url.pathExtension.lowercased()
                if ext == "pdf" {
                    let tab = self.openFile(url, in: target, activate: false)
                    if let tab {
                        firstOpened = firstOpened ?? tab
                    } else {
                        failures.append((name, "无法打开（文件可能已损坏）"))
                    }
                } else if ImageSupport.isSupportedImage(url) {
                    target.importProgressMessage = batch.count > 1
                        ? "正在转换图片 (\(idx + 1)/\(batch.count))：\(name)…"
                        : "正在转换图片：\(name)…"
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("gerbee-\(UUID().uuidString)-\(url.deletingPathExtension().lastPathComponent).pdf")
                    let res: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                        do {
                            try PDFPageBuilder.writeImagePDF(images: [url], outputURL: tmp)
                            return .success(())
                        } catch {
                            return .failure(error)
                        }
                    }.value
                    switch res {
                    case .success:
                        let tab = self.openFile(tmp, in: target, activate: false, displayName: name)
                        if let tab { firstOpened = firstOpened ?? tab }
                        else { failures.append((name, "生成的临时 PDF 无法打开")) }
                    case .failure(let err):
                        failures.append((name, err.localizedDescription))
                    }
                } else if PDFImportService.isSupported(url) {
                    target.importProgressMessage = batch.count > 1
                        ? "正在转换文档 (\(idx + 1)/\(batch.count))：\(name)…"
                        : "正在转换文档：\(name)…"
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("gerbee-\(UUID().uuidString)-\(url.deletingPathExtension().lastPathComponent)-转换.pdf")
                    let res: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
                        do {
                            let pages = try PDFImportService.importToPDF(
                                inputURL: url,
                                outputURL: tmp,
                                options: PDFImportService.Options(useLibreOffice: true)
                            )
                            return .success(pages)
                        } catch {
                            return .failure(error)
                        }
                    }.value
                    switch res {
                    case .success:
                        let tab = self.openFile(tmp, in: target, activate: false, displayName: name)
                        if let tab { firstOpened = firstOpened ?? tab }
                        else { failures.append((name, "转换后的 PDF 无法打开")) }
                    case .failure(let err):
                        failures.append((name, err.localizedDescription))
                    }
                } else {
                    failures.append((name, "不支持的文件格式（.\(ext.isEmpty ? "无扩展名" : ext)）"))
                }
            }
            if let first = firstOpened {
                target.activeTabID = first.id
                target.rebindActiveTabObserver()
            }
            if !failures.isEmpty {
                let detail = failures.map { "\($0.0)：\($0.1)" }.joined(separator: "\n")
                let title = failures.count == 1 ? "无法打开 \(failures[0].0)" : "有 \(failures.count) 个文件未能打开"
                if firstOpened == nil {
                    WorkStatusPresenter.showError("\(title)\n\n\(detail)", in: target)
                } else if let active = target.activeTab {
                    active.state.toast = failures.count == 1
                        ? "未能打开 \(failures[0].0)：\(failures[0].1)"
                        : "已跳过 \(failures.count) 个无法打开的文件"
                    active.state.errorMessage = "\(title)\n\n\(detail)"
                }
            }
        }
    }

    // MARK: 标签切换 / 重排

    func activate(_ tab: DocumentTab, in window: WorkspaceWindowModel? = nil) {
        guard let model = tab.windowModel ?? window else { return }
        if model.tabs.contains(where: { $0.id == tab.id }) {
            if let old = model.activeTab, old.id != tab.id {
                RichMediaPlayerController.shared.stop(forOwnerDocumentID: old.state.id)
            }
            model.activeTabID = tab.id
            model.rebindActiveTabObserver()
        }
    }

    func moveTab(_ tabID: UUID, toIndex: Int, in window: WorkspaceWindowModel) {
        guard let from = window.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let to = min(max(0, toIndex), window.tabs.count - 1)
        guard from != to else { return }
        let tab = window.tabs.remove(at: from)
        window.tabs.insert(tab, at: to)
        window.activeTabID = tab.id
        window.rebindActiveTabObserver()
    }

    func selectNextTab(in window: WorkspaceWindowModel? = nil) {
        let model = window ?? keyWindowModel
        guard model.tabs.count > 1, let idx = model.activeIndex else { return }
        let oldStateID = model.tabs[idx].state.id
        let nextTab = model.tabs[(idx + 1) % model.tabs.count]
        if nextTab.state.id != oldStateID {
            RichMediaPlayerController.shared.stop(forOwnerDocumentID: oldStateID)
        }
        model.activeTabID = nextTab.id
        model.rebindActiveTabObserver()
    }

    func selectPreviousTab(in window: WorkspaceWindowModel? = nil) {
        let model = window ?? keyWindowModel
        guard model.tabs.count > 1, let idx = model.activeIndex else { return }
        let oldStateID = model.tabs[idx].state.id
        let prevTab = model.tabs[(idx - 1 + model.tabs.count) % model.tabs.count]
        if prevTab.state.id != oldStateID {
            RichMediaPlayerController.shared.stop(forOwnerDocumentID: oldStateID)
        }
        model.activeTabID = prevTab.id
        model.rebindActiveTabObserver()
    }

    // MARK: 关闭标签

    private func showCloseBlocked(_ message: String, in window: WorkspaceWindowModel) {
        (window.activeState ?? window.fallbackState)?.showToast(message)
    }

    private func canCloseWhileIdle(_ models: [WorkspaceWindowModel]) -> Bool {
        guard let busy = models.first(where: { $0.hasPendingTasks }) else { return true }
        showCloseBlocked("当前有后台任务正在处理或排队，请等待完成，或取消任务后再关闭。", in: busy)
        return false
    }

    /// 关闭标签：运行中/排队中的来源不能释放；确认重入或标签迁移时保留文档。
    @discardableResult
    func closeTab(_ tab: DocumentTab, in window: WorkspaceWindowModel? = nil) -> Bool {
        guard !isConfirmingClose, let model = tab.windowModel ?? window,
              model.tabs.contains(where: { $0 === tab }) else { return false }
        guard !tab.state.hasPendingTasks else {
            showCloseBlocked("当前标签仍有后台任务，请等待完成，或取消任务后再关闭。", in: model)
            return false
        }
        if model.tabs.count == 1 && !model.isMain && !canCloseWhileIdle([model]) { return false }
        isConfirmingClose = true
        defer { isConfirmingClose = false }
        guard tab.state.confirmSaveOrDiscardIfNeeded(promptTitle: "关闭标签「\(tab.title)」前是否保存修改？"),
              !tab.state.hasPendingTasks, tab.windowModel === model,
              model.tabs.contains(where: { $0 === tab }) else { return false }
        if model.tabs.count == 1 && !model.isMain && !canCloseWhileIdle([model]) { return false }
        if tab.state.isTextEditMode { tab.state.isTextEditMode = false }
        if tab.state.isRichMediaMode { tab.state.isRichMediaMode = false }
        tab.state.dispose()
        model.remove(tab)
        if model.tabs.isEmpty && !model.isMain {
            closeDetachedWindow(for: model)
        }
        return true
    }

    /// 关闭窗口内所有标签：先拒绝后台任务，模态确认重入后必须复核当前标签集合，不能仅清理旧快照。
    func closeAllTabs(in window: WorkspaceWindowModel) -> Bool {
        guard !isConfirmingClose, canCloseWhileIdle([window]) else { return false }
        isConfirmingClose = true
        defer { isConfirmingClose = false }
        let ordered = window.tabs
        let expectedIDs = ordered.map(\.id)
        for tab in ordered {
            guard tab.state.confirmSaveOrDiscardIfNeeded(promptTitle: "关闭「\(tab.title)」前是否保存修改？") else { return false }
            guard canCloseWhileIdle([window]), window.tabs.map(\.id) == expectedIDs else {
                showCloseBlocked("确认期间文档或任务已变化，请检查所有标签后再次关闭。", in: window)
                return false
            }
        }
        guard canCloseWhileIdle([window]), window.tabs.map(\.id) == expectedIDs else { return false }
        for tab in window.tabs {
            if tab.state.isTextEditMode { tab.state.isTextEditMode = false }
            if tab.state.isRichMediaMode { tab.state.isRichMediaMode = false }
            tab.state.dispose()
            window.remove(tab)
        }
        window.fallbackState?.cleanupTemporaryHistory()
        return true
    }

    // MARK: 拖出为独立窗口

    /// 把标签从当前窗口迁移到新建的独立 NSWindow（保留同一个 DocumentTab / AppState，不重建状态）。
    @discardableResult
    func detach(tab: DocumentTab, from sourceWindow: WorkspaceWindowModel, at screenPoint: NSPoint? = nil) -> NSWindow? {
        guard sourceWindow.tabs.contains(where: { $0.id == tab.id }) else { return nil }
        // 独立窗口只剩这一个标签时不拆（否则立刻又建一个同样的窗口）；主窗口允许拖出后留下空态
        if sourceWindow.tabs.count <= 1 && !sourceWindow.isMain { return nil }
        sourceWindow.remove(tab)
        let newModel = WorkspaceWindowModel(isMain: false)
        newModel.append(tab, activate: true)
        return presentDetachedWindow(model: newModel, near: screenPoint, size: sourceWindow.nsWindow?.frame.size)
    }

    /// 创建一个只含该标签的独立窗口（右键菜单「在新窗口中打开」）。
    @discardableResult
    func openInNewWindow(tab: DocumentTab, from sourceWindow: WorkspaceWindowModel) -> NSWindow? {
        detach(tab: tab, from: sourceWindow, at: nil)
    }

    /// 在独立窗口中呈现。
    @discardableResult
    private func presentDetachedWindow(model: WorkspaceWindowModel, near point: NSPoint?, size: CGSize? = nil) -> NSWindow {
        let w = min(max(size?.width ?? 1100, 900), 1800)
        let h = min(max(size?.height ?? 760, 620), 1400)
        let screen = point.flatMap { p in NSScreen.screens.first(where: { $0.visibleFrame.contains(p) }) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin: NSPoint
        if let point {
            origin = NSPoint(
                x: min(max(visible.minX + 8, point.x - 60), max(visible.minX + 8, visible.maxX - w - 8)),
                y: min(max(visible.minY + 8, point.y - 20), max(visible.minY + 8, visible.maxY - h - 8))
            )
        } else {
            origin = NSPoint(x: visible.midX - w / 2, y: visible.midY - h / 2)
        }
        let window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: w, height: h)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = model.activeTab?.title ?? "GerbeePDF"
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 520)
        window.configureForGerbeeMainWindow()
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "com.gerbee.gerbeepdf.mainToolbar")
        LiquidGlassWindowCoordinator.shared.register(window)
        GerbeeToolbarAttachmentRegistry.attach(to: window)

        let hosting = NSHostingView(rootView: WorkspaceShellView(windowModel: model)
            .environmentObject(self)
            .environmentObject(AppEnvironment.shared)
            .environmentObject(UpdateChecker.shared))
        window.contentView = hosting
        let delegate = DetachedWindowDelegate(model: model)
        window.delegate = delegate
        model.nsWindow = window
        windowDelegates[model.id] = delegate
        detachedWindows[model.id] = window
        windows.append(model)
        observeWindowModel(model)
        window.centerIfOffscreen()
        window.makeKeyAndOrderFront(nil)
        notifyCommandsStateChanged()
        return window
    }

    private func closeDetachedWindow(for model: WorkspaceWindowModel) {
        model.fallbackState?.dispose()
        if let window = detachedWindows[model.id] ?? model.nsWindow {
            window.delegate = nil
            window.close()
        }
        unobserveWindowModel(model)
        detachedWindows.removeValue(forKey: model.id)
        windowDelegates.removeValue(forKey: model.id)
        windows.removeAll { $0.id == model.id }
        notifyCommandsStateChanged()
    }

    /// 独立窗口系统关闭（红叉/⌘W）确认：取消返回 false；通过则清理标签并移出注册表（由 AppKit 完成关窗）。
    func handleDetachedWindowShouldClose(_ model: WorkspaceWindowModel) -> Bool {
        guard closeAllTabs(in: model) else { return false }
        model.fallbackState?.dispose()
        unobserveWindowModel(model)
        detachedWindows.removeValue(forKey: model.id)
        windowDelegates.removeValue(forKey: model.id)
        windows.removeAll { $0.id == model.id }
        notifyCommandsStateChanged()
        return true
    }

    /// 关闭独立窗口（含未保存确认）。
    func requestCloseDetachedWindow(_ model: WorkspaceWindowModel) -> Bool {
        guard closeAllTabs(in: model) else { return false }
        closeDetachedWindow(for: model)
        return true
    }

    // MARK: 拖入/合并回窗口

    /// 把标签从源窗口迁移到目标窗口（拖回或跨窗口合并）。
    @discardableResult
    func attach(tab: DocumentTab, to targetWindow: WorkspaceWindowModel, at index: Int? = nil) -> Bool {
        guard let source = tab.windowModel else {
            if index != nil { moveTab(tab.id, toIndex: index!, in: targetWindow) }
            return true
        }
        if source.id == targetWindow.id {
            if let index { moveTab(tab.id, toIndex: index, in: targetWindow) }
            else { targetWindow.activeTabID = tab.id }
            return true
        }
        guard let idx = source.tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        source.tabs.remove(at: idx)
        if source.activeTabID == tab.id {
            source.activeTabID = source.tabs.isEmpty ? nil : source.tabs[min(idx, source.tabs.count - 1)].id
        }
        source.rebindActiveTabObserver()
        tab.windowModel = targetWindow
        tab.state.windowModel = targetWindow
        if let index, index >= 0, index <= targetWindow.tabs.count {
            targetWindow.tabs.insert(tab, at: index)
        } else {
            targetWindow.tabs.append(tab)
        }
        targetWindow.activeTabID = tab.id
        targetWindow.rebindActiveTabObserver()
        if source.tabs.isEmpty && !source.isMain && !source.hasPendingTasks {
            closeDetachedWindow(for: source)
        }
        return true
    }

    // MARK: 退出确认与清理

    private struct CloseConfirmationSnapshot: Equatable {
        let windowID: UUID
        let tabIDs: [UUID]
    }

    private func closeConfirmationSnapshot() -> [CloseConfirmationSnapshot] {
        windows.map { CloseConfirmationSnapshot(windowID: $0.id, tabIDs: $0.tabs.map(\.id)) }
    }

    /// 主窗口红叉到 applicationShouldTerminate 之间仍须验证集合与任务未变化，不能盲目信任旧确认。
    private var terminateConfirmedSnapshot: [CloseConfirmationSnapshot]?

    func markTerminateConfirmed() { terminateConfirmedSnapshot = closeConfirmationSnapshot() }
    func consumeTerminateConfirmed() -> Bool {
        let snapshot = terminateConfirmedSnapshot
        terminateConfirmedSnapshot = nil
        guard let snapshot else { return false }
        return snapshot == closeConfirmationSnapshot() && !windows.contains(where: { $0.hasPendingTasks })
    }

    /// ⌘Q / 退出应用：确认前后均检查所有窗口任务与实时集合；重入或生成新标签时保留全部文档。
    func confirmAllBeforeTerminate() -> Bool {
        guard !isConfirmingClose else { return false }
        guard canCloseWhileIdle(windows) else {
            terminateConfirmedSnapshot = nil
            return false
        }
        if consumeTerminateConfirmed() { return true }
        isConfirmingClose = true
        defer { isConfirmingClose = false }
        let expected = closeConfirmationSnapshot()
        for model in windows {
            for tab in model.tabs {
                guard tab.state.confirmSaveOrDiscardIfNeeded(promptTitle: "退出前是否保存「\(tab.title)」的修改？") else { return false }
                guard canCloseWhileIdle(windows), closeConfirmationSnapshot() == expected else {
                    showCloseBlocked("确认期间文档或任务已变化，请检查所有标签后再次退出。", in: model)
                    return false
                }
            }
        }
        guard canCloseWhileIdle(windows), closeConfirmationSnapshot() == expected else { return false }
        for model in windows {
            for tab in model.tabs where tab.state.isTextEditMode || tab.state.isRichMediaMode {
                tab.state.isTextEditMode = false
                tab.state.isRichMediaMode = false
            }
        }
        return true
    }

    func cleanupAll() {
        for model in windows {
            model.fallbackState?.dispose()
            for tab in model.tabs {
                tab.state.dispose()
            }
        }
        for (_, window) in detachedWindows {
            window.delegate = nil
            window.close()
        }
        detachedWindows.removeAll()
        windowDelegates.removeAll()
    }

    /// `applicationShouldHandleReopen`：只恢复主窗口，不把所有独立窗口一起弹到前台。
    func restoreMainWindowIfNeeded() {
        if let main = mainWindow.nsWindow, !main.isVisible, main.frame.width > 0 {
            // 主窗口曾关闭且未释放：直接重新打开主窗口
            main.orderFront(nil)
        } else if mainWindow.nsWindow == nil {
            _ = MainWindowController.shared.ensureMainWindow()
        } else if let main = mainWindow.nsWindow {
            if main.isMiniaturized { main.deminiaturize(nil) }
            main.makeKeyAndOrderFront(nil)
        } else if let other = NSApp.windows.first(where: { $0.canBecomeKey && $0.isVisible }) {
            other.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: 主窗口关闭拦截（红叉）

    private func installMainCloseIntercept(on window: NSWindow, model: WorkspaceWindowModel) {
        guard let closeButton = window.standardWindowButton(.closeButton) else { return }
        let proxy = MainWindowCloseProxy(model: model)
        objc_setAssociatedObject(window, &MainWindowCloseProxy.associationKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        closeButton.target = proxy
        closeButton.action = #selector(MainWindowCloseProxy.handleCloseClick(_:))
    }
}

/// 主窗口红叉点击：逐个确认所有标签的未保存修改；取消则中止关闭；确认后关闭窗口（应用不退出，可从 Dock 重新打开）。
final class MainWindowCloseProxy: NSObject {
    static var associationKey: UInt8 = 0
    weak var model: WorkspaceWindowModel?
    init(model: WorkspaceWindowModel) { self.model = model }

    @MainActor @objc func handleCloseClick(_ sender: Any?) {
        guard let model else { return }
        // 如果还有独立窗口，只关闭主窗口
        guard let window = model.nsWindow else { return }
        let hasDetached = WorkspaceCoordinator.shared.windows.contains { !$0.isMain && !$0.tabs.isEmpty }
        if hasDetached {
            if WorkspaceCoordinator.shared.closeAllTabs(in: model) {
                window.close()
            }
        } else {
            if WorkspaceCoordinator.shared.confirmAllBeforeTerminate() {
                WorkspaceCoordinator.shared.markTerminateConfirmed()
                NSApp.terminate(nil)
            }
        }
    }
}

/// 工具：在目标窗口当前标签上显示错误（没有标签时用独立 alert）。
enum WorkStatusPresenter {
    @MainActor
    static func showError(_ message: String, in window: WorkspaceWindowModel) {
        if let state = window.activeState {
            state.errorMessage = message
        } else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法打开文档"
            alert.informativeText = message
            alert.runModal()
        }
    }
}

// MARK: - 独立窗口 NSWindowDelegate

final class DetachedWindowDelegate: NSObject, NSWindowDelegate {
    let model: WorkspaceWindowModel
    init(model: WorkspaceWindowModel) { self.model = model }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            WorkspaceCoordinator.shared.handleDetachedWindowShouldClose(model)
        }
    }
}

// MARK: - 标签栏与窗口壳层

/// 窗口根视图：顶部自建标签栏 + 当前标签内容（注入该标签独立的 AppState）。
struct WorkspaceShellView: View {
    @ObservedObject var windowModel: WorkspaceWindowModel
    @EnvironmentObject var coordinator: WorkspaceCoordinator
    @EnvironmentObject var env: AppEnvironment
    @EnvironmentObject var updater: UpdateChecker
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    /// 窗口级持久化兜底状态：无标签时承接导入/合并/重命名/修复/批量工作流的进度与提示，避免每次渲染重建 AppState()（M-03/M-04）。
    @StateObject private var fallbackState = AppState()

    private var sheetState: AppState {
        windowModel.activeState ?? fallbackState
    }

    /// 多窗口隔离：全局弹窗只由当前指定窗口（或 key window）弹出一次，避免所有窗口同时弹出重复 sheet（M-03）。
    private var isModalHost: Bool {
        if let targetID = env.modalWindowID {
            return windowModel.id == targetID
        }
        if let app = NSApp {
            if let key = app.keyWindow, let model = coordinator.windowModel(for: key) {
                return windowModel.id == model.id
            }
            if let main = app.mainWindow, let model = coordinator.windowModel(for: main) {
                return windowModel.id == model.id
            }
        }
        if let mainModel = coordinator.windows.first(where: { $0.isMain }) {
            return windowModel.id == mainModel.id
        }
        return windowModel.isMain || windowModel.id == coordinator.windows.first?.id
    }

    private func modalBinding(_ keyPath: ReferenceWritableKeyPath<AppEnvironment, Bool>) -> Binding<Bool> {
        Binding(
            get: { isModalHost && env[keyPath: keyPath] },
            set: { newValue in
                if !newValue { env[keyPath: keyPath] = false }
                else { env.present(keyPath) }
            }
        )
    }

    private var updateSheetBinding: Binding<Bool> {
        Binding(
            get: { isModalHost && updater.showUpdateSheet },
            set: { newValue in
                if !newValue { updater.showUpdateSheet = false }
                else {
                    env.modalWindowID = coordinator.keyWindowModel.id
                    updater.showUpdateSheet = true
                }
            }
        )
    }

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        ZStack {
            LiquidGlassWindowBackdrop()
            // 前景严格遵守原生顶部安全区（位于 NSToolbar / contentLayoutRect 以下）；
            // 低强度液体玻璃时背景透出桌面或后方窗口，PDF 正文绝不进入顶部工具栏或标签行。
            VStack(spacing: 0) {
                if !windowModel.tabs.isEmpty {
                    DocumentTabBar(windowModel: windowModel)
                    if !isGlass {
                        Divider()
                    }
                }
                Group {
                    if let tab = windowModel.activeTab {
                        ContentView()
                            .environmentObject(tab.state)
                            .environmentObject(env)
                            .environmentObject(updater)
                            .id(tab.id)   // 按标签重建视图子树，避免 Coordinator / PDFViewWrapper 持有旧 state
                    } else {
                        ShellEmptyStateView()
                            .environmentObject(env)
                            .environmentObject(updater)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            if let importMsg = windowModel.importProgressMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(importMsg).font(.callout)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .gerbeeLiquidGlassCapsule(interactive: false)
                    .background(isGlass ? AnyShapeStyle(.clear) : AnyShapeStyle(.regularMaterial), in: Capsule())
                    .shadow(radius: 10)
                    .padding(.bottom, 26)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            // 无标签时展示兜底状态执行的后台任务进度（例如空态导入/合并/修复）
            if windowModel.activeTab == nil && fallbackState.isBusy {
                Color.black.opacity(0.2).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView(value: fallbackState.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 280)
                    Text(fallbackState.busyMessage).font(.headline)
                    Text("\(Int(fallbackState.progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    Button("取消当前操作") { fallbackState.cancelActiveTask() }.controlSize(.small)
                }
                .padding(24)
                .gerbeeLiquidGlassSurface(cornerRadius: 18, paddingH: 0, paddingV: 0)
                .background(isGlass ? AnyShapeStyle(.clear) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 18))
                .shadow(radius: 20)
            }
        }
        .frame(minWidth: 640, minHeight: 520)
        .modifier(EnableFullScreenModifier())
        .onAppear {
            fallbackState.windowModel = windowModel
            windowModel.fallbackState = fallbackState
            FinderRequestBridge.start()
            env.appearance.apply()
            ShortcutCenter.shared.start()
            AppDelegate.refreshMenuShortcuts()
            NSWindow.allowsAutomaticWindowTabbing = false
            if ProcessInfo.processInfo.environment["GERBEE_SMOKE_SCENARIO"] == nil {
                updater.startAutomaticChecksIfNeeded()
            }
            SmokeScenarioDriver.startIfRequested()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gerbeeShortcutsChanged)) { _ in
            // 菜单为 SwiftUI 生成，绑定变化触发菜单重建后（下一个 RunLoop）再同步 AppKit keyEquivalent
            DispatchQueue.main.async { AppDelegate.refreshMenuShortcuts() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { AppDelegate.refreshMenuShortcuts() }
        }
        .onChange(of: windowModel.activeTabID) { oldID, _ in
            if let oldID, let oldTab = windowModel.tab(withID: oldID) {
                RichMediaPlayerController.shared.stop(forOwnerDocumentID: oldTab.state.id)
            }
            windowModel.rebindActiveTabObserver()
            if let win = windowModel.nsWindow, !windowModel.isMain {
                win.title = windowModel.activeTab?.title ?? "GerbeePDF"
            }
        }
        .onChange(of: windowModel.activeTab?.title ?? "") { _, newTitle in
            if let win = windowModel.nsWindow, !windowModel.isMain {
                win.title = newTitle
            }
        }
        .sheet(isPresented: updateSheetBinding) { UpdatePromptSheet().environmentObject(updater) }
        .sheet(isPresented: modalBinding(\.showAbout)) { AboutView().environmentObject(updater) }
        .sheet(isPresented: modalBinding(\.showSettings)) { SettingsView().environmentObject(env).environmentObject(updater) }
        .sheet(isPresented: modalBinding(\.showFinderGuide)) { FinderGuideSheet().environmentObject(env) }
        .sheet(isPresented: modalBinding(\.showImportSheet)) {
            ImportSheet()
                .environmentObject(sheetState)
                .environmentObject(env)
                .environmentObject(updater)
        }
        .sheet(isPresented: modalBinding(\.showBatchPrintSheet)) { BatchPrintSheet() }
        .sheet(isPresented: modalBinding(\.showMergeSheet)) {
            MergeSheet().environmentObject(sheetState).environmentObject(env)
        }
        .sheet(isPresented: modalBinding(\.showRenameSheet)) {
            RenameSheet().environmentObject(sheetState).environmentObject(env)
        }
        .sheet(isPresented: modalBinding(\.showRepairSheet)) {
            RepairSheet().environmentObject(sheetState).environmentObject(env)
        }
        .sheet(isPresented: modalBinding(\.showWorkflowBatchSheet)) {
            WorkflowBatchSheet().environmentObject(sheetState).environmentObject(env)
        }
        .alert("提示", isPresented: Binding(
            get: { windowModel.activeTab == nil && fallbackState.errorMessage != nil },
            set: { if !$0 { fallbackState.errorMessage = nil } }
        )) {
            Button("好") { fallbackState.errorMessage = nil }
        } message: { Text(fallbackState.errorMessage ?? "") }
        .overlay(alignment: .bottom) {
            if windowModel.activeTab == nil, let toast = fallbackState.toast {
                ToastView(text: toast)
                    .padding(.bottom, 24)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 3_200_000_000)
                        if fallbackState.toast == toast { fallbackState.toast = nil }
                    }
            }
        }
        .background(WindowAccessor { window in
            window.configureForGerbeeMainWindow()
            window.toolbarStyle = .unified
            LiquidGlassWindowCoordinator.shared.register(window)
            if windowModel.isMain {
                coordinator.register(mainWindow: window)
            } else if windowModel.nsWindow !== window {
                windowModel.nsWindow = window
                window.tabbingMode = .disallowed
                window.isReleasedWhenClosed = false
            }
        })
    }
}

/// 无标签时的窗口空态（保留全部核心无文档入口：打开 / 合并 / 批量重命名 / 批量打印）。
struct ShellEmptyStateView: View {
    @EnvironmentObject var coordinator: WorkspaceCoordinator
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        VStack(spacing: 20) {
            AppBrandIconView(size: 80)
            Text("GerbeePDF").font(.largeTitle.bold())
            Text("打开多个 PDF 会以标签页并排显示，可随时切换，也可以把标签拖出为独立窗口。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            GerbeeGlassContainer(spacing: 10) {
                HStack(spacing: 12) {
                    Button("打开 PDF 或图片…") { OpenPanel.openDocuments(for: nil) }
                        .gerbeeAdaptiveGlassButton(prominent: true)
                    Button("合并多个文件…") { env.present(\.showMergeSheet) }
                        .gerbeeAdaptiveGlassButton()
                    Button("批量重命名…") { env.present(\.showRenameSheet) }
                        .gerbeeAdaptiveGlassButton()
                    Button("批量打印…") { env.present(\.showBatchPrintSheet) }
                        .gerbeeAdaptiveGlassButton()
                }
            }
            Text("支持 PDF、图片（JPG/PNG/HEIC/WebP/TIFF/BMP/GIF/ICO/AVIF/SVG）及 Office / CSV / Markdown / HTML 拖入自动转 PDF")
                .font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(isGlass ? 38 : 40)
        .frame(maxWidth: isGlass ? 660 : .infinity)
        .gerbeeLiquidGlassSurface(cornerRadius: 24, paddingH: 0, paddingV: 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            DropLoader.loadURLs(providers) { urls in
                coordinator.openDocuments(urls, in: nil)
            }
            return true
        }
    }
}

// MARK: - 自定义标签栏

/// 标签拖动载荷（自定义 pasteboard type，与页面拖拽 `.gerbeePageDrag`、文件拖入完全隔离）。
extension NSPasteboard.PasteboardType {
    static let gerbeeTabDrag = NSPasteboard.PasteboardType("com.gerbee.gerbeepdf.tab-drag")
}

/// 零命中拦截的视图位置探针，用于读取标签区与各标签在 window 坐标系中的真实 frame。
struct WindowFrameProbeView: NSViewRepresentable {
    let onMount: (NSView) -> Void

    final class ProbeNSView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> ProbeNSView {
        let view = ProbeNSView()
        onMount(view)
        return view
    }

    func updateNSView(_ nsView: ProbeNSView, context: Context) {
        onMount(nsView)
    }
}

/// 标签栏真实几何追踪器：仅用标签区与各标签的真实 window 坐标计算落点，右侧按钮永不算作标签落区。
@MainActor
final class TabBarGeometryTracker {
    private final class WeakViewBox {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private weak var stripView: NSView?
    private var tabViews: [UUID: WeakViewBox] = [:]

    func setStripView(_ view: NSView) {
        stripView = view
    }

    func setTabView(_ view: NSView, for tabID: UUID) {
        tabViews[tabID] = WeakViewBox(view)
    }

    func removeTabView(for tabID: UUID, matching view: NSView? = nil) {
        if let view, let existing = tabViews[tabID]?.view, existing !== view { return }
        tabViews.removeValue(forKey: tabID)
    }

    func stripFrameInWindow(_ window: NSWindow) -> CGRect? {
        guard let stripView, stripView.window === window, !stripView.isHiddenOrHasHiddenAncestor else { return nil }
        let frame = stripView.convert(stripView.bounds, to: nil)
        return frame.width > 0 && frame.height > 0 ? frame : nil
    }

    func tabFramesInWindow(_ window: NSWindow, orderedTabIDs: [UUID]) -> [(id: UUID, frame: CGRect)] {
        tabViews = tabViews.filter { $0.value.view != nil }
        return orderedTabIDs.compactMap { id in
            guard let v = tabViews[id]?.view, v.window === window, !v.isHiddenOrHasHiddenAncestor else { return nil }
            let frame = v.convert(v.bounds, to: nil)
            guard frame.width > 0, frame.height > 0 else { return nil }
            return (id: id, frame: frame)
        }
    }

    /// 纯几何插入槽位解析（返回值范围为 `0...tabFrames.count`，供同窗重排、跨窗插入与单元测试共用）：
    /// - 落在 `stripFrame` 外（如右侧操作按钮、工具栏或下方 PDF）一律返回 `nil`；
    /// - 落在 `stripFrame` 内时，只参考当前与 `stripFrame` 相交的可见标签中点，正确支持横向滚动。
    nonisolated static func resolveTabDrop(
        windowPoint: NSPoint,
        stripFrame: CGRect,
        tabFrames: [(id: UUID, frame: CGRect)]
    ) -> Int? {
        guard stripFrame.width > 0, stripFrame.height > 0, stripFrame.contains(windowPoint) else {
            return nil
        }
        guard !tabFrames.isEmpty else { return 0 }
        let visible = tabFrames.enumerated().compactMap { index, entry -> (index: Int, visibleRect: CGRect)? in
            let clipped = entry.frame.intersection(stripFrame)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
            return (index: index, visibleRect: clipped)
        }.sorted { $0.visibleRect.minX < $1.visibleRect.minX }

        guard let last = visible.last else {
            return tabFrames.count
        }
        for entry in visible where windowPoint.x < entry.visibleRect.midX {
            return entry.index
        }
        return min(last.index + 1, tabFrames.count)
    }
}

/// 窗口顶部合并行：左侧可滚动文档标签，右侧分组放置「＋/新窗口 │ 搜索匹配 │ 抓手/缩放/显示模式 │ 阅读/组织」。
struct DocumentTabBar: View {
    @ObservedObject var windowModel: WorkspaceWindowModel
    @EnvironmentObject var coordinator: WorkspaceCoordinator
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    @State private var barWidth: CGFloat = 1280

    private var isCompact: Bool { barWidth < 960 }
    private var isUltraCompact: Bool { barWidth < 760 }

    static func tabTooltip(for tab: DocumentTab) -> String {
        let state = tab.state
        var lines: [String] = [tab.title]
        if let s = state.summary {
            var meta = "\(s.pageCount) 页 · \(PDFCompressor.formatBytes(s.fileSizeBytes))"
            if let dim = state.currentPageDimension {
                meta += " · \(dim.mmText)（\(dim.badgeText)）"
            }
            lines.append(meta)
            if let docTitle = s.title, !docTitle.isEmpty, docTitle != tab.title {
                lines.append(docTitle)
            }
        } else if state.needsPassword {
            lines.append("加密文档（需要密码解锁）")
        }
        if tab.isDirty {
            lines.append("有未保存的修改（⌘S 保存）")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        let activeDocState: AppState? = {
            guard let state = windowModel.activeTab?.state, state.document != nil, !state.needsPassword else { return nil }
            return state
        }()
        rowContent(isGlass: isGlass, activeDocState: activeDocState)
            .padding(.horizontal, isGlass ? 12 : 8)
            .padding(.vertical, isGlass ? 2 : 2)
            .frame(height: isGlass ? 46 : 40)
            .frame(maxWidth: .infinity)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            if geo.size.width > 0 { barWidth = geo.size.width }
                        }
                        .onChange(of: geo.size.width) { _, newWidth in
                            if newWidth > 0 && abs(newWidth - barWidth) > 0.5 {
                                barWidth = newWidth
                            }
                        }
                }
            )
    }

    @ViewBuilder
    private func rowContent(isGlass: Bool, activeDocState: AppState?) -> some View {
        HStack(spacing: isGlass ? 8 : 6) {
            // 标签区：独立 GlassEffectContainer + 严格裁剪在 ScrollView 内，防止窄窗口下玻璃标签越界盖住右侧控件
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    GerbeeGlassContainer(spacing: 6) {
                        HStack(spacing: isGlass ? 6 : 3) {
                            ForEach(windowModel.tabs) { tab in
                                DocumentTabItem(tab: tab, windowModel: windowModel)
                                    .id(tab.id)
                            }
                        }
                        .padding(.horizontal, isGlass ? 3 : 2)
                        .padding(.vertical, isGlass ? 4 : 2)
                    }
                }
                .onAppear {
                    if let id = windowModel.activeTabID ?? windowModel.tabs.first?.id {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .onChange(of: windowModel.activeTabID) { _, newID in
                    guard let id = newID else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: isGlass ? 16 : 6, style: .continuous))
            .background(WindowFrameProbeView { view in
                windowModel.tabBarGeometry.setStripView(view)
            })

            // 右侧操作与阅读控件：独立 GlassEffectContainer，不与左侧可滚动标签区共享提升层
            GerbeeGlassContainer(spacing: isGlass ? 8 : 6) {
                HStack(spacing: isGlass ? 8 : 6) {
                    tabActionsGroup(isGlass: isGlass)

                    if let docState = activeDocState {
                        Rectangle()
                            .fill(Color.primary.opacity(isGlass ? 0.16 : 0.14))
                            .frame(width: 1, height: 16)
                        DocumentTabBarReadingControls(
                            state: docState,
                            isGlass: isGlass,
                            isCompact: isCompact,
                            isUltraCompact: isUltraCompact
                        )
                        .id(docState.id)
                    }
                }
            }
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    private func tabActionsGroup(isGlass: Bool) -> some View {
        let controls = HStack(spacing: 2) {
            Button {
                OpenPanel.openDocuments(for: windowModel)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(.borderless)
            .help("打开新文件为新标签（⌘T）")

            if isUltraCompact {
                if let active = windowModel.activeTab {
                    Menu {
                        Button {
                            coordinator.openInNewWindow(tab: active, from: windowModel)
                        } label: {
                            Label("在新窗口中打开当前标签", systemImage: "rectangle.on.rectangle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 24)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("更多标签操作")
                }
            } else if let active = windowModel.activeTab {
                Button {
                    coordinator.openInNewWindow(tab: active, from: windowModel)
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help("将当前标签在新窗口中打开（也可直接把标签拖到窗口外）")
            }
        }
        if isGlass {
            controls
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .gerbeeLiquidGlassCapsule(interactive: true)
        } else {
            controls
        }
    }
}

/// 合并到标签行右侧的阅读控件（复用现有搜索计数/导航、抓手/缩放/显示模式、阅读/组织切换）。
private struct DocumentTabBarReadingControls: View {
    @ObservedObject var state: AppState
    @EnvironmentObject var env: AppEnvironment
    let isGlass: Bool
    let isCompact: Bool
    let isUltraCompact: Bool

    var body: some View {
        HStack(spacing: isGlass ? 8 : 6) {
            if !state.searchHits.isEmpty || !state.searchQuery.isEmpty {
                wrapGroup(searchNavigatorBlock)
            }
            if !state.isSelectionMode && !state.isTextEditMode && !state.isRichMediaMode {
                if isCompact {
                    wrapGroup(compactZoomControlsBlock)
                } else {
                    wrapGroup(fullZoomControlsBlock)
                }
            }
            wrapModePicker(viewModePickerBlock)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func wrapGroup<V: View>(_ content: V) -> some View {
        if isGlass {
            content
                .padding(.horizontal, isCompact ? 6 : 8)
                .padding(.vertical, 3)
                .gerbeeLiquidGlassCapsule(interactive: true)
        } else {
            content
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    @ViewBuilder
    private func wrapModePicker<V: View>(_ content: V) -> some View {
        if isGlass {
            content
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .gerbeeLiquidGlassCapsule(interactive: true)
        } else {
            content
        }
    }

    private var searchNavigatorBlock: some View {
        HStack(spacing: 3) {
            Text(searchPositionText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button { state.stepSearchHit(-1) } label: {
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(state.searchHits.isEmpty)
            .help("上一个匹配" + ShortcutCenter.shared.keyHint(for: .viewSearchPrev))
            Button { state.stepSearchHit(1) } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(state.searchHits.isEmpty)
            .help("下一个匹配" + ShortcutCenter.shared.keyHint(for: .viewSearchNext))
        }
    }

    private var fullZoomControlsBlock: some View {
        HStack(spacing: 4) {
            Toggle(isOn: $state.isHandPanTool) {
                Image(systemName: "hand.raised")
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help("抓手拖动（放大后可拖拽页面，阅读时按住空格键也可临时拖动）")

            Button { state.zoomOut() } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("缩小（支持 ⌘+滚轮）" + ShortcutCenter.shared.keyHint(for: .viewZoomOut))

            zoomPercentMenu

            displayModeMenu

            Button { state.zoomIn() } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("放大（支持 ⌘+滚轮，最高 6400%）" + ShortcutCenter.shared.keyHint(for: .viewZoomIn))
        }
    }

    private var compactZoomControlsBlock: some View {
        Menu {
            Button {
                state.isHandPanTool.toggle()
            } label: {
                HStack {
                    Text("抓手拖动")
                    if state.isHandPanTool { Image(systemName: "checkmark") }
                }
            }
            Divider()
            Button("放大" + ShortcutCenter.shared.keyHint(for: .viewZoomIn)) { state.zoomIn() }
            Button("缩小" + ShortcutCenter.shared.keyHint(for: .viewZoomOut)) { state.zoomOut() }
            Button("适合页面" + ShortcutCenter.shared.keyHint(for: .viewZoomFitPage)) { ShortcutCenter.shared.perform(.viewZoomFitPage) }
            Button("适合宽度") { state.zoomFitWidth() }
            Button("实际大小 100%" + ShortcutCenter.shared.keyHint(for: .viewZoomActual)) { ShortcutCenter.shared.perform(.viewZoomActual) }
            Menu("缩放比例") {
                ForEach([50, 75, 100, 125, 150, 200, 400, 800, 1600, 3200, 6400], id: \.self) { pct in
                    Button("\(pct)%") { state.zoomToScale(CGFloat(pct) / 100.0) }
                }
            }
            Divider()
            Menu("页面显示模式") {
                ForEach(GerbeePDFDisplayMode.allCases, id: \.self) { mode in
                    Button {
                        env.pdfDisplayMode = mode
                    } label: {
                        HStack {
                            Text(mode.displayName)
                            if env.pdfDisplayMode == mode { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if state.isHandPanTool {
                    Image(systemName: "hand.raised").font(.system(size: 11))
                }
                Text("\(Int(round(state.currentZoomScale * 100)))%")
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
            }
            .frame(minWidth: 44)
        }
        .menuStyle(.borderlessButton)
        .help("抓手、缩放与页面显示模式")
    }

    private var zoomPercentMenu: some View {
        Menu {
            Button("适合页面" + ShortcutCenter.shared.keyHint(for: .viewZoomFitPage)) { ShortcutCenter.shared.perform(.viewZoomFitPage) }
            Button("适合宽度") { state.zoomFitWidth() }
            Button("实际大小 100%" + ShortcutCenter.shared.keyHint(for: .viewZoomActual)) { ShortcutCenter.shared.perform(.viewZoomActual) }
            Divider()
            ForEach([50, 75, 100, 125, 150, 200, 400, 800, 1600, 3200, 6400], id: \.self) { pct in
                Button("\(pct)%") { state.zoomToScale(CGFloat(pct) / 100.0) }
            }
        } label: {
            Text("\(Int(round(state.currentZoomScale * 100)))%")
                .font(.caption.monospacedDigit())
                .frame(minWidth: 44)
        }
        .menuStyle(.borderlessButton)
        .help("选择缩放比例（最高支持 6400%）")
    }

    private var displayModeMenu: some View {
        Menu {
            ForEach(GerbeePDFDisplayMode.allCases, id: \.self) { mode in
                Button {
                    env.pdfDisplayMode = mode
                } label: {
                    HStack {
                        Text(mode.displayName)
                        if env.pdfDisplayMode == mode { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Image(systemName: env.pdfDisplayMode == .original ? "eye" : "eye.trianglebadge.exclamationmark")
        }
        .menuStyle(.borderlessButton)
        .help("页面显示模式（仅显示层，不影响文档颜色/打印/导出）")
    }

    @ViewBuilder
    private var viewModePickerBlock: some View {
        let binding = Binding(
            get: { state.isSelectionMode },
            set: { newVal in
                if newVal { ShortcutCenter.shared.perform(.pageOrganizerMode) }
                else { ShortcutCenter.shared.perform(.viewReaderMode) }
            }
        )
        if isUltraCompact {
            Picker("视图", selection: binding) {
                Image(systemName: "doc.text").tag(false).help("阅读模式")
                Image(systemName: "square.grid.2x2").tag(true).help("组织页面")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 68)
            .fixedSize()
        } else {
            Picker("视图", selection: binding) {
                Label("阅读", systemImage: "doc.text").tag(false)
                Label("组织", systemImage: "square.grid.2x2").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 120)
            .fixedSize()
        }
    }

    private var searchPositionText: String {
        if state.searchHits.isEmpty {
            return state.searchInProgress ? (isCompact ? "…" : "搜索中…") : (isCompact ? "0" : "0 处匹配")
        }
        if let active = state.activeSearchHit,
           let idx = state.searchHits.firstIndex(where: { $0.pageIndex == active.pageIndex && $0.characterOffset == active.characterOffset && $0.occurrenceIndex == active.occurrenceIndex }) {
            return isCompact ? "\(idx + 1)/\(state.searchHits.count)" : "第 \(idx + 1) / \(state.searchHits.count) 处"
        }
        return isCompact ? "\(state.searchHits.count)" : "\(state.searchHits.count) 处匹配"
    }
}


private struct TabItemGlassBackgroundModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    let isActive: Bool

    func body(content: Content) -> some View {
        if env.appearance == .liquidGlass {
            // 活动标签用内容下方的轻柔强调色底表示，不再在外沿覆盖平面描边以保留苹果原生玻璃边缘高光
            content
                .background(
                    Capsule()
                        .fill(isActive ? Color.accentColor.opacity(0.14) : Color.clear)
                        .allowsHitTesting(false)
                )
                .gerbeeLiquidGlassCapsule(interactive: true)
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isActive ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isActive ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
                )
        }
    }
}

struct DocumentTabItem: View {
    @ObservedObject var tab: DocumentTab
    @ObservedObject var windowModel: WorkspaceWindowModel
    @EnvironmentObject var coordinator: WorkspaceCoordinator
    @State private var dragPreview: TabDragPreviewWindow?

    private var isActive: Bool {
        windowModel.activeTabID == tab.id || (windowModel.activeTabID == nil && windowModel.tabs.first?.id == tab.id)
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: tab.state.needsPassword ? "lock.doc" : "doc.text")
                    .font(.system(size: 11))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                Text(tab.title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 180, alignment: .leading)
                if tab.isDirty {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                        .help("有未保存的修改")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { coordinator.activate(tab, in: windowModel) }
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { _ in
                        if dragPreview == nil {
                            dragPreview = TabDragPreviewWindow(title: tab.title)
                        }
                        dragPreview?.move(to: NSEvent.mouseLocation)
                    }
                    .onEnded { _ in
                        dragPreview?.close()
                        dragPreview = nil
                        handleTabDragEnded()
                    }
            )
            Button {
                coordinator.closeTab(tab, in: windowModel)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .help("关闭标签（⌘W）")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .modifier(TabItemGlassBackgroundModifier(isActive: isActive))
        .background(WindowFrameProbeView { view in
            windowModel.tabBarGeometry.setTabView(view, for: tab.id)
        })
        .help(DocumentTabBar.tabTooltip(for: tab))
        .onDisappear {
            windowModel.tabBarGeometry.removeTabView(for: tab.id)
            dragPreview?.close()
            dragPreview = nil
        }
        .contextMenu {
            Button("关闭标签") { coordinator.closeTab(tab, in: windowModel) }
            Button("关闭其他标签") {
                for other in windowModel.tabs where other.id != tab.id {
                    if !coordinator.closeTab(other, in: windowModel) { break }
                }
            }
            Button("关闭右侧标签") {
                guard let idx = windowModel.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                for other in windowModel.tabs[(idx + 1)...] {
                    if !coordinator.closeTab(other, in: windowModel) { break }
                }
            }
            Divider()
            Button("在新窗口中打开") {
                coordinator.openInNewWindow(tab: tab, from: windowModel)
            }
            .disabled(windowModel.tabs.count <= 1 && !windowModel.isMain)
        }
    }

    /// 拖拽结束：按可见窗口 Z 序匹配各窗口真实标签区 frame（排除右侧按钮），命中则重排/跨窗合并，否则拖出为独立窗口（M-12）。
    private func handleTabDragEnded() {
        let screenPoint = NSEvent.mouseLocation
        for win in NSApp.orderedWindows where win.isVisible && !win.isMiniaturized {
            guard let model = coordinator.windowModel(for: win) else { continue }
            guard let stripFrame = model.tabBarGeometry.stripFrameInWindow(win) else { continue }
            let inWin = win.convertPoint(fromScreen: screenPoint)
            let tabFrames = model.tabBarGeometry.tabFramesInWindow(win, orderedTabIDs: model.tabs.map(\.id))
            guard let dropSlot = TabBarGeometryTracker.resolveTabDrop(
                windowPoint: inWin,
                stripFrame: stripFrame,
                tabFrames: tabFrames
            ) else { continue }
            if model.id == windowModel.id {
                if let from = model.tabs.firstIndex(where: { $0.id == tab.id }) {
                    let targetIndex = min(max(0, from < dropSlot ? dropSlot - 1 : dropSlot), max(0, model.tabs.count - 1))
                    coordinator.moveTab(tab.id, toIndex: targetIndex, in: model)
                }
            } else {
                let targetIdx = min(max(0, dropSlot), model.tabs.count)
                coordinator.attach(tab: tab, to: model, at: targetIdx)
                win.makeKeyAndOrderFront(nil)
            }
            return
        }
        coordinator.detach(tab: tab, from: windowModel, at: screenPoint)
    }
}

/// 拖拽时跟随鼠标的半透明标签指示浮窗。
final class TabDragPreviewWindow {
    private var window: NSWindow?

    deinit {
        window?.orderOut(nil)
    }

    init(title: String) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 150, height: 28),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .floating
        w.hasShadow = true
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 28))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.92).cgColor
        container.layer?.cornerRadius = 6
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.cgColor
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 10, y: 5, width: 130, height: 18)
        container.addSubview(label)
        w.contentView = container
        w.orderFront(nil)
        self.window = w
    }

    func move(to screenPoint: NSPoint) {
        window?.setFrameOrigin(NSPoint(x: screenPoint.x - 60, y: screenPoint.y - 14))
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}
