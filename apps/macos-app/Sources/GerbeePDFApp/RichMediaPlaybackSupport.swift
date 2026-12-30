// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import AVFoundation
import CoreMedia
import PDFCoreKit
import PDFKit

// MARK: - 富媒体工具模式

public enum RichMediaToolMode: String, CaseIterable, Identifiable, Sendable {
    case video      // 添加视频
    case button     // 添加按钮
    case sound      // 添加声音
    case threeD     // 添加 3D
    case select     // 选择对象

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .threeD: return "添加 3D"
        case .button: return "添加按钮"
        case .sound: return "添加声音"
        case .video: return "添加视频"
        case .select: return "选择对象"
        }
    }

    public var systemImage: String {
        switch self {
        case .threeD: return "cube.transparent"
        case .button: return "capsule"
        case .sound: return "speaker.wave.2"
        case .video: return "film"
        case .select: return "cursorarrow"
        }
    }
}

/// 按钮触发媒体控制时发往当前文档阅读叠加层的载荷。
struct RichMediaButtonMediaCommand: Sendable {
    let action: RichMediaButtonAction
    let target: RichMediaObject
}

// MARK: - 全屏播放独立窗口（仅用户主动点击「全屏」或双击画面时打开）

@MainActor
private final class RichMediaFullscreenWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var owner: RichMediaPlayerController?

    init(owner: RichMediaPlayerController) {
        self.owner = owner
    }

    func present(title: String, player: AVPlayer, isAudioOnly: Bool, controller: RichMediaPlayerController) {
        if let existing = window {
            existing.title = title
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let win = NSWindow(
            contentRect: screenFrame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = title.isEmpty ? "富媒体全屏播放" : title
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.fullScreenPrimary]
        win.delegate = self

        let root = RichMediaInlinePlayerView(
            player: player,
            title: title,
            isAudioOnly: isAudioOnly,
            isFullscreenMode: true,
            controller: controller,
            onClose: { [weak self] in self?.close() }
        )
        win.contentView = NSHostingView(rootView: root)
        self.window = win
        win.makeKeyAndOrderFront(nil)
        win.toggleFullScreen(nil)
    }

    func close() {
        guard let win = window else { return }
        if win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
        }
        win.delegate = nil
        win.close()
        window = nil
        owner?.didExitFullscreenWindow()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        owner?.didExitFullscreenWindow()
    }
}

// MARK: - 全局共享的富媒体播放器（原位 AVPlayerLayer + 全屏共享同一实例，暂停绝不跳回封面）

@MainActor
final class RichMediaPlayerController: ObservableObject {
    static let shared = RichMediaPlayerController()

    static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    @Published var activeObjectID: String?
    @Published var activeObject: RichMediaObject?
    @Published var ownerDocumentID: UUID?
    @Published var isPlaying = false
    @Published var isEnded = false
    @Published var playbackError: String?
    @Published var player: AVPlayer?
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Float = 1.0
    @Published var volume: Float = 1.0
    @Published var isMuted: Bool = false
    @Published var isFullscreen: Bool = false

    var isScrubbing = false

    private var playerItemStatusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var timeObserverToken: Any?
    private weak var observedPlayerForTime: AVPlayer?
    private lazy var fullscreenController = RichMediaFullscreenWindowController(owner: self)

    private init() {}

