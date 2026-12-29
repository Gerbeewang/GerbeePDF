// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFKit
import AppKit
import UniformTypeIdentifiers

// MARK: - 自定义内部页面拖拽 UTI（与外部文件 fileURL 完全隔离）

extension UTType {
    static let gerbeePageDrag = UTType(exportedAs: "com.gerbee.gerbeepdf.page-drag", conformingTo: .data)
}

extension NSPasteboard.PasteboardType {
    static let gerbeePageDrag = NSPasteboard.PasteboardType(UTType.gerbeePageDrag.identifier)
}

// MARK: - 实时帧位置存储（供统一 DropDelegate 准确判断槽位）

@MainActor
final class DropFrameStore {
    var frames: [Int: CGRect] = [:]
}

// MARK: - Adobe 风格页面插入线

struct AdobeInsertionLine: View {
    let active: Bool
    var axis: Axis = .horizontal

    var body: some View {
        Group {
            if axis == .horizontal {
                ZStack {
                    // 静止时在页间显示清晰细横线，拖动悬停时切换为亮蓝色插入指示条（高度固定不跳动）
                    Rectangle()
                        .fill(Color.primary.opacity(0.16))
                        .frame(height: 1)
                        .padding(.horizontal, 12)
                        .opacity(active ? 0 : 1)
                    if active {
                        HStack(spacing: 0) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(height: 3)
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                        }
                        .padding(.horizontal, 4)
                    }
                }
                .frame(height: 14)
            } else {
                ZStack {
                    if active {
                        VStack(spacing: 0) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: 3)
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                        }
                    }
                }
                .frame(width: 10)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 原生 AppKit 页面缩略图交互与拖出提取控制器

/// 负责单个页面卡片的点击（含 ⌘/⇧/双击）与原生 AppKit 拖拽会话：
/// - 拖入本应用侧栏/网格：传递 `.gerbeePageDrag` 完成零临时文件调序；
/// - 拖出到桌面 / 访达 / 任意位置或其它 App：按需把拖拽页（支持多选）直接提取为真实 PDF 文件。
struct PageThumbnailInteractionOverlay: NSViewRepresentable {
    let pageIndex: Int
    let doc: PDFDocument
    let state: AppState
    let onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> InteractionView {
        let view = InteractionView()
        updateView(view)
        return view
    }

    func updateNSView(_ nsView: InteractionView, context: Context) {
        updateView(nsView)
    }

    private func updateView(_ view: InteractionView) {
        view.pageIndex = pageIndex
        view.doc = doc
        view.state = state
        view.onDoubleClick = onDoubleClick
    }

    final class InteractionView: NSView {
        var pageIndex: Int = 0
        weak var doc: PDFDocument?
        weak var state: AppState?
        var onDoubleClick: (() -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { false }

        override func menu(for event: NSEvent) -> NSMenu? {
            var parent = superview
            while let p = parent {
                if let m = p.menu(for: event) {
                    return m
                }
                parent = p.superview
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                super.mouseDown(with: event)
                return
            }
            guard let window else {
                super.mouseDown(with: event)
                return
            }
            let downModifiers = event.modifierFlags
            let downClickCount = event.clickCount
            let startPoint = event.locationInWindow
            var startedDrag = false

            while true {
                guard let next = window.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp],
                    until: .distantFuture,
                    inMode: .eventTracking,
                    dequeue: true
                ) else { break }

                if next.type == .leftMouseUp {
                    if !startedDrag {
                        handleClick(modifiers: downModifiers, clickCount: max(downClickCount, next.clickCount))
                    }
                    break
                }

                if next.type == .leftMouseDragged {
                    let pt = next.locationInWindow
                    if hypot(pt.x - startPoint.x, pt.y - startPoint.y) >= 5.0 {
                        startedDrag = true
                        startDrag(with: event)
                        break
                    }
                }
            }
        }

        @MainActor
        private func handleClick(modifiers: NSEvent.ModifierFlags, clickCount: Int) {
            guard let state else { return }
            if clickCount >= 2,
               !modifiers.contains(.command),
               !modifiers.contains(.shift),
               let onDoubleClick {
                onDoubleClick()
                return
            }
            state.handlePageClick(pageIndex, modifiers: modifiers)
        }

