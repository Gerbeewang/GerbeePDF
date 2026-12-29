// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(2), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFKit
import AppKit
import UniformTypeIdentifiers

// MARK: - #31 批量打印（独立新通道，不影响当前文档 / ⌘P / PrintSheet）

/// 批量打印承接页状态：队列、页数检查、静默合并进度与密码解锁。
/// 合并/打印全部走独立临时 PDF + `PrintService.printBatchTemporaryPDF`，不触碰 `PrintService.Console` 与当前文档。
@MainActor
final class BatchPrintModel: ObservableObject {
    struct CompletedPrint: Equatable {
        let url: URL
        let jobTitle: String
    }

    @Published var plan = BatchPrintPlan()
    @Published var isInspecting = false
    @Published var inspectDone = 0
    @Published var inspectTotal = 0
    @Published var unlockingCount = 0
    @Published var isMerging = false
    @Published var mergeProgress: Double = 0
    @Published var mergeError: String?
    @Published var notice: String?
    @Published var isTargeted = false
    @Published var passwordTarget: BatchPrintSource?
    @Published var showPasswordAlert = false
    @Published var passwordDraft = ""
    @Published var completedPrint: CompletedPrint?

    /// 串行待检队列：连续添加文件/拖入时追加排队，不取消已在检的批次（M-06）。
    private var pendingInspectURLs: [URL] = []
    private var inspectGeneration: Int = 0
    private var inspectTask: Task<Void, Never>?
    private var unlockTasks: [UUID: Task<Void, Never>] = [:]
    private var mergeTask: Task<Void, Never>?

    var isUnlockingPassword: Bool { unlockingCount > 0 }

    private static func normalizedKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    // MARK: 添加文件 / 文件夹 / 拖入

    func add(urls: [URL]) {
        guard !urls.isEmpty, !isMerging else { return }
        let (collected, skipped) = BatchPrintPlan.collect(urls: urls)

        var seen = Set(plan.sources.map { Self.normalizedKey(for: $0.url) })
        for queued in pendingInspectURLs {
            seen.insert(Self.normalizedKey(for: queued))
        }
        var fresh: [URL] = []
        var duplicates = 0
        for url in collected {
            let key = Self.normalizedKey(for: url)
            if seen.contains(key) {
                duplicates += 1
                continue
            }
            seen.insert(key)
            fresh.append(url)
        }

        var notes: [String] = []
        if !skipped.isEmpty {
            let preview = skipped.prefix(4).joined(separator: "、")
            notes.append("已跳过 \(skipped.count) 个不支持的文件" + (skipped.count > 4 ? "（如 \(preview) 等）" : "（\(preview)）"))
        }
        if duplicates > 0 {
            notes.append("已忽略 \(duplicates) 个重复文件")
        }
        notice = notes.isEmpty ? nil : notes.joined(separator: "；")

        guard !fresh.isEmpty else {
            if notes.isEmpty { notice = "没有新增可打印的文件（仅支持 PDF 与 JPG/PNG/BMP/TIFF/GIF/WebP/HEIC 图片）" }
            return
        }

        pendingInspectURLs.append(contentsOf: fresh)
        if !isInspecting {
            inspectDone = 0
            inspectTotal = pendingInspectURLs.count
            isInspecting = true
            startInspectDrainLoop()
        } else {
            inspectTotal += fresh.count
        }
    }

