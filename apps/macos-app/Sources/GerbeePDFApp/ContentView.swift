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
    /// Finder “打开方式”、拖到 Dock、`open -a GerbeePDF file` 都会走这里。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        OpenExternalFiles.open(urls, state: AppState.shared)
        application.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 点击 / 重新激活时：把最小化或隐藏的窗口恢复出来；
        // 没有任何窗口时交给 SwiftUI 的 WindowGroup 重新创建窗口。
        sender.activate(ignoringOtherApps: true)
        guard !sender.windows.isEmpty else { return true }
        for window in sender.windows where window.canBecomeKey {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

@main
struct GerbeePDFApp: App {
    @StateObject private var state = AppState.shared
    @StateObject private var updater = UpdateChecker()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(updater)
                .frame(minWidth: 1080, minHeight: 700)
                .background(WindowAccessor { window in
                    // 窗口重新出现/恢复时把窗口拉回可见屏幕范围，避免 App 像“没弹出来”
                    window.centerIfOffscreen()
                })
                .onOpenURL { url in
                    // 系统“打开方式 / 拖到 Dock / open -a 带文件”会走 onOpenURL（file://）；
                    // gerbeepdf:// 来自 Finder 扩展；两者都在这里分发。
                    if url.isFileURL {
                        OpenExternalFiles.open([url], state: state)
                    } else {
                        FinderRequestBridge.handle(url: url)
                    }
                }
                .onAppear { FinderRequestBridge.start() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开…") { OpenPanel.openDocument(state: state) }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存") { state.saveDocument() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(state.document == nil)
                Button("另存为…") { state.saveDocumentAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(state.document == nil)
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updater.check() }
            }
            CommandGroup(replacing: .printItem) {
                Button("打印…") { PrintService.Console.shared.printCurrentDocument(nil) }
                    .keyboardShortcut("p", modifiers: .command)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("导入文档并转为 PDF…") {
                    if state.document != nil { state.showImportSheet = true }
                    else { NotificationCenter.default.post(name: .gerbeeOpenImportSheet, object: nil) }
                }
                Button("批量工作流…") { state.showWorkflowSheet = true }
                Button("对比两个 PDF…") { state.showCompareSheet = true }
                Button("修复 PDF…") { state.showRepairSheet = true }
            }
        }
        Settings {
            SettingsView()
                .environmentObject(state)
                .environmentObject(updater)
                .frame(width: 560, height: 460)
        }
    }
}

// MARK: - 主内容

/// 拿到 SwiftUI 宿主窗口，便于修正窗口位置/在 Dock 点击恢复时确保窗口可见。
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.centerIfOffscreen()
                onWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                window.centerIfOffscreen()
                onWindow(window)
            }
        }
    }
}

