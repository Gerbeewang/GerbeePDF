// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 页面栅格化工具：按 DPI 把 PDF 页面渲染为 CGImage，并编码为 PNG/JPEG。
public enum Rasterizer {

    /// 渲染页面为 CGImage。
    /// - Parameters:
    ///   - page: 要渲染的页面
    ///   - dpi: 每英寸像素数（72 = 原始大小）
    ///   - maxPixelDimension: 可选的最大边长限制（避免超大页面占满内存）
    ///   - transparent: 是否透明背景（默认白底，保证打印/OCR 效果一致）
    ///   - grayscale: 是否灰度输出
    public static func render(page: PDFPage, dpi: CGFloat, maxPixelDimension: CGFloat? = nil,
                              transparent: Bool = false, grayscale: Bool = false) -> CGImage? {
        let safeDPI = max(1, min(dpi, 1200))
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        var scale = safeDPI / 72.0
        let pixelW = bounds.width * scale
        let pixelH = bounds.height * scale
        if let limit = maxPixelDimension, max(pixelW, pixelH) > limit {
            scale = limit / max(bounds.width, bounds.height)
        }
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))

        let colorSpace = grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let alphaInfo: CGImageAlphaInfo = grayscale ? .none : .premultipliedLast
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace, bitmapInfo: alphaInfo.rawValue) else {
            return nil
        }

        if !transparent {
            if grayscale {
                ctx.setFillColor(gray: 1, alpha: 1)
            } else {
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            }
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        // PDFPage.draw(with:to:) 会自动处理页面旋转与坐标翻转
        page.draw(with: .mediaBox, to: ctx)

        return ctx.makeImage()
    }

    /// 把 CGImage 编码为指定格式的数据。
    public static func encode(_ image: CGImage, format: ExportImageFormat, jpegQuality: CGFloat = 0.85) -> Data? {
        let type: UTType = format == .png ? .png : .jpeg
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = max(0.05, min(1.0, jpegQuality))
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 页面缩略图（供 UI 虚拟滚动列表使用；不阻塞主线程时请异步调用）。
    public static func thumbnail(page: PDFPage, maxSize: CGSize) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(maxSize.width / bounds.width, maxSize.height / bounds.height)
        let target = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let image = page.thumbnail(of: NSSize(width: target.width, height: target.height), for: .mediaBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

/// 图片文件读取与页面构造辅助。
public enum ImageSupport {
    private static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp"]

    public static func isSupportedImage(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// 加载 CGImage（未应用 EXIF 方向）。
    public static func loadCGImage(from url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// 图片的物理尺寸（pt，72dpi 基准，应用 EXIF 方向）。
    public static func imagePixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    public static func orientation(of url: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 1 }
        return props[kCGImagePropertyOrientation] as? Int ?? 1
    }

    /// 返回已应用 EXIF 方向（烘焙进像素）的 CGImage；失败时返回原图。
    public static func orientedCGImage(from url: URL) -> CGImage? {
        guard let image = loadCGImage(from: url) else { return nil }
        let o = orientation(of: url)
        guard o != 1 else { return image }
        let swap = o >= 5
        let outW = swap ? image.height : image.width
        let outH = swap ? image.width : image.height
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        let w = CGFloat(outW), h = CGFloat(outH)
        switch o {
        case 2: ctx.translateBy(x: w, y: 0); ctx.scaleBy(x: -1, y: 1)
        case 3: ctx.translateBy(x: w, y: h); ctx.rotate(by: .pi)
        case 4: ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)
        case 5: ctx.rotate(by: .pi / 2); ctx.scaleBy(x: 1, y: -1)
        case 6: ctx.translateBy(x: w, y: 0); ctx.rotate(by: .pi / 2)
        case 7: ctx.translateBy(x: w, y: h); ctx.rotate(by: -.pi / 2); ctx.scaleBy(x: -1, y: 1)
        case 8: ctx.translateBy(x: 0, y: h); ctx.rotate(by: -.pi / 2)
        default: break
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: swap ? h : w, height: swap ? w : h))
        return ctx.makeImage() ?? image
    }
}
