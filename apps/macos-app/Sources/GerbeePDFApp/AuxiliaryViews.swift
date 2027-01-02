// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import PDFOCRKit
import AppKit

// MARK: - 共享品牌图标（直接使用透明底高清原图 gerbeepdf_icon_1024.png，不添加额外底色或重绘）

enum AppBrandIconLoader {
    private static let cachedImage: NSImage? = loadFromDisk()

    static func loadNSImage() -> NSImage? {
        cachedImage ?? NSApp?.applicationIconImage
    }

    private static func loadFromDisk() -> NSImage? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.resourceURL?
                .appendingPathComponent("assets")
                .appendingPathComponent("app-icon")
                .appendingPathComponent("gerbeepdf_icon_1024.png"),
            URL(fileURLWithPath: fm.currentDirectoryPath)
                .appendingPathComponent("assets")
                .appendingPathComponent("app-icon")
                .appendingPathComponent("gerbeepdf_icon_1024.png"),
            Bundle.main.resourceURL?.appendingPathComponent("AppIcon.icns"),
            URL(fileURLWithPath: fm.currentDirectoryPath)
                .appendingPathComponent("packaging")
                .appendingPathComponent("macos")
                .appendingPathComponent("AppIcon.icns"),
        ]
        for url in candidates.compactMap({ $0 }) {
            if fm.fileExists(atPath: url.path), let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return nil
    }
}

struct AppBrandIconView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let img = AppBrandIconLoader.loadNSImage() {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "doc.richtext.fill")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("GerbeePDF")
    }
}

// MARK: - 关于 GerbeePDF（含检查更新 + 请作者喝咖啡）

struct AboutView: View {
    @EnvironmentObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @State private var showDonate = false
    @State private var showChangelog = false

    var body: some View {
        VStack(spacing: 16) {
            AppBrandIconView(size: 76)
            Text("GerbeePDF").font(.largeTitle.bold())
            Text("版本 \(GerbeePDFInfo.version)（Build \(GerbeePDFInfo.build)）").foregroundStyle(.secondary)
            Text("本地离线 PDF 工作台 · 无云端、无账号、无上传").font(.callout).foregroundStyle(.secondary)

            Divider()

            // 检查更新区域
            updateSection

            Divider()

            HStack(spacing: 12) {
                Button {
                    showDonate = true
                } label: {
                    Label("请作者喝咖啡 ☕️", systemImage: "cup.and.saucer.fill")
                }
                .buttonStyle(.bordered)

                Button {
                    if let url = URL(string: "https://github.com/Gerbeewang/GerbeePDF") { NSWorkspace.shared.open(url) }
                } label: { Label("GitHub 仓库", systemImage: "link") }
                .buttonStyle(.bordered)

                Button {
                    showChangelog = true
                } label: { Label("更新日志", systemImage: "list.bullet.rectangle") }
                .buttonStyle(.bordered)
            }

            Text("授权：MITNC-1.1（Source-Available）。GPL/AGPL 风险组件不在主仓库，详见 THIRD_PARTY_NOTICES.md")
                .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center)

            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .sheet(isPresented: $showDonate) { DonateView() }
        .sheet(isPresented: $showChangelog) { ChangelogView() }
    }

    @ViewBuilder
    private var updateSection: some View {
        UpdateStatusSectionView()
    }
}

/// 顶栏绿色圆标更新提醒按钮：发现新版本且未跳过时常驻顶栏左上角，悬停弹出更新日志浮层，点击打开更新弹窗。
struct UpdateToolbarBadgeButton: View {
    @EnvironmentObject var updater: UpdateChecker
    @State private var showHoverPopover = false
    @State private var isHoveringButton = false
    @State private var isHoveringPopover = false
    @State private var dismissWorkItem: DispatchWorkItem?

    var body: some View {
        if updater.availableUpdate == nil {
            // 保持非空占位使 SwiftUI 从启动起稳定创建并持有 NSToolbar（避免空 body 导致不建 toolbar）
            Color.clear.frame(width: 0, height: 0)
        } else if let info = updater.availableUpdate {
            Button {
                showHoverPopover = false
                updater.presentUpdateSheet()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.20, green: 0.78, blue: 0.45))
                        .frame(width: 24, height: 24)
                    if let progress = updater.activeDownloadProgress {
                        Circle()
                            .trim(from: 0, to: max(0.05, min(1.0, progress)))
                            .stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 22, height: 22)
                    }
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.82))
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("发现新版本 v\(info.version) — 点击查看并下载更新")
            .onHover { hovering in
                isHoveringButton = hovering
                updatePopoverVisibility()
            }
            .popover(isPresented: $showHoverPopover, arrowEdge: .bottom) {
                UpdateChangelogHoverCard(info: info) {
                    showHoverPopover = false
                    updater.presentUpdateSheet()
                }
                .onHover { hovering in
                    isHoveringPopover = hovering
                    updatePopoverVisibility()
                }
            }
        }
    }

    private func updatePopoverVisibility() {
        dismissWorkItem?.cancel()
        if isHoveringButton || isHoveringPopover {
            if !showHoverPopover { showHoverPopover = true }
        } else {
            let item = DispatchWorkItem {
                if !isHoveringButton && !isHoveringPopover {
                    showHoverPopover = false
                }
            }
            dismissWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
        }
    }
}

