// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import AppKit
import SwiftUI
import PDFKit
import PDFCoreKit
import AVFoundation

/// 阅读态富媒体交互层：
/// - 去掉右上角独立小播放角标，改为**点击视频/音频中间蓝色播放按钮或卡片区域即可原位播放**；
/// - 仅在富媒体对象 rect 范围内拦截鼠标事件，页面其余区域的文字选择、复制和批注 100% 不受影响；
/// - 若旧版 PDF 中的视频缺少 /AP 封面帧（posterJPEGData == nil），后台自动提取真实视频画面覆盖显示（不改动原 PDF）；
/// - 播放暂停或结束时严格保持当前视频帧显示，绝不因定时刷新或短暂重排跳回封面。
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
    private var objectFrames: [(obj: RichMediaObject, frame: CGRect)] = []
    private var cachedFramesByObjID: [String: CGRect] = [:]
    private var fallbackPosters: [String: NSImage] = [:]
    /// 已解码的 PDF /AP 封面缓存（按对象 ID），叠加层用它完整覆盖页面外观流，兼容旧版 PDF 中烘焙的播放按钮
    private var embeddedPosterCache: [String: NSImage] = [:]
    private var posterExtractionStarted = Set<String>()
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
            options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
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
            if inlinePlayerObjectID != cmd.target.id || inlinePlayerContainer == nil {
                showPlayerOverlay(for: cmd.target)
            }
        case .stopMedia:
            if inlinePlayerObjectID == cmd.target.id {
                stopInlinePlayer()
            }
        default:
            break
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }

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

        for entry in objectFrames {
            if entry.frame.width > 0 && entry.frame.height > 0 && entry.frame.contains(local) {
                return self
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hover = objectFrames.first(where: { $0.frame.contains(p) })?.obj.id
        if hover != hoveredObjectID {
            hoveredObjectID = hover
            if hover != nil {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredObjectID != nil {
            hoveredObjectID = nil
            NSCursor.arrow.set()
            needsDisplay = true
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if objectFrames.contains(where: { $0.frame.contains(p) }) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let state = state else { return }
        for entry in objectFrames {
            if entry.frame.contains(p) {
                triggerObject(obj: entry.obj, state: state)
                return
            }
        }
    }

    private func triggerObject(obj: RichMediaObject, state: AppState) {
        switch obj.kind {
        case .video, .sound:
            if inlinePlayerObjectID == obj.id && inlinePlayerContainer != nil {
                RichMediaPlayerController.shared.togglePlayPause()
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

        let title = obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title
        let hosting = NSHostingView(rootView: RichMediaInlinePlayerView(
            player: player,
            title: title,
            isAudioOnly: obj.kind == .sound,
            isFullscreenMode: false,
            controller: RichMediaPlayerController.shared,
            onClose: { [weak self] in self?.stopInlinePlayer() }
        ))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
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
            r.size.width = max(320, r.width)
            r.size.height = max(108, min(132, r.height))
        } else {
            // 确保底部完整控制栏（进度条/播放暂停/快进快退/倍速/音量/全屏）不被裁切
            let minW: CGFloat = 380, minH: CGFloat = 230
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
        let maxW = max(160, bounds.width - 16)
        let maxH = max(100, bounds.height - 16)
        r.size.width = min(r.size.width, maxW)
        r.size.height = min(r.size.height, maxH)
        r.origin.x = max(8, min(bounds.width - r.width - 8, r.origin.x))
        r.origin.y = max(8, min(bounds.height - r.height - 8, r.origin.y))
        return r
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
            if !objectFrames.isEmpty || !visibleObjects.isEmpty {
                objectFrames = []
                visibleObjects = []
                cachedFramesByObjID.removeAll()
                needsDisplay = true
            }
            if (inlinePlayerObjectID != nil || inlinePlayerContainer != nil) && !RichMediaPlayerController.shared.isFullscreen {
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
            fallbackPosters.removeAll()
            embeddedPosterCache.removeAll()
            posterExtractionStarted.removeAll()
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
                    self.scheduleMissingVideoPosters(fileURL: fileURL, password: pw, generation: gen)
                    self.recomputeVisibleGeometry()
                }
            }
        }

        recomputeVisibleGeometry()
        _ = pdfView
    }

    private func scheduleMissingVideoPosters(fileURL: URL, password: String?, generation: Int) {
        for obj in allDocumentObjects where obj.kind == .video && obj.posterJPEGData == nil {
            guard posterExtractionStarted.insert(obj.id).inserted else { continue }
            Task.detached(priority: .background) { [weak self] in
                guard let mediaURL = try? PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: password) else { return }
                let info = PDFRichMediaService.videoPosterAndSuggestedSize(url: mediaURL)
                guard let jpeg = info.jpeg, let img = NSImage(data: jpeg) else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.fallbackPosters[obj.id] = img
                    self.needsDisplay = true
                }
            }
        }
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

        // 同步原位播放器位置（宽容边缘检测，避免暂停时因短暂重排/微小滚动误销毁回到封面！）
        if let container = inlinePlayerContainer, let activeObj = inlinePlayerObject {
            if RichMediaPlayerController.shared.isFullscreen {
                container.isHidden = true
            } else if let page = doc.page(at: activeObj.pageIndex),
                      RichMediaPlayerController.shared.activeObjectID == activeObj.id {
                container.isHidden = false
                let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: activeObj.rect, page: page)
                let vR = pdfView.convert(pdfR, from: page)
                let localR = convertRectFromPDFView(vR)
                let expandedBounds = bounds.insetBy(dx: -80, dy: -160)
                if localR.intersects(expandedBounds) {
                    let targetR = inlineFrame(forOverlayRect: localR, isAudio: activeObj.kind == .sound)
                    if container.frame != targetR {
                        container.frame = targetR
                    }
                } else {
                    stopInlinePlayer()
                }
            } else if RichMediaPlayerController.shared.activeObjectID != activeObj.id {
                detachInlinePlayerContainer()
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
            frames.append((obj, localR))
        }

        let changed = frames.count != objectFrames.count
            || zip(frames, objectFrames).contains { $0.0.id != $1.0.id || $0.1 != $1.1 }
            || newCached != cachedFramesByObjID

        cachedFramesByObjID = newCached
        objectFrames = frames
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
        for (obj, frame) in objectFrames where frame.width > 8 && frame.height > 8 {
            // 若该对象当前正由原位播放器显示，跳过封面绘制
            if inlinePlayerObjectID == obj.id && inlinePlayerContainer != nil && !RichMediaPlayerController.shared.isFullscreen {
                continue
            }
            let hovered = hoveredObjectID == obj.id

            if obj.kind == .video {
                // v1.5.2：叠加层始终用「封面 + 顶部标题栏」完整覆盖页面 /AP 外观流（旧版 PDF 里烘焙的播放按钮被盖住），
                // 居中播放按钮只在鼠标悬停时绘制，始终只有一个播放按钮。
                let cover = frame.insetBy(dx: -0.75, dy: -0.75)
                let radius = min(10, min(cover.width, cover.height) * 0.06)
                let clipPath = NSBezierPath(roundedRect: cover, xRadius: radius, yRadius: radius)
                NSGraphicsContext.saveGraphicsState()
                clipPath.addClip()
                if let posterImg = posterImage(for: obj) {
                    NSColor.black.setFill()
                    cover.fill()
                    drawAspectFillImage(posterImg, in: cover)
                } else {
                    NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.24, alpha: 1),
                               ending: NSColor(calibratedRed: 0.18, green: 0.24, blue: 0.38, alpha: 1))?
                        .draw(in: cover, angle: -45)
                }
                if hovered {
                    NSColor.black.withAlphaComponent(0.12).setFill()
                    cover.fill()
                }
                // 顶部标题栏（isFlipped == true，顶部位于 minY）
                let barH = min(34, max(20, cover.height * 0.14))
                let barRect = CGRect(x: cover.minX, y: cover.minY, width: cover.width, height: barH)
                NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.92).setFill()
                barRect.fill()
                let title = obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: min(12.5, max(8.5, barH * 0.45))),
                    .foregroundColor: NSColor.white,
                    .paragraphStyle: paragraph
                ]
                let str = NSAttributedString(string: title, attributes: attrs)
                str.draw(in: barRect.insetBy(dx: 10, dy: max(2, (barH - str.size().height) / 2)))
                if hovered {
                    drawCenterPlayButton(in: cover, topBarHeight: barH, hovered: true)
                }
                NSGraphicsContext.restoreGraphicsState()
                if hovered {
                    NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
                    clipPath.lineWidth = 2
                    clipPath.stroke()
                }
            } else if hovered && (obj.kind == .sound || obj.kind == .threeD) {
                let radius = min(10, min(frame.width, frame.height) * 0.08)
                let path = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
                NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
                path.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 1.8
                path.stroke()
            }
        }
    }

    /// 视频封面：优先用 PDF 内嵌 /AP 封面（解码一次后缓存），其次用后台提取的真实视频帧。
    private func posterImage(for obj: RichMediaObject) -> NSImage? {
        if let data = obj.posterJPEGData {
            if let cached = embeddedPosterCache[obj.id] { return cached }
            if let img = NSImage(data: data) {
                embeddedPosterCache[obj.id] = img
                return img
            }
        }
        return fallbackPosters[obj.id]
    }

    private func drawCenterPlayButton(in frame: CGRect, topBarHeight: CGFloat, hovered: Bool) {
        let contentH = max(20, frame.height - topBarHeight)
        let d = min(56, max(30, min(frame.width, contentH) * 0.30)) * (hovered ? 1.07 : 1.0)
        let cx = frame.midX
        let cy = frame.minY + topBarHeight + contentH / 2
        let circleRect = CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d)
        let circle = NSBezierPath(ovalIn: circleRect)
        NSColor.systemBlue.withAlphaComponent(hovered ? 0.98 : 0.92).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        circle.lineWidth = hovered ? 1.5 : 0.8
        circle.stroke()

        let tri = NSBezierPath()
        let r = d / 2
        let tx = cx + r * 0.06
        tri.move(to: NSPoint(x: tx - r * 0.30, y: cy - r * 0.38))
        tri.line(to: NSPoint(x: tx - r * 0.30, y: cy + r * 0.38))
        tri.line(to: NSPoint(x: tx + r * 0.44, y: cy))
        tri.close()
        NSColor.white.setFill()
        tri.fill()
    }

    private func drawAspectFillImage(_ image: NSImage, in rect: CGRect) {
        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let scale = max(rect.width / imgSize.width, rect.height / imgSize.height)
        let drawW = imgSize.width * scale
        let drawH = imgSize.height * scale
        let drawRect = CGRect(
            x: rect.midX - drawW / 2,
            y: rect.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
    }
}
