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
    /// 短暂聚合后再统一分发：1 个文件直接打开，多个文件弹合并面板。
    private var pendingOpenURLs: [URL] = []
    private var openCoalesceWork: DispatchWorkItem?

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
            OpenExternalFiles.open(batch, state: AppState.shared)
            NSApp.activate(ignoringOtherApps: true)
        }
        openCoalesceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 点击 / 重新激活时：把最小化或隐藏的窗口恢复出来；
        // 没有任何窗口时交给 SwiftUI 的 Window 重新创建窗口。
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
        // 单窗口应用：必须用 Window 而不是 WindowGroup。WindowGroup 会把每次「打开方式 / open -a 文件」
        // 当成新的窗口请求，导致每打开一个文件就多出一个窗口（多选文件时窗口成倍增加）；
        // 文件打开统一走 AppDelegate.application(_:open:) 这一个入口，onOpenURL 只处理 gerbeepdf:// 扩展回调。
        Window("GerbeePDF", id: "main") {
            ContentView()
                .environmentObject(state)
                .environmentObject(updater)
                .frame(minWidth: 1080, minHeight: 700)
                .background(WindowAccessor { window in
                    // 窗口重新出现/恢复时把窗口拉回可见屏幕范围，避免 App 像“没弹出来”
                    window.centerIfOffscreen()
                })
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
                    .disabled(state.document == nil || state.needsPassword)
                Button("另存为…") { state.saveDocumentAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(state.document == nil || state.needsPassword)
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updater.check() }
            }
            CommandGroup(replacing: .printItem) {
                Button("打印…") { PrintService.Console.shared.printCurrentDocument(nil) }
                    .keyboardShortcut("p", modifiers: .command)
                    .disabled(state.document == nil)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("导入文档并转为 PDF…") {
                    if state.document != nil { state.showImportSheet = true }
                    else { NotificationCenter.default.post(name: .gerbeeOpenImportSheet, object: nil) }
                }
                Button("批量工作流…") { state.showWorkflowSheet = true }
                    .disabled(state.document == nil)
                Button("对比两个 PDF…") { state.showCompareSheet = true }
                    .disabled(state.document == nil)
                Button("修复 PDF…") { state.showRepairSheet = true }
                // 全文搜索：与标题栏「上/下一个匹配」按钮同一动作。本组排在系统「查找」子菜单之前，
                // 同一快捷键以菜单顺序靠前者为准，因此 ⌘G / ⇧⌘G 由这里接管（不再落到 PDFKit 自带查找）。
                Button("下一个匹配") { state.stepSearchHit(1) }
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(state.searchHits.isEmpty)
                Button("上一个匹配") { state.stepSearchHit(-1) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(state.searchHits.isEmpty)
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
                .disabled(state.document == nil).help("打印当前 PDF（⌘P）")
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
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                lock.lock(); urls.append(url); lock.unlock()
            }
        }
        group.notify(queue: .main) {
            OpenExternalFiles.open(urls, state: state)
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
            OpenExternalFiles.open([url], state: state)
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
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            // 已打开文档时也能拖入：多文件弹出合并面板，单文件直接打开
            let group = DispatchGroup()
            let lock = NSLock()
            var urls: [URL] = []
            for p in providers {
                group.enter()
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
            group.notify(queue: .main) {
                OpenExternalFiles.open(urls, state: state)
            }
            return true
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
                HStack(spacing: 4) {
                    Text(searchPositionText).font(.caption).foregroundStyle(.secondary)
                    Button { state.stepSearchHit(-1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(state.searchHits.isEmpty)
                        .help("上一个匹配（⇧⌘G）")
                    Button { state.stepSearchHit(1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(state.searchHits.isEmpty)
                        .help("下一个匹配（⌘G）")
                }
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
                                let cellKey = cellID(doc: doc, pageIndex: pageIndex)
                                ThumbnailCell(pageIndex: pageIndex, doc: doc)
                                    .id(cellKey)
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
                        if let doc = state.document {
                            withAnimation { proxy.scrollTo(cellID(doc: doc, pageIndex: new), anchor: .center) }
                        }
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

struct ThumbnailCell: View {
    let pageIndex: Int
    let doc: PDFDocument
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
        // 仅当活动命中变化时才在 PDFView 中定位（避免任何视图刷新都在主线程重跑整本 findString）
        let hitKey = state.activeSearchHit.map { "\($0.pageIndex)-\($0.characterOffset)-\($0.occurrenceIndex)" } ?? ""
        if context.coordinator.lastHitKey != hitKey, let hit = state.activeSearchHit {
            context.coordinator.lastHitKey = hitKey
            context.coordinator.focus(hit: hit, in: nsView, doc: doc)
        } else if hitKey.isEmpty {
            context.coordinator.lastHitKey = ""
        }
    }

    final class Coordinator: NSObject {
        weak var pdfView: PDFView?
        let state: AppState
        var lastHitKey: String = ""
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

// MARK: - 页面组织操作

enum PageOrganizer {
    /// 输出后自动打开新文件并保持当前页位置。
    @MainActor
    private static func reopen(_ out: URL, keepingPage page: Int, state: AppState) {
        Task { @MainActor in
            state.open(url: out, password: state.currentPassword)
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
        let password = state.currentPassword
        state.runTask("正在删除页面…", onSuccess: { _ in
            reopen(out, keepingPage: page, state: state)
        }) { progress in
            try PDFDocumentService.deletePages(url: url, pageIndices: pages, outputURL: out, password: password)
            progress(1)
            return "已删除 \(pages.count) 页"
        }
    }

    @MainActor
    static func rotate(pages: [Int], degrees: Int, state: AppState) {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-已旋转")
        let page = state.currentPageIndex
        let password = state.currentPassword
        state.runTask("正在旋转页面…", onSuccess: { _ in
            reopen(out, keepingPage: page, state: state)
        }) { progress in
            try PDFDocumentService.rotatePages(url: url, pageIndices: pages, rotation: degrees, outputURL: out, password: password)
            progress(1)
            return "已旋转 \(pages.count) 页"
        }
    }

    @MainActor
    static func extract(pages: [Int], state: AppState) {
        guard let url = state.documentURL, !pages.isEmpty else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-提取")
        let password = state.currentPassword
        state.runTask("正在提取页面…", onSuccess: { _ in
            reopen(out, keepingPage: 0, state: state)
        }) { progress in
            try PDFDocumentService.extractPages(url: url, pageIndices: pages, outputURL: out, password: password)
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

    /// 不冲突的输出目录（name → name-2 → name-3 …）。Finder 右键「导出图片」等批量输出用，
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
        let state = AppState.shared
        let urls = paths.compactMap { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        switch action {
        case .open:
            OpenExternalFiles.open([urls[0]], state: state)
            NSApp.activate(ignoringOtherApps: true)
        case .quickMerge:
            let out = OutputNaming.uniqueURL(basedOn: urls[0], suffix: "-合并", directory: urls[0].deletingLastPathComponent())
            state.runTask("正在合并 \(urls.count) 个文件…", onSuccess: { _ in
                Task { @MainActor in state.open(url: out) }
            }) { progress in
                try PDFDocumentService.merge(inputs: urls, outputURL: out, progress: progress)
                return "已合并为 \(out.lastPathComponent)"
            }
        case .compress:
            // 多选时逐个压缩
            let targets = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            let inputs = targets.isEmpty ? [urls[0]] : targets
            let outs = inputs.map { OutputNaming.uniqueURL(basedOn: $0, suffix: "-压缩") }
            state.runTask("正在压缩 \(inputs.count) 个 PDF…", onSuccess: { _ in
                if let first = outs.first { Task { @MainActor in state.open(url: first) } }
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
enum OpenExternalFiles {
    @MainActor
    static func open(_ urls: [URL], state: AppState) {
        guard !urls.isEmpty else { return }
        DispatchQueue.main.async {
            if urls.count >= 2 {
                // 多文件拖入：先整理输入（Word/HTML/Markdown 等转临时 PDF、跳过不支持的文件），再弹出合并面板预填
                MergeInputPreparation.prepare(urls, state: state)
                return
            }
            let first = urls[0]
            if ImageSupport.isSupportedImage(first) {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("gerbee-\(UUID().uuidString)-\(first.deletingPathExtension().lastPathComponent).pdf")
                do {
                    try PDFPageBuilder.writeImagePDF(images: [first], outputURL: tmp)
                    state.open(url: tmp)
                } catch {
                    state.errorMessage = "无法转换图片：\(error.localizedDescription)"
                }
            } else if PDFImportService.isSupported(first) {
                // 文档类（HTML/Word/RTF/文本/Markdown）自动转为临时 PDF 后打开
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("gerbee-\(UUID().uuidString)-\(first.deletingPathExtension().lastPathComponent)-转换.pdf")
                do {
                    _ = try PDFImportService.importToPDF(inputURL: first, outputURL: tmp)
                    state.open(url: tmp)
                } catch {
                    state.errorMessage = "无法转换文件：\(error.localizedDescription)"
                }
            } else {
                state.open(url: first)
            }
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
                    _ = try PDFImportService.importToPDF(inputURL: src, outputURL: out)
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

/// 拖放回调解析：按拖入顺序还原文件 URL（loadItem 并发完成，需按索引回填）。
enum DropLoader {
    static func loadURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var slots: [Int: URL] = [:]
        for (i, p) in providers.enumerated() {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                lock.lock(); slots[i] = url; lock.unlock()
            }
        }
        group.notify(queue: .main) {
            let ordered = slots.keys.sorted().compactMap { slots[$0] }
            Task { @MainActor in completion(ordered) }
        }
    }
}
