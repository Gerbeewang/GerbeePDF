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

/// 文本差异操作类型。
public enum DiffKind: String, Sendable, Codable {
    case added
    case removed
    case changed
}

/// 字符级差异片段（仅在一次修改行内做 Myers/LCS 对齐）。
public struct CharDiff: Sendable, Equatable, Codable {
    public enum Op: String, Sendable, Codable { case equal, insert, delete }
    public var op: Op
    public var text: String
    public init(op: Op, text: String) {
        self.op = op
        self.text = text
    }
}

/// 一行/一条文字差异（带页面定位矩形与片段）。
public struct TextDiff: Sendable, Equatable {
    public var pageIndex: Int
    public var kind: DiffKind
    public var oldText: String?
    public var newText: String?
    /// 页面坐标（pt，PDFKit 页面坐标系）定位矩形：旧页/新页
    public var oldBounds: CGRect?
    public var newBounds: CGRect?
    /// 字符级差异（仅 changed 行）
    public var charDiffs: [CharDiff]
    public var similarity: Double

    public init(pageIndex: Int, kind: DiffKind, oldText: String? = nil, newText: String? = nil,
                oldBounds: CGRect? = nil, newBounds: CGRect? = nil,
                charDiffs: [CharDiff] = [], similarity: Double = 0) {
        self.pageIndex = pageIndex
        self.kind = kind
        self.oldText = oldText
        self.newText = newText
        self.oldBounds = oldBounds
        self.newBounds = newBounds
        self.charDiffs = charDiffs
        self.similarity = similarity
    }
}

/// 文本 diff 算法：行级 LCS 对齐 + 修改行字符级 LCS 差异（纯 Swift，无依赖）。
public enum TextDiffEngine {

    /// 归一化一行文字：去掉首尾空白、合并连续空白、统一常见标点/全半角与大小写选项。
    public static func normalizeLine(_ s: String, caseInsensitive: Bool = true, foldSpaces: Bool = true) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if foldSpaces {
            out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        if caseInsensitive { out = out.lowercased() }
        out = out.replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "；", with: ";")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        return out
    }

    /// 行级 diff：返回对齐后的操作序列（equal/delete/insert）。使用 LCS（动态规划，限制规模避免超长文本 OOM）。
    public static func diffLines(_ oldLines: [String], _ newLines: [String]) -> [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] {
        let n = oldLines.count, m = newLines.count
        // 规模保护：超过 2000 行时退化为前缀/后缀裁剪 + 哈希贪心
        if n * m > 4_000_000 {
            return greedyDiff(oldLines, newLines)
        }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = oldLines[i] == newLines[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var out: [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if oldLines[i] == newLines[j] {
                out.append((.equal, i, j)); i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                out.append((.delete, i, nil)); i += 1
            } else {
                out.append((.insert, nil, j)); j += 1
            }
        }
        while i < n { out.append((.delete, i, nil)); i += 1 }
        while j < m { out.append((.insert, nil, j)); j += 1 }
        return out
    }

    private static func greedyDiff(_ oldLines: [String], _ newLines: [String]) -> [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] {
        var out: [(op: CharDiff.Op, oldIndex: Int?, newIndex: Int?)] = []
        var j = 0
        for (i, line) in oldLines.enumerated() {
            if j < newLines.count && newLines[j] == line {
                out.append((.equal, i, j)); j += 1
            } else {
                out.append((.delete, i, nil))
            }
        }
        while j < newLines.count { out.append((.insert, nil, j)); j += 1 }
        return out
    }

    /// 字符级差异（LCS）：返回片段序列。
    public static func diffChars(old: String, new: String, maxLength: Int = 4000) -> [CharDiff] {
        let a = Array(old), b = Array(new)
        let n = a.count, m = b.count
        guard n <= maxLength, m <= maxLength else {
            // 超长文本退化：仅标出首尾公共片段
            var out: [CharDiff] = []
            if !old.isEmpty { out.append(CharDiff(op: .delete, text: old)) }
            if !new.isEmpty { out.append(CharDiff(op: .insert, text: new)) }
            return out
        }
        guard n > 0 || m > 0 else { return [] }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var raw: [(CharDiff.Op, Character)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { raw.append((.equal, a[i])); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { raw.append((.delete, a[i])); i += 1 }
            else { raw.append((.insert, b[j])); j += 1 }
        }
        while i < n { raw.append((.delete, a[i])); i += 1 }
        while j < m { raw.append((.insert, b[j])); j += 1 }
        // 合并连续相同操作
        var out: [CharDiff] = []
        for (op, ch) in raw {
            if let last = out.last, last.op == op {
                out[out.count - 1].text.append(ch)
            } else {
                out.append(CharDiff(op: op, text: String(ch)))
            }
        }
        return out
    }

    /// 文本相似度（0~1，基于最长公共子序列 / 最大长度）。
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let ca = Array(a), cb = Array(b)
        guard !ca.isEmpty || !cb.isEmpty else { return 1 }
        let n = ca.count, m = cb.count
        if n * m > 1_000_000 {
            let setA = Set(ca), setB = Set(cb)
            let inter = setA.intersection(setB).count
            return Double(inter) / Double(max(1, setA.union(setB).count))
        }
        var prev = [Int](repeating: 0, count: m + 1)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...max(1, n) where n > 0 {
            for j in 1...max(1, m) where m > 0 {
                cur[j] = ca[i - 1] == cb[j - 1] ? prev[j - 1] + 1 : max(prev[j], cur[j - 1])
            }
            swap(&prev, &cur)
        }
        let lcs = n > 0 && m > 0 ? prev[m] : 0
        return Double(lcs) / Double(max(n, m))
    }
}

