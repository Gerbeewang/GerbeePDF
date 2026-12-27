// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import PDFExtrasKit
import AppKit
import UniformTypeIdentifiers

/// #15 批量盖章面板：多文件 + 多枚章 + 九宫格/绝对坐标/关键词定位 + 页选择 + 输出策略 + 结果列表。
struct BatchStampSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var seals: [URL] = []
    @State private var placementMode = 0 // 0 九宫格 1 绝对坐标 2 关键词
    @State private var grid: BatchStampService.NineGrid = .bottomTrailing
    @State private var marginMM: Double = 15
    @State private var absX: Double = 100; @State private var absY: Double = 100
    @State private var absW: Double = 120; @State private var absH: Double = 80
    @State private var keyword = "签章"
    @State private var keywordSide = 0 // 0 right 1 below 2 left 3 over
    @State private var keywordGapMM: Double = 5
    @State private var pageChoice = "last"
    @State private var sizeMM: Double = 40
    @State private var overwrite = false
    @State private var allowOCR = false
    @State private var results: [BatchStampService.FileResult] = []
    @State private var running = false
    @State private var previewImage: NSImage?
    @State private var stampRectsPreview: [CGRect] = []
    @State private var showOverwriteConfirm = false
    @State private var previewPageIndex = 0
    @State private var previewPageSize = CGSize(width: 595, height: 842)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("批量盖章").font(.title2.bold())
            Text("把同一个章（可多枚）盖到一批文档的同一位置：支持九宫格距边、绝对坐标或关键词（如「签章处」右侧）；只改输出副本，原文件不变。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("添加 PDF…") { pickFiles() }
                Text(files.count == 1 ? files[0].lastPathComponent : (files.isEmpty ? "未选择文件" : "已选 \(files.count) 个文件"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("添加章图…") { pickSeals() }
                Text(seals.isEmpty ? "未选择章图" : "已选 \(seals.count) 枚章").font(.caption).foregroundStyle(.secondary)
                if !seals.isEmpty { Button("清空章") { seals = [] }.controlSize(.small) }
            }
            Picker("定位方式", selection: $placementMode) {
                Text("九宫格").tag(0); Text("绝对坐标").tag(1); Text("关键词定位").tag(2)
            }.pickerStyle(.segmented).frame(width: 320).font(.callout)
            if placementMode == 0 {
                HStack {
                    Text("位置")
                    Picker("", selection: $grid) {
                        ForEach(BatchStampService.NineGrid.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 110)
                    Text("距页边"); TextField("15", value: $marginMM, format: .number).frame(width: 56); Text("mm")
                }.font(.callout)
            } else if placementMode == 1 {
                HStack {
                    Text("X"); TextField("100", value: $absX, format: .number).frame(width: 56)
                    Text("Y"); TextField("100", value: $absY, format: .number).frame(width: 56)
                    Text("宽"); TextField("120", value: $absW, format: .number).frame(width: 56)
                    Text("高"); TextField("80", value: $absH, format: .number).frame(width: 56)
                    Text("pt")
                }.font(.callout)
            } else {
                HStack {
                    Text("关键词"); TextField("签章", text: $keyword).frame(width: 110)
                    Picker("", selection: $keywordSide) {
                        Text("右侧").tag(0); Text("下方").tag(1); Text("左侧").tag(2); Text("覆盖").tag(3)
                    }.labelsHidden().frame(width: 90)
                    Text("间距"); TextField("5", value: $keywordGapMM, format: .number).frame(width: 46); Text("mm")
                    Toggle("扫描件 OCR", isOn: $allowOCR)
                }.font(.callout)
            }
            HStack {
                Text("页选择"); TextField("last", text: $pageChoice).frame(width: 100)
                Text("（first/last/all/odd/even/1-3,5）").font(.caption2).foregroundStyle(.secondary)
                Text("章宽"); TextField("40", value: $sizeMM, format: .number).frame(width: 56); Text("mm")
                Toggle("覆盖已有文件", isOn: $overwrite)
            }.font(.callout)
            HStack {
                Button("预览第一份文件") { preview() }.controlSize(.small).disabled(files.isEmpty || seals.isEmpty)
                if running { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                Button("开始批量盖章") { confirmIfNeededThenRun() }.buttonStyle(.borderedProminent)
                    .disabled(files.isEmpty || seals.isEmpty || running)
            }
            if let img = previewImage {
                HStack(alignment: .top, spacing: 10) {
                    GeometryReader { geo in
                        let scale = min(geo.size.width / max(1, previewPageSize.width), geo.size.height / max(1, previewPageSize.height))
                        let drawW = previewPageSize.width * scale
                        let drawH = previewPageSize.height * scale
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: img).resizable().scaledToFit().frame(width: drawW, height: drawH)
                                .background(Color.white)
                            ForEach(Array(stampRectsPreview.enumerated()), id: \.offset) { _, r in
                                // PDF 坐标为左下原点；SwiftUI 左上原点，垂直翻转
                                let x = (r.minX) * scale
                                let y = (previewPageSize.height - r.maxY) * scale
                                Rectangle()
                                    .stroke(Color.red, lineWidth: 2)
                                    .frame(width: max(2, r.width * scale), height: max(2, r.height * scale))
                                    .offset(x: x, y: y)
                            }
                        }
                    }.frame(width: 260, height: 180)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("预览：第 \(previewPageIndex + 1) 页 · 章位置（红框示意）").font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(stampRectsPreview.enumerated()), id: \.offset) { i, r in
                            Text("第 \(i + 1) 枚章：x=\(Int(r.minX)) y=\(Int(r.minY)) w=\(Int(r.width)) h=\(Int(r.height)) pt").font(.caption2)
                        }
                    }
                    Spacer()
                }
            }
            if !results.isEmpty {
                List(results, id: \.inputPath) { r in
                    HStack {
                        Image(systemName: r.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r.success ? .green : .red)
                        Text(URL(fileURLWithPath: r.inputPath).lastPathComponent).font(.caption)
                        if r.success {
                            Text("→ \(URL(fileURLWithPath: r.outputPath).lastPathComponent)（\(r.stampedPageCount) 页）").font(.caption2).foregroundStyle(.secondary)
                        } else {
                            Text(r.error ?? "失败").font(.caption2).foregroundStyle(.red)
                        }
                    }
                }.frame(minHeight: 90, maxHeight: 150)
            }
        }.padding(22).frame(width: 680, height: 560)
        .alert("确认覆盖已有文件？", isPresented: $showOverwriteConfirm) {
            Button("取消", role: .cancel) {}
            Button("覆盖并开始", role: .destructive) { run() }
        } message: {
            Text("已勾选「覆盖已有文件」：输出目录中同名的盖章结果将被直接替换，无法恢复。请确认后再继续。")
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { files = panel.urls }
    }

    private func pickSeals() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { seals.append(contentsOf: panel.urls) }
    }

    private func buildPlacements() -> [BatchStampService.SealPlacement] {
        let selector = (try? BatchStampService.PageSelector.parse(pageChoice, total: 1)) ?? .last
        let size = CGSize(width: LengthUnit.mm.toPoints(sizeMM), height: 0)
        return seals.map { sealURL in
            let anchor: BatchStampService.Anchor
            switch placementMode {
            case 1:
                anchor = .absolute(x: absX, y: absY, width: absW, height: absH)
            case 2:
                let side: BatchStampService.Anchor.TextSide = keywordSide == 1 ? .below : (keywordSide == 2 ? .left : (keywordSide == 3 ? .over : .right))
                anchor = .relativeToText(keyword: keyword, side: side, gap: LengthUnit.mm.toPoints(keywordGapMM), width: size.width, height: 0)
            default:
                anchor = .nineGrid(grid: grid, margin: CGSize(width: LengthUnit.mm.toPoints(marginMM), height: LengthUnit.mm.toPoints(marginMM)))
            }
            return BatchStampService.SealPlacement(imageURL: sealURL, anchor: anchor, pages: selector, size: size, lockAspect: true)
        }
    }

    private func preview() {
        guard let first = files.first else { return }
        let placements = buildPlacements()
        let pw = state.currentPassword
        let choice = pageChoice
        previewImage = nil
        stampRectsPreview = []
        DispatchQueue.global(qos: .userInitiated).async {
            guard let doc = try? PDFDocumentService.open(url: first, password: pw), doc.pageCount > 0 else { return }
            let selector = (try? BatchStampService.PageSelector.parse(choice, total: doc.pageCount)) ?? .last
            let pages = (try? selector.resolve(total: doc.pageCount)) ?? [0]
            let pageIndex = pages.first ?? 0
            guard pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) else { return }
            let pageSize = page.gerbeeDisplaySize
            var rects: [CGRect] = []
            for p in placements {
                guard let seal = try? SealRenderer.loadSeal(url: p.imageURL) else { continue }
                if let r = BatchStampService.resolveRect(placement: p, seal: seal, page: page, pageIndex: pageIndex) {
                    rects.append(r)
                }
            }
            guard let cg = PDFExtrasSupport.renderRGB(page: page, dpi: 96, maxPixelDimension: 800) else { return }
            let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            DispatchQueue.main.async {
                previewImage = ns
                stampRectsPreview = rects
                previewPageIndex = pageIndex
                previewPageSize = pageSize
            }
        }
    }

    private func confirmIfNeededThenRun() {
        if overwrite { showOverwriteConfirm = true } else { run() }
    }

    private func run() {
        let placements = buildPlacements()
        guard !placements.isEmpty, !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "盖章结果输出到此目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let pw = state.currentPassword
        let opts = BatchStampService.Options(placements: placements, outputDirectory: dir,
                                             suffix: "-盖章", overwrite: overwrite,
                                             allowOCRForKey: allowOCR, password: pw)
        let inputs = files
        running = true
        DispatchQueue.global(qos: .userInitiated).async {
            let results = BatchStampService.stampBatch(urls: inputs, options: opts)
            DispatchQueue.main.async {
                running = false
                self.results = results
                let ok = results.filter { $0.success }.count
                state.showToast("批量盖章完成：成功 \(ok) 个，失败 \(results.count - ok) 个")
            }
        }
    }
}
