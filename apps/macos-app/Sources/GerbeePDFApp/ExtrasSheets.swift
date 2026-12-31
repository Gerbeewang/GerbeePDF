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

// MARK: - 提取内嵌图片

struct ExtractImagesSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var format = 0   // 0 png 1 jpg 2 tiff 3 original
    @State private var quality: Double = 0.9
    @State private var minSize = 16
    @State private var deduplicate = true
    @State private var preserveAlpha = true
    @State private var skipUnused = false
    @State private var images: [PDFImageExtractor.ExtractedImage] = []
    @State private var selectedIDs: Set<String> = []
    @State private var scanned = false
    @State private var scanDir: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("提取 PDF 内嵌图片").font(.title2.bold())
            Text("从当前文档中抽取嵌入的图片对象。可选「保持原始格式」逐字节原样导出 JPEG；支持透明通道（/SMask、/Mask 色键）、1/2/4/16 位与索引色、TIFF 输出；去重会记录重复图片出现的全部页码。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("输出格式")
                Picker("", selection: $format) {
                    Text("PNG").tag(0); Text("JPG").tag(1); Text("TIFF").tag(2); Text("保持原始格式").tag(3)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 320)
            }
            if format == 1 {
                HStack { Text("JPEG 质量"); Slider(value: $quality, in: 0.3...1.0).frame(width: 180); Text("\(Int(quality * 100))%") }
            }
            HStack {
                Text("过滤小于"); TextField("16", value: $minSize, format: .number).frame(width: 50); Text("像素的装饰图")
                Toggle("去重", isOn: $deduplicate)
                Toggle("保留透明", isOn: $preserveAlpha)
                Toggle("跳过未引用", isOn: $skipUnused)
            }.font(.callout)
            HStack {
                Button("扫描图片列表") { scan() }.controlSize(.small).disabled(state.documentURL == nil)
                if scanned { Text("共 \(images.count) 张（\(images.filter { $0.fileURL != nil || $0.note.isEmpty }.count) 可导出）").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("全选可导出") { selectedIDs = Set(images.filter { $0.fileURL != nil }.map { $0.id }) }.controlSize(.small).disabled(images.isEmpty)
                Button("清空选择") { selectedIDs = [] }.controlSize(.small).disabled(images.isEmpty)
            }
            if images.isEmpty {
                if scanned { Text("未扫描到符合条件的图片").font(.caption).foregroundStyle(.secondary) }
            } else {
                List(images) { img in
                    HStack(spacing: 8) {
                        if img.fileURL != nil {
                            Toggle("", isOn: Binding(
                                get: { selectedIDs.contains(img.id) },
                                set: { if $0 { selectedIDs.insert(img.id) } else { selectedIDs.remove(img.id) } }))
                                .labelsHidden()
                        } else {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        if let url = img.fileURL, let ns = NSImage(contentsOf: url) {
                            Image(nsImage: ns).resizable().scaledToFit().frame(width: 36, height: 30)
                        } else {
                            Color.clear.frame(width: 36, height: 30)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("第 \(img.pages.map { String($0 + 1) }.joined(separator: ",")) 页 · \(img.resourceName) · \(img.pixelWidth)×\(img.pixelHeight)")
                                .font(.caption).lineLimit(1)
                            Text("\(img.originalFormat.displayName) · \(img.bitsPerComponent)bit · \(img.colorSpaceName) · \(img.referenced ? "已引用" : "未引用")\(img.note.isEmpty ? "" : " · " + img.note)")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let url = img.fileURL {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(max(0, (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? img.byteSize)), countStyle: .file))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 2)
                }.frame(minHeight: 160, maxHeight: 260)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("选择输出目录并导出") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || (!images.isEmpty && selectedIDs.isEmpty && scanned))
            }
        }.padding(22).frame(width: 720, height: 540)
        .onDisappear {
            if let dir = scanDir { try? FileManager.default.removeItem(at: dir) }
        }
    }

    private func options() -> PDFImageExtractor.Options {
        let fmt: ExportImageFormat = format == 1 ? .jpeg : (format == 2 ? .tiff : .png)
        return PDFImageExtractor.Options(format: fmt, jpegQuality: CGFloat(quality),
                                         minPixelSize: max(1, minSize), deduplicate: deduplicate,
                                         keepOriginalFormat: format == 3, preserveAlpha: preserveAlpha,
                                         skipUnreferenced: skipUnused)
    }

    private func scan() {
        guard let url = state.documentURL else { return }
        if let old = scanDir { try? FileManager.default.removeItem(at: old) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-scan-images-\(UUID().uuidString)")
        scanDir = tmp
        let opts = options()
        let password = state.currentPassword
        Task.detached(priority: .userInitiated) {
            let results = (try? PDFImageExtractor.extractImages(from: url, outputDirectory: tmp, options: opts, password: password)) ?? []
            let ids = Set(results.filter { $0.fileURL != nil }.map { $0.id })
            await MainActor.run {
                images = results
                selectedIDs = ids
                scanned = true
            }
        }
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "提取到此目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let baseOpts = options()
        var chosen: Set<String>? = nil
        if scanned { chosen = selectedIDs }
        let opts: PDFImageExtractor.Options
        if let chosen {
            if chosen.isEmpty {
                dismiss()
                state.errorMessage = "未勾选任何图片"
                return
            }
            var o = baseOpts
            o.onlyIDs = chosen
            opts = o
        } else {
            opts = baseOpts
        }
        let pw = state.currentPassword
        dismiss()
        state.runTask("正在提取内嵌图片…") { progress in
            let results = try PDFImageExtractor.extractImages(from: url, outputDirectory: dir, options: opts, password: pw, progress: progress)
            let ok = results.filter { $0.fileURL != nil }
            let skipped = results.count - ok.count
            var msg = "已提取 \(ok.count) 张图片到 \(dir.lastPathComponent)"
            if skipped > 0 { msg += "（跳过 \(skipped) 张）" }
            return msg
        }
    }
}

// MARK: - 裁剪

struct CropSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode: PageLayoutService.CropMode = .hard
    @State private var inputMode = 0   // 0 坐标 1 边距
    @State private var unit: LengthUnit = .pt
    @State private var xText = "0"; @State private var yText = "0"
    @State private var wText = "200"; @State private var hText = "200"
    @State private var topText = "5"; @State private var bottomText = "5"
    @State private var leftText = "5"; @State private var rightText = "5"
    @State private var scope = 2   // 0 当前页 1 选中页 2 全部
    @State private var batchFiles: [URL] = []
    @State private var previewImage: NSImage?
    @State private var dragStartRect: CGRect?

    private var pageSize: CGSize {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else {
            return CGSize(width: 595, height: 842)
        }
        return PDFExtrasSupport.displaySize(of: page)
    }

    /// 当前裁剪框（显示坐标系，pt）。
    private var cropRect: CGRect {
        if inputMode == 1 {
            let insets = EdgeInsetsPt(top: (Double(topText) ?? 0) * unit.pointsPerUnit,
                                     bottom: (Double(bottomText) ?? 0) * unit.pointsPerUnit,
                                     left: (Double(leftText) ?? 0) * unit.pointsPerUnit,
                                     right: (Double(rightText) ?? 0) * unit.pointsPerUnit)
            return PageLayoutService.resolvedCropRect(forDisplaySize: pageSize,
                                                      options: .init(rect: .zero, insets: insets))
        }
        return CGRect(x: (Double(xText) ?? 0) * unit.pointsPerUnit,
                      y: (Double(yText) ?? 0) * unit.pointsPerUnit,
                      width: (Double(wText) ?? 0) * unit.pointsPerUnit,
                      height: (Double(hText) ?? 0) * unit.pointsPerUnit)
    }

    private func syncFields(from rect: CGRect) {
        xText = fmt(unit.fromPoints(rect.minX)); yText = fmt(unit.fromPoints(rect.minY))
        wText = fmt(unit.fromPoints(rect.width)); hText = fmt(unit.fromPoints(rect.height))
    }

    private func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("裁剪页面").font(.title2.bold())
            Text("当前页显示尺寸：\(Int(pageSize.width)) × \(Int(pageSize.height)) pt（\(LengthUnit.mm.formatted(pageSize.width)) × \(LengthUnit.mm.formatted(pageSize.height))）。可在下方预览直接拖动裁剪框。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("裁剪语义", selection: $mode) {
                ForEach(PageLayoutService.CropMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.radioGroup)
            if mode == .box {
                Text("提示：仅改页面框会同时写入 MediaBox 与 CropBox，内容仍保留在文件里、可恢复；不同阅读器对两个框的取舍可能不同。").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text("单位")
                Picker("", selection: $unit) {
                    ForEach(LengthUnit.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 130)
                Text("输入方式")
                Picker("", selection: $inputMode) {
                    Text("坐标").tag(0)
                    Text("四边边距").tag(1)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
            }
            if inputMode == 0 {
                HStack {
                    Text("左边距"); TextField("0", text: $xText).frame(width: 64)
                    Text("下边距"); TextField("0", text: $yText).frame(width: 64)
                    Text("宽"); TextField("200", text: $wText).frame(width: 64)
                    Text("高"); TextField("200", text: $hText).frame(width: 64)
                }
            } else {
                HStack {
                    Text("上"); TextField("5", text: $topText).frame(width: 54)
                    Text("下"); TextField("5", text: $bottomText).frame(width: 54)
                    Text("左"); TextField("5", text: $leftText).frame(width: 54)
                    Text("右"); TextField("5", text: $rightText).frame(width: 54)
                    Text(unit.rawValue)
                }
            }
            Button("使用当前页整页尺寸") {
                xText = fmt(unit.fromPoints(0)); yText = fmt(unit.fromPoints(0))
                wText = fmt(unit.fromPoints(pageSize.width)); hText = fmt(unit.fromPoints(pageSize.height))
            }.controlSize(.small)

            // 预览：页面缩略图 + 可拖拽裁剪框
            if let img = previewImage {
                CropPreviewView(image: img, pageSize: pageSize, cropRect: cropRect,
                                onRectChanged: { newRect in
                                    inputMode = 0
                                    syncFields(from: newRect)
                                })
                .frame(height: 260)
            }

            Picker("范围", selection: $scope) {
                Text("当前页").tag(0); Text("选中页").tag(1); Text("全部页面").tag(2)
            }.pickerStyle(.segmented)
            HStack(spacing: 8) {
                Text("批量").font(.caption)
                Button("添加多个文件…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { batchFiles = panel.urls }
                }.controlSize(.small)
                if !batchFiles.isEmpty {
                    Text("已选 \(batchFiles.count) 个文件").font(.caption).foregroundStyle(.secondary)
                    Button("清空") { batchFiles = [] }.controlSize(.small)
                }
            }
            Text("提示：真裁剪会重绘可见区域（矢量文字仍可搜索）；未选中的页面保持原样。原文件永远不会被修改。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(batchFiles.isEmpty ? "执行裁剪" : "批量裁剪 \(batchFiles.count) 个文件") { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil && batchFiles.isEmpty)
            }
        }.padding(22).frame(width: 600)
            .onAppear { renderPreview() }
            .onChange(of: state.currentPageIndex) { _, _ in renderPreview() }
    }

    private func renderPreview() {
        guard let page = state.document?.page(at: state.currentPageIndex),
              let cg = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: 900) else { return }
        previewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func run() {
        let insets: EdgeInsetsPt? = inputMode == 1
            ? EdgeInsetsPt(top: (Double(topText) ?? 0) * unit.pointsPerUnit,
                           bottom: (Double(bottomText) ?? 0) * unit.pointsPerUnit,
                           left: (Double(leftText) ?? 0) * unit.pointsPerUnit,
                           right: (Double(rightText) ?? 0) * unit.pointsPerUnit)
            : nil
        let rect = cropRect
        if insets == nil, rect.width <= 1 || rect.height <= 1 {
            state.errorMessage = "裁剪宽高必须大于 1pt"; return
        }
        let options = PageLayoutService.CropOptions(rect: rect, insets: insets, pageIndices: nil, mode: mode)
        let files = batchFiles
        let password = state.currentPassword
        let page = state.currentPageIndex
        let scopeValue = scope
        if !files.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "裁剪结果输出到此目录"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            dismiss()
            state.runTask("正在批量裁剪…") { progress in
                let outs = try PageLayoutService.cropBatch(urls: files, options: options, outputDirectory: dir, password: password, progress: progress)
                return "已批量裁剪 \(outs.count) 个文件到 \(dir.lastPathComponent)"
            }
            return
        }
        guard let url = state.documentURL else { return }
        var pages: [Int]?
        switch scopeValue {
        case 0: pages = [state.currentPageIndex]
        case 1: pages = state.selectedPages.sorted().isEmpty ? [state.currentPageIndex] : state.selectedPages.sorted()
        default: pages = nil
        }
        let finalOptions = PageLayoutService.CropOptions(rect: rect, insets: insets, pageIndices: pages, mode: mode)
        let out = state.makeWorkingSnapshotURL(prefix: "crop")
        dismiss()
        state.runTask("正在裁剪…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "裁剪页面",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            try PageLayoutService.crop(url: url, options: finalOptions, outputURL: out, password: password, progress: progress)
            return "裁剪完成（⌘Z 撤销，⌘S 保存）"
        }
    }
}

