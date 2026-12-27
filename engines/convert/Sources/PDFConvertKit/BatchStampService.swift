// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import Vision

/// #15 批量盖章：把同一个章（或多枚章）盖到一批文档的指定页与指定位置。
/// 位置支持：九宫格预设（距页边 N mm）、绝对坐标（mm/pt）、关键词定位（复用 #2 搜索/字段定位）。
/// 复用 #8 的 `SealRenderer`（透明保留、直接合成进页面内容流，不用私有 AP key）。
public enum BatchStampService {

    /// 章位置锚点。
    public enum Anchor: Sendable, Codable, Equatable {
        case nineGrid(grid: NineGrid, margin: CGSize)                // 距页边 offset（pt）
        case absolute(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) // 页面坐标 pt
        case relativeToText(keyword: String, side: TextSide, gap: CGFloat, width: CGFloat, height: CGFloat)

        public enum TextSide: String, Codable, Sendable { case right, below, left, over }
    }

    public enum NineGrid: String, CaseIterable, Sendable, Codable {
        case topLeading, top, topTrailing
        case leading, center, trailing
        case bottomLeading, bottom, bottomTrailing

        public var displayName: String {
            switch self {
            case .topLeading: return "左上"
            case .top: return "上"
            case .topTrailing: return "右上"
            case .leading: return "左"
            case .center: return "居中"
            case .trailing: return "右"
            case .bottomLeading: return "左下"
            case .bottom: return "下"
            case .bottomTrailing: return "右下"
            }
        }

        public static func parse(_ s: String) -> NineGrid? {
            let k = s.lowercased().replacingOccurrences(of: "_", with: "-")
            switch k {
            case "top-left", "topleft", "top-leading": return .topLeading
            case "top", "top-center": return .top
            case "top-right", "topright", "top-trailing": return .topTrailing
            case "left", "leading", "left-center": return .leading
            case "center", "centre", "middle": return .center
            case "right", "trailing", "right-center": return .trailing
            case "bottom-left", "bottomleft", "bottom-leading": return .bottomLeading
            case "bottom", "bottom-center": return .bottom
            case "bottom-right", "bottomright", "bottom-trailing": return .bottomTrailing
            default: return nil
            }
        }
    }

    /// 页选择器。
    public enum PageSelector: Sendable, Codable, Equatable {
        case first
        case last
        case all
        case odd
        case even
        case range(String)          // "1-3,5"
        case indices([Int])

        public static func parse(_ raw: String?, total: Int) throws -> PageSelector {
            let s = (raw ?? "last").trimmingCharacters(in: .whitespaces).lowercased()
            switch s {
            case "first", "首页": return .first
            case "last", "末页": return .last
            case "all", "全部": return .all
            case "odd", "奇数", "奇数页": return .odd
            case "even", "偶数", "偶数页": return .even
            default:
                if s.isEmpty { return .last }
                return .range(raw ?? "last")
            }
        }

        public func resolve(total: Int) throws -> [Int] {
            switch self {
            case .first: return total > 0 ? [0] : []
            case .last: return total > 0 ? [total - 1] : []
            case .all: return Array(0..<total)
            case .odd: return stride(from: 0, to: total, by: 2).map { $0 }
            case .even: return stride(from: 1, to: total, by: 2).map { $0 }
            case .indices(let list):
                let valid = list.filter { $0 >= 0 && $0 < total }
                guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
                return valid
            case .range(let text):
                let groups = try PDFDocumentService.parsePageRanges(text)
                let flat = groups.flatMap { $0 }.filter { $0 >= 0 && $0 < total }
                guard !flat.isEmpty else { throw PDFEngineError.invalidSelection("页码超出范围：\(text)") }
                return flat
            }
        }
    }

    /// 一枚章的放置配置。
    public struct SealPlacement: Sendable {
        public var imageURL: URL
        public var anchor: Anchor
        public var pages: PageSelector
        /// 输出尺寸（pt；由 widthMM/heightMM 换算，或指定绝对宽高）
        public var size: CGSize
        /// 是否锁定宽高比（按章图原始比例计算高）
        public var lockAspect: Bool

        public init(imageURL: URL, anchor: Anchor, pages: PageSelector = .last, size: CGSize,
                    lockAspect: Bool = true) {
            self.imageURL = imageURL
            self.anchor = anchor
            self.pages = pages
            self.size = size
            self.lockAspect = lockAspect
        }
    }

    public struct Options: Sendable {
        public var placements: [SealPlacement]
        /// 输出目录（nil 时输出到原文件同目录，文件名 `{原名}-盖章.pdf`）
        public var outputDirectory: URL?
        public var suffix: String
        /// 是否允许覆盖已存在文件（默认 false，自动重名追加 -2）
        public var overwrite: Bool
        /// 关键词定位时允许 OCR 扫描件
        public var allowOCRForKey: Bool
        /// 保留页码/权限密码
        public var password: String?

