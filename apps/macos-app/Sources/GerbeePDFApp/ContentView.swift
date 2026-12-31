// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFOCRKit
import PDFExtrasKit
import PDFKit
import AppKit
import UniformTypeIdentifiers

// MARK: - 主 App 入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 系统可能在 100ms 内多次回调 application(_:open:)（例如 `open -a 应用 a.pdf b.pdf` 或访达多选），
    /// 短暂聚合后再统一分发：每个文件各开一个标签（不再自动进入合并面板）。
    private var pendingOpenURLs: [URL] = []
    private var openCoalesceWork: DispatchWorkItem?

    private var menuStateTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 确保开发态（swift run）与正式 .app 均展示统一透明底新图标
        if let icon = AppBrandIconLoader.loadNSImage() {
            NSApp.applicationIconImage = icon
        }
        MainActor.assumeIsolated {
            ShortcutCenter.shared.start()
            GerbeeMainMenuBuilder.installMainMenu()
            AppEnvironment.shared.appearance.apply()
            _ = MainWindowController.shared.ensureMainWindow()
            // 定时同步菜单快捷键显示与勾选状态
            let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                Task { @MainActor in
                    GerbeeMainMenuBuilder.syncDynamicMenuState()
                }
            }
            self.menuStateTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        SmokeScenarioDriver.startIfRequested()
    }

    /// 打开文件 / Finder 打开方式 / 外部拖入时：先确保主窗口可见再打开标签。
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            _ = MainWindowController.shared.ensureMainWindow()
        }
        return false
    }

    /// Finder “打开方式”、拖到 Dock、`open -a GerbeePDF file` 都会走这里。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fileURLs = urls.filter { $0.isFileURL }
        // 自定义 URL Scheme（gerbeepdf://，来自 Finder 扩展）不走文件合并逻辑
        for url in urls where !url.isFileURL {
            FinderRequestBridge.handle(url: url)
        }
        guard !fileURLs.isEmpty else { return }
        for url in fileURLs where !pendingOpenURLs.contains(url) {
            pendingOpenURLs.append(url)
        }
        openCoalesceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let batch = self.pendingOpenURLs
            self.pendingOpenURLs = []
            self.openCoalesceWork = nil
            guard !batch.isEmpty else { return }
            MainActor.assumeIsolated {
                WorkspaceCoordinator.shared.openDocuments(batch, in: nil)
            }
            AppDelegate.restoreMainWindowIfNeeded()
        }
        openCoalesceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @MainActor
    static func restoreMainWindowIfNeeded() {
        WorkspaceCoordinator.shared.restoreMainWindowIfNeeded()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let canClose = MainActor.assumeIsolated {
            WorkspaceCoordinator.shared.confirmAllBeforeTerminate()
        }
        return canClose ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            RichMediaPlayerController.shared.stop()
            WorkspaceCoordinator.shared.cleanupAll()
            PrintService.cleanupPendingBatchTemporaries()
            PDFRichMediaService.cleanupPlaybackTempFiles()
        }
    }

    func applicationDidUnhide(_ notification: Notification) {
        WindowVisibilityController.shared.noteExternallyShown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 点击 / 重新激活时：只恢复主窗口，不把所有独立窗口一起弹到前台；
        // 没有任何窗口时交给 SwiftUI 的 Window 重新创建窗口。
        WindowVisibilityController.shared.noteExternallyShown()
        WorkspaceCoordinator.shared.restoreMainWindowIfNeeded()
        return true
    }
}

/// 在 macOS 15+ 显式启用 SwiftUI `Window` 单例场景的原生全屏能力（否则 `Window` 默认禁用绿灯全屏）。
struct EnableFullScreenModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.windowFullScreenBehavior(.enabled)
        } else {
            content
        }
    }
}

/// 主窗口由纯 AppKit NSWindow 承载（不使用 SwiftUI Window 场景），从根源避免 SwiftUI BarAppearanceBridge
/// 与自定义 NSToolbar 的 displayMode KVO 冲突，同时获得原生 NSToolbar 拖动重排、Cmd+拖出移除与窄窗口 » 收纳。
@MainActor
final class MainWindowController {
    static let shared = MainWindowController()
    private var mainWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func ensureMainWindow() -> NSWindow {
        let coordinator = WorkspaceCoordinator.shared
        if let existing = mainWindow, !(existing as AnyObject).isKind(of: NSNull.self) {
            if existing.isVisible || existing.isMiniaturized {
                if !existing.isMiniaturized {
                    existing.makeKeyAndOrderFront(nil)
                }
                return existing
            }
            // 主窗口曾被红叉关闭（例如存在独立窗口时）则重新展示
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return existing
        }

        let model = coordinator.mainWindow
        let content = WorkspaceShellView(windowModel: model)
            .environmentObject(coordinator)
            .environmentObject(AppEnvironment.shared)
            .environmentObject(UpdateChecker.shared)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "GerbeePDF"
        win.titleVisibility = .hidden
        win.tabbingMode = .disallowed
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 640, height: 520)
        win.toolbarStyle = .unified
        let hc = NSHostingController(rootView: content)
        hc.sizingOptions = [.minSize]
        win.contentViewController = hc
        win.setContentSize(NSSize(width: 1280, height: 840))
        win.configureForGerbeeMainWindow()

        let tb = NSToolbar(identifier: "com.gerbee.gerbeepdf.mainToolbar")
        win.toolbar = tb

        coordinator.register(mainWindow: win)
        LiquidGlassWindowCoordinator.shared.register(win)
        GerbeeToolbarAttachmentRegistry.attach(to: win)

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: win, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard self?.mainWindow === win else { return }
                // 保留 window 引用供再次打开；这里不做额外处理（isReleasedWhenClosed = false）
            }
        }

        mainWindow = win
        win.center()
        win.centerIfOffscreen()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return win
    }

}

/// 纯 AppKit 应用入口：主窗口、菜单栏（全中文）与原生工具栏全部由 AppKit 管理，避免 SwiftUI Window/Settings
/// 场景创建幽灵窗口、英文默认菜单或接管 NSToolbar 导致按钮闪烁与点击失效。
@MainActor
enum GerbeeAppBootstrap {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        app.delegate = delegate
        // 强引用 delegate 直到进程退出
        objc_setAssociatedObject(app, "GerbeeAppDelegateRetainer", delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        app.run()
    }
}

// 原 SwiftUI Scene 入口已替换为纯 AppKit 启动；menu 快捷键与启停状态由 GerbeeMainMenu 与 ShortcutCenter 统一驱动。
extension Notification.Name {
    static let gerbeeRequestCloseActiveTab = Notification.Name("com.gerbee.GerbeePDF.requestCloseActiveTab")
}

@main
enum GerbeePDFMainEntry {
    static func main() {
        MainActor.assumeIsolated {
            GerbeeAppBootstrap.main()
        }
    }
}

// MARK: - 主内容

/// 拿到 SwiftUI 宿主窗口，首次挂载时配置全屏支持与可见屏幕居中（避免每次状态刷新干扰全屏过渡）。
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    final class Coordinator {
        var configuredWindowID: ObjectIdentifier?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            attachIfNeeded(view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            attachIfNeeded(nsView.window, coordinator: context.coordinator)
        }
    }

    private func attachIfNeeded(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        let wid = ObjectIdentifier(window)
        if coordinator.configuredWindowID != wid {
            coordinator.configuredWindowID = wid
            window.configureForGerbeeMainWindow()
            window.centerIfOffscreen()
            onWindow(window)
        } else {
            // 仅保持全屏标志位不丢失，绝不在全屏态或每次刷新时重设 frame
            window.ensureFullScreenEnabled()
        }
    }
}

