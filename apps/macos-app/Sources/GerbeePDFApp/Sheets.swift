// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFOCRKit
import PDFKit
import AppKit
import UniformTypeIdentifiers

// MARK: - 合并

struct MergeSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var outputURL: URL?
    @State private var defaultAnchorURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("合并 PDF / 图片").font(.title2.bold())
            Text("支持 PDF、JPG、PNG 混合选择；按列表顺序合并，图片各成一页。").font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(Array(files.enumerated()), id: \.offset) { idx, url in
                    HStack {
                        Image(systemName: ImageSupport.isSupportedImage(url) ? "photo" : "doc.richtext")
                        Text(url.lastPathComponent).lineLimit(1)
                        Spacer()
                        Text("\(filePageCount(url)) 页").font(.caption).foregroundStyle(.secondary)
                        Button { if idx > 0 { files.swapAt(idx, idx - 1) } } label: { Image(systemName: "arrow.up") }.buttonStyle(.borderless)
                        Button { if idx < files.count - 1 { files.swapAt(idx, idx + 1) } } label: { Image(systemName: "arrow.down") }.buttonStyle(.borderless)
                        Button { files.remove(at: idx) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
            .frame(minHeight: 180)
            HStack {
                Button("添加文件…") { addFiles() }
                Button("添加当前文档") { if let u = state.documentURL { files.insert(u, at: 0) } }
                    .disabled(state.documentURL == nil)
                Spacer()
                if let out = outputURL {
                    Text("输出：\(out.lastPathComponent)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("输出：同目录自动命名（防重名）").font(.caption).foregroundStyle(.secondary)
                }
                Button("选择输出…") { chooseOutput() }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始合并") { runMerge() }
                    .buttonStyle(.borderedProminent)
                    .disabled(files.count < 2)
            }
        }
        .padding(22)
        .frame(width: 620, height: 460)
        .onAppear {
            // 拖入多文件时预填文件列表与原始目录锚点
            if !state.pendingMergeFiles.isEmpty {
                files = state.pendingMergeFiles
                state.pendingMergeFiles = []
            }
            if defaultAnchorURL == nil, let anchor = state.pendingMergeSourceURL {
                defaultAnchorURL = anchor
                state.pendingMergeSourceURL = nil
            }
        }
        // 面板已打开时再拖入 / 再从访达发送多文件：不会重新触发 onAppear，这里直接追加到列表
        .onChange(of: state.pendingMergeFiles) { _, pending in
            guard !pending.isEmpty else { return }
            files.append(contentsOf: pending)
            state.pendingMergeFiles = []
            if defaultAnchorURL == nil, let anchor = state.pendingMergeSourceURL {
                defaultAnchorURL = anchor
                state.pendingMergeSourceURL = nil
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            DropLoader.loadURLs(providers) { urls in
                // 与主窗口入口共用同一预处理：Word/HTML/Markdown 等先转 PDF，不支持的文件跳过并提示
                MergeInputPreparation.prepare(urls, state: state)
            }
            return true
        }
    }

    private func filePageCount(_ url: URL) -> Int {
        if ImageSupport.isSupportedImage(url) { return 1 }
        return (try? PDFDocumentService.summary(url: url, password: state.currentPassword).pageCount) ?? 0
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .png, .jpeg]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { files.append(contentsOf: panel.urls) }
    }

    private func chooseOutput() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "合并结果.pdf"
        if panel.runModal() == .OK { outputURL = panel.url }
    }

    private func runMerge() {
        let inputs = files
        let defaultOutput: URL = {
            let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
            func isTemp(_ u: URL) -> Bool {
                let p = u.standardizedFileURL.path
                return p.hasPrefix(tmpPath) || p.hasPrefix("/private/tmp/") || p.hasPrefix("/tmp/")
            }
            if !isTemp(inputs[0]) {
                return OutputNaming.uniqueURL(basedOn: inputs[0], suffix: "-合并")
            }
            // 首位输入为转换生成的临时 PDF（如 Markdown/Word 混拖）：默认落到原始文件所在目录，避免埋进系统临时目录
            let dir = defaultAnchorURL?.deletingLastPathComponent()
                ?? inputs.first(where: { !isTemp($0) })?.deletingLastPathComponent()
                ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            return OutputNaming.uniqueURL(basedOn: inputs[0], suffix: "-合并", directory: dir)
        }()
        let output = outputURL ?? defaultOutput
        let password = state.currentPassword
        dismiss()
        state.runTask("正在合并 \(inputs.count) 个文件…", onSuccess: { _ in
            Task { @MainActor in state.openInNewTab(url: output, password: password) }
        }) { progress in
            try PDFDocumentService.merge(inputs: inputs, outputURL: output, password: password, progress: progress)
            return "已合并为 \(output.lastPathComponent)（\(inputs.count) 个来源）"
        }
    }
}

// MARK: - 拆分

