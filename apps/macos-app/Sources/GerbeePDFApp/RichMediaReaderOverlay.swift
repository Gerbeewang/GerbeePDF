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
/// 用户自建的富媒体按钮（/Widget）由 PDFView 原生显示 `/AP` 外观，本层仅在按钮右上角提供一个可点热区（或双击对象区域执行动作），
/// 且仅当按钮在 GerbeePDF 管理列表内时启用，避免影响原有表单按钮。
final class RichMediaReaderOverlayView: NSView {
    weak var pdfView: PDFView?
    weak var state: AppState?

    private var visibleObjects: [RichMediaObject] = []
    private var refreshTimer: Timer?
    private var badgeFrames: [(obj: RichMediaObject, frame: CGRect)] = []
    private var hoveredObjectID: String?
    private var inlinePlayerContainer: NSView?
    private var inlinePlayerObjectID: String?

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
        // 用鼠标移动跟踪悬浮高亮与播放条
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        refreshTimer?.invalidate()
        stopInlinePlayer()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 若正在显示原位播放器，让播放器区域接收事件
        if let container = inlinePlayerContainer, !container.isHidden, container.frame.contains(point) {
            return container.hitTest(convert(point, to: container))
        }
        guard !visibleObjects.isEmpty, let state = state, !state.isRichMediaMode, !state.isTextEditMode, !state.isSelectionMode else {
            return nil
        }
        let local = convert(point, from: superview)
        for entry in badgeFrames where entry.frame.insetBy(dx: -3, dy: -3).contains(local) {
            return self
        }
        // 对于按钮富媒体：若鼠标点击落在按钮本体区域（按钮由 PDFKit 绘制，但富媒体按钮点击需触发我们动作），
        // 为避免干扰表单编辑，富媒体按钮在按钮中心小区域允许点击执行动作。
        for entry in badgeFrames where entry.obj.kind == .button && entry.frame.insetBy(dx: -entry.frame.width * 0.6, dy: -entry.frame.height * 0.6).contains(local) {
            // 使用按钮外接的 btnFrame（计算准确按钮框）
            if let btnFrame = buttonFrameOnOverlay(for: entry.obj)?.insetBy(dx: -2, dy: -2), btnFrame.contains(local) {
                return self
            }
        }
        return nil
    }

    private var cachedFramesByObjID: [String: CGRect] = [:]

    private func buttonFrameOnOverlay(for obj: RichMediaObject) -> CGRect? {
        cachedFramesByObjID[obj.id]
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hover = badgeFrames.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(p) })?.obj.id
        if hover != hoveredObjectID {
            hoveredObjectID = hover
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let state = state else { return }
        for entry in badgeFrames {
            if entry.frame.insetBy(dx: -4, dy: -4).contains(p) {
                triggerObject(obj: entry.obj, state: state)
                return
            }
            if entry.obj.kind == .button, let bf = buttonFrameOnOverlay(for: entry.obj)?.insetBy(dx: -2, dy: -2), bf.contains(p) {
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
            guard let window = state.pdfView?.window else { return }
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
            _ = window
        case .button:
            if let msg = RichMediaPlayerController.shared.performButtonAction(obj, state: state) {
                state.showToast(msg)
            }
        default: break
        }
    }

    func startInlinePlayer(for obj: RichMediaObject, state: AppState) {
        guard let fileURL = state.documentURL else { return }
        RichMediaPlayerController.shared.play(obj: obj, in: fileURL, password: state.currentPassword)
        showPlayerOverlay(for: obj)
    }

    private func showPlayerOverlay(for obj: RichMediaObject) {
        stopInlinePlayer()
        guard let player = RichMediaPlayerController.shared.player else {
            if let err = RichMediaPlayerController.shared.playbackError {
                state?.errorMessage = err
            }
            return
        }
        guard let host = pdfView else { return }
        let dispRect = obj.rect
        // 转 PDF 未旋转坐标
        guard let page = state?.document?.page(at: obj.pageIndex) else { return }
        let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: dispRect, page: page)
        let viewR = host.convert(pdfR, from: page)
        let targetR = inlineFrame(forViewRect: viewR, isAudio: obj.kind == .sound)

        let container = NSView(frame: targetR)
        container.wantsLayer = true
        container.layer?.cornerRadius = 8
        container.layer?.masksToBounds = true
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        container.layer?.borderWidth = 1


        // 右上角关闭按钮
        let closeBtn = NSButton(frame: NSRect(x: targetR.width - 28, y: targetR.height - 28, width: 24, height: 24))
        closeBtn.bezelStyle = .circular
        closeBtn.title = ""
        closeBtn.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭")
        closeBtn.contentTintColor = .white
        closeBtn.isBordered = false
        closeBtn.target = self
        closeBtn.action = #selector(onCloseInlinePlayer)
        closeBtn.wantsLayer = true
        closeBtn.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        closeBtn.layer?.cornerRadius = 12

        // 使用 SwiftUI 容器包装播放视图与关闭按钮
        let swiftUIView = InlinePlayerHostView(player: player, isAudioOnly: obj.kind == .sound) { [weak self] in
            self?.stopInlinePlayer()
        }
        let hosting = NSHostingView(rootView: swiftUIView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        host.addSubview(container)
        inlinePlayerContainer = container
        inlinePlayerObjectID = obj.id
        needsDisplay = true
    }

    private func inlineFrame(forViewRect viewR: CGRect, isAudio: Bool) -> CGRect {
        guard let pdfView else { return viewR }
        var r = viewR
        if isAudio {
            r.size.height = max(64, min(100, r.height))
        } else {
            // 若视频框太小，适当放大浮层以便看清（居中在原对象位置，不超出页面可视区域）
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
        // 限制在 PDFView 可视范围内
        r.origin.x = max(8, min(pdfView.bounds.width - r.width - 8, r.origin.x))
        r.origin.y = max(8, min(pdfView.bounds.height - r.height - 8, r.origin.y))
        return r
    }

    @objc private func onCloseInlinePlayer() {
        stopInlinePlayer()
    }

    func stopInlinePlayer() {
        RichMediaPlayerController.shared.stop()
        inlinePlayerContainer?.removeFromSuperview()
        inlinePlayerContainer = nil
        inlinePlayerObjectID = nil
        needsDisplay = true
    }

    func refresh() {
        guard let pdfView, let state, state.isRichMediaMode == false, state.document != nil, !state.needsPassword, !state.isTextEditMode, !state.isSelectionMode else {
            if !badgeFrames.isEmpty { badgeFrames = []; visibleObjects = []; needsDisplay = false }
            stopInlinePlayer()
            return
        }
        guard let fileURL = state.documentURL else { return }
        let pageIndex = state.currentPageIndex
        // 若页码或文档 URL 变化，重新加载本页富媒体对象
        let cacheKey = "\(fileURL.path)#\(pageIndex)#\(state.undoStack.count)#\(state.redoStack.count)"
        if lastCacheKey != cacheKey {
            lastCacheKey = cacheKey
            let pw = state.currentPassword
            let list = (try? PDFRichMediaService.listObjects(in: fileURL, password: pw)) ?? []
            visibleObjects = list.filter { $0.pageIndex == pageIndex }
        }

        // 若 PDFView 当前正在原位播放，且切了页或缩放了，关闭旧播放器避免错位
        if inlinePlayerContainer != nil {
            if let active = RichMediaPlayerController.shared.activeObject, active.pageIndex != pageIndex {
                stopInlinePlayer()
            }
        }

        var frames: [(RichMediaObject, CGRect)] = []
        cachedFramesByObjID.removeAll()
        for obj in visibleObjects {
            guard let page = pdfView.document?.page(at: obj.pageIndex) else { continue }
            let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: obj.rect, page: page)
            let vR = pdfView.convert(pdfR, from: page)
            // PDFView 非 flipped 坐标系：vR 是左下原点；badgeFrames 用 self 坐标（isFlipped=true，左上原点）
            let localR = convertRectFromPDFView(vR)
            cachedFramesByObjID[obj.id] = localR
            let badgeW: CGFloat = obj.kind == .button ? 0 : 30
            let badgeH: CGFloat = 22
            let badgeFrame = CGRect(x: localR.maxX - badgeW - 4, y: localR.minY + 4, width: badgeW, height: badgeH)
            if badgeW > 0 {
                frames.append((obj, badgeFrame))
            } else {
                frames.append((obj, CGRect.zero))
            }
        }
        badgeFrames = frames
        needsDisplay = true
        _ = state
    }

    private var lastCacheKey = ""

    private func convertRectFromPDFView(_ pdfViewRect: CGRect) -> CGRect {
        guard let pdfView else { return .zero }
        // PDFView 非 flipped（左下原点），self 为 flipped（左上原点）：
        // 直接用 convert 转到 self 坐标系会自动处理 flipped 与原点位移。
        // 四个角转换后取包围盒最稳（防止 flipped 下 minY/maxY 取反）。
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

            // 纯矢量绘制白色图标（三角播放 / 喇叭波纹），不依赖模板图着色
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

private struct InlinePlayerHostView: View {
    let player: AVPlayer
    let isAudioOnly: Bool
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RichMediaPlayerView(player: player, isAudioOnly: isAudioOnly, posterImage: nil)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
            }
            .buttonStyle(.plain)
            .padding(6)
        }
    }
}