    private func startInspectDrainLoop() {
        let gen = inspectGeneration
        inspectTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard self.inspectGeneration == gen else { return }
                guard !self.pendingInspectURLs.isEmpty else { break }
                let url = self.pendingInspectURLs.removeFirst()
                let source = await Task.detached(priority: .userInitiated) {
                    BatchPrintPlan.inspectSource(url: url)
                }.value
                if Task.isCancelled || self.inspectGeneration != gen { return }
                self.plan.sources.append(source)
                self.inspectDone += 1
            }
            if let self, self.inspectGeneration == gen {
                self.isInspecting = false
                self.inspectTask = nil
            }
        }
    }

    func pickFiles() {
        guard !isMerging else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = BatchPrintSheet.supportedContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "选择要批量打印的 PDF 或图片（可多选）"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func pickFolders() {
        guard !isMerging else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "选择包含要批量打印文件的文件夹（递归收集支持的 PDF / 图片）"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func clear() {
        guard !isMerging else { return }
        inspectGeneration += 1
        pendingInspectURLs.removeAll()
        inspectTask?.cancel()
        inspectTask = nil
        for (_, t) in unlockTasks { t.cancel() }
        unlockTasks.removeAll()
        unlockingCount = 0
        isInspecting = false
        inspectDone = 0
        inspectTotal = 0
        plan.removeAll()
        mergeError = nil
        notice = nil
    }

    // MARK: 密码

    func beginPassword(for source: BatchPrintSource) {
        passwordTarget = source
        passwordDraft = ""
        showPasswordAlert = true
    }

    func cancelPassword() {
        passwordTarget = nil
        passwordDraft = ""
    }

    func applyPassword() {
        guard let target = passwordTarget else { return }
        let pw = passwordDraft
        showPasswordAlert = false
        passwordTarget = nil
        passwordDraft = ""
        guard !pw.isEmpty else { return }
        let gen = inspectGeneration
        unlockTasks[target.id]?.cancel()
        unlockingCount += 1
        unlockTasks[target.id] = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                BatchPrintPlan.inspectSource(url: target.url, password: pw)
            }.value
            guard let self else { return }
            self.unlockTasks.removeValue(forKey: target.id)
            self.unlockingCount = max(0, self.unlockingCount - 1)
            guard !Task.isCancelled, self.inspectGeneration == gen else { return }
            if let idx = self.plan.sources.firstIndex(where: { $0.id == target.id }) {
                var replacement = updated
                replacement.id = target.id
                replacement.password = updated.isValid ? pw : nil
                self.plan.sources[idx] = replacement
                if !updated.isValid {
                    self.notice = "「\(target.displayName)」仍无法打开：\(updated.errorMessage ?? "密码不正确")"
                } else {
                    self.notice = nil
                }
            }
        }
    }

    // MARK: 排序 / 删除

    func moveUp(_ id: UUID) {
        guard let idx = plan.sources.firstIndex(where: { $0.id == id }) else { return }
        plan.moveUp(at: idx)
    }

    func moveDown(_ id: UUID) {
        guard let idx = plan.sources.firstIndex(where: { $0.id == id }) else { return }
        plan.moveDown(at: idx)
    }

    func remove(_ id: UUID) {
        guard let idx = plan.sources.firstIndex(where: { $0.id == id }) else { return }
        plan.sources.remove(at: idx)
    }

    // MARK: 静默合并

    func startMerge() {
        guard plan.canPrint, !isMerging, !isInspecting, !isUnlockingPassword else { return }
        let refs = plan.makePageRefs()
        let jobTitle = plan.jobTitle
        let out = BatchPrintPlan.makeTemporaryOutputURL()
        isMerging = true
        mergeProgress = 0
        mergeError = nil
        notice = nil

        mergeTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PDFDocumentService.compose(pages: refs, options: MergeOptions(outputURL: out)) { p in
                        Task { @MainActor [weak self] in
                            self?.mergeProgress = p
                        }
                    }
                }.value
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: out)
                    await MainActor.run { [weak self] in
                        self?.isMerging = false
                        self?.mergeTask = nil
                    }
                    return
                }
                await MainActor.run { [weak self] in
                    guard let self else {
                        PrintService.scheduleTemporaryCleanup(out)
                        return
                    }
                    self.isMerging = false
                    self.mergeTask = nil
                    self.mergeProgress = 1
                    self.completedPrint = CompletedPrint(url: out, jobTitle: jobTitle)
                }
            } catch {
                try? FileManager.default.removeItem(at: out)
                if Task.isCancelled {
                    await MainActor.run { [weak self] in
                        self?.isMerging = false
                        self?.mergeTask = nil
                    }
                    return
                }
                await MainActor.run { [weak self] in
                    self?.isMerging = false
                    self?.mergeTask = nil
                    self?.mergeError = "合并失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func cancelMerge() {
        mergeTask?.cancel()
        mergeTask = nil
        isMerging = false
        notice = "已取消批量打印合并"
    }

    func cancelAllTasks() {
        inspectGeneration += 1
        pendingInspectURLs.removeAll()
        inspectTask?.cancel()
        inspectTask = nil
        isInspecting = false
        for (_, t) in unlockTasks { t.cancel() }
        unlockTasks.removeAll()
        unlockingCount = 0
        mergeTask?.cancel()
        mergeTask = nil
        isMerging = false
    }
}

