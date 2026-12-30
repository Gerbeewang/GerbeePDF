// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CoreText

/// 栅格化压缩会话：缓存与 DPI 无关的页面几何/文本层，并对同一 DPI 的渲染结果做有界缓存。
/// - 渲染与 JPEG 编码在多个 worker 上并行执行（每个 worker 独立打开 PDFDocument，保证线程安全）；
/// - 组装 PDF 在单线程按页序写入（CGPDFContext 非线程安全）；
/// - 支持内存字节数预估（JPEG 字节和 + 恒定容器开销），避免精确求解每轮重复组装整本 PDF。
final class RasterCompressionSession: @unchecked Sendable {

    struct PreparedLine {
        let line: CTLine
        let origin: CGPoint
        let angle: CGFloat
        let scaleX: CGFloat
    }

    struct PageInfo {
        let box: CGRect
        let lines: [PreparedLine]
    }

    struct RenderedLevel {
        let dpi: CGFloat
        let images: [CGImage]
    }

    private let sourceURL: URL?
    private let password: String?
    private let fallbackDoc: PDFDocument
    private let fallbackLock = NSLock()
    private let keepTextLayer: Bool
    private let workerCount: Int

    let pageCount: Int
    private let pageInfos: [PageInfo]

    private let cacheLock = NSLock()
    private var levelCache: [Int: RenderedLevel] = [:]
    private var levelOrder: [Int] = []
    /// 位图缓存上限（约 512MB 像素数据），超出则不缓存新档位，避免高 DPI 大文档撑爆内存。
    private let maxCachedBitmapBytes = 512 * 1024 * 1024

    init(doc: PDFDocument, sourceURL: URL?, password: String?, keepTextLayer: Bool) {
        self.fallbackDoc = doc
        self.sourceURL = sourceURL
        self.password = password
        self.keepTextLayer = keepTextLayer
        self.pageCount = doc.pageCount
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        self.workerCount = max(1, min(min(cpus, 8), max(1, doc.pageCount)))

        var infos: [PageInfo] = []
        infos.reserveCapacity(doc.pageCount)
        for i in 0..<doc.pageCount {
            autoreleasepool {
                guard let page = doc.page(at: i) else {
                    infos.append(PageInfo(box: CGRect(x: 0, y: 0, width: 595, height: 842), lines: []))
                    return
                }
                let disp = page.gerbeeDisplaySize
                let box = CGRect(origin: .zero, size: disp)
                let lines = keepTextLayer ? Self.prepareTextLines(from: page) : []
                infos.append(PageInfo(box: box, lines: lines))
            }
        }
        self.pageInfos = infos
    }

    private static func cacheKey(for dpi: CGFloat) -> Int {
        Int((dpi * 100).rounded())
    }

    /// 获取指定 DPI 的整本页面渲染结果（命中缓存直接返回，否则并行渲染）。
    func renderedLevel(dpi: CGFloat, isCancelled: (() -> Bool)? = nil) throws -> RenderedLevel {
        let key = Self.cacheKey(for: dpi)
        cacheLock.lock()
        if let cached = levelCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let images: [CGImage]
        if sourceURL != nil, openWorkerDocument() != nil {
            do {
                images = try renderParallel(dpi: dpi, isCancelled: isCancelled)
            } catch PDFEngineError.cancelled {
                throw PDFEngineError.cancelled
            } catch {
                images = try renderSerial(dpi: dpi, isCancelled: isCancelled)
            }
        } else {
            images = try renderSerial(dpi: dpi, isCancelled: isCancelled)
        }

        // 估算像素内存占用，超限则不放入缓存（本次返回值照常使用）
        var totalBytes = 0
        for img in images { totalBytes += img.bytesPerRow * img.height }

        cacheLock.lock()
        if totalBytes <= maxCachedBitmapBytes {
            if levelCache[key] == nil {
                levelCache[key] = RenderedLevel(dpi: dpi, images: images)
                levelOrder.append(key)
            }
            // 最多保留 3 个 DPI 档位，避免多次二分 DPI 后内存膨胀
            while levelOrder.count > 3 {
                let evict = levelOrder.removeFirst()
                if evict != key { levelCache.removeValue(forKey: evict) }
            }
            let result = levelCache[key] ?? RenderedLevel(dpi: dpi, images: images)
            cacheLock.unlock()
            return result
        }
        cacheLock.unlock()
        return RenderedLevel(dpi: dpi, images: images)
    }

    private func openWorkerDocument() -> PDFDocument? {
        guard let url = sourceURL, let doc = PDFDocument(url: url) else { return nil }
        if doc.isLocked {
            guard let password, !password.isEmpty, doc.unlock(withPassword: password) else { return nil }
        }
        return doc
    }