struct SplitSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var everyN = 2
    @State private var rangeText = ""
    @State private var rangeError: String?
    @State private var createSubfolder = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("拆分 PDF").font(.title2.bold())
            Picker("拆分方式", selection: $mode) {
                Text("每页拆成一个文件").tag(0)
                Text("每 N 页一个文件").tag(1)
                Text("按页范围分组（如 1-3,5）").tag(2)
            }.pickerStyle(.radioGroup)
            if mode == 1 {
                HStack { Text("每"); TextField("N", value: $everyN, format: .number).frame(width: 60); Text("页") }
            }
            if mode == 2 {
                TextField("1-3,5", text: $rangeText).textFieldStyle(.roundedBorder).frame(width: 260)
                Text("页范围从 1 开始，逗号分隔，每段生成一个文件").font(.caption).foregroundStyle(.secondary)
                if let rangeError {
                    Text(rangeError).font(.caption).foregroundStyle(.red)
                }
            }
            Divider()
            Toggle("在所选目录下新建独立子文件夹（推荐，避免多个拆分文件散落）", isOn: $createSubfolder)
            Text("点击下方按钮后将由你选择保存文件夹，文件按「原文件名-split-xxx.pdf」自动防重名命名。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("选择输出目录并拆分…") { runSplit() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 540)
    }

    private func runSplit() {
        guard let url = state.documentURL else { return }
        let splitMode: PDFDocumentService.SplitOptions.Mode
        switch mode {
        case 0: splitMode = .eachPage
        case 1: splitMode = .everyN(max(1, everyN))
        default:
            do {
                splitMode = .ranges(try PDFDocumentService.parsePageRanges(rangeText))
                rangeError = nil
            } catch {
                rangeError = error.localizedDescription
                return
            }
        }
        let anchor = state.outputAnchorURL ?? url
        let baseName = anchor.deletingPathExtension().lastPathComponent
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = anchor.deletingLastPathComponent()
        panel.message = "选择拆分后 PDF 的保存文件夹"
        panel.prompt = "拆分到此目录"
        guard panel.runModal() == .OK, let chosenDir = panel.url else { return }

        let targetDir = createSubfolder
            ? OutputNaming.uniqueDirectory(in: chosenDir, name: "\(baseName)-拆分")
            : chosenDir
        let options = PDFDocumentService.SplitOptions(mode: splitMode, outputDirectory: targetDir, fileNamePrefix: baseName + "-split")
        let password = state.currentPassword
        dismiss()
        state.runTask("正在拆分…", onSuccess: { _ in
            NSWorkspace.shared.open(targetDir)
        }) { progress in
            let outputs = try PDFDocumentService.split(url: url, options: options, password: password)
            progress(1)
            return outputs.count == 1
                ? "已拆分为 \(outputs[0].lastPathComponent)（位于 \(targetDir.lastPathComponent)）"
                : "已拆分为 \(outputs.count) 个文件到「\(targetDir.lastPathComponent)」"
        }
    }
}

// MARK: - 导出图片

struct ExportImagesSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var format: ExportImageFormat = .png
    @State private var dpi: Double = 150
    @State private var quality: Double = 0.85
    @State private var scope = 0   // 0 当前页 1 选中页 2 全部
    @State private var grayscale = false
    @State private var transparent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导出为图片").font(.title2.bold())
            Picker("格式", selection: $format) {
                ForEach(ExportImageFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Text("DPI")
                Slider(value: $dpi, in: 72...600, step: 1).frame(width: 240)
                Text("\(Int(dpi))").monospacedDigit().frame(width: 42)
            }
            if format == .jpeg {
                HStack {
                    Text("JPEG 质量")
                    Slider(value: $quality, in: 0.2...1.0).frame(width: 200)
                    Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 46)
                }
            }
            Picker("范围", selection: $scope) {
                Text("当前页").tag(0)
                Text("选中页（\(state.selectedPages.count)）").tag(1)
                Text("全部页面").tag(2)
            }.pickerStyle(.segmented)
            Toggle("灰度输出", isOn: $grayscale)
            Toggle("透明背景（PNG）", isOn: Binding(get: { transparent && format == .png }, set: { transparent = $0 }))
                .disabled(format == .jpeg)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("选择输出目录并导出") { runExport() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 480)
    }

    private func runExport() {
        guard let url = state.documentURL else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let pages: [Int]?
        switch scope {
        case 0: pages = [state.currentPageIndex]
        case 1: pages = state.selectedPages.isEmpty ? [state.currentPageIndex] : state.selectedPages.sorted()
        default: pages = nil
        }
        // 文件名前缀用原文档名；防重名由导出引擎在「所选导出目录」内逐文件处理（xxx-003.png → xxx-003-2.png）
        let anchor = state.outputAnchorURL ?? url
        let prefix = anchor.deletingPathExtension().lastPathComponent
        let useTransparent = (format == .png) && transparent
        let options = ExportImageOptions(outputDirectory: dir, dpi: CGFloat(dpi), format: format,
                                          jpegQuality: CGFloat(quality), pageIndices: pages,
                                          fileNamePrefix: prefix,
                                          transparentBackground: useTransparent, grayscale: grayscale)
        let password = state.currentPassword
        dismiss()
        state.runTask("正在导出图片…") { progress in
            let results = try PDFDocumentService.exportImages(url: url, options: options, password: password, progress: progress)
            let total = results.reduce(Int64(0)) { $0 + $1.byteSize }
            return "已导出 \(results.count) 张图片（\(PDFCompressor.formatBytes(total))）到 \(dir.lastPathComponent)"
        }
    }
}

// MARK: - 压缩