        @MainActor
        private func startDrag(with event: NSEvent) {
            guard let state, let sourceURL = state.documentURL else { return }
            let pages = state.actionPages(for: pageIndex)
            guard !pages.isEmpty else { return }

            let baseName = (state.outputAnchorURL ?? sourceURL).deletingPathExtension().lastPathComponent
            let fileName = PDFDocumentService.suggestedExtractFileName(baseName: baseName, pageIndices: pages)

            let controller = PageDragSessionController(
                sourceURL: sourceURL,
                password: state.currentPassword,
                pages: pages,
                fileName: fileName,
                state: state
            )
            state.activeInternalDragPages = pages
            state.didCompleteInternalDrop = false
            state.activeDragSession = controller

            let pbItem = NSPasteboardItem()
            let payload = pages.map(String.init).joined(separator: ",")
            pbItem.setData(Data(payload.utf8), forType: .gerbeePageDrag)
            // 仅在外部位置实际读取文件时才延迟生成提取后的 PDF（内部调序零磁盘开销）
            pbItem.setDataProvider(controller, forTypes: [.fileURL, .pdf])

            let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
            let preview = buildDragPreviewImage(pages: pages)
            let previewSize = preview?.size ?? NSSize(width: 96, height: 120)
            let previewRect = NSRect(
                x: (bounds.width - previewSize.width) / 2,
                y: (bounds.height - previewSize.height) / 2,
                width: previewSize.width,
                height: previewSize.height
            )
            draggingItem.setDraggingFrame(previewRect, contents: preview)

            beginDraggingSession(with: [draggingItem], event: event, source: controller)
        }

        private func buildDragPreviewImage(pages: [Int]) -> NSImage? {
            guard let page = doc?.page(at: pageIndex),
                  let cg = Rasterizer.thumbnail(page: page, maxSize: CGSize(width: 110, height: 130)) else {
                return nil
            }
            let thumbW = CGFloat(cg.width)
            let thumbH = CGFloat(cg.height)
            let canvasSize = NSSize(width: thumbW + 14, height: thumbH + 14)
            let img = NSImage(size: canvasSize)
            img.lockFocus()
            defer { img.unlockFocus() }

            if pages.count > 1 {
                let backRect = NSRect(x: 9, y: 10, width: thumbW, height: thumbH)
                NSColor.controlBackgroundColor.withAlphaComponent(0.92).setFill()
                NSBezierPath(roundedRect: backRect, xRadius: 5, yRadius: 5).fill()
                NSColor.separatorColor.setStroke()
                NSBezierPath(roundedRect: backRect, xRadius: 5, yRadius: 5).stroke()
            }

            let frontRect = NSRect(x: 4, y: 4, width: thumbW, height: thumbH)
            let thumbImage = NSImage(cgImage: cg, size: NSSize(width: thumbW, height: thumbH))
            thumbImage.draw(in: frontRect)
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            let border = NSBezierPath(roundedRect: frontRect, xRadius: 4, yRadius: 4)
            border.lineWidth = 1.5
            border.stroke()

            let badgeText = pages.count > 1 ? "\(pages.count) 页" : "第 \(pageIndex + 1) 页"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let textSize = (badgeText as NSString).size(withAttributes: attrs)
            let pillW = textSize.width + 12
            let pillH: CGFloat = 18
            let pillRect = NSRect(x: canvasSize.width - pillW - 2, y: canvasSize.height - pillH - 2, width: pillW, height: pillH)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2).fill()
            (badgeText as NSString).draw(
                at: NSPoint(x: pillRect.minX + 6, y: pillRect.minY + (pillH - textSize.height) / 2),
                withAttributes: attrs
            )
            return img
        }
    }
}

/// 独立持有拖拽期上下文的 AppKit 代理对象：
/// - 为外部接收方（Finder / 桌面 / 微信 / 浏览器 / 终端 / 邮件等）按需延迟提取 PDF；
/// - 确保拖拽过程中即使原始视图被 `LazyVStack` 回收也不会崩溃。
final class PageDragSessionController: NSObject, NSDraggingSource, NSPasteboardItemDataProvider {
    let sourceURL: URL
    let password: String?
    let pages: [Int]
    let fileName: String
    weak var state: AppState?

    private var tempDir: URL?
    private var materializedPDFURL: URL?

