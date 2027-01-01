// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// 主 App 全局状态（@MainActor）。
@MainActor
final class AppState: ObservableObject {
    /// 每个文档标签的稳定唯一标识（供播放器按文档归属隔离停播）。
    let id = UUID()
    /// 文档级通知中心：跳页/缩放/书签变更等只在本标签内传播，多标签/多窗口互不串扰。
    let notifications = NotificationCenter()
    /// 所属窗口模型（弱引用；未挂到任何标签时为 nil，用于无文档入口判断）。
    weak var windowModel: WorkspaceWindowModel?
    /// 当前标签的阅读区 PDFView（打印时保留批注外观）；切换标签/离开阅读态时由 PDFViewWrapper 注册/清除。
    weak var pdfView: GerbeePDFView?
    /// 文字编辑草稿（按页保存），切标签/重建视图时保留未应用的修改。
    @Published var textEditBlocksByPage: [Int: [PDFConvertKit.EditableTextBlock]] = [:]
    @Published var textEditSelectedBlockID: UUID?
    @Published var textEditEditorZoom: CGFloat = 1.25
    @Published var textEditRemoveUnderlyingText: Bool = false
    /// 文字编辑草稿撤销/重做栈（修改未应用前的块属性/位置/内容快照）。
    @Published private(set) var textEditDraftUndoStack: [[Int: [PDFConvertKit.EditableTextBlock]]] = []
    @Published private(set) var textEditDraftRedoStack: [[Int: [PDFConvertKit.EditableTextBlock]]] = []
    private var lastTextEditDraftSnapshotTime: Date = .distantPast
    /// 临时转换文档（图片/Word/Markdown/HTML）在标签上显示的原始文件名。
    var originalDisplayName: String?

    /// 文档撤销/重做快照：指向会话历史目录中的不可变 PDF 文件，避免 ⌘S 写回原文件后污染撤销记录。
    struct DocumentHistoryEntry {
        let fileURL: URL
        let saveTargetURL: URL?
        let sourceWasEncrypted: Bool
        let password: String?
        let currentPageIndex: Int
        let selectedPages: Set<Int>
        let hasUnsavedChanges: Bool
        let actionName: String
    }

    // 文档
    @Published var documentURL: URL?
    @Published var document: PDFDocument?
    @Published var summary: DocumentSummary?
    @Published var openError: String?
    /// 正在等待用户输入密码（用于 `pendingOpenURL`，不影响当前已打开的文档）。
    @Published var needsPassword = false
    @Published var pendingPassword: String = ""
    /// 触发密码输入的待打开文件路径。
    @Published var pendingOpenURL: URL?
    /// 当前已解锁文档的打开密码（加密文档的后续工具操作都需要它；切换到未加密文档时清空）。
    @Published var currentPassword: String?

    /// ⌘S 写回的目标文件路径（交互式页面重排/删页/旋转在会话暂存文件上操作时保留原始文件目标）。
    @Published private(set) var saveTargetURL: URL?
    /// 原始打开的文档是否加密（加密文档的 ⌘S 始终走「另存为」保护原文件）。
    private(set) var sourceWasEncrypted: Bool = false
    /// 是否有尚未按 ⌘S 写回原文件的交互式页面编辑（如拖拽重排、删页、旋转）。
    @Published var hasUnsavedChanges: Bool = false

    // 文档级撤销 / 重做历史栈
    @Published private(set) var undoStack: [DocumentHistoryEntry] = []
    @Published private(set) var redoStack: [DocumentHistoryEntry] = []
    private var historySessionDir: URL?
    /// 新生成结果的目录独立于来源标签和撤销目录，仅由本标签清理。
    private var generatedDocumentDirectory: URL?
    private var suggestedOutputAnchorURL: URL?
    private var isDisposed = false
    private var historyStepCounter: Int = 0
    private let maxHistoryDepth: Int = 25

    // 选择与页面组织
    @Published var selectedPages: Set<Int> = []
    /// 区间选择的锚点（Shift 点击以它为起点，与 selectedPages 一起维护）。
    @Published var selectionAnchor: Int?
    @Published var isSelectionMode = false
    /// 进入「编辑 PDF 文字」模式（与「组织」模式互斥）。
    @Published var isTextEditMode = false
    /// 进入「富媒体」独立编辑模式（与文字编辑、组织页互斥）。
    @Published var isRichMediaMode = false
    @Published var isRichMediaDraftDirty = false
    /// 富媒体草稿状态（上移到 AppState，按标签持久化，切标签/视图重建不丢未应用修改）。
    @Published var richMediaObjectsByPage: [Int: [RichMediaObject]] = [:]
    @Published var richMediaModifiedPages: Set<Int> = [] {
        didSet {
            let dirty = !richMediaModifiedPages.isEmpty
            if isRichMediaDraftDirty != dirty { isRichMediaDraftDirty = dirty }
        }
    }
    @Published var richMediaLoadedURL: URL?
    @Published var richMediaEditorZoom: CGFloat = 1.25
    /// 富媒体当前激活的工具（选择对象 / 放置 3D / 按钮 / 声音 / 视频）。
    @Published var richMediaActiveTool: RichMediaToolMode = .select
    /// 富媒体跨视图保留的选中对象 ID（切标签/缩放不丢失选中态）。
    @Published var richMediaSelectedObjectID: String?
    /// 抓手拖动画布模式（放大页面后拖动查看，或在阅读区按住空格/鼠标中键临时启用）。
    @Published var isHandPanTool = false
    /// 当前内部拖拽会话涉及的页面索引（0-based，支持单页或多选批量拖拽重排/拖出）。
    @Published var activeInternalDragPages: [Int]?
    /// 标记本次拖拽会话是否在应用内部完成了页面重排（用于区分拖出提取提示）。
    var didCompleteInternalDrop: Bool = false
    /// 保持活动 AppKit 拖拽控制器引用直到 draggingSession(_:endedAt:) 结束，防止懒加载视图销毁引发野指针。
    var activeDragSession: AnyObject?
    /// 拖出提取产生的临时目录，应用退出时统一清理。
    private var temporaryDragDirectories: [URL] = []
    @Published var currentPageIndex: Int = 0
    @Published var pageOrder: [Int] = []   // 当前页序（重排后替换）