extension NSWindow {
    /// 若窗口完全不在任何屏幕可见范围内（或尺寸异常），把它挪回主屏并给一个合理尺寸。
    func centerIfOffscreen() {
        let visible = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
        guard let visible else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? visible
        let isOffscreen = !screenFrame.intersects(frame.insetBy(dx: 4, dy: 4))
        let suspiciouslySmall = frame.width < 300 || frame.height < 200
        if isOffscreen || suspiciouslySmall {
            let size = suspiciouslySmall ? NSSize(width: 1080, height: 720) : frame.size
            let origin = NSPoint(x: screenFrame.midX - size.width / 2, y: screenFrame.midY - size.height / 2)
            setFrame(NSRect(origin: origin, size: size), display: true)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var updater: UpdateChecker

    var body: some View {
        ZStack {
            if state.document != nil {
                MainWorkspace()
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
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .shadow(radius: 20)
            }
        }
        .toolbar { toolbarContent }
        .onReceive(NotificationCenter.default.publisher(for: .gerbeeOpenImportSheet)) { _ in
            state.showImportSheet = true
        }
        .sheet(isPresented: $state.showAbout) { AboutView().environmentObject(updater) }
        .sheet(isPresented: $state.showSettings) { SettingsView().environmentObject(state).environmentObject(updater) }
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
        .sheet(isPresented: $state.showFinderGuide) { FinderGuideSheet() }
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

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { OpenPanel.openDocument(state: state) } label: { Label("打开", systemImage: "folder") }
                .help("打开 PDF / 图片")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { state.showMergeSheet = true } label: { Label("合并", systemImage: "square.stack.3d.up") }
                .help("合并多个 PDF/图片")
            Button { state.showSplitSheet = true } label: { Label("拆分", systemImage: "scissors") }
                .disabled(state.document == nil).help("拆分 PDF")
            Button { state.showExportImagesSheet = true } label: { Label("导出图片", systemImage: "photo.on.rectangle") }
                .disabled(state.document == nil).help("导出页面为 PNG/JPG")
            Button { state.showCompressSheet = true } label: { Label("压缩", systemImage: "arrow.down.right.and.arrow.up.left") }
                .disabled(state.document == nil).help("压缩 PDF 体积")
            Button { state.showPrintSheet = true } label: { Label("打印", systemImage: "printer") }
                .help("打印当前 PDF（⌘P）")
            Button { state.showFinderGuide = true } label: { Label("右键菜单", systemImage: "contextualmenu.and.cursorarrow") }
                .help("Finder 右键菜单与系统扩展")
            Spacer()
            Button { state.showAbout = true } label: { Label("关于", systemImage: "info.circle") }
        }
    }
}

// MARK: - 空状态

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 74, weight: .light))
                .foregroundStyle(.tint)
            Text("GerbeePDF").font(.largeTitle.bold())
            Text("本地离线 PDF 工作台 · 查看 / 组织 / 压缩 / 导出")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("打开 PDF 或图片…") { OpenPanel.openDocument(state: state) }
                    .buttonStyle(.borderedProminent)
                Button("合并多个文件…") { state.showMergeSheet = true }
            }
            Text("也支持把 PDF / JPG / PNG 拖到这里，或从访达右键菜单选择 GerbeePDF")
                .font(.footnote).foregroundStyle(.tertiary)
            if let err = state.openError {
                Text(err).foregroundStyle(.red).font(.callout)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        for p in providers {
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async {
                    if ImageSupport.isSupportedImage(url) {
                        // 图片先转成临时 PDF 或提示；这里直接作为一页 PDF 打开会丢，转换后打开
                        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".pdf")
                        try? PDFPageBuilder.writeImagePDF(images: [url], outputURL: tmp)
                        state.open(url: tmp)
                    } else {
                        state.open(url: url)
                    }
                }
            }
        }
    }
}

struct ToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 8)
    }
}

// MARK: - 打开面板

enum OpenPanel {
    @MainActor
    static func openDocument(state: AppState) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "选择 PDF 或图片文件"
        if panel.runModal() == .OK, let url = panel.url {
            if ImageSupport.isSupportedImage(url) {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".pdf")
                try? PDFPageBuilder.writeImagePDF(images: [url], outputURL: tmp)
                state.open(url: tmp)
            } else {
                state.open(url: url)
            }
        }
    }
}

// MARK: - 主工作区

