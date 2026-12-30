// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import AppKit
import SwiftUI
import PDFKit
import PDFCoreKit
import AVFoundation

/// 阅读态富媒体交互层：
/// 在非富媒体编辑模式下，叠放在 `PDFView` 上方的一层透明 NSView。
/// 仅在视频/音频/3D 富媒体对象右上角放置一枚小巧的「▶」胶囊按钮（不铺满对象区域，因此 100% 不干扰文字选择、复制和批注），
/// 点击后在该富媒体对象位置原位弹出播放器；3D 模型可点击提取/查看。
/// 用户自建的富媒体按钮（/Widget）由 PDFView 原生显示 `/AP` 外观，本层在按钮区域提供点击热区以执行 GerbeePDF 动作，
/// 且仅当按钮在 GerbeePDF 管理列表内时启用，避免影响原有表单按钮。
@MainActor
final class RichMediaReaderOverlayView: NSView {
    private struct FileCacheKey: Equatable {
        let path: String
        let modDate: Date?
        let fileSize: Int64
        let undoCount: Int
        let redoCount: Int
    }

    weak var pdfView: PDFView?
    weak var state: AppState?

    private var allDocumentObjects: [RichMediaObject] = []
    private var visibleObjects: [RichMediaObject] = []
    private var refreshTimer: Timer?
    private var badgeFrames: [(obj: RichMediaObject, frame: CGRect)] = []
    private var cachedFramesByObjID: [String: CGRect] = [:]
    private var hoveredObjectID: String?

    private var inlinePlayerContainer: NSView?
    private var inlinePlayerObjectID: String?
    private var inlinePlayerObject: RichMediaObject?

    private var loadedCacheKey: FileCacheKey?
    private var loadGeneration: Int = 0
    private var loadTask: Task<Void, Never>?