    private func renderParallel(dpi: CGFloat, isCancelled: (() -> Bool)?) throws -> [CGImage] {
        let count = pageCount
        let slots = UnsafeMutablePointer<CGImage?>.allocate(capacity: count)
        slots.initialize(repeating: nil, count: count)
        defer {
            slots.deinitialize(count: count)
            slots.deallocate()
        }

        let errorBox = LockedErrorBox()
        let lock = NSLock()
        var nextIndex = 0

        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            guard let workerDoc = self.openWorkerDocument() else {
                errorBox.store(PDFEngineError.cannotOpen(sourceURL?.lastPathComponent ?? ""))
                return
            }
            while true {
                if isCancelled?() == true {
                    errorBox.store(PDFEngineError.cancelled)
                    return
                }
                if errorBox.hasError { return }

                lock.lock()
                let idx = nextIndex
                nextIndex += 1
                lock.unlock()
                if idx >= count { return }

                autoreleasepool {
                    guard let page = workerDoc.page(at: idx),
                          let cg = Rasterizer.render(page: page, dpi: dpi) else {
                        errorBox.store(PDFEngineError.writeFailed("第 \(idx + 1) 页渲染失败"))
                        return
                    }
                    slots[idx] = cg
                }
            }
        }

        if let err = errorBox.error { throw err }
        var out: [CGImage] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            guard let img = slots[i] else {
                throw PDFEngineError.writeFailed("第 \(i + 1) 页渲染失败")
            }
            out.append(img)
        }
        return out
    }

    private func renderSerial(dpi: CGFloat, isCancelled: (() -> Bool)?) throws -> [CGImage] {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        var out: [CGImage] = []
        out.reserveCapacity(pageCount)
        for i in 0..<pageCount {
            if isCancelled?() == true { throw PDFEngineError.cancelled }
            try autoreleasepool {
                guard let page = fallbackDoc.page(at: i),
                      let cg = Rasterizer.render(page: page, dpi: dpi) else {
                    throw PDFEngineError.writeFailed("第 \(i + 1) 页渲染失败")
                }
                out.append(cg)
            }
        }
        return out
    }

    /// 预估指定 DPI 下整本位图总字节数。
    func estimatedBitmapBytes(dpi: CGFloat) -> Int64 {
        let scale = Double(dpi) / 72.0
        var total = 0.0
        for info in pageInfos {
            total += Double(info.box.width) * scale * Double(info.box.height) * scale * 4.0
        }
        return Int64(total)
    }

    /// 流式压缩（分批并行渲染 + 并行 JPEG 编码 + 顺序组装），适合超大页数/超大页面文档，内存峰值有界。
    func streamCompress(dpi: CGFloat, quality: CGFloat, to outputURL: URL, isCancelled: (() -> Bool)? = nil) throws {
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF 文件")
        }
        var firstBox = pageInfos[0].box
        guard let ctx = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF 上下文")
        }
        let batchSize = 12
        var i = 0
        while i < pageCount {
            if isCancelled?() == true { throw PDFEngineError.cancelled }
            let end = min(pageCount, i + batchSize)
            var batchImages = [Int: CGImage]()
            let batchLock = NSLock()
            DispatchQueue.concurrentPerform(iterations: end - i) { offset in
                autoreleasepool {
                    let idx = i + offset
                    var cg: CGImage? = nil
                    if let wdoc = self.openWorkerDocument(), let page = wdoc.page(at: idx) {
                        cg = Rasterizer.render(page: page, dpi: dpi)
                    }
                    if cg == nil {
                        self.fallbackLock.lock()
                        if let page = self.fallbackDoc.page(at: idx) { cg = Rasterizer.render(page: page, dpi: dpi) }
                        self.fallbackLock.unlock()
                    }
                    batchLock.lock()
                    batchImages[idx] = cg
                    batchLock.unlock()
                }
            }
            for idx in i..<end {
                guard let cg = batchImages[idx], let data = Self.encodeJPEGData(cg, quality: quality),
                      let src = CGImageSourceCreateWithData(data as CFData, nil),
                      let jpegCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    throw PDFEngineError.writeFailed("第 \(idx + 1) 页压缩失败")
                }
                var box = pageInfos[idx].box
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                ctx.draw(jpegCG, in: box)
                if keepTextLayer {
                    Self.drawPreparedLines(pageInfos[idx].lines, in: ctx)
                }
                ctx.endPDFPage()
            }
            i = end
        }
        ctx.closePDF()
    }

    /// 对整本已渲染位图并行编码 JPEG，返回每页 JPEG 数据。
    func encodeJPEGs(for level: RenderedLevel, quality: CGFloat,
                     isCancelled: (() -> Bool)? = nil) throws -> [Data] {
        let q = max(0.05, min(1.0, quality))
        let count = level.images.count
        if count == 0 { return [] }
        let workers = max(1, min(workerCount, count))

        let slots = UnsafeMutablePointer<Data?>.allocate(capacity: count)
        slots.initialize(repeating: nil, count: count)
        defer {
            slots.deinitialize(count: count)
            slots.deallocate()
        }

        let errorBox = LockedErrorBox()
        let lock = NSLock()
        var nextIndex = 0

        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                if isCancelled?() == true {
                    errorBox.store(PDFEngineError.cancelled)
                    return
                }
                if errorBox.hasError { return }

                lock.lock()
                let idx = nextIndex
                nextIndex += 1
                lock.unlock()
                if idx >= count { return }

                autoreleasepool {
                    guard let data = Self.encodeJPEGData(level.images[idx], quality: q) else {
                        errorBox.store(PDFEngineError.writeFailed("第 \(idx + 1) 页 JPEG 编码失败"))
                        return
                    }
                    slots[idx] = data
                }
            }
        }

        if let err = errorBox.error { throw err }
        var out: [Data] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            guard let d = slots[i] else {
                throw PDFEngineError.writeFailed("第 \(i + 1) 页 JPEG 编码失败")
            }
            out.append(d)
        }
        return out
    }

    /// 在内存中组装 PDF（用于精确求解时验证字节数，或直接写小文档）。
    func buildPDFData(jpegs: [Data], isCancelled: (() -> Bool)? = nil) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw PDFEngineError.writeFailed("无法创建内存 PDF 数据消费者")
        }
        try writePDF(jpegs: jpegs, consumer: consumer, isCancelled: isCancelled)
        return data as Data
    }

    /// 把已编码的 JPEG 字节流组装为 PDF 文件（DCTDecode 直嵌，不二次解码重压缩）。
    func writePDF(jpegs: [Data], to outputURL: URL, isCancelled: (() -> Bool)? = nil) throws {
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF 文件")
        }
        try writePDF(jpegs: jpegs, consumer: consumer, isCancelled: isCancelled)
    }

    private func writePDF(jpegs: [Data], consumer: CGDataConsumer, isCancelled: (() -> Bool)?) throws {
        guard jpegs.count == pageCount, pageCount > 0 else {
            throw PDFEngineError.writeFailed("JPEG 页数与文档页数不一致")
        }
        var firstBox = pageInfos[0].box
        guard let ctx = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else {
            throw PDFEngineError.writeFailed("无法创建输出 PDF 上下文")
        }
        for i in 0..<pageCount {
            if isCancelled?() == true { throw PDFEngineError.cancelled }
            try autoreleasepool {
                let info = pageInfos[i]
                guard let src = CGImageSourceCreateWithData(jpegs[i] as CFData, nil),
                      let jpegCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    throw PDFEngineError.writeFailed("第 \(i + 1) 页 JPEG 解码失败")
                }
                var box = info.box
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                ctx.draw(jpegCG, in: box)
                if keepTextLayer {
                    Self.drawPreparedLines(info.lines, in: ctx)
                }
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    private static func encodeJPEGData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func prepareTextLines(from page: PDFPage) -> [PreparedLine] {
        struct Row {
            let text: String
            let origin: CGPoint
            let angle: CGFloat
            let fontSize: CGFloat
            let width: CGFloat
        }
        var rows: [Row] = []
        let mediaBox = page.bounds(for: .mediaBox)
        let displayTransform = page.transform(for: .mediaBox)
        let angle = atan2(displayTransform.b, displayTransform.a)
        if let whole = page.selection(for: mediaBox) {
            for line in whole.selectionsByLine() {
                let text = line.string ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let raw = line.bounds(for: page)
                guard raw.width > 0.5, raw.height > 0.5 else { continue }
                let baseline = CGPoint(x: raw.minX, y: raw.minY + raw.height * 0.15).applying(displayTransform)
                rows.append(Row(text: text, origin: baseline, angle: angle,
                                fontSize: max(4, raw.height * 0.8), width: raw.width))
            }
        }
        var prepared: [PreparedLine] = []
        prepared.reserveCapacity(rows.count)
        for row in rows {
            let font = NSFont.systemFont(ofSize: row.fontSize)
            let attr = NSAttributedString(string: row.text, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attr)
            let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            guard natural > 0 else { continue }
            prepared.append(PreparedLine(line: line, origin: row.origin, angle: row.angle, scaleX: row.width / natural))
        }
        return prepared
    }

    static func drawPreparedLines(_ lines: [PreparedLine], in ctx: CGContext) {
        guard !lines.isEmpty else { return }
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for item in lines {
            ctx.saveGState()
            ctx.translateBy(x: item.origin.x, y: item.origin.y)
            if item.angle != 0 { ctx.rotate(by: item.angle) }
            ctx.scaleBy(x: item.scaleX, y: 1)
            ctx.textPosition = .zero
            CTLineDraw(item.line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

/// 跨并发闭包共享错误与轻量计数的线程安全盒子。
private final class LockedErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: Error?

    var error: Error? {
        lock.lock(); defer { lock.unlock() }
        return _error
    }

    var hasError: Bool { error != nil }

    func store(_ err: Error) {
        lock.lock(); defer { lock.unlock() }
        if _error == nil { _error = err }
    }
}
