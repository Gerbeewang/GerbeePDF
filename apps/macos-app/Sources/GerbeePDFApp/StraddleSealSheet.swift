// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit
import UniformTypeIdentifiers

/// #8 骑缝章面板：选择章图、装订边、章总宽/高（mm）、偏移、参与页（全部/奇数/偶数/自定义）+ 预览。
struct StraddleSealSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var sealURL: URL?
    @State private var edge: StraddleEdge = .left
    @State private var widthMM: Double = 40
    @State private var heightMM: Double = 40
    @State private var offsetMM: Double = 5
    @State private var pageChoice = 0   // 0 全部 1 奇数 2 偶数 3 自定义
    @State private var customPages = ""
    @State private var preserveAnnotations = true
    @State private var previewImage: NSImage?

    private var totalPages: Int { state.summary?.pageCount ?? 0 }

    private var selectedPages: [Int]? {
        switch pageChoice {
        case 1: return stride(from: 0, to: totalPages, by: 2).map { $0 }
        case 2: return stride(from: 1, to: totalPages, by: 2).map { $0 }
        case 3: return (try? PDFDocumentService.parsePageRanges(customPages).flatMap { $0 })
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("骑缝章（跨页印章）").font(.title2.bold())
            Text("把一张章图沿装订边切成 N 段（N = 参与页数），每页贴一段；打印装订后拼成完整印章，防抽换页。直接重绘页面（不使用私有 AP key），透明背景保留，页面内容保持矢量。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("选择章图（建议透明 PNG）…") { pickSeal() }.controlSize(.small)
                Text(sealURL?.lastPathComponent ?? "未选择").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("装订边", selection: $edge) {
                    ForEach(StraddleEdge.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 200)
            }
            HStack {
                Text("章总宽"); TextField("40", value: $widthMM, format: .number).frame(width: 56); Text("mm")
                Text("高"); TextField("40", value: $heightMM, format: .number).frame(width: 56); Text("mm")
                Text("距装订边"); TextField("5", value: $offsetMM, format: .number).frame(width: 56); Text("mm")
            }.font(.callout)
            HStack {
                Picker("参与页", selection: $pageChoice) {
                    Text("全部").tag(0); Text("奇数页").tag(1); Text("偶数页").tag(2); Text("自定义").tag(3)
                }.frame(width: 220)
                if pageChoice == 3 { TextField("1-10", text: $customPages).textFieldStyle(.roundedBorder).frame(width: 90) }
                Toggle("保留批注外观", isOn: $preserveAnnotations)
                Text("共 \(totalPages) 页，参与 \(selectedPages?.count ?? totalPages) 页").font(.caption).foregroundStyle(.secondary)
            }.font(.callout)
            // 预览：显示整章图与按页分段示意
            if let img = previewImage {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 4) {
                        Text("章图").font(.caption).foregroundStyle(.secondary)
                        Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 130, maxHeight: 110)
                            .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("分段示意（共 \(selectedPages?.count ?? totalPages) 段，按页序拼接）").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 2) {
                            let n = min(12, max(1, selectedPages?.count ?? totalPages))
                            ForEach(0..<n, id: \.self) { i in
                                Rectangle().fill(Color.accentColor.opacity(0.25 + 0.05 * Double(i % 4)))
                                    .frame(width: 22, height: 48)
                                    .overlay(Text("\(i + 1)").font(.caption2))
                            }
                            if (selectedPages?.count ?? totalPages) > 12 { Text("…").font(.caption) }
                        }
                    }
                }
            }
            Text("提示：左侧装订时章沿左边缘从上到下放置，第一页取最外侧一段；页面边距不足时请减小章宽或调整偏移。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("盖骑缝章") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || sealURL == nil || totalPages == 0)
            }
        }.padding(22).frame(width: 620, height: 480)
    }

    private func pickSeal() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let u = panel.url {
            sealURL = u
            if let ns = NSImage(contentsOf: u) { previewImage = ns }
        }
    }

    private func run() {
        guard let url = state.documentURL, let seal = sealURL else { return }
        let options = StraddleSealService.Options(imageURL: seal, edge: edge,
                                                  totalWidth: LengthUnit.mm.toPoints(widthMM),
                                                  height: LengthUnit.mm.toPoints(heightMM),
                                                  offsetFromEdge: LengthUnit.mm.toPoints(offsetMM),
                                                  pageIndices: selectedPages,
                                                  preserveAnnotations: preserveAnnotations)
        let out = state.makeWorkingSnapshotURL(prefix: "straddleseal")
        let password = state.currentPassword
        let page = state.currentPageIndex
        dismiss()
        state.runTask("正在盖骑缝章…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: password, actionName: "骑缝章",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
            }
        }) { progress in
            let r = try StraddleSealService.apply(url: url, outputURL: out, options: options, password: password, progress: progress)
            var msg = "骑缝章完成：\(r.sealedPages.count) 页参与（⌘Z 撤销，⌘S 保存）"
            if let w = r.warnings.first { msg += "；\(w)" }
            return msg
        }
    }
}