struct MainWorkspace: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if state.needsPassword {
                    PasswordPromptView()
                } else if let doc = state.document {
                    VStack(spacing: 0) {
                        DocumentHeaderBar()
                        Divider()
                        PDFViewWrapper(doc: doc)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .searchable(text: $state.searchQuery, placement: .toolbar, prompt: "搜索文档内容")
        .onSubmit(of: .search) { state.performSearch() }
        .onChange(of: state.searchQuery) { _, _ in state.performSearch() }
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
                Button("取消") { state.closeDocument() }
                Button("解锁") { state.submitPassword() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(40)
    }
}

struct DocumentHeaderBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.documentURL?.lastPathComponent ?? "未命名")
                    .font(.headline).lineLimit(1)
                if let s = state.summary {
                    Text("\(s.pageCount) 页 · \(PDFCompressor.formatBytes(s.fileSizeBytes))" + (s.title.map { " · \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if !state.searchHits.isEmpty || !state.searchQuery.isEmpty {
                Text("\(state.searchHits.count) 处匹配").font(.caption).foregroundStyle(.secondary)
            }
            Picker("视图", selection: Binding(get: { state.isSelectionMode }, set: { state.isSelectionMode = $0 })) {
                Label("阅读", systemImage: "doc.text").tag(false)
                Label("组织", systemImage: "square.grid.2x2").tag(true)
            }.pickerStyle(.segmented).frame(width: 160)
            Button { state.showAnnotationPanel = true } label: { Label("批注", systemImage: "highlighter") }
            Button { state.showMetadataSheet = true } label: { Label("更多", systemImage: "ellipsis.circle") }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

// MARK: - 侧边栏（缩略图虚拟滚动）

struct SidebarView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if state.isSelectionMode {
                HStack {
                    Button("全选") { state.selectAllPages() }
                    Button("清空") { state.clearSelection() }
                    Spacer()
                    Text("已选 \(state.selectedPages.count) 页").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 8).padding(.vertical, 6)
                Divider()
            }
            if let doc = state.document {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(state.pageOrder.enumerated()), id: \.offset) { orderIndex, pageIndex in
                                ThumbnailCell(pageIndex: pageIndex, doc: doc)
                                    .id(pageIndex)
                                    .onTapGesture {
                                        if state.isSelectionMode {
                                            state.toggleSelection(pageIndex)
                                        } else {
                                            state.currentPageIndex = pageIndex
                                            NotificationCenter.default.post(name: .gerbeeJumpToPage, object: pageIndex)
                                        }
                                    }
                                    .contextMenu {
                                        Button("跳转到此页") {
                                            state.currentPageIndex = pageIndex
                                            NotificationCenter.default.post(name: .gerbeeJumpToPage, object: pageIndex)
                                        }
                                        Button("选中该页") { state.selectedPages = [pageIndex] }
                                        Button("删除此页", role: .destructive) { PageOrganizer.delete(pages: [pageIndex], state: state) }
                                        Button("旋转 90°") { PageOrganizer.rotate(pages: [pageIndex], degrees: 90, state: state) }
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: state.currentPageIndex) { _, new in
                        withAnimation { proxy.scrollTo(new, anchor: .center) }
                    }
                }
            } else {
                Text("未打开文档").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct ThumbnailCell: View {
    let pageIndex: Int
    let doc: PDFDocument
    @EnvironmentObject var state: AppState
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 190, maxHeight: 200)
                            .background(Color.white)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .frame(width: 190, height: 200)
                            .overlay(ProgressView())
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(selectionBorderColor, lineWidth: borderWidth)
                )
                if state.isSelectionMode {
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
        .task(id: pageIndex) { await loadThumbnail() }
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

// MARK: - PDFView 包装

struct PDFViewWrapper: NSViewRepresentable {
    let doc: PDFDocument
    @EnvironmentObject var state: AppState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        PrintService.Console.shared.currentPDFView = view
        PrintService.Console.shared.currentDocumentURL = state.documentURL
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor.windowBackgroundColor
        view.document = doc
        context.coordinator.pdfView = view
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.jump(_:)),
                                               name: .gerbeeJumpToPage, object: nil)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        PrintService.Console.shared.currentPDFView = nsView
        PrintService.Console.shared.currentDocumentURL = state.documentURL
        if nsView.document !== doc { nsView.document = doc }
        if let hit = state.activeSearchHit, let page = doc.page(at: hit.pageIndex) {
            if let sel = doc.findString(state.searchQuery, withOptions: [.caseInsensitive]).first(where: { $0.pages.first == page }) {
                nsView.setCurrentSelection(sel, animate: true)
                if let first = hit.bounds.first {
                    nsView.go(to: first, on: page)
                }
            }
        }
    }

    final class Coordinator: NSObject {
        weak var pdfView: PDFView?
        let state: AppState
        init(state: AppState) { self.state = state }

        @objc func jump(_ note: Notification) {
            guard let idx = note.object as? Int, let page = pdfView?.document?.page(at: idx) else { return }
            pdfView?.go(to: page)
        }

        @objc func pageChanged(_ note: Notification) {
            guard let page = pdfView?.currentPage, let doc = pdfView?.document else { return }
            let idx = doc.index(for: page)
            Task { @MainActor in
                if state.currentPageIndex != idx { state.currentPageIndex = idx }
            }
        }
    }
}

// MARK: - 页面组织操作

enum PageOrganizer {
    /// 输出后自动打开新文件并保持当前页位置。
    @MainActor
    private static func reopen(_ out: URL, keepingPage page: Int, state: AppState) {
        Task { @MainActor in
            state.open(url: out)
            if let doc = state.document, doc.pageCount > 0 {
                state.currentPageIndex = min(max(0, page), doc.pageCount - 1)
                NotificationCenter.default.post(name: .gerbeeJumpToPage, object: state.currentPageIndex)
            }
        }
    }

    @MainActor
    static func delete(pages: [Int], state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-已删页")
        let page = state.currentPageIndex
        state.runTask("正在删除页面…", onSuccess: { _ in
            reopen(out, keepingPage: page, state: state)
        }) { progress in
            try PDFDocumentService.deletePages(url: url, pageIndices: pages, outputURL: out)
            progress(1)
            return "已删除 \(pages.count) 页"
        }
    }

    @MainActor
    static func rotate(pages: [Int], degrees: Int, state: AppState) {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-已旋转")
        let page = state.currentPageIndex
        state.runTask("正在旋转页面…", onSuccess: { _ in
            reopen(out, keepingPage: page, state: state)
        }) { progress in
            try PDFDocumentService.rotatePages(url: url, pageIndices: pages, rotation: degrees, outputURL: out)
            progress(1)
            return "已旋转 \(pages.count) 页"
        }
    }

