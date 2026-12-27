// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import PDFConvertKit
import Vision
import CoreGraphics
import AppKit

/// #16 发票 / 单据智能识别与拼版。
public enum InvoiceService {

    public enum InvoiceKind: String, Codable, Sendable, CaseIterable {
        case vatSpecial       // 增值税专用发票
        case vatGeneral       // 增值税普通发票
        case electronic       // 电子发票（数电票）
        case receipt          // 收据 / 小票
        case itinerary        // 行程单（航空/铁路）
        case unknown
        public var displayName: String {
            switch self {
            case .vatSpecial: return "增值税专用发票"
            case .vatGeneral: return "增值税普通发票"
            case .electronic: return "电子发票"
            case .receipt: return "收据"
            case .itinerary: return "行程单"
            case .unknown: return "未知/其他单据"
            }
        }
    }

    public struct InvoiceInfo: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var sourcePath: String
        public var pageIndex: Int
        public var kind: InvoiceKind
        public var invoiceNumber: String
        public var invoiceCode: String
        public var date: String
        public var amount: Double?
        public var tax: Double?
        public var seller: String
        public var buyer: String
        public var confidence: Double
        /// 是否横向发票（拼版时自动旋转）
        public var isLandscape: Bool
        public init(id: String = UUID().uuidString, sourcePath: String, pageIndex: Int, kind: InvoiceKind,
                    invoiceNumber: String, invoiceCode: String = "", date: String = "", amount: Double? = nil,
                    tax: Double? = nil, seller: String = "", buyer: String = "", confidence: Double = 0.8,
                    isLandscape: Bool = false) {
            self.id = id; self.sourcePath = sourcePath; self.pageIndex = pageIndex; self.kind = kind
            self.invoiceNumber = invoiceNumber; self.invoiceCode = invoiceCode; self.date = date
            self.amount = amount; self.tax = tax; self.seller = seller; self.buyer = buyer
            self.confidence = confidence; self.isLandscape = isLandscape
        }
    }

    // MARK: - 识别

    /// 识别单页单据类型与字段。
    public static func recognize(page: PDFPage, sourcePath: String, pageIndex: Int,
                                 allowOCR: Bool = true) -> InvoiceInfo {
        var text = page.string ?? ""
        var usedOCR = false
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 && allowOCR {
            let lines = PageTextLinesForInvoice.lines(page)
            text = lines.joined(separator: "\n")
            usedOCR = !lines.isEmpty
        }
        let score = classify(text: text, page: page)
        let extraction = ContentFieldExtractor.extract(text: text, rules: FieldRuleSet.invoice.rules)
        let number = extraction.fields["发票号码"]?.value ?? ""
        let code = extraction.fields["发票代码"]?.value ?? ""
        let dateRaw = extraction.fields["开票日期"]?.value ?? extraction.fields["日期"]?.value ?? ""
        let date = normalizeDate(dateRaw)
        let amountStr = extraction.fields["价税合计"]?.value ?? extraction.fields["金额"]?.value ?? ""
        let taxStr = extraction.fields["税额"]?.value ?? ""
        let disp = page.gerbeeDisplaySize
        return InvoiceInfo(sourcePath: sourcePath, pageIndex: pageIndex, kind: score.kind,
                           invoiceNumber: number, invoiceCode: code, date: date,
                           amount: Double(amountStr.replacingOccurrences(of: ",", with: "")),
                           tax: Double(taxStr.replacingOccurrences(of: ",", with: "")),
                           seller: extraction.fields["销售方名称"]?.value ?? "",
                           buyer: extraction.fields["购买方名称"]?.value ?? "",
                           confidence: score.confidence * (usedOCR ? 0.85 : 1.0),
                           isLandscape: disp.width > disp.height)
    }

    static func classify(text: String, page: PDFPage) -> (kind: InvoiceKind, confidence: Double) {
        var score = 0.0
        if text.contains("专用发票") { return (.vatSpecial, 0.95) }
        if text.contains("电子发票") || text.contains("数电票") || text.contains("全电发票") { return (.electronic, 0.9) }
        if text.contains("普通发票") || text.contains("增值税") { return (.vatGeneral, 0.88) }
        if text.contains("行程单") || text.contains("航空运输电子客票") { return (.itinerary, 0.88) }
        if text.contains("收据") || text.contains("小票") { return (.receipt, 0.8) }
        let keywords = ["发票代码", "发票号码", "购买方", "销售方", "价税合计", "开票日期", "税额"]
        for kw in keywords where text.contains(kw) { score += 1 }
        let disp = page.gerbeeDisplaySize
        // 常见发票版式：约 210×140mm / 210×297mm
        if abs(disp.width - 595) < 30 || abs(disp.height - 396) < 40 || abs(disp.width - 842) < 40 { score += 0.5 }
        let confidence = min(1.0, 0.5 + score * 0.08)
        if score >= 2 { return (.electronic, confidence) }
        if score >= 1 { return (.unknown, 0.5) }
        return (.unknown, 0.3)
    }

    static func normalizeDate(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-").replacingOccurrences(of: "日", with: "")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
        let parts = cleaned.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return raw }
        return String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2])
    }

    /// 识别一批 PDF（每个文件的所有页，或指定页）。
    public static func recognize(urls: [URL], allowOCR: Bool = true, password: String? = nil,
                                 progress: ProgressHandler? = nil) throws -> [InvoiceInfo] {
        var results: [InvoiceInfo] = []
        var total = 0
        var docs: [(URL, PDFDocument)] = []
        for u in urls {
            let d = try PDFDocumentService.open(url: u, password: password)
            docs.append((u, d))
            total += d.pageCount
        }
        var done = 0
        for (u, doc) in docs {
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let info = recognize(page: page, sourcePath: u.path, pageIndex: i, allowOCR: allowOCR)
                // 没有发票号码且不像发票的页：跳过（但保留? 对拼版来说每页都是单据，保留并标 unknown）
                results.append(info)
                done += 1
                progress?(Double(done) / Double(max(1, total)))
            }
        }
        return results
    }

    // MARK: - 拼版

    public enum SortOrder: String, CaseIterable, Sendable, Codable {
        case amount
        case date
        case order
        public var displayName: String {
            switch self { case .amount: return "按金额从大到小"; case .date: return "按日期"; case .order: return "按原顺序" }
        }
    }

    public struct PackOptions: Sendable {
        public var perSheet: Int
        public var paperSize: CGSize
        public var landscape: Bool
        public var gap: CGFloat
        public var margin: CGFloat
        public var sort: SortOrder
        public var sortDescending: Bool
        public var trimWhitespace: Bool
        public var drawSeparator: Bool
        public var showSummary: Bool
        public var showInvoiceLabel: Bool
        public var allowOCR: Bool

        public init(perSheet: Int = 4, paperSize: CGSize = CGSize(width: 595.28, height: 841.89),
                    landscape: Bool = false, gap: CGFloat = 6, margin: CGFloat = 18,
                    sort: SortOrder = .order, sortDescending: Bool = true,
                    trimWhitespace: Bool = true, drawSeparator: Bool = true,
                    showSummary: Bool = true, showInvoiceLabel: Bool = true, allowOCR: Bool = true) {
            self.perSheet = max(1, perSheet)
            self.paperSize = paperSize
            self.landscape = landscape
            self.gap = gap
            self.margin = margin
            self.sort = sort
            self.sortDescending = sortDescending
            self.trimWhitespace = trimWhitespace
            self.drawSeparator = drawSeparator
            self.showSummary = showSummary
            self.showInvoiceLabel = showInvoiceLabel
            self.allowOCR = allowOCR
        }

        /// 计算网格列 × 行（给定每张页数）。
        public var grid: (columns: Int, rows: Int) {
            let n = perSheet
            switch n {
            case 1: return (1, 1)
            case 2: return (2, 1)
            case 3: return (3, 1)
            case 4: return (2, 2)
            case 6: return (2, 3)
            case 8: return (2, 4)
            case 9: return (3, 3)
            default:
                let cols = Int(ceil(sqrt(Double(n))))
                let rows = Int(ceil(Double(n) / Double(cols)))
                return (cols, rows)
            }
        }
    }

    public struct PackResult: Sendable {
        public var outputURL: URL
        public var sheetCount: Int
        public var invoiceCount: Int
        public var totalAmount: Double
        public var invoices: [InvoiceInfo]
    }

    /// 发票拼版：把多张发票排到 A4/A5 纸张（自动旋转、裁白边、缩放到单元格、可选分隔线与汇总）。
    @discardableResult
    public static func pack(urls: [URL], outputURL: URL, options: PackOptions = PackOptions(),
                            password: String? = nil, progress: ProgressHandler? = nil) throws -> PackResult {
        let infos = try recognize(urls: urls, allowOCR: options.allowOCR, password: password)
        return try pack(invoices: infos, outputURL: outputURL, options: options, password: password, progress: progress)
    }

    /// 拼版（使用已识别/已人工修正的 InvoiceInfo 列表）。
    @discardableResult
    public static func pack(invoices: [InvoiceInfo], outputURL: URL, options: PackOptions = PackOptions(),
                            password: String? = nil, progress: ProgressHandler? = nil) throws -> PackResult {
        guard !invoices.isEmpty else { throw PDFEngineError.emptyDocument }
        // 排序
        var ordered = invoices
        switch options.sort {
        case .amount: ordered.sort { ($0.amount ?? 0) > ($1.amount ?? 0) }
        case .date: ordered.sort { $0.date > $1.date }
        case .order: break
        }
        if !options.sortDescending && options.sort != .order { ordered.reverse() }
        // 打开所有源文档
        var docCache: [String: PDFDocument] = [:]
        func doc(for path: String) throws -> PDFDocument {
            if let d = docCache[path] { return d }
            let d = try PDFDocumentService.open(url: URL(fileURLWithPath: path), password: password)
            docCache[path] = d
            return d
        }
        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        let grid = options.grid
        let geom = SheetGeometry(paperSize: sheetSize, columns: grid.columns, rows: grid.rows,
                                 margin: options.margin, gap: options.gap)
        guard geom.isValid else { throw PDFEngineError.invalidSelection("纸张过小或边距/间距过大") }
        var defaultBox = CGRect(origin: .zero, size: sheetSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        let perSheet = grid.columns * grid.rows
        let totalAmount = ordered.compactMap { $0.amount }.reduce(0, +)
        let sheetCount = Int(ceil(Double(ordered.count) / Double(perSheet)))
        for s in 0..<sheetCount {
            var box = CGRect(origin: .zero, size: sheetSize)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(box)
            let start = s * perSheet
            let end = min(ordered.count, start + perSheet)
            var sheetAmount = 0.0
            for idx in start..<end {
                let info = ordered[idx]
                let slot = idx - start
                let cell = geom.cellRect(slot: slot)
                guard let d = try? doc(for: info.sourcePath),
                      let page = d.page(at: min(max(0, info.pageIndex), max(0, d.pageCount - 1))) else { continue }
                // 标签区（发票号 + 金额）
                var labelH: CGFloat = 0
                if options.showInvoiceLabel {
                    labelH = 12
                    let label = [info.invoiceNumber, info.amount.map { String(format: "%.2f", $0) } ?? ""].filter { !$0.isEmpty }.joined(separator: "  ")
                    if !label.isEmpty {
                        let attr = NSAttributedString(string: label, attributes: [
                            .font: NSFont.systemFont(ofSize: 7), .foregroundColor: NSColor.darkGray])
                        let line = CTLineCreateWithAttributedString(attr)
                        ctx.saveGState()
                        ctx.textPosition = CGPoint(x: cell.minX + 2, y: cell.minY + 2)
                        CTLineDraw(line, ctx)
                        ctx.restoreGState()
                    }
                }
                let contentRect = CGRect(x: cell.minX, y: cell.minY + labelH, width: cell.width, height: cell.height - labelH)
                // 计算裁白边后内容区域：原页显示尺寸；trimWhitespace 开启时按像素内容包围盒裁去四周白边
                let disp = page.gerbeeDisplaySize
                let trimRect = options.trimWhitespace ? (Self.contentBoundingBox(page: page, displaySize: disp) ?? CGRect(origin: .zero, size: disp))
                                                      : CGRect(origin: .zero, size: disp)
                let trimW = max(1, trimRect.width), trimH = max(1, trimRect.height)
                // 自动旋转：纵向单元格放横向发票（或相反）时旋转 90°
                let pageLandscape = trimW > trimH
                let cellLandscape = contentRect.width > contentRect.height
                let rotation = pageLandscape != cellLandscape ? 90 : 0
                let effW = rotation == 0 ? trimW : trimH
                let effH = rotation == 0 ? trimH : trimW
                let scale = min(contentRect.width / effW, contentRect.height / effH)
                let cx = contentRect.midX, cy = contentRect.midY
                ctx.saveGState()
                ctx.clip(to: contentRect)
                var t = CGAffineTransform.identity
                t = t.translatedBy(x: cx, y: cy)
                if rotation != 0 { t = t.rotated(by: -CGFloat(rotation) * .pi / 180) }
                t = t.scaledBy(x: scale, y: scale)
                t = t.translatedBy(x: -trimRect.midX, y: -trimRect.midY)
                ctx.concatenate(t)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
                if options.drawSeparator {
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.setLineWidth(0.5)
                    ctx.stroke(cell.insetBy(dx: 0.25, dy: 0.25))
                }
                sheetAmount += info.amount ?? 0
            }
            // 页脚汇总（总计 / 本页合计）
            if options.showSummary {
                let footer = String(format: "本页合计：%.2f    总计：%.2f（共 %d 张）", sheetAmount, totalAmount, ordered.count)
                let attr = NSAttributedString(string: footer, attributes: [
                    .font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor.black])
                let line = CTLineCreateWithAttributedString(attr)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                ctx.saveGState()
                ctx.textPosition = CGPoint(x: pageW - options.margin - bounds.width, y: max(3, (options.margin - bounds.height) / 2))
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
            progress?(Double(s + 1) / Double(sheetCount))
        }
        ctx.closePDF()
        progress?(1.0)
        return PackResult(outputURL: outputURL, sheetCount: sheetCount, invoiceCount: ordered.count,
                          totalAmount: totalAmount, invoices: ordered)
    }

    /// 基于页面渲染像素估算非白内容包围盒（PDF 显示坐标，原点左下）；全白页返回 nil。
    static func contentBoundingBox(page: PDFPage, displaySize: CGSize) -> CGRect? {
        let maxDim: CGFloat = 240
        guard let cg = PDFExtrasSupport.renderRGB(page: page, dpi: 72, maxPixelDimension: maxDim) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, let provider = cg.dataProvider, let data = provider.data,
              let ptr = CFDataGetBytePtr(data) else { return nil }
        let bpr = cg.bytesPerRow
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let off = y * bpr + x * 4
                let r = Int(ptr[off]), g = Int(ptr[off + 1]), b = Int(ptr[off + 2])
                if r < 245 || g < 245 || b < 245 {
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let sx = displaySize.width / CGFloat(w), sy = displaySize.height / CGFloat(h)
        let x0 = max(0, CGFloat(minX) * sx - displaySize.width * 0.01)
        let y0 = max(0, displaySize.height - CGFloat(maxY + 1) * sy - displaySize.height * 0.01)
        let x1 = min(displaySize.width, CGFloat(maxX + 1) * sx + displaySize.width * 0.01)
        let y1 = min(displaySize.height, displaySize.height - CGFloat(minY) * sy + displaySize.height * 0.01)
        let rect = CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
        if rect.width > displaySize.width * 0.97 && rect.height > displaySize.height * 0.97 {
            return CGRect(origin: .zero, size: displaySize)
        }
        return rect
    }
}

/// 发票 OCR 行提取（PDFKit 文本为空时）。
private enum PageTextLinesForInvoice {
    static func lines(_ page: PDFPage) -> [String] {
        guard let cg = Rasterizer.render(page: page, dpi: 200) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        let h = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? h.perform([req])) != nil else { return [] }
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }


}
