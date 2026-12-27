// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 扩展引擎公共工具：页面显示尺寸、缩放绘制、位图渲染与图片编码。
public enum PDFExtrasSupport {

    /// 页面“显示尺寸”（已考虑 /Rotate 旋转与 MediaBox 原点归一化）。
    public static func displaySize(of page: PDFPage) -> CGSize {
        let b = page.bounds(for: .mediaBox)
        let r = b.applying(page.transform(for: .mediaBox))
        return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
    }

    /// 把页面按等比缩放居中绘制到 rect 内。
    /// `page.draw(with:to:)` 会自行应用页面旋转并绘制批注/表单外观；
    /// 注意：裁剪/缩放时必须把 clip 放在 saveGState 之后，否则 CoreGraphics 会恢复裁剪状态。
    public static func drawPage(_ page: PDFPage, in rect: CGRect, context ctx: CGContext) {
        let disp = displaySize(of: page)
        guard disp.width > 0, disp.height > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / disp.width, rect.height / disp.height)
        let w = disp.width * scale
        let h = disp.height * scale
        let ox = rect.midX - w / 2
        let oy = rect.midY - h / 2
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: ox, y: oy)
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
    }

    /// 按 DPI 渲染页面为 RGB 位图（白底、不透明、已处理旋转与批注）。
    public static func renderRGB(page: PDFPage, dpi: CGFloat, maxPixelDimension: CGFloat? = nil) -> CGImage? {
        let disp = displaySize(of: page)
        var scale = max(0.05, min(dpi / 72.0, 20))
        if let limit = maxPixelDimension, max(disp.width, disp.height) * scale > limit {
            scale = limit / max(disp.width, disp.height)
        }
        let width = max(1, Int((disp.width * scale).rounded()))
        let height = max(1, Int((disp.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    /// 把 CGImage 编码为 PNG / JPEG 数据。
    public static func encode(_ image: CGImage, format: ExportImageFormat, jpegQuality: CGFloat = 0.85) -> Data? {
        let type: UTType = format == .png ? .png : (format == .tiff ? .tiff : .jpeg)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if format == .jpeg {
            props[kCGImageDestinationLossyCompressionQuality] = max(0.05, min(1.0, jpegQuality))
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 把 CGImage 编码为 JPEG 后再解码回 CGImage，便于 CGPDFContext 以 DCTDecode 嵌入。
    public static func jpegEmbeddable(_ image: CGImage, quality: CGFloat = 0.85) -> CGImage? {
        guard let data = encode(image, format: .jpeg, jpegQuality: quality),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// 创建单页 PDF 文件（用于把一页内容写成新 PDF）。
    public static func beginPDFContext(at url: URL, pageSize: CGSize, title: String? = nil) -> CGContext? {
        var box = CGRect(origin: .zero, size: pageSize)
        var info: [CFString: Any] = [:]
        if let title, !title.isEmpty { info[kCGPDFContextTitle] = title }
        return CGContext(url as CFURL, mediaBox: &box, info.isEmpty ? nil : info as CFDictionary)
    }
}