/// 悬停在顶栏绿色更新圆标上弹出的精简更新日志卡片。
struct UpdateChangelogHoverCard: View {
    let info: UpdateChecker.UpdateInfo
    let onOpenModal: () -> Void

    var body: some View {
        let summary = UpdateChecker.parseChangelogSummary(info.notes)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("v\(info.version) 更新日志")
                        .font(.system(size: 15, weight: .semibold))
                    if info.source == .mirror {
                        Text("国内镜像站")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.16), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                if let dateText = UpdateChecker.formattedReleaseDate(info.publishedAt) {
                    Text(dateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(summary.heading)
                        .font(.system(size: 13, weight: .semibold))
                    ForEach(Array(summary.items.prefix(8).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 7) {
                            Text("•")
                                .foregroundStyle(.secondary)
                            Text(line)
                                .font(.callout)
                                .foregroundStyle(.primary.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 210)

            HStack {
                Text("当前版本 v\(GerbeePDFInfo.version)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("下载更新…", action: onOpenModal)
                    .buttonStyle(.link)
                    .font(.caption.weight(.medium))
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

/// 检查更新弹窗（现代简洁卡片式）：支持展示版本号与发布日期、展开更新日志、勾选「以后自动下载并安装更新」，
/// 以及「跳过此版本 / 稍后 / 下载更新」三态操作；下载后自动校验并覆盖更新重启。
struct UpdatePromptSheet: View {
    @EnvironmentObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @State private var showFullNotes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch updater.state {
            case .available(let info):
                availableCard(info)
            default:
                HStack(spacing: 10) {
                    AppBrandIconView(size: 28)
                    Text("软件更新").font(.title3.bold())
                    Spacer()
                    Button("关闭") { dismiss() }
                        .disabled(isInstalling)
                }
                UpdateStatusSectionView()
                Text("当前版本：v\(GerbeePDFInfo.version)（Build \(GerbeePDFInfo.build)）")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .frame(width: isAvailableState ? 460 : 520)
        .interactiveDismissDisabled(isInstalling)
    }

    private var isAvailableState: Bool {
        if case .available = updater.state { return true }
        return false
    }

    private var isInstalling: Bool {
        if case .installing = updater.state { return true }
        return false
    }

    @ViewBuilder
    private func availableCard(_ info: UpdateChecker.UpdateInfo) -> some View {
        let summary = UpdateChecker.parseChangelogSummary(info.notes)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                AppBrandIconView(size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("发现新版本 v\(info.version)")
                            .font(.system(size: 17, weight: .bold))
                        if info.source == .mirror {
                            Text("国内镜像站")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    HStack(spacing: 10) {
                        if let dateText = UpdateChecker.formattedReleaseDate(info.publishedAt) {
                            Label(dateText, systemImage: "calendar")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if let asset = UpdateChecker.preferredAsset(from: info), asset.size > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: asset.size, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer()
            }

            // 精简更新日志区（默认展示核心要点，可展开查看完整说明）
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(summary.heading)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(showFullNotes ? "收起详情" : "查看详情") {
                        withAnimation(.easeInOut(duration: 0.15)) { showFullNotes.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    Button("Release 页面") { updater.openManualURL(info.htmlURL) }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if showFullNotes {
                            Text(info.notes.isEmpty ? "（无更新说明）" : info.notes)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ForEach(Array(summary.items.prefix(4).enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("•").foregroundStyle(.secondary)
                                    Text(line)
                                        .font(.callout)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: showFullNotes ? 180 : 96)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

            Toggle("以后自动下载并安装更新", isOn: $updater.autoDownloadAndInstall)
                .toggleStyle(.checkbox)
                .font(.callout)

            HStack(spacing: 10) {
                Button("跳过此版本") {
                    updater.skipVersion(info.version)
                }
                .controlSize(.large)
                Spacer()
                Button("稍后") {
                    updater.deferUpdate()
                }
                .controlSize(.large)
                Button("下载更新") {
                    updater.download(info)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }
}

/// 检查更新状态展示（关于页与设置页「更新」标签页共用）：
/// 覆盖检查中 / 已是最新 / 发现新版本 / 下载中 / 下载完成 / 失败 全部状态。
struct UpdateStatusSectionView: View {
    @EnvironmentObject var updater: UpdateChecker
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch updater.state {
            case .idle:
                HStack {
                    Text("检查更新").font(.headline)
                    Spacer()
                    Button("检查更新") { updater.check() }.buttonStyle(.borderedProminent)
                }
            case .checking:
                HStack { ProgressView(); Text("正在检查更新…").foregroundStyle(.secondary) }
            case .upToDate(let current, let latest):
                HStack {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text("已是最新版本（当前 v\(current)，最新 v\(latest)）")
                    Spacer()
                    Button("重新检查") { updater.check() }
                }
            case .available(let info):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                        Text("发现新版本 v\(info.version)").font(.headline)
                        if info.source == .mirror {
                            Text("国内镜像站")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                        if let asset = UpdateChecker.preferredAsset(from: info), asset.size > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: asset.size, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("查看 Release 页面") { updater.openManualURL(info.htmlURL) }
                    }
                    ScrollView {
                        Text(info.notes.isEmpty ? "（无更新说明）" : info.notes)
                            .font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 160)
                    .padding(8).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    HStack {
                        Button("立即下载并自动更新") { updater.download(info) }.buttonStyle(.borderedProminent)
                        Button("跳过此版本") { updater.skipVersion(info.version) }
                        Button("稍后再说") { updater.showUpdateSheet = false }
                    }
                }
            case .downloading(let info, let progress, let note):
                VStack(alignment: .leading, spacing: 6) {
                    Text("正在下载 v\(info.version)…").font(.headline)
                    ProgressView(value: progress).progressViewStyle(.linear)
                    Text("\(Int(progress * 100))% · \(note)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        Spacer()
                        Button("取消下载") { updater.cancelDownload() }
                    }
                }
            case .installing(let info, let message):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在更新至 v\(info.version)").font(.headline)
                    }
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            case .downloaded(let info, let fileURL, let note):
                VStack(alignment: .leading, spacing: 8) {
                    Text("下载完成：v\(info.version)").font(.headline)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(note).font(.caption).foregroundStyle(.orange)
                    HStack {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                        Button("重新注册扩展 / 重启 Finder") {
                            _ = FinderExtensionManager.reregisterExtension(restartFinder: true)
                            updater.state = .upToDate(current: GerbeePDFInfo.version, latest: "\(info.version)（已下载）")
                        }
                    }
                }
            case .failed(let message, let manualURL):
                VStack(alignment: .leading, spacing: 6) {
                    Text("更新失败：\(message)").foregroundStyle(.red).font(.callout)
                    Text("可能是网络不可用或被阻断。可手动打开国内镜像站或 GitHub Releases 下载最新版本：")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("打开国内镜像站") { updater.openManualURL(GerbeePDFInfo.mirrorPageURL) }
                        Button("打开 GitHub") { updater.openManualURL(manualURL == GerbeePDFInfo.mirrorPageURL ? GerbeePDFInfo.releasesURL : manualURL) }
                        Button("重试") { updater.check() }
                    }
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 请作者喝咖啡（微信 / 支付宝收款码）

struct DonateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var wechatImage: NSImage?
    @State private var alipayImage: NSImage?

    var body: some View {
        VStack(spacing: 14) {
            Text("请作者喝杯咖啡").font(.title2.bold())
            Text("GerbeePDF 完全免费且本地离线运行。如果它对你有帮助，可以请作者喝杯咖啡。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            HStack(alignment: .top, spacing: 18) {
                QRCard(title: "微信支付", image: wechatImage, tint: .green)
                QRCard(title: "支付宝", image: alipayImage, tint: .blue)
            }

            Text("扫码后按提示输入任意金额即可。感谢支持！")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(24)
        .frame(width: 620)
        .onAppear { loadDonateQRs() }
    }

    /// 从应用资源 / 仓库 assets 目录读取打赏收款码。
    private func loadDonateQRs() {
        wechatImage = Self.loadImage(named: "donate-wechat", ext: "png")
        alipayImage = Self.loadImage(named: "donate-alipay", ext: "jpg")
    }

    private static func loadImage(named: String, ext: String) -> NSImage? {
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("assets").appendingPathComponent("donate-qr-placeholder").appendingPathComponent("\(named).\(ext)"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("assets").appendingPathComponent("donate-qr-placeholder").appendingPathComponent("\(named).\(ext)"),
        ]
        for c in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: c.path), let img = NSImage(contentsOf: c) {
                return img
            }
        }
        return nil
    }
}

struct QRCard: View {
    let title: String
    let image: NSImage?
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .frame(width: 230, height: 300)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 214, height: 284)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "qrcode").font(.system(size: 50)).foregroundStyle(.tertiary)
                        Text("二维码缺失").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(title).font(.callout.bold()).foregroundStyle(tint)
        }
    }
}

// MARK: - 更新日志

struct ChangelogView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("更新日志").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    changelogEntry(version: "v0.4.0", date: "2026-12-26", items: [
                        "双端功能基线全面齐平：Windows x64 版同步补齐页间横线拖入插页、拖出页面快捷提取、Ctrl/Shift 多选、5%–6400% 缩放与抓手拖动、以及交互式「编辑 PDF 文字」（Ctrl+Shift+E）",
                        "统一双端版本号至 v0.4.0（macOS Build 11）并同步发布 macOS + Windows 安装包与便携包",
                    ])
                    changelogEntry(version: "v0.3.6", date: "2026-12-26", items: [
                        "新增仿 Adobe Acrobat 页间横线与拖入 PDF / 图片插入：缩略图栏每两页之间常驻横线分隔，拖入外部文件到侧栏或「组织」网格任意位置（含底部空白区）高亮蓝线提示落点并插入页面，支持 ⌘Z 撤销与 ⌘S 保存",
                        "新增直接拖出页面到桌面 / 访达 / 任意应用快捷提取 PDF：支持单页或 ⌘/⇧ 多选后整批拖出提取，不改动原文档",
                        "新增最高 6400% 页面缩放与抓手平移：支持顶栏缩放按钮/百分比菜单、⌘+/⌘-/⌘0/⌘9、⌘/⌥+滚轮指针缩放与空格抓手拖动画布查看小字",
                        "新增交互式「编辑 PDF 文字」（⇧⌘E）：原地修改文本/换字体/调字号字色或添加新文本框，支持系统字体精确匹配与缺失字体近似匹配",
                        "优化页面多选与批量操作：在侧栏 ⌘/⇧ 多选保持阅读视图同步滚动，右键菜单与拖拽调序支持对全部已选页面批量执行",
                    ])
                    changelogEntry(version: "v0.3.5", date: "2026-12-26", items: [
                        "新增左侧缩略图栏与「组织」多列网格视图直接拖拽调整页面顺序，右键支持上/下移页与提取选中页",
                        "修复窗口点击绿灯或按 ⌃⌘F 无法进入原生全屏的问题，并优化台前调度下的默认窗口可见适配",
                        "重构「更多」文档工具面板为 4 列分类滚动视图，完整展示全部 25 项工具不再遮挡",
                        "新增仿 Adobe Acrobat 阅读区左下角高对比度尺寸浮层（鼠标移至左下角自动弹出 mm / 纸型方向 / pt / 英寸 / 页码缩放）",
                        "全新「会话暂存编辑 + 25 步 ⌘Z 撤销 / ⇧⌘Z 重做」模式：连续编辑不再在原目录散落多个中间文件，完成后按 ⌘S 保存或 ⇧⌘S 另存为，退出前未保存自动提醒",
                        "「拆分 PDF」改为弹出目录选择器（默认在所选目录下新建独立子文件夹），完成后自动打开目标文件夹",
                        "修复 Markdown 导入引用段落间距与 macOS 15 兼容；首次同步上线双平台自动发布通道（附带 Windows x64 Phase 0 骨架预览版）",
                    ])
                    changelogEntry(version: "v0.3.4", date: "2026-12-26", items: [
                        "修复水印透明度被双重叠加导致过淡的问题，与滑块数值保持一致",
                        "修复「修改页面尺寸」选择「保持当前尺寸」必报错，以及自定义横向尺寸被错误翻转的问题",
                        "修复「一页拆两半」上下横切页序颠倒（改为先上半页、后下半页）",
                        "修复混拖 Markdown/Word 合并时默认输出落入系统临时目录的问题",
                        "修复检查更新 HTTP 错误页误当安装包、取消下载误报失败，以及 CLI --transparent/--grayscale 吞参数等问题",
                    ])
                    changelogEntry(version: "v0.3.3", date: "2026-12-26", items: [
                        "修复通过「打开方式 / open -a / 访达多选」打开文件时每次多弹出一个窗口的问题（改为单窗口）",
                        "修复多文件打开时合并面板只收到最后一个文件；多选 PDF / 图片 / Word / HTML / Markdown 稳定预填合并列表",
                    ])
                    changelogEntry(version: "v0.3.2", date: "2026-12-26", items: [
                        "修复加密 PDF 以「保版面」策略导出 Word 时误报 LibreOffice 未能生成 DOCX 文件",
                        "新增加密 PDF Word 导出回归测试（可编辑与保版面全链路）",
                    ])
                    changelogEntry(version: "v0.3.1", date: "2026-12-25", items: [
                        "修复「导出 Word」完成后误把 RTF/DOCX 当 PDF 打开报错",
                        "修复栅格化压缩保留文本层在旋转页/非零原点页文字丢失，文字位置与原页对齐",
                        "加密 PDF 链路补齐：工作流/对比传密码、修复加密文件先解锁、各面板重开带密码产物不再重新锁死",
                        "导出图片在所选目录内逐文件防重名（单页导出、Finder 右键、提取内嵌图均不再覆盖）",
                        "OCR：每页只渲染一次、位图以 JPEG 嵌入大幅瘦身、无效语言码直接报错、纠偏后图像与文字层对齐",
                        "搜索补齐 ⌘G / ⇧⌘G 快捷键，切换匹配改为单页 O(1) 定位不再整本重搜",
                        "合并面板已打开时拖入文件会追加；混拖 Word/HTML/Markdown 自动转 PDF 后合并",
                    ])
                    changelogEntry(version: "v0.3.0", date: "2026-12-25", items: [
                        "「更多」文档工具面板恢复弹出，25 个子工具可正常切换打开",
                        "加密 PDF 全链路修复：冷启动弹出密码框、解锁后各工具不再报缺密码、⌘S 不再误覆盖加密文件",
                        "离线 OCR 修复：生成可搜索 PDF 真正执行识别并对齐不可见文本层；提取文本不再关闭弹窗丢结果，可复制/导出 TXT",
                        "本地签章 / 手写签名直接合成进页面内容流（透明通道保留）；高亮批注坐标修正；批注支持自由文本",
                        "修复逆序页码范围崩溃；拆分与导出图片防重名；旋转页 / EXIF 方向照片转 PDF 全部正确",
                        "书签 / 修复保留页面旋转；水印真正旋转且不可一键删除；页眉页脚写入内容流",
                        "缩略图切换文档后即时刷新；搜索自动跳转并可上下切换匹配；Finder 右键去重且多选全部处理",
                        "无损压缩不再有损重编码；栅格化压缩保留文本层且逐页流式处理防 OOM；透明背景 PNG 真正生效",
                        "导出 Word 保存类型随策略切换；修复已安装 LibreOffice 反报未安装的问题",
                        "设置页「更新」显示完整检查/下载状态；CLI 支持全命令 --password、--landscape 生效、headerfooter 居中居右",
                    ])
                    changelogEntry(version: "v0.2.1", date: "2026-12-25", items: [
                        "修复侧边栏旋转 90° 无可见效果：旋转/删页/提取后自动打开新文件",
                        "新增 ⌘S 保存 / ⇧⌘S 另存为",
                        "修复 Dock 点击不恢复窗口；修复系统打开方式不打开文件",
                    ])
                    changelogEntry(version: "v0.2.0", date: "2026-12-25", items: [
                        "新增工具箱：提取内嵌图片、裁剪、修改页面尺寸、N 合 1、小册子、海报分块、一页拆两半",
                        "修复损坏 PDF（重建交叉引用表）、拍平批注与表单",
                        "颜色与色域：灰度 / 反色 / 调色 / CMYK；编辑文档属性",
                        "文档对比（逐页像素 + 文本差异）",
                        "导入转 PDF：HTML / Word / RTF / 纯文本 / Markdown",
                        "批量工作流、打印（⌘P 与 N 合 1 拼版打印）",
                    ])
                    changelogEntry(version: "v0.1.0", date: "2026-12-25", items: [
                        "P0 首发：本地查看 / 搜索 / 缩略图虚拟滚动",
                        "页面组织：合并、拆分、删页、旋转、提取、重排",
                        "导出图片（PNG / JPG / 可调 DPI）",
                        "基础压缩调大小（多档 + 目标体积）",
                        "Finder 右键菜单：打开 / 快速合并 / 压缩 / 导出图片",
                        "检查更新（GitHub Releases）+ 打赏占位槽位",
                    ])
                    changelogEntry(version: "P1 能力（v0.1.0 起）", date: "已上线", items: [
                        "轻量批注（高亮 / 便签 / 自由文本）、水印 / 页眉页脚 / 书签",
                        "加密 / 解密、清理元数据、真涂黑脱敏",
                        "基础填表与本地签章、元素体积分析",
                    ])
                    changelogEntry(version: "P2 能力（v0.1.0 起）", date: "已上线", items: [
                        "离线 OCR（纠偏 / 去背景 / 识别）",
                        "导出 Word（保版面 / 可编辑双策略）",
                    ])
                }
            }
            HStack { Spacer(); Button("关闭") { dismiss() } }
        }
        .padding(24)
        .frame(width: 460, height: 420)
    }

    private func changelogEntry(version: String, date: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(version).font(.headline); Text(date).font(.caption).foregroundStyle(.secondary) }
            ForEach(items, id: \.self) { Text("• \($0)").font(.callout) }
        }
    }
}

// MARK: - 设置

/// 原生独立设置窗口控制器：带标准左上角关闭红叉与标题栏，可拖到主窗口旁实时观察外观/透明度变化。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func open(tab: String = "shortcuts") {
        AppEnvironment.shared.requestedSettingsTab = tab
        NotificationCenter.default.post(name: .gerbeeOpenSettings, object: tab)

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let root = SettingsView(onClose: { [weak self] in
            self?.close()
        })
        .environmentObject(AppEnvironment.shared)
        .environmentObject(UpdateChecker.shared)

        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = [.minSize]
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "设置"
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 580, height: 480)
        win.contentViewController = hc
        win.setContentSize(NSSize(width: 660, height: 560))
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = win
    }

    func close() {
        window?.close()
    }
}

struct SettingsView: View {
    @EnvironmentObject var env: AppEnvironment
    @EnvironmentObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    var onClose: (() -> Void)? = nil

