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
        // 兼容两种存储形态：元数据写入时用 [String]，部分 PDF 用逗号分隔 String。
        let keywordsRaw: String
        if let arr = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String] {
            keywordsRaw = arr.joined(separator: ", ")
        } else {
            keywordsRaw = (attrs[PDFDocumentAttribute.keywordsAttribute] as? String) ?? ""
        }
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
    /// 同一页多处命中时按出现顺序编号 `occurrenceIndex`，并给出对应位置的独立 bounds 与摘要。
    public static func search(in doc: PDFDocument, query: String, maxResults: Int = 2000) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let selections = doc.findString(trimmed, withOptions: [.caseInsensitive])
        var hits: [SearchHit] = []
        var occurrenceByPage: [Int: Int] = [:]
        for sel in selections {
            guard hits.count < maxResults else { break }
            guard let page = sel.pages.first else { continue }
            let pageIndex = doc.index(for: page)
            let occurrence = occurrenceByPage[pageIndex, default: 0]
            occurrenceByPage[pageIndex] = occurrence + 1
            let bounds = selectionParts(for: sel, on: page).map { $0.bounds(for: page) }
            let snippet = contextSnippet(in: page, around: sel, occurrence: occurrence)
            let selString = sel.string ?? trimmed
            let range = matchRange(of: sel, in: page, occurrence: occurrence, fallback: selString)
            let utf16Length = range.location == NSNotFound ? (selString as NSString).length : range.length
            hits.append(SearchHit(pageIndex: pageIndex,
                                  characterOffset: range.location == NSNotFound ? 0 : range.location,
                                  length: selString.count, snippet: snippet, bounds: bounds,
                                  occurrenceIndex: occurrence, utf16Length: utf16Length,
                                  matchedText: selString))
        }
        return hits
    }

    /// 把 PDFSelection 拆成逐行的子选区（跨行命中时 bounds 更精确）。
    private static func selectionParts(for sel: PDFSelection, on page: PDFPage) -> [PDFSelection] {
        let lineSelections = sel.selectionsByLine()
        if !lineSelections.isEmpty {
            return lineSelections
        }
        return [sel]
    }

    /// 在页面文本中定位第 occurrence 次命中（UTF-16 NSRange），返回 NSNotFound 表示未定位。
    private static func matchRange(of sel: PDFSelection, in page: PDFPage, occurrence: Int, fallback: String) -> NSRange {
        guard let pageText = page.string as NSString? else { return NSRange(location: NSNotFound, length: 0) }
        var searchRange = NSRange(location: 0, length: pageText.length)
        var found = NSRange(location: NSNotFound, length: 0)
        let target = sel.string ?? fallback
        guard !target.isEmpty else { return found }
        for i in 0...max(0, occurrence) {
            let r = pageText.range(of: target, options: [.caseInsensitive], range: searchRange)
            if r.location == NSNotFound { break }
            found = r
            let nextLoc = r.location + max(1, r.length)
            guard nextLoc <= pageText.length else { break }
            searchRange = NSRange(location: nextLoc, length: pageText.length - nextLoc)
            if i == occurrence { break }
        }
        return found
    }

    /// 由 SearchHit 在单页上构造 PDFSelection（O(1)，不重跑整本 findString）。
    public static func selection(for hit: SearchHit, in doc: PDFDocument) -> PDFSelection? {
        guard let page = doc.page(at: hit.pageIndex) else { return nil }
        let len = hit.utf16Length > 0 ? hit.utf16Length : max(1, hit.length)
        if hit.characterOffset >= 0 {
            if let sel = page.selection(for: NSRange(location: hit.characterOffset, length: len)),
               let s = sel.string, !s.isEmpty {
                return sel
            }
        }
        // 兜底：在本页文本内按命中序号重新定位一次（不触碰其它页）
        if let pageText = page.string as NSString? {
            var searchRange = NSRange(location: 0, length: pageText.length)
            var found = NSRange(location: NSNotFound, length: 0)
            let target = hit.matchedText
            guard !target.isEmpty else { return nil }
            for i in 0...max(0, hit.occurrenceIndex) {
                let r = pageText.range(of: target, options: [.caseInsensitive], range: searchRange)
                if r.location == NSNotFound { break }
                found = r
                let next = r.location + max(1, r.length)
                guard next <= pageText.length else { break }
                searchRange = NSRange(location: next, length: pageText.length - next)
                if i == hit.occurrenceIndex { break }
            }
            if found.location != NSNotFound {
                return page.selection(for: found)
            }
        }
        return nil
    }

    private static func contextSnippet(in page: PDFPage, around sel: PDFSelection, occurrence: Int, radius: Int = 30) -> String {
        guard let pageText = page.string else { return sel.string ?? "" }
        let ns = pageText as NSString
        let target = sel.string ?? ""
        guard !target.isEmpty else { return target }
        var searchRange = NSRange(location: 0, length: ns.length)
        var found = NSRange(location: NSNotFound, length: 0)
        for i in 0...max(0, occurrence) {
            let r = ns.range(of: target, options: [.caseInsensitive], range: searchRange)
            if r.location == NSNotFound { break }
            found = r
            let nextLoc = r.location + max(1, r.length)
            guard nextLoc <= ns.length else { break }
            searchRange = NSRange(location: nextLoc, length: ns.length - nextLoc)
            if i == occurrence { break }
        }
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

    // MARK: - 页码范围解析

    /// 解析形如 `"1-3,5"` 的页码范围文本为 0-based 页索引分组。
    /// - 校验：起止必须 ≥ 1、且 `end >= start`；逆序（如 `5-3`）或非法区间抛出 `invalidSelection`，
    ///   绝不触发 Swift Range 致命错误。UI 与 CLI 共用此函数。
    public static func parsePageRanges(_ text: String) throws -> [[Int]] {
        var groups: [[Int]] = []
        for part in text.split(whereSeparator: { ",，;；".contains($0) }) {
            let s = part.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { continue }
            if s.contains("-") {
                let comps = s.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
                guard comps.count == 2, let start = Int(comps[0]), let end = Int(comps[1]) else {
                    throw PDFEngineError.invalidSelection("页码范围格式无效：\(s)")
                }
                guard start >= 1, end >= 1 else {
                    throw PDFEngineError.invalidSelection("页码必须从 1 开始：\(s)")
                }
                guard end >= start else {
                    throw PDFEngineError.invalidSelection("页码范围无效：\(s)（起始页不能大于结束页）")
                }
                groups.append(Array(start...end).map { $0 - 1 })
            } else {
                guard let n = Int(s), n >= 1 else {
                    throw PDFEngineError.invalidSelection("页码无效：\(s)")
                }
                groups.append([n - 1])
            }
        }
        guard !groups.isEmpty else {
            throw PDFEngineError.invalidSelection("未输入有效的页码范围")
        }
        return groups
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
                let frameIndex: Int? = ImageSupport.isMultiPageTiff(ref.source) ? ref.pageIndex : nil
                page = try? PDFPageBuilder.imagePage(url: ref.source, frameIndex: frameIndex)
            } else {
                let doc: PDFDocument
                if let existing = openedDocs[ref.source] {
                    doc = existing
                } else {
                    // 使用引用的密码（或 options 里附带的密码）解锁加密源文档
                    doc = try open(url: ref.source, password: ref.password)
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
        for input in inputs {
            if ImageSupport.isSupportedImage(input) {
                let count = max(1, ImageSupport.pageCount(of: input))
                for i in 0..<count {
                    refs.append(PDFPageRef(source: input, pageIndex: i))
                }
            } else {
                let doc = try open(url: input, password: password)
                for i in 0..<doc.pageCount {
                    refs.append(PDFPageRef(source: input, pageIndex: i, password: password))
                }
            }
        }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL), progress: progress)
    }

    /// 把多个来源按“分组合并”为单个输出（例如多个 PDF 合并后保留各自原始页序）。
    /// 与 merge 相同，但支持为每个输入单独指定页范围。
    public static func mergeGroups(_ groups: [(url: URL, pages: [Int]?)], outputURL: URL,
                                   password: String? = nil, progress: ProgressHandler? = nil) throws {
        var refs: [PDFPageRef] = []
        for g in groups {
            if ImageSupport.isSupportedImage(g.url) {
                let count = max(1, ImageSupport.pageCount(of: g.url))
                let pages = g.pages ?? Array(0..<count)
                for p in pages { refs.append(PDFPageRef(source: g.url, pageIndex: p)) }
            } else {
                let doc = try open(url: g.url, password: password)
                let pages = g.pages ?? Array(0..<doc.pageCount)
                for p in pages { refs.append(PDFPageRef(source: g.url, pageIndex: p, password: password)) }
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
            let baseName: String
            if pages.count == 1 {
                baseName = "\(options.fileNamePrefix)-\(String(format: "%03d", pages[0] + 1))"
            } else {
                baseName = "\(options.fileNamePrefix)-\(String(format: "%03d", gi + 1))_p\(pages[0] + 1)-\(pages.last! + 1)"
            }
            // 防重名：已存在同名文件则追加 -2、-3 …，不覆盖旧文件
            let outURL = uniqueFileURL(directory: options.outputDirectory, baseName: baseName, ext: "pdf")
            let refs = pages.map { PDFPageRef(source: url, pageIndex: $0, password: password) }
            try compose(pages: refs, options: MergeOptions(outputURL: outURL))
            outputs.append(outURL)
        }
        return outputs
    }

    /// 在目录内生成不冲突的文件 URL（base.ext → base-2.ext → base-3.ext …）。
    public static func uniqueFileURL(directory: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent("\(baseName).\(ext)")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(n).\(ext)")
            n += 1
        }
        return candidate
    }

    // MARK: - 删页 / 旋转 / 提取 / 重排

    public static func deletePages(url: URL, pageIndices: [Int], outputURL: URL, password: String? = nil) throws {
        let doc = try open(url: url, password: password)
        let total = doc.pageCount
        let remove = Set(pageIndices)
        let keep = (0..<total).filter { !remove.contains($0) }
        guard !keep.isEmpty else { throw PDFEngineError.invalidSelection("不能删除所有页面") }
        let refs = keep.map { PDFPageRef(source: url, pageIndex: $0, password: password) }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    public static func rotatePages(url: URL, pageIndices: [Int], rotation: Int, outputURL: URL, password: String? = nil) throws {
        let doc = try open(url: url, password: password)
        let total = doc.pageCount
        let targets = pageIndices.isEmpty ? Array(0..<total) : pageIndices
        let targetSet = Set(targets)
        guard targets.allSatisfy({ $0 >= 0 && $0 < total }) else {
            throw PDFEngineError.invalidSelection("旋转页码超出范围")
        }
        let refs = (0..<total).map { i in
            PDFPageRef(source: url, pageIndex: i, additionalRotation: targetSet.contains(i) ? rotation : 0, password: password)
        }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    /// 在指定位置插入外部文件（PDF 或图片）的页面。
    /// - Parameters:
    ///   - baseURL: 当前文档路径
    ///   - insertIndex: 插入位置（0-based；等于当前页数时追加到末尾）
    ///   - sources: 要插入的 PDF / 图片路径，按顺序展开放入
    ///   - password: 当前文档密码
    public static func insertPages(baseURL: URL, insertIndex: Int, sources: [URL],
                                   outputURL: URL, password: String? = nil,
                                   progress: ProgressHandler? = nil) throws {
        guard !sources.isEmpty else { throw PDFEngineError.emptyDocument }
        let baseDoc = try open(url: baseURL, password: password)
        let total = baseDoc.pageCount
        let pos = min(max(0, insertIndex), total)

        var refs: [PDFPageRef] = (0..<total).map {
            PDFPageRef(source: baseURL, pageIndex: $0, password: password)
        }
        var incoming: [PDFPageRef] = []
        for source in sources {
            if ImageSupport.isSupportedImage(source) {
                let count = max(1, ImageSupport.pageCount(of: source))
                for i in 0..<count {
                    incoming.append(PDFPageRef(source: source, pageIndex: i))
                }
            } else {
                let srcDoc = try open(url: source)
                for i in 0..<srcDoc.pageCount {
                    incoming.append(PDFPageRef(source: source, pageIndex: i))
                }
            }
        }
        guard !incoming.isEmpty else { throw PDFEngineError.emptyDocument }
        refs.insert(contentsOf: incoming, at: pos)
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL), progress: progress)
    }

    /// 提取指定页到新文档。
    public static func extractPages(url: URL, pageIndices: [Int], outputURL: URL, password: String? = nil) throws {
        let doc = try open(url: url, password: password)
        let total = doc.pageCount
        let valid = pageIndices.filter { $0 >= 0 && $0 < total }
        guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
        let refs = valid.map { PDFPageRef(source: url, pageIndex: $0, password: password) }
        try compose(pages: refs, options: MergeOptions(outputURL: outputURL))
    }

    /// 计算把若干页（`moving`）移动到插入槽位 `insertSlot`（`0...totalCount`）后的新页序。
    public static func reorderedOrder(totalCount: Int, moving: [Int], insertSlot: Int) -> [Int] {
        guard totalCount > 0 else { return [] }
        let validMoving = Array(Set(moving.filter { $0 >= 0 && $0 < totalCount })).sorted()
        guard !validMoving.isEmpty else { return Array(0..<totalCount) }
        let clampedSlot = min(max(0, insertSlot), totalCount)
        let movingSet = Set(validMoving)
        var remaining = (0..<totalCount).filter { !movingSet.contains($0) }
        let removedBeforeSlot = validMoving.filter { $0 < clampedSlot }.count
        let adjustedIndex = min(max(0, clampedSlot - removedBeforeSlot), remaining.count)
        remaining.insert(contentsOf: validMoving, at: adjustedIndex)
        return remaining
    }

    /// 批量重排页面（支持将单页或多页同时移动到目标插入槽位）。
    public static func reorderMultiple(url: URL, moving: [Int], insertSlot: Int, outputURL: URL,
                                       password: String? = nil) throws {
        let doc = try open(url: url, password: password)
        let newOrder = reorderedOrder(totalCount: doc.pageCount, moving: moving, insertSlot: insertSlot)
        try reorder(url: url, newOrder: newOrder, outputURL: outputURL, password: password)
    }

    /// 为拖出提取的 PDF 生成清晰且文件系统安全的文件名（如 `合同-第2页.pdf`、`合同-第1,3-5页.pdf`）。
    public static func suggestedExtractFileName(baseName: String, pageIndices: [Int]) -> String {
        let sanitizedBase = baseName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = sanitizedBase.isEmpty ? "提取页面" : sanitizedBase
        let sorted = Array(Set(pageIndices.filter { $0 >= 0 })).sorted()
        guard !sorted.isEmpty else { return "\(prefix)-提取.pdf" }
        if sorted.count == 1 {
            return "\(prefix)-第\(sorted[0] + 1)页.pdf"
        }
        // 把连续页码合并成区间（如 [0,1,2,4] -> "1-3,5"）
        var segments: [String] = []
        var start = sorted[0]
        var end = sorted[0]
        for idx in sorted.dropFirst() {
            if idx == end + 1 {
                end = idx
            } else {
                segments.append(start == end ? "\(start + 1)" : "\(start + 1)-\(end + 1)")
                start = idx
                end = idx
            }
        }
        segments.append(start == end ? "\(start + 1)" : "\(start + 1)-\(end + 1)")
        let joined = segments.joined(separator: ",")
        if joined.count <= 24 {
            return "\(prefix)-第\(joined)页.pdf"
        }
        return "\(prefix)-提取\(sorted.count)页.pdf"
    }

    /// 重排页面（输出新的页序；可配合旋转）。
    public static func reorder(url: URL, newOrder: [Int], outputURL: URL, rotationPerPage: [Int: Int] = [:],
                               password: String? = nil) throws {
        let doc = try open(url: url, password: password)
        let total = doc.pageCount
        guard newOrder.count == total, Set(newOrder) == Set(0..<total) else {
            throw PDFEngineError.invalidSelection("新页序必须是 0..\(total - 1) 的排列")
        }
        let refs = newOrder.map { PDFPageRef(source: url, pageIndex: $0, additionalRotation: rotationPerPage[$0] ?? 0, password: password) }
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
        let baseName = "\(base)-\(String(format: "%03d", pageIndex + 1))"
        // 逐文件防重名：已存在同名图片时自动追加 -2、-3 …，绝不覆盖旧文件
        let url = uniqueFileURL(directory: options.outputDirectory, baseName: baseName, ext: options.format.fileExtension)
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