/// 行模型：文字 + 页面坐标矩形。
public struct TextLineBox: Sendable, Equatable {
    public var text: String
    public var bounds: CGRect
    public init(text: String, bounds: CGRect) {
        self.text = text
        self.bounds = bounds
    }
}

/// 页面文字行提取（文本型 PDFKit 行；扫描件可回退 OCR）。
public enum PageTextLines {

    /// 提取一行一行的文字与坐标（按页面阅读坐标：自上而下、自左而右）。
    public static func lines(for page: PDFPage, useOCR: Bool = false, dpi: CGFloat = 200) -> [TextLineBox] {
        var result: [TextLineBox] = []
        let media = page.bounds(for: .mediaBox)
        if let whole = page.selection(for: media) {
            for line in whole.selectionsByLine() {
                let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
                result.append(TextLineBox(text: text, bounds: b.standardized))
            }
        }
        if result.isEmpty, useOCR {
            if let cg = Rasterizer.render(page: page, dpi: dpi) {
                if let ocr = try? OCRService.recognize(cgImage: cg, pageIndex: 0).0 {
                    let disp = PDFExtrasSupport.displaySize(of: page)
                    for line in ocr.lines where !line.text.isEmpty {
                        let nb = line.boundingBox
                        let r = CGRect(x: nb.minX * disp.width, y: nb.minY * disp.height,
                                       width: nb.width * disp.width, height: nb.height * disp.height)
                        result.append(TextLineBox(text: line.text, bounds: r))
                    }
                }
            }
        }
        // 排序：先按行（y 从上到下，容差按行高），再按 x 从左到右
        return result.sorted { a, b in
            let tol = max(a.bounds.height, b.bounds.height) * 0.5
            if abs(a.bounds.midY - b.bounds.midY) > tol {
                return a.bounds.midY > b.bounds.midY
            }
            return a.bounds.minX < b.bounds.minX
        }
    }
}

/// 页面智能配对结果。
public struct PagePair: Sendable, Equatable {
    public var leftIndex: Int?
    public var rightIndex: Int?
    public var similarity: Double
    public var isAutomatic: Bool
}

public enum PageMatcher {

    /// 同页数：按页号；页数不同/顺序错位：基于文本相似度的贪心配对（阈值以下视为仅一侧）。
    public static func pair(leftTexts: [String], rightTexts: [String], threshold: Double = 0.35,
                            byIndex: Bool = false) -> [PagePair] {
        let n = leftTexts.count, m = rightTexts.count
        if byIndex || n == m {
            // 页数相同时按页号；若内容明显错位且相似度低，仍允许按页号（用户可选自动）
            if byIndex { return (0..<max(n, m)).map { i in
                PagePair(leftIndex: i < n ? i : nil, rightIndex: i < m ? i : nil,
                         similarity: (i < n && i < m) ? TextDiffEngine.similarity(leftTexts[i].lowercased(), rightTexts[i].lowercased()) : 0,
                         isAutomatic: false)
            } }
        }
        // 贪心最大相似度配对（规模小：O(n*m)）
        var candidates: [(i: Int, j: Int, sim: Double)] = []
        for i in 0..<n {
            for j in 0..<m {
                let sim = TextDiffEngine.similarity(leftTexts[i].lowercased(), rightTexts[j].lowercased())
                if sim >= threshold || (leftTexts[i].isEmpty && rightTexts[j].isEmpty) {
                    candidates.append((i, j, sim))
                }
            }
        }
        candidates.sort { $0.sim > $1.sim }
        var usedL = Set<Int>(), usedR = Set<Int>()
        var pairs: [PagePair] = []
        for c in candidates where !usedL.contains(c.i) && !usedR.contains(c.j) {
            usedL.insert(c.i); usedR.insert(c.j)
            pairs.append(PagePair(leftIndex: c.i, rightIndex: c.j, similarity: c.sim, isAutomatic: true))
        }
        // 剩余未配对：按顺序标记为仅 A / 仅 B（保持页面阅读顺序）
        let unmatchedL = (0..<n).filter { !usedL.contains($0) }
        let unmatchedR = (0..<m).filter { !usedR.contains($0) }
        for i in unmatchedL { pairs.append(PagePair(leftIndex: i, rightIndex: nil, similarity: 0, isAutomatic: true)) }
        for j in unmatchedR { pairs.append(PagePair(leftIndex: nil, rightIndex: j, similarity: 0, isAutomatic: true)) }
        return pairs.sorted { lhs, rhs in
            let l = lhs.leftIndex ?? Int.max
            let r = rhs.leftIndex ?? Int.max
            if l != r { return l < r }
            return (lhs.rightIndex ?? Int.max) < (rhs.rightIndex ?? Int.max)
        }
    }
}