    /// 严格校验外部链接安全性：仅允许 `http`、`https` 与 `mailto`（大小写不敏感）。
    nonisolated static func isSafeExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }

        let candidateString: String
        if trimmed.contains(":") {
            candidateString = trimmed
        } else {
            if trimmed.hasPrefix("/") || trimmed.contains(where: \.isWhitespace) {
                return nil
            }
            candidateString = "https://\(trimmed)"
        }

        guard let url = URL(string: candidateString),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }

        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return nil }
            return url
        case "mailto":
            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let recipient = comps.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !recipient.isEmpty else { return nil }
            return url
        default:
            return nil
        }
    }

    /// 播放本地临时或草稿媒体文件，先清理旧播放器与全部监听，防止 AVPlayer 泄漏。
    func playLocal(url: URL, for obj: RichMediaObject, ownerDocumentID: UUID? = nil) {
        stop(resetOverlay: false)
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.actionAtItemEnd = .pause // 播放完毕停留在最后一帧，不跳回封面
        p.volume = isMuted ? 0 : volume
        p.isMuted = isMuted

        activeObject = obj
        activeObjectID = obj.id
        self.ownerDocumentID = ownerDocumentID
        playbackError = nil
        isEnded = false
        currentTime = 0
        duration = 0
        playbackRate = 1.0
        player = p

        timeControlObservation = p.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                self?.isPlaying = player.timeControlStatus == .playing
            }
        }
        playerItemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .readyToPlay {
                    let secs = item.duration.seconds
                    if secs.isFinite && secs > 0 { self.duration = secs }
                } else if item.status == .failed {
                    self.playbackError = item.error?.localizedDescription ?? "媒体解码失败（可能是当前系统不支持的编码格式，如 DivX/HEVC 或特定容器）"
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                self.isEnded = true
                if self.duration > 0 { self.currentTime = self.duration }
            }
        }
        let interval = CMTime(seconds: 0.15, preferredTimescale: 600)
        observedPlayerForTime = p
        timeObserverToken = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
            Task { @MainActor in
                guard let self, !self.isScrubbing else { return }
                let s = t.seconds
                if s.isFinite && s >= 0 { self.currentTime = s }
                if self.duration <= 0, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
            }
        }
        p.playImmediately(atRate: playbackRate)
    }

    /// 在当前文档中播放指定富媒体（视频或音频）。
    func play(obj: RichMediaObject, in fileURL: URL, password: String? = nil, ownerDocumentID: UUID? = nil, replaceOverlay: Bool = true) {
        do {
            let mediaURL = try PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: password)
            playLocal(url: mediaURL, for: obj, ownerDocumentID: ownerDocumentID)
            if !replaceOverlay { return }
        } catch {
            stop(resetOverlay: false)
            playbackError = error.localizedDescription
            activeObject = obj
            activeObjectID = obj.id
            self.ownerDocumentID = ownerDocumentID
            player = nil
        }
    }

    func togglePlayPause() {
        guard let p = player else { return }
        if isPlaying {
            pause()
        } else {
            if isEnded || (duration > 0 && currentTime >= duration - 0.15) {
                isEnded = false
                p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor in
                        self?.currentTime = 0
                        self?.player?.playImmediately(atRate: self?.playbackRate ?? 1.0)
                    }
                }
            } else {
                p.playImmediately(atRate: playbackRate)
            }
        }
    }

    func pause() {
        // 严格只暂停，绝不清除 player / activeObject / 画面层（保证停留在当前帧）
        player?.pause()
        isPlaying = false
    }

    func resume(state: AppState? = nil) {
        if let p = player {
            if isEnded || (duration > 0 && currentTime >= duration - 0.15) {
                isEnded = false
                p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                currentTime = 0
            }
            p.playImmediately(atRate: playbackRate)
        } else if let obj = activeObject, let docURL = state?.documentURL {
            play(obj: obj, in: docURL, password: state?.currentPassword, ownerDocumentID: state?.id)
        }
    }

    func seek(to seconds: Double) {
        guard let p = player else { return }
        let clamped = duration > 0 ? min(max(0, seconds), duration) : max(0, seconds)
        currentTime = clamped
        isEnded = (duration > 0 && clamped >= duration - 0.05)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        p.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(by deltaSeconds: Double) {
        seek(to: currentTime + deltaSeconds)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player?.rate = rate
        }
    }

    func setVolume(_ newVolume: Float) {
        let v = min(max(0, newVolume), 1)
        volume = v
        if v > 0 && isMuted { isMuted = false }
        player?.volume = isMuted ? 0 : v
        player?.isMuted = isMuted
    }

    func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
        if !isMuted && volume <= 0.01 {
            volume = 0.8
            player?.volume = volume
        }
    }

    func toggleFullscreen() {
        if isFullscreen {
            fullscreenController.close()
        } else {
            guard let p = player, let obj = activeObject else { return }
            isFullscreen = true
            let title = obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title
            fullscreenController.present(title: title, player: p, isAudioOnly: obj.kind == .sound, controller: self)
        }
    }

    func didExitFullscreenWindow() {
        isFullscreen = false
    }

    func stop(resetOverlay: Bool = true) {
        if isFullscreen {
            isFullscreen = false
            fullscreenController.close()
        }
        if let token = timeObserverToken, let obsPlayer = observedPlayerForTime {
            obsPlayer.removeTimeObserver(token)
        }
        timeObserverToken = nil
        observedPlayerForTime = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        playerItemStatusObservation?.invalidate()
        playerItemStatusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        isEnded = false
        currentTime = 0
        duration = 0
        if resetOverlay {
            activeObject = nil
            activeObjectID = nil
            ownerDocumentID = nil
            playbackError = nil
        }
    }

    /// 仅停止属于指定文档/标签的播放，避免误杀其他窗口正在播放的媒体。
    func stop(forOwnerDocumentID ownerID: UUID) {
        guard ownerDocumentID == ownerID else { return }
        stop(resetOverlay: true)
    }

    /// 仅当当前正在播放指定对象（且归属匹配）时停止。
    func stopIfPlaying(objectID: String, ownerDocumentID: UUID? = nil) {
        guard activeObjectID == objectID else { return }
        if let ownerDocumentID, let currentOwner = self.ownerDocumentID, currentOwner != ownerDocumentID {
            return
        }
        stop(resetOverlay: true)
    }

    /// 执行按钮配置的 GerbeePDF 内部动作（阅读态与编辑态点击预览均调用）。
    func performButtonAction(_ obj: RichMediaObject, state: AppState) -> String? {
        switch obj.buttonAction {
        case .none:
            return "按钮「\(obj.title)」：仅作展示，未绑定动作"
        case .openURL:
            guard let url = Self.isSafeExternalURL(obj.targetURL) else {
                return "已阻止不安全或无效的链接（仅允许 http / https / mailto）：\(obj.targetURL)"
            }
            NSWorkspace.shared.open(url)
            return nil
        case .goToPage:
            guard let doc = state.document, doc.pageCount > 0 else { return "当前未打开文档" }
            let target = min(max(0, obj.targetPageIndex), doc.pageCount - 1)
            state.currentPageIndex = target
            state.notifications.post(name: .gerbeeJumpToPage, object: target)
            return nil
        case .playMedia, .pauseMedia, .stopMedia:
            guard let fileURL = state.documentURL else { return "未找到文档文件" }
            let list = (try? PDFRichMediaService.listObjects(in: fileURL, password: state.currentPassword)) ?? []
            let candidates = list.filter { $0.kind == .video || $0.kind == .sound }
            let target: RichMediaObject? = {
                if let tid = obj.targetMediaID, let found = candidates.first(where: { $0.id == tid }) {
                    return found
                }
                if let cur = activeObject, ownerDocumentID == state.id, candidates.contains(where: { $0.id == cur.id }) {
                    return cur
                }
                return candidates.first(where: { $0.pageIndex == obj.pageIndex }) ?? candidates.first
            }()
            guard let target else { return "未找到可控制的视频或声音对象" }
            switch obj.buttonAction {
            case .playMedia:
                if activeObjectID == target.id && ownerDocumentID == state.id && player != nil {
                    resume(state: state)
                } else {
                    play(obj: target, in: fileURL, password: state.currentPassword, ownerDocumentID: state.id)
                }
                state.notifications.post(
                    name: .gerbeeRichMediaButtonPlayRequest,
                    object: RichMediaButtonMediaCommand(action: .playMedia, target: target)
                )
            case .pauseMedia:
                if activeObjectID == target.id && ownerDocumentID == state.id {
                    pause()
                } else {
                    play(obj: target, in: fileURL, password: state.currentPassword, ownerDocumentID: state.id)
                    pause()
                    state.notifications.post(
                        name: .gerbeeRichMediaButtonPlayRequest,
                        object: RichMediaButtonMediaCommand(action: .pauseMedia, target: target)
                    )
                }
            case .stopMedia:
                stopIfPlaying(objectID: target.id, ownerDocumentID: state.id)
                state.notifications.post(
                    name: .gerbeeRichMediaButtonPlayRequest,
                    object: RichMediaButtonMediaCommand(action: .stopMedia, target: target)
                )
            default: break
            }
            return nil
        case .openFile:
            guard let fileURL = state.documentURL else { return "未找到文档文件" }
            let list = (try? PDFRichMediaService.listObjects(in: fileURL, password: state.currentPassword)) ?? []
            if let tid = obj.targetMediaID, let target = list.first(where: { $0.id == tid }),
               let mediaFile = try? PDFRichMediaService.materializePlayableFile(for: target, in: fileURL, password: state.currentPassword) {
                NSWorkspace.shared.activateFileViewerSelecting([mediaFile])
                return "已在访达中显示附件「\(mediaFile.lastPathComponent)」（出于安全考虑不会自动执行）"
            }
            return "未找到按钮绑定的附件对象"
        }
    }
}

