// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics

/// 奇偶页交错合并（适配仅支持单面打印的设备）：
/// 把「奇数页文档（正面）」与「偶数页文档（背面）」按 `奇1, 偶1, 奇2, 偶2 …` 交错输出；
/// 也支持从同一文档先拆分奇偶页再交错。
public enum InterleaveService {

    /// 页数不等时的处理策略。
    public enum UnevenPolicy: String, CaseIterable, Sendable, Codable {
        case pad        // 补空白页（与相邻页同尺寸）
        case truncate   // 截断到较短一侧
        case error      // 报错

        public var displayName: String {
            switch self {
            case .pad: return "补空白页"
            case .truncate: return "截断到较短一侧"
            case .error: return "报错"
            }
        }
    }

    /// 输出页条目：来源页（nil = 空白页）+ 附加旋转。
    public struct Slot: Sendable, Equatable, Codable {
        public var sourceIndex: Int?
        public var rotation: Int
        public var isOddSide: Bool
        public init(sourceIndex: Int?, rotation: Int = 0, isOddSide: Bool) {
            self.sourceIndex = sourceIndex
            self.rotation = rotation
            self.isOddSide = isOddSide
        }
    }

    public struct Options: Sendable {
        public var flipBack: Bool
        public var uneven: UnevenPolicy
        public init(flipBack: Bool = false, uneven: UnevenPolicy = .pad) {
            self.flipBack = flipBack
            self.uneven = uneven
        }
    }

