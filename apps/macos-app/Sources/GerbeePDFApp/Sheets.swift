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
    }

    private func filePageCount(_ url: URL) -> Int {
        if ImageSupport.isSupportedImage(url) { return 1 }
        return (try? PDFDocumentService.summary(url: url).pageCount) ?? 0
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
        let output = outputURL ?? OutputNaming.uniqueURL(basedOn: inputs[0], suffix: "-合并")
        dismiss()
        state.runTask("正在合并 \(inputs.count) 个文件…") { progress in
            try PDFDocumentService.merge(inputs: inputs, outputURL: output, progress: progress)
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
            }
            Text("输出目录：原文件所在目录，自动按 split-xxx.pdf 命名并防重名。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始拆分") { runSplit() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 520)
    }

    private func runSplit() {
        guard let url = state.documentURL else { return }
        let dir = url.deletingLastPathComponent()
        let splitMode: PDFDocumentService.SplitOptions.Mode
        switch mode {
        case 0: splitMode = .eachPage
        case 1: splitMode = .everyN(max(1, everyN))
        default: splitMode = .ranges(parseRanges(rangeText))
        }
        let options = PDFDocumentService.SplitOptions(mode: splitMode, outputDirectory: dir, fileNamePrefix: url.deletingPathExtension().lastPathComponent + "-split")
        dismiss()
        state.runTask("正在拆分…") { progress in
            let outputs = try PDFDocumentService.split(url: url, options: options)
            progress(1)
            return "已拆分为 \(outputs.count) 个文件"
        }
    }

    private func parseRanges(_ text: String) -> [[Int]] {
        var groups: [[Int]] = []
        for part in text.split(whereSeparator: { ",，;；".contains($0) }) {
            let s = part.trimmingCharacters(in: .whitespaces)
            if s.contains("-") {
                let comps = s.split(separator: "-").compactMap { Int($0) }
                if comps.count == 2 {
                    groups.append(Array((comps[0]...comps[1]).map { $0 - 1 }))
                }
            } else if let n = Int(s) {
                groups.append([n - 1])
            }
        }
        return groups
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
            Toggle("透明背景（PNG）", isOn: $transparent)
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
        let options = ExportImageOptions(outputDirectory: dir, dpi: CGFloat(dpi), format: format,
                                          jpegQuality: CGFloat(quality), pageIndices: pages,
                                          fileNamePrefix: url.deletingPathExtension().lastPathComponent,
                                          transparentBackground: false, grayscale: grayscale)
        dismiss()
        state.runTask("正在导出图片…") { progress in
            let results = try PDFDocumentService.exportImages(url: url, options: options, progress: progress)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("压缩 PDF").font(.title2.bold())
            Picker("压缩档位", selection: $preset) {
                ForEach(CompressionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.radioGroup)
            Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                .padding(.leading, 22)
            Divider()
            Toggle("按目标体积自动调整", isOn: $useTarget)
            if useTarget {
                HStack {
                    Text("目标")
                    TextField("5", value: $targetMB, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("MB")
                    TextField("0", value: $targetKB, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("KB")
                }
                Text("会从所选档位开始逐级增强压缩，直到达到目标体积或到达极限档位。").font(.caption).foregroundStyle(.secondary)
            }
            Text("说明：轻度及以上档位会把页面重编码为 JPEG（文字不再可选中，但可配合 OCR 重新生成可搜索文本层）；无损档保留文本与矢量。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始压缩") { runCompress() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 520)
    }

    private func runCompress() {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-压缩")
        let target: Int64? = useTarget ? Int64(max(0, targetMB * 1024 * 1024 + targetKB * 1024)) : nil
        let pr = preset
        dismiss()
        state.runTask("正在压缩…") { progress in
            let r = try PDFCompressor.compress(.init(inputURL: url, outputURL: out, preset: pr, targetBytes: target), progress: progress)
            var msg = "压缩完成：\(PDFCompressor.formatBytes(r.originalBytes)) → \(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.0f", r.savedPercent))%）"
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
        case 1: pages = state.selectedPages.sorted()
        default: pages = nil
        }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-水印")
        dismiss()
        state.runTask("正在添加水印…") { progress in
            try DocumentEnhancement.addWatermark(url: url, options: options, pageIndices: pages, outputURL: out)
            progress(1)
            return "水印已添加：\(out.lastPathComponent)"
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
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-页眉页脚")
        dismiss()
        state.runTask("正在添加页眉页脚…") { progress in
            try DocumentEnhancement.addHeaderFooter(url: url, options: options, outputURL: out)
            progress(1)
            return "页眉页脚已添加：\(out.lastPathComponent)"
        }
    }
}

// MARK: - 书签

struct BookmarkSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [BookmarkItem] = []
    @State private var newTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书签管理").font(.title2.bold())
            Text("注意：写入书签会通过重建 PDF 的方式持久化大纲，页内批注/表单可能丢失；建议在批注前完成书签。")
                .font(.caption).foregroundStyle(.orange)
            List {
                ForEach($items) { $item in
                    HStack {
                        TextField("标题", text: $item.title)
                        Text("第 \(item.pageIndex + 1) 页").font(.caption).foregroundStyle(.secondary)
                        Button { items.removeAll { $0.id == item.id } } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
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
                Button("读取现有书签") { loadExisting() }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存书签") { save() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 620, height: 420)
        .onAppear { loadExisting() }
    }

    private func loadExisting() {
        guard let doc = state.document else { return }
        items = DocumentEnhancement.readBookmarks(from: doc)
    }

    private func save() {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-书签")
        let bms = items
        dismiss()
        state.runTask("正在写入书签…") { progress in
            try DocumentEnhancement.writeBookmarks(bms, to: url, outputURL: out)
            progress(1)
            return "书签已保存：\(out.lastPathComponent)（共 \(bms.count) 条）"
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
                SecureField("当前打开密码", text: $newPassword).textFieldStyle(.roundedBorder)
                Text("解密后输出无密码文件（原文件不会被修改）").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("执行") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || (mode == 0 ? userPassword.isEmpty : newPassword.isEmpty))
            }
        }.padding(22).frame(width: 460)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: mode == 0 ? "-加密" : "-解密")
        let m = mode, up = userPassword, op = ownerPassword, np = newPassword
        dismiss()
        state.runTask(m == 0 ? "正在加密…" : "正在解密…") { progress in
            if m == 0 {
                try DocumentEnhancement.encrypt(url: url, userPassword: up, ownerPassword: op, outputURL: out)
            } else {
                try DocumentEnhancement.decrypt(url: url, password: np, outputURL: out)
            }
            progress(1)
            return m == 0 ? "加密完成：\(out.lastPathComponent)" : "解密完成：\(out.lastPathComponent)"
        }
    }
}

