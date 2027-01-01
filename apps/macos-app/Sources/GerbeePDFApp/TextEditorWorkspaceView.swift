// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import PDFKit
import AppKit

// MARK: - Adobe 风格交互式 PDF 文字编辑工作区

struct PDFTextEditorWorkspaceView: View {
    let doc: PDFDocument
    @EnvironmentObject var state: AppState

    // 草稿与缩放状态上移到 AppState（按标签独立），切换标签/视图重建不丢未应用修改
    private var blocksByPage: [Int: [EditableTextBlock]] {
        get { state.textEditBlocksByPage }
        nonmutating set { state.textEditBlocksByPage = newValue }
    }
    private var selectedBlockID: UUID? {
        get { state.textEditSelectedBlockID }
        nonmutating set { state.textEditSelectedBlockID = newValue }
    }
    @State private var hoveredBlockID: UUID?
    private var editorZoom: CGFloat {
        get { state.textEditEditorZoom }
        nonmutating set { state.textEditEditorZoom = newValue }
    }
    private var removeUnderlyingText: Bool {
        get { state.textEditRemoveUnderlyingText }
        nonmutating set { state.textEditRemoveUnderlyingText = newValue }
    }
    @State private var isLoadingPage: Bool = false
    @State private var scanInfoByPage: [Int: ScannedPageEditInfo] = [:]
    @State private var dragStartOrigin: CGPoint?
    @State private var resizeStartWidth: CGFloat?
    @State private var showDiscardAlert: Bool = false

    private let systemFamilies: [SystemFontFamilyOption] = PDFFontMatcher.availableSystemFontFamilies()

    private var currentPageIndex: Int {
        min(max(0, state.currentPageIndex), max(0, doc.pageCount - 1))
    }

    private var currentBlocks: [EditableTextBlock] {
        blocksByPage[currentPageIndex] ?? []
    }

    private var selectedBinding: Binding<EditableTextBlock>? {
        guard let selID = selectedBlockID,
              let currentList = blocksByPage[currentPageIndex],
              let initial = currentList.first(where: { $0.id == selID }) else {
            return nil
        }
        let pageIdx = currentPageIndex
        return Binding(
            get: {
                blocksByPage[pageIdx]?.first(where: { $0.id == selID }) ?? initial
            },
            set: { newVal in
                guard var list = blocksByPage[pageIdx],
                      let idx = list.firstIndex(where: { $0.id == selID }) else { return }
                let isTypingOnly = list[idx].editedText != newVal.editedText
                    && list[idx].editedBoundsDisplay == newVal.editedBoundsDisplay
                    && list[idx].selectedFontName == newVal.selectedFontName
                    && list[idx].fontSize == newVal.fontSize
                    && list[idx].colorRGBA == newVal.colorRGBA
                    && list[idx].isDeleted == newVal.isDeleted
                state.recordTextEditDraftSnapshot(coalesceTyping: isTypingOnly)
                list[idx] = newVal
                blocksByPage[pageIdx] = list
            }
        )
    }