/// 视觉差异掩码（RGBA：新增=绿、删除=红、变化=黄/红，基色透明）。
public enum VisualDiff {

    /// 归一化两图到相同尺寸（以左图为基准，右图缩放）→ RGBA8 比较。
    public static func normalizedImages(_ a: CGImage, _ b: CGImage) -> (CGImage, CGImage)? {
        guard let na = rgba8(a), let nb = rgba8(b) else { return nil }
        if na.width == nb.width && na.height == nb.height { return (na, nb) }
        // 尺寸/宽高比不一致：页面尺寸不同本身即是差异。按比例缩放右图到左图并保持居中、留白外显；
        // 同时记录尺寸差异，供 diffMask 计入差异比例（避免白底空白页因缩放后“看起来一致”而漏报）。
        guard let ctx = CGContext(data: nil, width: na.width, height: na.height, bitsPerComponent: 8,
                                  bytesPerRow: na.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: na.width, height: na.height))
        ctx.interpolationQuality = .high
        ctx.draw(nb, in: CGRect(x: 0, y: 0, width: na.width, height: na.height))
        guard let scaled = ctx.makeImage() else { return nil }
        return (na, scaled)
    }

    private static func rgba8(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 计算两图差异：
    /// - `threshold`：单通道差值阈值（0~255）
    /// - `blurRadius`：可选的 3×3 均值模糊抗锯齿噪
    /// - `ignoreShift`：容忍位移像素（0 关闭；1~2 时用 ±shift 最小差比较）
    /// - 返回差异比例（0~1）与掩码图（尺寸同左图；差异像素：左有右无=红，左无右有=绿，均存在=黄）。
    public static func diffMask(left: CGImage, right: CGImage, threshold: Int = 24,
                                blurRadius: Int = 0, ignoreShift: Int = 0) -> (ratio: Double, mask: CGImage?, differentPixels: Int, totalPixels: Int) {
        guard let (a, b) = normalizedImages(left, right) else { return (1, nil, 0, 0) }
        let w = a.width, h = a.height
        // 尺寸不同（宽高比/像素尺寸差异）本身计为几何差异：若任一边界外有内容（或尺寸不同）则叠加几何差异比例。
        let sizeMismatch = (left.width != right.width || left.height != right.height)
        let aspectA = CGFloat(left.width) / CGFloat(max(1, left.height))
        let aspectB = CGFloat(right.width) / CGFloat(max(1, right.height))
        let geometryDiffers = abs(aspectA - aspectB) > 0.01
        guard let ap = a.dataProvider?.data, let bp = b.dataProvider?.data,
              let ab = CFDataGetBytePtr(ap), let bb = CFDataGetBytePtr(bp) else { return (1, nil, 0, 0) }
        let aRow = a.bytesPerRow, bRow = b.bytesPerRow
        // 准备灰度亮度数组（用于位移容差与模糊）
        var la = [Int](repeating: 0, count: w * h)
        var lb = [Int](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let ai = y * aRow + x * 4
                let bi = y * bRow + x * 4
                la[y * w + x] = (Int(ab[ai]) * 299 + Int(ab[ai + 1]) * 587 + Int(ab[ai + 2]) * 114) / 1000
                lb[y * w + x] = (Int(bb[bi]) * 299 + Int(bb[bi + 1]) * 587 + Int(bb[bi + 2]) * 114) / 1000
            }
        }
        if blurRadius > 0 {
            la = boxBlur(la, w: w, h: h)
            lb = boxBlur(lb, w: w, h: h)
        }
        var maskData = [UInt8](repeating: 0, count: w * h * 4)
        var different = 0
        let shift = max(0, min(ignoreShift, 3))
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                let va = la[idx], vb = lb[idx]
                var diff = abs(va - vb)
                if diff > threshold && shift > 0 {
                    var best = diff
                    for dy in -shift...shift {
                        for dx in -shift...shift {
                            let nx = x + dx, ny = y + dy
                            guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                            best = min(best, abs(va - lb[ny * w + nx]))
                        }
                    }
                    diff = best
                }
                if diff > threshold {
                    different += 1
                    let o = idx * 4
                    // 判断该像素在哪侧更“有内容”（亮度低=有墨迹）：两侧都有→黄，仅左→红，仅右→绿
                    let leftInk = va < 200, rightInk = vb < 200
                    if leftInk && rightInk {
                        maskData[o] = 255; maskData[o + 1] = 200; maskData[o + 2] = 0
                    } else if leftInk {
                        maskData[o] = 255; maskData[o + 1] = 0; maskData[o + 2] = 0
                    } else {
                        maskData[o] = 0; maskData[o + 1] = 200; maskData[o + 2] = 80
                    }
                    maskData[o + 3] = 210
                }
            }
        }
        let total = w * h
        var ratio = total > 0 ? Double(different) / Double(total) : 0
        // 尺寸/宽高比差异：即使两页均为空白，也按几何不一致给出非零差异（避免白底页漏报）
        if sizeMismatch && geometryDiffers && different == 0 {
            ratio = max(ratio, 0.02)
            // 在掩码图上标记边框提示
            for x in 0..<w { for y in [0, h - 1] {
                let o = (y * w + x) * 4
                maskData[o] = 255; maskData[o + 1] = 0; maskData[o + 2] = 0; maskData[o + 3] = 120
            } }
        }
        let mask = makeMask(maskData, w: w, h: h)
        return (ratio, mask, different, total)
    }

    private static func boxBlur(_ src: [Int], w: Int, h: Int) -> [Int] {
        var out = [Int](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0, count = 0
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < w else { continue }
                        sum += src[ny * w + nx]; count += 1
                    }
                }
                out[y * w + x] = sum / max(1, count)
            }
        }
        return out
    }

    private static func makeMask(_ bytes: [UInt8], w: Int, h: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 叠加视图：把掩码以半透明叠在右图上。
    public static func overlay(base: CGImage, mask: CGImage, alpha: CGFloat = 0.55) -> CGImage? {
        guard let (nbase, nmask) = normalizedImages(base, mask) else { return nil }
        let w = nbase.width, h = nbase.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(nbase, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setAlpha(alpha)
        ctx.draw(nmask, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// 对比选项。
public struct CompareOptions: Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        case text
        case visual
        case both

        public var displayName: String {
            switch self {
            case .text: return "仅文字"
            case .visual: return "仅视觉"
            case .both: return "文字 + 视觉"
            }
        }
    }
    public var mode: Mode
    public var dpi: CGFloat
    public var threshold: Double
    /// 页面配对：true 按页号配对，否则按内容相似度智能配对。
    public var pairByIndex: Bool
    /// 抗噪：视觉比较时应用 3×3 模糊。
    public var denoise: Bool
    /// 容忍位移（像素，0~2）。
    public var ignoreShift: Int
    /// 扫描件回退 OCR 进行文字对比。
    public var ocrScans: Bool
    /// 详细输出文字差异（行级 + 字符级）。
    public var detailedTextDiff: Bool

    public init(mode: Mode = .both, dpi: CGFloat = 72, threshold: Double = 0.01, pairByIndex: Bool = false,
                denoise: Bool = true, ignoreShift: Int = 0, ocrScans: Bool = false, detailedTextDiff: Bool = true) {
        self.mode = mode
        self.dpi = max(36, min(dpi, 300))
        self.threshold = threshold
        self.pairByIndex = pairByIndex
        self.denoise = denoise
        self.ignoreShift = ignoreShift
        self.ocrScans = ocrScans
        self.detailedTextDiff = detailedTextDiff
    }
}

/// 文档对比：逐页对比两个 PDF 的内容差异。
public enum PDFCompareService {

    public struct PageDifference: Sendable, Identifiable {
        public var id: Int { pageIndex }
        /// 页面序号（配对后顺序；0-based）
        public var pageIndex: Int
        /// 配对信息（智能配对时左右页号可能不同）
        public var leftPageIndex: Int?
        public var rightPageIndex: Int?
        /// 差异比例 0~1（不同像素占整页的比例）
        public var differenceRatio: Double
        /// 状态：一致 / 有差异 / 仅一侧存在
        public var status: String
        /// 文本差异摘要
        public var textSummary: String
        public var leftPixelSize: (Int, Int)
        public var rightPixelSize: (Int, Int)
        /// 行级文字差异（详细模式）
        public var textDiffs: [TextDiff]
        /// 视觉差异掩码（PNG 数据，详细模式可导出）
        public var maskPNG: Data?
        /// 视觉差异高亮叠加图（PNG 数据）
        public var overlayPNG: Data?
        /// 是否通过页面指纹跳过渲染
        public var skippedByFingerprint: Bool
        /// 一侧缺失（smart pairing 标记）
        public var onlyLeft: Bool
        public var onlyRight: Bool

        public var percentText: String {
            String(format: "%.2f%%", differenceRatio * 100)
        }

        public init(pageIndex: Int, differenceRatio: Double, status: String, textSummary: String,
                    leftPixelSize: (Int, Int), rightPixelSize: (Int, Int),
                    leftPageIndex: Int? = nil, rightPageIndex: Int? = nil,
                    textDiffs: [TextDiff] = [], maskPNG: Data? = nil, overlayPNG: Data? = nil,
                    skippedByFingerprint: Bool = false, onlyLeft: Bool = false, onlyRight: Bool = false) {
            self.pageIndex = pageIndex
            self.differenceRatio = differenceRatio
            self.status = status
            self.textSummary = textSummary
            self.leftPixelSize = leftPixelSize
            self.rightPixelSize = rightPixelSize
            self.leftPageIndex = leftPageIndex ?? (onlyRight ? nil : pageIndex)
            self.rightPageIndex = rightPageIndex ?? (onlyLeft ? nil : pageIndex)
            self.textDiffs = textDiffs
            self.maskPNG = maskPNG
            self.overlayPNG = overlayPNG
            self.skippedByFingerprint = skippedByFingerprint
            self.onlyLeft = onlyLeft
            self.onlyRight = onlyRight
        }
    }

    public struct CompareResult: Sendable {
        public var leftPageCount: Int
        public var rightPageCount: Int
        public var differences: [PageDifference]
        public var identicalPages: Int
        public var changedPages: Int
        public var totalPages: Int
        /// 所有页面的差异（含一致页），用于 UI 显示全部页面列表（差异详情在 differences）。
        public var allPages: [PageDifference]
        /// 详细文字差异汇总（所有页）。
        public var textDiffs: [TextDiff]
        /// 是否使用了智能配对
        public var usedSmartPairing: Bool
    }

    /// 兼容旧调用（默认参数：按页号、视觉+文本简略）。
    public static func compare(left: URL, right: URL, dpi: CGFloat = 72,
                               threshold: Double = 0.01,
                               password: String? = nil,
                               rightPassword: String? = nil,
                               progress: ProgressHandler? = nil) throws -> CompareResult {
        let options = CompareOptions(mode: .both, dpi: dpi, threshold: threshold, pairByIndex: true,
                                     denoise: false, ignoreShift: 0, ocrScans: false,
                                     detailedTextDiff: false)
        return try compare(left: left, right: right, options: options, password: password,
                           rightPassword: rightPassword, progress: progress)
    }

    /// 增强对比入口：支持模式、智能配对、抗噪、OCR 扫描件、文字行/字符级 diff 与掩码。
    public static func compare(left: URL, right: URL, options: CompareOptions,
                               password: String? = nil, rightPassword: String? = nil,
                               progress: ProgressHandler? = nil) throws -> CompareResult {
        let leftDoc = try PDFDocumentService.open(url: left, password: password)
        let rightDoc = try PDFDocumentService.open(url: right, password: rightPassword ?? password)
        let lCount = leftDoc.pageCount, rCount = rightDoc.pageCount
        guard lCount + rCount > 0 else { throw PDFEngineError.emptyDocument }

        // 1) 页面文字（用于智能配对 & 文本差异）
        var leftTexts: [String] = [], rightTexts: [String] = []
        var leftLines: [[TextLineBox]] = [], rightLines: [[TextLineBox]] = []
        if options.detailedTextDiff || !options.pairByIndex {
            for i in 0..<lCount {
                guard let p = leftDoc.page(at: i) else { leftTexts.append(""); leftLines.append([]); continue }
                let lines = PageTextLines.lines(for: p, useOCR: options.ocrScans)
                leftLines.append(lines)
                leftTexts.append(lines.map { $0.text }.joined(separator: "\n"))
            }
            for i in 0..<rCount {
                guard let p = rightDoc.page(at: i) else { rightTexts.append(""); rightLines.append([]); continue }
                let lines = PageTextLines.lines(for: p, useOCR: options.ocrScans)
                rightLines.append(lines)
                rightTexts.append(lines.map { $0.text }.joined(separator: "\n"))
            }
        } else {
            for i in 0..<lCount { leftTexts.append((leftDoc.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            for i in 0..<rCount { rightTexts.append((rightDoc.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            leftLines = leftTexts.map { [TextLineBox(text: $0, bounds: .zero)] }
            rightLines = rightTexts.map { [TextLineBox(text: $0, bounds: .zero)] }
        }

        // 2) 配对
        let pairs: [PagePair]
        var usedSmart = false
        if options.pairByIndex {
            pairs = (0..<max(lCount, rCount)).map { i in
                PagePair(leftIndex: i < lCount ? i : nil, rightIndex: i < rCount ? i : nil,
                         similarity: 0, isAutomatic: false)
            }
        } else {
            pairs = PageMatcher.pair(leftTexts: leftTexts, rightTexts: rightTexts)
            usedSmart = true
        }

        var diffs: [PageDifference] = []
        var allPages: [PageDifference] = []
        var allTextDiffs: [TextDiff] = []
        var identical = 0, changed = 0
        let totalPairs = max(1, pairs.count)

        for (pi, pair) in pairs.enumerated() {
            let leftPage = pair.leftIndex.flatMap { leftDoc.page(at: $0) }
            let rightPage = pair.rightIndex.flatMap { rightDoc.page(at: $0) }
            let displayIndex = pair.leftIndex ?? pair.rightIndex ?? pi
            guard let lp = leftPage, let rp = rightPage else {
                changed += 1
                let onlyLeft = rightPage == nil && leftPage != nil
                let textSummary = onlyLeft ? "仅左侧文档有这一页（第 \((pair.leftIndex ?? 0) + 1) 页）"
                                           : "仅右侧文档有这一页（第 \((pair.rightIndex ?? 0) + 1) 页）"
                let d = PageDifference(pageIndex: pi, differenceRatio: 1.0,
                                       status: onlyLeft ? "仅左侧文档有这一页" : "仅右侧文档有这一页",
                                       textSummary: textSummary, leftPixelSize: (0, 0), rightPixelSize: (0, 0),
                                       leftPageIndex: pair.leftIndex, rightPageIndex: pair.rightIndex,
                                       onlyLeft: onlyLeft, onlyRight: !onlyLeft)
                diffs.append(d); allPages.append(d)
                progress?(Double(pi + 1) / Double(totalPairs))
                continue
            }
            let ltext = leftTexts.count > (pair.leftIndex ?? 0) ? leftTexts[pair.leftIndex ?? 0] : (lp.string ?? "")
            let rtext = rightTexts.count > (pair.rightIndex ?? 0) ? rightTexts[pair.rightIndex ?? 0] : (rp.string ?? "")
            let ltrim = ltext.trimmingCharacters(in: .whitespacesAndNewlines)
            let rtrim = rtext.trimmingCharacters(in: .whitespacesAndNewlines)

            // 文字 diff
            var pageDiffs: [TextDiff] = []
            var textSummary = "文本一致"
            if options.detailedTextDiff {
                let ll = leftLines.count > (pair.leftIndex ?? 0) ? leftLines[pair.leftIndex ?? 0] : []
                let rl = rightLines.count > (pair.rightIndex ?? 0) ? rightLines[pair.rightIndex ?? 0] : []
                pageDiffs = diffLines(ll, rl, pageIndex: pi)
                if !pageDiffs.isEmpty {
                    let added = pageDiffs.filter { $0.kind == .added }.count
                    let removed = pageDiffs.filter { $0.kind == .removed }.count
                    let changedCount = pageDiffs.filter { $0.kind == .changed }.count
                    textSummary = "文本不同（+\(added) -\(removed) ~\(changedCount)）"
                }
            } else if ltrim == rtrim {
                textSummary = "文本一致"
            } else if ltrim.isEmpty || rtrim.isEmpty {
                textSummary = "一侧无文本"
            } else {
                textSummary = "文本不同（左 \(ltrim.count) 字 / 右 \(rtrim.count) 字）"
            }
            let textSame = options.detailedTextDiff ? pageDiffs.isEmpty : (ltrim == rtrim)

            // 视觉按需渲染
            var ratio: Double = 0
            var maskPNG: Data? = nil
            var overlayPNG: Data? = nil
            var lPixel = (0, 0), rPixel = (0, 0)
            var sameByFingerprint = false
            if options.mode == .visual || options.mode == .both {
                // 指纹快速跳过：先渲染极小缩略图比较
                if let li = PDFExtrasSupport.renderRGB(page: lp, dpi: options.dpi, maxPixelDimension: 1400),
                   let ri = PDFExtrasSupport.renderRGB(page: rp, dpi: options.dpi, maxPixelDimension: 1400) {
                    lPixel = (li.width, li.height); rPixel = (ri.width, ri.height)
                    let res = VisualDiff.diffMask(left: li, right: ri, threshold: 24,
                                                  blurRadius: options.denoise ? 1 : 0,
                                                  ignoreShift: options.ignoreShift)
                    ratio = res.ratio
                    if res.differentPixels > 0 {
                        if let m = res.mask {
                            maskPNG = PDFExtrasSupport.encode(m, format: .png)
                            if let base = PDFExtrasSupport.renderRGB(page: rp, dpi: options.dpi, maxPixelDimension: 1400),
                               let over = VisualDiff.overlay(base: base, mask: m) {
                                overlayPNG = PDFExtrasSupport.encode(over, format: .png)
                            }
                        }
                    } else {
                        sameByFingerprint = true
                    }
                }
            }
            let visualSame = ratio < options.threshold
            let isSame: Bool
            switch options.mode {
            case .text: isSame = textSame
            case .visual: isSame = visualSame
            case .both: isSame = visualSame && textSame
            }
            let d = PageDifference(pageIndex: pi, differenceRatio: ratio,
                                   status: isSame ? "一致" : "有差异",
                                   textSummary: textSummary, leftPixelSize: lPixel, rightPixelSize: rPixel,
                                   leftPageIndex: pair.leftIndex, rightPageIndex: pair.rightIndex,
                                   textDiffs: pageDiffs, maskPNG: maskPNG, overlayPNG: overlayPNG,
                                   skippedByFingerprint: sameByFingerprint)
            allPages.append(d)
            allTextDiffs.append(contentsOf: pageDiffs)
            if isSame {
                identical += 1
            } else {
                changed += 1
                diffs.append(d)
            }
            progress?(Double(pi + 1) / Double(totalPairs))
        }
        return CompareResult(leftPageCount: lCount, rightPageCount: rCount, differences: diffs,
                             identicalPages: identical, changedPages: changed,
                             totalPages: pairs.count, allPages: allPages, textDiffs: allTextDiffs,
                             usedSmartPairing: usedSmart)
    }

    /// 行级文字差异：把两页的行数组做 LCS 对齐，连续删除/插入合并为 changed + 字符级 diff。
    public static func diffLines(_ left: [TextLineBox], _ right: [TextLineBox], pageIndex: Int) -> [TextDiff] {
        let lNorm = left.map { TextDiffEngine.normalizeLine($0.text) }
        let rNorm = right.map { TextDiffEngine.normalizeLine($0.text) }
        let ops = TextDiffEngine.diffLines(lNorm, rNorm)
        var out: [TextDiff] = []
        var idx = 0
        while idx < ops.count {
            let op = ops[idx].op
            if op == .equal { idx += 1; continue }
            // 收集连续的 delete + insert 块（合并为 changed）
            var dels: [(Int, TextLineBox)] = []
            var ins: [(Int, TextLineBox)] = []
            while idx < ops.count && ops[idx].op != .equal {
                if ops[idx].op == .delete, let oi = ops[idx].oldIndex, oi < left.count {
                    dels.append((oi, left[oi]))
                } else if ops[idx].op == .insert, let ni = ops[idx].newIndex, ni < right.count {
                    ins.append((ni, right[ni]))
                }
                idx += 1
            }
            let pairCount = min(dels.count, ins.count)
            for k in 0..<pairCount {
                let old = dels[k].1, new = ins[k].1
                let sim = TextDiffEngine.similarity(lNorm[dels[k].0], rNorm[ins[k].0])
                let chars = TextDiffEngine.diffChars(old: old.text, new: new.text)
                out.append(TextDiff(pageIndex: pageIndex, kind: .changed, oldText: old.text, newText: new.text,
                                    oldBounds: old.bounds, newBounds: new.bounds, charDiffs: chars, similarity: sim))
            }
            if dels.count > pairCount {
                for k in pairCount..<dels.count {
                    out.append(TextDiff(pageIndex: pageIndex, kind: .removed, oldText: dels[k].1.text, oldBounds: dels[k].1.bounds))
                }
            }
            if ins.count > pairCount {
                for k in pairCount..<ins.count {
                    out.append(TextDiff(pageIndex: pageIndex, kind: .added, newText: ins[k].1.text, newBounds: ins[k].1.bounds))
                }
            }
        }
        return out
    }

    /// 比较两张图（兼容旧接口：统一转 RGBA8 后按最大尺寸/采样比较）。
    static func pixelDifference(_ a: CGImage, _ b: CGImage) -> Double {
        return VisualDiff.diffMask(left: a, right: b, threshold: 24).ratio
    }
}

/// 对比报告导出：Markdown / JSON / PDF（高亮差异页）。
public enum DiffReportWriter {

    /// 生成 Markdown 报告。
    public static func markdown(result: PDFCompareService.CompareResult, leftName: String = "A.pdf",
                                rightName: String = "B.pdf") -> String {
        var s = "# PDF 对比报告\n\n"
        s += "- 基准文档：\(leftName)（\(result.leftPageCount) 页）\n"
        s += "- 对比文档：\(rightName)（\(result.rightPageCount) 页）\n"
        s += "- 结果：共 \(result.totalPages) 页，一致 \(result.identicalPages) 页，差异 \(result.changedPages) 页"
        s += result.usedSmartPairing ? "（智能配对）\n\n" : "\n\n"
        for d in result.differences {
            s += "## 第 \(d.pageIndex + 1) 页\n\n"
            s += "- 状态：\(d.status)\n"
            s += "- 差异比例：\(d.percentText)\n"
            s += "- 文本：\(d.textSummary)\n"
            for td in d.textDiffs {
                switch td.kind {
                case .added: s += "- `+` 新增：\(td.newText ?? "")\n"
                case .removed: s += "- `-` 删除：\(td.oldText ?? "")\n"
                case .changed:
                    let detail = td.charDiffs.map { c -> String in
                        switch c.op {
                        case .equal: return c.text
                        case .insert: return "[+\(c.text)+]"
                        case .delete: return "[-\(c.text)-]"
                        }
                    }.joined()
                    s += "- `~` 修改：\(td.oldText ?? "") → \(td.newText ?? "")（字符级：\(detail)）\n"
                }
            }
            s += "\n"
        }
        return s
    }

    /// 生成 JSON 报告（结构稳定，UI 与 CLI 共用）。
    public static func jsonData(result: PDFCompareService.CompareResult, leftName: String = "A.pdf",
                                rightName: String = "B.pdf") throws -> Data {
        struct PageDTO: Codable {
            let page: Int
            let leftPage: Int?
            let rightPage: Int?
            let status: String
            let differenceRatio: Double
            let textSummary: String
            let onlyLeft: Bool
            let onlyRight: Bool
            let textDiffs: [TextDiffDTO]
        }
        struct TextDiffDTO: Codable {
            let kind: String
            let oldText: String?
            let newText: String?
            let oldBounds: [Double]?
            let newBounds: [Double]?
            let similarity: Double
            let charDiffs: [CharDiff]
        }
        func rectArr(_ r: CGRect?) -> [Double]? {
            guard let r else { return nil }
            return [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        }
        let pages = result.allPages.map { d in
            PageDTO(page: d.pageIndex + 1, leftPage: d.leftPageIndex.map { $0 + 1 }, rightPage: d.rightPageIndex.map { $0 + 1 },
                    status: d.status, differenceRatio: d.differenceRatio, textSummary: d.textSummary,
                    onlyLeft: d.onlyLeft, onlyRight: d.onlyRight,
                    textDiffs: d.textDiffs.map { t in
                        TextDiffDTO(kind: t.kind.rawValue, oldText: t.oldText, newText: t.newText,
                                    oldBounds: rectArr(t.oldBounds), newBounds: rectArr(t.newBounds),
                                    similarity: t.similarity, charDiffs: t.charDiffs)
                    })
        }
        struct ReportDTO: Codable {
            let left: String
            let right: String
            let leftPageCount: Int
            let rightPageCount: Int
            let totalPages: Int
            let identicalPages: Int
            let changedPages: Int
            let smartPairing: Bool
            let pages: [PageDTO]
        }
        let report = ReportDTO(left: leftName, right: rightName, leftPageCount: result.leftPageCount,
                               rightPageCount: result.rightPageCount, totalPages: result.totalPages,
                               identicalPages: result.identicalPages, changedPages: result.changedPages,
                               smartPairing: result.usedSmartPairing, pages: pages)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(report)
    }

    /// 生成高亮批注 PDF 报告：在右文档副本的差异行位置添加高亮批注并输出（不改动原文件）。
    public static func highlightPDF(rightURL: URL, result: PDFCompareService.CompareResult,
                                    outputURL: URL, password: String? = nil) throws {
        let doc = try PDFDocumentService.open(url: rightURL, password: password)
        for td in result.textDiffs {
            let rightPage = td.pageIndex
            guard rightPage >= 0, rightPage < doc.pageCount, let page = doc.page(at: rightPage) else { continue }
            let rect = td.newBounds ?? td.oldBounds
            guard let r = rect, r.width > 0.5, r.height > 0.5 else { continue }
            let color: AnnotationColor = td.kind == .added ? .green : (td.kind == .removed ? .pink : .yellow)
            AnnotationService.addHighlight(page: page, rect: r.insetBy(dx: -2, dy: -2), color: color,
                                           note: td.kind == .changed ? "修改：\(td.oldText ?? "") → \(td.newText ?? "")" : td.kind.rawValue)
        }
        guard doc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
    }
}