    private var buttonCommandObserver: NSObjectProtocol?
    private weak var observedStateForButtons: AppState?
    private var pdfViewObservers: [NSObjectProtocol] = []
    private weak var observedPDFView: PDFView?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupCommon()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupCommon()
    }

    private func setupCommon() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        refreshTimer?.invalidate()
        loadTask?.cancel()
        if let obs = buttonCommandObserver {
            observedStateForButtons?.notifications.removeObserver(obs)
        }
        for obs in pdfViewObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// 绑定当前视图与文档状态，注册按钮播放请求与滚动/缩放通知。
    func bind(pdfView: PDFView, state: AppState) {
        self.pdfView = pdfView
        self.state = state

        if observedStateForButtons !== state {
            if let obs = buttonCommandObserver {
                observedStateForButtons?.notifications.removeObserver(obs)
                buttonCommandObserver = nil
            }
            observedStateForButtons = state
            buttonCommandObserver = state.notifications.addObserver(
                forName: .gerbeeRichMediaButtonPlayRequest,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let cmd = note.object as? RichMediaButtonMediaCommand else { return }
                Task { @MainActor in
                    self?.handleButtonMediaCommand(cmd)
                }
            }
        }

        if observedPDFView !== pdfView {
            for obs in pdfViewObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            pdfViewObservers.removeAll()
            observedPDFView = pdfView
            let names: [Notification.Name] = [.PDFViewVisiblePagesChanged, .PDFViewScaleChanged, .PDFViewPageChanged]
            for name in names {
                let obs = NotificationCenter.default.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.recomputeVisibleGeometry()
                    }
                }
                pdfViewObservers.append(obs)
            }
        }
    }

    /// 在视图卸载 / 替换时显式释放定时器、监听与本层托管的播放器（绝不误杀其他窗口播放器）。
    func teardown() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        loadTask?.cancel()
        loadTask = nil
        if let obs = buttonCommandObserver {
            observedStateForButtons?.notifications.removeObserver(obs)
            buttonCommandObserver = nil
        }
        observedStateForButtons = nil
        for obs in pdfViewObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        pdfViewObservers.removeAll()
        observedPDFView = nil
        stopInlinePlayer()
        removeFromSuperview()
    }

    private func handleButtonMediaCommand(_ cmd: RichMediaButtonMediaCommand) {
        guard let state, !state.isRichMediaMode, !state.isTextEditMode, !state.isSelectionMode else { return }
        switch cmd.action {
        case .playMedia, .pauseMedia:
            showPlayerOverlay(for: cmd.target)
        case .stopMedia:
            if inlinePlayerObjectID == cmd.target.id {
                stopInlinePlayer()
            }
        default:
            break
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // point 位于 superview 坐标系；先转换到 self（flipped，左上原点）
        let local = convert(point, from: superview)

        // 若正在显示原位播放器（直接作为 self 子视图托管，坐标系与 self 严格一致），让播放器接收事件
        if let container = inlinePlayerContainer, !container.isHidden, container.frame.contains(local) {
            return container.hitTest(local) ?? container
        }

        guard !visibleObjects.isEmpty,
              let state = state,
              !state.isRichMediaMode,
              !state.isTextEditMode,
              !state.isSelectionMode else {
            return nil
        }

        for entry in badgeFrames {
            if entry.frame.width > 0 && entry.frame.height > 0 && entry.frame.insetBy(dx: -3, dy: -3).contains(local) {
                return self
            }
            if entry.obj.kind == .button,
               let btnFrame = buttonFrameOnOverlay(for: entry.obj)?.insetBy(dx: -2, dy: -2),
               btnFrame.contains(local) {
                return self
            }
        }
        return nil
    }

    private func buttonFrameOnOverlay(for obj: RichMediaObject) -> CGRect? {
        cachedFramesByObjID[obj.id]
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hover = badgeFrames.first(where: {
            $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.insetBy(dx: -2, dy: -2).contains(p)
        })?.obj.id
        if hover != hoveredObjectID {
            hoveredObjectID = hover
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let state = state else { return }
        for entry in badgeFrames {
            if entry.frame.width > 0 && entry.frame.height > 0 && entry.frame.insetBy(dx: -4, dy: -4).contains(p) {
                triggerObject(obj: entry.obj, state: state)
                return
            }
            if entry.obj.kind == .button,
               let bf = buttonFrameOnOverlay(for: entry.obj)?.insetBy(dx: -2, dy: -2),
               bf.contains(p) {
                if let msg = RichMediaPlayerController.shared.performButtonAction(entry.obj, state: state) {
                    state.showToast(msg)
                }
                return
            }
        }
    }

    private func triggerObject(obj: RichMediaObject, state: AppState) {
        switch obj.kind {
        case .video, .sound:
            if inlinePlayerObjectID == obj.id && inlinePlayerContainer != nil {
                stopInlinePlayer()
            } else {
                startInlinePlayer(for: obj, state: state)
            }
        case .threeD:
            let alert = NSAlert()
            alert.messageText = "3D 模型：\(obj.title)"
            alert.informativeText = "文件：\(obj.fileName)（\(ByteCountFormatter.string(fromByteCount: obj.fileSize, countStyle: .file))）\n可在 GerbeePDF 中提取该模型，或在支持 3D 的阅读器（如 Adobe Acrobat）中直接交互查看。"
            alert.addButton(withTitle: "提取模型到本地…")
            alert.addButton(withTitle: "关闭")
            if let fileURL = state.documentURL, alert.runModal() == .alertFirstButtonReturn {
                if let src = try? PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: state.currentPassword) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = obj.fileName
                    if panel.runModal() == .OK, let dest = panel.url {
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.copyItem(at: src, to: dest)
                    }
                }
            }
        case .button:
            if let msg = RichMediaPlayerController.shared.performButtonAction(obj, state: state) {
                state.showToast(msg)
            }
        default: break
        }
    }

    func startInlinePlayer(for obj: RichMediaObject, state: AppState) {
        guard let fileURL = state.documentURL else { return }
        stopInlinePlayer()
        RichMediaPlayerController.shared.play(
            obj: obj,
            in: fileURL,
            password: state.currentPassword,
            ownerDocumentID: state.id
        )
        showPlayerOverlay(for: obj)
    }

    private func showPlayerOverlay(for obj: RichMediaObject) {
        if let prevID = inlinePlayerObjectID, prevID != obj.id {
            RichMediaPlayerController.shared.stopIfPlaying(objectID: prevID, ownerDocumentID: state?.id)
        }
        detachInlinePlayerContainer()

        guard let player = RichMediaPlayerController.shared.player,
              RichMediaPlayerController.shared.activeObjectID == obj.id else {
            if let err = RichMediaPlayerController.shared.playbackError {
                state?.errorMessage = err
            }
            return
        }
        guard let host = pdfView, let page = host.document?.page(at: obj.pageIndex) else { return }
        if !host.visiblePages.contains(page) {
            host.go(to: page)
        }
        let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: obj.rect, page: page)
        let viewR = host.convert(pdfR, from: page)
        let localR = convertRectFromPDFView(viewR)
        let targetR = inlineFrame(forOverlayRect: localR, isAudio: obj.kind == .sound)

        let container = NSView(frame: targetR)
        container.wantsLayer = true
        container.layer?.cornerRadius = 8
        container.layer?.masksToBounds = true
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        container.layer?.borderWidth = 1

        let hosting = NSHostingView(rootView: RichMediaPlayerView(
            player: player,
            isAudioOnly: obj.kind == .sound,
            posterImage: nil
        ))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        // 右上角真实可点击关闭按钮（直接叠放在 AVPlayerView 上层并约束到右上角）
        let closeBtn = NSButton()
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.bezelStyle = .circular
        closeBtn.title = ""
        closeBtn.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭播放器")
        closeBtn.contentTintColor = .white
        closeBtn.isBordered = false
        closeBtn.target = self
        closeBtn.action = #selector(onCloseInlinePlayer)
        closeBtn.wantsLayer = true
        closeBtn.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        closeBtn.layer?.cornerRadius = 12
        container.addSubview(closeBtn)
        NSLayoutConstraint.activate([
            closeBtn.widthAnchor.constraint(equalToConstant: 24),
            closeBtn.heightAnchor.constraint(equalToConstant: 24),
            closeBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            closeBtn.topAnchor.constraint(equalTo: container.topAnchor, constant: 6)
        ])

        addSubview(container)
        inlinePlayerContainer = container
        inlinePlayerObjectID = obj.id
        inlinePlayerObject = obj
        needsDisplay = true
    }

    private func inlineFrame(forOverlayRect overlayR: CGRect, isAudio: Bool) -> CGRect {
        var r = overlayR
        if isAudio {
            r.size.width = max(220, r.width)
            r.size.height = max(64, min(100, r.height))
        } else {
            // 若视频框太小，适当放大浮层以便看清（居中在原对象位置，不超出可视区域）
            let minW: CGFloat = 260, minH: CGFloat = 170
            if r.width < minW {
                let dw = minW - r.width
                r.origin.x -= dw / 2
                r.size.width = minW
            }
            if r.height < minH {
                let dh = minH - r.height
                r.origin.y -= dh / 2
                r.size.height = minH
            }
        }
        let maxW = max(120, bounds.width - 16)
        let maxH = max(64, bounds.height - 16)
        r.size.width = min(r.size.width, maxW)
        r.size.height = min(r.size.height, maxH)
        r.origin.x = max(8, min(bounds.width - r.width - 8, r.origin.x))
        r.origin.y = max(8, min(bounds.height - r.height - 8, r.origin.y))
        return r
    }

    @objc private func onCloseInlinePlayer() {
        stopInlinePlayer()
    }

    private func detachInlinePlayerContainer() {
        inlinePlayerContainer?.removeFromSuperview()
        inlinePlayerContainer = nil
        inlinePlayerObjectID = nil
        inlinePlayerObject = nil
        needsDisplay = true
    }

    func stopInlinePlayer() {
        let playingID = inlinePlayerObjectID
        let ownerID = state?.id
        if inlinePlayerContainer != nil || playingID != nil {
            detachInlinePlayerContainer()
        }
        if let playingID {
            RichMediaPlayerController.shared.stopIfPlaying(objectID: playingID, ownerDocumentID: ownerID)
        }
    }

    func refresh() {
        guard let pdfView,
              let state,
              !state.isRichMediaMode,
              state.document != nil,
              !state.needsPassword,
              !state.isTextEditMode,
              !state.isSelectionMode else {
            if !badgeFrames.isEmpty || !visibleObjects.isEmpty {
                badgeFrames = []
                visibleObjects = []
                cachedFramesByObjID.removeAll()
                needsDisplay = true
            }
            if inlinePlayerObjectID != nil || inlinePlayerContainer != nil {
                stopInlinePlayer()
            }
            return
        }
        guard let fileURL = state.documentURL else { return }

        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let modDate = attrs?[.modificationDate] as? Date
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let cacheKey = FileCacheKey(
            path: fileURL.path,
            modDate: modDate,
            fileSize: fileSize,
            undoCount: state.undoStack.count,
            redoCount: state.redoStack.count
        )

        if loadedCacheKey != cacheKey {
            loadedCacheKey = cacheKey
            loadGeneration += 1
            let gen = loadGeneration
            let pw = state.currentPassword
            loadTask?.cancel()
            loadTask = Task.detached(priority: .utility) { [weak self] in
                let list = (try? PDFRichMediaService.listObjects(in: fileURL, password: pw)) ?? []
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == gen else { return }
                    self.allDocumentObjects = list
                    self.recomputeVisibleGeometry()
                }
            }
        }

        recomputeVisibleGeometry()
        _ = pdfView
    }

    private func recomputeVisibleGeometry() {
        guard let pdfView,
              let state,
              !state.isRichMediaMode,
              let doc = pdfView.document,
              !state.needsPassword,
              !state.isTextEditMode,
              !state.isSelectionMode else {
            return
        }

        let visiblePages = pdfView.visiblePages
        let visiblePageIndices: Set<Int>
        if visiblePages.isEmpty {
            visiblePageIndices = [state.currentPageIndex]
        } else {
            visiblePageIndices = Set(visiblePages.map { doc.index(for: $0) }.filter { $0 != NSNotFound })
        }

        visibleObjects = allDocumentObjects.filter { visiblePageIndices.contains($0.pageIndex) }

        // 同步原位播放器位置（随滚动/缩放跟随，若所在页滚出可视区则平滑关闭）
        if let container = inlinePlayerContainer, let activeObj = inlinePlayerObject {
            if let page = doc.page(at: activeObj.pageIndex),
               visiblePageIndices.contains(activeObj.pageIndex),
               RichMediaPlayerController.shared.activeObjectID == activeObj.id {
                let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: activeObj.rect, page: page)
                let vR = pdfView.convert(pdfR, from: page)
                let localR = convertRectFromPDFView(vR)
                if localR.intersects(bounds) {
                    let targetR = inlineFrame(forOverlayRect: localR, isAudio: activeObj.kind == .sound)
                    if container.frame != targetR {
                        container.frame = targetR
                    }
                } else {
                    stopInlinePlayer()
                }
            } else {
                stopInlinePlayer()
            }
        }

        var frames: [(RichMediaObject, CGRect)] = []
        var newCached: [String: CGRect] = [:]
        for obj in visibleObjects {
            guard let page = doc.page(at: obj.pageIndex) else { continue }
            let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: obj.rect, page: page)
            let vR = pdfView.convert(pdfR, from: page)
            let localR = convertRectFromPDFView(vR)
            guard localR.intersects(bounds) else { continue }
            newCached[obj.id] = localR
            let badgeW: CGFloat = obj.kind == .button ? 0 : 30
            let badgeH: CGFloat = 22
            if badgeW > 0 {
                let badgeFrame = CGRect(x: localR.maxX - badgeW - 4, y: localR.minY + 4, width: badgeW, height: badgeH)
                frames.append((obj, badgeFrame))
            } else {
                frames.append((obj, .zero))
            }
        }

        let changed = frames.count != badgeFrames.count
            || zip(frames, badgeFrames).contains { $0.0.id != $1.0.id || $0.1 != $1.1 }
            || newCached != cachedFramesByObjID

        cachedFramesByObjID = newCached
        badgeFrames = frames
        if changed {
            needsDisplay = true
        }
    }

    private func convertRectFromPDFView(_ pdfViewRect: CGRect) -> CGRect {
        guard let pdfView else { return .zero }
        let corners = [
            NSPoint(x: pdfViewRect.minX, y: pdfViewRect.minY),
            NSPoint(x: pdfViewRect.maxX, y: pdfViewRect.minY),
            NSPoint(x: pdfViewRect.minX, y: pdfViewRect.maxY),
            NSPoint(x: pdfViewRect.maxX, y: pdfViewRect.maxY)
        ].map { pdfView.convert($0, to: self) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (obj, frame) in badgeFrames where frame.width > 0 && frame.height > 0 {
            let hovered = hoveredObjectID == obj.id || inlinePlayerObjectID == obj.id
            let bgColor = hovered ? NSColor.systemBlue : NSColor.black.withAlphaComponent(0.72)
            let path = NSBezierPath(roundedRect: frame, xRadius: 11, yRadius: 11)
            bgColor.setFill()
            path.fill()

            NSColor.white.setFill()
            if obj.kind == .sound {
                let cx = frame.midX - 5, cy = frame.midY
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: cx - 3, y: cy - 2.5))
                tri.line(to: NSPoint(x: cx + 0.5, y: cy - 2.5))
                tri.line(to: NSPoint(x: cx + 4, y: cy - 5.5))
                tri.line(to: NSPoint(x: cx + 4, y: cy + 5.5))
                tri.line(to: NSPoint(x: cx + 0.5, y: cy + 2.5))
                tri.line(to: NSPoint(x: cx - 3, y: cy + 2.5))
                tri.close()
                tri.fill()
            } else {
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: frame.midX - 3, y: frame.midY - 4.5))
                tri.line(to: NSPoint(x: frame.midX - 3, y: frame.midY + 4.5))
                tri.line(to: NSPoint(x: frame.midX + 4, y: frame.midY))
                tri.close()
                tri.fill()
            }
        }
    }
}
