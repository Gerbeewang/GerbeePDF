// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import AVKit
import AVFoundation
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

// MARK: - 全局共享的富媒体播放器（原位浮层 + 动作控制）

@MainActor
final class RichMediaPlayerController: ObservableObject {
    static let shared = RichMediaPlayerController()

    @Published var activeObjectID: String?
    @Published var activeObject: RichMediaObject?
    @Published var isPlaying = false
    @Published var playbackError: String?
    @Published var player: AVPlayer?

    private var playerItemStatusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?

    private init() {}

    /// 在当前文档中播放指定富媒体（视频或音频）。
    func play(obj: RichMediaObject, in fileURL: URL, password: String? = nil, replaceOverlay: Bool = true) {
        do {
            let mediaURL = try PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: password)
            stop(resetOverlay: false)
            let item = AVPlayerItem(url: mediaURL)
            let p = AVPlayer(playerItem: item)
            activeObject = obj
            activeObjectID = obj.id
            playbackError = nil
            player = p
            timeControlObservation?.invalidate()
            timeControlObservation = p.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                Task { @MainActor in self?.isPlaying = player.timeControlStatus == .playing }
            }
            playerItemStatusObservation?.invalidate()
            playerItemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    if item.status == .failed {
                        self?.playbackError = item.error?.localizedDescription ?? "媒体解码失败（可能是当前系统不支持的编码格式，如 DivX/HEVC 或特定容器）"
                    }
                }
            }
            // 循环或单次？默认单次播放结束后停在最后一帧
            p.play()
            if !replaceOverlay { return }
        } catch {
            playbackError = error.localizedDescription
            activeObject = obj
            activeObjectID = obj.id
            player = nil
        }
    }

    func pause() {
        player?.pause()
    }

    func resume() {
        if let p = player { p.play() } else if let obj = activeObject, let docURL = AppStateFocused.active?.documentURL {
            play(obj: obj, in: docURL, password: AppStateFocused.active?.currentPassword)
        }
    }

    func stop(resetOverlay: Bool = true) {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        if resetOverlay {
            activeObject = nil
            activeObjectID = nil
            playbackError = nil
        }
    }

    /// 执行按钮配置的 GerbeePDF 内部动作（阅读态与编辑态点击预览均调用）。
    func performButtonAction(_ obj: RichMediaObject, state: AppState) -> String? {
        switch obj.buttonAction {
        case .none:
            return "按钮「\(obj.title)」：仅作展示，未绑定动作"
        case .openURL:
            let raw = obj.targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let full = raw.contains("://") ? raw : "https://\(raw)"
            if let url = URL(string: full) {
                NSWorkspace.shared.open(url)
                return nil
            }
            return "链接格式无效：\(obj.targetURL)"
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
                if let cur = activeObject, candidates.contains(where: { $0.id == cur.id }) {
                    return cur
                }
                return candidates.first(where: { $0.pageIndex == obj.pageIndex }) ?? candidates.first
            }()
            guard let target else { return "未找到可控制的视频或声音对象" }
            switch obj.buttonAction {
            case .playMedia:
                play(obj: target, in: fileURL, password: state.currentPassword)
            case .pauseMedia:
                if activeObjectID == target.id { pause() } else { play(obj: target, in: fileURL, password: state.currentPassword); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.pause() } }
            case .stopMedia:
                stop()
            default: break
            }
            return nil
        case .openFile:
            guard let fileURL = state.documentURL else { return "未找到文档文件" }
            let list = (try? PDFRichMediaService.listObjects(in: fileURL, password: state.currentPassword)) ?? []
            if let tid = obj.targetMediaID, let target = list.first(where: { $0.id == tid }),
               let mediaFile = try? PDFRichMediaService.materializePlayableFile(for: target, in: fileURL, password: state.currentPassword) {
                NSWorkspace.shared.open(mediaFile)
                return nil
            }
            return "未找到按钮绑定的附件对象"
        }
    }
}

/// 弱引用当前聚焦的 AppState（供播放器暂停时重新找 URL 用）
@MainActor
enum AppStateFocused {
    static var active: AppState?
}

// MARK: - AVPlayerView 包装（视频原生控件 / 音频精美播放卡片）

struct RichMediaPlayerView: NSViewRepresentable {
    let player: AVPlayer
    let isAudioOnly: Bool
    let posterImage: NSImage?

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.cornerRadius = 8
        container.layer?.masksToBounds = true

        let pv = AVPlayerView()
        pv.player = player
        pv.controlsStyle = .floating
        pv.showsFrameSteppingButtons = !isAudioOnly
        pv.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(pv)
        NSLayoutConstraint.activate([
            pv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            pv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pv.topAnchor.constraint(equalTo: container.topAnchor),
            pv.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        if isAudioOnly {
            // 音频模式：展示海报图标与播放器控制栏
            let bg = NSView()
            bg.wantsLayer = true
            bg.layer?.backgroundColor = NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.28, alpha: 1).cgColor
            bg.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(bg, positioned: .below, relativeTo: pv)
            NSLayoutConstraint.activate([
                bg.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                bg.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                bg.topAnchor.constraint(equalTo: container.topAnchor),
                bg.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let pv = nsView.subviews.compactMap({ $0 as? AVPlayerView }).first {
            pv.player = player
        }
    }
}

// MARK: - 对象外观预览视图（与写入 PDF 的 /AP 外观保持一致的视觉风格）

struct RichMediaObjectCardView: View {
    let obj: RichMediaObject
    var isSelected: Bool = false
    var onPlayTapped: (() -> Void)? = nil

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
            } else {
                LinearGradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.24), Color(red: 0.18, green: 0.24, blue: 0.38)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            Color.black.opacity(0.18)
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.92)).frame(width: 42, height: 42)
                    Image(systemName: "play.fill").font(.system(size: 18)).foregroundStyle(.white).offset(x: 1)
                }
            }
            .offset(y: -4)
            VStack {
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "film").font(.system(size: 9))
                    Text(obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    if let onPlayTapped {
                        Button(action: onPlayTapped) {
                            Image(systemName: "play.circle.fill").font(.system(size: 14)).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.black.opacity(0.5))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