struct BatchPrintSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BatchPrintModel()

    static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [.pdf, .png, .jpeg, .tiff, .bmp, .gif, .webP, .heic, .heif, .svg, .ico]
        if let avif = UTType(filenameExtension: "avif"), !types.contains(avif) {
            types.append(avif)
        }
        return types
    }()

    private var invalidCount: Int {
        model.plan.sources.filter { !$0.isValid }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("批量打印").font(.title2.bold())
                Spacer()
                Text(model.plan.summaryText)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text("把多个 PDF / 图片按列表顺序静默合并后直接弹出系统打印面板。不会在桌面或原文件夹生成新文件，临时文件在打印后自动清理；与当前打开的文档和 ⌘P 互不影响。")
                .font(.callout).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("添加文件…") { model.pickFiles() }
                    .disabled(model.isMerging)
                Button("添加整个文件夹…") { model.pickFolders() }
                    .disabled(model.isMerging)
                Spacer()
                if model.isInspecting {
                    ProgressView().controlSize(.small)
                    Text("正在读取页数 \(model.inspectDone)/\(max(1, model.inspectTotal))…")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Button("清空") { model.clear() }
                    .disabled(model.plan.sources.isEmpty || model.isMerging)
            }

            ZStack {
                if model.plan.sources.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.on.doc.badge.plus")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("把 PDF / 图片或整个文件夹拖到这里")
                            .font(.callout).foregroundStyle(.secondary)
                        Text("支持 PDF 与 JPG / PNG / BMP / TIFF / GIF / WebP / HEIC，可混合添加；不限制文件数量与页数")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    List {
                        ForEach(Array(model.plan.sources.enumerated()), id: \.element.id) { index, source in
                            row(index: index, source: source)
                                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                        }
                    }
                    .listStyle(.inset)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if model.isTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(Color.accentColor.opacity(0.06))
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 260, maxHeight: .infinity)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $model.isTargeted) { providers in
                guard !model.isMerging else { return false }
                DropLoader.loadURLs(providers) { urls in
                    model.add(urls: urls)
                }
                return true
            }

            if invalidCount > 0 {
                Text("其中 \(invalidCount) 个文件无法读取或已加密，不会参与打印（可输入密码解锁或移除）。")
                    .font(.caption).foregroundStyle(.orange)
            }

            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }

            if model.isMerging {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: model.mergeProgress)
                        .progressViewStyle(.linear)
                    Text("正在静默合并 \(model.plan.totalPages) 页… \(Int((model.mergeProgress * 100).rounded()))%")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }

            if let err = model.mergeError {
                Text(err).font(.callout).foregroundStyle(.red)
            }

            Divider()

            HStack {
                Text("合计：\(model.plan.summaryText)")
                    .font(.headline).monospacedDigit()
                Spacer()
                if model.isMerging {
                    Button("取消合并") { model.cancelMerge() }
                } else {
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                Button("开始打印") {
                    model.startMerge()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.plan.canPrint || model.isInspecting || model.isUnlockingPassword || model.isMerging)
                .help(model.plan.canPrint ? "按列表顺序合并并弹出系统打印面板（共 \(model.plan.totalPages) 页）" : "请先添加可打印的 PDF 或图片")
            }
        }
        .padding(22)
        .frame(width: 720, height: 560)
        .interactiveDismissDisabled(model.isMerging)
        .onDisappear {
            model.cancelAllTasks()
        }
        .onChange(of: model.completedPrint) { _, job in
            guard let job else { return }
            // 先关闭承接页，再弹系统打印面板（与现有 PrintSheet 约定一致）
            model.completedPrint = nil
            let url = job.url
            let title = job.jobTitle
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                PrintService.printBatchTemporaryPDF(at: url, jobTitle: title)
            }
        }
        .alert("输入打开密码", isPresented: $model.showPasswordAlert) {
            SecureField("打开密码", text: $model.passwordDraft)
            Button("取消", role: .cancel) { model.cancelPassword() }
            Button("解锁") { model.applyPassword() }
        } message: {
            Text("「\(model.passwordTarget?.displayName ?? "")」受密码保护。密码仅保存在本次内存中，不会写入日志或配置。")
        }
    }

    @ViewBuilder
    private func row(index: Int, source: BatchPrintSource) -> some View {
        HStack(spacing: 8) {
            Image(systemName: source.isImage ? "photo" : "doc.richtext")
                .foregroundStyle(source.isValid ? Color.accentColor : Color.red)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let err = source.errorMessage {
                    HStack(spacing: 6) {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if source.needsPassword {
                            Button("输入密码…") { model.beginPassword(for: source) }
                                .controlSize(.mini)
                                .disabled(model.isMerging)
                        }
                    }
                } else {
                    Text(source.isImage ? "图片 · 1 页" : "PDF")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(source.isValid ? "\(source.pageCount) 页" : "—")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(source.isValid ? Color.secondary : Color.red)
                .frame(minWidth: 44, alignment: .trailing)
            Text(ByteCountFormatter.string(fromByteCount: source.fileSizeBytes, countStyle: .file))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(width: 62, alignment: .trailing)
            Button { model.moveUp(source.id) } label: { Image(systemName: "arrow.up") }
                .buttonStyle(.borderless)
                .disabled(index == 0 || model.isMerging)
                .help("上移")
            Button { model.moveDown(source.id) } label: { Image(systemName: "arrow.down") }
                .buttonStyle(.borderless)
                .disabled(index >= model.plan.sources.count - 1 || model.isMerging)
                .help("下移")
            Button { model.remove(source.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(model.isMerging)
                .help("移除")
        }
        .padding(.vertical, 2)
    }
}