extension NSWindow {
    /// 启用原生全屏能力（绿灯按钮与 ⌃⌘F）并取消最大尺寸限制。
    func ensureFullScreenEnabled() {
        styleMask.insert(.resizable)
        collectionBehavior.remove(.fullScreenNone)
        collectionBehavior.remove(.fullScreenAuxiliary)
        collectionBehavior.insert(.fullScreenPrimary)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    func configureForGerbeeMainWindow() {
        ensureFullScreenEnabled()
    }

    /// 若窗口超出屏幕可见范围（如台前调度下右边缘溢出）或尺寸异常，将其收回并适配到可见区内（全屏态不干涉）。
    func centerIfOffscreen() {
        guard !styleMask.contains(.fullScreen) else { return }
        let visible = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
        guard let visible else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? visible
        let isOffscreen = !screenFrame.intersects(frame.insetBy(dx: 4, dy: 4))
        let suspiciouslySmall = frame.width < 300 || frame.height < 200
        let overflowsRightOrBottom = frame.maxX > screenFrame.maxX + 4 || frame.minY < screenFrame.minY - 4
        if isOffscreen || suspiciouslySmall || overflowsRightOrBottom {
            let maxW = max(900, screenFrame.width - 24)
            let maxH = max(620, screenFrame.height - 24)
            let targetW = suspiciouslySmall ? min(1040, maxW) : min(frame.width, maxW)
            let targetH = suspiciouslySmall ? min(720, maxH) : min(frame.height, maxH)
            let size = NSSize(width: targetW, height: targetH)
            let originX = min(max(screenFrame.minX + 8, frame.minX), screenFrame.maxX - size.width - 8)
            let originY = min(max(screenFrame.minY + 8, frame.minY), screenFrame.maxY - size.height - 8)
            let origin = (isOffscreen || suspiciouslySmall)
                ? NSPoint(x: screenFrame.midX - size.width / 2, y: screenFrame.midY - size.height / 2)
                : NSPoint(x: originX, y: originY)
            setFrame(NSRect(origin: origin, size: size), display: true)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var env: AppEnvironment
    @EnvironmentObject var updater: UpdateChecker

    var body: some View {
        ZStack {
            if state.document != nil {
                MainWorkspace()
            } else if state.needsPassword {
                // 冷启动打开加密 PDF：此时还没有任何文档，需要在这里展示密码输入界面
                PasswordPromptView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView()
            }
            // 忙碌遮罩
            if state.isBusy {
                Color.black.opacity(0.2).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView(value: state.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 280)
                    Text(state.busyMessage).font(.headline)
                    Text("\(Int(state.progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    Button("取消当前操作") { state.cancelActiveTask() }.controlSize(.small)
                }
                .padding(24)
                .gerbeeLiquidGlassSurface(cornerRadius: 18, paddingH: 0, paddingV: 0)
                .background(
                    LiquidGlassEnvironmentState.shared.isActive(for: env.appearance)
                        ? AnyShapeStyle(.clear)
                        : AnyShapeStyle(.regularMaterial),
                    in: RoundedRectangle(cornerRadius: 18)
                )
                .shadow(radius: 20)
            }
        }
        .sheet(isPresented: $state.showMetadataSheet) { MetadataSheet() }
        .sheet(isPresented: $state.showMergeSheet) { MergeSheet() }
        .sheet(isPresented: $state.showSplitSheet) { SplitSheet() }
        .sheet(isPresented: $state.showExportImagesSheet) { ExportImagesSheet() }
        .sheet(isPresented: $state.showCompressSheet) { CompressSheet() }
        .sheet(isPresented: $state.showWatermarkSheet) { WatermarkSheet() }
        .sheet(isPresented: $state.showHeaderFooterSheet) { HeaderFooterSheet() }
        .sheet(isPresented: $state.showBookmarkSheet) { BookmarkSheet() }
        .sheet(isPresented: $state.showEncryptSheet) { EncryptSheet() }
        .sheet(isPresented: $state.showRedactSheet) { RedactSheet() }
        .sheet(isPresented: $state.showFormSheet) { FormSheet() }
        .sheet(isPresented: $state.showSignatureSheet) { SignatureSheet() }
        .sheet(isPresented: $state.showVolumeSheet) { VolumeSheet() }
        .sheet(isPresented: $state.showOCRCSheet) { OCRSheet() }
        .sheet(isPresented: $state.showWordExportSheet) { WordExportSheet() }
        .sheet(isPresented: $state.showAnnotationPanel) { AnnotationSheet() }
        .sheet(isPresented: $state.showExtractImagesSheet) { ExtractImagesSheet() }
        .sheet(isPresented: $state.showCropSheet) { CropSheet() }
        .sheet(isPresented: $state.showPageSizeSheet) { PageSizeSheet() }
        .sheet(isPresented: $state.showNUpSheet) { NUpSheet() }
        .sheet(isPresented: $state.showBookletSheet) { BookletSheet() }
        .sheet(isPresented: $state.showPosterSheet) { PosterSheet() }
        .sheet(isPresented: $state.showHalveSheet) { HalveSheet() }
        .sheet(isPresented: $state.showRepairSheet) { RepairSheet() }
        .sheet(isPresented: $state.showFlattenSheet) { FlattenSheet() }
        .sheet(isPresented: $state.showColorSheet) { ColorSheet() }
        .sheet(isPresented: $state.showEditMetadataSheet) { EditMetadataSheet() }
        .sheet(isPresented: $state.showCompareSheet) { CompareSheet() }
        .sheet(isPresented: $state.showImportSheet) { ImportSheet() }
        .sheet(isPresented: $state.showWorkflowSheet) { WorkflowSheet() }
        .sheet(isPresented: $state.showPrintSheet) { PrintSheet() }
        .sheet(isPresented: $state.showBatchPrintSheet) { BatchPrintSheet() }
        .sheet(isPresented: $state.showPrepressChainSheet) { PrepressChainSheet() }
        .sheet(isPresented: $state.showRenameSheet) { RenameSheet() }
        .sheet(isPresented: $state.showInterleaveSheet) { InterleaveSheet() }
        .sheet(isPresented: $state.showMarkdownExportSheet) { MarkdownExportSheet() }
        .sheet(isPresented: $state.showBleedSheet) { BleedSheet() }
        .sheet(isPresented: $state.showStraddleSealSheet) { StraddleSealSheet() }
        .sheet(isPresented: $state.showBatchStampSheet) { BatchStampSheet() }
        .sheet(isPresented: $state.showStructuredDataSheet) { StructuredDataSheet() }
        .sheet(isPresented: $state.showAIAssistantSheet) { AIAssistantSheet() }
        .sheet(isPresented: $state.showInvoicePackSheet) { InvoicePackSheet() }
        .sheet(isPresented: $state.showRenameFromListSheet) { RenameFromListSheet() }
        .sheet(isPresented: $state.showOutlineSheet) { OutlineSheet() }
        .sheet(isPresented: $state.showWorkflowBatchSheet) { WorkflowBatchSheet() }
        .alert("提示", isPresented: Binding(get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("好") { state.errorMessage = nil }
        } message: { Text(state.errorMessage ?? "") }
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                ToastView(text: toast)
                    .padding(.bottom, 24)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 3_200_000_000)
                        if state.toast == toast { state.toast = nil }
                    }
            }
        }
    }
}

// MARK: - 空状态

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        VStack(spacing: 22) {
            AppBrandIconView(size: 84)
            Text("GerbeePDF").font(.largeTitle.bold())
            Text("本地离线 PDF 工作台 · 查看 / 组织 / 压缩 / 导出")
                .foregroundStyle(.secondary)
            GerbeeGlassContainer(spacing: 10) {
                HStack(spacing: 12) {
                    Button("打开 PDF 或图片…") { OpenPanel.openDocuments(for: state.windowModel) }
                        .gerbeeAdaptiveGlassButton(prominent: true)
                    Button("合并多个文件…") { state.showMergeSheet = true }
                        .gerbeeAdaptiveGlassButton()
                    Button("批量重命名…") { state.showRenameSheet = true }
                        .gerbeeAdaptiveGlassButton()
                    Button("批量打印…") { state.showBatchPrintSheet = true }
                        .gerbeeAdaptiveGlassButton()
                }
            }
            Text("支持 PDF、图片（JPG/PNG/HEIC/WebP/TIFF/BMP/GIF/ICO/AVIF/SVG）及 Office / CSV / Markdown / HTML 拖入自动转 PDF")
                .font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            if let err = state.openError {
                Text(err).foregroundStyle(.red).font(.callout)
            }
        }
        .padding(isGlass ? 38 : 40)
        .frame(maxWidth: isGlass ? 660 : .infinity)
        .gerbeeLiquidGlassSurface(cornerRadius: 24, paddingH: 0, paddingV: 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        DropLoader.loadURLs(providers) { urls in
            WorkspaceCoordinator.shared.openDocuments(urls, in: state.windowModel)
        }
    }
}

struct ToastView: View {
    let text: String
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        let active = glassState.isActive(for: env.appearance)
        return Group {
            #if compiler(>=6.2)
            if active, #available(macOS 26.0, *) {
                Text(text)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .shadow(radius: 8)
            } else {
                Text(text)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 8)
            }
            #else
            Text(text)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8)
            #endif
        }
    }
}

// MARK: - 打开面板

enum OpenPanel {
    /// ⌘O / 工具栏「打开」/ 新建标签：允许一次选择多个文件，每个文件开一个标签（不再替换当前标签，也不再自动合并）。
    @MainActor
    static func openDocument(state: AppState) {
        openDocuments(for: state.windowModel)
    }

    @MainActor
    static func openDocuments(for window: WorkspaceWindowModel?) {
        let panel = NSOpenPanel()
        var types: [UTType] = [.pdf, .image, .html, .rtf, .plainText, .commaSeparatedText]
        for ext in [
            "heic", "heif", "webp", "tif", "tiff", "bmp", "gif", "ico", "avif", "svg",
            "md", "markdown", "docx", "doc", "odt", "ppt", "pptx", "xls", "xlsx", "csv"
        ] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.message = "选择 PDF、图片或 Office 文档（可多选，每份文件各开一个标签）"
        panel.prompt = "打开"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            WorkspaceCoordinator.shared.openDocuments(panel.urls, in: window)
        }
    }
}

// MARK: - 主工作区

