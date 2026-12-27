// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import AppKit

/// #5 文字转曲面板：范围、缺失字体策略、像素差校验、结果字体清单。
struct OutlineSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var scope = 0 // 0 全部 1 选中页 2 当前页
    @State private var missingPolicy: OutlineService.MissingFontPolicy = .approx
    @State private var verify = true
    @State private var keepText = false
    @State private var confirmed = false
    @State private var result: OutlineService.Result?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("文字转曲（Create Outlines）").font(.title2.bold())
            Text("把 PDF 中的文字转为矢量轮廓：印前送印不再担心缺字体跑版。转曲后文字不可再选中/搜索（预期结果）；矢量线条、图片、页面尺寸与旋转保持不变。")
                .font(.callout).foregroundStyle(.secondary)
            Text("注意：转曲后不可搜索，请确认后再执行。").font(.caption).foregroundStyle(.orange)
            HStack {
                Toggle("我已了解转曲后文字不可搜索", isOn: $confirmed)
                Picker("范围", selection: $scope) {
                    Text("全部页面").tag(0); Text("选中页").tag(1); Text("当前页").tag(2)
                }.frame(width: 220)
            }.font(.callout)
            HStack {
                Text("缺失字体策略")
                Picker("", selection: $missingPolicy) {
                    ForEach(OutlineService.MissingFontPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().frame(width: 200)
                Toggle("转曲前后像素差校验", isOn: $verify)
                Toggle("保留隐藏文本层（可搜索）", isOn: $keepText)
            }.font(.callout)
            if let r = result {
                Divider()
                Text("结果：\(r.pageCount) 页，字体 \(r.fonts.count) 种，缺失 \(r.missingFonts.count) 种，最大像素差 \(String(format: "%.2f%%", r.maxPixelDiff * 100))").font(.caption)
                if !r.fonts.isEmpty {
                    List(r.fonts, id: \.fontName) { f in
                        HStack {
                            Image(systemName: f.matched ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(f.matched ? .green : .orange)
                            Text(f.fontName).font(.caption)
                            Spacer()
                            Text("\(f.characterCount) 字符 · 第 \(f.pages.map { String($0 + 1) }.joined(separator: ",")) 页").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.frame(height: 110)
                }
                ForEach(Array(r.warnings.enumerated()), id: \.offset) { _, w in
                    Text(w).font(.caption2).foregroundStyle(.orange)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始转曲") { run() }.buttonStyle(.borderedProminent)
                    .disabled(state.documentURL == nil || !confirmed || working || scope == 1 && state.selectedPages.isEmpty)
            }
        }.padding(22).frame(width: 620, height: 480)
    }

    private func run() {
        guard let url = state.documentURL else { return }
        var pages: [Int]?
        switch scope {
        case 1: pages = state.selectedPages.sorted()
        case 2: pages = [state.currentPageIndex]
        default: pages = nil
        }
        let opts = OutlineService.Options(pageIndices: pages, missingFontPolicy: missingPolicy,
                                          verifyPixels: verify, keepInvisibleTextLayer: keepText)
        let out = state.makeWorkingSnapshotURL(prefix: "outline")
        let pw = state.currentPassword
        let page = state.currentPageIndex
        working = true
        state.runTask("正在文字转曲…", onSuccess: { _ in
            working = false
            Task { @MainActor in
                state.openEditedResult(url: out, password: pw, actionName: "文字转曲",
                                       keepingPage: page, keepSaveTarget: true, markUnsaved: true)
                dismiss()
            }
        }) { progress in
            let r = try OutlineService.outline(url: url, outputURL: out, options: opts, password: pw, progress: progress)
            return "转曲完成：\(r.pageCount) 页，缺失字体 \(r.missingFonts.count) 种，最大像素差 \(String(format: "%.2f%%", r.maxPixelDiff * 100))（⌘Z 撤销，⌘S 保存）"
        }
    }
}