    private enum Tab: Hashable { case general, appearance, shortcuts, ai, finder, update }
    @State private var selectedTab: Tab = .general

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                generalTab.tabItem { Label("通用", systemImage: "gearshape") }.tag(Tab.general)
                appearanceTab.tabItem { Label("外观", systemImage: "circle.lefthalf.filled") }.tag(Tab.appearance)
                shortcutsTab.tabItem { Label("快捷键", systemImage: "keyboard") }.tag(Tab.shortcuts)
                aiTab.tabItem { Label("AI 助手", systemImage: "sparkles") }.tag(Tab.ai)
                finderTab.tabItem { Label("访达扩展", systemImage: "contextualmenu.and.cursorarrow") }.tag(Tab.finder)
                updateTab.tabItem { Label("更新", systemImage: "arrow.triangle.2.circlepath") }.tag(Tab.update)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            Divider()
            HStack {
                Spacer()
                Button("完成") {
                    if let onClose { onClose() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 580, minHeight: 480)
        .onAppear {
            applyRequestedTabIfNeeded()
        }
        .onChange(of: env.requestedSettingsTab) { _, _ in
            applyRequestedTabIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gerbeeOpenSettings)) { note in
            if let tab = note.object as? String {
                if tab == "shortcuts" { selectedTab = .shortcuts }
                if tab == "appearance" { selectedTab = .appearance }
            }
        }
    }