    // 阅读区左下角页面尺寸浮层（仿 Adobe Acrobat 悬停弹出）
    @Published var isHoveringBottomLeftCorner: Bool = false
    @Published var pageSizeFlashVisible: Bool = false
    @Published var currentZoomScale: CGFloat = 1.0
    private var pageSizeFlashTask: Task<Void, Never>?

    // 拖放多文件时预填到合并面板的文件列表与默认输出锚点（原文件目录，防止临时转换文档落入系统临时目录）
    @Published var pendingMergeFiles: [URL] = []
    @Published var pendingMergeSourceURL: URL?

    // 搜索
    @Published var searchQuery = ""
    @Published var searchHits: [SearchHit] = []
    @Published var searchInProgress = false
    @Published var activeSearchHit: SearchHit?
    private var searchTask: Task<Void, Never>?

    // 任务状态
    @Published var isBusy = false
    @Published var busyMessage = ""
    /// 当前运行任务的取消标记（线程安全；供精确求解等长任务检查）
    let activeTaskToken = CancellationToken()
    func cancelActiveTask() { activeTaskToken.cancel() }
    nonisolated func isActiveTaskCancelled() -> Bool { activeTaskToken.isCancelled }
    @Published var progress: Double = 0
    @Published var toast: String?
    @Published var errorMessage: String?

    // 面板
    @Published var showMergeSheet = false
    @Published var showSplitSheet = false
    @Published var showExportImagesSheet = false
    @Published var showCompressSheet = false
    @Published var showWatermarkSheet = false
    @Published var showHeaderFooterSheet = false
    @Published var showBookmarkSheet = false
    @Published var showEncryptSheet = false
    @Published var showRedactSheet = false
    @Published var showFormSheet = false
    @Published var showSignatureSheet = false
    @Published var showVolumeSheet = false
    @Published var showMetadataSheet = false
    @Published var showOCRCSheet = false
    @Published var showWordExportSheet = false
    @Published var showAnnotationPanel = false
    // 新增能力面板
    @Published var showExtractImagesSheet = false
    @Published var showCropSheet = false
    @Published var showPageSizeSheet = false
    @Published var showNUpSheet = false
    @Published var showBookletSheet = false
    @Published var showPosterSheet = false
    @Published var showHalveSheet = false
    @Published var showRepairSheet = false
    @Published var showFlattenSheet = false
    @Published var showColorSheet = false
    @Published var showEditMetadataSheet = false
    @Published var showCompareSheet = false
    @Published var showImportSheet = false
    @Published var showWorkflowSheet = false
    @Published var showPrintSheet = false
    @Published var showBatchPrintSheet = false
    @Published var showPrepressChainSheet = false
    @Published var showRenameSheet = false
    /// Finder / 外部入口传入的待重命名文件列表
    @Published var pendingRenameURLs: [URL] = []
    @Published var showInterleaveSheet = false
    @Published var showMarkdownExportSheet = false
    @Published var showBleedSheet = false
    @Published var showStraddleSealSheet = false
    @Published var showBatchStampSheet = false
    @Published var showStructuredDataSheet = false
    @Published var showAIAssistantSheet = false
    @Published var showInvoicePackSheet = false
    @Published var showRenameFromListSheet = false
    @Published var showOutlineSheet = false
    @Published var showWorkflowBatchSheet = false

    // 任务队列（并发请求排队执行，不丢弃）
    private struct QueuedTask {
        let message: String
        let onSuccess: (@MainActor (String) -> Void)?
        let onFailure: (@MainActor (String) -> Void)?
        let operation: @Sendable (@escaping ProgressHandler) throws -> String
    }
    private var taskQueue: [QueuedTask] = []
    /// 临时来源标签只能在全部排队任务完成后移除，否则后续合并会失去结果所属窗口。
    private var taskQueueDrainedCallbacks: [@MainActor () -> Void] = []
    /// 成功/失败回调可能打开保存框并进入嵌套事件循环，这期间任务仍属于未结束状态。
    private var isCompletingTask = false
    var hasPendingTasks: Bool { isBusy || isCompletingTask || !taskQueue.isEmpty }

    // MARK: - 计算属性

    /// 工具默认输出目录与命名的锚点 URL（优先使用用户原始文档路径，避免编辑暂存文件落入系统临时目录）。
    var outputAnchorURL: URL? {
        saveTargetURL ?? suggestedOutputAnchorURL ?? documentURL
    }

    /// 标题栏与弹窗中展示的友好文件名。
    var displayFileName: String {
        if let originalDisplayName { return originalDisplayName }
        return outputAnchorURL?.lastPathComponent ?? "未命名"
    }

    /// 当前正在阅读页的精确页面尺寸（含 CropBox 与旋转角）。
    var currentPageDimension: PageDimensionInfo? {
        guard let doc = document, currentPageIndex >= 0, currentPageIndex < doc.pageCount,
              let page = doc.page(at: currentPageIndex) else { return nil }
        return PageDimensionInfo.from(page: page)
    }

    var shouldShowPageSizeHUD: Bool {
        document != nil && !needsPassword && !isSelectionMode && !isTextEditMode && (isHoveringBottomLeftCorner || pageSizeFlashVisible)
    }

    // MARK: - 缩放控制（支持最高 6400%）

    enum ZoomCommand {
        case zoomIn
        case zoomOut
        case actualSize
        case fitPage
        case fitWidth
        case setScale(CGFloat)
    }

