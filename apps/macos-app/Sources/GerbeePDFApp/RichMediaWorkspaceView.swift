// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFKit
import PDFCoreKit
import AVFoundation

/// 富媒体独立编辑通道（对标 Adobe Acrobat「富媒体」编辑工具栏）：
/// - 顶部独立富媒体工具条：添加 3D / 添加按钮 / 添加声音 / 添加视频 / 选择对象，以及应用修改 / 退出富媒体；
/// - 中间画布按 PDF 显示坐标渲染纯页面矢量底图（不含批注，拖动无残影）+ 富媒体对象外观与选中/缩放手柄；
/// - 所有修改先存为会话草稿，点「应用富媒体修改」（或 ⌘S 保存前自动提交）一次性增量写入 PDF，
///   接入现有撤销/重做、未保存标记与 ⌘S 原子落盘。
struct RichMediaWorkspaceView: View {
    let doc: PDFDocument
    @EnvironmentObject var state: AppState

    @State private var objectsByPage: [Int: [RichMediaObject]] = [:]
    @State private var modifiedPages: Set<Int> = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var isApplying = false
    @State private var editorZoom: CGFloat = 1.25
    @State private var statusBanner: String?

    // 拖动/缩放临时状态
    @State private var dragStartRect: CGRect?
    @State private var resizeStartRect: CGRect?
    @State private var editingObject: RichMediaObject?
    @State private var editingSourceURL: URL?
    @State private var showDeleteConfirm = false
    @State private var showDiscardAlert = false
    @State private var show3DPreviewFor: RichMediaObject?

    // 按钮放置时的默认动作设置（添加按钮弹小窗选择动作）
    @State private var pendingButtonPlacement: (pageIndex: Int, atPoint: CGPoint)?

    private var currentPageIndex: Int {
        min(max(0, state.currentPageIndex), max(0, doc.pageCount - 1))
    }

