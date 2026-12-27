// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import CoreImage
import PDFConvertKit
import PDFOCRKit

// MARK: - 修复 PDF

/// PDF 修复：重建交叉引用表 / 清理损坏尾部 / 重写文档结构。
public enum PDFRepairService {

    public struct RepairResult: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        public var method: String
        public var note: String
    }

    /// 修复损坏或异常的 PDF。
    /// 策略顺序：
    /// 1) 原文件可正常打开：逐页重写到新文档（清理异常结构）；
    /// 2) 原文件无法打开：扫描对象重建经典 xref 表，再转为新文档；
    /// 3) 仍失败：抛出错误并说明损坏严重。
    public static func repair(url: URL, outputURL: URL, password: String? = nil,
                              progress: ProgressHandler? = nil) throws -> RepairResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }

        // 方式 1：原文件可读取（无需把整文件先读进内存）
        if let doc = PDFDocument(url: url), doc.pageCount > 0 {
            // 加密文档必须先解锁：未解锁直接复制页面会产出内容全空的锁定空壳
            if doc.isLocked {
                guard let password, !password.isEmpty else {
                    throw PDFEngineError.passwordRequired
                }
                guard doc.unlock(withPassword: password) else {
                    throw PDFEngineError.wrongPassword
                }
            }
            if try rewritePagesViaPDFKit(doc: doc, to: outputURL, progress: progress) {
                return RepairResult(outputURL: outputURL, pageCount: doc.pageCount,
                                    method: "重写文档结构", note: "原文件可读取，已重建为干净的标准 PDF")
            }
        }

        // 方式 2：重建 xref 表（仅在方式 1 失败时读取原始字节）
        let data = try Data(contentsOf: url)
        if let rebuilt = PDFRepairService.rebuildClassicXRef(from: data) {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-repair-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try rebuilt.write(to: tmp)
            if let cg = CGPDFDocument(tmp as CFURL), cg.numberOfPages > 0 {
                if cg.isEncrypted && !cg.isUnlocked {
                    guard let password, !password.isEmpty else {
                        throw PDFEngineError.passwordRequired
                    }
                    guard cg.unlockWithPassword(password) else {
                        throw PDFEngineError.wrongPassword
                    }
                }
                let count = cg.numberOfPages
                try rewritePagesViaCG(cgDoc: cg, to: outputURL, progress: progress)
                return RepairResult(outputURL: outputURL, pageCount: count,
                                    method: "重建交叉引用表", note: "已扫描对象重建 xref 表并恢复 \(count) 页")
            }
        }

        throw PDFEngineError.cannotOpen("\(url.lastPathComponent)（文件结构损坏严重，无法自动修复）")
    }

    // MARK: - 重写实现

    private static func rewritePagesViaPDFKit(doc: PDFDocument, to url: URL, progress: ProgressHandler?) throws -> Bool {
        let fresh = PDFDocument()
        let total = doc.pageCount
        for i in 0..<total {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            fresh.insert(page, at: fresh.pageCount)
            progress?(Double(i + 1) / Double(max(1, total)))
        }
        guard fresh.pageCount > 0 else { return false }
        return fresh.write(to: url)
    }

    private static func rewritePagesViaCG(cgDoc: CGPDFDocument, to url: URL, progress: ProgressHandler?) throws {
        let total = cgDoc.numberOfPages
        guard let first = cgDoc.page(at: 1) else { throw PDFEngineError.emptyDocument }
        // 按显示尺寸（已考虑 /Rotate 旋转）建立页面框，并用 CGPDFPageRenderer 绘制以保留旋转角
        var box = CGRect(origin: .zero, size: CGPDFPageRenderer.displaySize(of: first))
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed(url.lastPathComponent)
        }
        for i in 1...total {
            guard let page = cgDoc.page(at: i) else { continue }
            let disp = CGPDFPageRenderer.displaySize(of: page)
            var b = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &b, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            CGPDFPageRenderer.drawPage(page, in: CGRect(origin: .zero, size: disp), context: ctx)
            ctx.endPDFPage()
            progress?(Double(i) / Double(total))
        }
        ctx.closePDF()
    }

    // MARK: - 重建 xref 表（纯字节扫描）

    /// 扫描所有 `N G obj ... endobj` 对象，重建经典 xref 表并补全 trailer。
    public static func rebuildClassicXRef(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n > 16, data.range(of: Data("%PDF-".utf8)) != nil else { return nil }

        var offsets: [Int: Int] = [:]
        var i = 0
        while i < n {
            if bytes[i] >= 48 && bytes[i] <= 57 {
                // 对象号必须是行首或空白之后，避免误匹配流内容
                let prevOK = i == 0 || bytes[i - 1] == 10 || bytes[i - 1] == 13 || bytes[i - 1] == 32
                var j = i
                while j < n && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
                if prevOK {
                    let numStart = i, numEnd = j
                    var k = j
                    while k < n && isWhite(bytes[k]) { k += 1 }
                    let genStart = k
                    while k < n && bytes[k] >= 48 && bytes[k] <= 57 { k += 1 }
                    if k > genStart {
                        var m = k
                        while m < n && isWhite(bytes[m]) { m += 1 }
                        if m + 3 <= n && bytes[m] == 111 && bytes[m + 1] == 98 && bytes[m + 2] == 106 {
                            let after = m + 3
                            if after >= n || isWhite(bytes[after]) || bytes[after] == 60
                                || bytes[after] == 91 || bytes[after] == 40 {
                                if let num = Int(String(decoding: bytes[numStart..<numEnd], as: UTF8.self)), num > 0 {
                                    offsets[num] = numStart
                                }
                                i = m + 3
                                continue
                            }
                        }
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        guard !offsets.isEmpty, let maxObj = offsets.keys.max(), maxObj > 0, maxObj < 5_000_000 else { return nil }

        // 定位 Catalog / Info（只看对象自身到 endobj 之间的内容，避免跨对象误判）
        var catalogNum: Int?
        var infoNum: Int?
        for (num, off) in offsets.sorted(by: { $0.value < $1.value }) {
            let bodyEnd = min(n, nextEndObjOffset(from: off, bytes: bytes) ?? min(n, off + 4000))
            let chunk = String(decoding: bytes[off..<bodyEnd], as: UTF8.self)
            if catalogNum == nil && (chunk.contains("/Type /Catalog") || chunk.contains("/Type/Catalog")) { catalogNum = num }
            if infoNum == nil && (chunk.contains("/Type /Info") || chunk.contains("/Type/Info")) { infoNum = num }
        }
        guard let root = catalogNum else { return nil }

        // 组装新文件：复用原始对象字节
        var out = Data("%PDF-1.4\n".utf8)
        var newOffsets: [Int: Int] = [:]
        let endObjMarker: [UInt8] = Array("endobj".utf8)
        for num in 1...maxObj {
            guard let oldOff = offsets[num] else { continue }
            guard let e = nextEndObjOffset(from: oldOff, bytes: bytes), e > oldOff else { continue }
            // 若对象内部有流（stream...endstream），确保 endobj 在流之后：继续向后找第一个位于 endstream 之后的 endobj
            let end = endAfterStreamIfNeeded(start: oldOff, firstEndObj: e, bytes: bytes, markers: endObjMarker)
            newOffsets[num] = out.count
            out.append(contentsOf: bytes[oldOff..<end])
            out.append(10)
        }
        let xrefOffset = out.count
        var xref = "xref\n0 \(maxObj + 1)\n"
        xref += "0000000000 65535 f \n"
        for num in 1...maxObj {
            if let off = newOffsets[num] {
                xref += String(format: "%010d 00000 n \n", off)
            } else {
                xref += "0000000000 65535 f \n"
            }
        }
        var trailer = "trailer\n<< /Size \(maxObj + 1) /Root \(root) 0 R"
        if let infoNum { trailer += " /Info \(infoNum) 0 R" }
        trailer += " >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        out.append(Data(xref.utf8))
        out.append(Data(trailer.utf8))
        return out
    }

    private static func isWhite(_ b: UInt8) -> Bool {
        b == 32 || b == 9 || b == 10 || b == 13
    }

    /// 从对象起点向后找第一个 `endobj` 的结束位置。
    private static func nextEndObjOffset(from start: Int, bytes: [UInt8]) -> Int? {
        let marker: [UInt8] = Array("endobj".utf8)
        var p = start
        let n = bytes.count
        while p + marker.count <= n {
            if bytes[p] == marker[0], bytes[p + 1] == marker[1], bytes[p + 2] == marker[2],
               bytes[p + 3] == marker[3], bytes[p + 4] == marker[4], bytes[p + 5] == marker[5] {
                return p + marker.count
            }
            p += 1
        }
        return nil
    }

    /// 若对象包含 `stream`，跳过流数据，返回流之后第一个 `endobj` 的结束位置。
    private static func endAfterStreamIfNeeded(start: Int, firstEndObj: Int, bytes: [UInt8], markers: [UInt8]) -> Int {
        let streamMarker: [UInt8] = Array("stream".utf8)
        let endStreamMarker: [UInt8] = Array("endstream".utf8)
        let n = bytes.count
        // 先在 firstEndObj 之前找 "stream"
        var p = start
        var streamStart: Int?
        while p + streamMarker.count <= min(n, firstEndObj) {
            if bytes[p] == streamMarker[0], bytes[p + 1] == streamMarker[1], bytes[p + 2] == streamMarker[2],
               bytes[p + 3] == streamMarker[3], bytes[p + 4] == streamMarker[4], bytes[p + 5] == streamMarker[5],
               // "stream" 不是 "endstream" 的一部分
               (p == start || bytes[p - 1] != 101) {
                streamStart = p + streamMarker.count
                break
            }
            p += 1
        }
        guard let sStart = streamStart else { return firstEndObj }
        // 找 endstream
        var q = sStart
        while q + endStreamMarker.count <= n {
            if bytes[q] == endStreamMarker[0], bytes[q + 1] == endStreamMarker[1],
               bytes[q + 2] == endStreamMarker[2], bytes[q + 3] == endStreamMarker[3],
               bytes[q + 4] == endStreamMarker[4], bytes[q + 5] == endStreamMarker[5],
               bytes[q + 6] == endStreamMarker[6], bytes[q + 7] == endStreamMarker[7],
               bytes[q + 8] == endStreamMarker[8] {
                // endstream 之后找 endobj
                if let e = nextEndObjOffset(from: q + endStreamMarker.count, bytes: bytes) {
                    // 只接受紧随其后的（中间无新对象）
                    let between = String(decoding: bytes[(q + endStreamMarker.count)..<e], as: UTF8.self)
                    if !between.contains(" obj") { return e }
                }
                return firstEndObj
            }
            q += 1
        }
        return firstEndObj
    }
}

// MARK: - 元数据编辑

/// 文档属性（元数据）编辑。
public enum MetadataService {

    public struct DocumentMetadata: Sendable, Equatable, Codable {
        public var title: String
        public var author: String
        public var subject: String
        public var keywords: [String]
        public var creator: String
        public var producer: String
        /// 创建日期（nil 表示保持现有值不修改；设置后写入）。
        public var creationDate: Date?
        /// 修改日期（nil 表示保持现有值不修改；设置后写入）。
        public var modificationDate: Date?

        public init(title: String = "", author: String = "", subject: String = "",
                    keywords: [String] = [], creator: String = "", producer: String = "",
                    creationDate: Date? = nil, modificationDate: Date? = nil) {
            self.title = title
            self.author = author
            self.subject = subject
            self.keywords = keywords
            self.creator = creator
            self.producer = producer
            self.creationDate = creationDate
            self.modificationDate = modificationDate
        }
    }

    /// 写入元数据时可能影响文档结构的提示。
    public struct WriteWarning: Sendable, Equatable {
        public var message: String
        public var hadBookmarks: Bool
        public init(message: String, hadBookmarks: Bool = false) {
            self.message = message
            self.hadBookmarks = hadBookmarks
        }
    }

    /// 读取当前文档的元数据。
    public static func read(from url: URL, password: String? = nil) throws -> DocumentMetadata {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let attrs = doc.documentAttributes ?? [:]
        let kwRaw: String
        if let arr = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String] {
            kwRaw = arr.joined(separator: ", ")
        } else {
            kwRaw = attrs[PDFDocumentAttribute.keywordsAttribute] as? String ?? ""
        }
        let keywords = kwRaw.split(whereSeparator: { ",;，；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return DocumentMetadata(
            title: attrs[PDFDocumentAttribute.titleAttribute] as? String ?? "",
            author: attrs[PDFDocumentAttribute.authorAttribute] as? String ?? "",
            subject: attrs[PDFDocumentAttribute.subjectAttribute] as? String ?? "",
            keywords: keywords,
            creator: attrs[PDFDocumentAttribute.creatorAttribute] as? String ?? "",
            producer: attrs[PDFDocumentAttribute.producerAttribute] as? String ?? "",
            creationDate: attrs[PDFDocumentAttribute.creationDateAttribute] as? Date,
            modificationDate: attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date
        )
    }

    /// 检测文档是否含书签。
    public static func hasBookmarks(url: URL, password: String? = nil) -> Bool {
        guard let doc = try? PDFDocumentService.open(url: url, password: password) else { return false }
        return doc.outlineRoot != nil
    }

    /// 写入元数据（空字符串会清空该字段）。含书签的文档会自动用 CGPDFContext 重建并回填书签，
    /// 返回需要提示给用户的警告（书签已自动保留；若原文档含批注/表单，重建时可能丢失交互外观）。
    @discardableResult
    public static func write(_ metadata: DocumentMetadata, to url: URL, outputURL: URL,
                             password: String? = nil, preserveBookmarks: Bool = true) throws -> [WriteWarning] {
        let doc = try PDFDocumentService.open(url: url, password: password)
        var attrs = doc.documentAttributes ?? [:]
        setOrRemove(&attrs, key: PDFDocumentAttribute.titleAttribute, value: metadata.title)
        setOrRemove(&attrs, key: PDFDocumentAttribute.authorAttribute, value: metadata.author)
        setOrRemove(&attrs, key: PDFDocumentAttribute.subjectAttribute, value: metadata.subject)
        setOrRemove(&attrs, key: PDFDocumentAttribute.creatorAttribute, value: metadata.creator)
        setOrRemove(&attrs, key: PDFDocumentAttribute.producerAttribute, value: metadata.producer)
        if metadata.keywords.isEmpty {
            attrs.removeValue(forKey: PDFDocumentAttribute.keywordsAttribute)
        } else {
            attrs[PDFDocumentAttribute.keywordsAttribute] = metadata.keywords
        }
        if let d = metadata.creationDate { attrs[PDFDocumentAttribute.creationDateAttribute] = d }
        if let d = metadata.modificationDate { attrs[PDFDocumentAttribute.modificationDateAttribute] = d }
        doc.documentAttributes = attrs

        let bookmarks = preserveBookmarks ? DocumentEnhancement.readBookmarks(from: doc) : []
        if bookmarks.isEmpty {
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
            return []
        }
        // 含书签：先用 PDFKit 写元数据到临时文件，再用 CGPDFContext 重建并回填书签 + Info 元数据
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-meta-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard doc.write(to: tmp) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        var effective = metadata
        if effective.creationDate == nil {
            effective.creationDate = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date
        }
        if effective.modificationDate == nil {
            effective.modificationDate = attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date
        }
        let hadAnnotations = doc.pageCount > 0 && (0..<doc.pageCount).contains { (doc.page(at: $0)?.annotations.isEmpty == false) }
        try rewriteWithOutlineAndMetadata(source: tmp, bookmarks: bookmarks, output: outputURL, metadata: effective)
        var msg = "文档包含书签，已自动保留书签。"
        if hadAnnotations { msg += "注意：原文档含批注/表单，重建页面可能丢失其交互外观。" }
        return [WriteWarning(message: msg, hadBookmarks: true)]
    }

    /// 使用 CGPDFContext 的 documentInfo 写元数据，同时通过 CGPDFContextSetOutline 保留书签。
    private static func rewriteWithOutlineAndMetadata(source: URL, bookmarks: [BookmarkItem],
                                                       output: URL, metadata: DocumentMetadata) throws {
        guard let cg = CGPDFDocument(source as CFURL) else {
            throw PDFEngineError.cannotOpen(source.lastPathComponent)
        }
        let pageCount = cg.numberOfPages
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
        guard let firstPage = cg.page(at: 1) else { throw PDFEngineError.emptyDocument }
        var box = CGRect(origin: .zero, size: CGPDFPageRenderer.displaySize(of: firstPage))
        var info: [CFString: Any] = [:]
        if !metadata.title.isEmpty { info[kCGPDFContextTitle] = metadata.title }
        if !metadata.author.isEmpty { info[kCGPDFContextAuthor] = metadata.author }
        if !metadata.subject.isEmpty { info[kCGPDFContextSubject] = metadata.subject }
        if !metadata.keywords.isEmpty { info[kCGPDFContextKeywords] = metadata.keywords }
        if !metadata.creator.isEmpty { info[kCGPDFContextCreator] = metadata.creator }
        guard let ctx = CGContext(output as CFURL, mediaBox: &box, info.isEmpty ? nil : info as CFDictionary) else {
            throw PDFEngineError.writeFailed(output.lastPathComponent)
        }
        func dict(for item: BookmarkItem) -> [CFString: Any] {
            let pageNum = max(1, min(pageCount, item.pageIndex + 1))
            var d: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
            if !item.children.isEmpty { d[kCGPDFOutlineChildren] = item.children.map { dict(for: $0) } }
            return d
        }
        let outline: [CFString: Any] = [kCGPDFOutlineChildren: bookmarks.map { dict(for: $0) }]
        if !bookmarks.isEmpty { CGPDFContextSetOutline(ctx, outline as CFDictionary) }
        for i in 1...pageCount {
            guard let page = cg.page(at: i) else { continue }
            let disp = CGPDFPageRenderer.displaySize(of: page)
            var pb = CGRect(origin: .zero, size: disp)
            let pageData = NSData(bytes: &pb, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: pageData,
                              kCGPDFContextCropBox as String: pageData] as CFDictionary)
            CGPDFPageRenderer.drawPage(page, in: CGRect(origin: .zero, size: disp), context: ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// 批量应用元数据到多个文件：输出到 `outputDirectory`，文件名 `{原名}{suffix}.pdf`（防重名），不修改原文件。
    @discardableResult
    public static func writeBatch(_ metadata: DocumentMetadata, urls: [URL], outputDirectory: URL,
                                  suffix: String = "-属性", password: String? = nil,
                                  progress: ProgressHandler? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for (i, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent + suffix
            let out = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: base, ext: "pdf")
            try write(metadata, to: url, outputURL: out, password: password)
            outputs.append(out)
            progress?(Double(i + 1) / Double(max(1, urls.count)))
        }
        return outputs
    }

    private static func setOrRemove(_ attrs: inout [AnyHashable: Any], key: PDFDocumentAttribute, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { attrs.removeValue(forKey: key) } else { attrs[key] = trimmed }
    }
}

// MARK: - 颜色转换（灰度 / 反色 / 调色 / CMYK）

/// 颜色与色域处理：整本转灰度、反色、亮度/对比度/饱和度调整、CMYK 输出。
public enum ColorService {

    public enum Mode: String, CaseIterable, Sendable, Codable {
        case grayscale
        case invert
        case adjust
        case cmyk

        public var displayName: String {
            switch self {
            case .grayscale: return "转为灰度"
            case .invert: return "反色（负片）"
            case .adjust: return "调整色彩"
            case .cmyk: return "转换为 CMYK"
            }
        }
    }

    public struct Options: Sendable {
        public var mode: Mode
        /// 色彩调整：亮度（-1~1）
        public var brightness: CGFloat
        /// 色彩调整：对比度（0.25~4）
        public var contrast: CGFloat
        /// 色彩调整：饱和度（0~4）
        public var saturation: CGFloat
        /// 输出 DPI（栅格化处理时使用）
        public var dpi: CGFloat
        /// 保持矢量（文字仍可选中/搜索；不栅格化整页，保留矢量路径与文本层）。
        public var keepVector: Bool
        /// 二值化阈值 0...255（仅灰度有效；低于阈值为黑，高于为白）。
        public var binarizeThreshold: UInt8?
        /// 仅背景反色（亮背景反成黑/深色，深色文字保持黑色）。
        public var backgroundOnly: Bool
        /// 保留彩色批注（默认关闭）。
        public var keepColorAnnotations: Bool

        public init(mode: Mode = .grayscale, brightness: CGFloat = 0, contrast: CGFloat = 1,
                    saturation: CGFloat = 1, dpi: CGFloat = 150, keepVector: Bool = false,
                    binarizeThreshold: UInt8? = nil, backgroundOnly: Bool = false,
                    keepColorAnnotations: Bool = false) {
            self.mode = mode
            self.brightness = brightness
            self.contrast = contrast
            self.saturation = saturation
            self.dpi = max(36, min(dpi, 600))
            self.keepVector = keepVector
            self.binarizeThreshold = binarizeThreshold
            self.backgroundOnly = backgroundOnly
            self.keepColorAnnotations = keepColorAnnotations
        }
    }

    /// 把文档按指定模式转换颜色。
    public static func convert(url: URL, options: Options, outputURL: URL,
                               password: String? = nil, progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
        let firstSize = PDFExtrasSupport.displaySize(of: first)
        guard let ctx = PDFExtrasSupport.beginPDFContext(at: outputURL, pageSize: firstSize) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }

        let ciContext = CIContext(options: [.workingColorSpace: NSNull()])
        for i in 0..<total {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let disp = PDFExtrasSupport.displaySize(of: page)
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                if options.keepVector, options.binarizeThreshold == nil {
                    // 矢量路径：保留页面矢量内容与文本层（页面内容 + 灰度/反色矢量覆盖）
                    drawVectorProcessed(page: page, box: box, options: options, ctx: ctx)
                } else {
                    let image = try processedImage(page: page, options: options, ciContext: ciContext)
                    ctx.draw(image, in: box)
                }
                ctx.endPDFPage()
                progress?(Double(i + 1) / Double(total))
            }
        }
        ctx.closePDF()
    }

    /// 矢量路径：重绘页面内容，再叠加矢量处理（灰度用光泽混合去色，反色用差集混合）。
    private static func drawVectorProcessed(page: PDFPage, box: CGRect, options: Options, ctx: CGContext) {
        ctx.saveGState()
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
        switch options.mode {
        case .grayscale, .cmyk:
            ctx.saveGState()
            ctx.setBlendMode(.luminosity)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.restoreGState()
        case .invert:
            ctx.saveGState()
            ctx.setBlendMode(.difference)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.restoreGState()
        case .adjust:
            ctx.saveGState()
            // 亮度近似：按亮度值叠加中间灰覆盖
            let b = max(0, min(1, 0.5 + options.brightness * 0.5))
            ctx.setFillColor(CGColor(red: b, green: b, blue: b, alpha: 0.25))
            ctx.fill(box)
            ctx.restoreGState()
        }
    }

    private static func processedImage(page: PDFPage, options: Options, ciContext: CIContext) throws -> CGImage {
        guard let rgb = PDFExtrasSupport.renderRGB(page: page, dpi: options.dpi) else {
            throw PDFEngineError.writeFailed("页面渲染失败")
        }
        switch options.mode {
        case .grayscale:
            return try grayscaleImage(rgb, threshold: options.binarizeThreshold)
        case .cmyk:
            guard let cmykCtx = CGContext(data: nil, width: rgb.width, height: rgb.height,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceCMYK(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw PDFEngineError.writeFailed("CMYK 转换失败")
            }
            cmykCtx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceCMYK(), components: [0, 0, 0, 0])!)
            cmykCtx.fill(CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
            cmykCtx.draw(rgb, in: CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
            guard let out = cmykCtx.makeImage() else { throw PDFEngineError.writeFailed("CMYK 转换失败") }
            return out
        case .invert:
            if options.backgroundOnly {
                return try backgroundOnlyInvert(rgb)
            }
            var ci = CIImage(cgImage: rgb)
            guard let filter = CIFilter(name: "CIColorInvert") else {
                throw PDFEngineError.writeFailed("色彩滤镜不可用")
            }
            filter.setValue(ci, forKey: kCIInputImageKey)
            if let out = filter.outputImage { ci = out }
            guard let processed = ciContext.createCGImage(ci, from: ci.extent) else {
                throw PDFEngineError.writeFailed("色彩处理失败")
            }
            return processed
        case .adjust:
            var ci = CIImage(cgImage: rgb)
            guard let filter = CIFilter(name: "CIColorControls") else {
                throw PDFEngineError.writeFailed("色彩滤镜不可用")
            }
            filter.setValue(ci, forKey: kCIInputImageKey)
            filter.setValue(options.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(max(0.01, options.contrast), forKey: kCIInputContrastKey)
            filter.setValue(max(0, options.saturation), forKey: kCIInputSaturationKey)
            if let out = filter.outputImage { ci = out }
            guard let processed = ciContext.createCGImage(ci, from: ci.extent) else {
                throw PDFEngineError.writeFailed("色彩处理失败")
            }
            return processed
        }
    }

    private static func grayscaleImage(_ rgb: CGImage, threshold: UInt8?) throws -> CGImage {
        guard let grayCtx = CGContext(data: nil, width: rgb.width, height: rgb.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw PDFEngineError.writeFailed("灰度转换失败")
        }
        grayCtx.setFillColor(gray: 1, alpha: 1)
        grayCtx.fill(CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
        grayCtx.draw(rgb, in: CGRect(x: 0, y: 0, width: rgb.width, height: rgb.height))
        if let t = threshold, let data = grayCtx.data {
            let ptr = data.bindMemory(to: UInt8.self, capacity: rgb.width * rgb.height)
            for i in 0..<(rgb.width * rgb.height) {
                ptr[i] = ptr[i] >= t ? 255 : 0
            }
        }
        guard let out = grayCtx.makeImage() else { throw PDFEngineError.writeFailed("灰度转换失败") }
        return out
    }

    /// 仅背景反色：亮背景（亮度 > 200）反转为黑，深色文字保持原本（黑）。
    private static func backgroundOnlyInvert(_ rgb: CGImage) throws -> CGImage {
        let w = rgb.width, h = rgb.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFEngineError.writeFailed("背景反色失败")
        }
        ctx.draw(rgb, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { throw PDFEngineError.writeFailed("背景反色失败") }
        let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        for i in 0..<(w * h) {
            let o = i * 4
            let r = Int(ptr[o]), g = Int(ptr[o + 1]), b = Int(ptr[o + 2])
            let lum = (r * 299 + g * 587 + b * 114) / 1000
            if lum > 200 {
                ptr[o] = 0; ptr[o + 1] = 0; ptr[o + 2] = 0
            }
        }
        guard let out = ctx.makeImage() else { throw PDFEngineError.writeFailed("背景反色失败") }
        return out
    }
}

// MARK: - 拍平（Flatten）

/// 拍平选项：保留文本层 / 固化表单值 / 保留链接、书签、元数据 / 保留彩色批注。
public struct FlattenOptions: Sendable {
    public var keepTextLayer: Bool
    public var bakeFormValues: Bool
    public var keepLinks: Bool
    public var keepBookmarks: Bool
    public var keepMetadata: Bool
    public var keepColorAnnotations: Bool

    public init(keepTextLayer: Bool = false, bakeFormValues: Bool = false,
                keepLinks: Bool = false, keepBookmarks: Bool = false,
                keepMetadata: Bool = false, keepColorAnnotations: Bool = false) {
        self.keepTextLayer = keepTextLayer
        self.bakeFormValues = bakeFormValues
        self.keepLinks = keepLinks
        self.keepBookmarks = keepBookmarks
        self.keepMetadata = keepMetadata
        self.keepColorAnnotations = keepColorAnnotations
    }
}

/// 拍平批注、表单与图层：把交互注释合并进页面内容，输出不可再编辑的文档。
public enum FlattenService {

    /// 把页面上的批注（高亮、便签、文本、签章、表单域等）并入页面内容。
    public static func flatten(url: URL, outputURL: URL, pageIndices: [Int]? = nil,
                               password: String? = nil, progress: ProgressHandler? = nil) throws {
        try flatten(url: url, outputURL: outputURL, options: FlattenOptions(), pageIndices: pageIndices,
                    password: password, progress: progress)
    }

    /// 拍平（带选项）。
    public static func flatten(url: URL, outputURL: URL, options: FlattenOptions,
                               pageIndices: [Int]? = nil, password: String? = nil,
                               progress: ProgressHandler? = nil) throws {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let valid = (pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
        let validSet = Set(valid)
        let bookmarks = options.keepBookmarks ? DocumentEnhancement.readBookmarks(from: doc) : []
        if validSet.count == total {
            guard let first = doc.page(at: 0) else { throw PDFEngineError.emptyDocument }
            let firstSize = PDFExtrasSupport.displaySize(of: first)
            var info: [CFString: Any] = [:]
            if options.keepMetadata, let attrs = doc.documentAttributes {
                if let v = attrs[PDFDocumentAttribute.titleAttribute] as? String, !v.isEmpty { info[kCGPDFContextTitle] = v }
                if let v = attrs[PDFDocumentAttribute.authorAttribute] as? String, !v.isEmpty { info[kCGPDFContextAuthor] = v }
                if let v = attrs[PDFDocumentAttribute.subjectAttribute] as? String, !v.isEmpty { info[kCGPDFContextSubject] = v }
                if let v = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !v.isEmpty { info[kCGPDFContextCreator] = v }
            }
            let data = NSMutableData()
            var defaultBox = CGRect(origin: .zero, size: firstSize)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, info.isEmpty ? nil : info as CFDictionary) else {
                throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
            }
            if !bookmarks.isEmpty {
                func dict(for item: BookmarkItem) -> [CFString: Any] {
                    let pageNum = max(1, min(total, item.pageIndex + 1))
                    var d: [CFString: Any] = [kCGPDFOutlineTitle: item.title, kCGPDFOutlineDestination: pageNum]
                    if !item.children.isEmpty { d[kCGPDFOutlineChildren] = item.children.map { dict(for: $0) } }
                    return d
                }
                let outline: [CFString: Any] = [kCGPDFOutlineChildren: bookmarks.map { dict(for: $0) }]
                CGPDFContextSetOutline(ctx, outline as CFDictionary)
            }
            for idx in 0..<total {
                guard let page = doc.page(at: idx) else { continue }
                let disp = PDFExtrasSupport.displaySize(of: page)
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                ctx.saveGState()
                if options.bakeFormValues { bakeFormValues(on: page, in: ctx) }
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
                if options.keepTextLayer {
                    try overlayOCRTextIfNeeded(page: page, pageBox: box, in: ctx)
                }
                ctx.endPDFPage()
                progress?(Double(idx + 1) / Double(total))
            }
            ctx.closePDF()
            try (data as Data).write(to: outputURL, options: .atomic)
            return
        }
        let outDoc = PDFDocument()
        for idx in 0..<total {
            guard let page = doc.page(at: idx) else { continue }
            if validSet.contains(idx) {
                let flat = try flattenedPage(page, options: options)
                outDoc.insert(flat, at: outDoc.pageCount)
            } else if let copied = page.copy() as? PDFPage {
                outDoc.insert(copied, at: outDoc.pageCount)
            }
            progress?(Double(idx + 1) / Double(total))
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }

    private static func bakeFormValues(on page: PDFPage, in ctx: CGContext) {
        for ann in page.annotations where ann.type == "Widget" {
            let fieldType = ann.widgetFieldType
            let text: String?
            switch fieldType {
            case .button:
                text = ann.buttonWidgetState == .onState ? (ann.widgetStringValue ?? ann.buttonWidgetStateString) : nil
            default:
                text = ann.widgetStringValue
            }
            guard let text, !text.isEmpty else { continue }
            let bounds = ann.bounds
            let fontSize = max(6, min(bounds.height * 0.65, 14))
            let attr = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: NSColor.black,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.saveGState()
            ctx.textPosition = CGPoint(x: bounds.minX + 2, y: bounds.minY + (bounds.height - fontSize) / 2 + 1)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    private static func overlayOCRTextIfNeeded(page: PDFPage, pageBox: CGRect, in ctx: CGContext) throws {
        let existing = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing.isEmpty { return }
        guard let cg = Rasterizer.render(page: page, dpi: 150) else { return }
        do {
            let results = try OCRService.recognize(page: page, pageIndex: 0)
            for line in results.lines where !line.text.isEmpty {
                let nb = line.boundingBox
                let rect = CGRect(x: pageBox.minX + nb.minX * pageBox.width,
                                  y: pageBox.minY + nb.minY * pageBox.height,
                                  width: max(1, nb.width * pageBox.width),
                                  height: max(1, nb.height * pageBox.height))
                let fontSize = max(4, rect.height * 0.82)
                let attr = NSAttributedString(string: line.text, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
                let ctLine = CTLineCreateWithAttributedString(attr)
                let natural = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                guard natural > 0 else { continue }
                ctx.saveGState()
                ctx.setTextDrawingMode(.invisible)
                ctx.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.18)
                ctx.scaleBy(x: rect.width / natural, y: 1)
                ctx.textPosition = .zero
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            }
        } catch {
            // OCR 失败不阻断拍平；调用方可从日志看到（保持原有行为）
            _ = cg
        }
    }

    private static func flattenedPage(_ page: PDFPage, options: FlattenOptions) throws -> PDFPage {
        let disp = PDFExtrasSupport.displaySize(of: page)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: disp)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed("拍平页构造失败")
        }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        if options.bakeFormValues { bakeFormValues(on: page, in: ctx) }
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
        if options.keepTextLayer {
            try overlayOCRTextIfNeeded(page: page, pageBox: box, in: ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        guard let d = PDFDocument(data: data as Data), let p = d.page(at: 0) else {
            throw PDFEngineError.writeFailed("拍平页写出失败")
        }
        return (p.copy() as? PDFPage) ?? p
    }
}

// MARK: - 印前处理组合链

/// 印前处理链选项：拍平 → 灰度/反色/调色 → 改属性，一次执行输出一个文件。
public struct PrepressChainOptions: Sendable {
    public var flatten: FlattenOptions?
    public var color: ColorService.Options?
    public var metadata: MetadataService.DocumentMetadata?

    public init(flatten: FlattenOptions? = nil, color: ColorService.Options? = nil,
                metadata: MetadataService.DocumentMetadata? = nil) {
        self.flatten = flatten
        self.color = color
        self.metadata = metadata
    }
}

public enum PrepressChainService {
    public static func run(url: URL, outputURL: URL, options: PrepressChainOptions,
                           password: String? = nil, progress: ProgressHandler? = nil) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("gerbee-prepress-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var current = url
        var ran = false
        if let flat = options.flatten {
            let out = work.appendingPathComponent("flat.pdf")
            try FlattenService.flatten(url: current, outputURL: out, options: flat, password: password)
            current = out; ran = true
        }
        if let color = options.color {
            let out = work.appendingPathComponent("color.pdf")
            try ColorService.convert(url: current, options: color, outputURL: out, password: password)
            current = out; ran = true
        }
        if let meta = options.metadata {
            let out = work.appendingPathComponent("meta.pdf")
            try MetadataService.write(meta, to: current, outputURL: out, password: password)
            current = out; ran = true
        }
        if FileManager.default.fileExists(atPath: outputURL.path) { try? FileManager.default.removeItem(at: outputURL) }
        if ran {
            try fm.copyItem(at: current, to: outputURL)
        } else {
            try fm.copyItem(at: url, to: outputURL)
        }
        progress?(1.0)
    }
}

// MARK: - 文档对比

/// 文档对比：逐页对比两个 PDF 的内容差异。
public enum PDFCompareService {

    public struct PageDifference: Sendable, Identifiable {
        public var id: Int { pageIndex }
        public var pageIndex: Int
        /// 差异比例 0~1（不同像素占整页的比例）
        public var differenceRatio: Double
        /// 状态：一致 / 有差异 / 仅一侧存在
        public var status: String
        /// 文本差异摘要
        public var textSummary: String
        public var leftPixelSize: (Int, Int)
        public var rightPixelSize: (Int, Int)

        public var percentText: String {
            String(format: "%.2f%%", differenceRatio * 100)
        }
    }

    public struct CompareResult: Sendable {
        public var leftPageCount: Int
        public var rightPageCount: Int
        public var differences: [PageDifference]
        public var identicalPages: Int
        public var changedPages: Int
        public var totalPages: Int
    }

    /// 对比两个 PDF（逐页渲染成同尺寸位图后比较像素差异 + 文本差异）。
    public static func compare(left: URL, right: URL, dpi: CGFloat = 72,
                               threshold: Double = 0.01,
                               password: String? = nil,
                               rightPassword: String? = nil,
                               progress: ProgressHandler? = nil) throws -> CompareResult {
        let leftDoc = try PDFDocumentService.open(url: left, password: password)
        let rightDoc = try PDFDocumentService.open(url: right, password: rightPassword ?? password)
        let maxPages = max(leftDoc.pageCount, rightDoc.pageCount)
        guard maxPages > 0 else { throw PDFEngineError.emptyDocument }

        var diffs: [PageDifference] = []
        var identical = 0, changed = 0

        for i in 0..<maxPages {
            let leftPage = leftDoc.page(at: i)
            let rightPage = rightDoc.page(at: i)
            guard let lp = leftPage, let rp = rightPage else {
                changed += 1
                diffs.append(PageDifference(
                    pageIndex: i, differenceRatio: 1.0,
                    status: leftPage == nil ? "仅右侧文档有这一页" : "仅左侧文档有这一页",
                    textSummary: leftPage == nil ? "右侧第 \(i + 1) 页" : "左侧第 \(i + 1) 页",
                    leftPixelSize: (0, 0), rightPixelSize: (0, 0)))
                progress?(Double(i + 1) / Double(maxPages))
                continue
            }
            guard let li = PDFExtrasSupport.renderRGB(page: lp, dpi: dpi, maxPixelDimension: 1400),
                  let ri = PDFExtrasSupport.renderRGB(page: rp, dpi: dpi, maxPixelDimension: 1400) else {
                continue
            }
            let ratio = pixelDifference(li, ri)
            let ltext = (lp.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rtext = (rp.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let textSummary: String
            if ltext == rtext {
                textSummary = "文本一致"
            } else if ltext.isEmpty || rtext.isEmpty {
                textSummary = "一侧无文本"
            } else {
                textSummary = "文本不同（左 \(ltext.count) 字 / 右 \(rtext.count) 字）"
            }
            let isSame = ratio < threshold && ltext == rtext
            if isSame {
                identical += 1
            } else {
                changed += 1
                diffs.append(PageDifference(
                    pageIndex: i, differenceRatio: ratio,
                    status: "有差异",
                    textSummary: textSummary,
                    leftPixelSize: (li.width, li.height), rightPixelSize: (ri.width, ri.height)))
            }
            progress?(Double(i + 1) / Double(maxPages))
        }
        return CompareResult(leftPageCount: leftDoc.pageCount, rightPageCount: rightDoc.pageCount,
                             differences: diffs, identicalPages: identical, changedPages: changed,
                             totalPages: maxPages)
    }

    /// 比较两张图（按最大尺寸对齐，超出任一侧边界的采样点直接计为差异，页尺寸不同也能检出差异）。
    static func pixelDifference(_ a: CGImage, _ b: CGImage) -> Double {
        let w = max(a.width, b.width), h = max(a.height, b.height)
        guard w > 0, h > 0 else { return 1 }
        guard let ap = a.dataProvider?.data, let bp = b.dataProvider?.data else { return 1 }
        let aLen = CFDataGetLength(ap), bLen = CFDataGetLength(bp)
        guard let abytes = CFDataGetBytePtr(ap), let bbytes = CFDataGetBytePtr(bp) else { return 1 }
        let aRow = a.bytesPerRow, bRow = b.bytesPerRow
        let aBpp = max(1, a.bitsPerPixel / 8), bBpp = max(1, b.bitsPerPixel / 8)
        let sampleStep = max(1, Int(sqrt(Double(w * h) / 40000.0)))
        var different = 0, total = 0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                if x >= a.width || y >= a.height || x >= b.width || y >= b.height {
                    // 超出任一侧页面边界：直接计为差异
                    different += 1
                } else {
                    let ai = min(y * aRow + x * aBpp, aLen - 1)
                    let bi = min(y * bRow + x * bBpp, bLen - 1)
                    let ar = Double(abytes[ai]), ag = Double(abytes[min(ai + 1, aLen - 1)]), ab = Double(abytes[min(ai + 2, aLen - 1)])
                    let br = Double(bbytes[bi]), bg = Double(bbytes[min(bi + 1, bLen - 1)]), bb = Double(bbytes[min(bi + 2, bLen - 1)])
                    if abs(ar - br) > 24 || abs(ag - bg) > 24 || abs(ab - bb) > 24 { different += 1 }
                }
                total += 1
                x += sampleStep
            }
            y += sampleStep
        }
        return total == 0 ? 0 : Double(different) / Double(total)
    }
}