struct CompressSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var preset: CompressionPreset = .balanced
    @State private var useTarget = false
    @State private var targetMB: Double = 5
    @State private var targetKB: Double = 0
    @State private var keepResult = true
    @State private var exactMode = false
    @State private var tolerance: Double = 2
    @State private var strictBelow = false
    @State private var keepText = true
    @State private var preferQuality = true
    @State private var resultSummary = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("压缩 PDF").font(.title2.bold())
            Toggle("精确目标体积（±\(Int(tolerance))% 求解，连续调节 DPI 与质量）", isOn: $exactMode)
            if !exactMode {
                Picker("压缩档位", selection: $preset) {
                    ForEach(CompressionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.pickerStyle(.radioGroup)
                Text(preset.detail).font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
                Divider()
                Toggle("按目标体积自动调整", isOn: $useTarget)
            }
            if useTarget || exactMode {
                HStack {
                    Text("目标")
                    TextField("5", value: $targetMB, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("MB")
                    TextField("0", value: $targetKB, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("KB")
                }
            }
            if exactMode {
                HStack {
                    Text("误差策略")
                    Picker("", selection: $strictBelow) {
                        Text("±\(Int(tolerance))%").tag(false)
                        Text("严格 ≤ 目标").tag(true)
                    }.labelsHidden().frame(width: 150)
                    Text("容差 %")
                    TextField("2", value: $tolerance, format: .number).frame(width: 46)
                }
                HStack {
                    Toggle("保留文本层（仍可搜索）", isOn: $keepText)
                    Picker("优先级", selection: $preferQuality) {
                        Text("清晰优先").tag(true); Text("体积优先").tag(false)
                    }.frame(width: 180)
                }.font(.callout)
                Text("连续参数二分求解：先固定 DPI 二分 JPEG 质量，仍超标再二分 DPI（72–600）；每轮整本渲染评估。达不到目标时会给出最小可达体积与建议。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("说明：轻度及以上档位会把页面重编码为 JPEG（默认保留隐藏文本层，仍可搜索/选中；无损档保留文本与矢量）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !resultSummary.isEmpty {
                Text(resultSummary).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始压缩") { runCompress() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 560)
    }


    private func runCompress() {
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "compress")
        let target: Int64? = (useTarget || exactMode) ? Int64(max(0, targetMB * 1024 * 1024 + targetKB * 1024)) : nil
        let pr = preset
        let password = state.currentPassword
        let page = state.currentPageIndex
        let exact = exactMode
        let token = state.activeTaskToken
        let opts = SizeTargetSolver.Options(targetBytes: target ?? 1, tolerancePercent: tolerance,
                                            strictBelow: strictBelow, preferQuality: preferQuality,
                                            keepTextLayer: keepText, password: password,
                                            isCancelled: { token.isCancelled })
        let keep = keepResult
        _ = keep
        dismiss()
        state.runTask(exact ? "正在精确求解目标体积…" : "正在压缩…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "压缩 PDF",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            if exact {
                guard target != nil, target! > 0 else { throw PDFEngineError.invalidSelection("请填写有效的目标体积") }
                let r = try SizeTargetSolver.solve(inputURL: url, outputURL: out, options: opts, progress: progress)
                var msg = "精确压缩：\(PDFCompressor.formatBytes(r.originalBytes)) → \(PDFCompressor.formatBytes(r.finalBytes))（目标 \(PDFCompressor.formatBytes(r.targetBytes))，误差 \(String(format: "%+.1f", r.errorPercent))%，DPI \(Int(r.usedDPI))，质量 \(String(format: "%.2f", r.usedQuality))，耗时 \(String(format: "%.1f", r.elapsed))s）"
                if !r.note.isEmpty { msg += "；\(r.note)" }
                return msg
            }
            let r = try PDFCompressor.compress(.init(inputURL: url, outputURL: out, preset: pr, targetBytes: target, password: password), progress: progress)
            var msg = "压缩完成：\(PDFCompressor.formatBytes(r.originalBytes)) → \(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.0f", r.savedPercent))%，⌘Z 撤销，⌘S 保存）"
            if !r.note.isEmpty { msg += "；\(r.note)" }
            return msg
        }
    }
}

// MARK: - 水印

struct WatermarkSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text = "机密 CONFIDENTIAL"
    @State private var fontSize: Double = 54
    @State private var opacity: Double = 0.25
    @State private var layout: WatermarkOptions.Layout = .center
    @State private var color: Color = .red
    @State private var scope = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加水印").font(.title2.bold())
            TextField("水印文字", text: $text).textFieldStyle(.roundedBorder)
            HStack {
                Text("字号"); Slider(value: $fontSize, in: 12...160).frame(width: 160); Text("\(Int(fontSize))")
                Text("透明度"); Slider(value: $opacity, in: 0.05...0.9).frame(width: 120); Text("\(Int(opacity * 100))%")
            }
            HStack {
                Text("布局")
                Picker("", selection: $layout) {
                    Text("居中斜向").tag(WatermarkOptions.Layout.center)
                    Text("平铺").tag(WatermarkOptions.Layout.tiled)
                    Text("左上").tag(WatermarkOptions.Layout.topLeft)
                    Text("右上").tag(WatermarkOptions.Layout.topRight)
                    Text("左下").tag(WatermarkOptions.Layout.bottomLeft)
                    Text("右下").tag(WatermarkOptions.Layout.bottomRight)
                }.labelsHidden()
                ColorPicker("颜色", selection: $color)
            }
            Picker("范围", selection: $scope) {
                Text("当前页").tag(0); Text("选中页").tag(1); Text("全部页面").tag(2)
            }.pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("添加水印") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 540)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let np = NSColor(color)
        let ncolor = np.usingColorSpace(.sRGB) ?? NSColor.red
        let options = WatermarkOptions(text: text, fontSize: CGFloat(fontSize), color: ncolor,
                                       opacity: CGFloat(opacity), rotationDegrees: -35, layout: layout)
        let pages: [Int]?
        switch scope {
        case 0: pages = [state.currentPageIndex]
        case 1:
            guard !state.selectedPages.isEmpty else {
                state.errorMessage = "尚未选中页面：请先在左侧缩略图栏（或「组织」视图）勾选要加水印的页面，或改用「当前页 / 全部页面」。"
                return
            }
            pages = state.selectedPages.sorted()
        default: pages = nil
        }
        let out = state.makeWorkingSnapshotURL(prefix: "watermark")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在添加水印…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "添加水印",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.addWatermark(url: url, options: options, pageIndices: pages, outputURL: out, password: password)
            progress(1)
            return "水印已添加（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 页眉页脚