/// 裁剪预览：显示页面缩略图与可拖动/缩放的裁剪框（显示坐标系左下原点，与引擎一致）。
private struct CropPreviewView: View {
    let image: NSImage
    let pageSize: CGSize
    let cropRect: CGRect
    let onRectChanged: (CGRect) -> Void
    @State private var dragMode: Int = 0   // 1 移动 2 右下角缩放
    @State private var startRect: CGRect = .zero

    var body: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width, height: geo.size.height)
            let scale = min(avail.width / max(1, pageSize.width), avail.height / max(1, pageSize.height))
            let pageW = pageSize.width * scale
            let pageH = pageSize.height * scale
            let pageOrigin = CGPoint(x: (avail.width - pageW) / 2, y: (avail.height - pageH) / 2)
            ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: pageW, height: pageH)
                    .position(x: pageOrigin.x + pageW / 2, y: pageOrigin.y + pageH / 2)
                let clamped = cropRect.intersection(CGRect(origin: .zero, size: pageSize))
                let vr = CGRect(x: pageOrigin.x + clamped.minX * scale,
                                y: pageOrigin.y + (pageSize.height - clamped.maxY) * scale,
                                width: clamped.width * scale,
                                height: clamped.height * scale)
                Rectangle()
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: max(1, vr.width), height: max(1, vr.height))
                    .position(x: vr.midX, y: vr.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                if dragMode == 0 { dragMode = 1; startRect = cropRect }
                                let dx = value.translation.width / scale
                                let dy = -value.translation.height / scale
                                var r = startRect.offsetBy(dx: dx, dy: dy)
                                r.origin.x = min(max(0, r.origin.x), max(0, pageSize.width - r.width))
                                r.origin.y = min(max(0, r.origin.y), max(0, pageSize.height - r.height))
                                onRectChanged(r)
                            }
                            .onEnded { _ in dragMode = 0 }
                    )
                // 右下角缩放手柄
                Circle().fill(Color.accentColor)
                    .frame(width: 12, height: 12)
                    .position(x: vr.maxX, y: vr.maxY)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                if dragMode == 0 || dragMode == 1 { dragMode = 2; startRect = cropRect }
                                let dx = value.translation.width / scale
                                let dy = -value.translation.height / scale
                                var r = startRect
                                let maxW = pageSize.width - r.minX
                                let maxH = pageSize.height - r.minY
                                r.size.width = min(max(10, startRect.width + dx), max(10, maxW))
                                r.size.height = min(max(10, startRect.height + dy), max(10, maxH))
                                onRectChanged(r)
                            }
                            .onEnded { _ in dragMode = 0 }
                    )
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 修改页面尺寸

struct PageSizeSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var preset: PageLayoutService.PageSizePreset = .a4
    @State private var customW = "210"
    @State private var customH = "297"
    @State private var unit: LengthUnit = .mm
    @State private var contentMode: PageLayoutService.ContentMode = .contain
    @State private var alignment: PageLayoutService.ContentAlignment = .center
    @State private var orientationChoice = 0 // 0 keep 1 portrait 2 landscape
    @State private var rotationChoice = 0    // 0 90 180 270
    @State private var margin: Double = 0
    @State private var previewImage: NSImage?
    @State private var batchFiles: [URL] = []

    private var pageSize: CGSize {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else {
            return CGSize(width: 595, height: 842)
        }
        return PDFExtrasSupport.displaySize(of: page)
    }

    private var targetSize: CGSize {
        if preset == .custom {
            let w = (Double(customW) ?? 210) * unit.pointsPerUnit
            let h = (Double(customH) ?? 297) * unit.pointsPerUnit
            return CGSize(width: max(1, w), height: max(1, h))
        }
        if let s = preset.portraitSize { return s }
        return pageSize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("修改页面尺寸").font(.title2.bold())
            Picker("目标纸张", selection: $preset) {
                ForEach(PageLayoutService.PageSizePreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if preset == .custom {
                HStack {
                    Text("宽"); TextField("210", text: $customW).frame(width: 64)
                    Text("高"); TextField("297", text: $customH).frame(width: 64)
                    Picker("", selection: $unit) {
                        ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 80)
                    Text("= \(Int(unit.toPoints(Double(customW) ?? 0))) × \(Int(unit.toPoints(Double(customH) ?? 0))) pt").font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("内容处理", selection: $contentMode) {
                ForEach(PageLayoutService.ContentMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.radioGroup)
            if contentMode == .contain || contentMode == .none {
                HStack {
                    Text("对齐")
                    Picker("", selection: $alignment) {
                        ForEach(PageLayoutService.ContentAlignment.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 110)
                }
            }
            HStack {
                Text("方向")
                Picker("", selection: $orientationChoice) {
                    Text("保持每页方向").tag(0)
                    Text("统一纵向").tag(1)
                    Text("统一横向").tag(2)
                }.labelsHidden().frame(width: 150)
                Text("叠加旋转")
                Picker("", selection: $rotationChoice) {
                    Text("0°").tag(0); Text("90°").tag(90); Text("180°").tag(180); Text("270°").tag(270)
                }.labelsHidden().frame(width: 90)
            }
            HStack {
                Text("页边距")
                TextField("0", value: $margin, format: .number).frame(width: 60)
                Text("mm")
                Spacer()
            }
            // 目标纸张与内容框预览
            PageSizePreview(image: previewImage, sourceSize: pageSize, targetSize: targetSize,
                            contentMode: contentMode, alignment: alignment, margin: CGFloat(margin) * LengthUnit.mm.pointsPerUnit)
                .frame(height: 170)
            HStack(spacing: 8) {
                Text("批量").font(.caption)
                Button("添加多个文件…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { batchFiles = panel.urls }
                }.controlSize(.small)
                if !batchFiles.isEmpty {
                    Text("已选 \(batchFiles.count) 个文件").font(.caption).foregroundStyle(.secondary)
                    Button("清空") { batchFiles = [] }.controlSize(.small)
                }
            }
            if contentMode == .cover {
                Text("填充（cover）会裁掉超出纸张比例的部分，请确认成品内容。").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(batchFiles.isEmpty ? "应用" : "批量应用 \(batchFiles.count) 个文件") { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil && batchFiles.isEmpty)
            }
        }.padding(22).frame(width: 600)
            .onAppear { renderPreview() }
            .onChange(of: state.currentPageIndex) { _, _ in renderPreview() }
    }

    private func renderPreview() {
        guard let page = state.document?.page(at: state.currentPageIndex),
              let cg = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: 700) else { return }
        previewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func run() {
        let custom = preset == .custom
            ? CGSize(width: (Double(customW) ?? 210) * unit.pointsPerUnit, height: (Double(customH) ?? 297) * unit.pointsPerUnit)
            : nil
        let ori: PageLayoutService.ResizeOptions.Orientation? = orientationChoice == 1 ? .portrait : (orientationChoice == 2 ? .landscape : nil)
        let options = PageLayoutService.ResizeOptions(targetPreset: preset, customSize: custom, margin: CGFloat(margin) * LengthUnit.mm.pointsPerUnit,
                                                      keepOrientation: true, orientation: ori,
                                                      contentMode: contentMode, alignment: alignment,
                                                      overlayRotation: rotationChoice)
        let password = state.currentPassword
        let files = batchFiles
        if !files.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "改尺寸结果输出到此目录"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            dismiss()
            state.runTask("正在批量调整页面尺寸…") { progress in
                let outs = try PageLayoutService.changePageSizeBatch(urls: files, options: options, outputDirectory: dir, password: password, progress: progress)
                return "已批量调整 \(outs.count) 个文件到 \(dir.lastPathComponent)"
            }
            return
        }
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "pagesize")
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在调整页面尺寸…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "修改页面尺寸",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            try PageLayoutService.changePageSize(url: url, options: options, outputURL: out, password: password, progress: progress)
            return "页面尺寸已调整（⌘Z 撤销，⌘S 保存）"
        }
    }
}

private struct PageSizePreview: View {
    let image: NSImage?
    let sourceSize: CGSize
    let targetSize: CGSize
    let contentMode: PageLayoutService.ContentMode
    let alignment: PageLayoutService.ContentAlignment
    let margin: CGFloat

    var body: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width, height: geo.size.height)
            let scale = min(avail.width / max(1, targetSize.width), avail.height / max(1, targetSize.height))
            let pageW = targetSize.width * scale
            let pageH = targetSize.height * scale
            let ox = (avail.width - pageW) / 2
            let oy = (avail.height - pageH) / 2
            let contentRect = CGRect(x: ox + margin * scale, y: oy + margin * scale,
                                     width: max(1, pageW - margin * 2 * scale), height: max(1, pageH - margin * 2 * scale))
            let src = sourceSize.width > 0 && sourceSize.height > 0 ? sourceSize : CGSize(width: 1, height: 1)
            let fitScale: CGFloat = {
                switch contentMode {
                case .contain: return min(contentRect.width / src.width, contentRect.height / src.height)
                case .cover: return max(contentRect.width / src.width, contentRect.height / src.height)
                case .none: return scale
                case .stretch: return 1
                }
            }()
            let drawnW: CGFloat = contentMode == .stretch ? contentRect.width : src.width * fitScale
            let drawnH: CGFloat = contentMode == .stretch ? contentRect.height : src.height * fitScale
            let cx: CGFloat = {
                if contentMode == .cover { return contentRect.midX }
                switch alignment.horizontal {
                case -1: return contentRect.minX + drawnW / 2
                case 1: return contentRect.maxX - drawnW / 2
                default: return contentRect.midX
                }
            }()
            let cy: CGFloat = {
                if contentMode == .cover { return contentRect.midY }
                switch alignment.vertical {
                case 1: return contentRect.minY + drawnH / 2
                case -1: return contentRect.maxY - drawnH / 2
                default: return contentRect.midY
                }
            }()
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.white)
                    .frame(width: pageW, height: pageH)
                    .position(x: ox + pageW / 2, y: oy + pageH / 2)
                    .shadow(radius: 2)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: max(1, drawnW), height: max(1, drawnH))
                        .position(x: cx, y: cy)
                } else {
                    Rectangle().fill(Color.gray.opacity(0.2))
                        .frame(width: max(1, drawnW), height: max(1, drawnH))
                        .position(x: cx, y: cy)
                }
                Rectangle().stroke(Color.secondary.opacity(0.6), lineWidth: 1)
                    .frame(width: contentRect.width, height: contentRect.height)
                    .position(x: contentRect.midX, y: contentRect.midY)
            }
            .clipped()
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 拼版预览画布

struct ImpositionPreviewCanvas: View {
    let preview: ImpositionPreview

