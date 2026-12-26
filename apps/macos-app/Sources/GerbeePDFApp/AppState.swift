// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit
import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// 主 App 全局状态（@MainActor）。
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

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

    // 选择与页面组织
    @Published var selectedPages: Set<Int> = []
    @Published var isSelectionMode = false
    @Published var currentPageIndex: Int = 0
    @Published var pageOrder: [Int] = []   // 当前页序（重排后替换）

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
    @Published var showAbout = false
    @Published var showSettings = false
    @Published var showFinderGuide = false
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

    // 任务队列（并发请求排队执行，不丢弃）
    private struct QueuedTask {
        let message: String
        let onSuccess: (@MainActor (String) -> Void)?
        let operation: @Sendable (@escaping ProgressHandler) throws -> String
    }
    private var taskQueue: [QueuedTask] = []

    // 扩展状态
    @Published var extensionEnabled: Bool = FinderExtensionManager.isExtensionEnabled()
    @Published var extensionNote: String?

    // 请求文件打开（从 Finder 拖入/打开方式）
    func open(url: URL, password: String? = nil) {
        // 打开前验证
        do {
            let doc = try PDFDocumentService.open(url: url, password: password)
            let sum = try PDFDocumentService.summary(url: url, password: password)
            document = doc
            summary = sum
            documentURL = url
            PrintService.Console.shared.currentDocument = doc
            PrintService.Console.shared.currentDocumentURL = url
            // 记录已解锁密码（加密文档后续所有工具操作都需要）；未加密文档不保留密码
            currentPassword = doc.isEncrypted ? password : nil
            pendingOpenURL = nil
            selectedPages = []
            currentPageIndex = 0
            pageOrder = Array(0..<doc.pageCount)
            searchQuery = ""
            searchHits = []
            activeSearchHit = nil
            openError = nil
            needsPassword = false
            pendingPassword = ""
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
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
            // 已打开其他文档时 EmptyStateView 不可见，需用 alert 明确告知失败原因
            if document != nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    func submitPassword() {
        guard let url = pendingOpenURL ?? documentURL else { return }
        open(url: url, password: pendingPassword)
    }

    /// 取消密码输入：只清理待打开请求，不影响当前已打开的文档。
    func cancelPasswordPrompt() {
        pendingOpenURL = nil
        needsPassword = false
        pendingPassword = ""
        openError = nil
    }

    func closeDocument() {
        document = nil
        summary = nil
        documentURL = nil
        PrintService.Console.shared.currentDocument = nil
        PrintService.Console.shared.currentDocumentURL = nil
        currentPassword = nil
        pendingOpenURL = nil
        needsPassword = false
        pendingPassword = ""
        selectedPages = []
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
    }

    func selectAllPages() {
        guard let doc = document else { return }
        selectedPages = Set(0..<doc.pageCount)
    }

    func clearSelection() {
        selectedPages = []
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
            // 用独立打开的 PDFDocument 在后台线程搜索，避免与主线程 PDFView 共享非线程安全的同一个 PDFDocument
            // 局部常量，避免 captured var 跨并发域读写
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
                 operation: @escaping @Sendable (@escaping ProgressHandler) throws -> String) {
        if isBusy {
            taskQueue.append(QueuedTask(message: message, onSuccess: onSuccess, operation: operation))
            return
        }
        startTask(message, onSuccess: onSuccess, operation: operation)
    }

    private func startTask(_ message: String, onSuccess: (@MainActor (String) -> Void)?,
                           operation: @escaping @Sendable (@escaping ProgressHandler) throws -> String) {
        isBusy = true
        busyMessage = message
        progress = 0
        Task.detached(priority: .userInitiated) {
            do {
                let result = try operation { p in
                    Task { @MainActor in self.progress = p }
                }
                await MainActor.run {
                    self.isBusy = false
                    self.progress = 1
                    self.toast = result
                    onSuccess?(result)
                    self.runNextQueuedTask()
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                    self.runNextQueuedTask()
                }
            }
        }
    }

    private func runNextQueuedTask() {
        guard !isBusy, !taskQueue.isEmpty else { return }
        let next = taskQueue.removeFirst()
        startTask(next.message, onSuccess: next.onSuccess, operation: next.operation)
    }

    func showToast(_ message: String) {
        toast = message
    }

    // MARK: - 保存 / 另存为

    /// ⌘S：把当前内存中的文档写回当前文件。
    /// - 加密文档（解锁后直接写回会丢失密码保护）与临时转换文档（图片临时转成 PDF）自动转为「另存为」。
    func saveDocument() {
        guard !needsPassword else { return }
        guard let url = documentURL, let doc = document else { return }
        if doc.isEncrypted || isTemporaryURL(url) {
            saveDocumentAs()
            return
        }
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".gerbee-save-\(UUID().uuidString).pdf")
        do {
            guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(url.lastPathComponent) }
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            summary = try? PDFDocumentService.summary(url: url)
            showToast("已保存：\(url.lastPathComponent)")
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    /// ⇧⌘S：把当前文档另存为新文件，并切换到新文件。
    func saveDocumentAs() {
        guard let doc = document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = documentURL?.lastPathComponent ?? "未命名.pdf"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do {
            guard doc.write(to: out) else { throw PDFEngineError.writeFailed(out.lastPathComponent) }
            open(url: out, password: currentPassword)
            showToast("已另存为：\(out.lastPathComponent)")
        } catch {
            errorMessage = "另存为失败：\(error.localizedDescription)"
        }
    }

    private func isTemporaryURL(_ url: URL) -> Bool {
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(tmp) || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/")
    }
}