        public init(placements: [SealPlacement], outputDirectory: URL? = nil, suffix: String = "-盖章",
                    overwrite: Bool = false, allowOCRForKey: Bool = false, password: String? = nil) {
            self.placements = placements
            self.outputDirectory = outputDirectory
            self.suffix = suffix
            self.overwrite = overwrite
            self.allowOCRForKey = allowOCRForKey
            self.password = password
        }
    }

    public struct FileResult: Sendable, Codable, Equatable {
        public var inputPath: String
        public var outputPath: String
        public var success: Bool
        public var error: String?
        public var stampedPageCount: Int
        public init(inputPath: String, outputPath: String, success: Bool, error: String? = nil, stampedPageCount: Int = 0) {
            self.inputPath = inputPath; self.outputPath = outputPath
            self.success = success; self.error = error; self.stampedPageCount = stampedPageCount
        }
    }

    // MARK: - 计算位置

    /// 解析出章在一页上的矩形（页面显示坐标系，pt）。
    public static func resolveRect(placement: SealPlacement, seal: SealRenderer.LoadedSeal,
                                   page: PDFPage, pageIndex: Int) -> CGRect? {
        let disp = page.gerbeeDisplaySize
        let w = placement.size.width
        let h: CGFloat = placement.lockAspect ? w * CGFloat(seal.pixelHeight) / CGFloat(max(1, seal.pixelWidth)) : placement.size.height
        switch placement.anchor {
        case .nineGrid(let grid, let margin):
            let x: CGFloat
            switch grid {
            case .topLeading, .leading, .bottomLeading: x = margin.width
            case .top, .center, .bottom: x = (disp.width - w) / 2
            case .topTrailing, .trailing, .bottomTrailing: x = disp.width - margin.width - w
            }
            let y: CGFloat
            switch grid {
            case .topLeading, .top, .topTrailing: y = disp.height - margin.height - h
            case .leading, .center, .trailing: y = (disp.height - h) / 2
            case .bottomLeading, .bottom, .bottomTrailing: y = margin.height
            }
            return CGRect(x: x, y: y, width: w, height: h)
        case .absolute(let x, let y, let width, let height):
            return CGRect(x: x, y: y, width: width > 0 ? width : w, height: height > 0 ? height : h)
        case .relativeToText(let keyword, let side, let gap, let width, let height):
            guard let bounds = locateKeywordBounds(keyword: keyword, page: page) else { return nil }
            let sw = width > 0 ? width : w
            let sh = height > 0 ? height : h
            switch side {
            case .right:
                return CGRect(x: bounds.maxX + gap, y: bounds.midY - sh / 2, width: sw, height: sh)
            case .left:
                return CGRect(x: bounds.minX - gap - sw, y: bounds.midY - sh / 2, width: sw, height: sh)
            case .below:
                return CGRect(x: bounds.midX - sw / 2, y: bounds.minY - gap - sh, width: sw, height: sh)
            case .over:
                return CGRect(x: bounds.midX - sw / 2, y: bounds.midY - sh / 2, width: sw, height: sh)
            }
        }
    }