    private var totalModifiedCount: Int {
        blocksByPage.values.reduce(0) { sum, list in
            sum + list.filter(\.isModified).count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            if let banner = scanBannerContent {
                Divider()
                scanBannerView(banner)
            }
            Divider()
            formattingInspectorBar
            Divider()
            editorCanvas
        }
        .task(id: "\(ObjectIdentifier(doc).hashValue)-\(currentPageIndex)") {
            await loadBlocksIfNeeded(pageIndex: currentPageIndex)
        }
        .onChange(of: state.documentURL) { _, _ in
            blocksByPage.removeAll()
            selectedBlockID = nil
        }
        .onReceive(state.notifications.publisher(for: .gerbeeZoomCommand)) { note in
            guard state.isTextEditMode, let cmd = note.object as? AppState.ZoomCommand else { return }
            switch cmd {
            case .zoomIn: editorZoom = min(16.0, editorZoom * 1.25)
            case .zoomOut: editorZoom = max(0.5, editorZoom / 1.25)
            case .actualSize: editorZoom = 1.0
            case .fitPage, .fitWidth: editorZoom = 1.25
            case .setScale(let s): editorZoom = min(max(0.5, s), 16.0)
            }
        }
        .alert("放弃未应用的文字修改？", isPresented: $showDiscardAlert) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃修改并退出", role: .destructive) {
                blocksByPage.removeAll()
                scanInfoByPage.removeAll()
                state.clearTextEditDraftHistory()
                selectedBlockID = nil
                state.isTextEditMode = false
            }
        } message: {
            Text("当前有 \(totalModifiedCount) 处文字修改尚未应用到文档。")
        }
    }

    // MARK: - 顶部操作条

    private var topActionBar: some View {
        HStack(spacing: 10) {
            Button {
                state.undoTextEditDraft()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!state.textEditCanUndoDraft)
            .help("撤销上一步编辑（移动/字号/颜色/文字/删除，⌘Z）")

            Button {
                state.redoTextEditDraft()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!state.textEditCanRedoDraft)
            .help("重做下一步编辑（⇧⌘Z）")

            Button {
                state.recordTextEditDraftSnapshot()
                blocksByPage[currentPageIndex] = nil
                scanInfoByPage[currentPageIndex] = nil
                selectedBlockID = nil
                Task { await loadBlocksIfNeeded(pageIndex: currentPageIndex, forceReload: true) }
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .help("重置本页未应用的修改（重新读取原始文字与位置）")

            Divider().frame(height: 16)

            Button {
                addNewTextBlock()
            } label: {
                Label("添加文字", systemImage: "plus.square.on.square")
            }

            Divider().frame(height: 16)

            HStack(spacing: 4) {
                Button {
                    stepPage(-1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentPageIndex <= 0)
                Text("第 \(currentPageIndex + 1) / \(doc.pageCount) 页")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 74)
                Button {
                    stepPage(1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(currentPageIndex >= doc.pageCount - 1)
            }

            Divider().frame(height: 16)

            HStack(spacing: 4) {
                Button {
                    editorZoom = max(0.5, editorZoom / 1.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)
                Menu {
                    ForEach([50, 75, 100, 125, 150, 200, 300, 400, 600, 800, 1200, 1600], id: \.self) { pct in
                        Button("\(pct)%") { editorZoom = CGFloat(pct) / 100.0 }
                    }
                } label: {
                    Text("\(Int(round(editorZoom * 100)))%")
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 42)
                }
                .menuStyle(.borderlessButton)
                Button {
                    editorZoom = min(16.0, editorZoom * 1.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)
            }

            Spacer()

            Toggle("清除旧字底稿", isOn: Binding(get: { state.textEditRemoveUnderlyingText }, set: { state.textEditRemoveUnderlyingText = $0 }))
                .toggleStyle(.checkbox)
                .font(.caption)
                .help("扫描件修改默认已通过局部背景修复擦除原字，无需开启此项；仅在混合页同时修改了原生矢量文字并希望旧字不可被搜索时开启（会将本页底稿转为 300 DPI 图像）。")

            Button("退出") {
                if totalModifiedCount > 0 {
                    showDiscardAlert = true
                } else {
                    state.isTextEditMode = false
                }
            }

            Button {
                applyAllEdits()
            } label: {
                Text(totalModifiedCount > 0 ? "应用修改（\(totalModifiedCount) 处）" : "应用修改")
            }
            .buttonStyle(.borderedProminent)
            .disabled(totalModifiedCount == 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - 字体与格式属性栏

    @ViewBuilder
    private var formattingInspectorBar: some View {
        if let blockBinding = selectedBinding {
            let block = blockBinding.wrappedValue
            let currentNSFont = NSFont(name: block.selectedFontName, size: 12) ?? NSFont.systemFont(ofSize: 12)
            let currentFamily = currentNSFont.familyName ?? block.fontMatch.matchedFamilyName
            let traits = NSFontManager.shared.traits(of: currentNSFont)
            let isBold = traits.contains(.boldFontMask)
            let isItalic = traits.contains(.italicFontMask)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    // 原始 PDF 字体 & 匹配状态徽标
                    if !block.isNewBlock {
                        HStack(spacing: 5) {
                            Image(systemName: block.fontMatch.quality == .exact ? "checkmark.seal.fill" : "wand.and.stars")
                                .foregroundStyle(block.fontMatch.quality == .exact ? .green : .orange)
                                .font(.caption)
                            Text("原字体: \(block.originalPDFFontName)")
                                .font(.caption)
                                .lineLimit(1)
                            Text(block.fontMatch.quality.displayBadge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (block.fontMatch.quality == .exact ? Color.green : Color.orange).opacity(0.16),
                                    in: Capsule()
                                )
                                .foregroundStyle(block.fontMatch.quality == .exact ? .green : .orange)
                        }
                        .help(block.fontMatch.reason)

                        Divider().frame(height: 16)
                    }

                    // 字体家族选择器（常用推荐置顶 + 全部系统字体）
                    Menu {
                        Section("常用中英文字体") {
                            ForEach(systemFamilies.filter(\.isRecommended)) { fam in
                                Button {
                                    applyFamily(fam, to: blockBinding, keepBold: isBold, keepItalic: isItalic)
                                } label: {
                                    HStack {
                                        Text(fam.displayName)
                                        if fam.familyName == currentFamily { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                        Section("全部系统字体") {
                            ForEach(systemFamilies.filter { !$0.isRecommended }) { fam in
                                Button {
                                    applyFamily(fam, to: blockBinding, keepBold: isBold, keepItalic: isItalic)
                                } label: {
                                    HStack {
                                        Text(fam.displayName)
                                        if fam.familyName == currentFamily { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(NSFontManager.shared.localizedName(forFamily: currentFamily, face: nil))
                                .lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                    }
                    .menuStyle(.borderlessButton)
                    .help("选择系统字体（已优先匹配最接近的字体）")

                    // 同家族字重/字型成员选择
                    let members = PDFFontMatcher.members(ofFamily: currentFamily)
                    if members.count > 1 {
                        Menu {
                            ForEach(members, id: \.postScriptName) { member in
                                Button {
                                    blockBinding.selectedFontName.wrappedValue = member.postScriptName
                                } label: {
                                    HStack {
                                        Text(member.faceName)
                                        if member.postScriptName == block.selectedFontName {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            let curFace = members.first(where: { $0.postScriptName == block.selectedFontName })?.faceName ?? "常规"
                            HStack(spacing: 3) {
                                Text(curFace).font(.caption).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                        }
                        .menuStyle(.borderlessButton)
                    }

                    // 粗体 / 斜体快捷按钮
                    HStack(spacing: 3) {
                        Button {
                            let next = PDFFontMatcher.fontByApplyingTraits(
                                fontName: block.selectedFontName, size: block.fontSize,
                                bold: !isBold, italic: isItalic
                            )
                            blockBinding.selectedFontName.wrappedValue = next.fontName
                        } label: {
                            Text("B").font(.system(size: 12, weight: .bold))
                                .frame(width: 22, height: 22)
                                .background(isBold ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.borderless)
                        .help("切换粗体")

                        Button {
                            let next = PDFFontMatcher.fontByApplyingTraits(
                                fontName: block.selectedFontName, size: block.fontSize,
                                bold: isBold, italic: !isItalic
                            )
                            blockBinding.selectedFontName.wrappedValue = next.fontName
                        } label: {
                            Text("I").font(.system(size: 12).italic())
                                .frame(width: 22, height: 22)
                                .background(isItalic ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.borderless)
                        .help("切换斜体")
                    }

                    // 字号控制（支持手动键入整数/一位小数 6~144、加减微调与下拉预设）
                    FontSizeInputControl(blockID: block.id, fontSize: blockBinding.fontSize)

                    Divider().frame(height: 16)

                    // 文字颜色（快速预设色板 + 安全自定义 ColorPicker）
                    InlineColorSwatchButton(
                        title: "字色",
                        rgba: block.colorRGBA,
                        binding: colorBinding(for: blockBinding.colorRGBA)
                    )
                    .help("设置文字颜色")

                    // 背景遮盖方式
                    Menu {
                        Button("恢复自动采样底色") {
                            blockBinding.backgroundColorRGBA.wrappedValue = block.originalBackgroundColorRGBA ?? [1, 1, 1, 1]
                        }
                        Button("纯白遮盖 (#FFFFFF)") {
                            blockBinding.backgroundColorRGBA.wrappedValue = [1, 1, 1, 1]
                        }
                        Button("透明背景（仅叠加文字）") {
                            blockBinding.backgroundColorRGBA.wrappedValue = nil
                        }
                    } label: {
                        Label(block.backgroundColorRGBA == nil ? "透明底" : "遮盖底色", systemImage: "rectangle.fill")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .help("设置替换原文字时使用的遮盖底色")

                    if let bgRGBA = block.backgroundColorRGBA {
                        InlineColorSwatchButton(
                            title: "底色",
                            rgba: bgRGBA,
                            binding: optionalColorBinding(for: blockBinding.backgroundColorRGBA)
                        )
                        .help("微调遮盖底色")
                    }

                    if !block.isNewBlock && block.isModified {
                        Button("还原此块") {
                            var restored = block
                            restored.restoreOriginal()
                            blockBinding.wrappedValue = restored
                        }
                        .font(.caption)
                    }

                    Button(role: .destructive) {
                        deleteBlock(block.id)
                    } label: {
                        Label("删除", systemImage: "trash")
                            .font(.caption)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "character.cursor.ibeam")
                    .foregroundStyle(.secondary)
                Text("点击页面上的虚线文字框即可直接修改内容并匹配/切换字体；也可点上方「添加文字」在任意位置插入新文本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if isLoadingPage {
                    ProgressView().controlSize(.small)
                    Text("正在识别页面文字与字体…").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    // MARK: - 矢量页面画布与可编辑文本框叠加层

    @ViewBuilder
    private var editorCanvas: some View {
        if let page = doc.page(at: currentPageIndex) {
            let dispSize = page.gerbeeDisplaySize
            let canvasW = dispSize.width * editorZoom
            let canvasH = dispSize.height * editorZoom

            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    VectorPDFPageBackdrop(page: page)
                        .frame(width: canvasW, height: canvasH)
                        .background(Color.white)
                        .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedBlockID = nil
                        }

                    ForEach(currentBlocks) { block in
                        // 扫描块无论是否选中都保留原字；只有被删除字符生成局部补丁，改字/调样式才擦除整行。
                        if block.isScannedBlock, !block.isNewBlock,
                           block.isModified {
                            let z = editorZoom
                            if block.preservesScannedPixels {
                                let delRects = block.pureDeletionPatchRects(pageSize: dispSize)
                                ForEach(Array(delRects.enumerated()), id: \.offset) { _, pr in
                                    ScannedPatchPreviewView(page: page, displayRect: pr, scale: z, lossless: true)
                                        .allowsHitTesting(false)
                                }
                            } else {
                                let pr = block.erasePatchRectDisplay ?? block.originalBoundsDisplay.insetBy(dx: -2, dy: -2)
                                ScannedPatchPreviewView(page: page, displayRect: pr, scale: z, lossless: false)
                                    .allowsHitTesting(false)
                            }
                        }
                        // 原生文字块：被选中、修改或删除时在原始位置覆盖精确采样背景色块
                        if !block.isScannedBlock, !block.isNewBlock,
                           (block.isDeleted || selectedBlockID == block.id || block.isModified),
                           let bg = block.backgroundColorRGBA {
                            let z = editorZoom
                            let origX = max(0, block.originalBoundsDisplay.minX * z - 2)
                            let origTopY = max(0, (dispSize.height - block.originalBoundsDisplay.maxY) * z - 1.5)
                            let origW = max(24, block.originalBoundsDisplay.width * z + 4)
                            let origH = max(14, block.originalBoundsDisplay.height * z + 3)
                            Rectangle()
                                .fill(Color(red: bg[0], green: bg[1], blue: bg[2], opacity: bg.count >= 4 ? bg[3] : 1))
                                .frame(width: origW, height: origH)
                                .offset(x: origX, y: origTopY)
                                .allowsHitTesting(false)
                        }
                        if !block.isDeleted {
                            blockOverlay(block: block, pageSize: dispSize)
                        }
                    }
                }
                .frame(width: canvasW, height: canvasH)
                .padding(28)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
        } else {
            Text("无法加载当前页面").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func blockOverlay(block: EditableTextBlock, pageSize: CGSize) -> some View {
        let isSelected = selectedBlockID == block.id
        let isHovered = hoveredBlockID == block.id
        let z = editorZoom

        // 当文字较长或修改过时按字体实际换行尺寸扩展高度，保证编辑时所见即所得
        let rawX = block.editedBoundsDisplay.minX * z
        let rawTopY = (pageSize.height - block.editedBoundsDisplay.maxY) * z
        let boxW = max(36, block.editedBoundsDisplay.width * z)
        let boxH = max(18, block.editedBoundsDisplay.height * z)

        let bgColor: Color = {
            guard let bg = block.backgroundColorRGBA else { return .clear }
            return Color(red: bg[0], green: bg[1], blue: bg[2], opacity: bg.count >= 4 ? bg[3] : 1)
        }()
        let fgNSColor = NSColor(
            srgbRed: block.colorRGBA[0],
            green: block.colorRGBA[1],
            blue: block.colorRGBA[2],
            alpha: block.colorRGBA.count >= 4 ? block.colorRGBA[3] : 1
        )
        let scaledNSFont = NSFont(name: block.selectedFontName, size: max(4, block.fontSize * z))
            ?? NSFont.systemFont(ofSize: max(4, block.fontSize * z))

        ZStack(alignment: .topLeading) {
            if isSelected, let binding = selectedBinding {
                Group {
                    if block.isScannedBlock {
                        ScannedInlineTextEditor(
                            block: binding,
                            pageSize: pageSize,
                            zoom: z,
                            undoDraft: { state.undoTextEditDraft() },
                            redoDraft: { state.redoTextEditDraft() }
                        )
                        .id(block.id)
                    } else {
                        InlineEditableNSTextView(
                            text: binding.editedText,
                            font: scaledNSFont,
                            textColor: fgNSColor
                        )
                    }
                }
                .frame(width: boxW + 8)
                .frame(minHeight: boxH + 6)
                .fixedSize(horizontal: false, vertical: true)
                .background(block.isScannedBlock ? Color.clear : (block.backgroundColorRGBA == nil ? Color.white.opacity(0.65) : bgColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(Color.accentColor, lineWidth: 1.5)
                )
                // 左上角拖动移动句柄
                .overlay(alignment: .topLeading) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.accentColor, in: Circle())
                        .offset(x: -10, y: -10)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    if dragStartOrigin == nil {
                                        dragStartOrigin = block.editedBoundsDisplay.origin
                                    }
                                    if let start = dragStartOrigin {
                                        var updated = binding.wrappedValue
                                        updated.editedBoundsDisplay.origin.x = max(0, min(pageSize.width - 20, start.x + value.translation.width / z))
                                        updated.editedBoundsDisplay.origin.y = max(0, min(pageSize.height - 10, start.y - value.translation.height / z))
                                        binding.wrappedValue = updated
                                    }
                                }
                                .onEnded { _ in
                                    dragStartOrigin = nil
                                }
                        )
                        .help("拖动调整文字位置")
                }
                // 右边缘拉宽句柄
                .overlay(alignment: .trailing) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor)
                        .frame(width: 5, height: min(22, max(12, boxH * 0.7)))
                        .offset(x: 4)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    if resizeStartWidth == nil {
                                        resizeStartWidth = block.editedBoundsDisplay.width
                                    }
                                    if let sw = resizeStartWidth {
                                        var updated = binding.wrappedValue
                                        updated.editedBoundsDisplay.size.width = max(24, min(pageSize.width - updated.editedBoundsDisplay.minX, sw + value.translation.width / z))
                                        binding.wrappedValue = updated
                                    }
                                }
                                .onEnded { _ in
                                    resizeStartWidth = nil
                                }
                        )
                        .help("向右拖动加宽文本框")
                }
            } else if block.isModified {
                if block.preservesScannedPixels {
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: boxW, height: boxH)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.green.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { selectedBlockID = block.id }
                } else {
                    Text(block.editedText)
                        .font(Font(scaledNSFont))
                        .kerning(block.isScannedBlock ? block.characterSpacing * z : 0)
                        .foregroundStyle(Color(nsColor: fgNSColor))
                        .lineSpacing(1)
                        .frame(width: block.isScannedBlock ? boxW + 30 : boxW + 6, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(block.backgroundColorRGBA == nil || block.isScannedBlock ? Color.clear : bgColor)
                        .rotationEffect(.radians(block.isScannedBlock ? Double(-block.skewAngleRadians) : 0), anchor: .bottomLeading)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.green.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { selectedBlockID = block.id }
                }
            } else {
                Rectangle()
                    .fill(isHovered ? Color.accentColor.opacity(0.09) : Color.clear)
                    .frame(width: boxW, height: boxH)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(
                                isHovered ? Color.accentColor : Color.accentColor.opacity(0.32),
                                style: StrokeStyle(lineWidth: isHovered ? 1.2 : 0.8, dash: [3, 2])
                            )
                    )
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredBlockID = hovering ? block.id : (hoveredBlockID == block.id ? nil : hoveredBlockID)
                    }
                    .onTapGesture {
                        selectedBlockID = block.id
                    }
            }
        }
        .offset(x: rawX, y: rawTopY)
    }

    // MARK: - 业务动作

    private func loadBlocksIfNeeded(pageIndex: Int, forceReload: Bool = false) async {
        guard forceReload || blocksByPage[pageIndex] == nil, let url = state.documentURL else { return }
        let password = state.currentPassword
        await MainActor.run { isLoadingPage = true }
        let result = await Task.detached(priority: .userInitiated) {
            try? PDFTextEditService.extractEditableBlocksWithScanInfo(url: url, pageIndex: pageIndex, password: password)
        }.value
        await MainActor.run {
            if forceReload || blocksByPage[pageIndex] == nil {
                blocksByPage[pageIndex] = result?.blocks ?? []
                scanInfoByPage[pageIndex] = result?.scanInfo
            }
            isLoadingPage = false
        }
    }

    private struct ScanBannerInfo {
        let icon: String
        let color: Color
        let title: String
        let detail: String?
    }

    private var scanBannerContent: ScanBannerInfo? {
        guard let info = scanInfoByPage[currentPageIndex], info.isScannedPage || info.isMixedPage || info.ocrLineCount > 0 else {
            return nil
        }
        var detailParts: [String] = []
        if info.lowConfidenceCount > 0 {
            detailParts.append("\(info.lowConfidenceCount) 处置信度较低，请核对识别文字")
        }
        if info.complexBackgroundCount > 0 {
            detailParts.append("\(info.complexBackgroundCount) 处背景较复杂（如印章/彩色底纹），修改时请检查背景与字色")
        }
        if info.isScannedPage {
            if let fail = info.failureMessage {
                return ScanBannerInfo(icon: "exclamationmark.triangle.fill", color: .orange,
                                      title: "扫描页：OCR 未识别到可编辑文字", detail: fail)
            }
            return ScanBannerInfo(
                icon: detailParts.isEmpty ? "viewfinder" : "exclamationmark.triangle.fill",
                color: detailParts.isEmpty ? .blue : .orange,
                title: "扫描件智能编辑：已本地识别 \(info.ocrLineCount) 行文字（自动匹配近原字体、字号、字距与墨色）",
                detail: detailParts.isEmpty ? "直接点击文字修改或拖动移动；应用修改时会自动按纸张底纹修复原字区域、保留表格线与印章。" : detailParts.joined(separator: "；")
            )
        }
        return ScanBannerInfo(
            icon: "square.2.layers.3d",
            color: .blue,
            title: "混合页编辑：已合并 \(info.ocrLineCount) 行扫描区域 OCR 文字与原有文本层",
            detail: detailParts.isEmpty ? "已自动去重，避免扫描区域与文本层重复识别。" : detailParts.joined(separator: "；")
        )
    }

    private func scanBannerView(_ info: ScanBannerInfo) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: info.icon).foregroundStyle(info.color).font(.caption)
                Text(info.title).font(.caption.weight(.medium)).foregroundStyle(info.color)
                if isLoadingPage {
                    ProgressView().controlSize(.mini)
                }
            }
            if let d = info.detail {
                Text(d).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(info.color.opacity(0.08))
    }

    private func stepPage(_ delta: Int) {
        let target = min(max(0, currentPageIndex + delta), max(0, doc.pageCount - 1))
        guard target != currentPageIndex else { return }
        selectedBlockID = nil
        state.currentPageIndex = target
    }

    private func addNewTextBlock() {
        state.recordTextEditDraftSnapshot()
        guard let page = doc.page(at: currentPageIndex) else { return }
        let dispSize = page.gerbeeDisplaySize
        let defaultW: CGFloat = min(220, max(120, dispSize.width * 0.4))
        let defaultH: CGFloat = 24
        let rect = CGRect(
            x: max(20, (dispSize.width - defaultW) / 2),
            y: max(20, (dispSize.height - defaultH) / 2),
            width: defaultW,
            height: defaultH
        )
        let match = PDFFontMatcher.match(pdfFontName: "PingFangSC-Regular", sampleText: "新文本", size: 16)
        let newBlock = EditableTextBlock(
            pageIndex: currentPageIndex,
            originalText: "",
            editedText: "请输入文字",
            originalBoundsDisplay: rect,
            editedBoundsDisplay: rect,
            originalPDFFontName: match.matchedFontName,
            fontMatch: match,
            selectedFontName: match.matchedFontName,
            originalFontSize: 16,
            fontSize: 16,
            originalColorRGBA: [0, 0, 0, 1],
            colorRGBA: [0, 0, 0, 1],
            backgroundColorRGBA: nil,
            isNewBlock: true
        )
        var list = blocksByPage[currentPageIndex] ?? []
        list.append(newBlock)
        blocksByPage[currentPageIndex] = list
        selectedBlockID = newBlock.id
    }

    private func deleteBlock(_ id: UUID) {
        state.recordTextEditDraftSnapshot()
        guard var list = blocksByPage[currentPageIndex],
              let idx = list.firstIndex(where: { $0.id == id }) else { return }
        if list[idx].isNewBlock {
            list.remove(at: idx)
        } else {
            list[idx].isDeleted = true
        }
        blocksByPage[currentPageIndex] = list
        if selectedBlockID == id { selectedBlockID = nil }
    }

    private func applyFamily(_ fam: SystemFontFamilyOption, to binding: Binding<EditableTextBlock>, keepBold: Bool, keepItalic: Bool) {
        let styled = PDFFontMatcher.fontByApplyingTraits(
            fontName: fam.defaultPostScriptName,
            size: binding.wrappedValue.fontSize,
            bold: keepBold,
            italic: keepItalic
        )
        binding.selectedFontName.wrappedValue = styled.fontName
    }

    private func colorBinding(for rgbaBinding: Binding<[CGFloat]>) -> Binding<Color> {
        Binding(
            get: {
                let c = rgbaBinding.wrappedValue
                return Color(.sRGB, red: c[0], green: c[1], blue: c[2], opacity: c.count >= 4 ? c[3] : 1)
            },
            set: { color in
                if let ns = NSColor(color).usingColorSpace(.sRGB) {
                    let next: [CGFloat] = [ns.redComponent, ns.greenComponent, ns.blueComponent, ns.alphaComponent]
                    let old = rgbaBinding.wrappedValue
                    let diff = zip(old, next).map { abs($0 - $1) }.max() ?? 1
                    if old.count != next.count || diff > 0.0015 {
                        rgbaBinding.wrappedValue = next
                    }
                }
            }
        )
    }

    private func optionalColorBinding(for rgbaBinding: Binding<[CGFloat]?>) -> Binding<Color> {
        Binding(
            get: {
                let c = rgbaBinding.wrappedValue ?? [1, 1, 1, 1]
                return Color(.sRGB, red: c[0], green: c[1], blue: c[2], opacity: c.count >= 4 ? c[3] : 1)
            },
            set: { color in
                if let ns = NSColor(color).usingColorSpace(.sRGB) {
                    let next: [CGFloat] = [ns.redComponent, ns.greenComponent, ns.blueComponent, ns.alphaComponent]
                    let old = rgbaBinding.wrappedValue ?? [1, 1, 1, 1]
                    let diff = zip(old, next).map { abs($0 - $1) }.max() ?? 1
                    if rgbaBinding.wrappedValue == nil || old.count != next.count || diff > 0.0015 {
                        rgbaBinding.wrappedValue = next
                    }
                }
            }
        )
    }

    private func applyAllEdits() {
        guard let url = state.documentURL else { return }
        let snapshotEdits = blocksByPage
        let password = state.currentPassword
        let cleanOld = removeUnderlyingText
        let out = state.makeWorkingSnapshotURL(prefix: "textedit")
        let count = totalModifiedCount
        let keepPage = currentPageIndex

        state.runTask("正在应用 \(count) 处文字编辑…", onSuccess: { _ in
            Task { @MainActor in
                blocksByPage.removeAll()
                scanInfoByPage.removeAll()
                state.clearTextEditDraftHistory()
                selectedBlockID = nil
                state.isTextEditMode = false
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "编辑 PDF 文字（\(count) 处）",
                    keepingPage: keepPage,
                    selectedPages: state.selectedPages,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PDFTextEditService.applyEdits(
                url: url,
                editsByPage: snapshotEdits,
                removeUnderlyingText: cleanOld,
                outputURL: out,
                password: password,
                progress: progress
            )
            return "已应用 \(count) 处文字编辑（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 矢量 PDF 页面背景画布（任意缩放比例均保持锐利矢量渲染）

private struct VectorPDFPageBackdrop: NSViewRepresentable {
    let page: PDFPage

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

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(bounds)
            guard let page else { return }
            let dispSize = page.gerbeeDisplaySize
            guard dispSize.width > 0, dispSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
            ctx.saveGState()
            ctx.scaleBy(x: bounds.width / dispSize.width, y: bounds.height / dispSize.height)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
        }
    }
}

// MARK: - 原位可编辑 NSTextView（实时反映所选字体、字号与颜色）

private struct InlineEditableNSTextView: NSViewRepresentable {
    @Binding var text: String
    let font: NSFont
    let textColor: NSColor

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let tv = AutoSizingTextView()
        tv.delegate = context.coordinator
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.usesFontPanel = false
        tv.usesRuler = false
        tv.usesInspectorBar = false
        tv.allowsUndo = true
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.font = font
        tv.textColor = textColor
        tv.string = text
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
        }
        return tv
    }

    func updateNSView(_ nsView: NSTextView, context: Context) {
        context.coordinator.parent = self
        var changed = false
        if nsView.font != font {
            nsView.font = font
            changed = true
        }
        if nsView.textColor != textColor {
            nsView.textColor = textColor
        }
        if nsView.string != text {
            nsView.string = text
            changed = true
        }
        if changed {
            nsView.invalidateIntrinsicContentSize()
        }
    }

    final class AutoSizingTextView: NSTextView {
        override func changeColor(_ sender: Any?) {
            // 阻止 NSColorPanel 沿响应链直接回调 NSTextView.changeColor(_:)，避免与 SwiftUI ColorPicker 形成无限重绘死循环
        }

        override func changeFont(_ sender: Any?) {
            // 字体统一由工具栏控制，阻止 NSFontPanel 绕过状态直接改写
        }

        override var intrinsicContentSize: NSSize {
            guard let lm = layoutManager, let tc = textContainer else { return super.intrinsicContentSize }
            lm.ensureLayout(for: tc)
            let rect = lm.usedRect(for: tc)
            return NSSize(width: NSView.noIntrinsicMetric, height: max(18, ceil(rect.height)))
        }

        override func didChangeText() {
            super.didChangeText()
            invalidateIntrinsicContentSize()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: InlineEditableNSTextView
        init(_ parent: InlineEditableNSTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if parent.text != tv.string {
                parent.text = tv.string
            }
            tv.invalidateIntrinsicContentSize()
        }
    }
}

// MARK: - 可手动输入字号数值的字号控件（支持整数/一位小数 6~144 + 预设菜单 + 加减微调）

private struct FontSizeInputControl: View {
    let blockID: UUID
    @Binding var fontSize: CGFloat
    @State private var inputText: String = ""
    @FocusState private var isFocused: Bool

    private static let presets = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 36, 48, 64, 72]

    private static func format(_ value: CGFloat) -> String {
        let rounded = (value * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.05 {
            return "\(Int(rounded.rounded()))"
        }
        return String(format: "%.1f", rounded)
    }

    private func commitInput() {
        let cleaned = inputText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "pt", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(cleaned), parsed.isFinite {
            let clamped = min(144.0, max(6.0, (parsed * 10).rounded() / 10))
            if abs(CGFloat(clamped) - fontSize) > 0.01 {
                fontSize = CGFloat(clamped)
            }
            inputText = Self.format(CGFloat(clamped))
        } else {
            inputText = Self.format(fontSize)
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Button {
                isFocused = false
                fontSize = max(6, ((fontSize - 1) * 10).rounded() / 10)
            } label: { Image(systemName: "minus") }
            .buttonStyle(.borderless)
            .help("减小字号")

            HStack(spacing: 2) {
                TextField("", text: $inputText)
                    .textFieldStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(width: 34)
                    .focused($isFocused)
                    .onSubmit {
                        commitInput()
                        isFocused = false
                    }
                Text("pt")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Menu {
                    ForEach(Self.presets, id: \.self) { sz in
                        Button("\(sz) pt") {
                            isFocused = false
                            fontSize = CGFloat(sz)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 16)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(isFocused ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: isFocused ? 1.2 : 0.75)
            )
            .help("直接输入字号数值（6~144，支持一位小数，回车生效）或点击下拉选择预设")

            Button {
                isFocused = false
                fontSize = min(144, ((fontSize + 1) * 10).rounded() / 10)
            } label: { Image(systemName: "plus") }
            .buttonStyle(.borderless)
            .help("增大字号")
        }
        .onAppear {
            inputText = Self.format(fontSize)
        }
        .onChange(of: blockID) { _, _ in
            isFocused = false
            inputText = Self.format(fontSize)
        }
        .onChange(of: fontSize) { _, newVal in
            if !isFocused {
                inputText = Self.format(newVal)
            }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused {
                commitInput()
            }
        }
    }
}

// MARK: - 快速颜色选择面板（预设色板 + 自定义 ColorPicker，防止 NSColorPanel 直连 NSTextView 卡死）

private struct InlineColorSwatchButton: View {
    let title: String
    let rgba: [CGFloat]
    let binding: Binding<Color>
    @State private var showPopover = false

    private static let presets: [(name: String, color: Color)] = [
        ("纯黑", Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1)),
        ("深灰", Color(.sRGB, red: 0.28, green: 0.28, blue: 0.28, opacity: 1)),
        ("中灰", Color(.sRGB, red: 0.55, green: 0.55, blue: 0.55, opacity: 1)),
        ("纯白", Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)),
        ("红色", Color(.sRGB, red: 0.85, green: 0.14, blue: 0.14, opacity: 1)),
        ("橙色", Color(.sRGB, red: 0.92, green: 0.45, blue: 0.08, opacity: 1)),
        ("黄色", Color(.sRGB, red: 0.88, green: 0.72, blue: 0.05, opacity: 1)),
        ("绿色", Color(.sRGB, red: 0.12, green: 0.62, blue: 0.26, opacity: 1)),
        ("青色", Color(.sRGB, red: 0.08, green: 0.60, blue: 0.68, opacity: 1)),
        ("蓝色", Color(.sRGB, red: 0.08, green: 0.38, blue: 0.90, opacity: 1)),
        ("靛蓝", Color(.sRGB, red: 0.32, green: 0.24, blue: 0.82, opacity: 1)),
        ("紫色", Color(.sRGB, red: 0.58, green: 0.22, blue: 0.78, opacity: 1)),
    ]

    private var previewColor: Color {
        let r = rgba.count > 0 ? rgba[0] : 0
        let g = rgba.count > 1 ? rgba[1] : 0
        let b = rgba.count > 2 ? rgba[2] : 0
        let a = rgba.count > 3 ? rgba[3] : 1
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(previewColor)
                    .frame(width: 15, height: 15)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.28), lineWidth: 0.75))
                Text(title)
                    .font(.caption)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("选择\(title)").font(.caption.bold()).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 6), spacing: 8) {
                    ForEach(Array(Self.presets.enumerated()), id: \.offset) { _, preset in
                        Button {
                            binding.wrappedValue = preset.color
                            showPopover = false
                        } label: {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 22, height: 22)
                                .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .help(preset.name)
                    }
                }
                Divider()
                ColorPicker("自定义颜色…", selection: binding)
                    .font(.caption)
            }
            .padding(12)
            .frame(width: 210)
        }
    }
}


// MARK: - 扫描文字局部背景修复预览（编辑态实时呈现擦除原字后的纸张纹理）

private struct ScannedPatchPreviewView: View {
    let page: PDFPage
    let displayRect: CGRect
    let scale: CGFloat
    let lossless: Bool

    var body: some View {
        if let patch = ScannedPatchCache.shared.patch(page: page, displayRect: displayRect, lossless: lossless) {
            ScannedPatchBitmapView(image: patch.image)
                .frame(width: patch.rect.width * scale, height: patch.rect.height * scale)
                .clipped()
                .offset(x: patch.rect.minX * scale, y: (page.gerbeeDisplaySize.height - patch.rect.maxY) * scale)
        }
    }
}

private struct ScannedPatchBitmapView: NSViewRepresentable {
    let image: CGImage

    func makeNSView(context: Context) -> PatchCanvasView {
        let view = PatchCanvasView()
        view.image = image
        return view
    }

    func updateNSView(_ view: PatchCanvasView, context: Context) {
        view.image = image
        view.needsDisplay = true
    }

    final class PatchCanvasView: NSView {
        var image: CGImage?
        override var isOpaque: Bool { false }
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext, let image else { return }
            ctx.saveGState()
            ctx.clip(to: bounds)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: bounds)
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class ScannedPatchCache {
    private struct RectKey: Hashable {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat

        init(_ rect: CGRect) {
            x = rect.origin.x
            y = rect.origin.y
            width = rect.size.width
            height = rect.size.height
        }
    }

    static let shared = ScannedPatchCache()
    private weak var cachedPage: PDFPage?
    private var cache: [RectKey: (image: CGImage, rect: CGRect)] = [:]
    private var cachedLossless = true

    func patch(page: PDFPage, displayRect: CGRect, lossless: Bool) -> (image: CGImage, rect: CGRect)? {
        if cachedPage !== page || cachedLossless != lossless {
            cache.removeAll()
            cachedPage = page
            cachedLossless = lossless
        }
        let key = RectKey(displayRect)
        if let patch = cache[key] { return patch }
        guard let patch = ScannedGlyphInpainter.repairedPatch(page: page, displayRect: displayRect, lossless: lossless) else { return nil }
        if cache.count > 60 { cache.removeAll() }
        cache[key] = patch
        return patch
    }
}