struct MainWorkspace: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    @State private var sidebarTab = 0
    @AppStorage("GerbeePDFSidebarVisible") private var sidebarVisible: Bool = true

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        let isGlassReader = isGlass && state.document != nil && !state.needsPassword
            && !state.isSelectionMode && !state.isTextEditMode && !state.isRichMediaMode
        HStack(spacing: 0) {
            if sidebarVisible {
                VStack(spacing: 0) {
                    Picker("侧栏", selection: $sidebarTab) {
                        Label("页面", systemImage: "square.grid.2x2").tag(0)
                        Label("书签", systemImage: "bookmark").tag(1)
                    }.pickerStyle(.segmented).padding(.horizontal, 8).padding(.vertical, 6)
                    Divider()
                    if sidebarTab == 0 {
                        SidebarView()
                    } else {
                        BookmarkTreeView()
                    }
                }
                .frame(width: 250)
                .gerbeeLiquidGlassSidebarContainer()
                // 液体玻璃阅读态中 ContentView 延伸至顶栏下方，侧栏让出顶部工具栏与标签胶囊高度
                .padding(.top, isGlassReader ? 98 : 0)
                if !isGlass {
                    Divider()
                }
            }
            VStack(spacing: 0) {
                if state.needsPassword {
                    PasswordPromptView()
                } else if let doc = state.document {
                    if isGlassReader {
                        // 液体玻璃阅读态：PDF 画布一路铺满至顶部原生 NSToolbar 胶囊与悬浮胶囊正下方，
                        // 滚动页面时文字、表格线与彩色内容从玻璃胶囊边缘滑过，呈现真正的 Apple Liquid Glass 镜面折射！
                        ZStack(alignment: .top) {
                            ZStack(alignment: .bottomLeading) {
                                PDFViewWrapper(doc: doc, liquidGlassTopInset: 152)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                if state.shouldShowPageSizeHUD, let dim = state.currentPageDimension {
                                    PageDimensionHUDView(
                                        dimension: dim,
                                        pageIndex: state.currentPageIndex,
                                        pageCount: doc.pageCount,
                                        zoomScale: state.currentZoomScale
                                    )
                                    .padding(.leading, 14)
                                    .padding(.bottom, 14)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                                    .allowsHitTesting(false)
                                }
                            }
                            .animation(.easeOut(duration: 0.16), value: state.shouldShowPageSizeHUD)

                            DocumentHeaderBar()
                                .padding(.top, 98)
                        }
                    } else {
                        VStack(spacing: 0) {
                            DocumentHeaderBar()
                            if !isGlass {
                                Divider()
                            }
                            if state.isSelectionMode {
                                PageOrganizerGridView(doc: doc)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if state.isTextEditMode {
                                PDFTextEditorWorkspaceView(doc: doc)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if state.isRichMediaMode {
                                RichMediaWorkspaceView(doc: doc)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ZStack(alignment: .bottomLeading) {
                                    PDFViewWrapper(doc: doc, liquidGlassTopInset: 0)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    if state.shouldShowPageSizeHUD, let dim = state.currentPageDimension {
                                        PageDimensionHUDView(
                                            dimension: dim,
                                            pageIndex: state.currentPageIndex,
                                            pageCount: doc.pageCount,
                                            zoomScale: state.currentZoomScale
                                        )
                                        .padding(.leading, 14)
                                        .padding(.bottom, 14)
                                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                                        .allowsHitTesting(false)
                                    }
                                }
                                .animation(.easeOut(duration: 0.16), value: state.shouldShowPageSizeHUD)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [UTType.fileURL], delegate: MainWorkspaceExternalDropDelegate(state: state))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: state.searchQuery) { _, _ in state.performSearch() }
        .onReceive(NotificationCenter.default.publisher(for: .gerbeeToggleSidebarPanel)) { _ in
            sidebarVisible.toggle()
        }
    }
}

/// 阅读区左下角尺寸浮层（仿 Adobe Acrobat：鼠标移至左下角自动弹出，翻页时亦短暂展示）。
struct PageDimensionHUDView: View {
    let dimension: PageDimensionInfo
    let pageIndex: Int
    let pageCount: Int
    let zoomScale: CGFloat
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        let content = VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "ruler")
                    .font(.caption)
                    .foregroundStyle(isGlass ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white.opacity(0.8)))
                Text(dimension.mmText)
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                    .foregroundStyle(isGlass ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.white))
                    .monospacedDigit()
                Text(dimension.badgeText)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.9), in: Capsule())
                    .foregroundStyle(Color.white)
            }
            Text("\(dimension.ptText) · \(dimension.inchText) · 第 \(pageIndex + 1) / \(pageCount) 页 · \(Int(round(zoomScale * 100)))%")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(isGlass ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white.opacity(0.84)))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)

        if isGlass {
            content
                .gerbeeLiquidGlassSurface(cornerRadius: 14, paddingH: 0, paddingV: 0)
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
        } else {
            content
                .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
        }
    }
}

struct PasswordPromptView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.doc").font(.system(size: 48)).foregroundStyle(.orange)
            Text("该 PDF 已加密").font(.title2.bold())
            Text("请输入打开密码（仅本地校验，不会上传）").foregroundStyle(.secondary)
            SecureField("打开密码", text: $state.pendingPassword)
                .textFieldStyle(.roundedBorder).frame(width: 280)
                .onSubmit { state.submitPassword() }
            if let err = state.openError { Text(err).foregroundStyle(.red).font(.callout) }
            HStack {
                Button("取消") { state.cancelPasswordPrompt() }
                Button("解锁") { state.submitPassword() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(40)
    }
}

private struct HeaderZoomGlassContainerModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    func body(content: Content) -> some View {
        let active = glassState.isActive(for: env.appearance)
        return Group {
            if active {
                content
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .gerbeeLiquidGlassCapsule(interactive: true)
            } else {
                content
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

struct DocumentHeaderBar: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        let isGlass = glassState.isActive(for: env.appearance)
        if isGlass {
            // 液体玻璃模式：拆分为独立悬浮高曲率玻璃胶囊（中间完全敞开，PDF 文字与线条在胶囊周围与下方产生 Apple 原生透镜弯曲折射）
            GerbeeGlassContainer(spacing: 10) {
                HStack(spacing: 10) {
                    docInfoBlock
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .gerbeeLiquidGlassCapsule(interactive: false)

                    Spacer(minLength: 12)

                    if !state.searchHits.isEmpty || !state.searchQuery.isEmpty {
                        searchNavigatorBlock
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .gerbeeLiquidGlassCapsule(interactive: true)
                    }

                    if !state.isSelectionMode && !state.isTextEditMode && !state.isRichMediaMode {
                        zoomControlsBlock
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .gerbeeLiquidGlassCapsule(interactive: true)
                            .layoutPriority(1)
                    }

                    viewModePickerBlock
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .gerbeeLiquidGlassCapsule(interactive: true)
                        .layoutPriority(1)
                }
                .padding(.horizontal, 12)
            }
        } else {
            HStack(spacing: 12) {
                docInfoBlock
                Spacer(minLength: 4)
                if !state.searchHits.isEmpty || !state.searchQuery.isEmpty {
                    searchNavigatorBlock
                }
                if !state.isSelectionMode && !state.isTextEditMode && !state.isRichMediaMode {
                    zoomControlsBlock
                        .modifier(HeaderZoomGlassContainerModifier())
                        .layoutPriority(1)
                }
                viewModePickerBlock
                    .layoutPriority(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
        }
    }

    private var docInfoBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(state.displayFileName)
                    .font(.headline).lineLimit(1)
                    .truncationMode(.middle)
                if state.hasUnsavedChanges || state.hasUnappliedRichMediaEdits {
                    Text("未保存")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                        .help("保存到原文件或撤销（快捷键可在 设置 → 快捷键 中自定义）")
                    Button("保存") { state.saveDocument() }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                        .help("保存当前修改" + ShortcutCenter.shared.keyHint(for: .fileSave))
                }
            }
            if let s = state.summary {
                let dimSuffix = state.currentPageDimension.map { " · \($0.mmText)（\($0.badgeText)）" } ?? ""
                Text("\(s.pageCount) 页 · \(PDFCompressor.formatBytes(s.fileSizeBytes))\(dimSuffix)" + (s.title.map { " · \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var searchNavigatorBlock: some View {
        HStack(spacing: 4) {
            Text(searchPositionText).font(.caption).foregroundStyle(.secondary)
            Button { state.stepSearchHit(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless).disabled(state.searchHits.isEmpty)
                .help("上一个匹配" + ShortcutCenter.shared.keyHint(for: .viewSearchPrev))
            Button { state.stepSearchHit(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless).disabled(state.searchHits.isEmpty)
                .help("下一个匹配" + ShortcutCenter.shared.keyHint(for: .viewSearchNext))
        }
    }

    private var zoomControlsBlock: some View {
        HStack(spacing: 4) {
            Toggle(isOn: $state.isHandPanTool) {
                Image(systemName: "hand.raised")
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help("抓手拖动（放大后可拖拽页面，阅读时按住空格键也可临时拖动）")

            Button { state.zoomOut() } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("缩小（支持 ⌘+滚轮）" + ShortcutCenter.shared.keyHint(for: .viewZoomOut))

            Menu {
                Button("适合页面" + ShortcutCenter.shared.keyHint(for: .viewZoomFitPage)) { ShortcutCenter.shared.perform(.viewZoomFitPage) }
                Button("适合宽度") { state.zoomFitWidth() }
                Button("实际大小 100%" + ShortcutCenter.shared.keyHint(for: .viewZoomActual)) { ShortcutCenter.shared.perform(.viewZoomActual) }
                Divider()
                ForEach([50, 75, 100, 125, 150, 200, 400, 800, 1600, 3200, 6400], id: \.self) { pct in
                    Button("\(pct)%") { state.zoomToScale(CGFloat(pct) / 100.0) }
                }
            } label: {
                Text("\(Int(round(state.currentZoomScale * 100)))%")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 46)
            }
            .menuStyle(.borderlessButton)
            .help("选择缩放比例（最高支持 6400%）")

            Menu {
                ForEach(GerbeePDFDisplayMode.allCases, id: \.self) { mode in
                    Button {
                        env.pdfDisplayMode = mode
                    } label: {
                        HStack {
                            Text(mode.displayName)
                            if env.pdfDisplayMode == mode { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                Image(systemName: env.pdfDisplayMode == .original ? "eye" : "eye.trianglebadge.exclamationmark")
            }
            .menuStyle(.borderlessButton)
            .help("页面显示模式（仅显示层，不影响文档颜色/打印/导出）")

            Button { state.zoomIn() } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("放大（支持 ⌘+滚轮，最高 6400%）" + ShortcutCenter.shared.keyHint(for: .viewZoomIn))
        }
    }

    private var viewModePickerBlock: some View {
        Picker("视图", selection: Binding(
            get: { state.isSelectionMode },
            set: { newVal in
                if newVal { ShortcutCenter.shared.perform(.pageOrganizerMode) }
                else { ShortcutCenter.shared.perform(.viewReaderMode) }
            }
        )) {
            Label("阅读", systemImage: "doc.text").tag(false)
            Label("组织", systemImage: "square.grid.2x2").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 128)
        .fixedSize()
    }

    private var searchPositionText: String {
        if state.searchHits.isEmpty {
            return state.searchInProgress ? "搜索中…" : "0 处匹配"
        }
        if let active = state.activeSearchHit,
           let idx = state.searchHits.firstIndex(where: { $0.pageIndex == active.pageIndex && $0.characterOffset == active.characterOffset && $0.occurrenceIndex == active.occurrenceIndex }) {
            return "第 \(idx + 1) / \(state.searchHits.count) 处"
        }
        return "\(state.searchHits.count) 处匹配"
    }
}

// MARK: - 侧边栏（缩略图虚拟滚动 + 页间横线 + 拖入插入 + 拖出提取 + ⌘/⇧ 多选）

struct SidebarView: View {
    @EnvironmentObject var state: AppState
    @State private var activeInsertSlot: Int?
    @State private var frameStore = DropFrameStore()

    var body: some View {
        VStack(spacing: 0) {
            if state.isSelectionMode || !state.selectedPages.isEmpty {
                HStack(spacing: 6) {
                    Button("全选") { state.selectAllPages() }
                    Button("清空") { state.clearSelection() }
                        .disabled(state.selectedPages.isEmpty)
                    Spacer()
                    Text("已选 \(state.selectedPages.count) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                Divider()
            } else if state.document != nil {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("拖动调序/拖出提取 · 拖入 PDF 插入")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                Divider()
            }
            if let doc = state.document {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            AdobeInsertionLine(active: activeInsertSlot == 0, axis: .horizontal)

                            ForEach(Array(state.pageOrder.enumerated()), id: \.offset) { displayIdx, pageIndex in
                                let cellKey = cellID(doc: doc, pageIndex: pageIndex)
                                let isDragging = state.activeInternalDragPages?.contains(pageIndex) ?? false
                                let actionTargets = state.actionPages(for: pageIndex)
                                let multiCount = actionTargets.count

                                ThumbnailCell(pageIndex: pageIndex, doc: doc, maxCardWidth: 190, maxCardHeight: 200)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity)
                                    .contentShape(Rectangle())
                                    .opacity(isDragging ? 0.42 : 1.0)
                                    .overlay(
                                        PageThumbnailInteractionOverlay(
                                            pageIndex: pageIndex,
                                            doc: doc,
                                            state: state,
                                            onDoubleClick: nil
                                        )
                                    )
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: SidebarRowFramePreferenceKey.self,
                                                value: [displayIdx: geo.frame(in: .named("sidebarCoord"))]
                                            )
                                        }
                                    )
                                    .id(cellKey)
                                    .contextMenu {
                                        Button("跳转到此页") {
                                            state.isSelectionMode = false
                                            state.currentPageIndex = pageIndex
                                            state.notifications.post(name: .gerbeeJumpToPage, object: pageIndex)
                                        }
                                        Button("选中该页") {
                                            state.selectedPages = [pageIndex]
                                            state.selectionAnchor = pageIndex
                                        }
                                        Divider()
                                        Button("上移一页") {
                                            PageOrganizer.reorder(from: pageIndex, to: pageIndex - 1, state: state)
                                        }.disabled(pageIndex <= 0)
                                        Button("下移一页") {
                                            PageOrganizer.reorder(from: pageIndex, to: pageIndex + 1, state: state)
                                        }.disabled(pageIndex >= doc.pageCount - 1)
                                        Divider()
                                        Button(multiCount > 1 ? "旋转所选 \(multiCount) 页 90°" : "旋转 90°") {
                                            PageOrganizer.rotate(pages: actionTargets, degrees: 90, state: state)
                                        }
                                        Button(multiCount > 1 ? "提取所选 \(multiCount) 页" : "提取此页") {
                                            PageOrganizer.extract(pages: actionTargets, state: state)
                                        }
                                        Button(multiCount > 1 ? "删除所选 \(multiCount) 页" : "删除此页", role: .destructive) {
                                            PageOrganizer.delete(pages: actionTargets, state: state)
                                        }
                                        .disabled(doc.pageCount <= 1 || actionTargets.count >= doc.pageCount)
                                    }

                                // 第 1 页与第 2 页等相邻页之间的横线，同时作为插入落点指示线
                                AdobeInsertionLine(active: activeInsertSlot == displayIdx + 1, axis: .horizontal)
                            }

                            // 列表末尾空白托底区：即使只有 1~2 页，拖入底部空白处也稳定追加到最后一页下方
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 80)
                        }
                        .padding(8)
                        .onPreferenceChange(SidebarRowFramePreferenceKey.self) { frames in
                            frameStore.frames = frames
                        }
                    }
                    .coordinateSpace(name: "sidebarCoord")
                    .onDrop(of: [.gerbeePageDrag, .fileURL],
                            delegate: UnifiedPageDropDelegate(
                                mode: .sidebar,
                                state: state,
                                frameStore: frameStore,
                                pageCount: doc.pageCount,
                                activeInsertSlot: $activeInsertSlot
                            ))
                    .onChange(of: state.currentPageIndex) { _, new in
                        if let doc = state.document {
                            withAnimation { proxy.scrollTo(cellID(doc: doc, pageIndex: new), anchor: .center) }
                        }
                    }
                    .onChange(of: state.documentURL) { _, _ in
                        activeInsertSlot = nil
                        frameStore.frames.removeAll()
                    }
                }
            } else {
                Text("未打开文档").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// 缩略图唯一键：包含文档实例身份、页码与页面旋转角，切换文档/旋转/删页后强制刷新。
    private func cellID(doc: PDFDocument, pageIndex: Int) -> String {
        "\(ObjectIdentifier(doc).hashValue)-\(pageIndex)-\(doc.page(at: pageIndex)?.rotation ?? 0)"
    }
}

private struct SidebarRowFramePreferenceKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GridCardFramePreferenceKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - 主工作区「组织」多列网格视图（拖拽调序 + 拖入插入 + 拖出提取 + 批量操作）

struct PageOrganizerGridView: View {
    let doc: PDFDocument
    @EnvironmentObject var state: AppState
    @State private var activeInsertSlot: Int?
    @State private var frameStore = DropFrameStore()

    private let columns = [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 18)]

    var body: some View {
        VStack(spacing: 0) {
            // 组织快捷栏
            HStack(spacing: 10) {
                Button("全选") { ShortcutCenter.shared.perform(.pageSelectAll) }
                Button("清空") { ShortcutCenter.shared.perform(.pageClearSelection) }
                    .disabled(state.selectedPages.isEmpty)
                Divider().frame(height: 16)
                Button {
                    ShortcutCenter.shared.perform(.pageRotate90)
                } label: {
                    Label("旋转 90°", systemImage: "rotate.right")
                }
                Button {
                    ShortcutCenter.shared.perform(.pageExtract)
                } label: {
                    Label("提取选中", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    ShortcutCenter.shared.perform(.pageDelete)
                } label: {
                    Label("删除选中", systemImage: "trash")
                }
                .disabled(doc.pageCount <= 1 || state.effectiveSelection.count >= doc.pageCount)
                Spacer()
                Text("⌘ 多选 · ⇧ 连选 · 拖动调序 / 拖出提取 · 可拖入 PDF 插入 · 双击返回阅读")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(Array(state.pageOrder.enumerated()), id: \.offset) { displayIdx, pageIndex in
                        let isDragging = state.activeInternalDragPages?.contains(pageIndex) ?? false
                        let actionTargets = state.actionPages(for: pageIndex)
                        let multiCount = actionTargets.count

                        ThumbnailCell(pageIndex: pageIndex, doc: doc, maxCardWidth: 185, maxCardHeight: 220)
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .opacity(isDragging ? 0.42 : 1.0)
                            .contentShape(Rectangle())
                            .overlay(
                                PageThumbnailInteractionOverlay(
                                    pageIndex: pageIndex,
                                    doc: doc,
                                    state: state,
                                    onDoubleClick: {
                                        state.currentPageIndex = pageIndex
                                        state.isSelectionMode = false
                                        state.notifications.post(name: .gerbeeJumpToPage, object: pageIndex)
                                    }
                                )
                            )
                            .overlay(alignment: .leading) {
                                if activeInsertSlot == displayIdx {
                                    AdobeInsertionLine(active: true, axis: .vertical)
                                        .offset(x: -13)
                                }
                            }
                            .overlay(alignment: .trailing) {
                                if displayIdx == doc.pageCount - 1, activeInsertSlot == doc.pageCount {
                                    AdobeInsertionLine(active: true, axis: .vertical)
                                        .offset(x: 13)
                                }
                            }
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: GridCardFramePreferenceKey.self,
                                        value: [displayIdx: geo.frame(in: .named("gridCoord"))]
                                    )
                                }
                            )
                            .contextMenu {
                                Button("在阅读模式打开此页") {
                                    state.currentPageIndex = pageIndex
                                    state.isSelectionMode = false
                                    state.notifications.post(name: .gerbeeJumpToPage, object: pageIndex)
                                }
                                Divider()
                                Button("前移一页") {
                                    PageOrganizer.reorder(from: pageIndex, to: pageIndex - 1, state: state)
                                }.disabled(pageIndex <= 0)
                                Button("后移一页") {
                                    PageOrganizer.reorder(from: pageIndex, to: pageIndex + 1, state: state)
                                }.disabled(pageIndex >= doc.pageCount - 1)
                                Divider()
                                Button(multiCount > 1 ? "旋转所选 \(multiCount) 页 90°" : "旋转 90°") {
                                    PageOrganizer.rotate(pages: actionTargets, degrees: 90, state: state)
                                }
                                Button(multiCount > 1 ? "提取所选 \(multiCount) 页" : "提取此页") {
                                    PageOrganizer.extract(pages: actionTargets, state: state)
                                }
                                Button(multiCount > 1 ? "删除所选 \(multiCount) 页" : "删除此页", role: .destructive) {
                                    PageOrganizer.delete(pages: actionTargets, state: state)
                                }
                                .disabled(doc.pageCount <= 1 || actionTargets.count >= doc.pageCount)
                            }
                    }
                }
                .padding(20)
                .onPreferenceChange(GridCardFramePreferenceKey.self) { frames in
                    frameStore.frames = frames
                }
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 80)
                }
            }
            .coordinateSpace(name: "gridCoord")
            .onDrop(of: [.gerbeePageDrag, .fileURL],
                    delegate: UnifiedPageDropDelegate(
                        mode: .grid,
                        state: state,
                        frameStore: frameStore,
                        pageCount: doc.pageCount,
                        activeInsertSlot: $activeInsertSlot
                    ))
            .onChange(of: state.documentURL) { _, _ in
                activeInsertSlot = nil
                frameStore.frames.removeAll()
            }
        }
    }
}

struct ThumbnailCell: View {
    let pageIndex: Int
    let doc: PDFDocument
    var maxCardWidth: CGFloat = 190
    var maxCardHeight: CGFloat = 200
    @EnvironmentObject var state: AppState
    @State private var image: NSImage?

    private var cellKey: String {
        "\(ObjectIdentifier(doc).hashValue)-\(pageIndex)-\(doc.page(at: pageIndex)?.rotation ?? 0)"
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: maxCardWidth, maxHeight: maxCardHeight)
                            .background(Color.white)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .frame(width: maxCardWidth, height: maxCardHeight)
                            .overlay(ProgressView())
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(selectionBorderColor, lineWidth: borderWidth)
                )
                if state.isSelectionMode || !state.selectedPages.isEmpty {
                    Image(systemName: state.selectedPages.contains(pageIndex) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(state.selectedPages.contains(pageIndex) ? Color.accentColor : Color.white)
                        .shadow(radius: 2)
                        .padding(5)
                }
            }
            Text("\(pageIndex + 1)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .id(cellKey)
        .task(id: cellKey) {
            image = nil
            await loadThumbnail()
        }
    }

    private var isCurrent: Bool { state.currentPageIndex == pageIndex }
    private var selectionBorderColor: Color {
        if state.selectedPages.contains(pageIndex) { return .accentColor }
        if isCurrent { return .accentColor.opacity(0.7) }
        return .clear
    }
    private var borderWidth: CGFloat { state.selectedPages.contains(pageIndex) || isCurrent ? 2.5 : 0 }

    private func loadThumbnail() async {
        guard let page = doc.page(at: pageIndex) else { return }
        let cg: CGImage? = await Task.detached(priority: .utility) {
            Rasterizer.thumbnail(page: page, maxSize: CGSize(width: 380, height: 400))
        }.value
        if let cg {
            await MainActor.run { self.image = NSImage(cgImage: cg, size: .zero) }
        }
    }
}

// MARK: - PDFView 包装（含无侵入左下角悬停尺寸追踪）

/// 自定义 PDFView 子类：
/// - 窗口级事件监听：无侵入追踪左下角悬停尺寸浮层与空格键抓手状态；
/// - 最高支持 6400% 缩放，支持 `⌘`/`⌥` + 滚轮以指针为中心平滑放大查看小字；
/// - 放大后支持抓手模式 / 空格+拖动 / 鼠标中键拖动平移画布，以及外部文件拖拽拦截。
final class GerbeePDFView: PDFView {
    /// 所属标签的文档状态（弱引用，用于内部页面拖拽判断与外部文件拖入到当前标签所在窗口）
    weak var documentState: AppState?
    var onBottomLeftHoverChanged: ((Bool) -> Void)?
    var onZoomScaleChanged: ((CGFloat) -> Void)?
    var isHandToolEnabled: Bool = false {
        didSet {
            if oldValue != isHandToolEnabled {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var eventMonitor: Any?
    private var isInCorner = false
    private var isSpacePanning = false
    private var lastReportedZoomScale: CGFloat = 0

    private var pdfScrollView: NSScrollView? {
        subviews.compactMap { $0 as? NSScrollView }.first
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEventMonitor()
        configureDropHandling()
        guard let window else {
            setCornerState(false)
            isSpacePanning = false
            return
        }
        window.acceptsMouseMovedEvents = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited, .keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown || event.type == .keyUp {
                self.handleKeyEvent(event)
            } else {
                self.handlePointerEvent(event)
            }
            return event
        }
    }

    override func layout() {
        super.layout()
        configureZoomSupport()
        let s = scaleFactor
        if abs(s - lastReportedZoomScale) > 0.0005 {
            lastReportedZoomScale = s
            onZoomScaleChanged?(s)
        }
    }

    func configureZoomSupport() {
        // 必须等视图完成布局（bounds > 0）后再调整缩放边界，否则零宽高时设置 minScaleFactor 会导致 autoScales 失效并锁死在 10%
        guard bounds.width > 10, bounds.height > 10 else { return }
        let fit = scaleFactorForSizeToFit
        let minAllowed: CGFloat = fit > 0 ? min(0.05, fit * 0.5) : 0.05
        let maxAllowed: CGFloat = fit > 0 ? max(64.0, fit * 64.0) : 64.0
        let wasAuto = autoScales
        if abs(minScaleFactor - minAllowed) > 0.0001 { minScaleFactor = minAllowed }
        if abs(maxScaleFactor - maxAllowed) > 0.0001 { maxScaleFactor = maxAllowed }
        if let sv = pdfScrollView {
            sv.allowsMagnification = true
            if abs(sv.minMagnification - minAllowed) > 0.0001 { sv.minMagnification = minAllowed }
            if abs(sv.maxMagnification - maxAllowed) > 0.0001 { sv.maxMagnification = maxAllowed }
            sv.hasHorizontalScroller = true
            sv.hasVerticalScroller = true
            sv.autohidesScrollers = true
        }
        if wasAuto && !autoScales {
            autoScales = true
        }
    }

    func applyZoom(factor: CGFloat, centeredAtWindowPoint windowPoint: NSPoint? = nil) {
        configureZoomSupport()
        autoScales = false
        let target = min(max(factor, minScaleFactor), maxScaleFactor)
        if let windowPoint, let sv = pdfScrollView, let dv = sv.documentView {
            let ptInDoc = dv.convert(windowPoint, from: nil)
            sv.setMagnification(target, centeredAt: ptInDoc)
        } else if let sv = pdfScrollView {
            let centerInClip = NSPoint(x: sv.contentView.bounds.midX, y: sv.contentView.bounds.midY)
            if let dv = sv.documentView {
                let ptInDoc = dv.convert(centerInClip, from: sv.contentView)
                sv.setMagnification(target, centeredAt: ptInDoc)
            } else {
                scaleFactor = target
            }
        } else {
            scaleFactor = target
        }
        onZoomScaleChanged?(scaleFactor)
    }

    func fitToPage() {
        configureZoomSupport()
        autoScales = true
        onZoomScaleChanged?(scaleFactor)
    }

    func fitToWidth() {
        configureZoomSupport()
        guard let page = currentPage else { return }
        let pageWidth = max(1, page.gerbeeDisplaySize.width)
        let visibleW = max(60, (pdfScrollView?.contentView.bounds.width ?? bounds.width) - 24)
        applyZoom(factor: visibleW / pageWidth)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isHandToolEnabled || isSpacePanning {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags
        if mods.contains(.command) || mods.contains(.option) {
            let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.012 : event.scrollingDeltaY * 0.14
            guard abs(rawDelta) > 0.0005 else { return }
            let multiplier = exp(min(max(rawDelta, -0.5), 0.5))
            applyZoom(factor: scaleFactor * multiplier, centeredAtWindowPoint: event.locationInWindow)
            return
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if isHandToolEnabled || isSpacePanning {
            performHandPan(with: event, isMiddleMouse: false)
            return
        }
        super.mouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            performHandPan(with: event, isMiddleMouse: true)
            return
        }
        super.otherMouseDown(with: event)
    }

    private func performHandPan(with initialEvent: NSEvent, isMiddleMouse: Bool) {
        guard let window, let sv = pdfScrollView else { return }
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        var lastWinPt = initialEvent.locationInWindow
        let clipView = sv.contentView
        let mask: NSEvent.EventTypeMask = isMiddleMouse ? [.otherMouseDragged, .otherMouseUp] : [.leftMouseDragged, .leftMouseUp]
        let upType: NSEvent.EventType = isMiddleMouse ? .otherMouseUp : .leftMouseUp

        while true {
            guard let next = window.nextEvent(
                matching: mask,
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else { break }
            if next.type == upType { break }

            let curWinPt = next.locationInWindow
            let p1 = clipView.convert(lastWinPt, from: nil)
            let p0 = clipView.convert(curWinPt, from: nil)
            lastWinPt = curWinPt

            var targetBounds = clipView.bounds
            targetBounds.origin.x -= (p0.x - p1.x)
            targetBounds.origin.y -= (p0.y - p1.y)
            let constrained = clipView.constrainBoundsRect(targetBounds)
            clipView.scroll(to: constrained.origin)
            sv.reflectScrolledClipView(clipView)
        }
    }

    private func handleKeyEvent(_ event: NSEvent) {
        guard event.keyCode == 49, let win = window, event.window === win else { return }
        if win.firstResponder is NSTextView || win.firstResponder is NSTextField {
            if isSpacePanning {
                isSpacePanning = false
                win.invalidateCursorRects(for: self)
            }
            return
        }
        let nextState = (event.type == .keyDown)
        if nextState != isSpacePanning {
            isSpacePanning = nextState
            win.invalidateCursorRects(for: self)
        }
    }

    func configureDropHandling() {
        unregisterDraggedTypesRecursively(in: self)
        registerForDraggedTypes([.fileURL])
    }

    private func unregisterDraggedTypesRecursively(in view: NSView) {
        view.unregisterDraggedTypes()
        for sub in view.subviews {
            unregisterDraggedTypesRecursively(in: sub)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeEventMonitor()
            setCornerState(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        removeEventMonitor()
    }

    private func removeEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func handlePointerEvent(_ event: NSEvent) {
        guard let win = window, event.window === win else {
            setCornerState(false)
            return
        }
        if event.type == .mouseExited {
            setCornerState(false)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else {
            setCornerState(false)
            return
        }
        let distFromBottom = isFlipped ? (bounds.height - pt.y) : pt.y
        let inside = pt.x >= 0 && pt.x <= 260 && distFromBottom >= 0 && distFromBottom <= 110
        setCornerState(inside)
    }

    private func setCornerState(_ inside: Bool) {
        guard inside != isInCorner else { return }
        isInCorner = inside
        onBottomLeftHoverChanged?(inside)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isInternalPageDrag(sender) { return [] }
        return hasExternalFileURLs(sender) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isInternalPageDrag(sender) { return [] }
        return hasExternalFileURLs(sender) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isInternalPageDrag(sender) { return false }
        let urls = (sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        let targetWindow = MainActor.assumeIsolated { self.documentState?.windowModel }
        Task { @MainActor in
            WorkspaceCoordinator.shared.openDocuments(urls, in: targetWindow)
        }
        return true
    }

    private func isInternalPageDrag(_ sender: NSDraggingInfo) -> Bool {
        if sender.draggingPasteboard.types?.contains(.gerbeePageDrag) == true { return true }
        return MainActor.assumeIsolated { self.documentState?.activeInternalDragPages != nil }
    }

    private func hasExternalFileURLs(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }
}

struct PDFViewWrapper: NSViewRepresentable {
    let doc: PDFDocument
    var liquidGlassTopInset: CGFloat = 0
    @EnvironmentObject var state: AppState
    @EnvironmentObject var env: AppEnvironment

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> GerbeePDFView {
        let view = GerbeePDFView()
        view.documentState = state
        state.pdfView = view
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        applyGlassChrome(to: view)
        view.document = doc
        view.configureDropHandling()
        view.isHandToolEnabled = state.isHandPanTool
        view.onBottomLeftHoverChanged = { [weak state = self.state] hovering in
            Task { @MainActor in
                state?.isHoveringBottomLeftCorner = hovering
            }
        }
        view.onZoomScaleChanged = { [weak state = self.state] scale in
            Task { @MainActor in
                state?.currentZoomScale = scale
            }
        }
        context.coordinator.pdfView = view
        state.notifications.addObserver(context.coordinator, selector: #selector(Coordinator.jump(_:)),
                                        name: .gerbeeJumpToPage, object: nil)
        state.notifications.addObserver(context.coordinator, selector: #selector(Coordinator.zoomCommand(_:)),
                                        name: .gerbeeZoomCommand, object: nil)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scaleChanged(_:)),
                                               name: .PDFViewScaleChanged, object: view)
        let initialPage = state.currentPageIndex
        if initialPage > 0, let page = doc.page(at: initialPage) {
            view.go(to: page)
        }
        context.coordinator.lastSyncedPage = initialPage
        context.coordinator.attachRichMediaOverlay(to: view, state: state)
        Task { @MainActor in
            state.currentZoomScale = view.scaleFactor
            state.flashPageSizeHUD()
        }
        return view
    }

    func updateNSView(_ nsView: GerbeePDFView, context: Context) {
        nsView.documentState = state
        state.pdfView = nsView
        context.coordinator.state = state
        context.coordinator.attachRichMediaOverlay(to: nsView, state: state)
        context.coordinator.state = state
        nsView.isHandToolEnabled = state.isHandPanTool
        nsView.applyDisplayMode(env.pdfDisplayMode)
        applyGlassChrome(to: nsView)
        if nsView.document !== doc {
            nsView.document = doc
            nsView.configureDropHandling()
            nsView.autoScales = true
            nsView.configureZoomSupport()
            let targetIdx = min(max(0, state.currentPageIndex), max(0, doc.pageCount - 1))
            if let page = doc.page(at: targetIdx) {
                nsView.go(to: page)
            }
            context.coordinator.lastSyncedPage = targetIdx
            Task { @MainActor in
                state.currentZoomScale = nsView.scaleFactor
                state.flashPageSizeHUD()
            }
        }
        // 仅当活动命中变化时才在 PDFView 中定位（避免任何视图刷新都在主线程重跑整本 findString）
        let hitKey = state.activeSearchHit.map { "\($0.pageIndex)-\($0.characterOffset)-\($0.occurrenceIndex)" } ?? ""
        if context.coordinator.lastHitKey != hitKey, let hit = state.activeSearchHit {
            context.coordinator.lastHitKey = hitKey
            context.coordinator.focus(hit: hit, in: nsView, doc: doc)
        } else if hitKey.isEmpty {
            context.coordinator.lastHitKey = ""
        }
        // 在缩略图栏按住 ⌘ / ⇧ 点击翻页时（不发送 jump 通知），
        // 同步把阅读区滚动到 state.currentPageIndex 对应页。
        if context.coordinator.lastSyncedPage != state.currentPageIndex {
            if context.coordinator.lastSyncedPage != nil {
                let targetIdx = min(max(0, state.currentPageIndex), max(0, doc.pageCount - 1))
                if let page = doc.page(at: targetIdx) {
                    nsView.go(to: page)
                }
            }
            context.coordinator.lastSyncedPage = state.currentPageIndex
        }
    }

    private func applyGlassChrome(to view: GerbeePDFView) {
        let isGlass = LiquidGlassEnvironmentState.shared.isActive(for: env.appearance) && liquidGlassTopInset > 0
        let targetBg: NSColor = isGlass ? .clear : .underPageBackgroundColor
        if view.backgroundColor != targetBg {
            view.backgroundColor = targetBg
        }
        if let scroll = view.subviews.compactMap({ $0 as? NSScrollView }).first {
            scroll.drawsBackground = !isGlass
            if isGlass {
                scroll.automaticallyAdjustsContentInsets = false
                let desired = NSEdgeInsets(top: liquidGlassTopInset, left: 0, bottom: 20, right: 0)
                if abs(scroll.contentInsets.top - desired.top) > 0.5 {
                    scroll.contentInsets = desired
                    scroll.scrollerInsets = NSEdgeInsets(top: liquidGlassTopInset, left: 0, bottom: 0, right: 0)
                }
            } else {
                scroll.automaticallyAdjustsContentInsets = true
                if scroll.contentInsets.top != 0 {
                    scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
                    scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
                }
            }
        }
    }

    static func dismantleNSView(_ nsView: GerbeePDFView, coordinator: Coordinator) {
        coordinator.teardownRichMediaOverlay()
        coordinator.state.notifications.removeObserver(coordinator)
        NotificationCenter.default.removeObserver(coordinator)
        if coordinator.state.pdfView === nsView { coordinator.state.pdfView = nil }
        nsView.onBottomLeftHoverChanged = nil
        nsView.onZoomScaleChanged = nil
    }

    final class Coordinator: NSObject {
        weak var pdfView: GerbeePDFView?
        var richMediaOverlay: RichMediaReaderOverlayView?
        var frameObserver: NSObjectProtocol?
        var state: AppState
        /// 最近一次同步到 PDFView 的页码（用来捕捉「只改 state.currentPageIndex、未发 jump 通知」的翻页）。
        var lastSyncedPage: Int?
        var lastHitKey: String = ""
        init(state: AppState) { self.state = state }

        deinit {
            if let obs = frameObserver { NotificationCenter.default.removeObserver(obs) }
        }

        @MainActor
        func teardownRichMediaOverlay() {
            if let obs = frameObserver {
                NotificationCenter.default.removeObserver(obs)
                frameObserver = nil
            }
            richMediaOverlay?.teardown()
            richMediaOverlay = nil
        }

        @MainActor
        func attachRichMediaOverlay(to view: GerbeePDFView, state: AppState) {
            self.state = state
            self.pdfView = view
            let applyFrame = { [weak view] (ov: RichMediaReaderOverlayView) in
                guard let view, let parent = view.superview else { return }
                let f = view.convert(view.bounds, to: parent)
                if ov.frame != f { ov.frame = f }
            }
            if richMediaOverlay == nil || richMediaOverlay?.superview !== view.superview {
                if let old = richMediaOverlay {
                    old.teardown()
                    richMediaOverlay = nil
                }
                let ov = RichMediaReaderOverlayView(frame: .zero)
                ov.bind(pdfView: view, state: state)
                if let parent = view.superview {
                    parent.addSubview(ov, positioned: .above, relativeTo: view)
                } else {
                    DispatchQueue.main.async { [weak self, weak view, weak ov] in
                        guard let self, let view, let ov, let parent = view.superview, self.richMediaOverlay === ov else { return }
                        ov.frame = view.convert(view.bounds, to: parent)
                        parent.addSubview(ov, positioned: .above, relativeTo: view)
                        ov.refresh()
                    }
                }
                richMediaOverlay = ov
            }
            if let ov = richMediaOverlay {
                ov.bind(pdfView: view, state: state)
                applyFrame(ov)
                if frameObserver == nil {
                    view.postsFrameChangedNotifications = true
                    frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak ov, weak view] _ in
                        Task { @MainActor in
                            guard let ov, let view, let parent = view.superview else { return }
                            ov.frame = view.convert(view.bounds, to: parent)
                            ov.refresh()
                        }
                    }
                }
                ov.refresh()
            }
        }

        @objc func jump(_ note: Notification) {
            guard let idx = note.object as? Int, let page = pdfView?.document?.page(at: idx) else { return }
            pdfView?.go(to: page)
            lastSyncedPage = idx
        }

        @objc func zoomCommand(_ note: Notification) {
            guard let view = pdfView, let cmd = note.object as? AppState.ZoomCommand else { return }
            Task { @MainActor in
                switch cmd {
                case .zoomIn:
                    view.applyZoom(factor: view.scaleFactor * 1.25)
                case .zoomOut:
                    view.applyZoom(factor: view.scaleFactor / 1.25)
                case .actualSize:
                    view.applyZoom(factor: 1.0)
                case .fitPage:
                    view.fitToPage()
                case .fitWidth:
                    view.fitToWidth()
                case .setScale(let s):
                    view.applyZoom(factor: s)
                }
            }
        }

        @objc func pageChanged(_ note: Notification) {
            guard let page = pdfView?.currentPage, let doc = pdfView?.document else { return }
            let idx = doc.index(for: page)
            let scale = pdfView?.scaleFactor ?? 1.0
            lastSyncedPage = idx
            Task { @MainActor in
                state.currentZoomScale = scale
                if state.currentPageIndex != idx {
                    state.currentPageIndex = idx
                    state.flashPageSizeHUD()
                }
            }
        }

        @objc func scaleChanged(_ note: Notification) {
            guard let scale = pdfView?.scaleFactor else { return }
            Task { @MainActor in
                state.currentZoomScale = scale
            }
        }

        /// 定位到指定搜索命中：直接用 SearchHit 记录的单页 UTF-16 范围构造选区（O(1)），
        /// 不在主线程重跑整本 findString；范围构造失败时只在命中页内兜底重定位。
        func focus(hit: SearchHit, in view: PDFView, doc: PDFDocument) {
            guard let page = doc.page(at: hit.pageIndex) else { return }
            if let sel = PDFDocumentService.selection(for: hit, in: doc) {
                view.setCurrentSelection(sel, animate: true)
            }
            if let first = hit.bounds.first {
                view.go(to: first, on: page)
            } else {
                view.go(to: page)
            }
            Task { @MainActor in
                if state.currentPageIndex != hit.pageIndex { state.currentPageIndex = hit.pageIndex }
            }
        }
    }
}

// MARK: - 页面组织操作（接入会话暂存 + ⌘Z 撤销栈）

enum PageOrganizer {
    /// 把外部文件（PDF / 图片）插入到当前文档的指定位置（0-based，等于页数时追加到末尾）。
    /// 走「会话暂存 + ⌘Z 撤销」流程，与拖拽重排 / 删页 / 旋转保持一致。
    @MainActor
    static func insertExternalFiles(_ files: [URL], at insertIndex: Int, state: AppState) {
        guard let url = state.documentURL, let doc = state.document, !files.isEmpty else { return }
        let total = doc.pageCount
        let pos = min(max(0, insertIndex), total)
        let password = state.currentPassword
        let sources = files
        var insertedCount = 0
        for f in sources {
            if ImageSupport.isSupportedImage(f) {
                let pc = ImageSupport.pageCount(of: f)
                guard pc > 0 else {
                    state.errorMessage = "无法解码要插入的图片：\(f.lastPathComponent)"
                    return
                }
                insertedCount += pc
            } else if let sum = try? PDFDocumentService.summary(url: f), sum.pageCount > 0 {
                insertedCount += sum.pageCount
            } else {
                state.errorMessage = "无法读取要插入的文件：\(f.lastPathComponent)"
                return
            }
        }
        guard insertedCount > 0 else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "insert")
        let count = insertedCount
        state.runTask("正在插入 \(count) 页…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "插入 \(count) 页",
                    keepingPage: pos,
                    selectedPages: [],
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFDocumentService.insertPages(baseURL: url, insertIndex: pos, sources: sources,
                                               outputURL: out, password: password, progress: progress)
            return "已插入 \(count) 页到第 \(pos + 1) 页位置（⌘Z 撤销，⌘S 保存）"
        }
    }

    @MainActor
    static func reorderMultiple(moving: [Int], insertSlot: Int, state: AppState) {
        guard let url = state.documentURL, let doc = state.document else { return }
        let total = doc.pageCount
        guard total > 1 else { return }
        let newOrder = PDFDocumentService.reorderedOrder(totalCount: total, moving: moving, insertSlot: insertSlot)
        guard newOrder != Array(0..<total) else { return }

        let newSelection: Set<Int> = Set(state.selectedPages.compactMap { oldIdx in
            newOrder.firstIndex(of: oldIdx)
        })
        let focusOld = moving.sorted().first ?? 0
        let destinationIndex = newOrder.firstIndex(of: focusOld) ?? 0
        let out = state.makeWorkingSnapshotURL(prefix: "reorder")
        let password = state.currentPassword
        let movedCount = Set(moving.filter { $0 >= 0 && $0 < total }).count
        state.runTask("正在调整页面顺序…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: movedCount > 1 ? "移动 \(movedCount) 页" : "调整页面顺序",
                    keepingPage: destinationIndex,
                    selectedPages: newSelection,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFDocumentService.reorder(url: url, newOrder: newOrder, outputURL: out, password: password)
            progress(1)
            if movedCount > 1 {
                return "已移动 \(movedCount) 页（⌘Z 撤销，⌘S 保存）"
            }
            return "已将第 \(focusOld + 1) 页移动到第 \(destinationIndex + 1) 页（⌘Z 撤销，⌘S 保存）"
        }
    }

    @MainActor
    static func reorder(from sourceIndex: Int, to destinationIndex: Int, state: AppState) {
        guard let url = state.documentURL, let doc = state.document else { return }
        let total = doc.pageCount
        guard total > 1,
              sourceIndex >= 0, sourceIndex < total,
              destinationIndex >= 0, destinationIndex < total,
              sourceIndex != destinationIndex else { return }

        var newOrder = Array(0..<total)
        let moved = newOrder.remove(at: sourceIndex)
        newOrder.insert(moved, at: destinationIndex)

        // 把原选中集合映射到重排后的新页码
        let newSelection: Set<Int> = Set(state.selectedPages.compactMap { oldIdx in
            newOrder.firstIndex(of: oldIdx)
        })

        let out = state.makeWorkingSnapshotURL(prefix: "reorder")
        let password = state.currentPassword
        let orderCopy = newOrder
        state.runTask("正在调整页面顺序…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "调整页面顺序",
                    keepingPage: destinationIndex,
                    selectedPages: newSelection,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFDocumentService.reorder(url: url, newOrder: orderCopy, outputURL: out, password: password)
            progress(1)
            return "已将第 \(sourceIndex + 1) 页移动到第 \(destinationIndex + 1) 页（⌘Z 撤销，⌘S 保存）"
        }
    }

    @MainActor
    static func delete(pages: [Int], state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "delete")
        let page = state.currentPageIndex
        let password = state.currentPassword
        let count = pages.count
        state.runTask("正在删除页面…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "删除 \(count) 页",
                    keepingPage: page,
                    selectedPages: [],
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFDocumentService.deletePages(url: url, pageIndices: pages, outputURL: out, password: password)
            progress(1)
            return "已删除 \(count) 页（⌘Z 撤销，⌘S 保存）"
        }
    }

    @MainActor
    static func rotate(pages: [Int], degrees: Int, state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "rotate")
        let page = state.currentPageIndex
        let prevSelection = state.selectedPages
        let password = state.currentPassword
        let count = pages.count
        state.runTask("正在旋转页面…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "旋转 \(count) 页",
                    keepingPage: page,
                    selectedPages: prevSelection,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFDocumentService.rotatePages(url: url, pageIndices: pages, rotation: degrees, outputURL: out, password: password)
            progress(1)
            return "已旋转 \(count) 页（⌘Z 撤销，⌘S 保存）"
        }
    }

    @MainActor
    static func extract(pages: [Int], state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let anchor = state.outputAnchorURL ?? url
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = anchor.deletingLastPathComponent()
        panel.nameFieldStringValue = anchor.deletingPathExtension().lastPathComponent + "-提取.pdf"
        panel.message = "选择提取页面的保存位置"
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let password = state.currentPassword
        let count = pages.count
        state.runTask("正在提取页面…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "提取 \(count) 页",
                    keepingPage: 0,
                    keepSaveTarget: false,
                    markUnsaved: false
                )
            }
        }) { progress in
            try PDFDocumentService.extractPages(url: url, pageIndices: pages, outputURL: out, password: password)
            progress(1)
            return "已提取 \(count) 页到 \(out.lastPathComponent)"
        }
    }
}

