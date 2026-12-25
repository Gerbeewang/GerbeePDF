// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// PDF 文档操作（P0 核心）：打开、搜索、文本提取、页面组织、导出图片。
///
/// 设计原则：所有操作走“文件路径 + 按需打开”，不把整本 PDF 加载进内存；
/// UI 层只持有本对象，本对象按需读页。
public final class PDFDocumentService: @unchecked Sendable {

    /// 安全打开文档，支持带密码。
    public static func open(url: URL, password: String? = nil) throws -> PDFDocument {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }
        guard let doc = PDFDocument(url: url) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        if doc.isLocked {
            guard let password, !password.isEmpty else {
                throw PDFEngineError.passwordRequired
            }
            if !doc.unlock(withPassword: password) {
                throw PDFEngineError.wrongPassword
            }
        }
        return doc
    }

    /// 读取文档概要。
    public static func summary(url: URL, password: String? = nil) throws -> DocumentSummary {
        let doc = try open(url: url, password: password)
        let attrs = doc.documentAttributes ?? [:]
        let keywordsRaw = (attrs[PDFDocumentAttribute.keywordsAttribute] as? String) ?? ""
        let keywords = keywordsRaw.split(whereSeparator: { ",;，；".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var firstSize: PageSize?
        if let p = doc.page(at: 0) {
            let b = p.bounds(for: .mediaBox)
            let rot = p.rotation
            let swapped = rot == 90 || rot == 270
            firstSize = PageSize(width: swapped ? b.height : b.width, height: swapped ? b.width : b.height)
        }
        return DocumentSummary(
            pageCount: doc.pageCount,
            firstPageSize: firstSize,
            isLocked: doc.isLocked,
            isEncrypted: doc.isEncrypted,
            title: nonEmpty(attrs[PDFDocumentAttribute.titleAttribute] as? String),
            author: nonEmpty(attrs[PDFDocumentAttribute.authorAttribute] as? String),
            creator: nonEmpty(attrs[PDFDocumentAttribute.creatorAttribute] as? String),
            producer: nonEmpty(attrs[PDFDocumentAttribute.producerAttribute] as? String),
            creationDate: attrs[PDFDocumentAttribute.creationDateAttribute] as? Date,
            modificationDate: attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date,
            subject: nonEmpty(attrs[PDFDocumentAttribute.subjectAttribute] as? String),
            keywords: keywords,
            fileSizeBytes: fileSize
        )
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    // MARK: - 搜索

    /// 全文搜索（PDFKit 内置，支持所有页面）。
    public static func search(in doc: PDFDocument, query: String, maxResults: Int = 2000) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let selections = doc.findString(trimmed, withOptions: [.caseInsensitive])
        var hits: [SearchHit] = []
        for sel in selections {
            guard hits.count < maxResults else { break }
            guard let page = sel.pages.first else { continue }
            let pageIndex = doc.index(for: page)
            let bounds = [sel.bounds(for: page)]
            let snippet = contextSnippet(in: page, around: sel)
            let selString = sel.string ?? trimmed
            let offset = (page.string as NSString?)?.range(of: selString).location ?? NSNotFound
            hits.append(SearchHit(pageIndex: pageIndex, characterOffset: offset == NSNotFound ? 0 : offset,
                                  length: selString.count, snippet: snippet, bounds: bounds))
        }
        return hits
    }

    private static func contextSnippet(in page: PDFPage, around sel: PDFSelection, radius: Int = 30) -> String {
        guard let pageText = page.string else { return sel.string ?? "" }
        let ns = pageText as NSString
        let target = sel.string ?? ""
        guard !target.isEmpty else { return target }
        let found = ns.range(of: target)
        guard found.location != NSNotFound else { return target }
        let start = max(0, found.location - radius)
        let end = min(ns.length, found.location + found.length + radius)
        let snippet = ns.substring(with: NSRange(location: start, length: end - start))
        return snippet.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 提取文本（全部页或指定页）。
    public static func extractText(url: URL, pages: [Int]? = nil, password: String? = nil) throws -> [ExtractedText] {
        let doc = try open(url: url, password: password)
        let indices = pages ?? Array(0..<doc.pageCount)
        var result: [ExtractedText] = []
        for i in indices {
            guard let page = doc.page(at: i) else { continue }
            result.append(ExtractedText(pageIndex: i, text: page.string ?? ""))
        }
        return result
    }

    // MARK: - 页面操作（基于文件写到新文件，不修改源文件）

    /// 复制一个页面（保留注释与旋转）。
    public static func copyPage(_ page: PDFPage) -> PDFPage? {
        page.copy() as? PDFPage
    }

    /// 从若干 PDF/图片按给定页面引用构造新文档并写出。
    /// - Parameters:
    ///   - refs: 页面引用序列；.pdf 引用按页取，.image 引用按图片生成页。
    ///   - options: 输出路径等。
    ///   - progress: 0~1 进度
    public static func compose(pages refs: [PDFPageRef], options: MergeOptions,
                               progress: ProgressHandler? = nil) throws {
        guard !refs.isEmpty else { throw PDFEngineError.emptyDocument }
        let outDoc = PDFDocument()
        var openedDocs: [URL: PDFDocument] = [:]
        defer { openedDocs.removeAll() }
        var inserted = 0

        for (idx, ref) in refs.enumerated() {
            let page: PDFPage?
            if ImageSupport.isSupportedImage(ref.source) {
                page = try? PDFPageBuilder.imagePage(url: ref.source)
            } else {
                let doc: PDFDocument
                if let existing = openedDocs[ref.source] {
                    doc = existing
                } else {
                    doc = try open(url: ref.source)
                    openedDocs[ref.source] = doc
                }
                guard ref.pageIndex >= 0, ref.pageIndex < doc.pageCount,
                      let srcPage = doc.page(at: ref.pageIndex) else {
                    throw PDFEngineError.invalidPageIndex(ref.pageIndex)
                }
                page = copyPage(srcPage)
            }
            guard let page else {
                throw PDFEngineError.cannotOpen(ref.source.lastPathComponent)
            }
            if ref.additionalRotation != 0 {
                let total = (page.rotation + ref.additionalRotation) % 360
                page.rotation = ((total % 360) + 360) % 360
            }
            if options.rotation != 0 {
                let total = (page.rotation + options.rotation) % 360
                page.rotation = ((total % 360) + 360) % 360
            }
            outDoc.insert(page, at: inserted)
            inserted += 1
            progress?(Double(idx + 1) / Double(refs.count))
        }

        try write(doc: outDoc, to: options.outputURL, userPassword: options.userPassword, ownerPassword: options.ownerPassword)
    }

    /// 写文档，可选加密（PDFKit 写加密）。
    public static func write(doc: PDFDocument, to url: URL, userPassword: String? = nil, ownerPassword: String? = nil) throws {
        if let userPassword, !userPassword.isEmpty {
            let owner = (ownerPassword?.isEmpty == false) ? ownerPassword! : userPassword
            let ok = doc.write(to: url, withOptions: [
                .userPasswordOption: userPassword,
                .ownerPasswordOption: owner,
            ])
            guard ok else { throw PDFEngineError.writeFailed(url.lastPathComponent) }
        } else {
            guard doc.write(to: url) else { throw PDFEngineError.writeFailed(url.lastPathComponent) }
        }
    }

    // MARK: - 合并

    /// 合并多个输入文件（PDF 或图片），按给定顺序。
    /// - 混合选择 PDF + 图片时，PDF 按页展开，图片各成一页。
    /// - 每个输入文件的页序与内部顺序保持一致。
    public static func merge(inputs: [URL], outputURL: URL, password: String? = nil,
                             progress: ProgressHandler? = nil) throws {
        var refs: [PDFPageRef] = []
        var opened: [URL: PDFDocument] = [:]
        for input in inputs {
            if ImageSupport.isSupportedImage(input) {
                refs.append(PDFPageRef(source: input, pageIndex: 0))
            } else {
                let doc = try open(url: input, password: password)
                opened[input] = doc
                for i in 0..<doc.pageCount {
                    refs.append(PDFPageRef(source: input, pageIndex: i))
                }
            }
        }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL), progress: progress)
    }

    /// 把多个来源按“分组合并”为单个输出（例如多个 PDF 合并后保留各自原始页序）。
    /// 与 merge 相同，但支持为每个输入单独指定页范围。
    public static func mergeGroups(_ groups: [(url: URL, pages: [Int]?)], outputURL: URL,
                                   progress: ProgressHandler? = nil) throws {
        var refs: [PDFPageRef] = []
        for g in groups {
            if ImageSupport.isSupportedImage(g.url) {
                refs.append(PDFPageRef(source: g.url, pageIndex: 0))
            } else {
                let doc = try open(url: g.url)
                let pages = g.pages ?? Array(0..<doc.pageCount)
                for p in pages { refs.append(PDFPageRef(source: g.url, pageIndex: p)) }
            }
        }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL), progress: progress)
    }

    // MARK: - 拆分

    /// 拆分选项：按模式自动命名输出文件。
    public struct SplitOptions: Sendable {
        public enum Mode: Sendable {
            /// 每页拆成一个文件
            case eachPage
            /// 每 N 页一个文件
            case everyN(Int)
            /// 指定页范围组（例如 [[0,1],[2,3,4]]；“1-3,5”这类文本由调用方转为数组）
            case ranges([[Int]])
            /// 指定分界点（页索引，从这些索引开始新文件）：例如 [0, 3, 5] 表示 0-2、3-4、5...
            case boundaries([Int])
        }
        public var mode: Mode
        public var outputDirectory: URL
        public var fileNamePrefix: String

        public init(mode: Mode, outputDirectory: URL, fileNamePrefix: String = "split") {
            self.mode = mode
            self.outputDirectory = outputDirectory
            self.fileNamePrefix = fileNamePrefix
        }
    }

    public static func split(url: URL, options: SplitOptions, password: String? = nil) throws -> [URL] {
        let doc = try open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        var groups: [[Int]] = []
        switch options.mode {
        case .eachPage:
            groups = (0..<total).map { [$0] }
        case .everyN(let n):
            let step = max(1, n)
            var start = 0
            while start < total {
                let end = min(total, start + step)
                groups.append(Array(start..<end))
                start = end
            }
        case .ranges(let ranges):
            groups = ranges.map { $0.filter { $0 >= 0 && $0 < total } }.filter { !$0.isEmpty }
        case .boundaries(let bounds):
            let sorted = Array(Set(bounds.filter { $0 >= 0 && $0 < total })).sorted()
            var starts = sorted
            if starts.first != 0 { starts.insert(0, at: 0) }
            for (i, s) in starts.enumerated() {
                let e = i + 1 < starts.count ? starts[i + 1] : total
                groups.append(Array(s..<e))
            }
        }
        guard !groups.isEmpty else { throw PDFEngineError.invalidSelection("没有可拆分的页面") }

        try FileManager.default.createDirectory(at: options.outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for (gi, pages) in groups.enumerated() {
            let name: String
            if pages.count == 1 {
                name = "\(options.fileNamePrefix)-\(String(format: "%03d", pages[0] + 1)).pdf"
            } else {
                name = "\(options.fileNamePrefix)-\(String(format: "%03d", gi + 1))_p\(pages[0] + 1)-\(pages.last! + 1).pdf"
            }
            let outURL = options.outputDirectory.appendingPathComponent(name)
            let refs = pages.map { PDFPageRef(source: url, pageIndex: $0) }
            try compose(pages: refs, options: MergeOptions(outputURL: outURL))
            outputs.append(outURL)
        }
        return outputs
    }

    // MARK: - 删页 / 旋转 / 提取 / 重排

    public static func deletePages(url: URL, pageIndices: [Int], outputURL: URL) throws {
        let doc = try open(url: url)
        let total = doc.pageCount
        let remove = Set(pageIndices)
        let keep = (0..<total).filter { !remove.contains($0) }
        guard !keep.isEmpty else { throw PDFEngineError.invalidSelection("不能删除所有页面") }
        let refs = keep.map { PDFPageRef(source: url, pageIndex: $0) }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    public static func rotatePages(url: URL, pageIndices: [Int], rotation: Int, outputURL: URL) throws {
        let doc = try open(url: url)
        let total = doc.pageCount
        let targets = pageIndices.isEmpty ? Array(0..<total) : pageIndices
        let targetSet = Set(targets)
        guard targets.allSatisfy({ $0 >= 0 && $0 < total }) else {
            throw PDFEngineError.invalidSelection("旋转页码超出范围")
        }
        let refs = (0..<total).map { i in
            PDFPageRef(source: url, pageIndex: i, additionalRotation: targetSet.contains(i) ? rotation : 0)
        }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    /// 提取指定页到新文档。
    public static func extractPages(url: URL, pageIndices: [Int], outputURL: URL) throws {
        let doc = try open(url: url)
        let total = doc.pageCount
        let valid = pageIndices.filter { $0 >= 0 && $0 < total }
        guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
        let refs = valid.map { PDFPageRef(source: url, pageIndex: $0) }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    /// 重排页面（输出新的页序；可配合旋转）。
    public static func reorder(url: URL, newOrder: [Int], outputURL: URL, rotationPerPage: [Int: Int] = [:]) throws {
        let doc = try open(url: url)
        let total = doc.pageCount
        guard newOrder.count == total, Set(newOrder) == Set(0..<total) else {
            throw PDFEngineError.invalidSelection("新页序必须是 0..\(total - 1) 的排列")
        }
        let refs = newOrder.map { PDFPageRef(source: url, pageIndex: $0, additionalRotation: rotationPerPage[$0] ?? 0) }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    // MARK: - 导出图片

    /// 单页导出（返回结果）。
    public static func exportPageImage(page: PDFPage, pageIndex: Int, options: ExportImageOptions,
                                       prefix: String? = nil) throws -> ExportedImage {
        guard let cg = Rasterizer.render(page: page, dpi: options.dpi, transparent: options.transparentBackground,
                                         grayscale: options.grayscale) else {
            throw PDFEngineError.writeFailed("页面 \(pageIndex + 1) 栅格化失败")
        }
        guard let data = Rasterizer.encode(cg, format: options.format, jpegQuality: options.jpegQuality) else {
            throw PDFEngineError.writeFailed("页面 \(pageIndex + 1) 编码失败")
        }
        let base = (options.fileNamePrefix ?? prefix ?? "page")
        let name = "\(base)-\(String(format: "%03d", pageIndex + 1)).\(options.format.fileExtension)"
        let url = options.outputDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return ExportedImage(pageIndex: pageIndex, url: url, pixelWidth: cg.width, pixelHeight: cg.height,
                             byteSize: Int64(data.count))
    }

    /// 批量导出图片到目录（多页 -> 多张）。
    public static func exportImages(url: URL, options: ExportImageOptions, password: String? = nil,
                                    progress: ProgressHandler? = nil) throws -> [ExportedImage] {
        let doc = try open(url: url, password: password)
        let indices = options.pageIndices ?? Array(0..<doc.pageCount)
        guard !indices.isEmpty else { throw PDFEngineError.emptyDocument }
        try FileManager.default.createDirectory(at: options.outputDirectory, withIntermediateDirectories: true)
        var results: [ExportedImage] = []
        for (i, idx) in indices.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            results.append(try exportPageImage(page: page, pageIndex: idx, options: options))
            progress?(Double(i + 1) / Double(indices.count))
        }
        return results
    }
}