// MARK: - 清理元数据 & 更多

struct MetadataSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("文档工具").font(.title2.bold())
            if let s = state.summary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("标题：\(s.title ?? "（空）")")
                    Text("作者：\(s.author ?? "（空）")")
                    Text("创建器：\(s.creator ?? "（空）")")
                    Text("生成器：\(s.producer ?? "（空）")")
                    Text("关键词：\(s.keywords.joined(separator: ", "))")
                }.font(.callout)
            }
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                toolButton("清理元数据", "eraser", .orange) { runClearMetadata() }
                toolButton("真涂黑脱敏", "rectangle.fill", .black) { state.showRedactSheet = true }
                toolButton("加密 / 解密", "lock", .blue) { state.showEncryptSheet = true }
                toolButton("填表与签章", "signature", .purple) { state.showFormSheet = true }
                toolButton("水印", "drop", .cyan) { state.showWatermarkSheet = true }
                toolButton("页眉页脚", "textformat.size", .gray) { state.showHeaderFooterSheet = true }
                toolButton("书签", "bookmark", .indigo) { state.showBookmarkSheet = true }
                toolButton("元素体积分析", "chart.pie", .pink) { state.showVolumeSheet = true }
                toolButton("离线 OCR", "text.viewfinder", .green) { state.showOCRCSheet = true }
                toolButton("导出 Word", "doc.text", .blue) { state.showWordExportSheet = true }
                toolButton("提取内嵌图片", "photo.on.rectangle.angled", .teal) { state.showExtractImagesSheet = true }
                toolButton("裁剪页面", "crop", .brown) { state.showCropSheet = true }
                toolButton("修改页面尺寸", "rectangle.portrait.and.arrow.right", .mint) { state.showPageSizeSheet = true }
                toolButton("N 合 1", "square.grid.2x2.fill", .indigo) { state.showNUpSheet = true }
                toolButton("小册子", "book.fill", .orange) { state.showBookletSheet = true }
                toolButton("海报分块", "square.grid.3x3", .red) { state.showPosterSheet = true }
                toolButton("一页拆两半", "rectangle.split.2x1", .green) { state.showHalveSheet = true }
                toolButton("拍平批注表单", "square.on.square", .gray) { state.showFlattenSheet = true }
                toolButton("颜色与色域", "paintpalette", .purple) { state.showColorSheet = true }
                toolButton("编辑文档属性", "tag", .cyan) { state.showEditMetadataSheet = true }
                toolButton("修复 PDF", "wrench.and.screwdriver", .yellow) { state.showRepairSheet = true }
                toolButton("对比 PDF", "arrow.left.arrow.right", .blue) { state.showCompareSheet = true }
                toolButton("导入转 PDF", "square.and.arrow.down", .pink) { state.showImportSheet = true }
                toolButton("批量工作流", "gearshape.2", .indigo) { state.showWorkflowSheet = true }
                toolButton("打印", "printer", .gray) { state.showPrintSheet = true }
            }
            HStack { Spacer(); Button("关闭") { dismiss() } }
        }.padding(22).frame(width: 620)
    }

    private func toolButton(_ title: String, _ symbol: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(color)
                Text(title).font(.callout)
            }.frame(maxWidth: .infinity, minHeight: 64)
        }.buttonStyle(.bordered)
    }

    private func runClearMetadata() {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-清理元数据")
        dismiss()
        state.runTask("正在清理元数据…") { progress in
            try DocumentEnhancement.clearMetadata(url: url, outputURL: out)
            progress(1)
            return "元数据已清理：\(out.lastPathComponent)"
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
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-涂黑")
        dismiss()
        state.runTask("正在涂黑脱敏…") { progress in
            try DocumentEnhancement.redact(url: url, rectsByPage: [page: [rect]], outputURL: out)
            progress(1)
            return "已对第 \(page + 1) 页涂黑：\(out.lastPathComponent)"
        }
    }
}

