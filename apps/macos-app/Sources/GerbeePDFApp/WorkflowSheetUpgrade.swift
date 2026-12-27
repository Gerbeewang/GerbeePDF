// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFExtrasKit
import AppKit
import UniformTypeIdentifiers

/// 线程安全取消标记（后台队列读取、主线程设置）。
final class WorkflowCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// #10 升级版批量工作流面板：多文件/文件夹、内置模板、保存/加载/导入导出 JSON、
/// 步骤增删排序、失败策略与单文件重试、并发、取消、dry-run、结果表与报告导出。
struct WorkflowBatchSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var workflow = WorkflowDefinition(name: "自定义工作流", steps: [.compress(preset: .balanced, targetBytes: nil)])
    @State private var inputs: [URL] = []
    @State private var outputDir: URL?
    @State private var naming: WorkflowDefinition.OutputNamingPolicy = .suffix
    @State private var continueOnError = true
    @State private var retryOnce = false
    @State private var maxConcurrency = 1
    @State private var dryRun = false
    @State private var outcomes: [WorkflowFileOutcome] = []
    @State private var summary: WorkflowBatchSummary?
    @State private var running = false
    @State private var statusText = ""
    @State private var cancelFlag = WorkflowCancelFlag()
    @State private var savedWorkflows: [WorkflowDefinition] = []
    @State private var mergeInputsText = ""
    @State private var moveDest = ""
    @State private var copyDest = ""
    @State private var stampSealPath = ""
    @State private var selectedStepIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("批量工作流（可保存流水线）").font(.title2.bold())
                Spacer()
                Button("从模板新建") {
                    workflow = WorkflowDefinition.builtInTemplates.first ?? workflow
                }.controlSize(.small)
                Menu("内置模板") {
                    ForEach(Array(WorkflowDefinition.builtInTemplates.enumerated()), id: \.offset) { _, t in
                        Button(t.name) { workflow = t }
                    }
                }.menuStyle(.borderlessButton).controlSize(.small)
                Button("保存") { saveWorkflow() }.controlSize(.small)
                Menu("加载已保存") {
                    if savedWorkflows.isEmpty { Text("暂无保存的工作流") }
                    ForEach(savedWorkflows) { w in Button(w.name) { workflow = w } }
                }.menuStyle(.borderlessButton).controlSize(.small)
                Button("导入 JSON…") { importJSON() }.controlSize(.small)
                Button("导出 JSON…") { exportJSON() }.controlSize(.small)
            }
            HStack {
                TextField("工作流名称", text: $workflow.name).textFieldStyle(.roundedBorder).frame(width: 200)
                Button("添加输入 PDF…") { pickInputs() }
                Button("添加输入文件夹…") { pickInputFolder() }.controlSize(.small)
                Text(inputs.isEmpty ? "未选择输入" : "\(inputs.count) 个输入").font(.caption).foregroundStyle(.secondary)
                Button("清空输入") { inputs = [] }.controlSize(.small).disabled(inputs.isEmpty)
                Spacer()
                Text("输出目录").font(.caption)
                Button(outputDir?.lastPathComponent ?? "选择…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                    if panel.runModal() == .OK { outputDir = panel.url }
                }.controlSize(.small)
            }.font(.callout)
            // 步骤编排
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("流水线步骤").font(.caption.bold()).foregroundStyle(.secondary)
                    List {
                        ForEach(Array(workflow.steps.enumerated()), id: \.offset) { idx, step in
                            stepRow(idx: idx, step: step)
                        }
                        .onMove { from, to in workflow.steps.move(fromOffsets: from, toOffset: to) }
                    }.frame(height: 150)
                    .onChange(of: workflow.steps) { _, newSteps in
                        if let i = selectedStepIndex, i >= newSteps.count { selectedStepIndex = nil }
                    }
                    if let idx = selectedStepIndex, idx < workflow.steps.count {
                        stepEditor(idx: idx)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("步骤库（点按添加）").font(.caption.bold()).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            stepButton("+ 压缩") { .compress(preset: .balanced, targetBytes: nil) }
                            stepButton("+ 水印") { .watermark(text: "机密", opacity: 0.25, layout: .tiled) }
                            stepButton("+ 页眉页脚") { .headerFooter(header: "|{title}|", footer: "|{page}/{pages}|") }
                            stepButton("+ 设置属性") { .setMetadata(title: "", author: "", subject: "", keywords: "") }
                            stepButton("+ 灰度") { .grayscale }
                            stepButton("+ 反色") { .invert }
                            stepButton("+ 拍平") { .flatten }
                            stepButton("+ OCR") { .ocr }
                            stepButton("+ 导出图片") { .exportImages(format: .png, dpi: 150) }
                            stepButton("+ 导出 Word") { .exportWordEditable }
                            stepButton("+ 按内容重命名") { .rename(ruleID: "invoice", template: "{发票号码}_{开票日期:yyyyMMdd}", conflict: "suffix") }
                            stepButton("+ 提取字段") { .extractFields(ruleID: "invoice", format: "json") }
                            stepButton("+ 批量盖章") { .stamp(sealPath: "", position: "bottom-right", marginMM: 15, page: "last", sizeMM: 40) }
                            stepButton("+ 修复") { .repair(strength: "standard") }
                            stepButton("+ 文字转曲") { .outline(missingFont: "approx") }
                            stepButton("+ 加密") { .encrypt(password: "") }
                            stepButton("+ 解密") { .decrypt(password: "") }
                            stepButton("+ 涂黑") { .redact(page: 1, rect: "40,700,200,40") }
                            stepButton("+ 拆分") { .split(mode: "each", n: 1) }
                            stepButton("+ 合并（+输入）") { .merge(inputs: []) }
                            stepButton("+ 移动到…") { .move(destination: "") }
                            stepButton("+ 复制到…") { .copy(destination: "") }
                        }
                    }.frame(height: 150)
                }.frame(width: 170)
                VStack(alignment: .leading, spacing: 6) {
                    Text("运行策略").font(.caption.bold()).foregroundStyle(.secondary)
                    Picker("命名", selection: $naming) {
                        ForEach(WorkflowDefinition.OutputNamingPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.font(.caption)
                    Toggle("失败继续（继续处理其余文件）", isOn: $continueOnError).font(.caption)
                    Toggle("失败自动重试一次", isOn: $retryOnce).font(.caption)
                    Toggle("试运行（不生成文件）", isOn: $dryRun).font(.caption)
                    HStack { Text("并发").font(.caption); Stepper("\(maxConcurrency)", value: $maxConcurrency, in: 1...8).font(.caption) }
                    Text("合并附加输入（每行一个路径）").font(.caption2).foregroundStyle(.secondary)
                    TextField("额外 PDF 路径", text: $mergeInputsText).textFieldStyle(.roundedBorder).font(.caption2)
                    Text("移动/复制目标目录").font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("目标目录", text: $moveDest).textFieldStyle(.roundedBorder).font(.caption2)
                        Button("选择") { pickDir { moveDest = $0.path } }.controlSize(.mini)
                    }
                    HStack(spacing: 4) {
                        TextField("复制目录", text: $copyDest).textFieldStyle(.roundedBorder).font(.caption2)
                        Button("选择") { pickDir { copyDest = $0.path } }.controlSize(.mini)
                    }
                    Text("盖章步骤章图（PNG）").font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("章图路径", text: $stampSealPath).textFieldStyle(.roundedBorder).font(.caption2)
                        Button("选择") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.png, .image]
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK { stampSealPath = panel.url?.path ?? "" }
                        }.controlSize(.mini)
                    }
                }.frame(width: 190)
            }
            HStack {
                Button("试运行预览") { runWorkflow(dryRunOnly: true) }.disabled(inputs.isEmpty || running)
                Button("运行工作流") { runWorkflow(dryRunOnly: false) }.buttonStyle(.borderedProminent)
                    .disabled(inputs.isEmpty || outputDir == nil || workflow.steps.isEmpty || running)
                if running {
                    ProgressView().controlSize(.small)
                    Button("取消") { cancelFlag.cancel() }.controlSize(.small)
                }
                if !statusText.isEmpty { Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let s = summary, !s.outcomes.isEmpty {
                    Button("导出 CSV 报告…") { exportReport(s, csv: true) }.controlSize(.small)
                    Button("导出 JSON 报告…") { exportReport(s, csv: false) }.controlSize(.small)
                }
                Button("关闭") { dismiss() }
            }
            if !outcomes.isEmpty {
                List(outcomes, id: \.inputPath) { o in
                    HStack(spacing: 6) {
                        Image(systemName: o.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(o.success ? .green : .red)
                        Text(URL(fileURLWithPath: o.inputPath).lastPathComponent).font(.caption).lineLimit(1)
                        if let op = o.outputPath { Text("→ \(URL(fileURLWithPath: op).lastPathComponent)").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        if o.attempts > 1 { Text("重试×\(o.attempts)").font(.caption2).foregroundStyle(.orange) }
                        Text(String(format: "%.2fs", o.duration)).font(.caption2).foregroundStyle(.secondary)
                        if !o.success {
                            Button("重试") { retry(o) }.controlSize(.mini)
                            Text(o.error ?? "").font(.caption2).foregroundStyle(.red).lineLimit(1)
                        }
                    }
                }.frame(height: 130)
            }
        }.padding(22).frame(width: 840, height: 620)
            .onAppear { savedWorkflows = WorkflowStore.loadAll() }
    }

    private func pickDir(_ set: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let u = panel.url { set(u) }
    }

    private func resolvedSteps() -> [PDFWorkflowRunner.Step] {
        let mergePaths = mergeInputsText.split(whereSeparator: { $0 == "\n" || $0 == ";" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return workflow.steps.map { step in
            switch step {
            case .merge(let inputs) where inputs.isEmpty:
                return .merge(inputs: mergePaths)
            case .move(let destination) where destination.isEmpty && !moveDest.isEmpty:
                return .move(destination: moveDest)
            case .copy(let destination) where destination.isEmpty && !copyDest.isEmpty:
                return .copy(destination: copyDest)
            case .stamp(let sealPath, let position, let marginMM, let page, let sizeMM) where sealPath.isEmpty && !stampSealPath.isEmpty:
                return .stamp(sealPath: stampSealPath, position: position, marginMM: marginMM, page: page, sizeMM: sizeMM)
            default:
                return step
            }
        }
    }

    private func stepRow(idx: Int, step: PDFWorkflowRunner.Step) -> some View {
        HStack(spacing: 4) {
            Text("\(idx + 1).").foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
            Button {
                selectedStepIndex = (selectedStepIndex == idx) ? nil : idx
            } label: {
                Text(step.title).font(.caption).lineLimit(1)
            }.buttonStyle(.plain).foregroundStyle(selectedStepIndex == idx ? Color.accentColor : Color.primary)
            Spacer()
            Button { move(idx, -1) } label: { Image(systemName: "arrow.up") }.buttonStyle(.borderless).disabled(idx == 0)
            Button { move(idx, 1) } label: { Image(systemName: "arrow.down") }.buttonStyle(.borderless).disabled(idx == workflow.steps.count - 1)
            Button { workflow.steps.remove(at: idx) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
        }
    }

    /// 选中步骤的参数编辑器（覆盖常见步骤：压缩/水印/页眉页脚/元数据/加密解密/重命名/提取字段/盖章/涂黑/修复/转曲/合并/拆分/移动复制）。
    @ViewBuilder
    private func stepEditor(idx: Int) -> some View {
        let step = workflow.steps[idx]
        VStack(alignment: .leading, spacing: 4) {
            Text("步骤 \(idx + 1) 参数：\(step.title)").font(.caption2.bold()).foregroundStyle(.secondary)
            switch step {
            case .compress(let preset, _):
                Picker("压缩预设", selection: Binding(get: { preset }, set: { p in setStep(idx, .compress(preset: p, targetBytes: nil)) })) {
                    ForEach(CompressionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.controlSize(.small)
            case .watermark(let text, let opacity, let layout):
                TextField("水印文本", text: Binding(get: { text }, set: { v in setStep(idx, .watermark(text: v, opacity: opacity, layout: layout)) }))
                    .textFieldStyle(.roundedBorder).font(.caption)
                HStack {
                    Text("不透明度 \(Int(opacity * 100))%")
                    Slider(value: Binding(get: { opacity }, set: { v in setStep(idx, .watermark(text: text, opacity: v, layout: layout)) }), in: 0.05...1)
                }
                Picker("布局", selection: Binding(get: { layout }, set: { v in setStep(idx, .watermark(text: text, opacity: opacity, layout: v)) })) {
                    ForEach(WatermarkOptions.Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.controlSize(.small)
            case .headerFooter(let header, let footer):
                TextField("页眉 左|中|右", text: Binding(get: { header }, set: { v in setStep(idx, .headerFooter(header: v, footer: footer)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("页脚 左|中|右", text: Binding(get: { footer }, set: { v in setStep(idx, .headerFooter(header: header, footer: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .setMetadata(let title, let author, let subject, let keywords):
                TextField("标题", text: Binding(get: { title }, set: { v in setStep(idx, .setMetadata(title: v, author: author, subject: subject, keywords: keywords)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("作者", text: Binding(get: { author }, set: { v in setStep(idx, .setMetadata(title: title, author: v, subject: subject, keywords: keywords)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("主题", text: Binding(get: { subject }, set: { v in setStep(idx, .setMetadata(title: title, author: author, subject: v, keywords: keywords)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("关键词（逗号分隔）", text: Binding(get: { keywords }, set: { v in setStep(idx, .setMetadata(title: title, author: author, subject: subject, keywords: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .rename(let ruleID, let template, let conflict):
                TextField("规则（invoice/contract/waybill/title）", text: Binding(get: { ruleID }, set: { v in setStep(idx, .rename(ruleID: v, template: template, conflict: conflict)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("模板", text: Binding(get: { template }, set: { v in setStep(idx, .rename(ruleID: ruleID, template: v, conflict: conflict)) })).textFieldStyle(.roundedBorder).font(.caption)
                TextField("冲突（suffix/skip）", text: Binding(get: { conflict }, set: { v in setStep(idx, .rename(ruleID: ruleID, template: template, conflict: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .extractFields(let ruleID, let format):
                HStack {
                    Text("规则"); TextField("invoice", text: Binding(get: { ruleID }, set: { v in setStep(idx, .extractFields(ruleID: v, format: format)) })).textFieldStyle(.roundedBorder).frame(width: 90)
                    Text("格式"); TextField("json", text: Binding(get: { format }, set: { v in setStep(idx, .extractFields(ruleID: ruleID, format: v)) })).textFieldStyle(.roundedBorder).frame(width: 60)
                }.font(.caption)
            case .stamp(let sealPath, let position, let marginMM, let page, let sizeMM):
                TextField("章图路径", text: Binding(get: { sealPath }, set: { v in setStep(idx, .stamp(sealPath: v, position: position, marginMM: marginMM, page: page, sizeMM: sizeMM)) })).textFieldStyle(.roundedBorder).font(.caption)
                HStack {
                    Text("位置"); TextField("bottom-right", text: Binding(get: { position }, set: { v in setStep(idx, .stamp(sealPath: sealPath, position: v, marginMM: marginMM, page: page, sizeMM: sizeMM)) })).textFieldStyle(.roundedBorder).frame(width: 90)
                    Text("页"); TextField("last", text: Binding(get: { page }, set: { v in setStep(idx, .stamp(sealPath: sealPath, position: position, marginMM: marginMM, page: v, sizeMM: sizeMM)) })).textFieldStyle(.roundedBorder).frame(width: 50)
                    Text("距边mm"); TextField("15", value: Binding(get: { marginMM }, set: { v in setStep(idx, .stamp(sealPath: sealPath, position: position, marginMM: v, page: page, sizeMM: sizeMM)) }), format: .number).frame(width: 40)
                }.font(.caption)
            case .encrypt(let pw):
                SecureField("加密密码", text: Binding(get: { pw }, set: { v in setStep(idx, .encrypt(password: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .decrypt(let pw):
                SecureField("解密密码", text: Binding(get: { pw }, set: { v in setStep(idx, .decrypt(password: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .redact(let page, let rect):
                HStack {
                    Text("页"); TextField("1", value: Binding(get: { page }, set: { v in setStep(idx, .redact(page: v, rect: rect)) }), format: .number).frame(width: 40)
                    Text("区域 x,y,w,h"); TextField("40,700,200,40", text: Binding(get: { rect }, set: { v in setStep(idx, .redact(page: page, rect: v)) })).textFieldStyle(.roundedBorder)
                }.font(.caption)
            case .repair(let strength):
                TextField("强度 light/standard/salvage", text: Binding(get: { strength }, set: { v in setStep(idx, .repair(strength: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .outline(let missingFont):
                TextField("缺失字体策略 abort/approx/box/rasterize", text: Binding(get: { missingFont }, set: { v in setStep(idx, .outline(missingFont: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .merge(let inputs):
                TextField("额外输入路径（逗号分隔）", text: Binding(get: { inputs.joined(separator: ",") }, set: { v in setStep(idx, .merge(inputs: v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })) })).textFieldStyle(.roundedBorder).font(.caption)
            case .split(let mode, let n):
                HStack {
                    Text("模式"); TextField("each/n", text: Binding(get: { mode }, set: { v in setStep(idx, .split(mode: v, n: n)) })).textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("每 N 页"); TextField("1", value: Binding(get: { n }, set: { v in setStep(idx, .split(mode: mode, n: v)) }), format: .number).frame(width: 40)
                }.font(.caption)
            case .move(let d):
                TextField("目标目录", text: Binding(get: { d }, set: { v in setStep(idx, .move(destination: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            case .copy(let d):
                TextField("复制目录", text: Binding(get: { d }, set: { v in setStep(idx, .copy(destination: v)) })).textFieldStyle(.roundedBorder).font(.caption)
            default:
                Text("此步骤无需参数").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(6)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func setStep(_ idx: Int, _ step: PDFWorkflowRunner.Step) {
        guard idx < workflow.steps.count else { return }
        workflow.steps[idx] = step
    }

    private func stepButton(_ title: String, make: @escaping () -> PDFWorkflowRunner.Step) -> some View {
        Button(title) { workflow.steps.append(make()) }.buttonStyle(.plain).font(.caption).foregroundStyle(Color.accentColor)
    }

    private func move(_ idx: Int, _ delta: Int) {
        let target = idx + delta
        guard target >= 0, target < workflow.steps.count else { return }
        workflow.steps.swapAt(idx, target)
    }

    private func pickInputs() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { inputs = panel.urls }
    }

    private func pickInputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let collected = WorkflowBatchRunner.collectInputs(paths: [dir])
        inputs.append(contentsOf: collected)
    }

    private func saveWorkflow() {
        do {
            try WorkflowStore.save(workflow)
            savedWorkflows = WorkflowStore.loadAll()
            state.showToast("已保存工作流：\(workflow.name)")
        } catch { state.errorMessage = error.localizedDescription }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(workflow.name).json"
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do { try WorkflowStore.exportJSON(workflow).write(to: out); state.showToast("已导出：\(out.lastPathComponent)") }
        catch { state.errorMessage = error.localizedDescription }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let u = panel.url else { return }
        do { workflow = try WorkflowStore.importJSON(Data(contentsOf: u)); state.showToast("已导入：\(u.lastPathComponent)") }
        catch { state.errorMessage = error.localizedDescription }
    }

    private func runWorkflow(dryRunOnly: Bool) {
        guard let outDir = outputDir else { return }
        cancelFlag.reset()
        running = true
        outcomes = []
        summary = nil
        statusText = dryRunOnly ? "试运行中…" : "运行中…"
        var wf = workflow
        wf.steps = resolvedSteps()
        let ins = inputs
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: naming,
                                                     continueOnError: continueOnError, retryFailedOnce: retryOnce,
                                                     maxConcurrency: maxConcurrency,
                                                     dryRun: dryRunOnly || dryRun, password: state.currentPassword)
        DispatchQueue.global(qos: .userInitiated).async {
            if options.dryRun {
                let lines = WorkflowBatchRunner.dryRunPlan(inputs: ins, workflow: wf, options: options)
                DispatchQueue.main.async {
                    running = false
                    statusText = "试运行完成（\(ins.count) 个文件，未写文件）"
                    outcomes = ins.map { WorkflowFileOutcome(inputPath: $0.path, outputPath: WorkflowBatchRunner.outputURL(for: $0, options: options).path, success: true, duration: 0, log: lines) }
                    summary = WorkflowBatchSummary(total: ins.count, succeeded: ins.count, failed: 0, cancelled: false, duration: 0, outcomes: outcomes)
                }
                return
            }
            let s = WorkflowBatchRunner.run(inputs: ins, workflow: wf, options: options,
                                            isCancelled: { cancelFlag.isCancelled }) { event in
                if case .fileFinished(_, let r) = event.kind {
                    DispatchQueue.main.async {
                        outcomes.append(r)
                        statusText = "已处理 \(outcomes.count) / \(ins.count)"
                    }
                }
            }
            DispatchQueue.main.async {
                running = false
                summary = s
                outcomes = s.outcomes
                statusText = "完成：成功 \(s.succeeded) / \(s.total)，失败 \(s.failed)"
                state.showToast(statusText)
            }
        }
    }

    private func retry(_ o: WorkflowFileOutcome) {
        guard let outDir = outputDir else { return }
        let opts = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: naming, continueOnError: true,
                                                  password: state.currentPassword)
        var wf = workflow
        wf.steps = resolvedSteps()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = WorkflowBatchRunner.retry(outcome: o, workflow: wf, options: opts)
            DispatchQueue.main.async {
                if let idx = outcomes.firstIndex(where: { $0.inputPath == o.inputPath }) { outcomes[idx] = r }
                state.showToast(r.success ? "重试成功：\(URL(fileURLWithPath: r.inputPath).lastPathComponent)" : "重试失败")
            }
        }
    }

    private func exportReport(_ s: WorkflowBatchSummary, csv: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = csv ? "workflow-report.csv" : "workflow-report.json"
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let content = csv ? s.csvReport() : s.jsonReport()
        try? content.write(to: out, atomically: true, encoding: .utf8)
        state.showToast("报告已导出：\(out.lastPathComponent)")
    }
}