    init(sourceURL: URL, password: String?, pages: [Int], fileName: String, state: AppState) {
        self.sourceURL = sourceURL
        self.password = password
        self.pages = pages
        self.fileName = fileName
        self.state = state
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .withinApplication:
            return [.move, .copy]
        case .outsideApplication:
            return [.copy]
        @unknown default:
            return [.copy]
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let exportedURL = materializedPDFURL
        let tempDirCopy = tempDir
        let count = pages.count
        let pageLabel = count == 1 ? "第 \(pages[0] + 1) 页" : "\(count) 页"
        let name = fileName

        Task { @MainActor [weak state] in
            guard let state else {
                if operation == [], let tempDirCopy {
                    try? FileManager.default.removeItem(at: tempDirCopy)
                }
                return
            }
            let wasInternal = state.didCompleteInternalDrop
            state.didCompleteInternalDrop = false
            state.activeInternalDragPages = nil
            state.activeDragSession = nil

            if operation == [] || wasInternal {
                if let tempDirCopy {
                    try? FileManager.default.removeItem(at: tempDirCopy)
                }
                return
            }
            if exportedURL != nil, let tempDirCopy {
                state.registerTemporaryDragDirectory(tempDirCopy)
                state.showToast("已提取\(pageLabel)：\(name)")
            }
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .fileURL || type == .pdf else { return }
        guard let url = ensureExtractedPDF() else { return }
        if type == .fileURL {
            item.setString(url.absoluteString, forType: .fileURL)
        } else if type == .pdf, let data = try? Data(contentsOf: url) {
            item.setData(data, forType: .pdf)
        }
    }

    private func ensureExtractedPDF() -> URL? {
        if let existing = materializedPDFURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-drag-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let outURL = dir.appendingPathComponent(fileName)
            try PDFDocumentService.extractPages(url: sourceURL, pageIndices: pages, outputURL: outURL, password: password)
            tempDir = dir
            materializedPDFURL = outURL
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: dir)
            Task { @MainActor [weak state] in
                state?.errorMessage = "拖出提取页面失败：\(error.localizedDescription)"
            }
            return nil
        }
    }
}

// MARK: - 统一 Drop 辅助（解析内部页列表 + 计算侧栏/网格槽位）

enum PageDropHelper {
    /// 读取内部拖动的页码集合：优先同步读 `state.activeInternalDragPages`，缺失时再读 pasteboard payload。
    @MainActor
    static func resolveMovingPages(info: DropInfo, state: AppState, completion: @escaping @MainActor ([Int]) -> Void) {
        if let pages = state.activeInternalDragPages, !pages.isEmpty {
            completion(pages)
            return
        }
        let providers = info.itemProviders(for: [.gerbeePageDrag])
        guard let first = providers.first else { return }
        first.loadDataRepresentation(forTypeIdentifier: UTType.gerbeePageDrag.identifier) { data, _ in
            guard let data, let str = String(data: data, encoding: .utf8) else { return }
            let pages = str.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !pages.isEmpty else { return }
            Task { @MainActor in completion(pages) }
        }
    }

    /// 侧栏（单列纵向）按指针 y 坐标计算落点槽位（`0...pageCount`）。
    /// 页上半区 = 插到该页前（`pageIndex`）；页下半区 / 空白下方 = 插到该页后（`pageIndex + 1`）。
    static func sidebarSlot(at location: CGPoint, frames: [Int: CGRect], pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let sorted = frames
            .filter { $0.key >= 0 && $0.key < pageCount }
            .sorted { $0.value.minY < $1.value.minY }
        guard let first = sorted.first, let last = sorted.last else { return pageCount }
        if location.y < first.value.midY {
            return first.key
        }
        for (idx, frame) in sorted where location.y < frame.midY {
            return idx
        }
        return min(pageCount, last.key + 1)
    }

    /// 组织网格（多列二维）按指针位置计算落点槽位（`0...pageCount`）。
    static func gridSlot(at location: CGPoint, frames: [Int: CGRect], pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let valid = frames
            .filter { $0.key >= 0 && $0.key < pageCount }
            .sorted { $0.key < $1.key }
        guard !valid.isEmpty else { return pageCount }

        // 按行聚合（同一行卡片的 midY 接近）
        var rows: [[(key: Int, frame: CGRect)]] = []
        for entry in valid {
            if let lastRowIdx = rows.indices.last,
               let rep = rows[lastRowIdx].first,
               abs(entry.value.midY - rep.frame.midY) < max(40, rep.frame.height * 0.45) {
                rows[lastRowIdx].append((entry.key, entry.value))
            } else {
                rows.append([(entry.key, entry.value)])
            }
        }
        for i in rows.indices {
            rows[i].sort { $0.frame.minX < $1.frame.minX }
        }

        // 在最后一行底部以下的大片空白区直接追加到文档末尾
        if let lastRow = rows.last,
           let rowMaxY = lastRow.map(\.frame.maxY).max(),
           location.y > rowMaxY + 14,
           let lastCard = lastRow.last {
            return min(pageCount, lastCard.key + 1)
        }

        // 找纵向最接近指针的行
        guard let matchedRow = rows.min(by: { lhs, rhs in
            let ly = lhs.map(\.frame.midY).reduce(0, +) / CGFloat(lhs.count)
            let ry = rhs.map(\.frame.midY).reduce(0, +) / CGFloat(rhs.count)
            return abs(location.y - ly) < abs(location.y - ry)
        }) else { return pageCount }

        for card in matchedRow where location.x < card.frame.midX {
            return card.key
        }
        if let lastCard = matchedRow.last {
            return min(pageCount, lastCard.key + 1)
        }
        return pageCount
    }