    @MainActor
    static func extract(pages: [Int], state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-提取")
        state.runTask("正在提取页面…", onSuccess: { _ in
            reopen(out, keepingPage: 0, state: state)
        }) { progress in
            try PDFDocumentService.extractPages(url: url, pageIndices: pages, outputURL: out)
            progress(1)
            return "已提取 \(pages.count) 页"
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

    static func uniqueImageBase(basedOn url: URL, suffix: String) -> String {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + suffix
        var candidate = base
        var n = 2
        // 检查任一扩展名是否冲突（由导出引擎追加 -001.png）
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(candidate)-001.png").path)
            || FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(candidate)-001.jpg").path) {
            candidate = "\(base)-\(n)"; n += 1
        }
        return candidate
    }
}

extension Notification.Name {
    static let gerbeeJumpToPage = Notification.Name("com.gerbee.GerbeePDF.jumpToPage")
    static let gerbeeOpenImportSheet = Notification.Name("com.gerbee.GerbeePDF.openImportSheet")
}

// MARK: - 从 Finder 扩展接收请求

enum FinderRequestBridge {
    private static var started = false

    @MainActor
    static func start() {
        guard !started else { return }
        started = true
        DistributedNotificationCenter.default().addObserver(forName: GerbeeShared.distributedNotification,
                                                             object: nil, queue: .main) { _ in
            Task { @MainActor in handlePending() }
        }
        // 启动时处理残留请求
        Task { @MainActor in handlePending() }
    }

    @MainActor
    static func handle(url: URL) {
        guard let (action, paths) = GerbeeShared.URLScheme.parse(url) else { return }
        execute(action: action, paths: paths)
    }

    @MainActor
    static func handlePending() {
        let requests = GerbeeShared.drainRequests()
        guard let last = requests.last else { return }
        execute(action: last.action, paths: last.urls)
    }

    @MainActor
    static func execute(action: GerbeeShared.Request.Action, paths: [String]) {
        let state = AppState.shared
        let urls = paths.compactMap { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        switch action {
        case .open:
            state.open(url: urls[0])
            NSApp.activate(ignoringOtherApps: true)
        case .quickMerge:
            let out = OutputNaming.uniqueURL(basedOn: urls[0], suffix: "-合并", directory: urls[0].deletingLastPathComponent())
            state.runTask("正在合并 \(urls.count) 个文件…", onSuccess: { _ in
                state.open(url: out)
            }) { progress in
                try PDFDocumentService.merge(inputs: urls, outputURL: out, progress: progress)
                return "已合并为 \(out.lastPathComponent)"
            }
        case .compress:
            let out = OutputNaming.uniqueURL(basedOn: urls[0], suffix: "-压缩")
            state.runTask("正在压缩…", onSuccess: { _ in
                state.open(url: out)
            }) { progress in
                let r = try PDFCompressor.compress(.init(inputURL: urls[0], outputURL: out, preset: .balanced), progress: progress)
                return "压缩完成：\(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.0f", r.savedPercent))%）"
            }
        case .exportImages:
            let dir = urls[0].deletingLastPathComponent().appendingPathComponent(urls[0].deletingPathExtension().lastPathComponent + "-图片")
            state.runTask("正在导出图片…", onSuccess: { _ in
                NSWorkspace.shared.open(dir)
            }) { progress in
                let results = try PDFDocumentService.exportImages(url: urls[0], options: .init(outputDirectory: dir, dpi: 150, format: .png), progress: progress)
                return "已导出 \(results.count) 张图片到 \(dir.lastPathComponent)"
            }
        }
    }
}


/// 处理来自系统“打开方式 / 拖到 Dock / open -a 文件 / 访达扩展”的文件打开请求。
enum OpenExternalFiles {
    @MainActor
    static func open(_ urls: [URL], state: AppState) {
        guard let first = urls.first else { return }
        DispatchQueue.main.async {
            if ImageSupport.isSupportedImage(first) {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(first.deletingPathExtension().lastPathComponent + ".pdf")
                try? PDFPageBuilder.writeImagePDF(images: [first], outputURL: tmp)
                state.open(url: tmp)
            } else if PDFImportService.isSupported(first) {
                // 文档类（HTML/Word/RTF/文本/Markdown）自动转为临时 PDF 后打开
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(first.deletingPathExtension().lastPathComponent + "-转换.pdf")
                if (try? PDFImportService.importToPDF(inputURL: first, outputURL: tmp)) != nil {
                    state.open(url: tmp)
                } else {
                    state.open(url: first)
                }
            } else {
                state.open(url: first)
            }
        }
    }
}
