// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFKit
import PDFCoreKit
import AVFoundation
import CoreMedia

// MARK: - CropBox ∩ MediaBox 显示坐标工具（与 PDFRichMediaService 严格一致）

private func richMediaEffectiveBox(for page: PDFPage) -> PDFDisplayBox {
    let media = page.bounds(for: .mediaBox)
    let crop = page.bounds(for: .cropBox)
    let inter = crop.intersection(media)
    return (!inter.isNull && !inter.isEmpty && inter.width > 0.5 && inter.height > 0.5) ? .cropBox : .mediaBox
}

private func richMediaDisplaySize(for page: PDFPage?) -> CGSize {
    guard let page else { return CGSize(width: 595, height: 842) }
    let box = richMediaEffectiveBox(for: page)
    let b = page.bounds(for: box)
    let r = b.applying(page.transform(for: box))
    return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
}

/// 封面选择弹窗上下文（支持新增视频后的引导动作，也支持后续更换封面）。
private struct PosterPickerContext: Identifiable {
    let id = UUID()
    let objectID: String
    let videoURL: URL
    let defaultPosterJPEG: Data?
    let suggestedWidth: CGFloat
    let suggestedHeight: CGFloat
    let isNewVideo: Bool
    let pageIndex: Int
    let tapPoint: CGPoint
    let displaySize: CGSize
    let fileSize: Int64
}

/// 拖动/缩放手势状态（使用 @GestureState 保证手势被取消时自动归零，绝不卡死）。
private struct RMDragState: Equatable {
    var objectID: String
    var startRect: CGRect
}

private struct RMResizeState: Equatable {
    var objectID: String
    var handleKey: String
    var startRect: CGRect
}

/// 富媒体独立编辑通道（macOS）：
/// - 精准 1:1 移动与 8 向手柄缩放（独立 20×20pt 命中框、@GestureState 防卡死、方向键微调、X/Y/W/H 数值编辑、实时尺寸坐标浮标）；
/// - 上传视频后自动弹出「设置视频封面」引导窗（支持自定义上传图片或展开视频拖动进度条选静帧）；
/// - 编辑态内联预览复用统一的顶部标题 + 底部进度条/播放暂停/快进快退/倍速/音量/全屏播放器。
struct RichMediaWorkspaceView: View {
    let doc: PDFDocument
    @EnvironmentObject var state: AppState
    @ObservedObject private var playerController = RichMediaPlayerController.shared

    private var objectsByPage: [Int: [RichMediaObject]] {
        get { state.richMediaObjectsByPage }
        nonmutating set { state.richMediaObjectsByPage = newValue }
    }
    private var modifiedPages: Set<Int> {
        get { state.richMediaModifiedPages }
        nonmutating set { state.richMediaModifiedPages = newValue }
    }
    private var editorZoom: CGFloat {
        get { state.richMediaEditorZoom }
        nonmutating set { state.richMediaEditorZoom = newValue }
    }

    @State private var isLoading = false
    @State private var isApplying = false
    @State private var statusBanner: String?
    @State private var lockAspectRatio = true

    // 手势状态（自动重置，彻底杜绝 drag/resize 卡死）
    @GestureState private var activeDrag: RMDragState?
    @GestureState private var activeResize: RMResizeState?
    @State private var transformHUDRect: (objectID: String, rect: CGRect)?

    // 旧版无封面视频的内存兜底海报（不弄脏 PDF，直到用户编辑或保存）
    @State private var fallbackPosters: [String: NSImage] = [:]
    @State private var posterFallbackRequested = Set<String>()

    @State private var editingObject: RichMediaObject?
    @State private var posterPickerContext: PosterPickerContext?
    @State private var showDeleteConfirm = false
    @State private var show3DPreviewFor: RichMediaObject?
    @State private var keyMonitor: Any?

    private var currentPageIndex: Int {
        min(max(0, state.currentPageIndex), max(0, doc.pageCount - 1))
    }

    private var hasDirtyDraft: Bool { state.hasUnappliedRichMediaEdits }

    var body: some View {
        VStack(spacing: 0) {
            richMediaToolBar
            Divider()
            inspectorBar
            Divider()
            canvasArea
            Divider()
            bottomStatusBar
        }
        .task(id: "\(state.documentURL?.path ?? "")-\(state.undoStack.count)-\(state.redoStack.count)") {
            loadObjectsIfNeeded()
        }
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
            if !state.isRichMediaMode {
                playerController.stop(forOwnerDocumentID: state.id)
            }
        }
        .onReceive(state.notifications.publisher(for: .gerbeeRichMediaRequestSave)) { _ in
            if hasDirtyDraft {
                applyToAllPages(afterSaveThenSaveToDisk: true)
            } else {
                state.saveDocument()
            }
        }
        .onReceive(state.notifications.publisher(for: .gerbeeZoomCommand)) { note in
            guard state.isRichMediaMode, let cmd = note.object as? AppState.ZoomCommand else { return }
            switch cmd {
            case .zoomIn: editorZoom = min(4.0, editorZoom * 1.2)
            case .zoomOut: editorZoom = max(0.5, editorZoom / 1.2)
            case .actualSize: editorZoom = 1.0
            case .fitPage, .fitWidth: editorZoom = 1.25
            case .setScale(let s): editorZoom = min(max(0.5, s), 4.0)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            playerController.stop(forOwnerDocumentID: state.id)
        }
        .sheet(item: $editingObject) { obj in
            RichMediaObjectEditorSheet(
                object: obj,
                pageCount: doc.pageCount,
                allObjects: objectsByPage.values.flatMap { $0 },
                state: state,
                onRequestChangePoster: { currentObj in
                    editingObject = nil
                    openPosterPicker(for: currentObj)
                }
            ) { updated in
                applyEditedObject(updated)
            }
        }
        .sheet(item: $posterPickerContext) { ctx in
            RichMediaPosterPickerSheet(
                videoURL: ctx.videoURL,
                defaultPosterJPEG: ctx.defaultPosterJPEG,
                isNewVideo: ctx.isNewVideo,
                onConfirm: { chosenJPEG in
                    handlePosterConfirmed(ctx: ctx, jpeg: chosenJPEG)
                    posterPickerContext = nil
                },
                onCancel: {
                    posterPickerContext = nil
                    if ctx.isNewVideo {
                        state.richMediaActiveTool = .select
                    }
                }
            )
        }
        .alert("删除选中的富媒体对象？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { deleteSelected() }
        } message: {
            Text("删除后点「应用修改」或 ⌘S 写入文件，应用后可按 ⌘Z 撤销。")
        }
        .sheet(item: $show3DPreviewFor) { obj in
            RichMedia3DPreviewSheet(obj: obj, fileURL: state.documentURL, password: state.currentPassword)
        }
    }