    static func isInternalNoOp(totalCount: Int, moving: [Int], insertSlot: Int) -> Bool {
        let targetOrder = PDFDocumentService.reorderedOrder(totalCount: totalCount, moving: moving, insertSlot: insertSlot)
        return targetOrder == Array(0..<totalCount)
    }
}

// MARK: - 侧栏与组织网格统一 DropDelegate（内部调序 + 外部文件插入合一，无嵌套拦截冲突）

enum PageDropSlotMode {
    case sidebar
    case grid
}

struct UnifiedPageDropDelegate: DropDelegate {
    let mode: PageDropSlotMode
    let state: AppState
    let frameStore: DropFrameStore
    let pageCount: Int
    @Binding var activeInsertSlot: Int?

    private func isInternalDrag(_ info: DropInfo) -> Bool {
        // 仅当当前标签自身发起了内部页面拖拽时才走调序；跨窗口页面拖拽应落回 .fileURL 走外部插页（M-10）。
        state.activeInternalDragPages != nil
    }

    private func computeSlot(at location: CGPoint) -> Int {
        switch mode {
        case .sidebar:
            return PageDropHelper.sidebarSlot(at: location, frames: frameStore.frames, pageCount: pageCount)
        case .grid:
            return PageDropHelper.gridSlot(at: location, frames: frameStore.frames, pageCount: pageCount)
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        isInternalDrag(info) || info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        updateSlot(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateSlot(for: info)
        return DropProposal(operation: isInternalDrag(info) ? .move : .copy)
    }

    func dropExited(info: DropInfo) {
        activeInsertSlot = nil
    }

    private func updateSlot(for info: DropInfo) {
        let slot = computeSlot(at: info.location)
        if isInternalDrag(info),
           let moving = state.activeInternalDragPages,
           PageDropHelper.isInternalNoOp(totalCount: pageCount, moving: moving, insertSlot: slot) {
            activeInsertSlot = nil
        } else {
            activeInsertSlot = slot
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let slot = computeSlot(at: info.location)
        activeInsertSlot = nil

        if isInternalDrag(info) {
            state.didCompleteInternalDrop = true
            PageDropHelper.resolveMovingPages(info: info, state: state) { pages in
                PageOrganizer.reorderMultiple(moving: pages, insertSlot: slot, state: state)
            }
            return true
        }

        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        DropLoader.loadURLs(providers) { urls in
            let supported = urls.filter { $0.pathExtension.lowercased() == "pdf" || ImageSupport.isSupportedImage($0) }
            guard !supported.isEmpty else {
                state.errorMessage = "只能拖入 PDF 或图片（JPG / PNG / HEIC / TIFF / BMP / GIF / WebP）。"
                return
            }
            PageOrganizer.insertExternalFiles(supported, at: slot, state: state)
        }
        return true
    }
}

/// 主工作区阅读区（Detail）外部文件 DropDelegate：明确拒绝内部页面拖拽，只接受外部文件打开/合并。
struct MainWorkspaceExternalDropDelegate: DropDelegate {
    let state: AppState

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.gerbeePageDrag]) || state.activeInternalDragPages != nil {
            return false
        }
        return info.hasItemsConforming(to: [.fileURL])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if info.hasItemsConforming(to: [.gerbeePageDrag]) || state.activeInternalDragPages != nil {
            return DropProposal(operation: .forbidden)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.gerbeePageDrag]) || state.activeInternalDragPages != nil {
            return false
        }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        DropLoader.loadURLs(providers) { urls in
            WorkspaceCoordinator.shared.openDocuments(urls, in: state.windowModel)
        }
        return true
    }
}