    private func applyRequestedTabIfNeeded() {
        if env.requestedSettingsTab == "shortcuts" {
            selectedTab = .shortcuts
            env.requestedSettingsTab = nil
        } else if env.requestedSettingsTab == "appearance" {
            selectedTab = .appearance
            env.requestedSettingsTab = nil
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AppBrandIconView(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("GerbeePDF v\(GerbeePDFInfo.version)").font(.headline)
                    Text("本地离线处理：所有 PDF 操作均在设备本地完成，不上传文件、不需要账号。").font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack { Text("数据处理目录"); Spacer(); Text("仅当前文件所在目录与临时目录").font(.caption).foregroundStyle(.secondary) }
            Toggle("导出 Word 使用 LibreOffice（可选扩展，检测到后可用保版面）",
                   isOn: Binding(get: { WordExporter.findLibreOffice() != nil },
                                 set: { _ in })).disabled(true)
            Text("LibreOffice 路径可在命令行通过 defaults write 配置（非主仓库分发组件）。").font(.caption2).foregroundStyle(.tertiary)
            Spacer()
        }.padding(8)
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("外观模式").font(.headline)
            Picker("", selection: Binding(get: { env.appearance }, set: { env.appearance = $0 })) {
                ForEach(AppAppearance.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 380)
            Text("界面控件/侧边栏/工具栏使用系统语义色，随外观自动适配；文档内容色（水印、页眉页脚、签章等）不随外观变化。")
                .font(.caption).foregroundStyle(.secondary)
            if env.appearance == .liquidGlass {
                if AppAppearance.isLiquidGlassSupported() {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("玻璃不透明度")
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text("\(Int(round(env.liquidGlassOpacity * 100)))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button("恢复默认") {
                                env.resetLiquidGlassAppearance()
                            }
                            .controlSize(.mini)
                        }
                        HStack(spacing: 10) {
                            Text("通透")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $env.liquidGlassOpacity, in: 0.0...1.0)
                                .accessibilityLabel("玻璃不透明度")
                            Text("实底")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            Picker("玻璃颜色", selection: Binding(
                                get: { env.liquidGlassTintHex != nil },
                                set: { env.liquidGlassTintHex = $0 ? AppAppearance.defaultCustomLiquidGlassTintHex : nil }
                            )) {
                                Text("跟随系统").tag(false)
                                Text("自定义").tag(true)
                            }
                            .pickerStyle(.menu)
                            .fixedSize()
                            if env.liquidGlassTintHex != nil {
                                Text("自定义色")
                                LiquidGlassTintPicker(tintHex: $env.liquidGlassTintHex)
                                    .frame(width: 44, height: 24)
                            }
                        }
                        Label("0% 保留柔和底色以便阅读，100% 为实底。颜色会适量融入系统底色，自动保护文字对比度；只改变界面，不改变 PDF。可把本窗口移到一侧实时查看效果。", systemImage: "drop.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    let reduceOn = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                    Label(
                        reduceOn
                            ? "系统已开启「减少透明度」，液体玻璃已安全回退为标准外观（关闭该辅助功能后自动恢复玻璃效果）。"
                            : "当前 macOS 版本低于 26.0，不支持原生液体玻璃材质，已安全回退为标准系统外观，可正常使用全部功能。",
                        systemImage: "info.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            Divider()
            Text("PDF 页面显示").font(.headline)
            Picker("", selection: Binding(get: { env.pdfDisplayMode }, set: { env.pdfDisplayMode = $0 })) {
                ForEach(GerbeePDFDisplayMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.menu).labelsHidden().frame(width: 220)
            Text("页面滤镜仅作用于显示层（非破坏性），缩略图、导出图片、打印始终按原文档颜色输出。")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shortcutsTab: some View {
        ShortcutSettingsView()
    }

    private var aiTab: some View {
        AIExternalSettingsView()
    }

    private var finderTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: env.extensionEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(env.extensionEnabled ? .green : .orange)
                Text(env.extensionEnabled ? "访达扩展已启用" : "访达扩展未启用").font(.headline)
                Spacer()
                Button("刷新状态") { env.extensionEnabled = FinderExtensionManager.isExtensionEnabled() }
            }
            Text("在系统设置 → 通用 → 登录项与扩展 → 文件扩展 中勾选 GerbeePDF，即可在访达右键菜单看到 GerbeePDF 快捷菜单。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("打开系统设置引导") { FinderExtensionManager.openExtensionSettings() }
                Button("重新注册扩展") {
                    env.extensionNote = FinderExtensionManager.reregisterExtension(restartFinder: false)
                }
                Button("重启访达") { env.extensionNote = FinderExtensionManager.reregisterExtension(restartFinder: true) }
            }
            if let note = env.extensionNote {
                ScrollView { Text(note).font(.caption).monospaced() }.frame(maxHeight: 90)
            }
            Spacer()
        }.padding(8)
    }

    private var updateTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AppBrandIconView(size: 24)
                Text("当前版本 v\(GerbeePDFInfo.version)").font(.headline)
                Spacer()
                Button("检查更新") { updater.check() }.buttonStyle(.borderedProminent)
            }
            Text("更新来源：GitHub Releases（\(GerbeePDFInfo.githubOwner)/\(GerbeePDFInfo.githubRepo)），10 秒超时自动切换国内镜像站。")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("启动时自动检查新版本并弹窗提醒", isOn: $updater.autoCheckOnLaunch)
                .toggleStyle(.checkbox)
            Toggle("以后自动下载并安装更新", isOn: $updater.autoDownloadAndInstall)
                .toggleStyle(.checkbox)
            UpdateStatusSectionView()
            Spacer()
        }.padding(8)
    }
}