enum OutputNaming {
    static func uniqueURL(basedOn url: URL, suffix: String, ext: String = "pdf", directory: URL? = nil) -> URL {
        let dir = directory ?? url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + suffix
        var candidate = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// 不冲突的输出目录（name → name-2 → name-3 …）。Finder 右键「导出图片」/「拆分 PDF」等批量输出用，
    /// 重复执行不会与上一次的结果混在同一目录（目录内单张图片的防重名由导出引擎逐文件处理）。
    static func uniqueDirectory(in dir: URL, name: String) -> URL {
        var candidate = dir.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }
}

extension Notification.Name {
    static let gerbeeJumpToPage = Notification.Name("com.gerbee.GerbeePDF.jumpToPage")
    static let gerbeeOpenImportSheet = Notification.Name("com.gerbee.GerbeePDF.openImportSheet")
    static let gerbeeBookmarksChanged = Notification.Name("com.gerbee.GerbeePDF.bookmarksChanged")
    static let gerbeeDisplayModeChanged = Notification.Name("com.gerbee.GerbeePDF.displayModeChanged")
    static let gerbeeZoomCommand = Notification.Name("com.gerbee.GerbeePDF.zoomCommand")
    static let gerbeeRichMediaRequestSave = Notification.Name("com.gerbee.GerbeePDF.richMediaRequestSave")
    static let gerbeeRichMediaButtonPlayRequest = Notification.Name("com.gerbee.GerbeePDF.richMediaButtonPlayRequest")
}

// MARK: - 从 Finder 扩展接收请求

enum FinderRequestBridge {
    private static var started = false
    /// 最近已处理的请求 ID 去重表（三通道并发到达时只执行一次）
    private static var processedIDs: [String] = []
    private static let processedLimit = 64