// MARK: - 表单与签章

struct FormSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var fields: [DocumentEnhancement.FormField] = []
    @State private var values: [String: String] = [:]
    @State private var signaturePage: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填表与本地签章").font(.title2.bold())
            if fields.isEmpty {
                Text("当前文档没有检测到可填写的表单字段（Widget）。仍可在下方添加图片签名/签章。").font(.callout).foregroundStyle(.secondary)
            } else {
                List(fields) { field in
                    HStack {
                        Text(field.name).frame(width: 140, alignment: .leading)
                        TextField(field.value ?? "", text: Binding(
                            get: { values[field.name] ?? field.value ?? "" },
                            set: { values[field.name] = $0 }))
                    }
                }.frame(minHeight: 140)
            }
            Divider()
            HStack {
                Text("签章位置：第")
                TextField("1", value: $signaturePage, format: .number).frame(width: 50)
                Text("页（用 PNG 图片签章）")
                Button("选择签章图片并盖章…") { pickSignature() }
                Spacer()
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存表单值") { saveForm() }.buttonStyle(.borderedProminent)
                    .disabled(fields.isEmpty || state.documentURL == nil)
            }
        }
        .padding(22).frame(width: 620, height: 380)
        .onAppear {
            guard let doc = state.document else { return }
            fields = DocumentEnhancement.formFields(in: doc)
            for f in fields { values[f.name] = f.value ?? "" }
        }
    }

    private func saveForm() {
        guard let url = state.documentURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-填表")
        let vals = values
        dismiss()
        state.runTask("正在填充表单…") { progress in
            try DocumentEnhancement.fillForm(url: url, values: vals, outputURL: out)
            progress(1)
            return "表单已保存：\(out.lastPathComponent)"
        }
    }

    private func pickSignature() {
        guard let url = state.documentURL else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.message = "选择签名/签章图片（PNG 或 JPG，建议透明背景 PNG）"
        guard panel.runModal() == .OK, let imgURL = panel.url else { return }
        let pageIndex = max(0, min(state.summary?.pageCount ?? 1, signaturePage - 1))
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-盖章")
        let rect = CGRect(x: 320, y: 80, width: 180, height: 70)
        dismiss()
        state.runTask("正在盖章…") { progress in
            try DocumentEnhancement.stampImage(url: url, imageURL: imgURL, pageIndex: pageIndex, rect: rect, outputURL: out)
            progress(1)
            return "已盖章到第 \(pageIndex + 1) 页：\(out.lastPathComponent)"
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
                TextEditor(text: $resultText).font(.system(.body, design: .monospaced)).frame(minHeight: 140)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(outputMode == 0 ? "开始识别" : "生成可搜索 PDF") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 600, height: outputMode == 0 ? 460 : 300)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let langs = languages.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let options = OCRService.Options(languages: langs.isEmpty ? ["zh-Hans", "en-US"] : langs, removeBackground: removeBackground, dpi: CGFloat(dpi))
        let mode = outputMode
        let out = OutputNaming.uniqueURL(basedOn: url, suffix: "-OCR")
        dismiss()
        state.runTask(mode == 0 ? "正在识别文字…" : "正在生成可搜索 PDF…") { progress in
            if mode == 0 {
                let results = try OCRService.recognize(url: url, options: options, progress: progress)
                let text = results.map { "--- 第 \($0.pageIndex + 1) 页 ---\n\($0.text)" }.joined(separator: "\n\n")
                return "OCR_TEXT:" + text
            } else {
                try OCRService.makeSearchablePDF(url: url, outputURL: out, options: options, progress: progress)
                return "可搜索 PDF 已生成：\(out.lastPathComponent)"
            }
        }
    }
}

// MARK: - 导出 Word

struct WordExportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var strategy: WordExportStrategy = .editable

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
        panel.allowedContentTypes = [UTType.rtf]
        // 可编辑模式输出 RTF（Word/WPS 可直接打开编辑）；保版面模式依赖可选 LibreOffice 输出 docx
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + (strategy == .editable ? ".rtf" : ".docx")
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let s = strategy
        dismiss()
        state.runTask("正在导出 Word…") { progress in
            try WordExporter.export(url: url, to: out, strategy: s, progress: progress)
            return "已导出：\(out.lastPathComponent)"
        }
    }
}
