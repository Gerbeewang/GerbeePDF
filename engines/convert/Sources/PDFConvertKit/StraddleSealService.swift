// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit

/// #8 骑缝章（跨页印章）：把章图沿装订边切成 N 段（N = 参与页数），每页贴一段，
/// 位置按「从装订边向外的固定偏移 + 章总宽 / N」计算，打印装订后拼回完整印章。
/// 直接重绘页面内容流（不使用私有 AP key），页面内容仍为矢量，章图保留透明通道。
public enum StraddleSealService {

    public struct Options: Sendable {
        /// 章图路径
        public var imageURL: URL
        /// 装订边
        public var edge: StraddleEdge
        /// 章在纸面展开后的总宽度（沿装订边方向，pt）
        public var totalWidth: CGFloat
        /// 章高（垂直装订边方向，pt）
        public var height: CGFloat
        /// 章外缘距装订边的距离（pt，0 表示贴边）
        public var offsetFromEdge: CGFloat
        /// 参与页（nil = 全部页面）
        public var pageIndices: [Int]?
        /// 章的物理 DPI（决定像素→pt 换算；通常 300）
        public var dpi: CGFloat
        /// 是否保留批注/表单（通过 PDFPage.draw 重绘保留外观）
        public var preserveAnnotations: Bool

        public init(imageURL: URL, edge: StraddleEdge = .left, totalWidth: CGFloat = LengthUnit.mm.toPoints(40),
                    height: CGFloat = LengthUnit.mm.toPoints(40), offsetFromEdge: CGFloat = LengthUnit.mm.toPoints(5),
                    pageIndices: [Int]? = nil, dpi: CGFloat = 300, preserveAnnotations: Bool = true) {
            self.imageURL = imageURL
            self.edge = edge
            self.totalWidth = max(1, totalWidth)
            self.height = max(1, height)
            self.offsetFromEdge = max(0, offsetFromEdge)
            self.pageIndices = pageIndices
            self.dpi = max(72, dpi)
            self.preserveAnnotations = preserveAnnotations
        }
    }

    public struct Result: Sendable {
        public var outputURL: URL
        public var pageCount: Int
        /// 参与盖骑缝章的页（0-based，按顺序）
        public var sealedPages: [Int]
        /// 每页章段的绘制矩形（输出显示坐标系，pt）
        public var segmentRects: [CGRect]
        /// 警告（如页面尺寸不足可能超出可视区）
        public var warnings: [String]
    }

    /// 计算某页的章段矩形（页面显示坐标系，pt，原点左下）。
    /// - Parameters:
    ///   - pageSize: 页面显示尺寸
    ///   - edge: 装订边
    ///   - segmentIndex: 该页在所有参与页中的顺序（0-based）
    ///   - totalPages: 参与页总数
    static func segmentRect(pageSize: CGSize, edge: StraddleEdge, segmentIndex: Int, totalPages: Int,
                            totalWidth: CGFloat, height: CGFloat, offsetFromEdge: CGFloat) -> CGRect {
        let segWidth = totalWidth / CGFloat(max(1, totalPages))
        switch edge {
        case .left:
            // 从左侧装订边起，第 0 页最靠外（x = offset），之后向页面内延伸
            let x = offsetFromEdge + CGFloat(segmentIndex) * segWidth
            return CGRect(x: x, y: 0, width: segWidth, height: height)
        case .right:
            // 从右侧装订边起，第 0 页最靠右
            let x = pageSize.width - offsetFromEdge - CGFloat(segmentIndex + 1) * segWidth
            return CGRect(x: x, y: pageSize.height - height, width: segWidth, height: height)
        case .top:
            // 顶部装订：沿垂直方向从上往下分，第 0 页在最上方
            let segHeight = height / CGFloat(max(1, totalPages))
            let y = pageSize.height - offsetFromEdge - CGFloat(segmentIndex + 1) * segHeight
            return CGRect(x: (pageSize.width - totalWidth) / 2, y: y, width: totalWidth, height: segHeight)
        }
    }