    // MARK: - 键盘监听（Delete 删除 / Esc 取消选择 / 方向键精准微调 1pt 或 Shift+方向键 10pt）

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard state.isRichMediaMode,
                      editingObject == nil,
                      posterPickerContext == nil,
                      show3DPreviewFor == nil,
                      !showDeleteConfirm else {
                    return event
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if !mods.intersection([.command, .control, .option]).isEmpty {
                    return event
                }
                if isTextFieldFocused() {
                    return event
                }
                if event.keyCode == 53 {
                    if state.richMediaActiveTool != .select || state.richMediaSelectedObjectID != nil {
                        state.richMediaActiveTool = .select
                        state.richMediaSelectedObjectID = nil
                        return nil
                    }
                    return event
                }
                if (event.keyCode == 51 || event.keyCode == 117), state.richMediaSelectedObjectID != nil {
                    showDeleteConfirm = true
                    return nil
                }
                // 方向键精准微调（PDF 坐标 Y 向上：上箭头 +Y，下箭头 -Y）
                if let selID = state.richMediaSelectedObjectID {
                    let step: CGFloat = mods.contains(.shift) ? 10 : 1
                    var dx: CGFloat = 0, dy: CGFloat = 0
                    switch event.keyCode {
                    case 123: dx = -step // Left
                    case 124: dx = step  // Right
                    case 125: dy = -step // Down
                    case 126: dy = step  // Up
                    default: break
                    }
                    if dx != 0 || dy != 0 {
                        nudgeObject(selID, dx: dx, dy: dy)
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func nudgeObject(_ id: String, dx: CGFloat, dy: CGFloat) {
        for (pIdx, list) in objectsByPage where list.contains(where: { $0.id == id }) {
            let dispSize = richMediaDisplaySize(for: doc.page(at: pIdx))
            updateDraftObject(id, pageIndex: pIdx) { o in
                var r = o.rect
                r.origin.x += dx
                r.origin.y += dy
                o.rect = clampRect(r, to: dispSize)
            }
            return
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func isTextFieldFocused() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is NSTextView { return true }
        if let view = responder as? NSView {
            return view.isKind(of: NSTextField.self) || view.enclosingScrollView?.documentView is NSTextView
        }
        return false
    }

    // MARK: - 顶部富媒体专用工具栏

    private var richMediaToolBar: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color(red: 0.18, green: 0.75, blue: 0.72))
                .frame(width: 4, height: 26)
            Text("富媒体")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Color.primary)
                .padding(.leading, 4)
                .padding(.trailing, 14)

            toolButton(.threeD)
            toolButton(.button)
            toolButton(.sound)
            toolButton(.video)
            toolButton(.select)

            Spacer(minLength: 10)

            Button {
                applyToAllPages()
            } label: {
                if isApplying {
                    ProgressView().scaleEffect(0.7).frame(width: 16, height: 16)
                    Text("正在写入…")
                } else {
                    Label("应用修改", systemImage: "checkmark.circle")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!hasDirtyDraft || isApplying)
            .help("把本次新增的 3D、按钮、声音、视频与位置调整一次性写入 PDF（保留原书签与批注）")

            Button {
                _ = state.confirmLeaveRichMediaModeIfNeeded()
            } label: {
                Label("退出富媒体", systemImage: "xmark")
            }
            .buttonStyle(.bordered)
            .help("退出富媒体编辑模式，返回阅读视图")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func toolButton(_ tool: RichMediaToolMode) -> some View {
        let active = state.richMediaActiveTool == tool
        return Button {
            selectTool(tool)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tool.systemImage)
                    .font(.system(size: 14, weight: .medium))
                Text(tool.title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                active ? Color.accentColor.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(active ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .help(toolHelp(tool))
    }

    private func toolHelp(_ tool: RichMediaToolMode) -> String {
        switch tool {
        case .threeD: return "选择 U3D / PRC 三维模型文件嵌入 PDF 页面"
        case .button: return "在页面上放置可点击按钮（可配置播放视频/声音、打开链接、跳页动作）"
        case .sound: return "嵌入 MP3 / WAV / M4A 音频到 PDF 页面"
        case .video: return "嵌入视频到 PDF 页面（不限大小）并引导选择封面图或视频静帧"
        case .select: return "点击选中富媒体对象后拖动移动、拖四角/边缘缩放，方向键微调，双击播放或编辑"
        }
    }

    // MARK: - 属性 Inspector 条

    @ViewBuilder
    private var inspectorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if let sel = selectedObjectBinding() {
                    let obj = sel.wrappedValue
                    let pageSize = richMediaDisplaySize(for: doc.page(at: obj.pageIndex))

                    Label(obj.kind.displayName, systemImage: iconForKind(obj.kind))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)

                    TextField("名称/按钮文字", text: Binding(
                        get: { sel.wrappedValue.title },
                        set: { newVal in
                            var o = sel.wrappedValue
                            o.title = newVal
                            sel.wrappedValue = o
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)

                    if obj.kind == .button {
                        Picker("动作", selection: Binding(
                            get: { sel.wrappedValue.buttonAction },
                            set: { newAct in
                                var o = sel.wrappedValue
                                o.buttonAction = newAct
                                if newAct == .playMedia && o.targetMediaID == nil {
                                    o.targetMediaID = objectsByPage.values.flatMap { $0 }.first(where: { $0.kind == .video || $0.kind == .sound })?.id
                                }
                                sel.wrappedValue = o
                            }
                        )) {
                            ForEach(RichMediaButtonAction.allCases, id: \.self) { a in
                                Text(a.displayName).tag(a)
                            }
                        }
                        .frame(width: 150)

                        ColorPicker("", selection: Binding(
                            get: { Color(nsColor: NSColor(hexString: sel.wrappedValue.fillColorHex) ?? NSColor.systemBlue) },
                            set: { c in
                                var o = sel.wrappedValue
                                o.fillColorHex = c.toHexString()
                                sel.wrappedValue = o
                            }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 30)
                    } else if obj.kind == .video || obj.kind == .sound || obj.kind == .threeD {
                        Toggle("自动播放", isOn: Binding(
                            get: { sel.wrappedValue.autoActivate },
                            set: { v in
                                var o = sel.wrappedValue
                                o.autoActivate = v
                                sel.wrappedValue = o
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    }

                    Divider().frame(height: 18)

                    // 精确位置 X / Y 与尺寸 W / H 输入（pt）
                    Group {
                        Text("X").foregroundStyle(.secondary)
                        TextField("", value: Binding(
                            get: { Double(sel.wrappedValue.rect.minX.rounded()) },
                            set: { v in
                                var o = sel.wrappedValue
                                var r = o.rect
                                r.origin.x = CGFloat(v)
                                o.rect = clampRect(r, to: pageSize)
                                sel.wrappedValue = o
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 48)

                        Text("Y").foregroundStyle(.secondary)
                        TextField("", value: Binding(
                            get: { Double(sel.wrappedValue.rect.minY.rounded()) },
                            set: { v in
                                var o = sel.wrappedValue
                                var r = o.rect
                                r.origin.y = CGFloat(v)
                                o.rect = clampRect(r, to: pageSize)
                                sel.wrappedValue = o
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 48)

                        Text("宽").foregroundStyle(.secondary)
                        TextField("", value: Binding(
                            get: { Double(sel.wrappedValue.rect.width.rounded()) },
                            set: { v in
                                var o = sel.wrappedValue
                                let ratio = o.rect.height / max(1, o.rect.width)
                                var r = o.rect
                                r.size.width = CGFloat(min(max(24, v), pageSize.width))
                                if lockAspectRatio && obj.kind != .button {
                                    r.size.height = max(16, min(pageSize.height, r.size.width * ratio))
                                }
                                o.rect = clampRect(r, to: pageSize)
                                sel.wrappedValue = o
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 48)

                        Text("高").foregroundStyle(.secondary)
                        TextField("", value: Binding(
                            get: { Double(sel.wrappedValue.rect.height.rounded()) },
                            set: { v in
                                var o = sel.wrappedValue
                                let ratio = o.rect.width / max(1, o.rect.height)
                                var r = o.rect
                                r.size.height = CGFloat(min(max(16, v), pageSize.height))
                                if lockAspectRatio && obj.kind != .button {
                                    r.size.width = max(24, min(pageSize.width, r.size.height * ratio))
                                }
                                o.rect = clampRect(r, to: pageSize)
                                sel.wrappedValue = o
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 48)

                        if obj.kind != .button {
                            Button {
                                lockAspectRatio.toggle()
                            } label: {
                                Image(systemName: lockAspectRatio ? "lock.fill" : "lock.open")
                                    .foregroundStyle(lockAspectRatio ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(lockAspectRatio ? "已锁定宽高比（拖动角点按 Shift 可临时自由缩放）" : "自由缩放（未锁定宽高比）")
                        }
                    }

                    Divider().frame(height: 18)

                    if obj.kind == .video {
                        Button {
                            openPosterPicker(for: obj)
                        } label: {
                            Label("更换封面…", systemImage: "photo.on.rectangle")
                        }
                        .font(.caption)
                    }

                    Button("详细设置…") { editingObject = obj }
                        .font(.caption)

                    if obj.kind == .video || obj.kind == .sound {
                        Button {
                            playDraftObject(obj)
                        } label: {
                            Label("预览播放", systemImage: "play.fill")
                        }
                        .font(.caption)
                    }
                    if obj.kind == .threeD {
                        Button {
                            show3DPreviewFor = obj
                        } label: {
                            Label("查看模型", systemImage: "cube")
                        }
                        .font(.caption)
                    }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Image(systemName: "trash")
                    }
                    .font(.caption)
                    .help("删除选中的富媒体对象（Delete 键也可删除）")
                } else {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    if state.richMediaActiveTool == .select {
                        Text("拖动对象任意位置即可移动，拖 8 个圆点精确缩放（按住 Shift 临时切换等比），方向键微调 1pt；双击视频预览播放。")
                    } else {
                        Text("已选择「\(state.richMediaActiveTool.title)」：在下方页面点击即可放置（按 Esc 或切到「选择对象」取消放置模式）。")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Spacer(minLength: 16)
                HStack(spacing: 4) {
                    Button { editorZoom = max(0.5, editorZoom / 1.2) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.borderless)
                    Text("\(Int((editorZoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 40)
                    Button { editorZoom = min(4.0, editorZoom * 1.2) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .font(.caption)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func iconForKind(_ kind: RichMediaKind) -> String {
        switch kind {
        case .video: return "film"
        case .sound: return "speaker.wave.2"
        case .threeD: return "cube"
        case .button: return "capsule"
        case .fileAttachment: return "paperclip"
        }
    }

    // MARK: - 连续滚动多页画布

    private var canvasArea: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(spacing: 24) {
                        ForEach(0..<doc.pageCount, id: \.self) { pageIdx in
                            pageCanvasView(pageIndex: pageIdx)
                                .id(pageIdx)
                        }
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 32)
                    .frame(minWidth: max(0, geo.size.width - 64), alignment: .center)
                }
                .background(Color(red: 0.92, green: 0.93, blue: 0.96))
                .onChange(of: state.currentPageIndex) { _, newVal in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newVal, anchor: .top)
                    }
                }
            }
        }
    }

    private func pageCanvasView(pageIndex: Int) -> some View {
        let page = doc.page(at: pageIndex)
        let dispSize = richMediaDisplaySize(for: page)
        let pageW = dispSize.width * editorZoom
        let pageH = dispSize.height * editorZoom
        let pageObjects = objectsByPage[pageIndex] ?? []
        let coordSpaceName = "rmPage-\(pageIndex)"

        return VStack(spacing: 4) {
            HStack {
                Text("第 \(pageIndex + 1) 页").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(dispSize.width)) × \(Int(dispSize.height)) pt").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: pageW)
            // 不在外层使用 .clipped()，避免边缘处的 8 个缩放手柄被裁掉一半
            ZStack(alignment: .topLeading) {
                PurePageVectorBackdrop(page: page)
                    .frame(width: pageW, height: pageH)
                    .background(Color.white)
                    .clipped()
                    .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)

                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: pageW, height: pageH)
                    .onTapGesture { location in
                        handleCanvasTap(pageIndex: pageIndex, locationInView: location, displaySize: dispSize)
                    }

                ForEach(pageObjects) { obj in
                    objectOverlayView(obj: obj, displaySize: dispSize, coordSpaceName: coordSpaceName)
                }

                // 正在预览播放的媒体播放器原位浮层（仅显示当前文档所属播放器，全屏时隐藏占位）
                if let activeObj = playerController.activeObject,
                   playerController.ownerDocumentID == state.id,
                   !playerController.isFullscreen,
                   activeObj.pageIndex == pageIndex,
                   let player = playerController.player {
                    let currentObj = pageObjects.first(where: { $0.id == activeObj.id }) ?? activeObj
                    let p = frameRect(for: currentObj.rect, in: dispSize, scale: editorZoom)
                    let minW: CGFloat = activeObj.kind == .sound ? 300 : 380
                    let minH: CGFloat = activeObj.kind == .sound ? 108 : 230
                    let overlayW = min(max(minW, p.width), max(minW, pageW))
                    let overlayH = min(max(minH, p.height), max(minH, pageH))
                    let ox = min(max(0, p.minX), max(0, pageW - overlayW))
                    let oy = min(max(0, p.minY), max(0, pageH - overlayH))
                    let title = currentObj.title.isEmpty ? (currentObj.fileName as NSString).lastPathComponent : currentObj.title
                    RichMediaInlinePlayerView(
                        player: player,
                        title: title,
                        isAudioOnly: activeObj.kind == .sound,
                        isFullscreenMode: false,
                        controller: playerController,
                        onClose: { playerController.stop(forOwnerDocumentID: state.id) }
                    )
                    .frame(width: overlayW, height: overlayH)
                    .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 4)
                    .offset(x: ox, y: oy)
                    .zIndex(120)
                }
            }
            .frame(width: pageW, height: pageH)
            .coordinateSpace(name: coordSpaceName)
        }
    }

    @ViewBuilder
    private func objectOverlayView(obj: RichMediaObject, displaySize: CGSize, coordSpaceName: String) -> some View {
        let p = frameRect(for: obj.rect, in: displaySize, scale: editorZoom)
        let isSel = state.richMediaSelectedObjectID == obj.id
        let isDraggingThis = activeDrag?.objectID == obj.id || activeResize?.objectID == obj.id

        ZStack(alignment: .topLeading) {
            // 编辑态卡片本身不拦截居中播放按钮事件，确保按住任意位置（含中心）都能顺滑拖动！双击播放预览。
            RichMediaObjectCardView(obj: obj, isSelected: isSel, fallbackPoster: fallbackPosters[obj.id], onPlayTapped: nil)
                .frame(width: p.width, height: p.height)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        (isDraggingThis ? NSCursor.closedHand : NSCursor.openHand).set()
                    } else {
                        NSCursor.arrow.set()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named(coordSpaceName))
                        .updating($activeDrag) { _, dragState, _ in
                            if dragState == nil {
                                dragState = RMDragState(objectID: obj.id, startRect: obj.rect)
                            }
                        }
                        .onChanged { value in
                            if activeResize != nil { return }
                            if state.richMediaSelectedObjectID != obj.id {
                                state.richMediaSelectedObjectID = obj.id
                            }
                            let start = activeDrag?.objectID == obj.id ? activeDrag!.startRect : obj.rect
                            var r = start
                            r.origin.x = start.origin.x + value.translation.width / editorZoom
                            r.origin.y = start.origin.y - value.translation.height / editorZoom
                            let clamped = clampRect(r, to: displaySize)
                            transformHUDRect = (obj.id, clamped)
                            updateDraftObject(obj.id, pageIndex: obj.pageIndex) { current in
                                current.rect = clamped
                            }
                        }
                        .onEnded { _ in
                            transformHUDRect = nil
                            NSCursor.openHand.set()
                        }
                )
                .onTapGesture(count: 2) {
                    handleDoubleClick(obj)
                }
                .onTapGesture {
                    state.richMediaSelectedObjectID = obj.id
                }

            // 8 个独立 20×20pt 精准命中缩放手柄（绝不使用会覆盖整张卡片的 .position().contentShape(scale)！）
            if isSel {
                let hitSize: CGFloat = 20
                let dotSize: CGFloat = 10
                let handles: [(String, CGFloat, CGFloat)] = [
                    ("nw", 0, 0), ("n", 0.5, 0), ("ne", 1, 0),
                    ("e", 1, 0.5), ("se", 1, 1), ("s", 0.5, 1),
                    ("sw", 0, 1), ("w", 0, 0.5)
                ]
                ForEach(handles, id: \.0) { key, fx, fy in
                    ZStack {
                        Color.clear
                        Circle()
                            .fill(Color.white)
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.8))
                            .shadow(color: Color.black.opacity(0.20), radius: 1.5, x: 0, y: 0.5)
                            .frame(width: dotSize, height: dotSize)
                    }
                    .frame(width: hitSize, height: hitSize)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            cursorForHandle(key).set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
                    .offset(x: p.width * fx - hitSize / 2, y: p.height * fy - hitSize / 2)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named(coordSpaceName))
                            .updating($activeResize) { _, rState, _ in
                                if rState == nil {
                                    rState = RMResizeState(objectID: obj.id, handleKey: key, startRect: obj.rect)
                                }
                            }
                            .onChanged { value in
                                let sRect = (activeResize?.objectID == obj.id && activeResize?.handleKey == key)
                                    ? activeResize!.startRect
                                    : obj.rect
                                let shiftDown = NSEvent.modifierFlags.contains(.shift)
                                let keepRatio = (obj.kind != .button) && (lockAspectRatio != shiftDown)
                                let nextRect = resizedRect(
                                    start: sRect,
                                    handle: key,
                                    dxPt: value.translation.width / editorZoom,
                                    dyPt: value.translation.height / editorZoom,
                                    pageSize: displaySize,
                                    keepAspectRatio: keepRatio
                                )
                                transformHUDRect = (obj.id, nextRect)
                                updateDraftObject(obj.id, pageIndex: obj.pageIndex) { current in
                                    current.rect = nextRect
                                }
                            }
                            .onEnded { _ in
                                transformHUDRect = nil
                            }
                    )
                    .zIndex(80)
                }

                // 拖动/缩放时的实时坐标尺寸浮标
                if let hud = transformHUDRect, hud.objectID == obj.id {
                    Text(String(format: "X %.0f, Y %.0f  ·  %.0f × %.0f pt", hud.rect.minX, hud.rect.minY, hud.rect.width, hud.rect.height))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .offset(x: 0, y: -24)
                        .allowsHitTesting(false)
                        .zIndex(95)
                }
            }
        }
        .frame(width: p.width, height: p.height, alignment: .topLeading)
        .offset(x: p.minX, y: p.minY)
        .zIndex(isSel ? 50 : 10)
        .contextMenu {
            if obj.kind == .video || obj.kind == .sound {
                Button("播放预览") { playDraftObject(obj) }
            }
            if obj.kind == .video {
                Button("更换封面…") { openPosterPicker(for: obj) }
            }
            if obj.kind == .threeD {
                Button("查看 3D 模型") { show3DPreviewFor = obj }
            }
            Button("编辑属性…") { editingObject = obj }
            Button("移至页面中央") {
                updateDraftObject(obj.id, pageIndex: obj.pageIndex) { o in
                    o.rect.origin.x = max(0, (displaySize.width - o.rect.width) / 2)
                    o.rect.origin.y = max(0, (displaySize.height - o.rect.height) / 2)
                }
            }
            Divider()
            Button("删除此对象", role: .destructive) {
                state.richMediaSelectedObjectID = obj.id
                showDeleteConfirm = true
            }
        }
    }

    private func cursorForHandle(_ key: String) -> NSCursor {
        switch key {
        case "e", "w": return .resizeLeftRight
        case "n", "s": return .resizeUpDown
        default: return .crosshair
        }
    }

    private func resizedRect(start sRect: CGRect, handle key: String, dxPt: CGFloat, dyPt: CGFloat, pageSize: CGSize, keepAspectRatio: Bool) -> CGRect {
        let minW: CGFloat = 24, minH: CGFloat = 16
        var minX = sRect.minX, maxX = sRect.maxX, minY = sRect.minY, maxY = sRect.maxY
        let isCorner = key.count == 2

        if key.contains("w") { minX = min(maxX - minW, max(0, sRect.minX + dxPt)) }
        if key.contains("e") { maxX = max(minX + minW, min(pageSize.width, sRect.maxX + dxPt)) }
        // PDF 坐标 Y 向上：向上拖 (dyPt < 0) 增大 maxY；向下拖 (dyPt > 0) 减小 minY
        if key.contains("n") { maxY = min(pageSize.height, max(minY + minH, sRect.maxY - dyPt)) }
        if key.contains("s") { minY = max(0, min(maxY - minH, sRect.minY - dyPt)) }

        var w = maxX - minX
        var h = maxY - minY

        if keepAspectRatio && isCorner && sRect.width > 0 && sRect.height > 0 {
            let aspect = sRect.width / sRect.height
            let widthDelta = abs(w - sRect.width) / max(1, sRect.width)
            let heightDelta = abs(h - sRect.height) / max(1, sRect.height)
            if widthDelta >= heightDelta {
                let targetH = max(minH, w / aspect)
                if key.contains("n") {
                    let clampedH = min(targetH, pageSize.height - minY)
                    h = clampedH
                    w = h * aspect
                    maxY = minY + h
                } else {
                    let clampedH = min(targetH, maxY)
                    h = clampedH
                    w = h * aspect
                    minY = maxY - h
                }
                if key.contains("w") { minX = maxX - w } else { maxX = minX + w }
            } else {
                let targetW = max(minW, h * aspect)
                if key.contains("w") {
                    let clampedW = min(targetW, maxX)
                    w = clampedW
                    h = w / aspect
                    minX = maxX - w
                } else {
                    let clampedW = min(targetW, pageSize.width - minX)
                    w = clampedW
                    h = w / aspect
                    maxX = minX + w
                }
                if key.contains("n") { maxY = minY + h } else { minY = maxY - h }
            }
        }
        return clampRect(CGRect(x: minX, y: minY, width: max(minW, maxX - minX), height: max(minH, maxY - minY)), to: pageSize)
    }

    private func frameRect(for displayRect: CGRect, in pageSize: CGSize, scale: CGFloat) -> CGRect {
        let topY = pageSize.height - displayRect.maxY
        return CGRect(x: displayRect.minX * scale, y: topY * scale, width: displayRect.width * scale, height: displayRect.height * scale)
    }

    private func clampRect(_ r: CGRect, to pageSize: CGSize) -> CGRect {
        var r = r
        r.size.width = max(24, min(r.size.width, pageSize.width))
        r.size.height = max(16, min(r.size.height, pageSize.height))
        r.origin.x = min(max(0, r.origin.x), max(0, pageSize.width - r.size.width))
        r.origin.y = min(max(0, r.origin.y), max(0, pageSize.height - r.size.height))
        return r
    }

    // MARK: - 底部状态条

    private var bottomStatusBar: some View {
        HStack(spacing: 12) {
            if hasDirtyDraft {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                Text("\(modifiedPages.count) 页有未应用的富媒体修改")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text("富媒体草稿已与文档同步")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("共 \(objectsByPage.values.reduce(0) { $0 + $1.count }) 个富媒体对象")
                .font(.caption).foregroundStyle(.secondary)
            if let statusBanner {
                Text(statusBanner).font(.caption).foregroundStyle(Color.accentColor).lineLimit(1)
            }
            Spacer()
            Text("⌘S 保存 · ⌘Z 撤销 · 方向键微调 1pt（Shift 10pt）· Delete 删除 · Esc 取消")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 交互动作

    private func loadObjectsIfNeeded() {
        guard let fileURL = state.documentURL else {
            isLoading = false
            return
        }
        if state.richMediaLoadedURL == fileURL {
            scheduleFallbackPosters(fileURL: fileURL)
            isLoading = false
            return
        }
        isLoading = true
        let pw = state.currentPassword
        Task.detached(priority: .userInitiated) {
            let objs = (try? PDFRichMediaService.listObjects(in: fileURL, password: pw)) ?? []
            var grouped: [Int: [RichMediaObject]] = [:]
            for o in objs { grouped[o.pageIndex, default: []].append(o) }
            await MainActor.run {
                guard self.state.documentURL == fileURL else { return }
                if !self.state.hasUnappliedRichMediaEdits {
                    self.state.richMediaObjectsByPage = grouped
                    self.state.richMediaModifiedPages = []
                }
                self.state.richMediaLoadedURL = fileURL
                self.isLoading = false
                self.scheduleFallbackPosters(fileURL: fileURL)
            }
        }
    }

    private func scheduleFallbackPosters(fileURL: URL) {
        let pw = state.currentPassword
        for obj in objectsByPage.values.flatMap({ $0 }) where obj.kind == .video && obj.posterJPEGData == nil {
            guard posterFallbackRequested.insert(obj.id).inserted else { continue }
            Task.detached(priority: .background) {
                let videoURL: URL?
                if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
                    videoURL = local
                } else {
                    videoURL = try? PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: pw)
                }
                guard let url = videoURL,
                      let jpeg = PDFRichMediaService.videoPosterAndSuggestedSize(url: url).jpeg,
                      let img = NSImage(data: jpeg) else { return }
                await MainActor.run {
                    self.fallbackPosters[obj.id] = img
                }
            }
        }
    }

    private func selectedObjectBinding() -> Binding<RichMediaObject>? {
        guard let selID = state.richMediaSelectedObjectID else { return nil }
        for (pageIdx, list) in objectsByPage {
            if let idx = list.firstIndex(where: { $0.id == selID }) {
                let fallback = list[idx]
                return Binding(
                    get: { self.objectsByPage[pageIdx]?.first(where: { $0.id == selID }) ?? fallback },
                    set: { newObj in
                        self.updateDraftObject(selID, pageIndex: pageIdx) { $0 = newObj }
                    }
                )
            }
        }
        return nil
    }

    private func updateDraftObject(_ id: String, pageIndex: Int, transform: (inout RichMediaObject) -> Void) {
        guard var list = objectsByPage[pageIndex], let idx = list.firstIndex(where: { $0.id == id }) else { return }
        var item = list[idx]
        transform(&item)
        list[idx] = item
        var map = objectsByPage
        map[pageIndex] = list
        objectsByPage = map
        var dirty = modifiedPages
        dirty.insert(pageIndex)
        modifiedPages = dirty
    }

    private func selectTool(_ tool: RichMediaToolMode) {
        state.richMediaActiveTool = tool
        if tool != .select {
            state.richMediaSelectedObjectID = nil
        }
    }

    private func handleCanvasTap(pageIndex: Int, locationInView: CGPoint, displaySize: CGSize) {
        let tool = state.richMediaActiveTool
        let pdfX = locationInView.x / editorZoom
        let topY = locationInView.y / editorZoom
        let pdfY = displaySize.height - topY

        switch tool {
        case .select:
            state.richMediaSelectedObjectID = nil
        case .button:
            let defaultRect = CGRect(x: pdfX - 70, y: pdfY - 20, width: 140, height: 40)
            let mediaCount = objectsByPage.values.flatMap { $0 }.filter { $0.kind == .video || $0.kind == .sound }
            let defaultTarget = mediaCount.first(where: { $0.pageIndex == pageIndex })?.id ?? mediaCount.first?.id
            let newBtn = RichMediaObject(
                id: "btn-\(UUID().uuidString.prefix(8))",
                kind: .button, pageIndex: pageIndex,
                rect: clampRect(defaultRect, to: displaySize),
                title: mediaCount.isEmpty ? "按钮" : "播放媒体",
                buttonAction: mediaCount.isEmpty ? .openURL : .playMedia,
                targetMediaID: defaultTarget,
                targetURL: "https://www.example.com"
            )
            var map = objectsByPage
            map[pageIndex, default: []].append(newBtn)
            objectsByPage = map
            var dirty = modifiedPages
            dirty.insert(pageIndex)
            modifiedPages = dirty
            state.richMediaSelectedObjectID = newBtn.id
            editingObject = newBtn
            state.richMediaActiveTool = .select
        case .video:
            openMediaPanel(kind: .video, pageIndex: pageIndex, tapPoint: CGPoint(x: pdfX, y: pdfY), displaySize: displaySize)
        case .sound:
            openMediaPanel(kind: .sound, pageIndex: pageIndex, tapPoint: CGPoint(x: pdfX, y: pdfY), displaySize: displaySize)
        case .threeD:
            openMediaPanel(kind: .threeD, pageIndex: pageIndex, tapPoint: CGPoint(x: pdfX, y: pdfY), displaySize: displaySize)
        }
    }

    private func openMediaPanel(kind: RichMediaKind, pageIndex: Int, tapPoint: CGPoint, displaySize: CGSize) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        switch kind {
        case .video:
            panel.allowedContentTypes = ["mp4", "m4v", "mov", "avi", "mkv", "webm", "mpg"].compactMap { UTType(filenameExtension: $0) }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [.movie] }
            panel.message = "选择要嵌入 PDF 的视频文件（MP4 兼容性最佳，不限文件大小）"
        case .sound:
            panel.allowedContentTypes = ["mp3", "wav", "m4a", "aac", "aiff", "caf", "flac", "ogg"].compactMap { UTType(filenameExtension: $0) }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [.audio] }
            panel.message = "选择要嵌入 PDF 的声音/音频文件"
        case .threeD:
            panel.allowedContentTypes = [UTType(filenameExtension: "u3d"), UTType(filenameExtension: "prc")].compactMap { $0 }
            panel.message = "选择 U3D 或 PRC 格式的三维模型文件（可直接嵌入 Acrobat 支持的 /3D 批注）"
        default: return
        }
        guard panel.runModal() == .OK, let url = panel.url else {
            state.richMediaActiveTool = .select
            return
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if kind == .video {
            let info = PDFRichMediaService.videoPosterAndSuggestedSize(url: url)
            // 需求 6：上传视频后弹出「设置视频封面」引导窗（上传图片 或 展开视频拖动进度条选静帧）
            posterPickerContext = PosterPickerContext(
                objectID: "video-\(UUID().uuidString.prefix(8))",
                videoURL: url,
                defaultPosterJPEG: info.jpeg,
                suggestedWidth: info.suggestedWidth,
                suggestedHeight: info.suggestedHeight,
                isNewVideo: true,
                pageIndex: pageIndex,
                tapPoint: tapPoint,
                displaySize: displaySize,
                fileSize: sz
            )
            return
        }

        let mime = PDFRichMediaService.mimeType(for: url, kind: kind)
        let w: CGFloat = kind == .threeD ? 220 : 200
        let h: CGFloat = kind == .threeD ? 200 : 60
        let rect = clampRect(CGRect(x: tapPoint.x - w / 2, y: tapPoint.y - h / 2, width: w, height: h), to: displaySize)
        let obj = RichMediaObject(
            id: "\(kind.rawValue)-\(UUID().uuidString.prefix(8))",
            kind: kind, pageIndex: pageIndex, rect: rect,
            title: url.deletingPathExtension().lastPathComponent,
            fileName: url.lastPathComponent, mimeType: mime,
            fileSize: sz, autoActivate: false,
            modelFormat: kind == .threeD ? url.pathExtension.lowercased() : nil,
            sourceFileURL: url, posterJPEGData: nil
        )
        var map = objectsByPage
        map[pageIndex, default: []].append(obj)
        objectsByPage = map
        var dirty = modifiedPages
        dirty.insert(pageIndex)
        modifiedPages = dirty
        state.richMediaSelectedObjectID = obj.id
        state.richMediaActiveTool = .select
        statusBanner = "已添加\(kind.displayName)到第 \(pageIndex + 1) 页草稿，点「应用修改」或 ⌘S 写入 PDF"
    }

    private func openPosterPicker(for obj: RichMediaObject) {
        let videoURL: URL?
        if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
            videoURL = local
        } else if let docURL = state.documentURL {
            videoURL = try? PDFRichMediaService.materializePlayableFile(for: obj, in: docURL, password: state.currentPassword)
        } else {
            videoURL = nil
        }
        guard let url = videoURL else {
            state.errorMessage = "无法读取该视频以选取封面帧，请确认文件存在或先应用修改。"
            return
        }
        let defaultJPEG = obj.posterJPEGData ?? PDFRichMediaService.videoPosterAndSuggestedSize(url: url).jpeg
        posterPickerContext = PosterPickerContext(
            objectID: obj.id,
            videoURL: url,
            defaultPosterJPEG: defaultJPEG,
            suggestedWidth: obj.rect.width,
            suggestedHeight: obj.rect.height,
            isNewVideo: false,
            pageIndex: obj.pageIndex,
            tapPoint: CGPoint(x: obj.rect.midX, y: obj.rect.midY),
            displaySize: richMediaDisplaySize(for: doc.page(at: obj.pageIndex)),
            fileSize: obj.fileSize
        )
    }

    private func handlePosterConfirmed(ctx: PosterPickerContext, jpeg: Data?) {
        if ctx.isNewVideo {
            let mime = PDFRichMediaService.mimeType(for: ctx.videoURL, kind: .video)
            let rw = ctx.suggestedWidth, rh = ctx.suggestedHeight
            let rect = clampRect(CGRect(x: ctx.tapPoint.x - rw / 2, y: ctx.tapPoint.y - rh / 2, width: rw, height: rh), to: ctx.displaySize)
            let obj = RichMediaObject(
                id: ctx.objectID,
                kind: .video, pageIndex: ctx.pageIndex, rect: rect,
                title: ctx.videoURL.deletingPathExtension().lastPathComponent,
                fileName: ctx.videoURL.lastPathComponent, mimeType: mime,
                fileSize: ctx.fileSize, autoActivate: false,
                sourceFileURL: ctx.videoURL, posterJPEGData: jpeg ?? ctx.defaultPosterJPEG
            )
            var map = objectsByPage
            map[ctx.pageIndex, default: []].append(obj)
            objectsByPage = map
            var dirty = modifiedPages
            dirty.insert(ctx.pageIndex)
            modifiedPages = dirty
            state.richMediaSelectedObjectID = obj.id
            state.richMediaActiveTool = .select
            statusBanner = "已添加视频到第 \(ctx.pageIndex + 1) 页草稿，点「应用修改」或 ⌘S 写入 PDF"
        } else {
            updateDraftObject(ctx.objectID, pageIndex: ctx.pageIndex) { o in
                o.posterJPEGData = jpeg ?? ctx.defaultPosterJPEG
            }
            if let data = jpeg ?? ctx.defaultPosterJPEG, let img = NSImage(data: data) {
                fallbackPosters[ctx.objectID] = img
            }
            statusBanner = "已更新视频封面，点「应用修改」或 ⌘S 写入 PDF"
        }
    }

    private func handleDoubleClick(_ obj: RichMediaObject) {
        state.richMediaSelectedObjectID = obj.id
        switch obj.kind {
        case .video, .sound:
            playDraftObject(obj)
        case .button:
            editingObject = obj
        case .threeD:
            show3DPreviewFor = obj
        default:
            break
        }
    }

    private func playDraftObject(_ obj: RichMediaObject) {
        if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
            playerController.playLocal(url: local, for: obj, ownerDocumentID: state.id)
            return
        }
        if let fileURL = state.documentURL {
            playerController.play(obj: obj, in: fileURL, password: state.currentPassword, ownerDocumentID: state.id)
        }
    }

    private func applyEditedObject(_ rawUpdated: RichMediaObject) {
        var updated = rawUpdated
        if let url = updated.sourceFileURL {
            updated.fileName = url.lastPathComponent
            updated.mimeType = PDFRichMediaService.mimeType(for: url, kind: updated.kind)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let sz = (attrs[.size] as? NSNumber)?.int64Value {
                updated.fileSize = sz
            }
            if updated.kind == .video && updated.posterJPEGData == nil {
                updated.posterJPEGData = PDFRichMediaService.videoPosterAndSuggestedSize(url: url).jpeg
            }
        }

        let targetPage = min(max(0, updated.pageIndex), max(0, doc.pageCount - 1))
        updated.pageIndex = targetPage
        let targetSize = richMediaDisplaySize(for: doc.page(at: targetPage))
        updated.rect = clampRect(updated.rect, to: targetSize)

        var map = objectsByPage
        var dirty = modifiedPages
        var oldPage: Int?
        for (pIdx, list) in map {
            if list.contains(where: { $0.id == updated.id }) {
                oldPage = pIdx
                break
            }
        }

        if let oldPage, oldPage != targetPage {
            map[oldPage]?.removeAll { $0.id == updated.id }
            map[targetPage, default: []].append(updated)
            dirty.insert(oldPage)
            dirty.insert(targetPage)
            objectsByPage = map
            modifiedPages = dirty
            state.currentPageIndex = targetPage
        } else {
            var list = map[targetPage] ?? []
            if let idx = list.firstIndex(where: { $0.id == updated.id }) {
                list[idx] = updated
            } else {
                list.append(updated)
            }
            map[targetPage] = list
            dirty.insert(targetPage)
            objectsByPage = map
            modifiedPages = dirty
        }
    }

    private func deleteSelected() {
        guard let selID = state.richMediaSelectedObjectID else { return }
        var map = objectsByPage
        var dirty = modifiedPages
        for (pageIdx, list) in map where list.contains(where: { $0.id == selID }) {
            map[pageIdx] = list.filter { $0.id != selID }
            dirty.insert(pageIdx)
            break
        }
        objectsByPage = map
        modifiedPages = dirty
        state.richMediaSelectedObjectID = nil
        playerController.stopIfPlaying(objectID: selID, ownerDocumentID: state.id)
    }

    // MARK: - 提交写盘（增量更新）

    private func applyToAllPages(exitAfter: Bool = false, afterSaveThenSaveToDisk: Bool = false) {
        guard hasDirtyDraft, let inputURL = state.documentURL else { return }
        guard !isApplying else { return }

        var fullObjects = objectsByPage
        let modified = Array(modifiedPages).sorted()
        for p in 0..<doc.pageCount where fullObjects[p] == nil {
            fullObjects[p] = []
        }
        let draft = RichMediaPageDraft(objectsByPage: fullObjects, modifiedPageIndices: Set(modified))
        let outURL = state.makeWorkingSnapshotURL(prefix: "richmedia")
        let password = state.currentPassword
        let keepPage = currentPageIndex
        isApplying = true
        playerController.stop(forOwnerDocumentID: state.id)

        Task.detached(priority: .userInitiated) {
            do {
                _ = try PDFRichMediaService.applyDraft(draft, to: inputURL, outputURL: outURL, password: password)
                let refreshedList = (try? PDFRichMediaService.listObjects(in: outURL, password: password))
                var refreshedGrouped: [Int: [RichMediaObject]] = [:]
                if let refreshedList {
                    for o in refreshedList { refreshedGrouped[o.pageIndex, default: []].append(o) }
                } else {
                    for (p, list) in fullObjects {
                        refreshedGrouped[p] = list.map { item in
                            var copy = item
                            copy.sourceFileURL = nil
                            return copy
                        }
                    }
                }
                await MainActor.run {
                    self.isApplying = false
                    self.state.openEditedResult(
                        url: outURL,
                        password: password,
                        actionName: "富媒体修改",
                        keepingPage: keepPage,
                        keepSaveTarget: true,
                        markUnsaved: true
                    )
                    self.state.richMediaObjectsByPage = refreshedGrouped
                    self.state.richMediaModifiedPages = []
                    self.state.richMediaLoadedURL = outURL
                    self.state.isRichMediaMode = !exitAfter
                    self.state.richMediaActiveTool = .select
                    self.state.showToast(exitAfter ? "已应用富媒体修改并退出编辑" : "已写入 \(modified.count) 页的富媒体修改，按 ⌘S 保存到文件")
                    if afterSaveThenSaveToDisk {
                        self.state.saveDocument()
                    }
                }
            } catch {
                await MainActor.run {
                    self.isApplying = false
                    self.state.errorMessage = "写入富媒体失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 设置视频封面引导弹窗（上传图片 / 展开视频拖动进度条选静帧）

struct RichMediaPosterPickerSheet: View {
    enum Mode: String, CaseIterable {
        case pickFrame = "从视频选帧"
        case uploadImage = "上传封面图片"
    }

    let videoURL: URL
    let defaultPosterJPEG: Data?
    let isNewVideo: Bool
    var onConfirm: (Data?) -> Void
    var onCancel: () -> Void

    @State private var mode: Mode = .pickFrame
    @State private var previewPlayer: AVPlayer?
    @State private var duration: Double = 0
    @State private var naturalSize: CGSize = .zero
    @State private var selectedSeconds: Double = 0
    @State private var isPlayingPreview = false
    @State private var capturedFrameJPEG: Data?
    @State private var uploadedJPEG: Data?
    @State private var uploadedFileName: String?
    @State private var errorText: String?
    @State private var timeObserver: Any?
    @State private var isScrubbing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置视频封面")
                        .font(.headline)
                    Text("\(videoURL.lastPathComponent)\(metadataLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            if mode == .pickFrame {
                framePickerContent
            } else {
                uploadImageContent
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button(isNewVideo ? "取消添加" : "取消") {
                    cleanupPlayer()
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if defaultPosterJPEG != nil {
                    Button("使用默认封面") {
                        cleanupPlayer()
                        onConfirm(defaultPosterJPEG)
                    }
                }

                Button("确认使用此封面") {
                    confirmSelection()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .onAppear {
            setupPlayer()
        }
        .onDisappear {
            cleanupPlayer()
        }
    }

    private var metadataLabel: String {
        var parts: [String] = []
        if naturalSize.width > 0 && naturalSize.height > 0 {
            parts.append("\(Int(naturalSize.width))×\(Int(naturalSize.height))")
        }
        if duration > 0 {
            parts.append(formatTime(duration))
        }
        return parts.isEmpty ? "" : "  ·  " + parts.joined(separator: "  ·  ")
    }

    private var framePickerContent: some View {
        VStack(spacing: 12) {
            ZStack {
                Color.black
                if let p = previewPlayer {
                    AVPlayerLayerRepresentable(
                        player: p,
                        onSingleClick: { togglePreviewPlay() },
                        onDoubleClick: {}
                    )
                } else if let data = defaultPosterJPEG, let img = NSImage(data: data) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.15), lineWidth: 1))

            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Button {
                        togglePreviewPlay()
                    } label: {
                        Image(systemName: isPlayingPreview ? "pause.fill" : "play.fill")
                            .frame(width: 22)
                    }
                    .help(isPlayingPreview ? "暂停" : "播放")

                    Text(formatTimePrecise(selectedSeconds))
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 62, alignment: .trailing)

                    Slider(
                        value: Binding(
                            get: { selectedSeconds },
                            set: { newVal in
                                selectedSeconds = newVal
                                seekPreview(to: newVal)
                            }
                        ),
                        in: 0...max(0.1, duration),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if editing && isPlayingPreview {
                                previewPlayer?.pause()
                                isPlayingPreview = false
                            }
                            if !editing {
                                seekPreview(to: selectedSeconds)
                            }
                        }
                    )

                    Text(formatTimePrecise(duration))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                }

                HStack(spacing: 8) {
                    Text("微调时间点：").font(.caption).foregroundStyle(.secondary)
                    Button("−1s") { stepPreview(-1.0) }.controlSize(.small)
                    Button("−0.1s") { stepPreview(-0.1) }.controlSize(.small)
                    Button("+0.1s") { stepPreview(0.1) }.controlSize(.small)
                    Button("+1s") { stepPreview(1.0) }.controlSize(.small)
                    Spacer()
                    Text("拖动进度条停留画面即设为封面")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var uploadImageContent: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
                if let data = uploadedJPEG, let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 42))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                        Text("尚未选择自定义封面图片")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("支持 JPG / PNG / HEIC / WebP / BMP / TIFF")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [6, 4])))

            HStack {
                if let uploadedFileName {
                    Label(uploadedFileName, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }
                Spacer()
                Button(uploadedJPEG == nil ? "选择封面图片…" : "重新选择图片…") {
                    pickCoverImage()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func setupPlayer() {
        let meta = PDFRichMediaService.videoMetadata(url: videoURL)
        duration = meta.duration
        naturalSize = meta.naturalSize

        let item = AVPlayerItem(url: videoURL)
        let p = AVPlayer(playerItem: item)
        p.actionAtItemEnd = .pause
        previewPlayer = p

        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { t in
            guard !isScrubbing else { return }
            let sec = t.seconds
            if sec.isFinite && sec >= 0 { selectedSeconds = sec }
        }
        // 初始停在推荐非黑帧附近（如 0.1s）
        let initSec = duration > 0 ? min(0.1, duration * 0.02) : 0
        selectedSeconds = initSec
        seekPreview(to: initSec)
    }

    private func cleanupPlayer() {
        if let token = timeObserver, let p = previewPlayer {
            p.removeTimeObserver(token)
        }
        timeObserver = nil
        previewPlayer?.pause()
        previewPlayer?.replaceCurrentItem(with: nil)
        previewPlayer = nil
    }

    private func togglePreviewPlay() {
        guard let p = previewPlayer else { return }
        if isPlayingPreview {
            p.pause()
            isPlayingPreview = false
        } else {
            if duration > 0 && selectedSeconds >= duration - 0.1 {
                seekPreview(to: 0)
            }
            p.play()
            isPlayingPreview = true
        }
    }

    private func seekPreview(to seconds: Double) {
        let clamped = duration > 0 ? min(max(0, seconds), max(0, duration - 0.02)) : max(0, seconds)
        selectedSeconds = clamped
        previewPlayer?.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func stepPreview(_ delta: Double) {
        if isPlayingPreview {
            previewPlayer?.pause()
            isPlayingPreview = false
        }
        seekPreview(to: selectedSeconds + delta)
    }

    private func pickCoverImage() {
        errorText = nil
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "选择视频封面图片（JPG / PNG / HEIC / WebP 等）"
        guard panel.runModal() == .OK, let imgURL = panel.url else { return }
        guard let jpeg = PDFRichMediaService.encodePosterImageToJPEG(url: imgURL, maxDimension: 1280) else {
            errorText = "无法解码所选图片，请换用 JPG 或 PNG 图片。"
            return
        }
        uploadedJPEG = jpeg
        uploadedFileName = imgURL.lastPathComponent
    }

    private func confirmSelection() {
        errorText = nil
        switch mode {
        case .uploadImage:
            guard let jpeg = uploadedJPEG else {
                errorText = "请先选择一张封面图片，或切换至「从视频选帧」/ 点「使用默认封面」。"
                return
            }
            cleanupPlayer()
            onConfirm(jpeg)
        case .pickFrame:
            let sec = selectedSeconds
            let url = videoURL
            let captured = PDFRichMediaService.extractVideoFrameJPEG(url: url, seconds: sec, maxDimension: 960)
            if captured == nil && defaultPosterJPEG == nil {
                errorText = "无法从当前视频时间点提取静帧，请尝试拖动到其他位置或上传自定义封面。"
                return
            }
            cleanupPlayer()
            onConfirm(captured ?? defaultPosterJPEG)
        }
    }

    private func formatTime(_ secs: Double) -> String {
        guard secs.isFinite && secs > 0 else { return "00:00" }
        let total = Int(secs.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private func formatTimePrecise(_ secs: Double) -> String {
        guard secs.isFinite && secs >= 0 else { return "00:00.0" }
        let m = Int(secs) / 60
        let s = secs - Double(m * 60)
        return String(format: "%02d:%04.1f", m, s)
    }
}

// MARK: - 纯矢量页面底图（按 CropBox ∩ MediaBox 绘制页面内容流，不含批注，拖动无残影）

private struct PurePageVectorBackdrop: NSViewRepresentable {
    let page: PDFPage?

    func makeNSView(context: Context) -> BackdropView {
        let v = BackdropView()
        v.page = page
        return v
    }

    func updateNSView(_ nsView: BackdropView, context: Context) {
        if nsView.page !== page {
            nsView.page = page
            nsView.needsDisplay = true
        }
    }

    final class BackdropView: NSView {
        var page: PDFPage?

        override var isOpaque: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(bounds)
            guard let page else { return }
            if let cgPage = page.pageRef {
                let media = cgPage.getBoxRect(.mediaBox)
                let crop = cgPage.getBoxRect(.cropBox)
                let inter = crop.intersection(media)
                let box = (!inter.isNull && !inter.isEmpty && inter.width > 0.5 && inter.height > 0.5) ? inter : media
                let w = abs(box.width), h = abs(box.height)
                guard w > 0, h > 0, bounds.width > 0, bounds.height > 0 else { return }
                let rot = CGPDFPageRenderer.normalizedRotation(Int(cgPage.rotationAngle))
                let dispW = (rot == 90 || rot == 270) ? h : w
                let dispH = (rot == 90 || rot == 270) ? w : h
                let scaleX = bounds.width / dispW
                let scaleY = bounds.height / dispH
                ctx.saveGState()
                ctx.clip(to: bounds)
                ctx.translateBy(x: bounds.minX, y: bounds.minY)
                ctx.scaleBy(x: scaleX, y: scaleY)
                switch rot {
                case 90:
                    ctx.translateBy(x: 0, y: w)
                    ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0))
                case 180:
                    ctx.translateBy(x: w, y: h)
                    ctx.rotate(by: .pi)
                case 270:
                    ctx.translateBy(x: h, y: 0)
                    ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0))
                default:
                    break
                }
                ctx.translateBy(x: -box.minX, y: -box.minY)
                ctx.drawPDFPage(cgPage)
                ctx.restoreGState()
            } else {
                page.draw(with: richMediaEffectiveBox(for: page), to: ctx)
            }
        }
    }
}

// MARK: - 富媒体对象属性编辑弹窗

struct RichMediaObjectEditorSheet: View {
    @State var obj: RichMediaObject
    @State private var replacementError: String?
    let pageCount: Int
    let allObjects: [RichMediaObject]
    let state: AppState
    var onRequestChangePoster: ((RichMediaObject) -> Void)? = nil
    var onSave: (RichMediaObject) -> Void
    @Environment(\.dismiss) private var dismiss

    init(object: RichMediaObject, pageCount: Int, allObjects: [RichMediaObject], state: AppState,
         onRequestChangePoster: ((RichMediaObject) -> Void)? = nil,
         onSave: @escaping (RichMediaObject) -> Void) {
        self._obj = State(initialValue: object)
        self.pageCount = pageCount
        self.allObjects = allObjects
        self.state = state
        self.onRequestChangePoster = onRequestChangePoster
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("富媒体属性 — \(obj.kind.displayName)")
                .font(.headline)

            Form {
                TextField("显示名称 / 按钮文字", text: $obj.title)
                TextField("文件名（保存在 PDF 内的名称）", text: $obj.fileName)

                if obj.kind != .button {
                    Toggle("进入页面时自动播放/激活", isOn: $obj.autoActivate)
                    HStack {
                        Text("替换内嵌文件：")
                        Text(obj.sourceFileURL?.lastPathComponent ?? obj.fileName)
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("重新选择文件…") { pickReplacement() }
                    }
                    if obj.kind == .video, let onRequestChangePoster {
                        HStack {
                            Text("视频封面：")
                            Text(obj.posterJPEGData != nil ? "已设置封面" : "默认画面")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("更换封面 / 选静帧…") {
                                onSave(obj)
                                dismiss()
                                DispatchQueue.main.async {
                                    onRequestChangePoster(obj)
                                }
                            }
                        }
                    }
                    if let replacementError {
                        Text(replacementError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if obj.kind == .button {
                    Picker("点击按钮执行", selection: $obj.buttonAction) {
                        ForEach(RichMediaButtonAction.allCases, id: \.self) { a in
                            Text(a.displayName).tag(a)
                        }
                    }

                    switch obj.buttonAction {
                    case .playMedia, .pauseMedia, .stopMedia:
                        Picker("目标富媒体", selection: Binding(
                            get: { obj.targetMediaID ?? "" },
                            set: { obj.targetMediaID = $0.isEmpty ? nil : $0 }
                        )) {
                            Text("自动选择（同页优先）").tag("")
                            ForEach(allObjects.filter { $0.kind == .video || $0.kind == .sound }) { mediaObj in
                                Text("第 \(mediaObj.pageIndex + 1) 页 · \(mediaObj.kind.displayName) · \(mediaObj.title)").tag(mediaObj.id)
                            }
                        }
                    case .openURL:
                        TextField("网址（仅支持 http / https / mailto）", text: $obj.targetURL)
                    case .goToPage:
                        Picker("跳转页码", selection: $obj.targetPageIndex) {
                            ForEach(0..<max(1, pageCount), id: \.self) { idx in
                                Text("第 \(idx + 1) 页").tag(idx)
                            }
                        }
                    case .openFile:
                        Picker("目标附件 / 富媒体", selection: Binding(
                            get: { obj.targetMediaID ?? "" },
                            set: { obj.targetMediaID = $0.isEmpty ? nil : $0 }
                        )) {
                            Text("请选择要定位的附件…").tag("")
                            ForEach(allObjects.filter { $0.kind != .button }) { targetObj in
                                Text("第 \(targetObj.pageIndex + 1) 页 · \(targetObj.kind.displayName) · \(targetObj.fileName.isEmpty ? targetObj.title : targetObj.fileName)")
                                    .tag(targetObj.id)
                            }
                        }
                        Text("点击按钮时将提取附件并在访达中选中定位（出于安全考虑不会自动执行）")
                            .font(.caption).foregroundStyle(.secondary)
                    case .none:
                        EmptyView()
                    }

                    ColorPicker("按钮颜色", selection: Binding(
                        get: { Color(nsColor: NSColor(hexString: obj.fillColorHex) ?? NSColor.systemBlue) },
                        set: { obj.fillColorHex = $0.toHexString() }
                    ), supportsOpacity: false)
                }

                Stepper("所在页：第 \(obj.pageIndex + 1) 页", value: $obj.pageIndex, in: 0...(max(1, pageCount) - 1))
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("确定") {
                    onSave(obj)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 480)
    }

    private func pickReplacement() {
        replacementError = nil
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        switch obj.kind {
        case .video:
            panel.allowedContentTypes = ["mp4", "m4v", "mov", "avi", "mkv", "webm", "mpg"].compactMap { UTType(filenameExtension: $0) }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [.movie] }
        case .sound:
            panel.allowedContentTypes = ["mp3", "wav", "m4a", "aac", "aiff", "caf", "flac", "ogg"].compactMap { UTType(filenameExtension: $0) }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [.audio] }
        case .threeD:
            panel.allowedContentTypes = [UTType(filenameExtension: "u3d"), UTType(filenameExtension: "prc")].compactMap { $0 }
        default:
            return
        }
        if panel.runModal() == .OK, let url = panel.url {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            obj.sourceFileURL = url
            obj.fileName = url.lastPathComponent
            obj.mimeType = PDFRichMediaService.mimeType(for: url, kind: obj.kind)
            obj.fileSize = sz
            if obj.kind == .threeD {
                obj.modelFormat = url.pathExtension.lowercased()
            } else if obj.kind == .video {
                obj.posterJPEGData = PDFRichMediaService.videoPosterAndSuggestedSize(url: url).jpeg
            }
            if obj.title.isEmpty { obj.title = url.deletingPathExtension().lastPathComponent }
        }
    }
}

// MARK: - 3D 模型预览面板

struct RichMedia3DPreviewSheet: View {
    let obj: RichMediaObject
    let fileURL: URL?
    let password: String?

    @State private var extractedURL: URL?
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("3D 模型 — \(obj.fileName)")
                .font(.headline)

            VStack(spacing: 14) {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 64))
                    .foregroundStyle(.green)
                Text("U3D / PRC 三维模型已嵌入 PDF")
                    .font(.subheadline.weight(.medium))
                Text("3D 模型体积：\(ByteCountFormatter.string(fromByteCount: obj.fileSize, countStyle: .file))\n格式：\(obj.modelFormat?.uppercased() ?? "U3D/PRC")\n\n说明：macOS 原生 3D 渲染器（SceneKit/ModelIO）不支持 U3D/PRC 专有格式，Adobe Acrobat 可原生旋转查看。\n在 GerbeePDF 中可提取模型文件，用支持 U3D/PRC 的 3D 查看器（如 Blender 配合插件）打开。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

            if let loadError { Text(loadError).font(.caption).foregroundStyle(.red) }

            HStack {
                Spacer()
                Button("提取模型到本地…") {
                    if extractedURL == nil {
                        if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
                            extractedURL = local
                        } else if let fileURL {
                            extractedURL = try? PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL, password: password)
                        }
                    }
                    guard let src = extractedURL else {
                        loadError = "提取模型文件失败（请先应用修改）"
                        return
                    }
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = obj.fileName.isEmpty ? "model.u3d" : obj.fileName
                    if panel.runModal() == .OK, let dest = panel.url {
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.copyItem(at: src, to: dest)
                    }
                }
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 400)
    }

    @Environment(\.dismiss) private var dismiss
}

// MARK: - 颜色 Hex 小工具

extension NSColor {
    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(calibratedRed: CGFloat((v >> 16) & 0xFF) / 255.0, green: CGFloat((v >> 8) & 0xFF) / 255.0, blue: CGFloat(v & 0xFF) / 255.0, alpha: 1)
    }
}

extension Color {
    func toHexString() -> String {
        let ns = NSColor(self).usingColorSpace(.deviceRGB) ?? .systemBlue
        let r = Int(round(ns.redComponent * 255))
        let g = Int(round(ns.greenComponent * 255))
        let b = Int(round(ns.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