struct HeaderFooterSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var hl = ""; @State private var hc = ""; @State private var hr = ""
    @State private var fl = ""; @State private var fc = ""; @State private var fr = ""
    @State private var fontSize: Double = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加页眉页脚").font(.title2.bold())
            Text("占位符：{page} 当前页、{pages} 总页数、{title} 标题、{date} 日期").font(.caption).foregroundStyle(.secondary)
            Group {
                Text("页眉").font(.headline)
                HStack { TextField("左", text: $hl); TextField("中", text: $hc); TextField("右", text: $hr) }
                Text("页脚").font(.headline)
                HStack { TextField("左", text: $fl); TextField("中（如 - {page} -）", text: $fc); TextField("右（如 {page}/{pages}）", text: $fr) }
            }
            HStack { Text("字号"); TextField("10", value: $fontSize, format: .number).frame(width: 60) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("应用") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 600)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let options = HeaderFooterOptions(headerLeft: hl, headerCenter: hc, headerRight: hr,
                                           footerLeft: fl, footerCenter: fc, footerRight: fr,
                                           fontSize: CGFloat(fontSize))
        let out = state.makeWorkingSnapshotURL(prefix: "headerfooter")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在添加页眉页脚…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "添加页眉页脚",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.addHeaderFooter(url: url, options: options, outputURL: out, password: password)
            progress(1)
            return "页眉页脚已添加（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 书签