    func zoomIn() {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.zoomIn)
    }

    func zoomOut() {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.zoomOut)
    }

    func zoomActualSize() {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.actualSize)
    }

    func zoomFitPage() {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.fitPage)
    }

    func zoomFitWidth() {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.fitWidth)
    }

    func zoomToScale(_ scale: CGFloat) {
        notifications.post(name: .gerbeeZoomCommand, object: ZoomCommand.setScale(scale))
    }

    var canUndo: Bool { !undoStack.isEmpty || (isTextEditMode && !textEditDraftUndoStack.isEmpty) }
    var canRedo: Bool { !redoStack.isEmpty || (isTextEditMode && !textEditDraftRedoStack.isEmpty) }

    var textEditCanUndoDraft: Bool { !textEditDraftUndoStack.isEmpty }
    var textEditCanRedoDraft: Bool { !textEditDraftRedoStack.isEmpty }

    /// 记录一次文字编辑草稿快照（continuous 模式在 0.7s 内的连续打字合并为一步）。
    func recordTextEditDraftSnapshot(coalesceTyping: Bool = false) {
        let now = Date()
        if coalesceTyping && now.timeIntervalSince(lastTextEditDraftSnapshotTime) < 0.7 && !textEditDraftUndoStack.isEmpty {
            lastTextEditDraftSnapshotTime = now
            return
        }
        lastTextEditDraftSnapshotTime = now
        var stack = textEditDraftUndoStack
        stack.append(textEditBlocksByPage)
        if stack.count > 40 { stack.removeFirst(stack.count - 40) }
        textEditDraftUndoStack = stack
        textEditDraftRedoStack = []
    }

    func clearTextEditDraftHistory() {
        textEditDraftUndoStack = []
        textEditDraftRedoStack = []
        lastTextEditDraftSnapshotTime = .distantPast
    }

    @discardableResult
    func undoTextEditDraft() -> Bool {
        guard !textEditDraftUndoStack.isEmpty else { return false }
        var undo = textEditDraftUndoStack
        let prev = undo.removeLast()
        textEditDraftRedoStack.append(textEditBlocksByPage)
        textEditDraftUndoStack = undo
        textEditBlocksByPage = prev
        return true
    }

    @discardableResult
    func redoTextEditDraft() -> Bool {
        guard !textEditDraftRedoStack.isEmpty else { return false }
        var redo = textEditDraftRedoStack
        let next = redo.removeLast()
        textEditDraftUndoStack.append(textEditBlocksByPage)
        textEditDraftRedoStack = redo
        textEditBlocksByPage = next
        return true
    }

    var undoMenuTitle: String {
        if let last = undoStack.last { return "撤销「\(last.actionName)」" }
        return "撤销"
    }

    var redoMenuTitle: String {
        if let last = redoStack.last { return "重做「\(last.actionName)」" }
        return "重做"
    }

    /// 切换页面时短暂展示一次左下角尺寸浮层（若鼠标不在左下角则 2.5 秒后淡出）。
    func flashPageSizeHUD() {
        pageSizeFlashTask?.cancel()
        pageSizeFlashVisible = true
        pageSizeFlashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.pageSizeFlashVisible = false
            }
        }
    }

    // MARK: - 打开与历史管理

    /// 在所属窗口（或当前 key window）以新标签打开文件（合并/拆分/修复/转换等工具结果默认走此入口，不覆盖当前标签）。
    func openInNewTab(url: URL, password: String? = nil, displayName: String? = nil) {
        let window = windowModel ?? WorkspaceCoordinator.shared.keyWindowModel
        WorkspaceCoordinator.shared.openFile(url, in: window, activate: true, password: password, displayName: displayName)
    }

    /// 接管独立生成目录；来源路径仅用于保存框建议目录，不成为可直接覆盖的保存目标。
    func adoptGeneratedDocument(_ output: GeneratedDocumentOutput, displayName: String,
                                outputAnchorURL: URL?) {
        generatedDocumentDirectory = output.directoryURL
        suggestedOutputAnchorURL = outputAnchorURL
        originalDisplayName = displayName
        saveTargetURL = nil
        hasUnsavedChanges = true
    }

    /// 列表首项可能是当前文档的工作快照；建议目录/名称必须取友好锚点，不能暴露快照名。
    func mergeSourceURL(for inputs: [URL], fallback: URL? = nil) -> URL? {
        guard let first = inputs.first else { return fallback }
        if first.standardizedFileURL == documentURL?.standardizedFileURL {
            return outputAnchorURL ?? fallback ?? first
        }
        if !isTemporaryURL(first) { return first }
        return fallback ?? inputs.first(where: { !isTemporaryURL($0) }) ?? first
    }

    /// 普通合并只生成临时未保存标签；显式目标也先暂存并预览，再通过同一保存逻辑写入。
    func mergeDocuments(inputs: [URL], outputURL: URL? = nil, sourceURL: URL? = nil,
                        onCompletion: (@MainActor () -> Void)? = nil) {
        // Finder 也允许单张图片或单个多页 TIFF；多文件门槛仅由合并面板限制。
        guard !inputs.isEmpty else {
            completeWhenTaskQueueDrains(onCompletion)
            return
        }
        let anchor = mergeSourceURL(for: inputs, fallback: sourceURL)
        let name = (anchor?.deletingPathExtension().lastPathComponent ?? "合并结果")
            + (anchor == nil ? ".pdf" : "-合并.pdf")
        let output: GeneratedDocumentOutput
        do {
            output = try GeneratedDocumentOutput(displayName: name)
        } catch {
            errorMessage = "无法创建合并暂存目录：\(error.localizedDescription)"
            onCompletion?()
            return
        }
        let coordinator = WorkspaceCoordinator.shared
        let originalWindow = windowModel ?? coordinator.keyWindowModel
        let wasDocumentTab = originalWindow.tabs.contains { $0.state === self }
        let password = currentPassword
        let token = activeTaskToken
        runTask("正在合并 \(inputs.count) 个文件…", onSuccess: { [self] _ in
            defer { completeWhenTaskQueueDrains(onCompletion) }
            guard !isDisposed, !token.isCancelled else { output.cleanup(); return }
            // 合并期间标签可以迁移，旧独立窗口可能已注销；结果始终跟随当前归属。
            let target: WorkspaceWindowModel?
            if let current = windowModel,
               coordinator.windows.contains(where: { $0 === current }),
               current.tabs.contains(where: { $0.state === self }) {
                target = current
            } else if !wasDocumentTab, windowModel === originalWindow,
                      originalWindow.fallbackState === self,
                      coordinator.windows.contains(where: { $0 === originalWindow }) {
                target = originalWindow
            } else {
                target = nil
            }
            guard let target else {
                output.cleanup()
                showToast("合并已取消：来源窗口已关闭，未生成隐藏标签。")
                return
            }
            guard let tab = coordinator.openGeneratedDocument(
                output, in: target, displayName: name, outputAnchorURL: anchor, password: password
            ) else { return }
            if let outputURL {
                _ = tab.state.saveDocument(to: outputURL)
            } else {
                tab.state.showToast("已合并 \(inputs.count) 个来源，尚未保存；按 ⌘S 选择保存位置")
            }
        }, onFailure: { [self] _ in
            output.cleanup()
            completeWhenTaskQueueDrains(onCompletion)
        }) { progress in
            do {
                guard !token.isCancelled else { throw CancellationError() }
                try PDFDocumentService.merge(inputs: inputs, outputURL: output.fileURL,
                                             password: password, progress: progress)
                guard !token.isCancelled else { throw CancellationError() }
                return "已合并 \(inputs.count) 个来源（尚未保存）"
            } catch {
                output.cleanup()
                throw error
            }
        }
    }

    /// 请求打开全新文件（从 Finder 拖入 / 打开方式 / ⌘O），重置撤销历史会话。
    func open(url: URL, password: String? = nil) {
        guard !isDisposed else { return }
        do {
            let doc = try PDFDocumentService.open(url: url, password: password)
            let sum = try PDFDocumentService.summary(url: url, password: password)
            RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
            if let directory = generatedDocumentDirectory,
               url.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL {
                cleanupGeneratedDocument()
            }
            resetHistorySession()
            isTextEditMode = false
            isRichMediaMode = false
            richMediaActiveTool = .select
            clearRichMediaDraft()
            isHandPanTool = false
            let isTemp = isTemporaryURL(url)
            suggestedOutputAnchorURL = url
            if !isTemp { originalDisplayName = nil }
            applyLoadedDocument(
                doc: doc,
                summary: sum,
                fileURL: url,
                saveTargetURL: isTemp ? nil : url,
                sourceWasEncrypted: doc.isEncrypted,
                password: doc.isEncrypted ? password : nil,
                pageIndex: 0,
                selectedPages: [],
                hasUnsavedChanges: false,
                noteRecent: !isTemp
            )
        } catch PDFEngineError.passwordRequired {
            // 绝不修改当前已打开的文档/路径（否则 ⌘S 会把旧文档写进新路径，毁掉加密文件）
            pendingOpenURL = url
            needsPassword = true
            pendingPassword = ""
            openError = nil
        } catch PDFEngineError.wrongPassword {
            pendingOpenURL = url
            needsPassword = true
            openError = "密码错误，请重试"
        } catch {
            openError = error.localizedDescription
            if document != nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 为本次编辑操作生成一个位于会话临时目录内的暂存 PDF 路径（不污染用户目录，支持多次撤销/重做）。
    func makeWorkingSnapshotURL(prefix: String = "step") -> URL {
        let dir = ensureHistorySessionDir()
        historyStepCounter += 1
        return dir.appendingPathComponent("\(prefix)-\(historyStepCounter)-\(UUID().uuidString.prefix(8)).pdf")
    }

    /// 打开编辑/工具产生的结果 PDF，并把编辑前的文档状态压入 Undo 栈（按 ⌘Z 可随时撤回）。
    /// - Parameters:
    ///   - keepSaveTarget: `true` 表示交互式原位编辑（如拖拽重排/删页/旋转），保留原保存路径并标为未保存，按 ⌘S 写回原文件；
    ///                     `false` 表示工具已另生成新文件（如水印/压缩/裁剪），切换到新文件且按 ⌘Z 可直接退回旧文件。
    func openEditedResult(url: URL,
                          password: String? = nil,
                          actionName: String,
                          keepingPage: Int? = nil,
                          selectedPages newSelection: Set<Int> = [],
                          keepSaveTarget: Bool = false,
                          markUnsaved: Bool = false) {
        // 先记录撤销点（若当前已有打开文档）
        if let prevURL = documentURL, document != nil, let frozenPrevURL = freezeFileForHistory(prevURL) {
            let snapshot = DocumentHistoryEntry(
                fileURL: frozenPrevURL,
                saveTargetURL: saveTargetURL,
                sourceWasEncrypted: sourceWasEncrypted,
                password: currentPassword,
                currentPageIndex: currentPageIndex,
                selectedPages: selectedPages,
                hasUnsavedChanges: hasUnsavedChanges,
                actionName: actionName
            )
            undoStack.append(snapshot)
            if undoStack.count > maxHistoryDepth {
                undoStack.removeFirst(undoStack.count - maxHistoryDepth)
            }
            redoStack.removeAll()
        }

        do {
            let doc = try PDFDocumentService.open(url: url, password: password)
            let sum = try PDFDocumentService.summary(url: url, password: password)
            let isTemp = isTemporaryURL(url)
            if !isTemp && !keepSaveTarget { originalDisplayName = nil }
            let nextSaveTarget: URL? = keepSaveTarget ? saveTargetURL : (isTemp ? nil : url)
            let nextEncrypted: Bool = keepSaveTarget ? (sourceWasEncrypted || doc.isEncrypted) : doc.isEncrypted
            let rawPage = keepingPage ?? currentPageIndex
            let clampedPage = doc.pageCount > 0 ? min(max(0, rawPage), doc.pageCount - 1) : 0
            let validSelection = newSelection.filter { $0 >= 0 && $0 < doc.pageCount }

            applyLoadedDocument(
                doc: doc,
                summary: sum,
                fileURL: url,
                saveTargetURL: nextSaveTarget,
                sourceWasEncrypted: nextEncrypted,
                password: doc.isEncrypted ? password : (keepSaveTarget ? currentPassword : nil),
                pageIndex: clampedPage,
                selectedPages: validSelection,
                hasUnsavedChanges: markUnsaved,
                noteRecent: !isTemp && !keepSaveTarget
            )
            notifications.post(name: .gerbeeJumpToPage, object: clampedPage)
        } catch {
            // 若新文件加载失败，回滚刚压入的撤销点
            if !undoStack.isEmpty { undoStack.removeLast() }
            errorMessage = "打开处理结果失败：\(error.localizedDescription)"
        }
    }

    /// 文档级撤销（⌘Z）。
    func undo() {
        guard let target = undoStack.popLast() else { return }
        if let curURL = documentURL, document != nil, let frozenCurURL = freezeFileForHistory(curURL) {
            let redoEntry = DocumentHistoryEntry(
                fileURL: frozenCurURL,
                saveTargetURL: saveTargetURL,
                sourceWasEncrypted: sourceWasEncrypted,
                password: currentPassword,
                currentPageIndex: currentPageIndex,
                selectedPages: selectedPages,
                hasUnsavedChanges: hasUnsavedChanges,
                actionName: target.actionName
            )
            redoStack.append(redoEntry)
            if redoStack.count > maxHistoryDepth {
                redoStack.removeFirst(redoStack.count - maxHistoryDepth)
            }
        }
        if restoreHistoryEntry(target) {
            showToast("已撤销：\(target.actionName)")
        }
    }

    /// 文档级重做（⇧⌘Z）。
    func redo() {
        guard let target = redoStack.popLast() else { return }
        if let curURL = documentURL, document != nil, let frozenCurURL = freezeFileForHistory(curURL) {
            let undoEntry = DocumentHistoryEntry(
                fileURL: frozenCurURL,
                saveTargetURL: saveTargetURL,
                sourceWasEncrypted: sourceWasEncrypted,
                password: currentPassword,
                currentPageIndex: currentPageIndex,
                selectedPages: selectedPages,
                hasUnsavedChanges: hasUnsavedChanges,
                actionName: target.actionName
            )
            undoStack.append(undoEntry)
            if undoStack.count > maxHistoryDepth {
                undoStack.removeFirst(undoStack.count - maxHistoryDepth)
            }
        }
        if restoreHistoryEntry(target) {
            showToast("已重做：\(target.actionName)")
        }
    }

    /// 响应菜单栏 ⌘Z：焦点在文本输入框且输入框可撤销时走文本撤销，否则执行文档撤销。
    func performUndoCommand() {
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
           let um = tv.undoManager, um.canUndo {
            um.undo()
            return
        }
        // 文字编辑模式下优先撤销未应用的草稿修改（位置/字体/内容/删除），避免退出编辑丢草稿
        if isTextEditMode, undoTextEditDraft() { return }
        undo()
    }

    /// 响应菜单栏 ⇧⌘Z：焦点在文本输入框且输入框可重做时走文本重做，否则执行文档重做。
    func performRedoCommand() {
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
           let um = tv.undoManager, um.canRedo {
            um.redo()
            return
        }
        if isTextEditMode, redoTextEditDraft() { return }
        redo()
    }

    private func restoreHistoryEntry(_ entry: DocumentHistoryEntry) -> Bool {
        do {
            let doc = try PDFDocumentService.open(url: entry.fileURL, password: entry.password)
            let sum = try PDFDocumentService.summary(url: entry.fileURL, password: entry.password)
            let clampedPage = doc.pageCount > 0 ? min(max(0, entry.currentPageIndex), doc.pageCount - 1) : 0
            let validSel = entry.selectedPages.filter { $0 >= 0 && $0 < doc.pageCount }
            applyLoadedDocument(
                doc: doc,
                summary: sum,
                fileURL: entry.fileURL,
                saveTargetURL: entry.saveTargetURL,
                sourceWasEncrypted: entry.sourceWasEncrypted,
                password: entry.password,
                pageIndex: clampedPage,
                selectedPages: validSel,
                hasUnsavedChanges: entry.hasUnsavedChanges,
                noteRecent: false
            )
            notifications.post(name: .gerbeeJumpToPage, object: clampedPage)
            return true
        } catch {
            errorMessage = "恢复历史状态失败：\(error.localizedDescription)"
            return false
        }
    }

    private func applyLoadedDocument(doc: PDFDocument,
                                     summary sum: DocumentSummary,
                                     fileURL: URL,
                                     saveTargetURL target: URL?,
                                     sourceWasEncrypted encrypted: Bool,
                                     password: String?,
                                     pageIndex: Int,
                                     selectedPages selection: Set<Int>,
                                     hasUnsavedChanges unsaved: Bool,
                                     noteRecent: Bool) {
        document = doc
        summary = sum
        documentURL = fileURL
        saveTargetURL = target
        sourceWasEncrypted = encrypted
        hasUnsavedChanges = unsaved
        currentPassword = password
        pendingOpenURL = nil
        selectedPages = selection
        selectionAnchor = selection.sorted().first
        currentPageIndex = pageIndex
        pageOrder = Array(0..<doc.pageCount)
        searchQuery = ""
        searchHits = []
        activeSearchHit = nil
        textEditBlocksByPage = [:]
        textEditSelectedBlockID = nil
        clearRichMediaDraft()
        openError = nil
        needsPassword = false
        pendingPassword = ""
        if noteRecent {
            NSDocumentController.shared.noteNewRecentDocumentURL(fileURL)
        }
    }

    private func ensureHistorySessionDir() -> URL {
        if let dir = historySessionDir, FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-history-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        historySessionDir = dir
        historyStepCounter = 0
        return dir
    }

    /// 若文件尚未在会话历史目录中，复制一份不可变快照副本，防止后续 ⌘S 覆写原文件破坏历史节点。
    private func freezeFileForHistory(_ url: URL) -> URL? {
        let dir = ensureHistorySessionDir()
        let stdPath = url.standardizedFileURL.path
        let dirPath = dir.standardizedFileURL.path
        if stdPath.hasPrefix(dirPath) {
            return url
        }
        let dest = makeWorkingSnapshotURL(prefix: "snap")
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// 关闭标签时释放该标签的后台任务与临时目录（撤销历史、拖出提取临时目录）。
    func dispose() {
        isDisposed = true
        RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
        clearRichMediaDraft()
        searchTask?.cancel()
        searchTask = nil
        pageSizeFlashTask?.cancel()
        pageSizeFlashTask = nil
        activeTaskToken.cancel()
        // 排队任务可能已分配独立 staging；不能仅移除闭包而漏掉其失败清理。
        let abandonedTasks = taskQueue
        taskQueue.removeAll()
        for task in abandonedTasks { task.onFailure?("文档已关闭，操作已取消") }
        cleanupTemporaryHistory()
        completeDrainedTaskQueueIfNeeded()
    }

    /// 应用退出时清理会话历史临时目录与拖出提取的临时目录。
    func cleanupTemporaryHistory() {
        resetHistorySession()
        cleanupGeneratedDocument()
        for dir in temporaryDragDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDragDirectories.removeAll()
    }

    func registerTemporaryDragDirectory(_ dir: URL) {
        temporaryDragDirectories.append(dir)
    }

    /// 文字编辑模式中是否有尚未「应用修改」的草稿（M-11）。
    var hasUnappliedTextEdits: Bool {
        textEditBlocksByPage.values.contains { list in
            list.contains(where: \.isModified)
        }
    }

    /// 富媒体编辑模式中是否有尚未「应用修改」的草稿。
    var hasUnappliedRichMediaEdits: Bool {
        !richMediaModifiedPages.isEmpty
    }

    /// 清空富媒体草稿与加载缓存（打开新文件、撤销/重做、关闭文档或放弃修改时调用）。
    func clearRichMediaDraft() {
        richMediaObjectsByPage = [:]
        richMediaModifiedPages = []
        richMediaLoadedURL = nil
        richMediaSelectedObjectID = nil
        if isRichMediaDraftDirty { isRichMediaDraftDirty = false }
    }

    /// 同步将富媒体草稿增量写入暂存快照并接入撤销栈（供关闭/切换模式/另存为使用）。
    @discardableResult
    func commitRichMediaDraftSynchronously(exitMode: Bool = false) -> Bool {
        guard hasUnappliedRichMediaEdits else {
            if exitMode {
                RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
                isRichMediaMode = false
                richMediaActiveTool = .select
            }
            return true
        }
        guard let inputURL = documentURL, let doc = document else { return false }
        var fullObjects = richMediaObjectsByPage
        for p in 0..<doc.pageCount where fullObjects[p] == nil {
            fullObjects[p] = []
        }
        let modified = richMediaModifiedPages
        let draft = RichMediaPageDraft(objectsByPage: fullObjects, modifiedPageIndices: modified)
        let outURL = makeWorkingSnapshotURL(prefix: "richmedia")
        let pw = currentPassword
        let keepPage = currentPageIndex
        RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
        do {
            _ = try PDFRichMediaService.applyDraft(draft, to: inputURL, outputURL: outURL, password: pw)
            let refreshed = (try? PDFRichMediaService.listObjects(in: outURL, password: pw))
            var syncedObjects: [Int: [RichMediaObject]] = [:]
            if let refreshed {
                for obj in refreshed { syncedObjects[obj.pageIndex, default: []].append(obj) }
            } else {
                for (p, list) in fullObjects {
                    syncedObjects[p] = list.map { item in
                        var copy = item
                        copy.sourceFileURL = nil
                        return copy
                    }
                }
            }
            openEditedResult(
                url: outURL,
                password: pw,
                actionName: "富媒体修改",
                keepingPage: keepPage,
                keepSaveTarget: true,
                markUnsaved: true
            )
            richMediaObjectsByPage = syncedObjects
            richMediaModifiedPages = []
            richMediaLoadedURL = outURL
            if exitMode {
                isRichMediaMode = false
                richMediaActiveTool = .select
            }
            return true
        } catch {
            errorMessage = "写入富媒体失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 离开富媒体编辑模式前的草稿确认（应用 / 放弃 / 取消）；返回 false 表示用户取消切换。
    @discardableResult
    func confirmLeaveRichMediaModeIfNeeded() -> Bool {
        guard isRichMediaMode else { return true }
        guard hasUnappliedRichMediaEdits else {
            RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
            isRichMediaMode = false
            richMediaActiveTool = .select
            return true
        }
        if let handler = confirmSaveDiscardHandler {
            let allow = handler("离开富媒体编辑前是否应用修改？")
            if allow {
                clearRichMediaDraft()
                RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
                isRichMediaMode = false
                richMediaActiveTool = .select
            }
            return allow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "离开富媒体编辑前是否应用修改？"
        alert.informativeText = "当前有 \(richMediaModifiedPages.count) 页的富媒体修改尚未应用到文档。"
        alert.addButton(withTitle: "应用修改")
        alert.addButton(withTitle: "放弃修改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return commitRichMediaDraftSynchronously(exitMode: true)
        case .alertSecondButtonReturn:
            clearRichMediaDraft()
            RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
            isRichMediaMode = false
            richMediaActiveTool = .select
            return true
        default:
            return false
        }
    }

    /// 未保存确认的可注入钩子（测试用；为 nil 时弹系统三选一对话框）。
    var confirmSaveDiscardHandler: ((String) -> Bool)?

    /// 当存在未保存修改或未应用的文字/富媒体编辑草稿时，弹出确认框；返回 true 表示可以继续后续操作（M-11）。
    func confirmSaveOrDiscardIfNeeded(promptTitle: String = "当前文档有未保存的修改") -> Bool {
        let hasTextDraft = hasUnappliedTextEdits
        let hasRichMediaDraft = hasUnappliedRichMediaEdits
        guard (hasUnsavedChanges || hasTextDraft || hasRichMediaDraft), document != nil else { return true }
        if let handler = confirmSaveDiscardHandler { return handler(promptTitle) }
        if !hasUnsavedChanges && !hasRichMediaDraft && hasTextDraft {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = promptTitle
            alert.informativeText = "「\(displayFileName)」在文字编辑模式中有尚未应用的文字修改。关闭将丢失这些草稿，是否放弃并关闭？"
            alert.addButton(withTitle: "放弃并关闭")
            alert.addButton(withTitle: "取消")
            return alert.runModal() == .alertFirstButtonReturn
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = promptTitle
        if hasRichMediaDraft && hasTextDraft {
            alert.informativeText = "「\(displayFileName)」包含尚未应用的富媒体修改与文字编辑草稿。选择「保存」将先应用富媒体修改并保存文档（文字草稿不会被自动应用）。"
        } else if hasRichMediaDraft {
            alert.informativeText = "「\(displayFileName)」在富媒体编辑模式中有 \(richMediaModifiedPages.count) 页尚未应用的修改。是否先应用并保存更改？"
        } else if hasTextDraft {
            alert.informativeText = "你对「\(displayFileName)」进行了编辑尚未保存（且包含未应用的文字编辑草稿，直接保存不会包含草稿）。是否先保存已提交的更改？"
        } else {
            alert.informativeText = "你对「\(displayFileName)」进行了编辑但尚未保存。是否先保存更改？"
        }
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "放弃修改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if hasRichMediaDraft {
                guard commitRichMediaDraftSynchronously(exitMode: false) else { return false }
            }
            saveDocument()
            return !hasUnsavedChanges && !hasUnappliedRichMediaEdits
        case .alertSecondButtonReturn:
            clearRichMediaDraft()
            return true
        default:
            return false
        }
    }

    private func cleanupGeneratedDocument() {
        if let directory = generatedDocumentDirectory {
            try? FileManager.default.removeItem(at: directory)
            generatedDocumentDirectory = nil
        }
        suggestedOutputAnchorURL = nil
    }

    private func resetHistorySession() {
        undoStack.removeAll()
        redoStack.removeAll()
        if let dir = historySessionDir {
            try? FileManager.default.removeItem(at: dir)
            historySessionDir = nil
        }
        historyStepCounter = 0
    }

    func submitPassword() {
        guard let url = pendingOpenURL ?? documentURL else { return }
        open(url: url, password: pendingPassword)
    }

    /// 取消密码输入：若该标签尚未加载任何文档，则同步移除空白标签（M-13）。
    func cancelPasswordPrompt() {
        pendingOpenURL = nil
        needsPassword = false
        pendingPassword = ""
        openError = nil
        if document == nil, let wm = windowModel, let tab = wm.tabs.first(where: { $0.state === self }) {
            wm.remove(tab)
        }
    }

    func closeDocument() {
        RichMediaPlayerController.shared.stop(forOwnerDocumentID: id)
        resetHistorySession()
        cleanupGeneratedDocument()
        originalDisplayName = nil
        document = nil
        summary = nil
        documentURL = nil
        saveTargetURL = nil
        sourceWasEncrypted = false
        hasUnsavedChanges = false
        currentPassword = nil
        pendingOpenURL = nil
        needsPassword = false
        pendingPassword = ""
        selectedPages = []
        selectionAnchor = nil
        activeInternalDragPages = nil
        activeDragSession = nil
        isTextEditMode = false
        isRichMediaMode = false
        richMediaActiveTool = .select
        clearRichMediaDraft()
        textEditBlocksByPage = [:]
        textEditSelectedBlockID = nil
        isHandPanTool = false
        searchHits = []
        activeSearchHit = nil
        pageOrder = []
        currentPageIndex = 0
    }

    // 重新载入当前文档（工具执行完刷新视图）
    func reloadCurrentDocument() {
        guard let url = documentURL else { return }
        let page = currentPageIndex
        let password = currentPassword
        open(url: url, password: password)
        if let doc = document, !pageOrder.isEmpty {
            currentPageIndex = min(page, max(0, doc.pageCount - 1))
        }
    }

    func toggleSelection(_ index: Int) {
        if selectedPages.contains(index) { selectedPages.remove(index) } else { selectedPages.insert(index) }
        selectionAnchor = index
    }

    /// 点击页面：
    /// - `⌘` 点击：逐个切换选中，不强制切走当前阅读/组织视图；
    /// - `⇧` 点击（或 `⌘+⇧`）：从锚点（或当前页）连续选中到目标页；
    /// - 普通点击：在阅读模式下跳转并清空多选；在组织网格模式下切换该页选中。
    func handlePageClick(_ index: Int, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        let isCmd = modifiers.contains(.command)
        let isShift = modifiers.contains(.shift)

        if isCmd && isShift {
            let anchor = selectionAnchor ?? currentPageIndex
            let lower = min(anchor, index)
            let upper = max(anchor, index)
            selectedPages.formUnion(lower...upper)
            selectionAnchor = anchor
            currentPageIndex = index
            if !isSelectionMode {
                notifications.post(name: .gerbeeJumpToPage, object: index)
            }
            return
        }
        if isCmd {
            toggleSelection(index)
            return
        }
        if isShift {
            let anchor = selectionAnchor ?? currentPageIndex
            let lower = min(anchor, index)
            let upper = max(anchor, index)
            selectedPages = Set(lower...upper)
            selectionAnchor = anchor
            currentPageIndex = index
            if !isSelectionMode {
                notifications.post(name: .gerbeeJumpToPage, object: index)
            }
            return
        }
        if isSelectionMode {
            toggleSelection(index)
        } else {
            selectionAnchor = index
            selectedPages = []
            currentPageIndex = index
            notifications.post(name: .gerbeeJumpToPage, object: index)
        }
    }

    /// 右键菜单 / 拖出操作的目标页列表：如果目标页已在多选中，作用于全部选中页；否则只作用于该页。
    func actionPages(for pageIndex: Int) -> [Int] {
        if selectedPages.contains(pageIndex), !selectedPages.isEmpty {
            return selectedIndicesSorted
        }
        return [pageIndex]
    }

    func selectAllPages() {
        guard let doc = document else { return }
        selectedPages = Set(0..<doc.pageCount)
        selectionAnchor = 0
    }

    func clearSelection() {
        selectedPages = []
        selectionAnchor = nil
    }

    var selectedIndicesSorted: [Int] {
        selectedPages.sorted()
    }

    /// 选择为空时使用当前页；否则返回选中页。
    var effectiveSelection: [Int] {
        if selectedPages.isEmpty { return [currentPageIndex] }
        return selectedPages.sorted()
    }

    // MARK: - 搜索

    func performSearch() {
        searchTask?.cancel()
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchHits = []
            activeSearchHit = nil
            searchInProgress = false
            return
        }
        guard let url = documentURL else { return }
        let password = currentPassword
        searchInProgress = true
        searchTask = Task.detached(priority: .userInitiated) {
            // 防抖：输入停顿 180ms 后才真正搜索，旧任务会被取消
            try? await Task.sleep(nanoseconds: 180_000_000)
            if Task.isCancelled { return }
            let hits: [SearchHit]
            if let doc = try? PDFDocumentService.open(url: url, password: password) {
                hits = PDFDocumentService.search(in: doc, query: query)
            } else {
                hits = []
            }
            if Task.isCancelled { return }
            await MainActor.run {
                guard self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                self.searchHits = hits
                self.searchInProgress = false
                self.activeSearchHit = hits.first
            }
        }
    }

    /// 切换到上/下一个搜索命中（dir = -1 上一个，+1 下一个）。
    func stepSearchHit(_ dir: Int) {
        guard !searchHits.isEmpty else { return }
        let currentIndex = activeSearchHit.flatMap { active in
            searchHits.firstIndex(where: { $0.pageIndex == active.pageIndex && $0.characterOffset == active.characterOffset && $0.occurrenceIndex == active.occurrenceIndex })
        } ?? 0
        let count = searchHits.count
        let next = ((currentIndex + dir) % count + count) % count
        activeSearchHit = searchHits[next]
    }

    // MARK: - 任务执行辅助

    /// 执行一个后台任务；若当前正忙则排队，等前一个任务结束后自动执行（不丢弃）。
    func runTask(_ message: String, onSuccess: (@MainActor (String) -> Void)? = nil,
                 onFailure: (@MainActor (String) -> Void)? = nil,
                 operation: @escaping @Sendable (@escaping ProgressHandler) throws -> String) {
        guard !isDisposed else {
            onFailure?("文档已关闭，操作已取消")
            return
        }
        if isBusy || isCompletingTask {
            taskQueue.append(QueuedTask(message: message, onSuccess: onSuccess, onFailure: onFailure, operation: operation))
            return
        }
        startTask(message, onSuccess: onSuccess, onFailure: onFailure, operation: operation)
    }

    private func startTask(_ message: String, onSuccess: (@MainActor (String) -> Void)?,
                           onFailure: (@MainActor (String) -> Void)?,
                           operation: @escaping @Sendable (@escaping ProgressHandler) throws -> String) {
        guard !isDisposed else {
            onFailure?("文档已关闭，操作已取消")
            return
        }
        activeTaskToken.reset()
        isBusy = true
        busyMessage = message
        progress = 0
        Task.detached(priority: .userInitiated) {
            do {
                let result = try operation { p in
                    Task { @MainActor in
                        if !self.isDisposed { self.progress = p }
                    }
                }
                await MainActor.run {
                    self.isCompletingTask = true
                    self.isBusy = false
                    if self.isDisposed {
                        onFailure?("文档已关闭，操作已取消")
                    } else {
                        self.progress = 1
                        self.toast = result
                        onSuccess?(result)
                    }
                    self.isCompletingTask = false
                    self.runNextQueuedTask()
                }
            } catch {
                await MainActor.run {
                    self.isCompletingTask = true
                    self.isBusy = false
                    if !self.isDisposed { self.errorMessage = error.localizedDescription }
                    onFailure?(error.localizedDescription)
                    self.isCompletingTask = false
                    self.runNextQueuedTask()
                }
            }
        }
    }

    private func runNextQueuedTask() {
        guard !isDisposed, !isBusy, !isCompletingTask, !taskQueue.isEmpty else {
            completeDrainedTaskQueueIfNeeded()
            return
        }
        let next = taskQueue.removeFirst()
        startTask(next.message, onSuccess: next.onSuccess, onFailure: next.onFailure, operation: next.operation)
    }

    private func completeWhenTaskQueueDrains(_ completion: (@MainActor () -> Void)?) {
        guard let completion else { return }
        taskQueueDrainedCallbacks.append(completion)
        completeDrainedTaskQueueIfNeeded()
    }

    private func completeDrainedTaskQueueIfNeeded() {
        guard !hasPendingTasks else { return }
        let callbacks = taskQueueDrainedCallbacks
        taskQueueDrainedCallbacks.removeAll()
        for callback in callbacks { callback() }
    }

    func showToast(_ message: String) {
        toast = message
    }

    // MARK: - 保存 / 另存为

    /// ⌘S：把当前文档写回目标文件（含已拖拽重排/旋转/删页后的内容）。
    /// - 加密文档（解锁后直接写回会丢失密码保护）与无原始保存路径的临时转换文档自动转为「另存为」。
    func saveDocument() {
        if hasUnappliedRichMediaEdits {
            if isRichMediaMode {
                notifications.post(name: .gerbeeRichMediaRequestSave, object: nil)
                return
            } else {
                guard commitRichMediaDraftSynchronously(exitMode: false) else { return }
            }
        }
        guard !needsPassword else { return }
        guard let doc = document else { return }
        guard let target = saveTargetURL, !sourceWasEncrypted, !doc.isEncrypted, !isTemporaryURL(target) else {
            saveDocumentAs()
            return
        }
        let dir = target.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".gerbee-save-\(UUID().uuidString).pdf")
        do {
            // 若当前 documentURL 已经是最新磁盘快照文件，直接原子复制能保留 PDFOutline/原流；否则回退 PDFDocument.write
            if let currentFile = documentURL,
               currentFile.standardizedFileURL != target.standardizedFileURL,
               FileManager.default.fileExists(atPath: currentFile.path) {
                try FileManager.default.copyItem(at: currentFile, to: tmp)
            } else {
                guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(target.lastPathComponent) }
            }
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: target)
            }
            documentURL = target
            originalDisplayName = nil
            hasUnsavedChanges = false
            summary = try? PDFDocumentService.summary(url: target)
            showToast("已保存：\(target.lastPathComponent)")
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 保存框选择钩子（测试用）；取消返回 nil，不改变未保存标记或保存目标。
    var savePanelHandler: ((String, URL?) -> URL?)?

    /// ⇧⌘S：把当前文档另存为新文件，并切换到新文件。
    func saveDocumentAs() {
        if hasUnappliedRichMediaEdits {
            guard commitRichMediaDraftSynchronously(exitMode: false) else { return }
        }
        guard document != nil else { return }
        let anchorDir = outputAnchorURL?.deletingLastPathComponent()
        let out: URL?
        if let handler = savePanelHandler {
            out = handler(displayFileName, anchorDir)
        } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = displayFileName
            if let anchorDir, !isTemporaryURL(anchorDir) { panel.directoryURL = anchorDir }
            panel.canCreateDirectories = true
            out = panel.runModal() == .OK ? panel.url : nil
        }
        guard let out else { return }
        _ = saveDocument(to: out)
    }

    /// 已明确选择的保存目标（合并并保存 / 另存为共用）；先原子暂存，失败不破坏已有正式文件。
    @discardableResult
    func saveDocument(to out: URL) -> Bool {
        guard let doc = document, !needsPassword else { return false }
        let tmp = out.deletingLastPathComponent().appendingPathComponent(".gerbee-saveas-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            if let currentFile = documentURL,
               !doc.isEncrypted,
               FileManager.default.fileExists(atPath: currentFile.path),
               currentFile.standardizedFileURL != out.standardizedFileURL {
                try FileManager.default.copyItem(at: currentFile, to: tmp)
            } else {
                guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(out.lastPathComponent) }
            }
            if FileManager.default.fileExists(atPath: out.path) {
                _ = try FileManager.default.replaceItemAt(out, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: out)
            }
            saveTargetURL = out
            documentURL = out
            suggestedOutputAnchorURL = nil
            originalDisplayName = nil
            sourceWasEncrypted = false
            hasUnsavedChanges = false
            summary = try? PDFDocumentService.summary(url: out)
            NSDocumentController.shared.noteNewRecentDocumentURL(out)
            showToast("已保存：\(out.lastPathComponent)")
            return true
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
            return false
        }
    }

    private func isTemporaryURL(_ url: URL) -> Bool {
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(tmp) || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/")
    }
}


/// 跨线程取消标记（锁保护）。
final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
