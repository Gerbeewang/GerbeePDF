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
    @Published var needsPassword = false
    @Published var pendingPassword: String = ""

    // 选择与页面组织
    @Published var selectedPages: Set<Int> = []
    @Published var isSelectionMode = false
    @Published var currentPageIndex: Int = 0
    @Published var pageOrder: [Int] = []   // 当前页序（重排后替换）

    // 搜索
    @Published var searchQuery = ""
    @Published var searchHits: [SearchHit] = []
    @Published var searchInProgress = false
    @Published var activeSearchHit: SearchHit?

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

    // 检查更新
    @Published var updateState: UpdateChecker.State = .idle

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
            documentURL = url
            needsPassword = true
            pendingPassword = ""
            openError = nil
        } catch PDFEngineError.wrongPassword {
            needsPassword = true
            openError = "密码错误，请重试"
        } catch {
            openError = error.localizedDescription
        }
    }

    func submitPassword() {
        guard let url = documentURL else { return }
        open(url: url, password: pendingPassword)
    }

    func closeDocument() {
        document = nil
        summary = nil
        documentURL = nil
        selectedPages = []
        searchHits = []
        pageOrder = []
        currentPageIndex = 0
    }

    // 重新载入当前文档（工具执行完刷新视图）
    func reloadCurrentDocument() {
        guard let url = documentURL else { return }
        let page = currentPageIndex
        let selected = selectedPages
        let query = searchQuery
        open(url: url)
        if let doc = document, !pageOrder.isEmpty {
            currentPageIndex = min(page, max(0, doc.pageCount - 1))
        }
        _ = selected
        _ = query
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
        guard let doc = document else { return }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { searchHits = []; return }
        searchInProgress = true
        Task.detached(priority: .userInitiated) {
            let hits = PDFDocumentService.search(in: doc, query: query)
            await MainActor.run {
                self.searchHits = hits
                self.searchInProgress = false
            }
        }
    }

    // MARK: - 任务执行辅助

    func runTask(_ message: String, onSuccess: (@MainActor (String) -> Void)? = nil,
                 operation: @escaping @Sendable (@escaping ProgressHandler) throws -> String) {
        guard !isBusy else { return }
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
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func showToast(_ message: String) {
        toast = message
    }

    // MARK: - 保存 / 另存为

    /// ⌘S：把当前内存中的文档写回当前文件。
    /// - 加密文档（解锁后直接写回会丢失密码保护）与临时转换文档（图片临时转成 PDF）自动转为「另存为」。
    func saveDocument() {
        guard let url = documentURL, let doc = document else { return }
        if doc.isEncrypted || isTemporaryURL(url) {
            saveDocumentAs()
            return
        }
        do {
            let dir = url.deletingLastPathComponent()
            let tmp = dir.appendingPathComponent(".gerbee-save-\(UUID().uuidString).pdf")
            guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(url.lastPathComponent) }
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            summary = try? PDFDocumentService.summary(url: url)
            showToast("已保存：\(url.lastPathComponent)")
        } catch {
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
            open(url: out)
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