    var body: some View {
        if preview.sheets.isEmpty {
            Text("没有可预览的页面").font(.caption).foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 12) {
                    ForEach(preview.sheets, id: \.sheetIndex) { sheet in
                        GeometryReader { geo in
                            let scale = min(geo.size.width / max(1, sheet.size.width), geo.size.height / max(1, sheet.size.height))
                            let w = sheet.size.width * scale
                            let h = sheet.size.height * scale
                            ZStack(alignment: .topLeading) {
                                Rectangle().fill(Color.white).frame(width: w, height: h)
                                    .shadow(radius: 1)
                                ForEach(Array(sheet.cells.enumerated()), id: \.offset) { _, cell in
                                    let cellView = CGRect(x: cell.rect.minX * scale,
                                                          y: (sheet.size.height - cell.rect.maxY) * scale,
                                                          width: cell.rect.width * scale,
                                                          height: cell.rect.height * scale)
                                    Rectangle()
                                        .stroke(Color.accentColor.opacity(0.55), lineWidth: 0.8)
                                        .frame(width: cellView.width, height: cellView.height)
                                        .overlay(Text(cell.pageIndex.map { "\($0 + 1)" } ?? "白")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(cell.pageIndex == nil ? Color.secondary : Color.accentColor))
                                        .position(x: cellView.midX, y: cellView.midY)
                                }
                                ForEach(sheet.foldLinesVerticalX, id: \.self) { x in
                                    Path { p in
                                        p.move(to: CGPoint(x: x * scale, y: 0))
                                        p.addLine(to: CGPoint(x: x * scale, y: h))
                                    }.stroke(Color.orange, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                }
                                ForEach(sheet.foldLinesHorizontalY, id: \.self) { y in
                                    Path { p in
                                        p.move(to: CGPoint(x: 0, y: (sheet.size.height - y) * scale))
                                        p.addLine(to: CGPoint(x: w, y: (sheet.size.height - y) * scale))
                                    }.stroke(Color.orange, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                }
                            }
                        }
                        .frame(width: 150, height: 200)
                        .overlay(alignment: .bottom) {
                            Text("第 \(sheet.sheetIndex + 1) 张").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }.padding(8)
            }
            Text("页序：\(preview.pageOrderText)").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}

// MARK: - N 合 1

struct NUpSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var columns = 2
    @State private var rows = 2
    @State private var paperChoice = 0   // 0 A4 1 A3 2 A5 3 Letter 4 自定义
    @State private var landscape = false
    @State private var gapMM: Double = 3
    @State private var marginMM: Double = 8
    @State private var drawBorder = true
    @State private var showPageNumbers = false
    @State private var drawCropMarks = false
    @State private var drawRegistration = false
    @State private var autoRotate = true
    @State private var rangeKind = 0    // 0 全部 1 自定义
    @State private var customRange = ""
    @State private var customW = "210"; @State private var customH = "297"

    private var perSheet: Int { max(1, columns * rows) }
    private var totalPages: Int { state.summary?.pageCount ?? 0 }

    private var paperSize: CGSize {
        switch paperChoice {
        case 1: return CGSize(width: 841.89, height: 1190.55)
        case 2: return CGSize(width: 419.53, height: 595.28)
        case 3: return CGSize(width: 612, height: 792)
        case 4:
            return CGSize(width: LengthUnit.mm.toPoints(Double(customW) ?? 210),
                          height: LengthUnit.mm.toPoints(Double(customH) ?? 297))
        default: return CGSize(width: 595.28, height: 841.89)
        }
    }

    private var currentOptions: PageLayoutService.NUpOptions {
        var pageIndices: [Int]?
        if rangeKind == 1, let groups = try? PDFDocumentService.parsePageRanges(customRange) {
            pageIndices = groups.flatMap { $0 }
        }
        return PageLayoutService.NUpOptions(columns: columns, rows: rows, paperSize: paperSize,
                                            landscape: landscape, gap: LengthUnit.mm.toPoints(gapMM),
                                            margin: LengthUnit.mm.toPoints(marginMM),
                                            drawBorder: drawBorder, showPageNumbers: showPageNumbers,
                                            drawCropMarks: drawCropMarks,
                                            drawRegistration: drawRegistration,
                                            autoRotate: autoRotate, pageIndices: pageIndices)
    }

    private var preview: ImpositionPreview {
        ImpositionPreview.nUp(totalPages: max(1, totalPages), options: currentOptions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("N 合 1（每张纸多页）").font(.title2.bold())
            Text("把多页缩排放到一张纸上，适合打印讲义、资料；支持 mm 输入、自动旋转与印前裁切线/套准标记。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("每行"); TextField("2", value: $columns, format: .number).frame(width: 50)
                Text("页 × 每列"); TextField("2", value: $rows, format: .number).frame(width: 50)
                Text("页 = 每张 \(perSheet) 页").foregroundStyle(.secondary)
                Spacer()
                Picker("纸张", selection: $paperChoice) {
                    Text("A4").tag(0); Text("A3").tag(1); Text("A5").tag(2); Text("Letter").tag(3); Text("自定义").tag(4)
                }.frame(width: 170)
                Picker("方向", selection: $landscape) {
                    Text("纵向").tag(false); Text("横向").tag(true)
                }.labelsHidden().frame(width: 90)
            }
            if paperChoice == 4 {
                HStack {
                    Text("纸张宽"); TextField("210", text: $customW).frame(width: 60); Text("mm")
                    Text("高"); TextField("297", text: $customH).frame(width: 60); Text("mm")
                }
            }
            HStack {
                Text("页间距"); TextField("3", value: $gapMM, format: .number).frame(width: 56); Text("mm")
                Text("外边距"); TextField("8", value: $marginMM, format: .number).frame(width: 56); Text("mm")
            }
            HStack {
                Toggle("自动旋转", isOn: $autoRotate)
                Toggle("绘制页框", isOn: $drawBorder)
                Toggle("显示页码", isOn: $showPageNumbers)
            }.font(.callout)
            HStack {
                Toggle("裁切线", isOn: $drawCropMarks)
                Toggle("套准标记", isOn: $drawRegistration)
            }.font(.callout)
            HStack {
                Picker("页范围", selection: $rangeKind) {
                    Text("全部页面").tag(0); Text("自定义").tag(1)
                }.frame(width: 150)
                if rangeKind == 1 { TextField("如 1-3,5", text: $customRange).textFieldStyle(.roundedBorder).frame(width: 110) }
            }
            Text("排布预览（第 1 张纸；共 \(preview.sheets.count) 张）").font(.caption).foregroundStyle(.secondary)
            ImpositionPreviewCanvas(preview: preview).frame(height: 230)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("生成 N 合 1 PDF") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 640, height: 580)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let options = currentOptions
        let out = state.makeWorkingSnapshotURL(prefix: "nup")
        let password = state.currentPassword
        let sheetCount = perSheet
        dismiss()
        state.runTask("正在拼版…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "\(sheetCount) 合 1 拼版",
                                       keepingPage: 0, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            try PageLayoutService.nUp(url: url, options: options, outputURL: out, password: password, progress: progress)
            return "已生成 \(sheetCount) 合 1 拼版（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 小册子

struct BookletSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var landscape = true
    @State private var marginMM: Double = 0
    @State private var gapMM: Double = 0
    @State private var drawBorder = false
    @State private var pagesPerSheet = 2
    @State private var drawFoldLine = true
    @State private var drawCropMarks = false
    @State private var autoRotate = true
    @State private var rangeKind = 0
    @State private var customRange = ""

    private var totalPages: Int { state.summary?.pageCount ?? 0 }

    private var options: PageLayoutService.BookletOptions {
        var pageIndices: [Int]?
        if rangeKind == 1, let groups = try? PDFDocumentService.parsePageRanges(customRange) {
            pageIndices = groups.flatMap { $0 }
        }
        return PageLayoutService.BookletOptions(landscape: landscape,
                                                gap: LengthUnit.mm.toPoints(gapMM),
                                                margin: LengthUnit.mm.toPoints(marginMM),
                                                drawBorder: drawBorder,
                                                pagesPerSheet: pagesPerSheet,
                                                pageIndices: pageIndices,
                                                drawFoldLine: drawFoldLine,
                                                drawCropMarks: drawCropMarks,
                                                autoRotate: autoRotate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("生成小册子（对折装订）").font(.title2.bold())
            Text("按骑马钉顺序重排页面：2 页/张为每张纸左右各一页；4 页/张为一张纸正反 4 页（页序 8,1,2,7 / 6,3,4,5）。双面打印后对折即可装订。").font(.callout).foregroundStyle(.secondary)
            Picker("每张页数", selection: $pagesPerSheet) {
                Text("2 页/张（对折）").tag(2)
                Text("4 页/张（2×2）").tag(4)
            }.pickerStyle(.segmented).frame(width: 320)
            Picker("纸张", selection: $landscape) {
                Text("A4 横向（推荐，对折成 A5）").tag(true)
                Text("A4 纵向").tag(false)
            }.pickerStyle(.segmented)
            HStack {
                Text("页间距"); TextField("0", value: $gapMM, format: .number).frame(width: 56); Text("mm")
                Text("外边距"); TextField("0", value: $marginMM, format: .number).frame(width: 56); Text("mm")
                Picker("范围", selection: $rangeKind) {
                    Text("全部").tag(0); Text("自定义").tag(1)
                }.frame(width: 110)
                if rangeKind == 1 { TextField("1-8", text: $customRange).textFieldStyle(.roundedBorder).frame(width: 70) }
            }
            HStack {
                Toggle("折线", isOn: $drawFoldLine)
                Toggle("裁切线", isOn: $drawCropMarks)
                Toggle("自动旋转", isOn: $autoRotate)
                Toggle("页框", isOn: $drawBorder)
            }.font(.callout)
            let pv = ImpositionPreview.booklet(totalPages: max(1, totalPages), options: options)
            Text("页序预览（共 \(pv.sheets.count) 张纸）").font(.caption).foregroundStyle(.secondary)
            ImpositionPreviewCanvas(preview: pv).frame(height: 220)
            Text("提示：先用普通打印机双面（长边翻转）打印，再沿中线对折，按页码顺序装订。").font(.caption).foregroundStyle(.orange)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("生成小册子") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 640, height: 600)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let opts = options
        let out = state.makeWorkingSnapshotURL(prefix: "booklet")
        let password = state.currentPassword
        let per = pagesPerSheet
        dismiss()
        state.runTask("正在生成小册子…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "生成小册子",
                                       keepingPage: 0, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            let padded = try PageLayoutService.makeBooklet(url: url, options: opts, outputURL: out, password: password, progress: progress)
            return "小册子已生成（共 \(padded) 页，每张 \(per) 页，⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 海报分块

struct PosterSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var scale: Double = 2.0
    @State private var autoGrid = true
    @State private var columns = 2
    @State private var rows = 2
    @State private var overlap: Double = 0
    @State private var drawBorder = true

    private var pageSize: CGSize {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else {
            return CGSize(width: 595, height: 842)
        }
        return PDFExtrasSupport.displaySize(of: page)
    }

    private var currentOptions: PageLayoutService.PosterOptions {
        PageLayoutService.PosterOptions(scale: CGFloat(scale),
                                        columns: autoGrid ? nil : max(1, columns),
                                        rows: autoGrid ? nil : max(1, rows),
                                        overlap: CGFloat(overlap), drawBorder: drawBorder)
    }

    private var preview: PosterPreview {
        ImpositionPreview.poster(sourceSize: pageSize, options: currentOptions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("海报分块（大图拼接打印）").font(.title2.bold())
            Text("把每页放大后切成多块，每块打印到一张纸上，拼接成海报。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("放大倍数")
                Slider(value: $scale, in: 1.5...6, step: 0.5).frame(width: 180)
                Text(String(format: "%.1f×", scale)).monospacedDigit()
                Toggle("按放大倍数自动计算行列", isOn: $autoGrid)
            }
            if !autoGrid {
                HStack {
                    Text("列"); TextField("2", value: $columns, format: .number).frame(width: 50)
                    Text("行"); TextField("2", value: $rows, format: .number).frame(width: 50)
                }
            }
            HStack {
                Text("分块重叠"); TextField("0", value: $overlap, format: .number).frame(width: 60); Text("pt（便于拼接）")
                Toggle("绘制分块边框", isOn: $drawBorder)
            }
            Text("分块预览（\(preview.columns) 列 × \(preview.rows) 行 = \(preview.totalTiles) 块；源页 \(Int(pageSize.width))×\(Int(pageSize.height)) pt，放大后 \(Int(preview.scaledSize.width))×\(Int(preview.scaledSize.height)) pt）")
                .font(.caption).foregroundStyle(.secondary)
            PosterPreviewCanvas(preview: preview).frame(height: 200)
            Text("提示：自动模式下，放大 2 倍通常得到 2×2 = 4 块（A4 原页 → 4 张 A4 拼成 A2）。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("生成海报分块") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 600, height: 520)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let options = currentOptions
        let out = state.makeWorkingSnapshotURL(prefix: "poster")
        let password = state.currentPassword
        dismiss()
        state.runTask("正在生成海报分块…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "海报分块",
                    keepingPage: 0,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            let r = try PageLayoutService.makePoster(url: url, options: options, outputURL: out, password: password, progress: progress)
            return "已生成 \(r.columns)×\(r.rows) = \(r.pageCount) 块（⌘Z 撤销，⌘S 保存）"
        }
    }
}

/// 海报分块预览：在缩放后的源页框上叠加列/行网格与每块序号（按行优先，顶部在第一行）。
struct PosterPreviewCanvas: View {
    let preview: PosterPreview

    var body: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width, height: geo.size.height)
            let margin: CGFloat = 12
            let fitScale = min((avail.width - margin * 2) / max(1, preview.scaledSize.width),
                               (avail.height - margin * 2) / max(1, preview.scaledSize.height))
            let drawW = preview.scaledSize.width * fitScale
            let drawH = preview.scaledSize.height * fitScale
            let ox = (avail.width - drawW) / 2
            let oy = (avail.height - drawH) / 2
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.white)
                    .frame(width: drawW, height: drawH)
                    .position(x: ox + drawW / 2, y: oy + drawH / 2)
                    .shadow(radius: 1)
                // 每块 tile 映射到虚拟页面的视图坐标
                ForEach(0..<max(1, preview.totalTiles), id: \.self) { idx in
                    let v = preview.virtualRect(tileIndex: idx)
                    // 显示坐标（左下原点）→ 缩放后视图坐标（左上原点）
                    let vx = ox + v.minX * fitScale
                    let vy = oy + (preview.scaledSize.height - v.maxY) * fitScale
                    let vw = min(v.width, preview.scaledSize.width - v.minX) * fitScale
                    let vh = min(v.height, preview.scaledSize.height - v.minY) * fitScale
                    Rectangle()
                        .stroke(Color.accentColor.opacity(0.85), lineWidth: 1)
                        .frame(width: max(1, vw), height: max(1, vh))
                        .overlay(Text("\(idx + 1)").font(.caption2.monospacedDigit()).foregroundStyle(Color.accentColor))
                        .position(x: vx + vw / 2, y: vy + vh / 2)
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 一页拆两半

struct HalveSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var vertical = true

    private var pageSize: CGSize {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else {
            return CGSize(width: 595, height: 842)
        }
        return PDFExtrasSupport.displaySize(of: page)
    }

    private var preview: HalvePreview {
        ImpositionPreview.halve(sourceSize: pageSize, vertical: vertical)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("一页拆两半").font(.title2.bold())
            Text("把每页按中线拆成两页（适合把 A3 扫描件拆成两页 A4，或把长图切成两半）。").font(.callout).foregroundStyle(.secondary)
            Picker("拆分方向", selection: $vertical) {
                Text("左右对半（竖切）").tag(true)
                Text("上下对半（横切）").tag(false)
            }.pickerStyle(.segmented)
            Text("拆分预览（原页 1 拆为 2 页，输出每页 \(Int(preview.outputSize.width))×\(Int(preview.outputSize.height)) pt）")
                .font(.caption).foregroundStyle(.secondary)
            HalvePreviewCanvas(preview: preview).frame(height: 190)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("拆分为两页/原页") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 540, height: 420)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "halve")
        let v = vertical
        let password = state.currentPassword
        dismiss()
        state.runTask("正在拆分页面…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "一页拆两半",
                    keepingPage: 0,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try PageLayoutService.halvePages(url: url, vertical: v, outputURL: out, password: password, progress: progress)
            return "已拆半（⌘Z 撤销，⌘S 保存）"
        }
    }
}

/// 一页拆两半预览：源页框 + 分割线 + 两半的序号标记（1 / 2，显示坐标左下原点）。
struct HalvePreviewCanvas: View {
    let preview: HalvePreview

    var body: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width, height: geo.size.height)
            let margin: CGFloat = 12
            let fitScale = min((avail.width - margin * 2) / max(1, preview.sourceSize.width),
                               (avail.height - margin * 2) / max(1, preview.sourceSize.height))
            let w = preview.sourceSize.width * fitScale
            let h = preview.sourceSize.height * fitScale
            let ox = (avail.width - w) / 2
            let oy = (avail.height - h) / 2
            let first = CGRect(x: ox + preview.firstRect.minX * fitScale,
                               y: oy + (preview.sourceSize.height - preview.firstRect.maxY) * fitScale,
                               width: preview.firstRect.width * fitScale,
                               height: preview.firstRect.height * fitScale)
            let second = CGRect(x: ox + preview.secondRect.minX * fitScale,
                                y: oy + (preview.sourceSize.height - preview.secondRect.maxY) * fitScale,
                                width: preview.secondRect.width * fitScale,
                                height: preview.secondRect.height * fitScale)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.white).frame(width: w, height: h)
                    .position(x: ox + w / 2, y: oy + h / 2)
                    .shadow(radius: 1)
                Rectangle().fill(Color.accentColor.opacity(0.18))
                    .frame(width: first.width, height: first.height)
                    .overlay(Text("第 1 页").font(.caption).foregroundStyle(Color.accentColor))
                    .position(x: first.midX, y: first.midY)
                Rectangle().fill(Color.orange.opacity(0.18))
                    .frame(width: second.width, height: second.height)
                    .overlay(Text("第 2 页").font(.caption).foregroundStyle(Color.orange))
                    .position(x: second.midX, y: second.midY)
                // 分割线
                Path { p in
                    if preview.vertical {
                        p.move(to: CGPoint(x: ox + w / 2, y: oy))
                        p.addLine(to: CGPoint(x: ox + w / 2, y: oy + h))
                    } else {
                        p.move(to: CGPoint(x: ox, y: oy + h / 2))
                        p.addLine(to: CGPoint(x: ox + w, y: oy + h / 2))
                    }
                }.stroke(Color.red, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                Rectangle().stroke(Color.secondary.opacity(0.6), lineWidth: 1)
                    .frame(width: w, height: h)
                    .position(x: ox + w / 2, y: oy + h / 2)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 修复 PDF

struct RepairSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var repairPassword = ""
    @State private var strength: RepairReport.Strength = .standard
    @State private var diagnoseOnly = false
    @State private var allowPermissionBypass = false
    @State private var deskew = false
    @State private var issues: [DiagnosticIssue] = []
    @State private var summary = ""
    @State private var lastReportText = ""
    @State private var lastReport: RepairReport?
    @State private var diagnosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("修复 PDF").font(.title2.bold())
            Text("先诊断问题清单，再分级修复：逐页重写 → 重建交叉引用表 → 栅格化兜底（文本不可搜索但绝不静默丢页）。原文件只读，输出新文件。")
                .font(.callout).foregroundStyle(.secondary)
            if state.documentURL != nil {
                Text("当前文档：\(state.displayFileName)").font(.caption).foregroundStyle(.secondary)
            }
            SecureField("加密 PDF 的打开密码（若加密则填）", text: $repairPassword).textFieldStyle(.roundedBorder).frame(width: 280)
            HStack {
                Picker("修复强度", selection: $strength) {
                    ForEach(RepairReport.Strength.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 280)
                Toggle("扫描件纠偏", isOn: $deskew)
                Toggle("仅诊断（不产出文件）", isOn: $diagnoseOnly)
            }
            Toggle("允许绕过仅权限限制（仅限自有文档）", isOn: $allowPermissionBypass)
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("诊断当前文档") { diagnose(state.documentURL) }.disabled(state.documentURL == nil || diagnosing)
                Button("选择文件诊断/修复…") { pickAndRepair() }
                if diagnosing { ProgressView().controlSize(.small) }
                Spacer()
                Button("修复当前文档") { repair(state.documentURL) }.disabled(state.documentURL == nil || diagnoseOnly)
                Button("关闭") { dismiss() }
            }
            if !summary.isEmpty { Text("诊断结论：\(summary)").font(.caption).foregroundStyle(.secondary) }
            if !issues.isEmpty {
                List(issues) { issue in
                    HStack(alignment: .top, spacing: 6) {
                        Text(issue.severity.title).font(.caption2).foregroundStyle(severityColor(issue.severity)).bold().frame(width: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(issue.kind.title)\(issue.pages.isEmpty ? "" : "（第 \(issue.pages.map { String($0 + 1) }.joined(separator: ",")) 页）")")
                                .font(.caption.bold())
                            Text(issue.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }.frame(minHeight: 120, maxHeight: 180)
            }
            if !lastReportText.isEmpty {
                ScrollView {
                    Text(lastReportText).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 120)
                    .padding(6).background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }.padding(22).frame(width: 620, height: 540)
    }

    private func severityColor(_ s: DiagnosticSeverity) -> Color {
        s == .error ? .red : (s == .warning ? .orange : .blue)
    }

    private func diagnose(_ url: URL?) {
        guard let url else { return }
        let pw: String? = repairPassword.isEmpty ? (state.documentURL == url ? state.currentPassword : nil) : repairPassword
        diagnosing = true
        Task.detached(priority: .userInitiated) {
            let report = PDFDiagnostics.diagnose(url: url, password: pw)
            await MainActor.run {
                diagnosing = false
                issues = report.issues
                summary = report.summary
                lastReportText = report.textReport
            }
        }
    }

    private func pickAndRepair() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.message = "选择需要诊断或修复的 PDF 文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        repair(url)
    }

    private func repair(_ url: URL?) {
        guard let url else { return }
        let isCurrentDoc = (url == state.documentURL)
        let password: String? = !repairPassword.isEmpty ? repairPassword : (isCurrentDoc ? state.currentPassword : nil)
        let options = RepairOptions(strength: strength, diagnoseOnly: diagnoseOnly,
                                    allowPermissionBypass: allowPermissionBypass,
                                    deskewScans: deskew, password: password)
        let page = state.currentPageIndex
        if isCurrentDoc && !diagnoseOnly {
            let out = state.makeWorkingSnapshotURL(prefix: "repair")
            dismiss()
            state.runTask("正在修复…", onSuccess: { _ in
                Task { @MainActor in
                    state.openEditedResult(url: out, password: password, actionName: "修复 PDF",
                                           keepingPage: page, keepSaveTarget: true, markUnsaved: true)
                }
            }) { progress in
                let r = try PDFRepairService.repair(url: url, outputURL: out, options: options, progress: progress)
                return "修复完成（\(r.method)，\(r.pageCount) 页）：\(r.note)"
            }
        } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = diagnoseOnly ? [.json] : [.pdf]
            panel.canCreateDirectories = true
            panel.directoryURL = url.deletingLastPathComponent()
            panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + (diagnoseOnly ? "-诊断报告.json" : "-修复.pdf")
            guard panel.runModal() == .OK, let out = panel.url else { return }
            let onlyDiagnose = diagnoseOnly
            state.runTask("正在处理…", onSuccess: { _ in
                if !onlyDiagnose {
                    Task { @MainActor in state.openInNewTab(url: out, password: password) }
                }
            }) { progress in
                let r = try PDFRepairService.repair(url: url, outputURL: out, options: options, progress: progress)
                if onlyDiagnose {
                    try r.report.jsonText().write(to: out, atomically: true, encoding: .utf8)
                    return "诊断报告已导出：\(out.lastPathComponent)"
                }
                return "修复完成（\(r.method)，\(r.pageCount) 页）：\(out.lastPathComponent)"
            }
        }
    }
}

// MARK: - 拍平

struct FlattenSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var keepTextLayer = false
    @State private var bakeFormValues = false
    @State private var keepLinks = false
    @State private var keepBookmarks = false
    @State private var keepMetadata = false
    @State private var keepColorAnnotations = false
    @State private var beforeImage: NSImage?
    @State private var afterImage: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("拍平批注与表单").font(.title2.bold())
            Text("把所有批注、便签、高亮、签章和可填表单合并进页面内容，输出不可再编辑的文档。").font(.callout).foregroundStyle(.secondary)
            Text("拍平后：批注外观保留、原文字仍可搜索；表单/链接等交互元素被移除，不再能填写。").font(.caption).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Toggle("保留/叠加文本层（扫描件先离线 OCR，保留可搜索）", isOn: $keepTextLayer)
                Toggle("固化表单当前值到页面内容", isOn: $bakeFormValues)
                Toggle("保留链接（外观）", isOn: $keepLinks)
                Toggle("保留书签", isOn: $keepBookmarks)
                Toggle("保留文档元数据", isOn: $keepMetadata)
                Toggle("保留彩色批注", isOn: $keepColorAnnotations)
            }
            .font(.callout)
            if let b = beforeImage, let a = afterImage {
                HStack(spacing: 10) {
                    previewCard("处理前", b)
                    previewCard("处理后", a)
                }
            }
            HStack {
                Button("预览对比") { renderPreview() }.controlSize(.small).disabled(state.documentURL == nil)
                Spacer()
                Button("取消") { dismiss() }
                Button("开始拍平") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 560)
    }

    private func previewCard(_ title: String, _ img: NSImage) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 130)
                .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private func renderPreview() {
        guard let url = state.documentURL, let page = state.document?.page(at: state.currentPageIndex),
              let before = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: 600) else { return }
        beforeImage = NSImage(cgImage: before, size: NSSize(width: before.width, height: before.height))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-flat-preview-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let opts = FlattenOptions(keepTextLayer: keepTextLayer, bakeFormValues: bakeFormValues,
                                  keepLinks: keepLinks, keepBookmarks: keepBookmarks,
                                  keepMetadata: keepMetadata, keepColorAnnotations: keepColorAnnotations)
        do {
            try FlattenService.flatten(url: url, outputURL: tmp, options: opts, pageIndices: [state.currentPageIndex], password: state.currentPassword)
            if let doc = try? PDFDocumentService.open(url: tmp), let p = doc.page(at: 0),
               let after = PDFExtrasSupport.renderRGB(page: p, dpi: 72, maxPixelDimension: 600) {
                afterImage = NSImage(cgImage: after, size: NSSize(width: after.width, height: after.height))
            }
        } catch {
            state.errorMessage = error.localizedDescription
        }
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let opts = FlattenOptions(keepTextLayer: keepTextLayer, bakeFormValues: bakeFormValues,
                                  keepLinks: keepLinks, keepBookmarks: keepBookmarks,
                                  keepMetadata: keepMetadata, keepColorAnnotations: keepColorAnnotations)
        let out = state.makeWorkingSnapshotURL(prefix: "flatten")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在拍平批注与表单…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "拍平批注与表单",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try FlattenService.flatten(url: url, outputURL: out, options: opts, password: password, progress: progress)
            return "已拍平（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 颜色转换

struct ColorSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode: ColorService.Mode = .grayscale
    @State private var brightness: Double = 0
    @State private var contrast: Double = 1
    @State private var saturation: Double = 1
    @State private var dpi: Double = 150
    @State private var keepVector = true
    @State private var binarizeOn = false
    @State private var binarize: Double = 180
    @State private var backgroundOnly = false
    @State private var keepColorAnnotations = false
    @State private var beforeImage: NSImage?
    @State private var afterImage: NSImage?
    @State private var previewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("颜色与色域").font(.title2.bold())
            Picker("模式", selection: $mode) {
                ForEach(ColorService.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.radioGroup)
            if mode == .adjust {
                HStack { Text("亮度"); Slider(value: $brightness, in: -0.5...0.5).frame(width: 160); Text(String(format: "%.2f", brightness)) }
                HStack { Text("对比度"); Slider(value: $contrast, in: 0.5...2.0).frame(width: 160); Text(String(format: "%.2f", contrast)) }
                HStack { Text("饱和度"); Slider(value: $saturation, in: 0...2.0).frame(width: 160); Text(String(format: "%.2f", saturation)) }
            }
            if mode == .grayscale {
                Toggle("保持矢量（文字仍可选中/搜索，不栅格化整页）", isOn: $keepVector)
                Toggle("二值化（扫描件纯黑白）", isOn: $binarizeOn)
                if binarizeOn {
                    HStack { Text("阈值"); Slider(value: $binarize, in: 50...230, step: 5).frame(width: 160); Text("\(Int(binarize))") }
                }
            }
            if mode == .invert {
                Toggle("仅背景反色（文字保持黑色，适合打印）", isOn: $backgroundOnly)
            }
            if mode != .cmyk && mode != .adjust {
                HStack {
                    Text("输出 DPI")
                    Slider(value: $dpi, in: 72...300, step: 6).frame(width: 180)
                    Text("\(Int(dpi))").monospacedDigit()
                }
            }
            Toggle("保留彩色批注", isOn: $keepColorAnnotations)
            if let b = beforeImage, let a = afterImage {
                HStack(spacing: 10) {
                    VStack(spacing: 4) { Text("处理前").font(.caption); Image(nsImage: b).resizable().scaledToFit().frame(maxHeight: 110) }
                    VStack(spacing: 4) { Text("处理后").font(.caption); Image(nsImage: a).resizable().scaledToFit().frame(maxHeight: 110) }
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            HStack {
                Button("预览对比") { preview() }.controlSize(.small).disabled(state.documentURL == nil || previewing)
                if previewing { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                Button("开始转换") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 580)
    }

    private func options() -> ColorService.Options {
        ColorService.Options(mode: mode, brightness: CGFloat(brightness),
                             contrast: CGFloat(contrast), saturation: CGFloat(saturation),
                             dpi: CGFloat(dpi), keepVector: keepVector,
                             binarizeThreshold: (mode == .grayscale && binarizeOn) ? UInt8(max(0, min(255, binarize))) : nil,
                             backgroundOnly: backgroundOnly, keepColorAnnotations: keepColorAnnotations)
    }

    private func preview() {
        guard let url = state.documentURL, let page = state.document?.page(at: state.currentPageIndex),
              let before = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: 500) else { return }
        beforeImage = NSImage(cgImage: before, size: NSSize(width: before.width, height: before.height))
        let opts = options()
        let pageIndex = state.currentPageIndex
        let password = state.currentPassword
        previewing = true
        Task.detached(priority: .userInitiated) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-color-preview-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            var after: NSImage?
            do {
                try ColorService.convert(url: url, options: opts, outputURL: tmp, password: password)
                if let doc = try? PDFDocumentService.open(url: tmp), let p = doc.page(at: min(pageIndex, max(0, doc.pageCount - 1))),
                   let cg = PDFExtrasSupport.renderRGB(page: p, dpi: 72, maxPixelDimension: 500) {
                    after = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            } catch { }
            let result = after
            await MainActor.run {
                previewing = false
                if let result { afterImage = result }
                else { state.errorMessage = "预览生成失败" }
            }
        }
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let opts = options()
        let modeName = mode.displayName
        let out = state.makeWorkingSnapshotURL(prefix: "color")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在进行颜色转换…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "颜色转换（\(modeName)）",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            try ColorService.convert(url: url, options: opts, outputURL: out, password: password, progress: progress)
            return "\(modeName)完成（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 编辑文档属性

struct EditMetadataSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""; @State private var author = ""
    @State private var subject = ""; @State private var keywords = ""
    @State private var creator = ""; @State private var producer = ""
    @State private var createdDate = Date()
    @State private var modifiedDate = Date()
    @State private var hasCreated = false
    @State private var hasModified = false
    @State private var loaded = false
    @State private var hasBookmarks = false
    @State private var batchFiles: [URL] = []
    @State private var batchMode = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("编辑文档属性").font(.title2.bold())
            Text("修改 PDF 的元数据（标题、作者、主题、关键词、日期等）。留空则清除对应属性。").font(.caption).foregroundStyle(.secondary)
            if hasBookmarks {
                Text("提示：当前文档包含书签，保存时已自动保留书签（若有批注/表单，重建可能影响其交互外观）。")
                    .font(.caption).foregroundStyle(.orange)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Text("标题"); TextField("", text: $title).textFieldStyle(.roundedBorder) }
                GridRow { Text("作者"); TextField("", text: $author).textFieldStyle(.roundedBorder) }
                GridRow { Text("主题"); TextField("", text: $subject).textFieldStyle(.roundedBorder) }
                GridRow { Text("关键词"); TextField("逗号分隔，如 合同, 2026", text: $keywords).textFieldStyle(.roundedBorder) }
                GridRow { Text("创建器"); TextField("", text: $creator).textFieldStyle(.roundedBorder) }
                GridRow { Text("生成器"); TextField("", text: $producer).textFieldStyle(.roundedBorder) }
                GridRow {
                    Text("创建日期")
                    HStack {
                        Toggle("设置", isOn: $hasCreated)
                        DatePicker("", selection: $createdDate, displayedComponents: .date).labelsHidden().disabled(!hasCreated)
                    }
                }
                GridRow {
                    Text("修改日期")
                    HStack {
                        Toggle("设置", isOn: $hasModified)
                        DatePicker("", selection: $modifiedDate, displayedComponents: .date).labelsHidden().disabled(!hasModified)
                    }
                }
            }
            Toggle("批量应用到多个文件…", isOn: $batchMode)
            if batchMode {
                HStack {
                    Button("添加多个文件…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.pdf]
                        panel.allowsMultipleSelection = true
                        if panel.runModal() == .OK { batchFiles = panel.urls }
                    }.controlSize(.small)
                    Text(batchFiles.isEmpty ? "未选择文件" : "已选 \(batchFiles.count) 个文件").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(batchMode ? "批量保存属性" : "保存属性") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil && !batchMode || (batchMode && batchFiles.isEmpty))
            }
        }.padding(22).frame(width: 580)
        .onAppear { loadIfNeeded() }
    }

    private func loadIfNeeded() {
        guard !loaded, let url = state.documentURL else { return }
        loaded = true
        if let m = try? MetadataService.read(from: url, password: state.currentPassword) {
            title = m.title; author = m.author; subject = m.subject
            keywords = m.keywords.joined(separator: ", ")
            creator = m.creator; producer = m.producer
            if let c = m.creationDate { createdDate = c; hasCreated = true }
            if let d = m.modificationDate { modifiedDate = d; hasModified = true }
        }
        hasBookmarks = MetadataService.hasBookmarks(url: url, password: state.currentPassword)
    }

    private func run() {
        let kws = keywords.split(whereSeparator: { ",;，；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let meta = MetadataService.DocumentMetadata(title: title, author: author, subject: subject,
                                                    keywords: kws, creator: creator, producer: producer,
                                                    creationDate: hasCreated ? createdDate : nil,
                                                    modificationDate: hasModified ? modifiedDate : nil)
        let password = state.currentPassword
        if batchMode {
            let files = batchFiles
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "属性结果输出到此目录"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            dismiss()
            state.runTask("正在批量保存文档属性…") { progress in
                let outs = try MetadataService.writeBatch(meta, urls: files, outputDirectory: dir, password: password, progress: progress)
                return "已批量更新 \(outs.count) 个文件的属性到 \(dir.lastPathComponent)"
            }
            return
        }
        guard let url = state.documentURL else { return }
        let out = state.makeWorkingSnapshotURL(prefix: "metadata")
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在保存文档属性…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "编辑文档属性",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            let warnings = try MetadataService.write(meta, to: url, outputURL: out, password: password)
            progress(1)
            if let w = warnings.first { return "文档属性已更新（\(w.message)）" }
            return "文档属性已更新（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 印前处理链组合面板

struct PrepressChainSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var doFlatten = true
    @State private var keepTextLayer = false
    @State private var bakeFormValues = true
    @State private var keepLinks = false
    @State private var keepBookmarks = true
    @State private var keepMetadata = true
    @State private var doColor = true
    @State private var colorMode: ColorService.Mode = .grayscale
    @State private var keepVector = true
    @State private var binarizeOn = false
    @State private var binarize: Double = 180
    @State private var backgroundOnly = false
    @State private var doMetadata = false
    @State private var title = ""
    @State private var author = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("印前处理链（一拍平、二转色、三改属性）").font(.title2.bold())
            Text("把拍平、灰度/反色与修改属性一次执行，输出单个新文件，不修改原文件。").font(.callout).foregroundStyle(.secondary)
            GroupBox("1. 拍平批注与表单") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("启用拍平", isOn: $doFlatten)
                    if doFlatten {
                        Toggle("保留文本层（扫描件 OCR）", isOn: $keepTextLayer)
                        Toggle("固化表单值", isOn: $bakeFormValues)
                        Toggle("保留链接外观", isOn: $keepLinks)
                        Toggle("保留书签", isOn: $keepBookmarks)
                        Toggle("保留元数据", isOn: $keepMetadata)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("2. 颜色转换") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("启用颜色转换", isOn: $doColor)
                    if doColor {
                        Picker("模式", selection: $colorMode) {
                            ForEach(ColorService.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }.frame(width: 240)
                        if colorMode == .grayscale {
                            Toggle("保持矢量（文字可搜索）", isOn: $keepVector)
                            Toggle("二值化", isOn: $binarizeOn)
                        }
                        if colorMode == .invert { Toggle("仅背景反色", isOn: $backgroundOnly) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("3. 文档属性") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("启用修改属性", isOn: $doMetadata)
                    if doMetadata {
                        HStack { Text("标题"); TextField("", text: $title).textFieldStyle(.roundedBorder) }
                        HStack { Text("作者"); TextField("", text: $author).textFieldStyle(.roundedBorder) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("执行印前处理链") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || (!doFlatten && !doColor && !doMetadata))
            }
        }.padding(22).frame(width: 560)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let flat: FlattenOptions? = doFlatten ? FlattenOptions(keepTextLayer: keepTextLayer, bakeFormValues: bakeFormValues,
                                                               keepLinks: keepLinks, keepBookmarks: keepBookmarks,
                                                               keepMetadata: keepMetadata) : nil
        let color: ColorService.Options? = doColor ? ColorService.Options(mode: colorMode, keepVector: keepVector,
                                                                          binarizeThreshold: (colorMode == .grayscale && binarizeOn) ? UInt8(max(0, min(255, binarize))) : nil,
                                                                          backgroundOnly: backgroundOnly) : nil
        let meta: MetadataService.DocumentMetadata? = doMetadata ? MetadataService.DocumentMetadata(title: title, author: author) : nil
        let opts = PrepressChainOptions(flatten: flat, color: color, metadata: meta)
        let out = state.makeWorkingSnapshotURL(prefix: "prepress")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在执行印前处理链…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "印前处理链",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            try PrepressChainService.run(url: url, outputURL: out, options: opts, password: password, progress: progress)
            return "印前处理链完成（⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 文档对比

/// 线程安全的对比结果暂存盒（替代非隔离静态变量，避免并发数据竞争）。
/// 对比取消标记（线程安全，供 CompareOptions.isCancelled 与 UI 取消按钮共享）。
final class CompareCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

final class CompareResultBox: @unchecked Sendable {
    static let shared = CompareResultBox()
    private let lock = NSLock()
    private var value: PDFCompareService.CompareResult?
    func store(_ r: PDFCompareService.CompareResult) { lock.lock(); value = r; lock.unlock() }
    func take() -> PDFCompareService.CompareResult? {
        lock.lock(); defer { value = nil; lock.unlock() }
        return value
    }
}

struct CompareSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var otherURL: URL?
    @State private var otherPassword: String = ""
    @State private var threshold: Double = 0.01
    @State private var mode: CompareOptions.Mode = .both
    @State private var pairSmart = true
    @State private var denoise = true
    @State private var ignoreShift = 0
    @State private var ocrScans = false
    @State private var dpi: Double = 96
    @State private var result: PDFCompareService.CompareResult?
    @State private var viewMode = 0 // 0 并排 1 叠加 2 掩码
    @State private var selectedPage: Int = 0
    @State private var leftImage: NSImage?
    @State private var rightImage: NSImage?
    @State private var maskImage: NSImage?
    @State private var overlayImage: NSImage?
    @State private var isComparing = false
    @State private var cancelFlag = CompareCancelFlag()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("对比两个 PDF").font(.title2.bold())
            Text("以当前文档为基准，选择另一份 PDF 逐页比较差异（文字行级/字符级 + 视觉差异掩码）。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("基准：\(state.documentURL == nil ? "未打开" : state.displayFileName)").lineLimit(1)
                Spacer()
                Button("选择对比文件…") { pick() }
            }
            if let otherURL { Text("对比：\(otherURL.lastPathComponent)").font(.callout).lineLimit(1) }
            if otherURL != nil {
                SecureField("对比文件密码（若加密则填）", text: $otherPassword).textFieldStyle(.roundedBorder).frame(width: 260)
            }
            HStack {
                Picker("模式", selection: $mode) {
                    ForEach(CompareOptions.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.pickerStyle(.segmented).frame(width: 240)
                Toggle("智能配对（按内容相似度）", isOn: $pairSmart)
                Toggle("抗噪去锯齿", isOn: $denoise)
                Toggle("扫描件 OCR 对比", isOn: $ocrScans)
            }.font(.caption)
            HStack {
                Text("差异阈值")
                Slider(value: $threshold, in: 0.001...0.05).frame(width: 130)
                Text(String(format: "%.1f%%", threshold * 100)).frame(width: 48)
                Text("容忍位移")
                Stepper(value: $ignoreShift, in: 0...2) { Text("\(ignoreShift)px") }.controlSize(.small)
                Text("DPI")
                TextField("96", value: $dpi, format: .number).frame(width: 46)
            }.font(.caption)
            if let r = result {
                Divider()
                Text("共 \(r.totalPages) 页：一致 \(r.identicalPages) 页，有差异 \(r.changedPages) 页（左 \(r.leftPageCount) 页 / 右 \(r.rightPageCount) 页）\(r.usedSmartPairing ? " · 智能配对" : "")\(r.skippedByFingerprintCount > 0 ? " · 指纹跳过 \(r.skippedByFingerprintCount) 页" : "")").font(.headline)
                if r.skippedByFingerprintCount > 0 {
                    Text("页面指纹一致的页已直接判定为一致，未进行全分辨率像素渲染。").font(.caption2).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 10) {
                    List(Array(r.allPages.enumerated()), id: \.offset) { idx, d in
                        Button {
                            selectedPage = idx
                            renderCompareImages()
                        } label: {
                            HStack {
                                Text("第 \(d.pageIndex + 1) 页").frame(width: 56, alignment: .leading)
                                Text(d.status).frame(width: 110, alignment: .leading)
                                Text(d.percentText).monospacedDigit().frame(width: 52, alignment: .trailing)
                                Text(d.textSummary).foregroundStyle(.secondary).lineLimit(1)
                            }.font(.caption)
                        }.buttonStyle(.plain)
                    }.frame(minHeight: 170)
                    VStack(spacing: 6) {
                        Picker("", selection: $viewMode) {
                            Text("并排").tag(0); Text("叠加").tag(1); Text("掩码").tag(2)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
                            .onChange(of: viewMode) { _, _ in renderCompareImages() }
                        if viewMode == 2 {
                            if let m = maskImage { Image(nsImage: m).resizable().scaledToFit().frame(maxHeight: 140) }
                            else { Text("掩码（红=旧有/绿=新增/黄=变化）").font(.caption2).foregroundStyle(.secondary) }
                        } else if viewMode == 1 {
                            if let o = overlayImage { Image(nsImage: o).resizable().scaledToFit().frame(maxHeight: 140) }
                            else { Color.clear.frame(height: 100) }
                        } else {
                            HStack(spacing: 4) {
                                if let l = leftImage { Image(nsImage: l).resizable().scaledToFit().frame(maxHeight: 140) }
                                if let ri = rightImage { Image(nsImage: ri).resizable().scaledToFit().frame(maxHeight: 140) }
                            }
                        }
                        if let d = r.allPages.indices.contains(selectedPage) ? r.allPages[selectedPage] : nil {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(d.textDiffs.enumerated()), id: \.offset) { _, td in
                                        Group {
                                            switch td.kind {
                                            case .added: Text("+ \(td.newText ?? "")").foregroundStyle(.green)
                                            case .removed: Text("- \(td.oldText ?? "")").foregroundStyle(.red)
                                            case .changed: Text("~ \(td.oldText ?? "") → \(td.newText ?? "")").foregroundStyle(.orange)
                                            }
                                        }.font(.caption2).lineLimit(2)
                                    }
                                }
                            }.frame(height: 60)
                        }
                    }.frame(width: 210)
                }.frame(height: 210)
                HStack {
                    Button("导出 Markdown…") { exportReport(kind: 0, result: r) }.controlSize(.small)
                    Button("导出 JSON…") { exportReport(kind: 1, result: r) }.controlSize(.small)
                    Button("导出高亮 PDF…") { exportReport(kind: 2, result: r) }.controlSize(.small)
                    Spacer()
                    if isComparing {
                        ProgressView().controlSize(.small)
                        Button("取消对比") { cancelFlag.cancel() }.controlSize(.small)
                    }
                }
            }
            if isComparing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在对比…").font(.caption).foregroundStyle(.secondary)
                    Button("取消对比") { cancelFlag.cancel() }.controlSize(.small)
                    Spacer()
                }
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                Button("开始对比") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || otherURL == nil || isComparing)
            }
        }.padding(22).frame(width: 760, height: 620)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { otherURL = panel.url }
    }

    private func run() {
        guard let left = state.documentURL, let right = otherURL else { return }
        cancelFlag.reset()
        let flag = cancelFlag
        let opts = CompareOptions(mode: mode, dpi: CGFloat(dpi), threshold: threshold,
                                  pairByIndex: !pairSmart, denoise: denoise,
                                  ignoreShift: ignoreShift, ocrScans: ocrScans,
                                  detailedTextDiff: true,
                                  isCancelled: { flag.isCancelled })
        let password = state.currentPassword
        let rpw: String? = otherPassword.isEmpty ? nil : otherPassword
        isComparing = true
        state.runTask("正在对比文档…", onSuccess: { _ in
            if let r = CompareResultBox.shared.take() {
                self.result = r
                self.selectedPage = 0
                self.renderCompareImages()
            }
            self.isComparing = false
        }, onFailure: { _ in
            self.isComparing = false
        }) { progress in
            let r = try PDFCompareService.compare(left: left, right: right, options: opts,
                                                  password: password, rightPassword: rpw, progress: progress)
            CompareResultBox.shared.store(r)
            let skip = r.skippedByFingerprintCount > 0 ? "（指纹跳过 \(r.skippedByFingerprintCount) 页）" : ""
            return "对比完成：\(r.changedPages) 页有差异 / 共 \(r.totalPages) 页\(skip)"
        }
    }

    private func renderCompareImages() {
        guard let r = result, r.allPages.indices.contains(selectedPage),
              let left = state.documentURL, let right = otherURL else { return }
        let d = r.allPages[selectedPage]
        let lp = d.leftPageIndex, rp = d.rightPageIndex
        let password = state.currentPassword
        let rpw: String? = otherPassword.isEmpty ? nil : otherPassword
        Task.detached(priority: .userInitiated) {
            var li: NSImage?, ri: NSImage?, mi: NSImage?, oi: NSImage?
            if let lpIdx = lp, let doc = try? PDFDocumentService.open(url: left, password: password),
               lpIdx >= 0, lpIdx < doc.pageCount, let p = doc.page(at: lpIdx),
               let cg = PDFExtrasSupport.renderRGB(page: p, dpi: 72, maxPixelDimension: 500) {
                li = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            if let rpIdx = rp, let doc = try? PDFDocumentService.open(url: right, password: rpw ?? password),
               rpIdx >= 0, rpIdx < doc.pageCount, let p = doc.page(at: rpIdx),
               let cg = PDFExtrasSupport.renderRGB(page: p, dpi: 72, maxPixelDimension: 500) {
                ri = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            if let data = d.maskPNG, let img = NSImage(data: data) { mi = img }
            if let data = d.overlayPNG, let img = NSImage(data: data) { oi = img }
            let l = li, rr = ri, m = mi, o = oi
            await MainActor.run {
                leftImage = l; rightImage = rr; maskImage = m; overlayImage = o
            }
        }
    }

    private func exportReport(kind: Int, result r: PDFCompareService.CompareResult) {
        guard let left = state.documentURL, let right = otherURL else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        if kind == 0 {
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = "对比报告.md"
        } else if kind == 1 {
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "对比报告.json"
        } else {
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "对比高亮.pdf"
        }
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let password = state.currentPassword
        let rpw: String? = otherPassword.isEmpty ? nil : otherPassword
        state.runTask("正在导出对比报告…") { _ in
            switch kind {
            case 0:
                let md = DiffReportWriter.markdown(result: r, leftName: left.lastPathComponent, rightName: right.lastPathComponent)
                try md.write(to: out, atomically: true, encoding: .utf8)
            case 1:
                let data = try DiffReportWriter.jsonData(result: r, leftName: left.lastPathComponent, rightName: right.lastPathComponent)
                try data.write(to: out)
            default:
                try DiffReportWriter.highlightPDF(rightURL: right, result: r, outputURL: out, password: rpw ?? password)
            }
            return "对比报告已导出：\(out.lastPathComponent)"
        }
    }
}

// MARK: - 导入转换（HTML / Word / 文本 / Markdown / 图片 → PDF）

struct ImportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var inputURLs: [URL] = []
    @State private var landscape = false
    @State private var paperChoice = 0 // 0 A4 1 A3 2 A5 3 Letter 4 自定义
    @State private var customW = "210"; @State private var customH = "297"
    @State private var marginText = "20"
    @State private var marginUnit: LengthUnit = .mm
    @State private var fontSize: Double = 14
    @State private var scale: Double = 1.0
    @State private var showPageNumbers = true
    @State private var htmlEngine: PDFImportService.Options.HTMLEngine = .webkit
    @State private var useLibreOffice = WordExporter.findLibreOffice() != nil
    @State private var imageFit: PDFImportService.Options.ImageFit = .contain
    @State private var previewImage: NSImage?
    @State private var resultLines: [String] = []
    @State private var failedURLs: [URL] = []
    @State private var batchOutputDir: URL?
    @State private var running = false

    private var pageSize: CGSize {
        switch paperChoice {
        case 1: return CGSize(width: 841.89, height: 1190.55)
        case 2: return CGSize(width: 419.53, height: 595.28)
        case 3: return CGSize(width: 612, height: 792)
        case 4:
            return CGSize(width: LengthUnit.mm.toPoints(Double(customW) ?? 210),
                          height: LengthUnit.mm.toPoints(Double(customH) ?? 297))
        default: return CGSize(width: 595.28, height: 841.89)
        }
    }

    private var marginPoints: CGFloat {
        (LengthUnit.parsePoints(marginText, defaultUnit: marginUnit) ?? LengthUnit.mm.toPoints(20))
    }

    private var options: PDFImportService.Options {
        PDFImportService.Options(pageSize: pageSize, landscape: landscape, margin: marginPoints,
                                 fontSize: CGFloat(fontSize), showPageNumbers: showPageNumbers,
                                 scale: CGFloat(scale), htmlEngine: htmlEngine,
                                 useLibreOffice: useLibreOffice, imageFit: imageFit)
    }

    private var currentKind: PDFImportService.SourceKind? {
        inputURLs.first.map { PDFImportService.kind(for: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("导入并转为 PDF").font(.title2.bold())
            Text("支持 HTML、Word（.doc/.docx/.odt）、RTF、纯文本、Markdown、图片（PNG/JPG/HEIC/TIFF 等）；HTML 使用 WebKit 高保真渲染并强制离线（拦截全部 http(s) 外链、限制只能读取 HTML 所在目录）。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("选择文件…（可多选）") { pick() }
                Button("选择文件夹…") { pickFolder() }.controlSize(.small)
                Text(inputURLs.isEmpty ? "未选择文件" :
                        (inputURLs.count == 1 ? inputURLs[0].lastPathComponent : "已选 \(inputURLs.count) 个文件（批量按扩展名分派）"))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if let url = inputURLs.first {
                Text("识别类型：\(PDFImportService.kind(for: url).displayName)").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("纸张")
                Picker("", selection: $paperChoice) {
                    Text("A4").tag(0); Text("A3").tag(1); Text("A5").tag(2); Text("Letter").tag(3); Text("自定义").tag(4)
                }.labelsHidden().frame(width: 120)
                Picker("方向", selection: $landscape) {
                    Text("纵向").tag(false); Text("横向").tag(true)
                }.labelsHidden().frame(width: 100)
                if paperChoice == 4 {
                    TextField("210", text: $customW).frame(width: 50); Text("×")
                    TextField("297", text: $customH).frame(width: 50); Text("mm")
                }
            }
            HStack {
                Text("页边距")
                TextField("20", text: $marginText).frame(width: 60)
                Picker("", selection: $marginUnit) {
                    ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 70)
                Text("字号")
                TextField("14", value: $fontSize, format: .number).frame(width: 46)
                Text("缩放")
                TextField("1.0", value: $scale, format: .number).frame(width: 46)
                Toggle("页脚页码", isOn: $showPageNumbers)
            }.font(.callout)
            if let kind = currentKind {
                if kind == .html {
                    HStack {
                        Text("HTML 引擎")
                        Picker("", selection: $htmlEngine) {
                            ForEach(PDFImportService.Options.HTMLEngine.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }.labelsHidden().frame(width: 230)
                        Text("WebKit 全程离线：外链资源被拦截").font(.caption).foregroundStyle(.orange)
                    }
                }
                if kind == .word || kind == .presentation || kind == .spreadsheet {
                    HStack {
                        Toggle("使用 LibreOffice 高保真（需已安装可选扩展）", isOn: $useLibreOffice)
                        Text(WordExporter.findLibreOffice() == nil ? "未检测到 LibreOffice，将使用基础排版" : "已检测到 LibreOffice")
                            .font(.caption).foregroundStyle(.secondary)
                    }.font(.callout)
                }
                if kind == .image {
                    HStack {
                        Text("图片适配")
                        Picker("", selection: $imageFit) {
                            ForEach(PDFImportService.Options.ImageFit.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }.labelsHidden().frame(width: 190)
                    }.font(.callout)
                }
            }
            if let img = previewImage {
                VStack(alignment: .leading, spacing: 4) {
                    Text("首页预览").font(.caption).foregroundStyle(.secondary)
                    Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 160)
                        .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }
            if !resultLines.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(resultLines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced()).foregroundStyle(line.hasPrefix("FAIL") ? .red : .primary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 70)
                    .padding(6).background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            HStack {
                Button("生成首页预览") { renderPreview() }.controlSize(.small).disabled(inputURLs.isEmpty || running)
                if !failedURLs.isEmpty {
                    Button("重试失败项（\(failedURLs.count)）") { retryFailed() }.controlSize(.small).disabled(batchOutputDir == nil)
                }
                if running { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                Button(inputURLs.count <= 1 ? "转换并打开" : "批量转换 \(inputURLs.count) 个文件") { run() }
                    .buttonStyle(.borderedProminent).disabled(inputURLs.isEmpty || running)
            }
        }.padding(22).frame(width: 660, height: 620)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.html, .rtf, .plainText, .text, .png, .jpeg, .tiff, .image,
                               .heic, .bmp, .gif]
        if let docx = UTType(filenameExtension: "docx") { types.append(docx) }
        if let doc = UTType(filenameExtension: "doc") { types.append(doc) }
        if let odt = UTType(filenameExtension: "odt") { types.append(odt) }
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        panel.allowedContentTypes = types
        panel.message = "选择要转换为 PDF 的文档或图片"
        if panel.runModal() == .OK { inputURLs = panel.urls }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "选择包含待转换文档的文件夹"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        inputURLs = files.filter { PDFImportService.kind(for: $0) != .text || ["txt", "text"].contains($0.pathExtension.lowercased()) || PDFImportService.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .filter { PDFImportService.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func renderPreview() {
        guard let input = inputURLs.first else { return }
        let opts = options
        previewImage = nil
        let kind = PDFImportService.kind(for: input)
        if kind == .image {
            if let cg = ImageSupport.orientedCGImage(from: input) {
                previewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-import-preview-\(UUID().uuidString).pdf")
        running = true
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? FileManager.default.removeItem(at: tmp)
                DispatchQueue.main.async { running = false }
            }
            do {
                _ = try PDFImportService.importToPDF(inputURL: input, outputURL: tmp, options: opts)
                guard let doc = try? PDFDocumentService.open(url: tmp), let p = doc.page(at: 0),
                      let cg = PDFExtrasSupport.renderRGB(page: p, dpi: 72, maxPixelDimension: 700) else { return }
                let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                DispatchQueue.main.async { previewImage = ns }
            } catch {
                DispatchQueue.main.async { state.errorMessage = error.localizedDescription }
            }
        }
    }

    private func run() {
        let files = inputURLs
        let opts = options
        if files.count == 1 {
            let input = files[0]
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-import-\(UUID().uuidString)-\(input.deletingPathExtension().lastPathComponent).pdf")
            dismiss()
            state.runTask("正在转换文档为 PDF…", onSuccess: { _ in
                Task { @MainActor in state.openInNewTab(url: out) }
            }) { progress in
                let pages = try PDFImportService.importToPDF(inputURL: input, outputURL: out, options: opts, progress: progress)
                return "已转换 \(pages) 页（预览满意后按 ⌘S 另存为）"
            }
            return
        }
        // 批量：选择输出目录
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "输出到此目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        batchOutputDir = dir
        convertBatch(files, dir: dir, opts: opts)
    }

    private func retryFailed() {
        guard let dir = batchOutputDir, !failedURLs.isEmpty else { return }
        let files = failedURLs
        failedURLs = []
        convertBatch(files, dir: dir, opts: options)
    }

    private func convertBatch(_ files: [URL], dir: URL, opts: PDFImportService.Options) {
        running = true
        resultLines = []
        let pw = state.currentPassword
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            var fails: [URL] = []
            var ok = 0
            for input in files {
                let base = input.deletingPathExtension().lastPathComponent
                let out = PDFDocumentService.uniqueFileURL(directory: dir, baseName: base, ext: "pdf")
                do {
                    let pages = try PDFImportService.importToPDF(inputURL: input, outputURL: out, options: opts)
                    ok += 1
                    lines.append("OK  \(input.lastPathComponent) -> \(out.lastPathComponent)（\(pages) 页）")
                } catch {
                    fails.append(input)
                    lines.append("FAIL \(input.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            lines.append("完成：成功 \(ok) 个，失败 \(fails.count) 个")
            let finalLines = lines, finalFails = fails, finalDir = dir
            DispatchQueue.main.async {
                running = false
                resultLines = finalLines
                failedURLs = finalFails
                batchOutputDir = finalDir
                state.showToast("批量转换完成：成功 \(ok) 个，失败 \(finalFails.count) 个")
                _ = pw
            }
        }
    }
}

// MARK: - 批量工作流

struct WorkflowSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var steps: [PDFWorkflowRunner.Step] = []
    @State private var preset: CompressionPreset = .balanced
    @State private var watermarkText = "机密 CONFIDENTIAL"
    @State private var watermarkOpacity: Double = 0.25
    @State private var headerText = ""
    @State private var footerText = ""
    @State private var title = ""; @State private var author = ""; @State private var subject = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量工作流").font(.title2.bold())
            Text("把多个处理按顺序串成一条流水线，一次运行完成全部步骤。").font(.callout).foregroundStyle(.secondary)
            if steps.isEmpty {
                Text("还没有步骤，从下方添加。").font(.caption).foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                        HStack {
                            Text("\(idx + 1).").foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                            Text(step.title)
                            Spacer()
                            Button { if idx > 0 { steps.swapAt(idx, idx - 1) } } label: { Image(systemName: "arrow.up") }.buttonStyle(.borderless)
                            Button { if idx < steps.count - 1 { steps.swapAt(idx, idx + 1) } } label: { Image(systemName: "arrow.down") }.buttonStyle(.borderless)
                            Button { steps.remove(at: idx) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }.frame(minHeight: 130)
            }
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Picker("压缩档位", selection: $preset) {
                        ForEach(CompressionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.frame(width: 220)
                    Button("+ 压缩") { steps.append(.compress(preset: preset, targetBytes: nil)) }.controlSize(.small)
                    Button("+ 水印") { steps.append(.watermark(text: watermarkText, opacity: watermarkOpacity, layout: .tiled)) }.controlSize(.small)
                    Button("+ 页眉页脚") { steps.append(.headerFooter(header: headerText.isEmpty ? "|{title}|" : headerText, footer: footerText.isEmpty ? "|{page}/{pages}|" : footerText)) }.controlSize(.small)
                    Button("+ 设置属性") { steps.append(.setMetadata(title: title, author: author, subject: subject, keywords: "")) }.controlSize(.small)
                    Button("+ 灰度") { steps.append(.grayscale) }.controlSize(.small)
                    Button("+ 反色") { steps.append(.invert) }.controlSize(.small)
                    Button("+ 拍平") { steps.append(.flatten) }.controlSize(.small)
                    Button("+ OCR") { steps.append(.ocr) }.controlSize(.small)
                    Button("+ 导出图片") { steps.append(.exportImages(format: .png, dpi: 150)) }.controlSize(.small)
                    Button("+ 导出 Word") { steps.append(.exportWordEditable) }.controlSize(.small)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("运行工作流") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || steps.isEmpty)
            }
        }.padding(22).frame(width: 700, height: 460)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let currentSteps = steps
        let password = state.currentPassword
        let page = state.currentPageIndex
        let hasExternalExport = currentSteps.contains { step in
            switch step {
            case .exportImages, .exportWordEditable: return true
            default: return false
            }
        }
        if hasExternalExport {
            let anchor = state.outputAnchorURL ?? url
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.directoryURL = anchor.deletingLastPathComponent()
            panel.message = "工作流包含图片/Word 导出步骤，请选择输出文件夹"
            panel.prompt = "导出到此目录"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            let out = OutputNaming.uniqueURL(basedOn: anchor, suffix: "-工作流", directory: dir)
            dismiss()
            state.runTask("正在运行工作流…", onSuccess: { _ in
                NSWorkspace.shared.open(dir)
                Task { @MainActor in
                    state.openEditedResult(
                        url: out,
                        password: password,
                        actionName: "批量工作流（\(currentSteps.count) 步）",
                        keepingPage: page,
                        keepSaveTarget: false,
                        markUnsaved: false
                    )
                }
            }) { progress in
                let r = try PDFWorkflowRunner.run(inputURL: url, outputURL: out, steps: currentSteps, password: password, progress: progress)
                return "工作流完成（\(currentSteps.count) 步）：已输出到 \(dir.lastPathComponent)（\(r.finalURL.lastPathComponent)）"
            }
            return
        }

        let out = state.makeWorkingSnapshotURL(prefix: "workflow")
        dismiss()
        state.runTask("正在运行工作流…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(
                    url: out,
                    password: password,
                    actionName: "批量工作流（\(currentSteps.count) 步）",
                    keepingPage: page,
                    keepSaveTarget: true,
                    markUnsaved: true
                )
            }
        }) { progress in
            _ = try PDFWorkflowRunner.run(inputURL: url, outputURL: out, steps: currentSteps, password: password, progress: progress)
            return "工作流完成（\(currentSteps.count) 步，⌘Z 撤销，⌘S 保存）"
        }
    }
}

// MARK: - 打印面板

struct PrintSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0   // 0 直接打印 1 N 合 1 拼版后打印
    @State private var columns = 2
    @State private var rows = 1
    @State private var landscape = false

    // GerbeePDF 打印选项
    @State private var rangeKind = 0 // 0 全部 1 当前页 2 选中页 3 自定义
    @State private var customRange = ""
    @State private var scaling: PrintConfig.Scaling = .fitPage
    @State private var customScalePercent: Double = 100
    @State private var paper: PrintPaper = .original
    @State private var paperOrientation: PrintConfig.Orientation = .auto
    @State private var customPaperW: Double = 595
    @State private var customPaperH: Double = 842
    @State private var marginTop: Double = 0
    @State private var marginBottom: Double = 0
    @State private var marginLeft: Double = 0
    @State private var marginRight: Double = 0
    @State private var copies = 1
    @State private var autoRotate = true
    @State private var outputTarget = 0 // 0 打印机 1 另存为 PDF
    @State private var localPassword = ""

    private var selectedPageCount: Int { state.selectedPages.count }

    private var config: PrintConfig {
        let range: PrintConfig.PageRange
        switch rangeKind {
        case 1: range = .current(state.currentPageIndex)
        case 2: range = .pages(state.selectedPages.sorted().isEmpty ? [state.currentPageIndex] : state.selectedPages.sorted())
        case 3: range = .custom(customRange)
        default: range = .all
        }
        return PrintConfig(pageRange: range, scaling: scaling, customScalePercent: CGFloat(customScalePercent),
                           paper: paper, customPaperSize: paper == .custom ? CGSize(width: customPaperW, height: customPaperH) : nil,
                           orientation: paperOrientation,
                           margins: PrintMargins(top: CGFloat(marginTop), bottom: CGFloat(marginBottom),
                                                 left: CGFloat(marginLeft), right: CGFloat(marginRight)),
                           copies: max(1, copies), autoRotate: autoRotate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("打印").font(.title2.bold())
            Text("使用系统打印对话框（⌘P 可直接打印当前文档；这里可预设页范围 / 缩放 / 纸张 / 边距 / 份数，或另存为 PDF）。")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("加密 PDF 的打开密码（若当前文档已解锁可留空）", text: $localPassword)
                .textFieldStyle(.roundedBorder).frame(width: 320)
            Picker("打印方式", selection: $mode) {
                Text("直接打印当前文档").tag(0)
                Text("N 合 1 拼版后打印（省纸）").tag(1)
            }.pickerStyle(.segmented)

            if mode == 0 {
                Divider()
                HStack {
                    Text("页范围")
                    Picker("", selection: $rangeKind) {
                        Text("全部").tag(0)
                        Text("当前页（第 \(state.currentPageIndex + 1) 页）").tag(1)
                        Text("选中页（\(selectedPageCount) 页）").tag(2)
                        Text("自定义").tag(3)
                    }.labelsHidden()
                    if rangeKind == 3 {
                        TextField("如 1-3,5", text: $customRange).textFieldStyle(.roundedBorder).frame(width: 110)
                    }
                }
                HStack {
                    Text("缩放")
                    Picker("", selection: $scaling) {
                        ForEach(PrintConfig.Scaling.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 210)
                    if scaling == .custom {
                        TextField("100", value: $customScalePercent, format: .number).frame(width: 56)
                        Text("%")
                    }
                }
                HStack {
                    Text("纸张")
                    Picker("", selection: $paper) {
                        ForEach(PrintPaper.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 210)
                    if paper == .custom {
                        TextField("595", value: $customPaperW, format: .number).frame(width: 56)
                        Text("×")
                        TextField("842", value: $customPaperH, format: .number).frame(width: 56)
                        Text("pt")
                    }
                }
                HStack {
                    Text("方向")
                    Picker("", selection: $paperOrientation) {
                        ForEach(PrintConfig.Orientation.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 160)
                    Text("份数")
                    TextField("1", value: $copies, format: .number).frame(width: 44)
                    Toggle("自动旋转", isOn: $autoRotate)
                }
                HStack {
                    Text("边距（pt）")
                    Text("上"); TextField("0", value: $marginTop, format: .number).frame(width: 46)
                    Text("下"); TextField("0", value: $marginBottom, format: .number).frame(width: 46)
                    Text("左"); TextField("0", value: $marginLeft, format: .number).frame(width: 46)
                    Text("右"); TextField("0", value: $marginRight, format: .number).frame(width: 46)
                }
                HStack {
                    Text("输出")
                    Picker("", selection: $outputTarget) {
                        Text("打印机").tag(0)
                        Text("另存为 PDF").tag(1)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 180)
                }
            } else {
                HStack {
                    Text("每行"); TextField("2", value: $columns, format: .number).frame(width: 50)
                    Text("页 × 每列"); TextField("1", value: $rows, format: .number).frame(width: 50)
                    Text("页").foregroundStyle(.secondary)
                }
                Picker("纸张方向", selection: $landscape) {
                    Text("纵向").tag(false); Text("横向").tag(true)
                }.pickerStyle(.segmented).frame(width: 240)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(outputTarget == 1 && mode == 0 ? "另存为 PDF…" : "打印…") { run() }
                    .buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 590)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let m = mode, c = max(1, columns), r = max(1, rows), land = landscape
        let cfg = config
        let password: String? = localPassword.isEmpty ? state.currentPassword : localPassword
        if m == 1 {
            dismiss()
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-print-\(UUID().uuidString).pdf")
            state.runTask("正在生成打印版…", onSuccess: { _ in
                Task { @MainActor in
                    PrintService.print(url: tmp, config: cfg, applyLayout: false)
                    PrintService.scheduleTemporaryCleanup(tmp)
                }
            }) { progress in
                try PageLayoutService.nUp(url: url, options: .init(columns: c, rows: r, landscape: land,
                                                                   drawBorder: true), outputURL: tmp, password: password, progress: progress)
                return "已生成打印版"
            }
            return
        }
        if outputTarget == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-打印.pdf"
            panel.directoryURL = url.deletingLastPathComponent()
            guard panel.runModal() == .OK, let saveURL = panel.url else { return }
            dismiss()
            state.runTask("正在生成 PDF…") { progress in
                let r = try PrintPreparation.preparePDF(url: url, config: cfg, outputURL: saveURL, password: password, progress: progress)
                return "已另存为 PDF（\(r.pageCount) 页）：\(saveURL.lastPathComponent)"
            }
            return
        }
        dismiss()
        if cfg.isDefaultForDirectPrint {
            Task { @MainActor in
                PrintService.Console.shared.printCurrentDocument(nil, state: state)
            }
        } else {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-print-\(UUID().uuidString).pdf")
            state.runTask("正在准备打印…", onSuccess: { _ in
                Task { @MainActor in
                    PrintService.print(url: tmp, config: cfg, applyLayout: false)
                    PrintService.scheduleTemporaryCleanup(tmp)
                }
            }) { progress in
                let res = try PrintPreparation.preparePDF(url: url, config: cfg, outputURL: tmp, password: password, progress: progress)
                return "已准备 \(res.pageCount) 页打印版"
            }
        }
    }
}