    private static func markProcessed(_ id: String?) {
        guard let id, !id.isEmpty else { return }
        if processedIDs.contains(id) { return }
        processedIDs.append(id)
        if processedIDs.count > processedLimit { processedIDs.removeFirst(processedIDs.count - processedLimit) }
    }

    private static func isProcessed(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return processedIDs.contains(id)
    }

    @MainActor
    static func start() {
        guard !started else { return }
        started = true
        DistributedNotificationCenter.default().addObserver(forName: GerbeeShared.distributedNotification,
                                                             object: nil, queue: .main) { note in
            let id = note.object as? String
            Task { @MainActor in handlePending(triggerID: id) }
        }
        // 启动时处理残留请求
        Task { @MainActor in handlePending() }
    }

    @MainActor
    static func handle(url: URL) {
        guard let parsed = GerbeeShared.URLScheme.parseWithID(url) else { return }
        if isProcessed(parsed.id) { return }
        markProcessed(parsed.id)
        // 清理同 ID 的磁盘 JSON 与其它通道重复投递
        if let id = parsed.id, !id.isEmpty {
            GerbeeShared.removeRequest(id: id)
        } else {
            // 旧版扩展不带 id：按动作+路径去重
            let key = "legacy-\(parsed.action.rawValue)-\(parsed.paths.joined(separator: "|"))"
            if isProcessed(key) { return }
            markProcessed(key)
        }
        execute(action: parsed.action, paths: parsed.paths)
    }

