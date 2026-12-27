// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFOCRKit

/// 批量工作流：把常用处理按顺序串成一条流水线，一次运行完成多个步骤。
/// 内置步骤涵盖：压缩、水印、页眉页脚、元数据、灰度/反色、拍平、导出图片、OCR、Word 导出。
public enum PDFWorkflowRunner {

    /// 工作流步骤（#10 起支持 Codable 持久化 + 新步骤）。
    public enum Step: Sendable, Equatable, Codable {
        case compress(preset: CompressionPreset, targetBytes: Int64?)
        case watermark(text: String, opacity: Double, layout: WatermarkOptions.Layout)
        case headerFooter(header: String, footer: String)
        case setMetadata(title: String, author: String, subject: String, keywords: String)
        case grayscale
        case invert
        case flatten
        case ocr
        case exportImages(format: ExportImageFormat, dpi: CGFloat)
        case exportWordEditable
        // #10 新增步骤（复用 #2 / #13 / #15 / #20 / 核心能力）
        case rename(ruleID: String, template: String, conflict: String)
        case extractFields(ruleID: String, format: String)
        case stamp(sealPath: String, position: String, marginMM: Double, page: String, sizeMM: Double)
        case repair(strength: String)
        case merge(inputs: [String])
        case split(mode: String, n: Int)
        case encrypt(password: String)
        case decrypt(password: String)
        case redact(page: Int, rect: String)
        case outline(missingFont: String)
        case move(destination: String)
        case copy(destination: String)

        public var title: String {
            switch self {
            case .compress(let p, _): return "压缩（\(p.displayName)）"
            case .watermark(let t, _, _): return "水印：\(t)"
            case .headerFooter: return "页眉页脚"
            case .setMetadata: return "修改文档属性"
            case .grayscale: return "转为灰度"
            case .invert: return "反色"
            case .flatten: return "拍平批注与表单"
            case .ocr: return "OCR 可搜索文本"
            case .exportImages(let f, let d): return "导出图片（\(f.displayName) \(Int(d))DPI）"
            case .exportWordEditable: return "导出可编辑 Word（RTF）"
            case .rename(let rule, let tpl, _): return "按内容重命名（\(rule)：\(tpl)）"
            case .extractFields(let rule, let fmt): return "提取字段（\(rule) → \(fmt)）"
            case .stamp(_, let pos, let margin, let page, let size):
                return "盖章（\(pos)，距边 \(Int(margin))mm，\(page)，\(Int(size))mm）"
            case .repair(let s): return "修复 PDF（\(s)）"
            case .merge(let inputs): return "合并（\(inputs.count) 个输入）"
            case .split(let mode, let n): return "拆分（\(mode)\(mode == "n" ? " \(n)" : "")）"
            case .encrypt: return "加密 PDF"
            case .decrypt: return "解密 PDF"
            case .redact(let page, _): return "真涂黑（第 \(page) 页）"
            case .outline(let m): return "文字转曲（缺失字体：\(m)）"
            case .move(let d): return "移动到 \(d)"
            case .copy(let d): return "复制到 \(d)"
            }
        }

        /// 该步骤是否会产生文件副作用（非 PDF 主流程），供 UI 提示选择输出目录。
        public var producesExternalFiles: Bool {
            switch self {
            case .exportImages, .exportWordEditable, .extractFields, .split, .move, .copy, .merge: return true
            default: return false
            }
        }

        // MARK: Codable（kind + params 结构化表示，便于持久化与向后兼容）

        private enum CodingKeys: String, CodingKey {
            case kind
            case preset, targetBytes, text, opacity, layout, header, footer
            case title, author, subject, keywords
            case format, dpi
            case ruleID, template, conflict, sealPath, position, marginMM, page, sizeMM
            case strength, inputs, mode, n, password, rect, missingFont, destination
        }

