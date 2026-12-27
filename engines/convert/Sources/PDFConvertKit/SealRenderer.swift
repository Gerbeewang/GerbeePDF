// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit

/// 公共印章渲染器（#8 骑缝章 / #15 批量盖章 / 现有签章共用）：
/// - 加载签章图（PNG/JPG），保留透明通道；
/// - 按目标物理尺寸（pt / mm）等比适配；
/// - 把签章图片直接重绘进页面内容流（CoreGraphics），**不使用私有 AP key**，所有阅读器一致显示；
/// - 可选按区域裁切（骑缝章分段使用 CGImage.cropping）。
public enum SealRenderer {

    public struct LoadedSeal: Sendable {
        public var cgImage: CGImage
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var hasAlpha: Bool
        public var url: URL
    }

    /// 加载签章图片（保留 alpha；处理 EXIF 方向）。
    public static func loadSeal(url: URL) throws -> LoadedSeal {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }
        guard let cg = ImageSupport.orientedCGImage(from: url) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        let alphaInfo = cg.alphaInfo
        let hasAlpha = alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
            || alphaInfo == .first || alphaInfo == .last
        return LoadedSeal(cgImage: cg, pixelWidth: cg.width, pixelHeight: cg.height, hasAlpha: hasAlpha, url: url)
    }

    /// 在目标矩形内等比绘制签章（保持宽高比，居中；`fit` 控制 contain / fill）。
    public static func draw(seal: CGImage, in rect: CGRect, context ctx: CGContext, fit: Fit = .contain) {
        let sw = CGFloat(seal.width), sh = CGFloat(seal.height)
        guard sw > 0, sh > 0, rect.width > 0, rect.height > 0 else { return }
        let dst: CGRect
        switch fit {
        case .contain:
            let s = min(rect.width / sw, rect.height / sh)
            let w = sw * s, h = sh * s
            dst = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        case .fill:
            dst = rect
        }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(seal, in: dst)
        ctx.restoreGState()
    }

    public enum Fit: String, Sendable, Codable { case contain, fill }

    /// 按目标物理宽度（pt，锁定宽高比）计算矩形，锚定在九宫格或指定坐标。
    public static func rect(for seal: CGImage, targetWidth: CGFloat, targetHeight: CGFloat? = nil) -> CGSize {
        let sw = CGFloat(seal.width), sh = CGFloat(seal.height)
        guard sw > 0, sh > 0 else { return CGSize(width: targetWidth, height: targetHeight ?? targetWidth) }
        if let h = targetHeight { return CGSize(width: targetWidth, height: h) }
        return CGSize(width: targetWidth, height: targetWidth * sh / sw)
    }

    /// 把签章图按「从装订边向外」等分成 N 段（骑缝章用）。
    /// - Parameters:
    ///   - edge: 装订边方向；`.left` → 沿水平方向从左到右分段；`.right` → 从右到左；`.top` → 沿垂直方向从上到下。
    ///   - pageSlot: 第几页（0-based，从左/右/上装订边起算）。
    ///   - total: 总参与页数。
    /// - Returns: 该页应绘制的图片片段（CGImage crop）以及在图上的相对范围。
    public static func segment(of seal: CGImage, edge: StraddleEdge, pageSlot: Int, total: Int) -> CGImage? {
        guard total > 0, pageSlot >= 0, pageSlot < total else { return nil }
        let w = seal.width, h = seal.height
        if edge == .top {
            // 上下装订：按垂直方向从上到下分段（图片上方 = 第 1 页）
            let segH = CGFloat(h) / CGFloat(total)
            let y0 = Int((CGFloat(pageSlot) * segH).rounded(.down))
            let y1 = min(h, Int((CGFloat(pageSlot + 1) * segH).rounded(.up)))
            let rect = CGRect(x: 0, y: y0, width: w, height: max(1, y1 - y0))
            return seal.cropping(to: rect)
        } else {
            // 左右装订：按水平方向分段
            let segW = CGFloat(w) / CGFloat(total)
            let x0 = Int((CGFloat(pageSlot) * segW).rounded(.down))
            let x1 = min(w, Int((CGFloat(pageSlot + 1) * segW).rounded(.up)))
            let rect = CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: h)
            return seal.cropping(to: rect)
        }
    }

    /// 分段后的相对坐标映射：返回该段在原始整章图上的归一化区域（x, y, w, h ∈ 0...1，左上原点）。
    public static func normalizedSegmentRect(edge: StraddleEdge, pageSlot: Int, total: Int) -> CGRect {
        guard total > 0 else { return .zero }
        let n = CGFloat(total)
        let i = CGFloat(pageSlot)
        switch edge {
        case .top: return CGRect(x: 0, y: i / n, width: 1, height: 1 / n)
        case .left, .right: return CGRect(x: i / n, y: 0, width: 1 / n, height: 1)
        }
    }
}

/// 骑缝章装订边。
public enum StraddleEdge: String, CaseIterable, Sendable, Codable {
    case left
    case right
    case top

    public var displayName: String {
        switch self {
        case .left: return "左侧装订"
        case .right: return "右侧装订"
        case .top: return "顶部装订"
        }
    }
}