/// SwiftUI ColorPicker 重新打开共享面板时可能恢复 Alpha；原生色井在激活和鼠标跟踪结束后维护自己的约束。
struct LiquidGlassTintPicker: NSViewRepresentable {
    @Binding var tintHex: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(tintHex: $tintHex)
    }

    func makeNSView(context: Context) -> LiquidGlassTintColorWell {
        let well = LiquidGlassTintColorWell(frame: .zero)
        well.target = context.coordinator
        well.action = #selector(Coordinator.colorChanged(_:))
        well.color = LiquidGlassPalette.customTintColor(tintHex: tintHex) ?? .windowBackgroundColor
        return well
    }

    func updateNSView(_ well: LiquidGlassTintColorWell, context: Context) {
        context.coordinator.tintHex = $tintHex
        well.supportsAlpha = false
        well.color = LiquidGlassPalette.customTintColor(tintHex: tintHex) ?? .windowBackgroundColor
    }

    static func dismantleNSView(_ well: LiquidGlassTintColorWell, coordinator: Coordinator) {
        well.deactivate()
        well.target = nil
        well.action = nil
    }

    final class Coordinator: NSObject {
        var tintHex: Binding<String?>

        init(tintHex: Binding<String?>) {
            self.tintHex = tintHex
        }

        @objc func colorChanged(_ sender: NSColorWell) {
            guard let rgb = sender.color.usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                .map { Int(round(max(0, min(1, $0)) * 255)) }
            tintHex.wrappedValue = String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
        }
    }
}

