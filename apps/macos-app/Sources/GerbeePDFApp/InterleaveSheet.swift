// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import AppKit
import UniformTypeIdentifiers

/// #4 奇偶页交错合并面板：两个文件槽（奇数页/偶数页）或单文件先拆奇偶再交错，
/// + 背面翻转 180° + 页数不等策略 + 页序预览 + 输出；密码框变化即时刷新计划。
struct InterleaveSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var oddURL: URL?
    @State private var evenURL: URL?
    @State private var oddPWD = ""
    @State private var evenPWD = ""
    @State private var flipBack = false
    @State private var uneven: InterleaveService.UnevenPolicy = .pad
    @State private var oddCount = 0
    @State private var evenCount = 0
    @State private var previewSlots: [InterleaveService.Slot] = []
    @State private var planError = ""
    @State private var singleMode = false
    @State private var singleURL: URL?
    @State private var singlePWD = ""
    @State private var singleCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("奇偶页交错合并（单面打印）").font(.title2.bold())
            Text("将「奇数页文档（正面）」与「偶数页文档（背面）」按 奇1, 偶1, 奇2, 偶2… 交错合并，逐张翻面打印；也可只选一个文档先拆奇偶页再交错。可选背面旋转 180° 适配翻面方向。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("模式", selection: $singleMode) {
                Text("两个文件（奇/偶）").tag(false)
                Text("单文件先拆奇偶再交错").tag(true)
            }.pickerStyle(.segmented).frame(width: 320)
                .onChange(of: singleMode) { _, _ in refresh() }
            if singleMode {
                HStack {
                    Text("单个文档").frame(width: 110, alignment: .leading)
                    Button("选择…") { pickSingle() }.controlSize(.small)
                    Text(singleURL?.lastPathComponent ?? "未选择").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if singleURL != nil { Text("\(singleCount) 页").font(.caption2).foregroundStyle(.secondary) }
                }
                if singleURL != nil {
                    SecureField("文档密码（若加密）", text: $singlePWD).textFieldStyle(.roundedBorder).frame(width: 220)
                        .onChange(of: singlePWD) { _, _ in refresh() }
                }
            } else {
                HStack {
                    Text("奇数页（正面）").frame(width: 110, alignment: .leading)
                    Button("选择…") { pick(isOdd: true) }.controlSize(.small)
                    Text(oddURL?.lastPathComponent ?? "未选择").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if oddURL != nil { Text("\(oddCount) 页").font(.caption2).foregroundStyle(.secondary) }
                }
                if oddURL != nil {
                    SecureField("奇数页文档密码（若加密）", text: $oddPWD).textFieldStyle(.roundedBorder).frame(width: 220)
                        .onChange(of: oddPWD) { _, _ in refresh() }
                }
                HStack {
                    Text("偶数页（背面）").frame(width: 110, alignment: .leading)
                    Button("选择…") { pick(isOdd: false) }.controlSize(.small)
                    Text(evenURL?.lastPathComponent ?? "未选择").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if evenURL != nil { Text("\(evenCount) 页").font(.caption2).foregroundStyle(.secondary) }
                }
                if evenURL != nil {
                    SecureField("偶数页文档密码（若加密）", text: $evenPWD).textFieldStyle(.roundedBorder).frame(width: 220)
                        .onChange(of: evenPWD) { _, _ in refresh() }
                }
            }
            HStack {
                Toggle("背面翻转 180°（手动翻面方向）", isOn: $flipBack)
                Divider().frame(height: 16)
                Picker("页数不等", selection: $uneven) {
                    ForEach(InterleaveService.UnevenPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 260)
            }.font(.callout)
            if !previewSlots.isEmpty {
                Text("页序预览（共 \(previewSlots.count) 页）").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 4) {
                        ForEach(Array(previewSlots.enumerated()), id: \.offset) { idx, slot in
                            VStack(spacing: 2) {
                                Text(slot.isOddSide ? "奇" : "偶").font(.caption2).foregroundStyle(.secondary)
                                Text(slot.sourceIndex.map { "\($0 + 1)" } ?? "白")
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 34, height: 40)
                                    .background(slot.isOddSide ? Color.blue.opacity(0.12) : Color.orange.opacity(0.12))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4)))
                            }
                        }
                    }.padding(4)
                }.frame(height: 70)
            }
            if !planError.isEmpty { Text(planError).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始交错合并") { run() }.buttonStyle(.borderedProminent)
                    .disabled(singleMode ? (singleURL == nil || !planError.isEmpty) : (oddURL == nil || evenURL == nil || !planError.isEmpty))
            }
        }.padding(22).frame(width: 640, height: 460)
            .onAppear { refresh() }
    }

    private func pickSingle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { singleURL = panel.url; refresh() }
    }

    private func pick(isOdd: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            if isOdd { oddURL = panel.url } else { evenURL = panel.url }
            refresh()
        }
    }

    private func effectivePassword(_ field: String) -> String? {
        field.isEmpty ? state.currentPassword : field
    }

    private func refresh() {
        planError = ""; previewSlots = []
        if singleMode {
            if let s = singleURL {
                singleCount = (try? PDFDocumentService.open(url: s, password: effectivePassword(singlePWD)).pageCount) ?? 0
                if singleCount == 0 { planError = "无法打开文档（或需要密码）" }
            } else { singleCount = 0 }
            guard singleCount > 0 else { return }
            let oddN = (singleCount + 1) / 2, evenN = singleCount / 2
            do {
                previewSlots = try InterleaveService.plan(oddCount: oddN, evenCount: evenN, policy: uneven, flipBack: flipBack)
            } catch { planError = error.localizedDescription }
            return
        }
        if let o = oddURL {
            oddCount = (try? PDFDocumentService.open(url: o, password: effectivePassword(oddPWD)).pageCount) ?? 0
        }
        if let e = evenURL {
            evenCount = (try? PDFDocumentService.open(url: e, password: effectivePassword(evenPWD)).pageCount) ?? 0
        }
        guard oddCount > 0, evenCount > 0 else {
            if oddURL != nil, oddCount == 0 { planError = "无法打开奇数页文档（或需要密码）" }
            if evenURL != nil, evenCount == 0 { planError = "无法打开偶数页文档（或需要密码）" }
            return
        }
        do {
            previewSlots = try InterleaveService.plan(oddCount: oddCount, evenCount: evenCount, policy: uneven, flipBack: flipBack)
        } catch { planError = error.localizedDescription }
    }

    private func run() {
        let opts = InterleaveService.Options(flipBack: flipBack, uneven: uneven)
        if singleMode {
            guard let s = singleURL else { return }
            let out = OutputNaming.uniqueURL(basedOn: s, suffix: "-交错合并", directory: s.deletingLastPathComponent())
            let pw = effectivePassword(singlePWD)
            dismiss()
            state.runTask("正在拆分奇偶并交错…", onSuccess: { _ in
                Task { @MainActor in state.openInNewTab(url: out) }
            }) { progress in
                let r = try InterleaveService.interleaveSingle(source: s, outputURL: out, options: opts, password: pw, progress: progress)
                var msg = "单文件交错合并完成：共 \(r.pageCount) 页" + (r.paddedBlankCount > 0 ? "（补白 \(r.paddedBlankCount) 页）" : "")
                if let w = r.sizeWarnings.first { msg += "；警告：\(w)" }
                return msg
            }
            return
        }
        guard let o = oddURL, let e = evenURL else { return }
        let out = OutputNaming.uniqueURL(basedOn: o, suffix: "-交错合并", directory: o.deletingLastPathComponent())
        let opw = effectivePassword(oddPWD)
        let epw = effectivePassword(evenPWD)
        dismiss()
        state.runTask("正在奇偶页交错合并…", onSuccess: { _ in
            Task { @MainActor in state.openInNewTab(url: out) }
        }) { progress in
            let r = try InterleaveService.interleave(odd: o, even: e, outputURL: out, options: opts,
                                                     password: opw, evenPassword: epw, progress: progress)
            var msg = "奇偶交错合并完成：共 \(r.pageCount) 页" + (r.paddedBlankCount > 0 ? "（补白 \(r.paddedBlankCount) 页）" : "")
            if let w = r.sizeWarnings.first { msg += "；警告：\(w)" }
            return msg
        }
    }
}