// MARK: - 纯 AVPlayerLayer 画面容器（暂停时稳稳停留在当前帧，零闪烁、不抢自定义控制栏）

final class PlayerLayerNSView: NSView {
    private let playerLayer = AVPlayerLayer()
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            if playerLayer.player !== newValue {
                playerLayer.player = newValue
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else if event.clickCount == 1 {
            onSingleClick?()
        }
    }
}

struct AVPlayerLayerRepresentable: NSViewRepresentable {
    let player: AVPlayer
    var onSingleClick: () -> Void
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let v = PlayerLayerNSView()
        v.player = player
        v.onSingleClick = onSingleClick
        v.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {
        nsView.player = player
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }
}

// MARK: - 统一富媒体播放器视图（顶部标题栏 + 视频画面 + 下方进度条/播放暂停/快进快退/倍速/音量/全屏）

struct RichMediaInlinePlayerView: View {
    let player: AVPlayer
    let title: String
    let isAudioOnly: Bool
    var isFullscreenMode: Bool = false
    @ObservedObject var controller: RichMediaPlayerController
    var onClose: () -> Void

    @State private var scrubValue: Double = 0
    @State private var showVolumeSlider = false

    private var displayTime: Double {
        controller.isScrubbing ? scrubValue : controller.currentTime
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 430
            ZStack {
                Color.black

                if isAudioOnly {
                    VStack(spacing: 10) {
                        Image(systemName: "waveform")
                            .font(.system(size: isFullscreenMode ? 54 : 30, weight: .medium))
                            .foregroundStyle(Color(red: 0.65, green: 0.72, blue: 1.0))
                        Text(controller.isPlaying ? "正在播放音频" : "已暂停")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.10, green: 0.14, blue: 0.25))
                    .contentShape(Rectangle())
                    .onTapGesture { controller.togglePlayPause() }
                } else {
                    AVPlayerLayerRepresentable(
                        player: player,
                        onSingleClick: { controller.togglePlayPause() },
                        onDoubleClick: { controller.toggleFullscreen() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let err = controller.playbackError {
                    VStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                    .padding(12)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(spacing: 0) {
                    // 顶部标题栏
                    topTitleBar
                    Spacer(minLength: 0)
                    // 下方完整控制栏
                    bottomControlBar(compact: compact)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isFullscreenMode ? 0 : 8))
        .onChange(of: controller.currentTime) { _, newVal in
            if !controller.isScrubbing { scrubValue = newVal }
        }
    }

    private var topTitleBar: some View {
        HStack(spacing: 8) {
            Image(systemName: isAudioOnly ? "speaker.wave.2.fill" : "film")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(title.isEmpty ? (isAudioOnly ? "音频" : "视频") : title)
                .font(.system(size: isFullscreenMode ? 14 : 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Button(action: onClose) {
                Image(systemName: isFullscreenMode ? "xmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: isFullscreenMode ? 20 : 16))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .buttonStyle(.plain)
            .help(isFullscreenMode ? "退出全屏播放" : "关闭播放器")
        }
        .padding(.horizontal, isFullscreenMode ? 16 : 10)
        .padding(.vertical, isFullscreenMode ? 10 : 6)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.78), Color.black.opacity(0.28), Color.clear],
                startPoint: .top, endPoint: .bottom
            )
        )
    }

    private func bottomControlBar(compact: Bool) -> some View {
        VStack(spacing: 4) {
            // 第一行：视频进度条 + 时间戳
            HStack(spacing: 6) {
                Text(formatTime(displayTime))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                Slider(
                    value: Binding(
                        get: { displayTime },
                        set: { newVal in
                            scrubValue = newVal
                            controller.seek(to: newVal)
                        }
                    ),
                    in: 0...max(0.1, controller.duration),
                    onEditingChanged: { editing in
                        controller.isScrubbing = editing
                        if !editing {
                            controller.seek(to: scrubValue)
                        }
                    }
                )
                .controlSize(.mini)
                Text(formatTime(controller.duration))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.78))
            }

            // 第二行：播放/暂停、快退、快进、倍速、音量、全屏
            HStack(spacing: compact ? 6 : 10) {
                // 播放 / 暂停
                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : (controller.isEnded ? "arrow.counterclockwise" : "play.fill"))
                        .font(.system(size: compact ? 13 : 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help(controller.isPlaying ? "暂停" : "播放")

                // 快退 10s
                Button {
                    controller.step(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: compact ? 12.5 : 13.5))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .buttonStyle(.plain)
                .help("快退 10 秒")

                // 快进 10s
                Button {
                    controller.step(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: compact ? 12.5 : 13.5))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .buttonStyle(.plain)
                .help("快进 10 秒")

                // 倍速选择菜单
                Menu {
                    ForEach(RichMediaPlayerController.availableRates, id: \.self) { rate in
                        Button {
                            controller.setRate(rate)
                        } label: {
                            HStack {
                                Text(formatRate(rate))
                                if abs(controller.playbackRate - rate) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(formatRate(controller.playbackRate))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("播放倍速")

                Spacer(minLength: 2)

                // 音量控制（静音按钮 + 滑块）
                HStack(spacing: 4) {
                    Button {
                        controller.toggleMute()
                    } label: {
                        Image(systemName: volumeIcon)
                            .font(.system(size: compact ? 12 : 13))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .buttonStyle(.plain)
                    .help(controller.isMuted ? "取消静音" : "静音")

                    Slider(
                        value: Binding(
                            get: { controller.isMuted ? 0 : Double(controller.volume) },
                            set: { controller.setVolume(Float($0)) }
                        ),
                        in: 0...1
                    )
                    .controlSize(.mini)
                    .frame(width: compact ? 48 : 68)
                }

                // 全屏播放按钮
                Button {
                    controller.toggleFullscreen()
                } label: {
                    Image(systemName: isFullscreenMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: compact ? 12 : 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(isFullscreenMode ? "退出全屏" : "全屏播放")
            }
        }
        .padding(.horizontal, isFullscreenMode ? 18 : 10)
        .padding(.top, 8)
        .padding(.bottom, isFullscreenMode ? 12 : 7)
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.72), Color.black.opacity(0.88)],
                startPoint: .top, endPoint: .bottom
            )
        )
    }

    private var volumeIcon: String {
        if controller.isMuted || controller.volume <= 0.01 { return "speaker.slash.fill" }
        if controller.volume < 0.5 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    private func formatRate(_ r: Float) -> String {
        if abs(r - round(r)) < 0.01 { return "\(Int(round(r))).0×" }
        return String(format: "%g×", r)
    }

    private func formatTime(_ secs: Double) -> String {
        guard secs.isFinite && secs > 0 else { return "00:00" }
        let total = Int(secs.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - 对象外观预览视图（顶部标题栏 + 真实封面铺满 + 居中可点击蓝色播放按钮）

struct RichMediaObjectCardView: View {
    let obj: RichMediaObject
    var isSelected: Bool = false
    var fallbackPoster: NSImage? = nil
    var onPlayTapped: (() -> Void)? = nil

    @State private var isHoveringCard = false
    @State private var isHoveringPlay = false

    var body: some View {
        Group {
            switch obj.kind {
            case .video: videoCard
            case .sound: soundCard
            case .threeD: threeDCard
            case .button: buttonCard
            case .fileAttachment: attachmentCard
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: obj.kind == .button ? 8 : 10)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: isSelected ? 2.5 : 0)
        )
    }

    private var videoCard: some View {
        ZStack {
            if let data = obj.posterJPEGData, let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let fallbackPoster {
                Image(nsImage: fallbackPoster)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(
                    colors: [Color(red: 0.10, green: 0.14, blue: 0.24), Color(red: 0.18, green: 0.24, blue: 0.38)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }

            Color.black.opacity(0.14)

            // 顶部标题栏（左对齐标题，去掉右上角多余播放小按钮）
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "film").font(.system(size: 10))
                    Text(obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0.72), Color.black.opacity(0.35), Color.clear],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                Spacer(minLength: 0)
            }

            // 居中蓝色播放大按钮（仅鼠标悬停在卡片上时浮现，平时保持干净封面，避免多余播放按钮）
            if isHoveringCard {
                if let onPlayTapped {
                    Button(action: onPlayTapped) {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor.opacity(isHoveringPlay ? 1.0 : 0.92))
                                .frame(width: 48, height: 48)
                                .shadow(color: .black.opacity(0.35), radius: 6, x: 0, y: 2)
                            Image(systemName: "play.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.white)
                                .offset(x: 2)
                        }
                        .scaleEffect(isHoveringPlay ? 1.08 : 1.0)
                        .animation(.easeOut(duration: 0.14), value: isHoveringPlay)
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringPlay = $0 }
                    .offset(y: 6)
                    .help("点击播放视频")
                } else {
                    ZStack {
                        Circle().fill(Color.accentColor.opacity(0.92)).frame(width: 48, height: 48)
                        Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white).offset(x: 2)
                    }
                    .offset(y: 6)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onHover { isHoveringCard = $0 }
    }

    private var soundCard: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color(red: 0.35, green: 0.40, blue: 0.85).opacity(0.14)).frame(width: 38, height: 38)
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 18)).foregroundStyle(Color(red: 0.29, green: 0.35, blue: 0.78))
            }
            .padding(.leading, 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(obj.title.isEmpty ? (obj.fileName.isEmpty ? "音频" : obj.fileName) : obj.title)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(red: 0.2, green: 0.24, blue: 0.5)).lineLimit(1)
                Text("点击播放音频").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .background(Color(red: 0.95, green: 0.96, blue: 1.0), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(red: 0.55, green: 0.62, blue: 0.98), lineWidth: 1))
    }

    private var threeDCard: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 4)
            Image(systemName: "cube.transparent").font(.system(size: 34)).foregroundStyle(Color(red: 0.2, green: 0.62, blue: 0.38))
            Text(obj.title.isEmpty ? (obj.fileName.isEmpty ? "3D 模型" : obj.fileName) : obj.title)
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(red: 0.12, green: 0.38, blue: 0.22)).lineLimit(1)
            Text("U3D / PRC").font(.system(size: 9)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.95, green: 0.98, blue: 0.96), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(red: 0.2, green: 0.75, blue: 0.45), lineWidth: 1))
    }

    private var buttonCard: some View {
        let (r, g, b) = RichMediaAppearanceBuilder.hexToRGB(obj.fillColorHex)
        return ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Color(red: r, green: g, blue: b).opacity(0.9), Color(red: r, green: g, blue: b)],
                                     startPoint: .top, endPoint: .bottom))
            Text(obj.title.isEmpty ? "按钮" : obj.title)
                .font(.system(size: min(16, max(10, obj.rect.height * 0.38)), weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 6)
        }
        .shadow(color: Color.black.opacity(0.12), radius: 2, x: 0, y: 1)
    }

    private var attachmentCard: some View {
        VStack {
            Image(systemName: "paperclip").font(.title2)
            Text(obj.fileName).font(.caption2).lineLimit(1)
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

extension RichMediaAppearanceBuilder {
    static func hexToRGBPublic(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return (0.145, 0.388, 0.922) }
        return (CGFloat((v >> 16) & 0xFF) / 255.0, CGFloat((v >> 8) & 0xFF) / 255.0, CGFloat(v & 0xFF) / 255.0)
    }
}