struct BookmarkSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [BookmarkItem] = []
    @State private var newTitle = ""
    @State private var sourceMode = 0 // 0 手工 1 目录页解析 2 标题层级
    @State private var tocOffset = "0"
    @State private var status = ""
    @State private var lossless = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("书签管理").font(.title2.bold())
            Text("支持手工添加、从目录页解析（点线 + 页码）或从标题层级自动生成；写入时默认「无损回填」保留页面批注与表单（外观流可能变化）。")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("读取现有书签") { loadExisting() }
                Button("从目录页解析") { parseTOCClick() }
                Button("从标题层级生成") { fromHeadings() }
                Spacer()
                Button("导入 TXT/CSV…") { importFile() }.controlSize(.small)
                Button("导出 TXT…") { exportFile(csv: false) }.controlSize(.small).disabled(items.isEmpty)
                Button("导出 CSV…") { exportFile(csv: true) }.controlSize(.small).disabled(items.isEmpty)
            }
            HStack {
                Text("目录页码偏移")
                TextField("0", text: $tocOffset).frame(width: 50)
                Text("（正数表示印刷页码 1 对应实际更后面的页）").font(.caption2).foregroundStyle(.secondary)
                Toggle("无损写入（保留批注/表单）", isOn: $lossless)
            }.font(.callout)
            List {
                ForEach(Array(BookmarkService.flatten(items).enumerated()), id: \.element.item.id) { _, pair in
                    HStack {
                        Spacer().frame(width: CGFloat(pair.depth) * 14)
                        if pair.depth == 0 {
                            TextField("标题", text: bindingForTitle(pair.item.id))
                        } else {
                            TextField("标题", text: bindingForTitle(pair.item.id)).font(.caption)
                        }
                        Stepper("第 \(pair.item.pageIndex + 1) 页", value: bindingForPage(pair.item.id), in: 1...max(1, state.summary?.pageCount ?? 999))
                            .font(.caption2).frame(width: 130)
                        Button { removeItem(pair.item.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }.frame(minHeight: 160)
            HStack {
                TextField("新书签标题", text: $newTitle).textFieldStyle(.roundedBorder)
                Button("添加到当前页（第 \(state.currentPageIndex + 1) 页）") {
                    guard !newTitle.isEmpty else { return }
                    items.append(BookmarkItem(title: newTitle, pageIndex: state.currentPageIndex))
                    newTitle = ""
                }
                Button("子书签") {
                    guard !newTitle.isEmpty, items.last != nil else { return }
                    let child = BookmarkItem(title: newTitle, pageIndex: state.currentPageIndex)
                    let idx = items.count - 1
                    items[idx].children.append(child)
                    newTitle = ""
                }.disabled(items.isEmpty)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存书签") { save() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 680)
    }

    private func bindingForTitle(_ id: UUID) -> Binding<String> {
        Binding(
            get: { find(id, in: items)?.title ?? "" },
            set: { newVal in update(id, in: &items) { $0.title = newVal } })
    }

    private func bindingForPage(_ id: UUID) -> Binding<Int> {
        Binding(
            get: { (find(id, in: items)?.pageIndex ?? 0) + 1 },
            set: { newVal in update(id, in: &items) { $0.pageIndex = max(0, newVal - 1) } })
    }

    private func find(_ id: UUID, in list: [BookmarkItem]) -> BookmarkItem? {
        for b in list {
            if b.id == id { return b }
            if let f = find(id, in: b.children) { return f }
        }
        return nil
    }

    private func update(_ id: UUID, in list: inout [BookmarkItem], _ transform: (inout BookmarkItem) -> Void) {
        for i in list.indices {
            if list[i].id == id { transform(&list[i]); return }
            update(id, in: &list[i].children, transform)
        }
    }

    private func removeItem(_ id: UUID) {
        func removeFrom(_ list: inout [BookmarkItem]) -> Bool {
            if let idx = list.firstIndex(where: { $0.id == id }) { list.remove(at: idx); return true }
            for i in list.indices { if removeFrom(&list[i].children) { return true } }
            return false
        }
        _ = removeFrom(&items)
    }

    private func loadExisting() {
        guard let doc = state.document else { return }
        items = DocumentEnhancement.readBookmarks(from: doc)
        status = "已读取 \(BookmarkService.countBookmarks(items)) 条"
    }

    private func parseTOCClick() {
        guard let url = state.documentURL else { return }
        let offset = BookmarkService.parseOffset(tocOffset)
        let pw = state.currentPassword
        DispatchQueue.global(qos: .userInitiated).async {
            if let r = try? BookmarkService.parseTOC(url: url, password: pw, offset: offset) {
                let bms = r.entries.map { BookmarkItem(title: $0.title, pageIndex: $0.resolvedPageIndex ?? max(0, $0.printedPage - 1)) }
                DispatchQueue.main.async {
                    items = bms
                    status = "目录解析：\(bms.count) 条（偏移 \(r.estimatedOffset)）"
                }
            } else {
                DispatchQueue.main.async { status = "未解析到目录条目（需点线+页码格式）" }
            }
        }
    }

    private func fromHeadings() {
        guard let url = state.documentURL else { return }
        let pw = state.currentPassword
        DispatchQueue.global(qos: .userInitiated).async {
            if let layout = try? LayoutAnalyzer.analyze(url: url, options: LayoutOptions(useOCR: false), password: pw) {
                let bms = BookmarkService.bookmarksFromHeadings(layout: layout)
                DispatchQueue.main.async {
                    items = bms
                    status = "标题层级生成：\(BookmarkService.countBookmarks(bms)) 条"
                }
            }
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, .text]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let u = panel.url, let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        items = u.pathExtension.lowercased() == "csv" ? BookmarkService.importCSV(text) : BookmarkService.importTXT(text)
        status = "已导入 \(BookmarkService.countBookmarks(items)) 条"
    }

    private func exportFile(csv: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = csv ? "bookmarks.csv" : "bookmarks.txt"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let u = panel.url else { return }
        let content = csv ? BookmarkService.exportCSV(items) : BookmarkService.exportTXT(items)
        try? content.write(to: u, atomically: true, encoding: .utf8)
        status = "已导出：\(u.lastPathComponent)"
    }

    private func save() {
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "bookmarks")
        let password = state.currentPassword
        let page = state.currentPageIndex
        let bms = items
        let useLossless = lossless
        dismiss()
        state.runTask("正在写入书签…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "书签管理",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            if useLossless {
                let r = try BookmarkService.writeLossless(bms, to: url, outputURL: out, password: password)
                progress(1)
                return "书签已写入（\(r.bookmarkCount) 条，保留批注 \(r.preservedAnnotationCount)/表单 \(r.preservedFormCount)，⌘Z 撤销，⌘S 保存）"
            }
            try DocumentEnhancement.writeBookmarks(bms, to: url, outputURL: out, password: password)
            progress(1)
            return "书签已写入（\(BookmarkService.countBookmarks(bms)) 条，⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 加密 / 解密

struct EncryptSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var userPassword = ""
    @State private var ownerPassword = ""
    @State private var newPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("加密 / 解密").font(.title2.bold())
            Picker("", selection: $mode) {
                Text("加密（设置密码）").tag(0)
                Text("解密（移除密码）").tag(1)
            }.pickerStyle(.segmented)
            if mode == 0 {
                SecureField("打开密码（必填）", text: $userPassword).textFieldStyle(.roundedBorder)
                SecureField("所有者密码（可选，默认同打开密码）", text: $ownerPassword).textFieldStyle(.roundedBorder)
            } else {
                SecureField("当前打开密码（已解锁可直接留空）", text: $newPassword).textFieldStyle(.roundedBorder)
                Text("解密后输出无密码文件（原文件不会被修改）").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(mode == 0 ? "选择保存位置并加密…" : "选择保存位置并解密…") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || (mode == 0 ? userPassword.isEmpty : (newPassword.isEmpty && (state.currentPassword ?? "").isEmpty)))
            }
        }.padding(22).frame(width: 480)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let anchor = state.outputAnchorURL ?? url
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = anchor.deletingLastPathComponent()
        panel.nameFieldStringValue = anchor.deletingPathExtension().lastPathComponent + (mode == 0 ? "-加密.pdf" : "-解密.pdf")
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let m = mode, up = userPassword, op = ownerPassword, np = newPassword
        let password = state.currentPassword
        dismiss()
        state.runTask(m == 0 ? "正在加密…" : "正在解密…", onSuccess: { _ in
            // 解密产物无密码，切换到新文件并记录撤销点；加密产物保持原文档（不自动重开锁定的输出）
            if m == 1 {
                Task { @MainActor in
                    state.openEditedResult(url: out, password: nil, actionName: "解密 PDF", keepSaveTarget: false, markUnsaved: false)
                }
            }
        }) { progress in
            if m == 0 {
                try DocumentEnhancement.encrypt(url: url, userPassword: up, ownerPassword: op, outputURL: out, password: password)
            } else {
                try DocumentEnhancement.decrypt(url: url, password: np.isEmpty ? (password ?? "") : np, outputURL: out)
            }
            progress(1)
            return m == 0 ? "加密完成：\(out.lastPathComponent)" : "解密完成：\(out.lastPathComponent)"
        }
    }
}

// MARK: - 清理元数据 & 更多（分组 + 可滚动，防止小屏窗口底部被遮挡）