    private var hasDirtyDraft: Bool { !modifiedPages.isEmpty }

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
        .task(id: state.documentURL?.path ?? "") {
            loadObjects()
        }
        .onChange(of: state.currentPageIndex) { _, newPage in
            // 若在「添加」工具模式下翻页，保持当前工具以便连续插入
        }
        .onChange(of: modifiedPages) { _, newVal in
            state.isRichMediaDraftDirty = !newVal.isEmpty
        }
        .onAppear {
            state.isRichMediaDraftDirty = !modifiedPages.isEmpty
        }
        .onDisappear {
            // 若只是临时隐藏且存在未保存草稿，保留 isRichMediaDraftDirty 提示；
            // 若已退出富媒体模式则清空草稿标记
            if !state.isRichMediaMode {
                state.isRichMediaDraftDirty = false
            }
        }
        .onReceive(state.notifications.publisher(for: .gerbeeRichMediaRequestSave)) { _ in
            if hasDirtyDraft {
                applyToAllPages(afterSaveThenSaveToDisk: true)
            } else {
                state.isRichMediaDraftDirty = false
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
            RichMediaPlayerController.shared.stop()
        }
        .sheet(item: $editingObject) { obj in
            RichMediaObjectEditorSheet(object: obj, pageCount: doc.pageCount, allObjects: objectsByPage.values.flatMap { $0 }, state: state) { updated in
                applyEditedObject(updated)
            }
        }
        .alert("删除选中的富媒体对象？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { deleteSelected() }
        } message: {
            Text("删除后点「应用富媒体修改」或 ⌘S 写入文件，应用前可按 ⌘Z 撤销。")
        }
        .sheet(item: $show3DPreviewFor) { obj in
            RichMedia3DPreviewSheet(obj: obj, fileURL: state.documentURL, password: state.currentPassword)
        }
        .alert("放弃未应用的富媒体修改？", isPresented: $showDiscardAlert) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃修改并退出", role: .destructive) {
                modifiedPages.removeAll()
                objectsByPage.removeAll()
                RichMediaPlayerController.shared.stop()
                state.isRichMediaMode = false
                state.richMediaActiveTool = .select
            }
        } message: {
            Text("当前有 \(modifiedPages.count) 页的富媒体修改尚未应用。未应用前 ⌘Z 不会回退这些草稿修改。")
        }
    }

    // MARK: - 顶部富媒体专用工具栏（与截图一致）

    private var richMediaToolBar: some View {
        HStack(spacing: 6) {
            // 左侧青色竖条 + 富媒体标题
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
                if hasDirtyDraft {
                    // 自动应用未落盘草稿再退出（保证按 ⌘S 不丢用户修改）
                    applyToAllPages(exitAfter: true)
                } else {
                    RichMediaPlayerController.shared.stop()
                    state.isRichMediaMode = false
                    state.richMediaActiveTool = .select
                }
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
        case .video: return "嵌入 MP4 / MOV 视频到 PDF 页面并自动生成封面海报"
        case .select: return "点击选中富媒体对象后拖动位置、拖动四角/边缘缩放，双击编辑属性或播放"
        }
    }

    // MARK: - 属性 Inspector 条

    @ViewBuilder
    private var inspectorBar: some View {
        HStack(spacing: 12) {
            if let sel = selectedObjectBinding() {
                let obj = sel.wrappedValue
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
                .frame(maxWidth: 200)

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
                    .frame(maxWidth: 180)

                    ColorPicker("颜色", selection: Binding(
                        get: { Color(nsColor: NSColor(hexString: sel.wrappedValue.fillColorHex) ?? NSColor.systemBlue) },
                        set: { c in
                            var o = sel.wrappedValue
                            o.fillColorHex = c.toHexString()
                            sel.wrappedValue = o
                        }
                    ), supportsOpacity: false)
                    .frame(width: 100)
                } else if obj.kind == .video || obj.kind == .sound || obj.kind == .threeD {
                    Toggle("翻到此页自动播放", isOn: Binding(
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

                // 尺寸微调
                Text("宽").font(.caption).foregroundStyle(.secondary)
                TextField("", value: Binding(
                    get: { Double(sel.wrappedValue.rect.width.rounded()) },
                    set: { v in
                        var o = sel.wrappedValue
                        let ratio = o.rect.height / max(1, o.rect.width)
                        o.rect.size.width = CGFloat(min(max(24, v), 2000))
                        if obj.kind != .button { o.rect.size.height = o.rect.size.width * ratio }
                        sel.wrappedValue = o
                    }
                ), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 56)
                Text("高").font(.caption).foregroundStyle(.secondary)
                TextField("", value: Binding(
                    get: { Double(sel.wrappedValue.rect.height.rounded()) },
                    set: { v in
                        var o = sel.wrappedValue
                        o.rect.size.height = CGFloat(min(max(16, v), 2000))
                        sel.wrappedValue = o
                    }
                ), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 56)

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
                    Text("提示：点击页面上的视频/音频/3D/按钮选中对象后可拖动或缩放；双击按钮可配置动作，双击媒体可原地播放。")
                } else {
                    Text("已选择「\(state.richMediaActiveTool.title)」：在下方页面空白处点击即可放置（按 Esc 或切到「选择对象」取消放置模式）。")
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer(minLength: 0)
            // 缩放控件
            Button { editorZoom = max(0.5, editorZoom / 1.2) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.borderless)
            Text("\(Int((editorZoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 40)
            Button { editorZoom = min(4.0, editorZoom * 1.2) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .font(.caption)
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
                    LazyVStack(spacing: 20) {
                        ForEach(0..<doc.pageCount, id: \.self) { pageIdx in
                            pageCanvasView(pageIndex: pageIdx)
                                .id(pageIdx)
                        }
                    }
                    .padding(.vertical, 20)
                    .padding(.horizontal, 24)
                    .frame(minWidth: max(0, geo.size.width - 48), alignment: .center)
                }
                .background(Color(red: 0.92, green: 0.93, blue: 0.96))
                .onChange(of: state.currentPageIndex) { _, newVal in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newVal, anchor: .top)
                    }
                }
                .onKeyPress(keys: [.delete, .deleteForward, .escape]) { press in
                    if press.key == .escape {
                        state.richMediaActiveTool = .select
                        state.richMediaSelectedObjectID = nil
                        return .handled
                    }
                    if state.richMediaSelectedObjectID != nil {
                        showDeleteConfirm = true
                        return .handled
                    }
                    return .ignored
                }
            }
        }
    }

    private func pageCanvasView(pageIndex: Int) -> some View {
        let page = doc.page(at: pageIndex)
        let dispSize = page?.gerbeeDisplaySize ?? CGSize(width: 595, height: 842)
        let pageW = dispSize.width * editorZoom
        let pageH = dispSize.height * editorZoom
        let pageObjects = objectsByPage[pageIndex] ?? []

        return VStack(spacing: 4) {
            HStack {
                Text("第 \(pageIndex + 1) 页").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(dispSize.width)) × \(Int(dispSize.height)) pt").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: pageW)
            ZStack(alignment: .topLeading) {
                // 纯页面内容矢量底图（不含批注）
                PurePageVectorBackdrop(page: doc.page(at: pageIndex))
                    .frame(width: pageW, height: pageH)
                    .background(Color.white)
                    .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)

                // 透明命中层：点击放置新对象或取消选择
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: pageW, height: pageH)
                    .onTapGesture { location in
                        handleCanvasTap(pageIndex: pageIndex, locationInView: location, displaySize: dispSize)
                    }

                // 渲染富媒体对象（非选中对象）
                ForEach(pageObjects) { obj in
                    objectOverlayView(obj: obj, displaySize: dispSize)
                }

                // 正在预览播放的媒体播放器原位浮层
                if let activeObj = RichMediaPlayerController.shared.activeObject,
                   activeObj.pageIndex == pageIndex,
                   let player = RichMediaPlayerController.shared.player {
                    let p = frameRect(for: activeObj.rect, in: dispSize, scale: editorZoom)
                    ZStack(alignment: .topTrailing) {
                        RichMediaPlayerView(player: player, isAudioOnly: activeObj.kind == .sound, posterImage: nil)
                            .frame(width: max(160, p.width), height: max(80, p.height))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button {
                            RichMediaPlayerController.shared.stop()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white)
                                .shadow(radius: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                    }
                    .offset(x: min(p.minX, max(0, pageW - max(160, p.width))), y: min(p.minY, max(0, pageH - max(80, p.height))))
                    .zIndex(100)
                }
            }
            .frame(width: pageW, height: pageH)
            .clipped()
        }
    }

    @ViewBuilder
    private func objectOverlayView(obj: RichMediaObject, displaySize: CGSize) -> some View {
        let p = frameRect(for: obj.rect, in: displaySize, scale: editorZoom)
        let isSel = state.richMediaSelectedObjectID == obj.id

        ZStack(alignment: .topLeading) {
            RichMediaObjectCardView(obj: obj, isSelected: isSel, onPlayTapped: (obj.kind == .video || obj.kind == .sound) ? {
                playDraftObject(obj)
            } : nil)
                .frame(width: p.width, height: p.height)

            if isSel {
                // 在对象左上角坐标系内直接绘制 8 个手柄（不依赖 overlay 外部对齐）
                let hs: CGFloat = 9
                let corners: [(String, CGFloat, CGFloat)] = [
                    ("nw", 0, 0), ("n", 0.5, 0), ("ne", 1, 0),
                    ("e", 1, 0.5), ("se", 1, 1), ("s", 0.5, 1),
                    ("sw", 0, 1), ("w", 0, 0.5)
                ]
                ForEach(corners, id: \.0) { key, fx, fy in
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                        .frame(width: hs, height: hs)
                        .position(x: p.width * fx, y: p.height * fy)
                        .contentShape(Circle().scale(2.5))
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .local)
                                .onChanged { value in
                                    let pageIdx = obj.pageIndex
                                    updateDraftObject(obj.id, pageIndex: pageIdx) { current in
                                        if resizeStartRect == nil { resizeStartRect = current.rect }
                                        let sRect = resizeStartRect ?? current.rect
                                        let dx = value.translation.width / editorZoom
                                        let dy = value.translation.height / editorZoom
                                        var minX = sRect.minX, maxX = sRect.maxX, minY = sRect.minY, maxY = sRect.maxY
                                        if key.contains("w") { minX = min(maxX - 24, max(0, sRect.minX + dx)) }
                                        if key.contains("e") { maxX = max(minX + 24, min(displaySize.width, sRect.maxX + dx)) }
                                        // 视图顶部手柄（n, nw, ne）对应 PDF maxY 增大
                                        if key == "n" || key == "nw" || key == "ne" {
                                            maxY = min(displaySize.height, max(minY + 16, sRect.maxY - dy))
                                        }
                                        if key == "s" || key == "sw" || key == "se" {
                                            minY = max(0, min(maxY - 16, sRect.minY - dy))
                                        }
                                        current.rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                                        modifiedPages.insert(pageIdx)
                                    }
                                }
                                .onEnded { _ in resizeStartRect = nil }
                        )
                        .zIndex(60)
                }
            }
        }
        .frame(width: p.width, height: p.height)
        .contentShape(Rectangle())
        .offset(x: p.minX, y: p.minY)
        .zIndex(isSel ? 50 : 10)
        .simultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if resizeStartRect != nil { return }
                    let firstSelect = state.richMediaSelectedObjectID != obj.id
                    state.richMediaSelectedObjectID = obj.id
                    _ = firstSelect
                    updateDraftObject(obj.id, pageIndex: obj.pageIndex) { current in
                        if dragStartRect == nil { dragStartRect = current.rect }
                        let start = dragStartRect ?? current.rect
                        var r = current.rect
                        r.origin.x = start.origin.x + value.translation.width / editorZoom
                        r.origin.y = start.origin.y - value.translation.height / editorZoom
                        r = clampRect(r, to: displaySize)
                        current.rect = r
                        modifiedPages.insert(obj.pageIndex)
                    }
                }
                .onEnded { _ in dragStartRect = nil }
        )
        .onTapGesture(count: 2) {
            handleDoubleClick(obj)
        }
        .onTapGesture {
            state.richMediaSelectedObjectID = obj.id
        }
        .contextMenu {
            if obj.kind == .video || obj.kind == .sound {
                Button("播放预览") { playDraftObject(obj) }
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

    private func frameRect(for displayRect: CGRect, in pageSize: CGSize, scale: CGFloat) -> CGRect {
        // displayRect 是左下原点，SwiftUI ZStack(topLeading) 是左上原点
        let topY = pageSize.height - displayRect.maxY
        return CGRect(x: displayRect.minX * scale, y: topY * scale, width: displayRect.width * scale, height: displayRect.height * scale)
    }

    private func clampRect(_ r: CGRect, to pageSize: CGSize) -> CGRect {
        var r = r
        r.size.width = min(r.size.width, pageSize.width)
        r.size.height = min(r.size.height, pageSize.height)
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
            Text("⌘S 保存文档 · ⌘Z 撤销已应用修改 · Esc 切回选择对象")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 交互动作

    private func loadObjects() {
        isLoading = true
        guard let fileURL = state.documentURL else { isLoading = false; return }
        let pw = state.currentPassword
        let targetDoc = doc
        Task.detached(priority: .userInitiated) {
            let objs = (try? PDFRichMediaService.listObjects(in: fileURL, password: pw)) ?? []
            var grouped: [Int: [RichMediaObject]] = [:]
            for o in objs { grouped[o.pageIndex, default: []].append(o) }
            // 为新对象补上视频封面（若原 PDF 没有嵌入 JPEG 海报数据到模型）
            await MainActor.run {
                self.objectsByPage = grouped
                self.modifiedPages = []
                self.isLoading = false
    
            }
        }
    }

    private func extractPosterJPEGFromPDF(fileURL: URL, pageIndex: Int, objID: String) -> Data? {
        guard let up = try? PDFIncrementalUpdater(data: try Data(contentsOf: fileURL)) else { return nil }
        let pages = up.pageReferences()
        guard pageIndex >= 0, pageIndex < pages.count else { return nil }
        guard let pageDict = up.resolvedObject(pages[pageIndex].number)?.asDictionary,
              let annots = pageDict["Annots"]?.asArray else { return nil }
        for a in annots {
            guard case .ref(let ar) = a, let ad = up.object(ar.number)?.asDictionary, ad["NM"]?.asString == objID,
                  let ap = ad["AP"]?.asDictionary else { continue }
            let nStream: PDFValue?
            if case .ref(let nr) = ap["N"] { nStream = up.object(nr.number) } else { nStream = ap["N"] }
            guard case .stream(let fd, _, _) = nStream, let res = fd["Resources"]?.asDictionary, let xo = res["XObject"]?.asDictionary,
                  case .ref(let imRef) = xo["Im0"], case .stream(let imDict, let bytes, _) = up.object(imRef.number),
                  imDict["Filter"]?.asName == "DCTDecode" else { continue }
            return bytes
        }
        return nil
    }

    private func selectedObjectBinding() -> Binding<RichMediaObject>? {
        guard let selID = state.richMediaSelectedObjectID else { return nil }
        for (pageIdx, list) in objectsByPage {
            if let idx = list.firstIndex(where: { $0.id == selID }) {
                return Binding(
                    get: { self.objectsByPage[pageIdx]?.first(where: { $0.id == selID }) ?? objectsByPage[pageIdx]![idx] },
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
        objectsByPage[pageIndex] = list
        modifiedPages.insert(pageIndex)
    }

    private func updateDraftObjectWithoutDirty(_ id: String, pageIndex: Int, transform: (inout RichMediaObject) -> Void) {
        guard var list = objectsByPage[pageIndex], let idx = list.firstIndex(where: { $0.id == id }) else { return }
        var item = list[idx]
        transform(&item)
        list[idx] = item
        objectsByPage[pageIndex] = list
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
        let pdfY = displaySize.height - topY // 转换为左下原点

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
            objectsByPage[pageIndex, default: []].append(newBtn)
            modifiedPages.insert(pageIndex)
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
            panel.message = "选择要嵌入 PDF 的视频文件（MP4 兼容性最佳）"
        case .sound:
            panel.allowedContentTypes = ["mp3", "wav", "m4a", "aac", "aiff", "caf", "flac", "ogg"].compactMap { UTType(filenameExtension: $0) }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [.audio] }
            panel.message = "选择要嵌入 PDF 的声音/音频文件"
        case .threeD:
            panel.allowedContentTypes = [UTType(filenameExtension: "u3d"), UTType(filenameExtension: "prc")].compactMap { $0 }
            if panel.allowedContentTypes.isEmpty { panel.allowedContentTypes = [] }
            panel.message = "选择 U3D 或 PRC 格式的三维模型文件（可直接嵌入 Acrobat 支持的 /3D 批注）"
        default: return
        }
        guard panel.runModal() == .OK, let url = panel.url else {
            state.richMediaActiveTool = .select
            return
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if sz > PDFRichMediaService.maxEmbeddedFileBytes {
            state.errorMessage = RichMediaError.fileTooLarge(sz).localizedDescription
            return
        }

        let mime = PDFRichMediaService.mimeType(for: url, kind: kind)
        let w: CGFloat = kind == .threeD ? 220 : (kind == .sound ? 200 : 300)
        let h: CGFloat = kind == .threeD ? 200 : (kind == .sound ? 60 : 190)
        var posterData: Data? = nil
        var rw = w, rh = h
        if kind == .video {
            let info = PDFRichMediaService.videoPosterAndSuggestedSize(url: url)
            posterData = info.jpeg
            rw = info.suggestedWidth
            rh = info.suggestedHeight
        }
        let rect = clampRect(CGRect(x: tapPoint.x - rw / 2, y: tapPoint.y - rh / 2, width: rw, height: rh), to: displaySize)
        let obj = RichMediaObject(
            id: "\(kind.rawValue)-\(UUID().uuidString.prefix(8))",
            kind: kind, pageIndex: pageIndex, rect: rect,
            title: url.deletingPathExtension().lastPathComponent,
            fileName: url.lastPathComponent, mimeType: mime,
            fileSize: sz, autoActivate: false,
            modelFormat: kind == .threeD ? url.pathExtension.lowercased() : nil,
            sourceFileURL: url, posterJPEGData: posterData
        )
        objectsByPage[pageIndex, default: []].append(obj)
        modifiedPages.insert(pageIndex)
        state.richMediaSelectedObjectID = obj.id
        state.richMediaActiveTool = .select
        statusBanner = "已添加\(kind.displayName)到第 \(pageIndex + 1) 页草稿，点「应用修改」或 ⌘S 写入 PDF"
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
            let item = AVPlayerItem(url: local)
            RichMediaPlayerController.shared.player = AVPlayer(playerItem: item)
            RichMediaPlayerController.shared.activeObject = obj
            RichMediaPlayerController.shared.activeObjectID = obj.id
            RichMediaPlayerController.shared.player?.play()
            return
        }
        if let fileURL = state.documentURL {
            RichMediaPlayerController.shared.play(obj: obj, in: fileURL, password: state.currentPassword)
        }
    }

    private func applyEditedObject(_ updated: RichMediaObject) {
        updateDraftObject(updated.id, pageIndex: updated.pageIndex) { $0 = updated }
        if let url = updated.sourceFileURL {
            // 新选择了媒体文件则更新文件名/大小/MIME
            updateDraftObject(updated.id, pageIndex: updated.pageIndex) { o in
                o.fileName = url.lastPathComponent
                o.mimeType = PDFRichMediaService.mimeType(for: url, kind: o.kind)
                if o.kind == .video {
                    let info = PDFRichMediaService.videoPosterAndSuggestedSize(url: url)
                    o.posterJPEGData = info.jpeg
                }
            }
        }
    }

    private func deleteSelected() {
        guard let selID = state.richMediaSelectedObjectID else { return }
        for (pageIdx, list) in objectsByPage where list.contains(where: { $0.id == selID }) {
            objectsByPage[pageIdx] = list.filter { $0.id != selID }
            modifiedPages.insert(pageIdx)
            break
        }
        state.richMediaSelectedObjectID = nil
        if RichMediaPlayerController.shared.activeObjectID == selID {
            RichMediaPlayerController.shared.stop()
        }
    }

    // MARK: - 提交写盘（增量更新）

    private func applyToAllPages(exitAfter: Bool = false, afterSaveThenSaveToDisk: Bool = false) {
        guard hasDirtyDraft, let inputURL = state.documentURL else { return }
        guard !isApplying else { return }

        // 未修改页也带上已有对象列表（保持完整）
        var fullObjects = objectsByPage
        let modified = Array(modifiedPages).sorted()
        for p in 0..<doc.pageCount where fullObjects[p] == nil {
            fullObjects[p] = []
        }
        let draft = RichMediaPageDraft(objectsByPage: fullObjects, modifiedPageIndices: Set(modified))
        let outURL = state.makeWorkingSnapshotURL(prefix: "richmedia")
        let password = state.currentPassword
        isApplying = true
        RichMediaPlayerController.shared.stop()

        Task.detached(priority: .userInitiated) {
            do {
                _ = try PDFRichMediaService.applyDraft(draft, to: inputURL, outputURL: outURL, password: password)
                await MainActor.run {
                    self.isApplying = false
                    self.modifiedPages = []
                    self.state.isRichMediaDraftDirty = false
                    self.loadObjects()
                    self.state.openEditedResult(
                        url: outURL,
                        password: password,
                        actionName: "富媒体修改",
                        keepingPage: self.currentPageIndex,
                        keepSaveTarget: true,
                        markUnsaved: true
                    )
                    // 重新保留模式（openEditedResult 会重建 document 但保留 isRichMediaMode，因为 applyLoadedDocument 里重置了）
                    self.state.isRichMediaMode = !exitAfter
                    self.state.richMediaActiveTool = .select
                    self.state.showToast(exitAfter ? "已应用富媒体修改并退出编辑" : "已写入 \(modified.count) 页的富媒体修改，按 ⌘S 保存到文件")
                    if afterSaveThenSaveToDisk {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            self.state.saveDocument()
                        }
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

// MARK: - 纯矢量页面底图（只画页面内容流，不画批注，拖动富媒体时无残影）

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
            // CGContext.drawPDFPage 只渲染页面内容流，不渲染 /Annots（已经实测确认）
            if let cgPage = page.pageRef {
                let box = cgPage.getBoxRect(.mediaBox)
                CGPDFPageRenderer.drawPage(cgPage, in: bounds, context: ctx)
                _ = box
            } else {
                page.draw(with: .mediaBox, to: ctx)
            }
        }
    }
}

// MARK: - 富媒体对象属性编辑弹窗

struct RichMediaObjectEditorSheet: View {
    @State var obj: RichMediaObject
    let pageCount: Int
    let allObjects: [RichMediaObject]
    let state: AppState
    var onSave: (RichMediaObject) -> Void
    @Environment(\.dismiss) private var dismiss

    init(object: RichMediaObject, pageCount: Int, allObjects: [RichMediaObject], state: AppState, onSave: @escaping (RichMediaObject) -> Void) {
        self._obj = State(initialValue: object)
        self.pageCount = pageCount
        self.allObjects = allObjects
        self.state = state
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
                        TextField("网址（如 https://example.com）", text: $obj.targetURL)
                    case .goToPage:
                        Picker("跳转页码", selection: $obj.targetPageIndex) {
                            ForEach(0..<max(1, pageCount), id: \.self) { idx in
                                Text("第 \(idx + 1) 页").tag(idx)
                            }
                        }
                    case .openFile:
                        Text("点击按钮时尝试通过系统默认程序打开绑定的媒体对象（若目标不支持则播放预览）")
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
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        switch obj.kind {
        case .video:
            panel.allowedContentTypes = [.movie]
        case .sound:
            panel.allowedContentTypes = [.audio]
        case .threeD:
            panel.allowedContentTypes = [UTType(filenameExtension: "u3d"), UTType(filenameExtension: "prc")].compactMap { $0 }
        default:
            return
        }
        if panel.runModal() == .OK, let url = panel.url {
            obj.sourceFileURL = url
            obj.fileName = url.lastPathComponent
            obj.mimeType = PDFRichMediaService.mimeType(for: url, kind: obj.kind)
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
                        extractedURL = try? PDFRichMediaService.materializePlayableFile(for: obj, in: fileURL ?? URL(fileURLWithPath: "/"), password: password)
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