        private enum Kind: String, Codable {
            case compress, watermark, headerFooter, setMetadata, grayscale, invert, flatten, ocr
            case exportImages, exportWordEditable, rename, extractFields, stamp, repair, merge, split
            case encrypt, decrypt, redact, outline, move, copy
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .compress(let preset, let targetBytes):
                try c.encode(Kind.compress, forKey: .kind); try c.encode(preset, forKey: .preset); try c.encode(targetBytes, forKey: .targetBytes)
            case .watermark(let text, let opacity, let layout):
                try c.encode(Kind.watermark, forKey: .kind); try c.encode(text, forKey: .text); try c.encode(opacity, forKey: .opacity)
                try c.encode(layout.rawValue, forKey: .layout)
            case .headerFooter(let header, let footer):
                try c.encode(Kind.headerFooter, forKey: .kind); try c.encode(header, forKey: .header); try c.encode(footer, forKey: .footer)
            case .setMetadata(let title, let author, let subject, let keywords):
                try c.encode(Kind.setMetadata, forKey: .kind); try c.encode(title, forKey: .title); try c.encode(author, forKey: .author)
                try c.encode(subject, forKey: .subject); try c.encode(keywords, forKey: .keywords)
            case .grayscale: try c.encode(Kind.grayscale, forKey: .kind)
            case .invert: try c.encode(Kind.invert, forKey: .kind)
            case .flatten: try c.encode(Kind.flatten, forKey: .kind)
            case .ocr: try c.encode(Kind.ocr, forKey: .kind)
            case .exportImages(let format, let dpi):
                try c.encode(Kind.exportImages, forKey: .kind); try c.encode(format, forKey: .format); try c.encode(Double(dpi), forKey: .dpi)
            case .exportWordEditable: try c.encode(Kind.exportWordEditable, forKey: .kind)
            case .rename(let ruleID, let template, let conflict):
                try c.encode(Kind.rename, forKey: .kind); try c.encode(ruleID, forKey: .ruleID); try c.encode(template, forKey: .template); try c.encode(conflict, forKey: .conflict)
            case .extractFields(let ruleID, let format):
                try c.encode(Kind.extractFields, forKey: .kind); try c.encode(ruleID, forKey: .ruleID); try c.encode(format, forKey: .format)
            case .stamp(let sealPath, let position, let marginMM, let page, let sizeMM):
                try c.encode(Kind.stamp, forKey: .kind); try c.encode(sealPath, forKey: .sealPath); try c.encode(position, forKey: .position)
                try c.encode(marginMM, forKey: .marginMM); try c.encode(page, forKey: .page); try c.encode(sizeMM, forKey: .sizeMM)
            case .repair(let strength): try c.encode(Kind.repair, forKey: .kind); try c.encode(strength, forKey: .strength)
            case .merge(let inputs): try c.encode(Kind.merge, forKey: .kind); try c.encode(inputs, forKey: .inputs)
            case .split(let mode, let n): try c.encode(Kind.split, forKey: .kind); try c.encode(mode, forKey: .mode); try c.encode(n, forKey: .n)
            case .encrypt(let password): try c.encode(Kind.encrypt, forKey: .kind); try c.encode(password, forKey: .password)
            case .decrypt(let password): try c.encode(Kind.decrypt, forKey: .kind); try c.encode(password, forKey: .password)
            case .redact(let page, let rect): try c.encode(Kind.redact, forKey: .kind); try c.encode(page, forKey: .page); try c.encode(rect, forKey: .rect)
            case .outline(let missingFont): try c.encode(Kind.outline, forKey: .kind); try c.encode(missingFont, forKey: .missingFont)
            case .move(let destination): try c.encode(Kind.move, forKey: .kind); try c.encode(destination, forKey: .destination)
            case .copy(let destination): try c.encode(Kind.copy, forKey: .kind); try c.encode(destination, forKey: .destination)
            }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try c.decode(Kind.self, forKey: .kind)
            switch kind {
            case .compress:
                self = .compress(preset: try c.decodeIfPresent(CompressionPreset.self, forKey: .preset) ?? .balanced,
                                 targetBytes: try c.decodeIfPresent(Int64.self, forKey: .targetBytes))
            case .watermark:
                let layoutRaw = try c.decodeIfPresent(String.self, forKey: .layout) ?? "center"
                self = .watermark(text: try c.decodeIfPresent(String.self, forKey: .text) ?? "机密",
                                  opacity: try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.25,
                                  layout: WatermarkOptions.Layout(rawValue: layoutRaw) ?? .center)
            case .headerFooter:
                self = .headerFooter(header: try c.decodeIfPresent(String.self, forKey: .header) ?? "",
                                     footer: try c.decodeIfPresent(String.self, forKey: .footer) ?? "")
            case .setMetadata:
                self = .setMetadata(title: try c.decodeIfPresent(String.self, forKey: .title) ?? "",
                                    author: try c.decodeIfPresent(String.self, forKey: .author) ?? "",
                                    subject: try c.decodeIfPresent(String.self, forKey: .subject) ?? "",
                                    keywords: try c.decodeIfPresent(String.self, forKey: .keywords) ?? "")
            case .grayscale: self = .grayscale
            case .invert: self = .invert
            case .flatten: self = .flatten
            case .ocr: self = .ocr
            case .exportImages:
                self = .exportImages(format: try c.decodeIfPresent(ExportImageFormat.self, forKey: .format) ?? .png,
                                     dpi: CGFloat(try c.decodeIfPresent(Double.self, forKey: .dpi) ?? 150))
            case .exportWordEditable: self = .exportWordEditable
            case .rename:
                self = .rename(ruleID: try c.decodeIfPresent(String.self, forKey: .ruleID) ?? "invoice",
                               template: try c.decodeIfPresent(String.self, forKey: .template) ?? "{发票号码}",
                               conflict: try c.decodeIfPresent(String.self, forKey: .conflict) ?? "suffix")
            case .extractFields:
                self = .extractFields(ruleID: try c.decodeIfPresent(String.self, forKey: .ruleID) ?? "invoice",
                                      format: try c.decodeIfPresent(String.self, forKey: .format) ?? "json")
            case .stamp:
                self = .stamp(sealPath: try c.decodeIfPresent(String.self, forKey: .sealPath) ?? "",
                              position: try c.decodeIfPresent(String.self, forKey: .position) ?? "bottom-right",
                              marginMM: try c.decodeIfPresent(Double.self, forKey: .marginMM) ?? 15,
                              page: try c.decodeIfPresent(String.self, forKey: .page) ?? "last",
                              sizeMM: try c.decodeIfPresent(Double.self, forKey: .sizeMM) ?? 40)
            case .repair: self = .repair(strength: try c.decodeIfPresent(String.self, forKey: .strength) ?? "standard")
            case .merge: self = .merge(inputs: try c.decodeIfPresent([String].self, forKey: .inputs) ?? [])
            case .split:
                self = .split(mode: try c.decodeIfPresent(String.self, forKey: .mode) ?? "each",
                              n: try c.decodeIfPresent(Int.self, forKey: .n) ?? 1)
            case .encrypt: self = .encrypt(password: try c.decodeIfPresent(String.self, forKey: .password) ?? "")
            case .decrypt: self = .decrypt(password: try c.decodeIfPresent(String.self, forKey: .password) ?? "")
            case .redact:
                self = .redact(page: try c.decodeIfPresent(Int.self, forKey: .page) ?? 1,
                               rect: try c.decodeIfPresent(String.self, forKey: .rect) ?? "40,700,200,40")
            case .outline: self = .outline(missingFont: try c.decodeIfPresent(String.self, forKey: .missingFont) ?? "approx")
            case .move: self = .move(destination: try c.decodeIfPresent(String.self, forKey: .destination) ?? "")
            case .copy: self = .copy(destination: try c.decodeIfPresent(String.self, forKey: .destination) ?? "")
            }
        }
    }

    /// 执行结果。
    public struct Result: Sendable {
        public var finalURL: URL
        public var producedFiles: [URL]
        public var log: [String]
    }

    /// 按顺序执行步骤。
    /// - Parameters:
    ///   - inputURL: 起始 PDF
    ///   - outputURL: 最终 PDF 输出路径（若最后一步是导出类，则中间结果写到这里；最终 PDF 仍保留该路径）
    ///   - steps: 步骤列表
    ///   - progress: 总进度 0~1
    public static func run(inputURL: URL, outputURL: URL, steps: [Step],
                           password: String? = nil,
                           progress: ProgressHandler? = nil) throws -> Result {
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw PDFEngineError.fileNotFound(inputURL.path)
        }
        guard !steps.isEmpty else { throw PDFEngineError.invalidSelection("工作流至少需要一个步骤") }

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("gerbee-workflow-\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var current = inputURL
        var log: [String] = []
        var produced: [URL] = []
        let baseName = inputURL.deletingPathExtension().lastPathComponent
        var moveDestination: URL?
        var copyDestination: URL?
        /// #2 rename 步骤解析出的最终文件名（不含扩展名）；结束后按此名写出输出文件，不修改原输入文件。
        var renamedBaseName: String?
        var renameConflictPolicy = "suffix"
        var stepIndex = 0
        // 记录最后一次设置文档属性；后续步骤可能重写页面导致属性丢失，结束时重新应用一次
        var metadataToApply: MetadataService.DocumentMetadata?
        var metadataAppliedStep = -1
        /// 当前文档的打开密码（encrypt/decrypt 后更新，供后续步骤使用）。
        var activePassword = password

        for (i, step) in steps.enumerated() {
            let stepProgressBase = Double(i) / Double(steps.count)
            let stepProgressSpan = 1.0 / Double(steps.count)
            let stepProgress: ProgressHandler = { p in
                progress?(stepProgressBase + p * stepProgressSpan)
            }
            stepIndex += 1
            let intermediate = workDir.appendingPathComponent("step-\(String(format: "%02d", stepIndex)).pdf")
            let isLast = i == steps.count - 1

            switch step {
            case .compress(let preset, let target):
                let out = isLast ? outputURL : intermediate
                let r = try PDFCompressor.compress(.init(inputURL: current, outputURL: out,
                                                         preset: preset, targetBytes: target,
                                                         password: activePassword),
                                                   progress: stepProgress)
                current = out
                log.append("压缩：\(PDFCompressor.formatBytes(r.originalBytes)) → \(PDFCompressor.formatBytes(r.compressedBytes))")
                if !r.note.isEmpty { log.append("  \(r.note)") }

            case .watermark(let text, let opacity, let layout):
                let out = isLast ? outputURL : intermediate
                let options = WatermarkOptions(text: text, opacity: CGFloat(opacity), layout: layout)
                try DocumentEnhancement.addWatermark(url: current, options: options, outputURL: out, password: activePassword)
                current = out
                log.append("水印：\(text)")

            case .headerFooter(let header, let footer):
                let out = isLast ? outputURL : intermediate
                // 格式 "左|中|右"
                let h = header.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                let f = footer.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                func at(_ a: [String], _ idx: Int) -> String { idx < a.count ? a[idx] : "" }
                let options = HeaderFooterOptions(headerLeft: at(h, 0), headerCenter: at(h, 1), headerRight: at(h, 2),
                                                  footerLeft: at(f, 0), footerCenter: at(f, 1), footerRight: at(f, 2))
                try DocumentEnhancement.addHeaderFooter(url: current, options: options, outputURL: out, password: activePassword)
                current = out
                log.append("页眉页脚已添加")

            case .setMetadata(let title, let author, let subject, let keywords):
                let out = isLast ? outputURL : intermediate
                let kw = keywords.split(whereSeparator: { ",;，；".contains($0) })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let meta = MetadataService.DocumentMetadata(title: title, author: author,
                                                           subject: subject, keywords: kw)
                try MetadataService.write(meta, to: current, outputURL: out, password: activePassword)
                metadataToApply = meta
                metadataAppliedStep = i
                current = out
                log.append("文档属性已更新")

            case .grayscale:
                let out = isLast ? outputURL : intermediate
                try ColorService.convert(url: current, options: .init(mode: .grayscale),
                                         outputURL: out, password: activePassword, progress: stepProgress)
                current = out
                log.append("已转为灰度")

            case .invert:
                let out = isLast ? outputURL : intermediate
                try ColorService.convert(url: current, options: .init(mode: .invert),
                                         outputURL: out, password: activePassword, progress: stepProgress)
                current = out
                log.append("已反色")

            case .flatten:
                let out = isLast ? outputURL : intermediate
                try FlattenService.flatten(url: current, outputURL: out, password: activePassword, progress: stepProgress)
                current = out
                log.append("已拍平批注与表单")

            case .ocr:
                let out = isLast ? outputURL : intermediate
                try OCRService.makeSearchablePDF(url: current, outputURL: out, password: activePassword, progress: stepProgress)
                current = out
                log.append("已生成可搜索文本层（OCR）")

            case .exportImages(let format, let dpi):
                let dir = outputURL.deletingLastPathComponent()
                    .appendingPathComponent(baseName + "-图片")
                let images = try PDFDocumentService.exportImages(
                    url: current,
                    options: .init(outputDirectory: dir, dpi: dpi, format: format,
                                   fileNamePrefix: baseName),
                    password: activePassword,
                    progress: stepProgress)
                produced.append(contentsOf: images.map { $0.url })
                log.append("导出 \(images.count) 张图片到 \(dir.lastPathComponent)")

            case .exportWordEditable:
                let out = PDFDocumentService.uniqueFileURL(
                    directory: outputURL.deletingLastPathComponent(),
                    baseName: baseName,
                    ext: "rtf")
                try WordExporter.export(url: current, to: out, strategy: .editable, password: activePassword, progress: stepProgress)
                produced.append(out)
                log.append("导出可编辑 Word（RTF）：\(out.lastPathComponent)")

            case .rename, .extractFields, .stamp, .repair, .merge, .split, .encrypt, .decrypt, .redact, .outline, .move, .copy:
                // 单文件兼容入口：新步骤通过批量运行器完整实现；此处对新步骤执行可独立的部分（或抛错提示使用批量 run）
                let out = isLast ? outputURL : intermediate
                switch step {
                case .repair(let strength):
                    let s: RepairReport.Strength = strength == "light" ? .light : (strength == "salvage" ? .salvage : .standard)
                    _ = try PDFRepairService.repair(url: current, outputURL: out, options: .init(strength: s, password: activePassword), progress: stepProgress)
                    current = out
                    log.append("修复 PDF（\(s.displayName)）")
                case .encrypt(let pw):
                    try DocumentEnhancement.encrypt(url: current, userPassword: pw, ownerPassword: nil, outputURL: out, password: activePassword)
                    current = out
                    activePassword = pw.isEmpty ? activePassword : pw
                    log.append("加密 PDF")
                case .decrypt(let pw):
                    let usePW = pw.isEmpty ? (activePassword ?? "") : pw
                    try DocumentEnhancement.decrypt(url: current, password: usePW, outputURL: out)
                    current = out
                    activePassword = nil
                    log.append("解密 PDF")
                case .outline(let missingFont):
                    _ = try OutlineService.outline(url: current, outputURL: out, options: .init(missingFontPolicy: OutlineService.MissingFontPolicy.parse(missingFont)), password: activePassword, progress: stepProgress)
                    current = out
                    log.append("文字转曲")
                case .stamp(let sealPath, let position, let marginMM, let page, let sizeMM):
                    let trimmedPath = sealPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedPath.isEmpty else {
                        throw PDFEngineError.invalidSelection("盖章步骤缺少章图路径（sealPath）")
                    }
                    let sealURL = URL(fileURLWithPath: trimmedPath)
                    guard FileManager.default.fileExists(atPath: sealURL.path) else {
                        throw PDFEngineError.fileNotFound(trimmedPath)
                    }
                    let (placement, _) = try BatchStampService.parseCLIPlacement(seal: sealURL, pos: position, margin: "\(marginMM)mm", page: page, size: "\(sizeMM)mm", keyword: nil, keywordSide: nil, keywordGap: nil, absRect: nil)
                    let stamped = try BatchStampService.stamp(url: current, outputURL: out, placements: [placement], password: activePassword, progress: stepProgress)
                    current = out
                    log.append("盖章完成（\(stamped) 页）")
                case .rename(let ruleID, let template, let conflict):
                    // 复用 #2 RenameEngine 的规则集/模板渲染/字段完整性检查；不移动原输入文件，只记录最终输出文件名。
                    let ruleSet = FieldRuleSet.byID(ruleID) ?? .invoice
                    let conflictPolicy: RenameConflictPolicy = conflict == "skip" ? .skip : .appendSuffix
                    renameConflictPolicy = conflict
                    let plan = try RenameEngine.plan(urls: [current],
                                                     options: .init(ruleSet: ruleSet, template: template, conflictPolicy: conflictPolicy),
                                                     password: activePassword)
                    if let item = plan.first, item.missingFields.isEmpty, !item.conflict {
                        let newBase = (item.newName as NSString).deletingPathExtension
                        if !newBase.isEmpty && newBase != "未命名" {
                            renamedBaseName = newBase
                            log.append("重命名：输出文件名将设为 \(item.newName)")
                        } else {
                            log.append("重命名跳过：模板渲染结果为空，保留原文件名")
                        }
                    } else {
                        let reason = plan.first?.reason ?? "字段不足"
                        log.append("重命名跳过（\(reason)），保留原文件名")
                    }
                case .extractFields(let ruleID, let format):
                    let ruleSet = FieldRuleSet.byID(ruleID) ?? .invoice
                    let ext = try ContentFieldExtractor.extract(url: current, rules: ruleSet.rules, password: activePassword)
                    let side = PDFDocumentService.uniqueFileURL(directory: outputURL.deletingLastPathComponent(), baseName: baseName + "-字段", ext: format == "csv" ? "csv" : "json")
                    if format == "csv" {
                        let rows = [["字段", "值", "页码", "置信度"]] + ext.fields.values.sorted { $0.name < $1.name }.map { [$0.name, $0.value, "\($0.pageIndex + 1)", String(format: "%.2f", $0.confidence)] }
                        try TabularExport.csvString(rows: rows).write(to: side, atomically: true, encoding: .utf8)
                    } else {
                        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                        try enc.encode(ext).write(to: side)
                    }
                    produced.append(side)
                    if FileManager.default.fileExists(atPath: out.path) { try? FileManager.default.removeItem(at: out) }
                    try FileManager.default.copyItem(at: current, to: out)
                    current = out
                    log.append("字段已提取：\(side.lastPathComponent)")
                case .redact(let pageNum, let rectStr):
                    let p = rectStr.split(separator: ",").compactMap { Double($0) }
                    let rect = p.count == 4 ? CGRect(x: p[0], y: p[1], width: p[2], height: p[3]) : CGRect(x: 40, y: 700, width: 200, height: 40)
                    try DocumentEnhancement.redact(url: current, rectsByPage: [max(0, pageNum - 1): [rect]], outputURL: out, password: activePassword)
                    current = out
                    log.append("已涂黑第 \(pageNum) 页")
                case .merge(let inputs):
                    let missing = inputs.filter { !FileManager.default.fileExists(atPath: $0) }
                    if !missing.isEmpty {
                        log.append("合并警告：忽略不存在的输入 \(missing.count) 个：\(missing.joined(separator: ", "))")
                    }
                    let external = inputs.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
                    let mergeInputs = [current] + external
                    try PDFDocumentService.merge(inputs: mergeInputs, outputURL: out, password: activePassword, progress: stepProgress)
                    current = out
                    log.append("合并 \(mergeInputs.count) 个文件")
                case .split(let mode, let n):
                    let splitDir = outputURL.deletingLastPathComponent().appendingPathComponent(baseName + "-拆分")
                    let splitMode: PDFDocumentService.SplitOptions.Mode
                    switch mode.lowercased() {
                    case "n", "everyn": splitMode = .everyN(max(1, n))
                    default: splitMode = .eachPage
                    }
                    let outs = try PDFDocumentService.split(url: current,
                                                            options: .init(mode: splitMode, outputDirectory: splitDir,
                                                                           fileNamePrefix: baseName),
                                                            password: activePassword)
                    produced.append(contentsOf: outs)
                    log.append("拆分为 \(outs.count) 个文件（\(splitDir.lastPathComponent)）")
                    if isLast {
                        // 拆分作为最后一步：主输出路径仍保留一份当前文档，拆出的分页文件已记录在 producedFiles
                        if current.path != outputURL.path {
                            if FileManager.default.fileExists(atPath: outputURL.path) { try? FileManager.default.removeItem(at: outputURL) }
                            try? FileManager.default.copyItem(at: current, to: outputURL)
                        }
                        current = outputURL
                    }
                case .move(let destination):
                    if !destination.isEmpty { moveDestination = URL(fileURLWithPath: destination) }
                    if current.path != out.path {
                        if FileManager.default.fileExists(atPath: out.path) { try? FileManager.default.removeItem(at: out) }
                        try FileManager.default.copyItem(at: current, to: out)
                    }
                    current = out
                    log.append("移动到 \(destination.isEmpty ? "（未指定目录）" : destination)")
                case .copy(let destination):
                    if !destination.isEmpty { copyDestination = URL(fileURLWithPath: destination) }
                    if current.path != out.path {
                        if FileManager.default.fileExists(atPath: out.path) { try? FileManager.default.removeItem(at: out) }
                        try FileManager.default.copyItem(at: current, to: out)
                    }
                    current = out
                    log.append("复制到 \(destination.isEmpty ? "（未指定目录）" : destination)")
                default:
                    try FileManager.default.copyItem(at: current, to: out)
                    current = out
                }
            }
        }

        // 确定最终输出路径：若执行过 rename 步骤，则在输出目录使用重命名后的文件名
        var finalURL = outputURL
        if let newBase = renamedBaseName, !newBase.isEmpty {
            let dir = outputURL.deletingLastPathComponent()
            let candidate = dir.appendingPathComponent("\(newBase).pdf")
            if candidate.standardizedFileURL == outputURL.standardizedFileURL {
                finalURL = outputURL
            } else if renameConflictPolicy == "skip" && fm.fileExists(atPath: candidate.path) {
                log.append("重命名目标已存在（\(candidate.lastPathComponent)），保留默认输出名")
            } else {
                finalURL = PDFDocumentService.uniqueFileURL(directory: dir, baseName: newBase, ext: "pdf")
            }
        }
        // 把结果写入 finalURL（若最后一步直接写到了 outputURL 且需要改名，则移动过去）
        if finalURL.standardizedFileURL != outputURL.standardizedFileURL {
            if fm.fileExists(atPath: outputURL.path),
               !(fm.fileExists(atPath: finalURL.path) && outputURL.standardizedFileURL == finalURL.standardizedFileURL) {
                if fm.fileExists(atPath: finalURL.path) { try? fm.removeItem(at: finalURL) }
                try fm.moveItem(at: outputURL, to: finalURL)
            }
            if !fm.fileExists(atPath: finalURL.path), current.standardizedFileURL != finalURL.standardizedFileURL,
               fm.fileExists(atPath: current.path) {
                try? fm.copyItem(at: current, to: finalURL)
            }
        } else if !fm.fileExists(atPath: outputURL.path) {
            // 整个过程没有直接产出 PDF（例如只有导出图片/拆分/提取字段）：把当前结果写到 outputURL
            if current.standardizedFileURL != outputURL.standardizedFileURL, fm.fileExists(atPath: current.path),
               current.path.hasPrefix(workDir.path) || !produced.contains(outputURL) {
                try? fm.copyItem(at: current, to: outputURL)
            }
        }
        // 若中途设置过文档属性且之后还有重写步骤，结束前重新写一次元数据到最终文件
        if let meta = metadataToApply, metadataAppliedStep >= 0, metadataAppliedStep < steps.count - 1,
           fm.fileExists(atPath: finalURL.path) {
            let tmpMeta = finalURL.deletingLastPathComponent()
                .appendingPathComponent(".gerbee-meta-\(UUID().uuidString).pdf")
            do {
                try MetadataService.write(meta, to: finalURL, outputURL: tmpMeta, password: password)
                _ = try fm.replaceItemAt(finalURL, withItemAt: tmpMeta)
            } catch {
                try? fm.removeItem(at: tmpMeta)
            }
        }
        produced.removeAll { $0.standardizedFileURL == outputURL.standardizedFileURL && finalURL.standardizedFileURL != outputURL.standardizedFileURL }
        if fm.fileExists(atPath: finalURL.path) { produced.insert(finalURL, at: 0) }
        // 处理 move / copy 终止步骤：在全部步骤产出完成后，将输出文件迁移/复制到目标目录
        let finalBase = finalURL.deletingPathExtension().lastPathComponent
        if let dest = moveDestination, fm.fileExists(atPath: finalURL.path) {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let target = PDFDocumentService.uniqueFileURL(directory: dest, baseName: finalBase, ext: "pdf")
            if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
            try fm.moveItem(at: finalURL, to: target)
            produced.removeAll { $0.standardizedFileURL == finalURL.standardizedFileURL }
            produced.insert(target, at: 0)
            finalURL = target
            log.append("已移动到 \(target.path)")
        }
        if let dest = copyDestination, fm.fileExists(atPath: finalURL.path) {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let target = PDFDocumentService.uniqueFileURL(directory: dest, baseName: finalBase, ext: "pdf")
            try fm.copyItem(at: finalURL, to: target)
            produced.insert(target, at: 1)
            finalURL = target
            log.append("已复制到 \(target.path)")
        }
        progress?(1.0)
        return Result(finalURL: finalURL, producedFiles: produced, log: log)
    }
}