struct MetadataSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("文档工具").font(.title2.bold())
                Spacer()
                if let dim = state.currentPageDimension {
                    Text("当前页：\(dim.mmText)（\(dim.badgeText)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let s = state.summary {
                HStack(spacing: 16) {
                    Text("标题：\(s.title ?? "（空）")").lineLimit(1)
                    Text("作者：\(s.author ?? "（空）")").lineLimit(1)
                    Text("关键词：\(s.keywords.isEmpty ? "（空）" : s.keywords.joined(separator: ", "))").lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Divider()
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    sectionHeader("页面版面")
                    LazyVGrid(columns: gridColumns, spacing: 10) {
                        toolButton("裁剪页面", "crop", .brown) { st in st.showCropSheet = true }
                        toolButton("修改页面尺寸", "rectangle.portrait.and.arrow.right", .mint) { st in st.showPageSizeSheet = true }
                        toolButton("N 合 1", "square.grid.2x2.fill", .indigo) { st in st.showNUpSheet = true }
                        toolButton("小册子", "book.fill", .orange) { st in st.showBookletSheet = true }
                        toolButton("海报分块", "square.grid.3x3", .red) { st in st.showPosterSheet = true }
                        toolButton("一页拆两半", "rectangle.split.2x1", .green) { st in st.showHalveSheet = true }
                        toolButton("颜色与色域", "paintpalette", .purple) { st in st.showColorSheet = true }
                        toolButton("打印", "printer", .gray) { st in st.showPrintSheet = true }
                        toolButton("批量打印", "printer.filled.and.paper", .gray) { st in st.showBatchPrintSheet = true }
                        toolButton("印前处理链", "wand.and.stars", .cyan) { st in st.showPrepressChainSheet = true }
                    }

                    sectionHeader("批注、表单与印章")
                    LazyVGrid(columns: gridColumns, spacing: 10) {
                        toolButton("编辑 PDF 文字", "character.textbox", .blue) { st in
                            st.isSelectionMode = false
                            st.isTextEditMode = true
                        }
                        toolButton("填表与签章", "signature", .purple) { st in st.showFormSheet = true }
                        toolButton("水印", "drop", .cyan) { st in st.showWatermarkSheet = true }
                        toolButton("页眉页脚", "textformat.size", .gray) { st in st.showHeaderFooterSheet = true }
                        toolButton("书签", "bookmark", .indigo) { st in st.showBookmarkSheet = true }
                        toolButton("拍平批注表单", "square.on.square", .gray) { st in st.showFlattenSheet = true }
                    }

                    sectionHeader("安全与隐私")
                    LazyVGrid(columns: gridColumns, spacing: 10) {
                        toolButton("加密 / 解密", "lock", .blue) { st in st.showEncryptSheet = true }
                        toolButton("真涂黑脱敏", "rectangle.fill", .primary) { st in st.showRedactSheet = true }
                        toolButton("清理元数据", "eraser", .orange) { st in runClearMetadata(st) }
                        toolButton("编辑文档属性", "tag", .cyan) { st in st.showEditMetadataSheet = true }
                        toolButton("离线 OCR", "text.viewfinder", .green) { st in st.showOCRCSheet = true }
                    }

                    sectionHeader("转换、提取与批量")
                    LazyVGrid(columns: gridColumns, spacing: 10) {
                        toolButton("导出 Word", "doc.text", .blue) { st in st.showWordExportSheet = true }
                        toolButton("导入转 PDF", "square.and.arrow.down", .pink) { st in st.showImportSheet = true }
                        toolButton("提取内嵌图片", "photo.on.rectangle.angled", .teal) { st in st.showExtractImagesSheet = true }
                        toolButton("对比 PDF", "arrow.left.arrow.right", .blue) { st in st.showCompareSheet = true }
                        toolButton("修复 PDF", "wrench.and.screwdriver", .yellow) { st in st.showRepairSheet = true }
                        toolButton("元素体积分析", "chart.pie", .pink) { st in st.showVolumeSheet = true }
                        toolButton("批量工作流", "gearshape.2", .indigo) { st in st.showWorkflowBatchSheet = true }
                        toolButton("批量重命名", "pencil.and.outline", .mint) { st in st.showRenameSheet = true }
                        toolButton("奇偶交错合并", "arrow.left.arrow.right.square", .indigo) { st in st.showInterleaveSheet = true }
                        toolButton("导出 Markdown", "doc.richtext", .teal) { st in st.showMarkdownExportSheet = true }
                        toolButton("出血与裁切线", "square.dashed", .orange) { st in st.showBleedSheet = true }
                        toolButton("骑缝章", "seal", .red) { st in st.showStraddleSealSheet = true }
                        toolButton("批量盖章", "seal.fill", .pink) { st in st.showBatchStampSheet = true }
                        toolButton("表格/键值导出", "tablecells", .teal) { st in st.showStructuredDataSheet = true }
                        toolButton("AI 助手", "sparkles", .purple) { st in st.showAIAssistantSheet = true }
                        toolButton("发票识别拼版", "doc.text.image", .green) { st in st.showInvoicePackSheet = true }
                        toolButton("按清单改名", "list.bullet.rectangle", .brown) { st in st.showRenameFromListSheet = true }
                        toolButton("文字转曲", "a.square", .indigo) { st in st.showOutlineSheet = true }
                    }
                }
                .padding(.trailing, 8)
                .padding(.vertical, 4)
            }
            Divider()
            HStack {
                Text("提示：编辑类工具均暂存于当前会话（⌘Z 可撤销），完成后按 ⌘S 保存或 ⇧⌘S 另存为。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 700, height: 560)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func toolButton(_ title: String, _ symbol: String, _ color: Color, action: @escaping (AppState) -> Void) -> some View {
        Button {
            openTool(action)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title3).foregroundStyle(color)
                Text(title).font(.callout).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: 56)
        }.buttonStyle(.bordered)
    }

    /// 先关闭当前「更多」弹窗，再打开目标面板，避免同级 .sheet 状态冲突导致面板弹不出来。
    private func openTool(_ action: @escaping (AppState) -> Void) {
        let st = state
        st.showMetadataSheet = false
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            action(st)
        }
    }

    private func runClearMetadata(_ st: AppState) {
        guard let url = st.documentURL else { return }
        let out = st.makeWorkingSnapshotURL(prefix: "cleanmeta")
        let password = st.currentPassword
        let page = st.currentPageIndex
        st.runTask("正在清理元数据…", onSuccess: { _ in
            Task { @MainActor in
                st.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "清理元数据",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.clearMetadata(url: url, outputURL: out, password: password)
            progress(1)
            return "元数据已清理（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 真涂黑

struct RedactSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var x = "40"; @State private var y = "740"; @State private var w = "200"; @State private var h = "40"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("真涂黑脱敏").font(.title2.bold())
            Text("对当前页（第 \(state.currentPageIndex + 1) 页）的指定矩形区域执行“真涂黑”：整页栅格化并覆盖黑块，底层文本不可再提取。坐标单位为 pt（页面左下角为原点），可用预览取整。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("X"); TextField("40", text: $x).frame(width: 70)
                Text("Y"); TextField("740", text: $y).frame(width: 70)
                Text("宽"); TextField("200", text: $w).frame(width: 70)
                Text("高"); TextField("40", text: $h).frame(width: 70)
            }
            Text("提示：涂黑会配合整页图像化，页面文本将变为不可搜索；仅处理当前页。").font(.caption).foregroundStyle(.orange)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("执行涂黑") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 560)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let rect = CGRect(x: Double(x) ?? 0, y: Double(y) ?? 0, width: Double(w) ?? 0, height: Double(h) ?? 0)
        let page = state.currentPageIndex
        let out = state.makeWorkingSnapshotURL(prefix: "redact")
        let password = state.currentPassword
        dismiss()
        state.runTask("正在涂黑脱敏…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "真涂黑脱敏",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.redact(url: url, rectsByPage: [page: [rect]], outputURL: out, password: password)
            progress(1)
            return "已对第 \(page + 1) 页涂黑（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 表单与签章

struct FormSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var fields: [DocumentEnhancement.FormField] = []
    @State private var values: [String: String] = [:]
    @State private var signaturePage: Int = 1
    @State private var stampX: Double = 320
    @State private var stampY: Double = 80
    @State private var stampW: Double = 180
    @State private var stampH: Double = 70

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填表与本地签章").font(.title2.bold())
            if fields.isEmpty {
                Text("当前文档没有检测到可填写的表单字段（Widget）。仍可在下方添加图片签名/签章。").font(.callout).foregroundStyle(.secondary)
            } else {
                List(fields) { field in
                    HStack {
                        Text(field.name).frame(width: 140, alignment: .leading)
                        if field.hasFieldName {
                            TextField(field.value ?? "", text: Binding(
                                get: { values[field.name] ?? field.value ?? "" },
                                set: { values[field.name] = $0 }))
                        } else {
                            Text(field.value ?? "（无字段名，只读）").foregroundStyle(.secondary)
                        }
                    }
                }.frame(minHeight: 140)
            }
            Divider()
            HStack {
                Text("签章位置：第")
                TextField("1", value: $signaturePage, format: .number).frame(width: 50)
                Text("页（共 \(state.summary?.pageCount ?? 0) 页）")
                Button("选择签章图片并盖章…") { pickSignature() }
                Spacer()
            }
            HStack {
                Text("位置 X"); TextField("320", value: $stampX, format: .number).frame(width: 60)
                Text("Y"); TextField("80", value: $stampY, format: .number).frame(width: 60)
                Text("宽"); TextField("180", value: $stampW, format: .number).frame(width: 60)
                Text("高"); TextField("70", value: $stampH, format: .number).frame(width: 60)
                Text("pt（左下角为原点）").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存表单值") { saveForm() }.buttonStyle(.borderedProminent)
                    .disabled(fields.isEmpty || state.documentURL == nil)
            }
        }
        .padding(22).frame(width: 620, height: 430)
        .onAppear {
            signaturePage = state.currentPageIndex + 1
            guard let doc = state.document else { return }
            fields = DocumentEnhancement.formFields(in: doc)
            for f in fields where f.hasFieldName { values[f.name] = f.value ?? "" }
        }
    }

    private func saveForm() {
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "form")
        let vals = values
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在填充表单…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "填写表单",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.fillForm(url: url, values: vals, outputURL: out, password: password)
            progress(1)
            return "表单已更新（⌘Z 撤销，⌘S 保存）"
        }
    }

    private func pickSignature() {
        guard let url = state.documentURL else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.message = "选择签名/签章图片（PNG 或 JPG，建议透明背景 PNG）"
        guard panel.runModal() == .OK, let imgURL = panel.url else { return }
        let pageCount = max(1, state.summary?.pageCount ?? 1)
        let pageIndex = max(0, min(pageCount - 1, signaturePage - 1))
        let out = state.makeWorkingSnapshotURL(prefix: "stamp")
        let rect = CGRect(x: stampX, y: stampY, width: max(1, stampW), height: max(1, stampH))
        let password = state.currentPassword
        dismiss()
        state.runTask("正在盖章…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "添加签章",
                    keepingPage: pageIndex,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try DocumentEnhancement.stampImage(url: url, imageURL: imgURL, pageIndex: pageIndex, rect: rect, outputURL: out, password: password)
            progress(1)
            return "已盖章到第 \(pageIndex + 1) 页（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// 兼容 ContentView 中的 sheet 绑定
struct SignatureSheet: View {
    var body: some View { FormSheet() }
}

// MARK: - 元素体积分析

struct VolumeSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [DocumentEnhancement.ElementSize] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("元素体积分析").font(.title2.bold())
            Text("按 PDF 对象估算体积构成（图片 / 字体 / 内容流 / 页面结构 / 其他），展示前 50 个最大对象。").font(.caption).foregroundStyle(.secondary)
            List(items) { item in
                HStack {
                    Text(item.kind).frame(width: 70, alignment: .leading).font(.caption).foregroundStyle(.secondary)
                    Text(item.name).lineLimit(1)
                    Spacer()
                    Text(PDFCompressor.formatBytes(item.bytes)).monospacedDigit()
                }
            }
            HStack {
                Button("刷新") { analyze() }
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(22).frame(width: 560, height: 420)
        .onAppear { analyze() }
    }

    private func analyze() {
        guard let url = state.documentURL else { return }
        items = DocumentEnhancement.analyzeElements(url: url)
    }
}

// MARK: - OCR

struct OCRSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var languages = "zh-Hans,en-US"
    @State private var dpi: Double = 200
    @State private var removeBackground = false
    @State private var outputMode = 0   // 0 提取文本 1 生成可搜索 PDF
    @State private var resultText = ""
    @State private var recognizedPages = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("离线 OCR（Vision）").font(.title2.bold())
            Text("完全本地运行，支持中英文识别、可选去背景增强。").font(.callout).foregroundStyle(.secondary)
            HStack { Text("识别语言"); TextField("zh-Hans,en-US", text: $languages).textFieldStyle(.roundedBorder).frame(width: 200)
                Text("DPI"); TextField("200", value: $dpi, format: .number).frame(width: 60) }
            Toggle("去背景增强（灰度二值化）", isOn: $removeBackground)
            Picker("输出", selection: $outputMode) {
                Text("提取文本").tag(0); Text("生成可搜索 PDF").tag(1)
            }.pickerStyle(.segmented)
            if outputMode == 0 {
                if recognizedPages > 0 {
                    HStack {
                        Text("识别完成：共 \(recognizedPages) 页").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("复制文本") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(resultText, forType: .string)
                            state.showToast("已复制识别文本")
                        }
                        Button("导出 TXT…") { exportTXT() }
                    }
                }
                TextEditor(text: $resultText).font(.system(.body, design: .monospaced)).frame(minHeight: 140)
            }
            HStack {
                Spacer()
                Button(outputMode == 0 ? "关闭" : "取消") { dismiss() }
                Button(outputMode == 0 ? "开始识别" : "生成可搜索 PDF") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || state.isBusy)
            }
        }.padding(22).frame(width: 600, height: outputMode == 0 ? 460 : 300)
    }

    private func exportTXT() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = ((state.outputAnchorURL ?? state.documentURL)?.deletingPathExtension().lastPathComponent ?? "OCR") + "-OCR.txt"
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do {
            try resultText.write(to: out, atomically: true, encoding: .utf8)
            state.showToast("已导出：\(out.lastPathComponent)")
        } catch {
            state.errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let langs = languages.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let options = OCRService.Options(languages: langs.isEmpty ? ["zh-Hans", "en-US"] : langs, removeBackground: removeBackground, dpi: CGFloat(dpi))
        let mode = outputMode
        let out = state.makeWorkingSnapshotURL(prefix: "ocr")
        let password = state.currentPassword
        let page = state.currentPageIndex
        if mode == 1 { dismiss() }
        state.runTask(mode == 0 ? "正在识别文字…" : "正在生成可搜索 PDF…", onSuccess: { result in
            if mode == 0 {
                // 文本结果回填到 TextEditor，不关闭弹窗
                self.resultText = result
                self.recognizedPages = result.components(separatedBy: "--- 第 ").count - 1
                state.showToast("OCR 识别完成（共 \(self.recognizedPages) 页）")
            } else {
                Task { @MainActor in
                    state.openEditedResult(
                        url: out,
                        password: password,
                        actionName: "离线 OCR",
                        keepingPage: page,
                        keepSaveTarget: true,
                        markUnsaved: true
                    )
                }
            }
        }) { progress in
            if mode == 0 {
                let results = try OCRService.recognize(url: url, options: options, password: password, progress: progress)
                let text = results.map { "--- 第 \($0.pageIndex + 1) 页 ---\n\($0.text)" }.joined(separator: "\n\n")
                return text
            } else {
                try OCRService.makeSearchablePDF(url: url, outputURL: out, options: options, password: password, progress: progress)
                return "可搜索 PDF 已生成（⌘Z 撤销，⌘S 保存）"
            }
        }
    }
}