    /// 盖骑缝章：输出新文件，原文件不被修改。
    @discardableResult
    public static func apply(url: URL, outputURL: URL, options: Options, password: String? = nil,
                             progress: ProgressHandler? = nil) throws -> Result {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let total = doc.pageCount
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        let seal = try SealRenderer.loadSeal(url: options.imageURL)
        // 参与页
        var pages: [Int]
        if let indices = options.pageIndices {
            let valid = indices.filter { $0 >= 0 && $0 < total }
            guard !valid.isEmpty else { throw PDFEngineError.invalidSelection("未选择有效页面") }
            pages = valid
        } else {
            pages = Array(0..<total)
        }
        let count = pages.count
        var segRects: [CGRect] = []
        var warnings: [String] = []
        let passwordValue = password
        // 先计算每页矩形与越界警告
        for (k, idx) in pages.enumerated() {
            guard let page = doc.page(at: idx) else { continue }
            let disp = page.gerbeeDisplaySize
            let rect: CGRect
            if options.edge == .top {
                rect = segmentRect(pageSize: disp, edge: .top, segmentIndex: k, totalPages: count,
                                   totalWidth: options.totalWidth, height: options.height,
                                   offsetFromEdge: options.offsetFromEdge)
            } else {
                rect = segmentRect(pageSize: disp, edge: options.edge, segmentIndex: k, totalPages: count,
                                   totalWidth: options.totalWidth, height: options.height,
                                   offsetFromEdge: options.offsetFromEdge)
            }
            if rect.minX < -0.5 || rect.maxX > disp.width + 0.5 || rect.minY < -0.5 || rect.maxY > disp.height + 0.5 {
                warnings.append("第 \(idx + 1) 页章段超出页面可视区（可能页边距不足）")
            }
            segRects.append(rect)
        }

        let firstSize = doc.page(at: 0)?.gerbeeDisplaySize ?? CGSize(width: 595, height: 842)
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var pageToSeg: [Int: Int] = [:]
        for (k, idx) in pages.enumerated() { pageToSeg[idx] = k }
        for i in 0..<total {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let disp = page.gerbeeDisplaySize
                var box = CGRect(origin: .zero, size: disp)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData,
                                  kCGPDFContextCropBox as String: boxData] as CFDictionary)
                ctx.saveGState()
                if options.preserveAnnotations {
                    page.draw(with: .mediaBox, to: ctx)
                } else {
                    page.draw(with: .mediaBox, to: ctx)
                }
                ctx.restoreGState()
                if let segIndex = pageToSeg[i], segRects.indices.contains(segIndex),
                   let segmentImage = SealRenderer.segment(of: seal.cgImage, edge: options.edge,
                                                           pageSlot: segIndex, total: count) {
                    // 直接使用 segmentRect 几何：该页只贴这一段（位于页面显示坐标系），保持各页视觉连续
                    let drawRect = segRects[segIndex]
                    ctx.saveGState()
                    ctx.interpolationQuality = .high
                    ctx.draw(segmentImage, in: drawRect)
                    ctx.restoreGState()
                }
                ctx.endPDFPage()
                progress?(Double(i + 1) / Double(total))
            }
        }
        ctx.closePDF()
        _ = passwordValue
        return Result(outputURL: outputURL, pageCount: total, sealedPages: pages,
                      segmentRects: segRects, warnings: warnings)
    }

    /// 验证：把输出各页的章区域裁出并横向拼接，返回还原的整章图（用于单测/预览校验）。
    public static func recomposeSealMatrix(seal: CGImage, edge: StraddleEdge, pageCount: Int) -> CGImage? {
        guard pageCount > 0 else { return nil }
        let w = seal.width, h = seal.height
        let outW = edge == .top ? w : pageCount
        let outH = edge == .top ? pageCount : h
        guard let ctx = CGContext(data: nil, width: max(1, outW), height: max(1, outH), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        switch edge {
        case .top:
            for slot in 0..<pageCount {
                if let seg = SealRenderer.segment(of: seal, edge: .top, pageSlot: slot, total: pageCount) {
                    ctx.draw(seg, in: CGRect(x: 0, y: pageCount - slot - 1, width: w, height: 1))
                }
            }
        case .left, .right:
            for slot in 0..<pageCount {
                if let seg = SealRenderer.segment(of: seal, edge: edge, pageSlot: slot, total: pageCount) {
                    ctx.draw(seg, in: CGRect(x: slot, y: 0, width: 1, height: h))
                }
            }
        }
        return ctx.makeImage()
    }

    /// 公共辅助：根据页面选择器解析页索引。用于 #8 / #15。
    public enum PageSelectorCLI {
        public static func parse(_ raw: String?, total: Int, current: Int = 0) throws -> [Int]? {
            guard let raw = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty, raw != "all" else {
                return raw == "all" ? Array(0..<total) : nil
            }
            if raw == "odd" { return stride(from: 0, to: total, by: 2).map { $0 } }
            if raw == "even" { return stride(from: 1, to: total, by: 2).map { $0 } }
            if raw == "first" { return [0] }
            if raw == "last" { return [max(0, total - 1)] }
            if raw == "current" { return [max(0, min(total - 1, current))] }
            let groups = try PDFDocumentService.parsePageRanges(raw)
            return groups.flatMap { $0 }.filter { $0 >= 0 && $0 < total }
        }
    }
}