    @MainActor
    static func handlePending(triggerID: String? = nil) {
        // 按创建时间顺序处理所有未去重请求（队列中的多个请求不丢弃）；同 ID 仅执行一次
        let requests = GerbeeShared.drainRequests()
        for req in requests {
            if isProcessed(req.id) { continue }
            markProcessed(req.id)
            execute(action: req.action, paths: req.urls)
        }
        _ = triggerID
    }

    @MainActor
    static func execute(action: GerbeeShared.Request.Action, paths: [String]) {
        let urls = paths.compactMap { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        AppDelegate.restoreMainWindowIfNeeded()
        let window = WorkspaceCoordinator.shared.keyWindowModel
        // 直接打开文件不先建空白占位标签（M-13）
        if action == .open {
            WorkspaceCoordinator.shared.openDocuments(urls, in: window)
            AppDelegate.restoreMainWindowIfNeeded()
            return
        }
        // 外部批量请求需要一个承载任务/面板的文档状态：优先当前活动标签，其次临时新建一个占位标签，完成后若仍空白自动移除
        var tempHostTab: DocumentTab?
        let state: AppState = {
            if let active = window.activeState { return active }
            let fresh = AppState()
            let tab = DocumentTab(state: fresh)
            window.append(tab, activate: true)
            tempHostTab = tab
            return fresh
        }()
        let cleanupTempHostIfUnused: @MainActor () -> Void = {
            guard let host = tempHostTab else { return }
            if host.state.document == nil && !host.state.needsPassword {
                window.remove(host)
            }
        }
        switch action {
        case .open:
            break
        case .quickMerge:
            let out = OutputNaming.uniqueURL(basedOn: urls[0], suffix: "-合并", directory: urls[0].deletingLastPathComponent())
            state.runTask("正在合并 \(urls.count) 个文件…", onSuccess: { _ in
                Task { @MainActor in
                    state.openInNewTab(url: out)
                    cleanupTempHostIfUnused()
                }
            }) { progress in
                try PDFDocumentService.merge(inputs: urls, outputURL: out, progress: progress)
                return "已合并为 \(out.lastPathComponent)"
            }
        case .compress:
            // 多选时逐个压缩，结果各开一个标签
            let targets = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            let inputs = targets.isEmpty ? [urls[0]] : targets
            let outs = inputs.map { OutputNaming.uniqueURL(basedOn: $0, suffix: "-压缩") }
            state.runTask("正在压缩 \(inputs.count) 个 PDF…", onSuccess: { _ in
                Task { @MainActor in
                    for out in outs { state.openInNewTab(url: out) }
                    cleanupTempHostIfUnused()
                }
            }) { progress in
                var savedTotal: Int64 = 0
                var lastResult: CompressionResult?
                for (i, input) in inputs.enumerated() {
                    let r = try PDFCompressor.compress(.init(inputURL: input, outputURL: outs[i], preset: .balanced)) { p in
                        progress((Double(i) + p) / Double(inputs.count))
                    }
                    savedTotal += r.savedBytes
                    lastResult = r
                }
                if inputs.count == 1, let r = lastResult {
                    return "压缩完成：\(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.0f", r.savedPercent))%）"
                }
                return "已压缩 \(inputs.count) 个 PDF（共节省 \(PDFCompressor.formatBytes(savedTotal))）"
            }
        case .renameBatch:
            // 打开批量重命名面板并预填所选 PDF（Finder 右键「按内容批量重命名…」）
            state.pendingRenameURLs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            state.showRenameSheet = true

        case .exportImages:
            // 多选时逐个导出到各自 <文件名>-图片 目录
            let targets = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            let inputs = targets.isEmpty ? [urls[0]] : targets
            let dirs = inputs.map {
                OutputNaming.uniqueDirectory(in: $0.deletingLastPathComponent(),
                                             name: $0.deletingPathExtension().lastPathComponent + "-图片")
            }
            state.runTask("正在导出 \(inputs.count) 个 PDF 的图片…", onSuccess: { _ in
                if let first = dirs.first { NSWorkspace.shared.open(first) }
            }) { progress in
                var total = 0
                for (i, input) in inputs.enumerated() {
                    let results = try PDFDocumentService.exportImages(
                        url: input,
                        options: .init(outputDirectory: dirs[i], dpi: 150, format: .png),
                        progress: { p in progress((Double(i) + p) / Double(inputs.count)) })
                    total += results.count
                }
                if dirs.count == 1 {
                    return "已导出 \(total) 张图片到 \(dirs[0].lastPathComponent)"
                }
                return "已导出 \(total) 张图片到 \(dirs.count) 个文件夹"
            }
        }
    }
}