final class LiquidGlassTintColorWell: NSColorWell {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        colorWellStyle = .default
        supportsAlpha = false
        setAccessibilityLabel("自定义色")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        colorWellStyle = .default
        supportsAlpha = false
        setAccessibilityLabel("自定义色")
    }

    override func mouseDown(with event: NSEvent) {
        supportsAlpha = false
        super.mouseDown(with: event)
        hideAlphaForActivePanel()
    }

    override func activate(_ exclusive: Bool) {
        supportsAlpha = false
        super.activate(exclusive)
        hideAlphaForActivePanel()
    }

    private func hideAlphaForActivePanel() {
        // 原生 mouseDown 跟踪可能在 activate 返回后再次恢复 Alpha；只校正仍由本色井使用的可见面板。
        guard isActive, window != nil, NSColorPanel.sharedColorPanelExists else { return }
        let panel = NSColorPanel.shared
        guard panel.isVisible else { return }
        panel.showsAlpha = false
    }
}

// MARK: - 访达扩展引导（主工具栏入口）

struct FinderGuideSheet: View {
    @EnvironmentObject var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Finder 右键菜单").font(.title2.bold())
            HStack {
                Image(systemName: env.extensionEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(env.extensionEnabled ? .green : .orange)
                Text(env.extensionEnabled ? "扩展已启用：选中 PDF / JPG / PNG 后可右键使用 GerbeePDF 菜单"
                                           : "扩展未启用：请在系统设置中勾选 GerbeePDF，或使用下方兜底方案")
                    .font(.callout)
            }
            HStack {
                Button("打开系统设置引导") { FinderExtensionManager.openExtensionSettings() }
                Button("重新注册扩展") { env.extensionNote = FinderExtensionManager.reregisterExtension(restartFinder: false) }
                Button("重启访达") { env.extensionNote = FinderExtensionManager.reregisterExtension(restartFinder: true) }
                Button("刷新状态") { env.extensionEnabled = FinderExtensionManager.isExtensionEnabled() }
            }
            Button("安装快速操作兜底（Finder 右键 → 快速操作）") {
                env.extensionNote = FinderExtensionManager.installQuickAction()
            }
            if let note = env.extensionNote {
                ScrollView { Text(note).font(.caption).monospaced() }.frame(maxHeight: 70)
            }
            Divider()
            Text("未启用/受限时的兜底方案").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(FinderExtensionManager.fallbackInstructions, id: \.title) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.callout.bold())
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.frame(maxHeight: 170)
            Text("右键菜单项：用 GerbeePDF 打开 / 快速合并为 PDF / 压缩 PDF / 导出为图片。合并结果默认输出到同目录并自动防重名覆盖。")
                .font(.caption2).foregroundStyle(.tertiary)
            HStack { Spacer(); Button("关闭") { dismiss() } }
        }
        .padding(22)
        .frame(width: 620, height: 520)
        .onAppear { env.extensionEnabled = FinderExtensionManager.isExtensionEnabled() }
    }
}