// MARK: - 导出 Word

struct WordExportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var strategy: WordExportStrategy = .editable

    private var outputExtension: String {
        strategy == .editable ? "rtf" : "docx"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出 Word").font(.title2.bold())
            Picker("策略", selection: $strategy) {
                ForEach(WordExportStrategy.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.radioGroup)
            Text(strategy.detail).font(.callout).foregroundStyle(.secondary).padding(.leading, 22)
            Text("“保版面”依赖可选的 LibreOffice 扩展包（不随主程序分发）；未安装时会给出提示。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("选择输出并导出") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 560)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let panel = NSSavePanel()
        // 保存面板类型随策略变化：可编辑 → .rtf；保版面 → .docx（不再锁死 .rtf）
        if strategy == .editable {
            panel.allowedContentTypes = [UTType.rtf]
        } else {
            panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        }
        let anchor = state.outputAnchorURL ?? url
        panel.nameFieldStringValue = anchor.deletingPathExtension().lastPathComponent + "." + outputExtension
        panel.directoryURL = anchor.deletingLastPathComponent()
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let s = strategy
        let password = state.currentPassword
        dismiss()
        state.runTask("正在导出 Word…", onSuccess: { _ in
            // 导出产物是 RTF / DOCX，不是 PDF，不能交给 state.open 当 PDF 打开；
            // 在访达中定位（并用系统默认应用打开）即可
            NSWorkspace.shared.activateFileViewerSelecting([out])
            NSWorkspace.shared.open(out)
        }) { progress in
            try WordExporter.export(url: url, to: out, strategy: s, password: password, progress: progress)
            return "已导出：\(out.lastPathComponent)"
        }
    }
}