/// 处理来自系统“打开方式 / 拖到 Dock / open -a 文件 / 访达扩展”的文件打开请求。
/// #30：每个文件各开一个标签（不再自动进入合并面板）；合并仍走显式「合并」按钮/面板。
enum OpenExternalFiles {
    @MainActor
    static func open(_ urls: [URL], state: AppState) {
        guard !urls.isEmpty else { return }
        DispatchQueue.main.async {
            WorkspaceCoordinator.shared.openDocuments(urls, in: state.windowModel)
        }
    }
}

/// 多文件合并入口（拖放 / 访达多选 / open -a 多文件）的预处理：PDF 与图片原样保留，
/// Word/HTML/Markdown/RTF/文本先转成临时 PDF，其它不支持的文件跳过并提示，
/// 避免 `PDFDocumentService.merge` 报「无法打开 PDF：xxx.md」。
enum MergeInputPreparation {
    /// 后台转换结果回传主线程用的线程安全容器
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var converted: [URL: URL] = [:]
        private var failed: [String] = []
        func record(src: URL, out: URL) { lock.lock(); converted[src] = out; lock.unlock() }
        func recordFailure(_ name: String) { lock.lock(); failed.append(name); lock.unlock() }
        func take() -> ([URL: URL], [String]) { lock.lock(); defer { lock.unlock() }; return (converted, failed) }
    }

    /// 整理完成后写入 `state.pendingMergeFiles` 并打开合并面板：
    /// 面板首次出现由 onAppear 读取，已打开时由 onChange 追加。
    @MainActor
    static func prepare(_ urls: [URL], state: AppState) {
        if state.pendingMergeSourceURL == nil, let firstSource = urls.first {
            state.pendingMergeSourceURL = firstSource
        }
        // 分类结果为局部常量：后台闭包只捕获 let，避免 captured var 跨并发域读写
        let (direct, toConvert, skipped): (Set<URL>, [URL], [String]) = {
            var direct: Set<URL> = []
            var toConvert: [URL] = []
            var skipped: [String] = []
            for url in urls {
                if url.pathExtension.lowercased() == "pdf" || ImageSupport.isSupportedImage(url) {
                    direct.insert(url)
                } else if PDFImportService.isSupported(url) {
                    toConvert.append(url)
                } else {
                    skipped.append(url.lastPathComponent)
                }
            }
            return (direct, toConvert, skipped)
        }()
        guard !toConvert.isEmpty else {
            deliver(urls.filter { direct.contains($0) }, skipped: skipped, state: state)
            return
        }
        let box = Box()
        state.runTask("正在把 \(toConvert.count) 个文档转换为 PDF…", onSuccess: { _ in
            let (converted, failed) = box.take()
            // 保持拖入时的原始顺序
            let ordered = urls.compactMap { converted[$0] ?? (direct.contains($0) ? $0 : nil) }
            deliver(ordered, skipped: skipped + failed, state: state)
        }) { progress in
            for (i, src) in toConvert.enumerated() {
                // 每个文件放在独立临时子目录，文件名保留原名（合并面板里显示为「原名.pdf」）
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("gerbee-merge-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let out = dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent + ".pdf")
                do {
                    _ = try PDFImportService.importToPDF(
                        inputURL: src,
                        outputURL: out,
                        options: PDFImportService.Options(useLibreOffice: true)
                    )
                    box.record(src: src, out: out)
                } catch {
                    box.recordFailure(src.lastPathComponent)
                }
                progress(Double(i + 1) / Double(toConvert.count))
            }
            return "文档转换完成"
        }
    }

    @MainActor
    private static func deliver(_ ordered: [URL], skipped: [String], state: AppState) {
        guard !ordered.isEmpty else {
            state.errorMessage = "没有可合并的文件：仅支持 PDF、JPG、PNG，以及可转换为 PDF 的 Word、HTML、Markdown、RTF、TXT。"
                + (skipped.isEmpty ? "" : " 已跳过：\(skipped.joined(separator: "、"))")
            return
        }
        state.pendingMergeFiles.append(contentsOf: ordered)
        state.showMergeSheet = true
        if !skipped.isEmpty {
            state.toast = "已跳过无法合并或转换失败的文件：\(skipped.joined(separator: "、"))"
        }
    }
}

/// 拖放回调解析：按拖入顺序还原文件 URL（兼容 Data / URL / String 三种 loadItem 返回形态）。
enum DropLoader {
    static func loadURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var slots: [Int: URL] = [:]
        for (i, p) in providers.enumerated() {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = extractURL(from: item) {
                    lock.lock(); slots[i] = url; lock.unlock()
                    group.leave()
                } else if p.canLoadObject(ofClass: URL.self) {
                    _ = p.loadObject(ofClass: URL.self) { obj, _ in
                        if let url = obj {
                            lock.lock(); slots[i] = url; lock.unlock()
                        }
                        group.leave()
                    }
                } else {
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            let ordered = slots.keys.sorted().compactMap { slots[$0] }
            Task { @MainActor in completion(ordered) }
        }
    }

    private static func extractURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL { return url }
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        if let str = item as? String {
            return URL(string: str) ?? URL(fileURLWithPath: str)
        }
        return nil
    }
}