    public struct Result: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        public var oddCount: Int
        public var evenCount: Int
        public var paddedBlankCount: Int
        public var sizeWarnings: [String]
    }

    /// 计算交错后的页序（纯函数，便于单测与 UI 预览）。
    /// - Parameters:
    ///   - oddCount: 奇数页文档页数
    ///   - evenCount: 偶数页文档页数
    ///   - policy: 页数不等处理
    ///   - flipBack: 背面（偶数页）是否旋转 180°
    public static func plan(oddCount: Int, evenCount: Int, policy: UnevenPolicy,
                            flipBack: Bool) throws -> [Slot] {
        guard oddCount > 0 || evenCount > 0 else { throw PDFEngineError.emptyDocument }
        var nOdd = oddCount, nEven = evenCount
        if nOdd != nEven {
            switch policy {
            case .error:
                throw PDFEngineError.invalidSelection("奇偶页数量不一致（奇 \(oddCount) 页 / 偶 \(evenCount) 页）")
            case .truncate:
                let m = min(nOdd, nEven)
                nOdd = m; nEven = m
            case .pad:
                let m = max(nOdd, nEven)
                nOdd = m; nEven = m
            }
        }
        let backRotation = flipBack ? 180 : 0
        var slots: [Slot] = []
        for i in 0..<max(nOdd, nEven) {
            slots.append(Slot(sourceIndex: i < oddCount ? i : nil, rotation: 0, isOddSide: true))
            slots.append(Slot(sourceIndex: i < evenCount ? i : nil, rotation: backRotation, isOddSide: false))
        }
        return slots
    }

    /// 两文件交错合并。输出新文件，原文件不被修改；两侧页面尺寸不一致时返回警告。
    @discardableResult
    public static func interleave(odd: URL, even: URL, outputURL: URL, options: Options = Options(),
                                  password: String? = nil, evenPassword: String? = nil,
                                  progress: ProgressHandler? = nil) throws -> Result {
        // 图片输入：直接作为单页文档处理（支持 PDF 或图片），避免 PDFDocumentService.open 先失败导致图片分支不可达
        if ImageSupport.isSupportedImage(odd) || ImageSupport.isSupportedImage(even) {
            return try interleaveWithImages(odd: odd, even: even, outputURL: outputURL, options: options,
                                            password: password, evenPassword: evenPassword, progress: progress)
        }
        let oddDoc = try PDFDocumentService.open(url: odd, password: password)
        let evenDoc = try PDFDocumentService.open(url: even, password: evenPassword ?? password)
        let oddTotal = oddDoc.pageCount, evenTotal = evenDoc.pageCount
        guard oddTotal > 0, evenTotal > 0 else { throw PDFEngineError.emptyDocument }
        let slots = try plan(oddCount: oddTotal, evenCount: evenTotal, policy: options.uneven, flipBack: options.flipBack)
        let warnings = sizeWarnings(oddDoc: oddDoc, evenDoc: evenDoc, oddCount: oddTotal, evenCount: evenTotal)
        let padded = slots.filter { $0.sourceIndex == nil }
        let oddCount = slots.filter { $0.isOddSide && $0.sourceIndex != nil }.count
        let evenCount = slots.filter { !$0.isOddSide && $0.sourceIndex != nil }.count

        let fm = FileManager.default
        let outDoc = PDFDocument()
        let blankSource: URL? = odd
        for slot in slots {
            let page: PDFPage?
            if let idx = slot.sourceIndex {
                let doc = slot.isOddSide ? oddDoc : evenDoc
                guard idx >= 0, idx < doc.pageCount, let src = doc.page(at: idx), let copied = copyPage(src) else {
                    throw PDFEngineError.invalidPageIndex(idx)
                }
                if slot.rotation != 0 {
                    copied.rotation = ((copied.rotation + slot.rotation) % 360 + 360) % 360
                }
                page = copied
            } else {
                let size = adjacentSize(oddDoc: oddDoc, evenDoc: evenDoc, oddCount: oddTotal, evenCount: evenTotal,
                                        slotIndex: slots.firstIndex(of: slot) ?? 0)
                page = try makeBlankPage(size: size)
            }
            guard let page else { throw PDFEngineError.cannotOpen("无法构造交错页") }
            outDoc.insert(page, at: outDoc.pageCount)
            progress?(Double(outDoc.pageCount) / Double(slots.count))
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        progress?(1.0)
        _ = fm; _ = blankSource
        return Result(outputURL: outputURL, pageCount: outDoc.pageCount, oddCount: oddCount,
                      evenCount: evenCount, paddedBlankCount: padded.count, sizeWarnings: warnings)
    }

    /// 同一文档「先拆奇偶页，再交错」：
    /// 奇数页取自 `oddIndices`（默认 0,2,4…），偶数页取自 `evenIndices`（默认 1,3,5…），交错输出。
    @discardableResult
    public static func interleaveSingle(source: URL, outputURL: URL, oddPages: [Int]? = nil,
                                        evenPages: [Int]? = nil, options: Options = Options(),
                                        password: String? = nil,
                                        progress: ProgressHandler? = nil) throws -> Result {
        let doc = try PDFDocumentService.open(url: source, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let odds = (oddPages ?? Array(stride(from: 0, to: total, by: 2))).filter { $0 >= 0 && $0 < total }
        let evens = (evenPages ?? Array(stride(from: 1, to: total, by: 2))).filter { $0 >= 0 && $0 < total }
        let slots = try plan(oddCount: odds.count, evenCount: evens.count, policy: options.uneven, flipBack: options.flipBack)
        let outDoc = PDFDocument()
        for slot in slots {
            if let idx = slot.sourceIndex {
                let sourceIdx = slot.isOddSide ? odds[idx] : evens[idx]
                guard let src = doc.page(at: sourceIdx), let copied = copyPage(src) else {
                    throw PDFEngineError.invalidPageIndex(sourceIdx)
                }
                if slot.rotation != 0 {
                    copied.rotation = ((copied.rotation + slot.rotation) % 360 + 360) % 360
                }
                outDoc.insert(copied, at: outDoc.pageCount)
            } else {
                let logical = outDoc.pageCount / 2
                let sourceIdx: Int?
                if outDoc.pageCount % 2 == 0 {
                    sourceIdx = logical < odds.count ? odds[logical] : odds.last
                } else {
                    sourceIdx = logical < evens.count ? evens[logical] : evens.last
                }
                let size = sourceIdx.flatMap { doc.page(at: $0)?.gerbeeDisplaySize }
                    ?? doc.page(at: 0)?.gerbeeDisplaySize ?? CGSize(width: 595, height: 842)
                let page = try makeBlankPage(size: size)
                outDoc.insert(page, at: outDoc.pageCount)
            }
            progress?(Double(outDoc.pageCount) / Double(slots.count))
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        progress?(1.0)
        return Result(outputURL: outputURL, pageCount: outDoc.pageCount,
                      oddCount: slots.filter { $0.isOddSide && $0.sourceIndex != nil }.count,
                      evenCount: slots.filter { !$0.isOddSide && $0.sourceIndex != nil }.count,
                      paddedBlankCount: slots.filter { $0.sourceIndex == nil }.count,
                      sizeWarnings: singleSizeWarnings(doc: doc, oddIndices: odds, evenIndices: evens))
    }

    /// 生成指定尺寸的空白页。
    private static func makeBlankPage(size: CGSize) throws -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed("空白页构造失败")
        }
        ctx.beginPDFPage(nil)
        ctx.endPDFPage()
        ctx.closePDF()
        guard let doc = PDFDocument(data: data as Data), let p = doc.page(at: 0) else {
            throw PDFEngineError.writeFailed("空白页构造失败")
        }
        return (p.copy() as? PDFPage) ?? p
    }

    private static func copyPage(_ page: PDFPage) -> PDFPage? {
        page.copy() as? PDFPage
    }

    /// 两侧至少一侧为图片：每张图片视为 1 页，按相同页序交错写出（支持补白）。
    private static func interleaveWithImages(odd: URL, even: URL, outputURL: URL, options: Options,
                                             password: String?, evenPassword: String?, progress: ProgressHandler?) throws -> Result {
        func loadDocs(_ url: URL, _ pw: String?) throws -> (doc: PDFDocument, pages: Int) {
            if ImageSupport.isSupportedImage(url) {
                let pages = try PDFPageBuilder.imagePages(url: url)
                let d = PDFDocument()
                for (idx, p) in pages.enumerated() {
                    d.insert(p, at: idx)
                }
                return (d, pages.count)
            }
            let d = try PDFDocumentService.open(url: url, password: pw)
            return (d, d.pageCount)
        }
        let (oddDoc, oddCount) = try loadDocs(odd, password)
        let (evenDoc, evenCount) = try loadDocs(even, evenPassword ?? password)
        guard oddCount > 0, evenCount > 0 else { throw PDFEngineError.emptyDocument }
        let slots = try plan(oddCount: oddCount, evenCount: evenCount, policy: options.uneven, flipBack: options.flipBack)
        let warnings = sizeWarnings(oddDoc: oddDoc, evenDoc: evenDoc, oddCount: oddCount, evenCount: evenCount)
        let outDoc = PDFDocument()
        var blankCount = 0
        for (si, slot) in slots.enumerated() {
            if let idx = slot.sourceIndex {
                let doc = slot.isOddSide ? oddDoc : evenDoc
                guard let src = doc.page(at: idx), let copied = copyPage(src) else { throw PDFEngineError.invalidPageIndex(idx) }
                if slot.rotation != 0 { copied.rotation = ((copied.rotation + slot.rotation) % 360 + 360) % 360 }
                outDoc.insert(copied, at: outDoc.pageCount)
            } else {
                let size = adjacentSize(oddDoc: oddDoc, evenDoc: evenDoc, oddCount: oddCount, evenCount: evenCount, slotIndex: si)
                outDoc.insert(try makeBlankPage(size: size), at: outDoc.pageCount)
                blankCount += 1
            }
            progress?(Double(outDoc.pageCount) / Double(slots.count))
        }
        guard outDoc.write(to: outputURL) else { throw PDFEngineError.writeFailed(outputURL.lastPathComponent) }
        progress?(1.0)
        return Result(outputURL: outputURL, pageCount: outDoc.pageCount,
                      oddCount: slots.filter { $0.isOddSide && $0.sourceIndex != nil }.count,
                      evenCount: slots.filter { !$0.isOddSide && $0.sourceIndex != nil }.count,
                      paddedBlankCount: blankCount, sizeWarnings: warnings)
    }

    private static func adjacentSize(oddDoc: PDFDocument, evenDoc: PDFDocument, oddCount: Int, evenCount: Int, slotIndex: Int) -> CGSize {
        let isOddSlot = slotIndex % 2 == 0
        let logicalIndex = slotIndex / 2
        let doc = isOddSlot ? oddDoc : evenDoc
        let count = isOddSlot ? oddCount : evenCount
        let fallback = (isOddSlot ? oddDoc : evenDoc).page(at: 0)?.gerbeeDisplaySize
            ?? (isOddSlot ? evenDoc : oddDoc).page(at: 0)?.gerbeeDisplaySize
            ?? CGSize(width: 595, height: 842)
        if count > 0, logicalIndex >= 0, logicalIndex < doc.pageCount, let p = doc.page(at: logicalIndex) {
            return p.gerbeeDisplaySize
        }
        return (doc.page(at: max(0, min(count - 1, doc.pageCount - 1)))?.gerbeeDisplaySize) ?? fallback
    }

    /// 两侧页面尺寸不一致警告：逐页比对配对页（奇侧第 i 页 vs 偶侧第 i 页），列出全部不一致页。
    private static func sizeWarnings(oddDoc: PDFDocument, evenDoc: PDFDocument, oddCount: Int, evenCount: Int) -> [String] {
        guard oddCount > 0, evenCount > 0 else { return [] }
        var warnings: [String] = []
        for i in 0..<min(oddCount, evenCount) {
            guard let op = oddDoc.page(at: i), let ep = evenDoc.page(at: i) else { continue }
            let os = op.gerbeeDisplaySize, es = ep.gerbeeDisplaySize
            if abs(os.width - es.width) > 1 || abs(os.height - es.height) > 1 {
                warnings.append(String(format: "第 %d 对页面尺寸不一致：奇 %.0f×%.0f pt / 偶 %.0f×%.0f pt，混排打印可能错位", i + 1, os.width, os.height, es.width, es.height))
            }
        }
        return warnings
    }

    private static func singleSizeWarnings(doc: PDFDocument, oddIndices: [Int], evenIndices: [Int]) -> [String] {
        var warnings: [String] = []
        for i in 0..<min(oddIndices.count, evenIndices.count) {
            guard let op = doc.page(at: oddIndices[i]), let ep = doc.page(at: evenIndices[i]) else { continue }
            let os = op.gerbeeDisplaySize, es = ep.gerbeeDisplaySize
            if abs(os.width - es.width) > 1 || abs(os.height - es.height) > 1 {
                warnings.append(String(format: "第 %d 对页面尺寸不一致：奇 %.0f×%.0f pt / 偶 %.0f×%.0f pt", i + 1, os.width, os.height, es.width, es.height))
            }
        }
        return warnings
    }
}
