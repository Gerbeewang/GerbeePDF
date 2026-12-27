// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import AppKit

/// #7 出血位与裁切线面板：出血宽度 mm、模式、填充方式、标记勾选（裁切线/折线/套准/色标/页面信息）+ 几何预览。
struct BleedSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var bleedMM: Double = 3
    @State private var mode: BleedService.Mode = .extend
    @State private var fill: BleedService.FillMode = .edgeExtend
    @State private var cropMarks = true
    @State private var foldLines = false
    @State private var registration = false
    @State private var colorBar = false
    @State private var infoText = false
    @State private var foldAtText = "105"
    @State private var markAreaMM: Double = 5

    private var trimSize: CGSize {
        guard let doc = state.document, let page = doc.page(at: state.currentPageIndex) else {
            return CGSize(width: 595, height: 842)
        }
        return page.gerbeeDisplaySize
    }

    private var options: BleedService.Options {
        let foldAt = foldAtText.split(whereSeparator: { ",，".contains($0) }).compactMap { Double($0).map { CGFloat($0) } }
        let marks = BleedService.MarkOptions(cropMarks: cropMarks, foldLines: foldLines || foldAtText.isEmpty == false && foldLines,
                                             registration: registration, colorBar: colorBar,
                                             infoText: infoText, foldAtMM: foldAt)
        return BleedService.Options(bleed: LengthUnit.mm.toPoints(bleedMM), mode: mode, fillMode: fill,
                                    marks: marks, markArea: LengthUnit.mm.toPoints(markAreaMM))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("出血位与裁切线").font(.title2.bold())
            Text("把页面内容向外扩出血（默认 3mm），在出血区外侧绘制裁切线 / 折线 / 套准 / 色标 / 页面信息，并写入 TrimBox / BleedBox。矢量保持，不修改原文件。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("出血宽度")
                TextField("3", value: $bleedMM, format: .number).frame(width: 56)
                Text("mm")
                Text("模式")
                Picker("", selection: $mode) {
                    ForEach(BleedService.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 240)
            }.font(.callout)
            if mode == .extend {
                HStack {
                    Text("出血填充")
                    Picker("", selection: $fill) {
                        ForEach(BleedService.FillMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().frame(width: 240)
                    Text("标记区留白")
                    TextField("5", value: $markAreaMM, format: .number).frame(width: 56)
                    Text("mm")
                }.font(.callout)
            } else {
                HStack {
                    Text("标记区留白")
                    TextField("5", value: $markAreaMM, format: .number).frame(width: 56)
                    Text("mm")
                }.font(.callout)
            }
            GroupBox("印前标记（成品区外侧）") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle("裁切线", isOn: $cropMarks)
                        Toggle("折线", isOn: $foldLines)
                        Toggle("套准十字", isOn: $registration)
                    }
                    HStack {
                        Toggle("色标条", isOn: $colorBar)
                        Toggle("页面信息", isOn: $infoText)
                    }
                    if foldLines {
                        HStack {
                            Text("折线位置（距成品左边 mm）")
                            TextField("105", text: $foldAtText).frame(width: 90)
                        }.font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout)
            // 几何预览：成品框 / 出血框 / 裁切线示意
            BleedPreview(trimSize: trimSize, options: options)
                .frame(height: 170)
            let geo = BleedService.layout(trimSize: trimSize, options: options)
            Text(String(format: "输出尺寸：%.1f × %.1f mm（成品 %.1f × %.1f mm，出血 %.1f mm，标记区 %.1f mm）",
                        LengthUnit.mm.fromPoints(geo.media.width),
                        LengthUnit.mm.fromPoints(geo.media.height),
                        LengthUnit.mm.fromPoints(trimSize.width), LengthUnit.mm.fromPoints(trimSize.height),
                        LengthUnit.mm.fromPoints(options.bleed),
                        LengthUnit.mm.fromPoints(max(0, geo.trimBox.minX - options.bleed))))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("生成出血/裁切线 PDF") { run() }.buttonStyle(.borderedProminent).disabled(state.documentURL == nil)
            }
        }.padding(22).frame(width: 600, height: 580)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        let opts = options
        let out = state.makeWorkingSnapshotURL(prefix: "bleed")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在添加出血位与裁切线…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "出血位与裁切线",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            let r = try BleedService.apply(url: url, outputURL: out, options: opts, password: password, progress: progress)
            return "出血与裁切线完成：\(r.pageCount) 页，成品 \(Int(r.trimBox.width))×\(Int(r.trimBox.height)) pt（⌘Z 撤销，⌘S 保存）"
        }
    }
}

/// 出血几何预览（示意成品区、出血区、裁切线）。
struct BleedPreview: View {
    let trimSize: CGSize
    let options: BleedService.Options

    var body: some View {
        Canvas { context, size in
            let geo = BleedService.layout(trimSize: trimSize, options: options)
            let media = geo.media
            let scale = min((size.width - 24) / max(1, media.width), (size.height - 24) / max(1, media.height))
            let ox = (size.width - media.width * scale) / 2
            let oy = (size.height - media.height * scale) / 2
            func toView(_ r: CGRect) -> CGRect {
                CGRect(x: ox + r.minX * scale, y: oy + (media.height - r.maxY) * scale,
                       width: r.width * scale, height: r.height * scale)
            }
            let mediaRect = toView(media)
            let trimRect = toView(geo.trimBox)
            let bleedRect = toView(geo.bleedBox)
            context.fill(Path(mediaRect), with: .color(.white))
            context.fill(Path(bleedRect), with: .color(Color.red.opacity(0.12)))
            context.fill(Path(trimRect), with: .color(Color.blue.opacity(0.18)))
            context.stroke(Path(mediaRect), with: .color(.gray), lineWidth: 1)
            context.stroke(Path(trimRect), with: .color(.blue), lineWidth: 1)
            _ = mediaRect
            // 裁切线示意：按实际几何绘制（位于出血区外侧、成品区外，朝 MediaBox 外角延伸）
            if options.marks.cropMarks {
                let markArea = max(0, geo.trimBox.minX - options.bleed)
                let metrics = BleedService.cropMarkMetrics(markArea: markArea)
                let start = (options.bleed + metrics.offset) * scale
                let end = (options.bleed + metrics.offset + metrics.length) * scale
                let t = trimRect
                var p = Path()
                // 四个角：水平裁切线（向左/右延伸）与垂直裁切线（向下/上延伸）
                for left in [true, false] {
                    for bottom in [true, false] {
                        let x = left ? t.minX : t.maxX
                        let y = bottom ? t.minY : t.maxY
                        let dirX: CGFloat = left ? -1 : 1
                        let dirY: CGFloat = bottom ? -1 : 1
                        p.move(to: CGPoint(x: x + dirX * start, y: y))
                        p.addLine(to: CGPoint(x: x + dirX * end, y: y))
                        p.move(to: CGPoint(x: x, y: y + dirY * start))
                        p.addLine(to: CGPoint(x: x, y: y + dirY * end))
                    }
                }
                context.stroke(p, with: .color(.black), lineWidth: 0.8)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
