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

    /// 工作流步骤。
    public enum Step: Sendable, Equatable {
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
        var stepIndex = 0
        // 记录最后一次设置文档属性；后续步骤可能重写页面导致属性丢失，结束时重新应用一次
        var metadataToApply: MetadataService.DocumentMetadata?
        var metadataAppliedStep = -1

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
                                                         password: password),
                                                   progress: stepProgress)
                current = out
                log.append("压缩：\(PDFCompressor.formatBytes(r.originalBytes)) → \(PDFCompressor.formatBytes(r.compressedBytes))")
                if !r.note.isEmpty { log.append("  \(r.note)") }

            case .watermark(let text, let opacity, let layout):
                let out = isLast ? outputURL : intermediate
                let options = WatermarkOptions(text: text, opacity: CGFloat(opacity), layout: layout)
                try DocumentEnhancement.addWatermark(url: current, options: options, outputURL: out, password: password)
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
                try DocumentEnhancement.addHeaderFooter(url: current, options: options, outputURL: out, password: password)
                current = out
                log.append("页眉页脚已添加")

            case .setMetadata(let title, let author, let subject, let keywords):
                let out = isLast ? outputURL : intermediate
                let kw = keywords.split(whereSeparator: { ",;，；".contains($0) })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let meta = MetadataService.DocumentMetadata(title: title, author: author,
                                                           subject: subject, keywords: kw)
                try MetadataService.write(meta, to: current, outputURL: out, password: password)
                metadataToApply = meta
                metadataAppliedStep = i
                current = out
                log.append("文档属性已更新")

            case .grayscale:
                let out = isLast ? outputURL : intermediate
                try ColorService.convert(url: current, options: .init(mode: .grayscale),
                                         outputURL: out, password: password, progress: stepProgress)
                current = out
                log.append("已转为灰度")

            case .invert:
                let out = isLast ? outputURL : intermediate
                try ColorService.convert(url: current, options: .init(mode: .invert),
                                         outputURL: out, password: password, progress: stepProgress)
                current = out
                log.append("已反色")

            case .flatten:
                let out = isLast ? outputURL : intermediate
                try FlattenService.flatten(url: current, outputURL: out, password: password, progress: stepProgress)
                current = out
                log.append("已拍平批注与表单")

            case .ocr:
                let out = isLast ? outputURL : intermediate
                try OCRService.makeSearchablePDF(url: current, outputURL: out, password: password, progress: stepProgress)
                current = out
                log.append("已生成可搜索文本层（OCR）")

            case .exportImages(let format, let dpi):
                let dir = outputURL.deletingLastPathComponent()
                    .appendingPathComponent(baseName + "-图片")
                let images = try PDFDocumentService.exportImages(
                    url: current,
                    options: .init(outputDirectory: dir, dpi: dpi, format: format,
                                   fileNamePrefix: baseName),
                    password: password,
                    progress: stepProgress)
                produced.append(contentsOf: images.map { $0.url })
                log.append("导出 \(images.count) 张图片到 \(dir.lastPathComponent)")

            case .exportWordEditable:
                let out = PDFDocumentService.uniqueFileURL(
                    directory: outputURL.deletingLastPathComponent(),
                    baseName: baseName,
                    ext: "rtf")
                try WordExporter.export(url: current, to: out, strategy: .editable, password: password, progress: stepProgress)
                produced.append(out)
                log.append("导出可编辑 Word（RTF）：\(out.lastPathComponent)")
            }
        }

        // 如果整个过程没有产出中间 PDF（例如只有导出图片+OCR），把最后的 PDF 写到 outputURL
        if !fm.fileExists(atPath: outputURL.path) {
            if current.path != outputURL.path, fm.fileExists(atPath: current.path), current.path.hasPrefix(workDir.path) {
                try? fm.copyItem(at: current, to: outputURL)
            } else if !produced.contains(outputURL) {
                // 最后一步不是 PDF 产出：把当前结果复制到 outputURL 作为中间产物
                try? fm.copyItem(at: current, to: outputURL)
            }
        }
        // 若中途设置过文档属性且之后还有重写步骤，结束前重新写一次元数据
        if let meta = metadataToApply, metadataAppliedStep >= 0, metadataAppliedStep < steps.count - 1,
           fm.fileExists(atPath: outputURL.path) {
            let tmpMeta = outputURL.deletingLastPathComponent()
                .appendingPathComponent(".gerbee-meta-\(UUID().uuidString).pdf")
            do {
                try MetadataService.write(meta, to: outputURL, outputURL: tmpMeta, password: password)
                _ = try fm.replaceItemAt(outputURL, withItemAt: tmpMeta)
            } catch {
                try? fm.removeItem(at: tmpMeta)
            }
        }
        if fm.fileExists(atPath: outputURL.path) { produced.insert(outputURL, at: 0) }
        progress?(1.0)
        return Result(finalURL: outputURL, producedFiles: produced, log: log)
    }
}