    /// 在页面文字中定位关键词（PDFKit findString；扫描件可选 OCR）。
    public static func locateKeywordBounds(keyword: String, page: PDFPage) -> CGRect? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 使用 PDFSelection 逐行定位关键词
        if let whole = page.selection(for: page.bounds(for: .mediaBox)) {
            for line in whole.selectionsByLine() {
                if (line.string ?? "").contains(trimmed) {
                    return line.bounds(for: page)
                }
            }
        }
        return nil
    }

    // MARK: - 应用到单个文件

    @discardableResult
    public static func stamp(url: URL, outputURL: URL, placements: [SealPlacement],
                             password: String? = nil, allowOCRForKey: Bool = false,
                             progress: ProgressHandler? = nil) throws -> Int {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        // 预加载章图
        var loaded: [(SealPlacement, SealRenderer.LoadedSeal)] = []
        for p in placements { loaded.append((p, try SealRenderer.loadSeal(url: p.imageURL))) }
        // 计算每页要盖的章矩形
        var rectsByPage: [Int: [(CGImage, CGRect)]] = [:]
        for (placement, seal) in loaded {
            let pages = try placement.pages.resolve(total: total)
            for pageIndex in pages {
                guard let page = doc.page(at: pageIndex) else { continue }
                if case .relativeToText(let keyword, _, _, _, _) = placement.anchor {
                    // 关键词定位：若文本层找不到且允许 OCR，则尝试 OCR 行
                    var rect = resolveRect(placement: placement, seal: seal, page: page, pageIndex: pageIndex)
                    if rect == nil && allowOCRForKey {
                        if let ocrRect = locateKeywordWithOCR(keyword: keyword, page: page),
                           case .relativeToText(_, let side, let gap, let width, let height) = placement.anchor {
                            let w = width > 0 ? width : placement.size.width
                            let h = height > 0 ? height : (placement.lockAspect ? w * CGFloat(seal.pixelHeight) / CGFloat(max(1, seal.pixelWidth)) : placement.size.height)
                            switch side {
                            case .right: rect = CGRect(x: ocrRect.maxX + gap, y: ocrRect.midY - h / 2, width: w, height: h)
                            case .left: rect = CGRect(x: ocrRect.minX - gap - w, y: ocrRect.midY - h / 2, width: w, height: h)
                            case .below: rect = CGRect(x: ocrRect.midX - w / 2, y: ocrRect.minY - gap - h, width: w, height: h)
                            case .over: rect = CGRect(x: ocrRect.midX - w / 2, y: ocrRect.midY - h / 2, width: w, height: h)
                            }
                        }
                    }
                    guard let r = rect else { continue }
                    rectsByPage[pageIndex, default: []].append((seal.cgImage, r))
                } else if let rect = resolveRect(placement: placement, seal: seal, page: page, pageIndex: pageIndex) {
                    rectsByPage[pageIndex, default: []].append((seal.cgImage, rect))
                }
            }
        }
        // 重绘页面并叠加所有章
        let firstSize = doc.page(at: 0)?.gerbeeDisplaySize ?? CGSize(width: 595, height: 842)
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var stampedPages = Set<Int>()
        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let disp = page.gerbeeDisplaySize
            var box = CGRect(origin: .zero, size: disp)
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                              kCGPDFContextCropBox as String: boxData] as CFDictionary)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if let items = rectsByPage[i] {
                for (sealImage, rect) in items {
                    SealRenderer.draw(seal: sealImage, in: rect, context: ctx)
                    stampedPages.insert(i)
                }
            }
            ctx.endPDFPage()
            progress?(Double(i + 1) / Double(total))
        }
        ctx.closePDF()
        return stampedPages.count
    }

    private static func locateKeywordWithOCR(keyword: String, page: PDFPage) -> CGRect? {
        guard let cg = Rasterizer.render(page: page, dpi: 200) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        let disp = page.gerbeeDisplaySize
        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first, cand.string.contains(keyword) else { continue }
            let nb = obs.boundingBox
            return CGRect(x: nb.minX * disp.width, y: nb.minY * disp.height,
                          width: nb.width * disp.width, height: nb.height * disp.height)
        }
        return nil
    }

    // MARK: - 批量

    @discardableResult
    public static func stampBatch(urls: [URL], options: Options,
                                  progress: ProgressHandler? = nil,
                                  perFileProgress: ((Int, Int) -> Void)? = nil) -> [FileResult] {
        var results: [FileResult] = []
        let fm = FileManager.default
        for (i, url) in urls.enumerated() {
            let outDir = options.outputDirectory ?? url.deletingLastPathComponent()
            let base = url.deletingPathExtension().lastPathComponent + options.suffix
            let out: URL
            if options.overwrite {
                out = outDir.appendingPathComponent(base + ".pdf")
            } else {
                out = PDFDocumentService.uniqueFileURL(directory: outDir, baseName: base, ext: "pdf")
            }
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let count = try stamp(url: url, outputURL: out, placements: options.placements,
                                      password: options.password, allowOCRForKey: options.allowOCRForKey) { p in
                    progress?((Double(i) + p) / Double(max(1, urls.count)))
                }
                results.append(FileResult(inputPath: url.path, outputPath: out.path, success: true, stampedPageCount: count))
            } catch {
                results.append(FileResult(inputPath: url.path, outputPath: out.path, success: false,
                                          error: error.localizedDescription))
            }
            perFileProgress?(i + 1, urls.count)
        }
        progress?(1.0)
        return results
    }

    // MARK: - CLI 辅助

    public static func parseCLIPlacement(seal: URL, pos: String?, margin: String?, page: String?,
                                         size: String?, keyword: String?, keywordSide: String?,
                                         keywordGap: String?, absRect: String?) throws -> (SealPlacement, PageSelector) {
        let sizePt = LengthUnit.parsePoints(size ?? "40mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(40)
        let marginPt = LengthUnit.parsePoints(margin ?? "15mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(15)
        let anchor: Anchor
        if let kw = keyword, !kw.isEmpty {
            let side: Anchor.TextSide
            switch (keywordSide ?? "right").lowercased() {
            case "below", "down": side = .below
            case "left": side = .left
            case "over", "cover": side = .over
            default: side = .right
            }
            let gap = LengthUnit.parsePoints(keywordGap ?? "5mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(5)
            anchor = .relativeToText(keyword: kw, side: side, gap: gap, width: sizePt, height: 0)
        } else if let absRect {
            let p = absRect.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard p.count == 4 else { throw PDFEngineError.invalidSelection("--rect 格式无效：\(absRect)（x,y,w,h，单位 pt）") }
            anchor = .absolute(x: CGFloat(p[0]), y: CGFloat(p[1]), width: CGFloat(p[2]), height: CGFloat(p[3]))
        } else {
            let grid = NineGrid.parse(pos ?? "bottom-right") ?? .bottomTrailing
            anchor = .nineGrid(grid: grid, margin: CGSize(width: marginPt, height: marginPt))
        }
        let selector = try PageSelector.parse(page, total: 1)
        let placement = SealPlacement(imageURL: seal, anchor: anchor, pages: selector,
                                      size: CGSize(width: sizePt, height: 0), lockAspect: true)
        return (placement, selector)
    }
}