// MARK: - 批注面板

struct AnnotationSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var color: AnnotationColor = .yellow
    @State private var annotations: [String] = []
    @State private var mode = 0   // 0 高亮 1 便签 2 自由文本

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("轻量批注").font(.title2.bold())
            Text("当前页：第 \(state.currentPageIndex + 1) 页。高亮添加在页面中部区域，便签放在页面右下，自由文本放在页面上方。")
                .font(.caption).foregroundStyle(.secondary)
            Picker("类型", selection: $mode) {
                Text("高亮").tag(0); Text("便签").tag(1); Text("自由文本").tag(2)
            }.pickerStyle(.segmented)
            Picker("颜色", selection: $color) {
                ForEach(AnnotationColor.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            TextField(mode == 2 ? "自由文本内容" : "批注内容（可选）", text: $note).textFieldStyle(.roundedBorder)
            List(annotations, id: \.self) { Text($0) }.frame(minHeight: 100)
            HStack {
                Button("刷新列表") { refresh() }
                Spacer()
                Button("取消") { dismiss() }
                Button("添加并保存") { add() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }
        .padding(22).frame(width: 500, height: 360)
        .onAppear { refresh() }
    }

    private func refresh() {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else { annotations = []; return }
        annotations = page.annotations.map { a in
            let c = a.contents ?? ""
            return "\(a.type ?? "未知")" + (c.isEmpty ? "" : "：\(c)")
        }
    }

    private func add() {
        guard let url = state.documentURL else { return }
        let pageIndex = state.currentPageIndex
        // 重新打开一份独立的 PDFDocument 写入新文件，不污染正在浏览的 state.document，也不跨线程共享同一个文档
        guard let working = try? PDFDocumentService.open(url: url, password: state.currentPassword),
              let page = working.page(at: pageIndex) else {
            state.errorMessage = "无法打开当前文档以写入批注"
            return
        }
        let box = page.bounds(for: .mediaBox)
        let currentMode = mode
        let currentColor = color
        let currentNote = note
        let out = state.makeWorkingSnapshotURL(prefix: "annotate")
        let password = state.currentPassword
        dismiss()
        state.runTask("正在添加批注…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "添加批注",
                    keepingPage: pageIndex,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            switch currentMode {
            case 0:
                let rect = CGRect(x: box.minX + 50, y: box.midY, width: min(240, box.width - 100), height: 36)
                _ = AnnotationService.addHighlight(page: page, rect: rect, color: currentColor,
                                                   note: currentNote.isEmpty ? nil : currentNote)
            case 1:
                _ = AnnotationService.addStickyNote(page: page, at: CGPoint(x: box.maxX - 60, y: box.maxY - 80),
                                                    text: currentNote.isEmpty ? "便签" : currentNote, color: currentColor)
            default:
                let text = currentNote.isEmpty ? "自由文本" : currentNote
                let rect = CGRect(x: box.minX + 50, y: box.maxY - 80, width: min(300, box.width - 100), height: 40)
                _ = AnnotationService.addFreeText(page: page, rect: rect, text: text, fontSize: 14,
                                                  color: currentColor.nsColor)
            }
            try PDFDocumentService.write(doc: working, to: out)
            progress(1)
            return "批注已添加（⌘Z 撤销，⌘S 保存）"
        }
    }
}
