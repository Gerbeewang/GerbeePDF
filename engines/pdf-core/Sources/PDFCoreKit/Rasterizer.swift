// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CoreImage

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
        // 使用「显示尺寸」：已考虑 /Rotate 旋转与 MediaBox 原点归一化。
        // PDFPage.draw(with:to:) 会自动应用页面旋转并做 -mediaBox.origin 平移，
        // 所以画布必须按旋转后的显示尺寸建立，且不能再手动平移。
        let display = page.gerbeeDisplaySize
        guard display.width > 0, display.height > 0 else { return nil }

        var scale = safeDPI / 72.0
        let pixelW = display.width * scale
        let pixelH = display.height * scale
        if let limit = maxPixelDimension, max(pixelW, pixelH) > limit {
            scale = limit / max(display.width, display.height)
        }
        let width = max(1, Int((display.width * scale).rounded()))
        let height = max(1, Int((display.height * scale).rounded()))

        // 灰度 + 透明：DeviceGray 需要带 Alpha 通道（premultipliedLast，8-bit gray + 8-bit alpha），
        // 否则透明区域会变成纯黑。
        let colorSpace: CGColorSpace
        let alphaInfo: CGImageAlphaInfo
        if grayscale {
            colorSpace = CGColorSpaceCreateDeviceGray()
            alphaInfo = transparent ? .premultipliedLast : .none
        } else {
            colorSpace = CGColorSpaceCreateDeviceRGB()
            alphaInfo = .premultipliedLast
        }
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
        // PDFPage.draw(with:to:) 会自动处理页面旋转与坐标翻转
        page.draw(with: .mediaBox, to: ctx)

        return ctx.makeImage()
    }

    /// 把 CGImage 编码为指定格式的数据。
    public static func encode(_ image: CGImage, format: ExportImageFormat, jpegQuality: CGFloat = 0.85) -> Data? {
        let type: UTType = format == .png ? .png : (format == .tiff ? .tiff : .jpeg)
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
        let display = page.gerbeeDisplaySize
        guard display.width > 0, display.height > 0 else { return nil }
        let scale = min(maxSize.width / display.width, maxSize.height / display.height)
        let target = CGSize(width: max(1, display.width * scale), height: max(1, display.height * scale))
        let image = page.thumbnail(of: NSSize(width: target.width, height: target.height), for: .mediaBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

public extension PDFPage {
    /// 页面「显示尺寸」（已考虑 /Rotate 旋转与 MediaBox 原点归一化）。
    /// 导出图片、压缩、OCR、涂黑、拼版建画布时统一以此为准。
    var gerbeeDisplaySize: CGSize {
        let b = bounds(for: .mediaBox)
        let r = b.applying(transform(for: .mediaBox))
        return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
    }
}

/// 图片文件读取与页面构造辅助。
public enum ImageSupport {
    private static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp", "ico", "avif", "svg"
    ]

    public static func isSupportedImage(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isMultiPageTiff(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return (ext == "tif" || ext == "tiff") && frameCount(of: url) > 1
    }

    /// 返回图片文件包含的帧/页数量（多页 TIFF 返回实际页数，SVG/失败返回 1 或 0）。
    public static func frameCount(of url: URL) -> Int {
        if url.pathExtension.lowercased() == "svg" {
            guard FileManager.default.fileExists(atPath: url.path),
                  let img = NSImage(contentsOf: url),
                  img.size.width > 0 || img.size.height > 0 || !img.representations.isEmpty else {
                return 0
            }
            return 1
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return CGImageSourceGetCount(src)
    }

    /// 返回图片导入/合并/批量打印时的逻辑页数：
    /// 多页 TIFF 展开全部帧；其余支持的图片（含单页 TIFF、ICO 最大帧、GIF 首帧、SVG）可解码时返回 1，无法解码返回 0。
    public static func pageCount(of url: URL) -> Int {
        guard isSupportedImage(url) else { return 0 }
        let ext = url.pathExtension.lowercased()
        if ext == "svg" {
            return frameCount(of: url)
        }
        if ext == "tif" || ext == "tiff" {
            return frameCount(of: url)
        }
        return imagePixelSize(url) != nil ? 1 : 0
    }

    /// 加载 CGImage（未应用 EXIF 方向）。
    public static func loadCGImage(from url: URL) -> CGImage? {
        if url.pathExtension.lowercased() == "svg" {
            return loadSVGImage(from: url)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let idx = url.pathExtension.lowercased() == "ico" ? largestFrameIndex(in: src) : 0
        return CGImageSourceCreateImageAtIndex(src, idx, nil)
    }

    private static func largestFrameIndex(in src: CGImageSource) -> Int {
        let count = CGImageSourceGetCount(src)
        guard count > 1 else { return 0 }
        var bestIdx = 0
        var bestArea = 0
        for i in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int {
                let area = w * h
                if area > bestArea {
                    bestArea = area
                    bestIdx = i
                }
            }
        }
        return bestIdx
    }

    /// 使用 macOS 原生 CoreSVG/NSImage 渲染 SVG 到白底 CGImage（不依赖外部引擎）。
    private static func loadSVGImage(from url: URL) -> CGImage? {
        guard let nsImg = NSImage(contentsOf: url) else { return nil }
        var size = nsImg.size
        if size.width <= 0 || size.height <= 0 {
            size = CGSize(width: 800, height: 600)
        }
        // 小尺寸 SVG 放大到清晰分辨率，超大尺寸按比例缩放至上限 4096（保持宽高比不压扁）
        let maxSide = max(size.width, size.height)
        let scale: CGFloat
        if maxSide > 4096 {
            scale = 4096.0 / maxSide
        } else if maxSide < 800 {
            scale = min(4.0, 1200.0 / max(1, maxSide))
        } else {
            scale = 1.0
        }
        let pxW = max(1, min(4096, Int(round(size.width * scale))))
        let pxH = max(1, min(4096, Int(round(size.height * scale))))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsImg.draw(in: CGRect(x: 0, y: 0, width: pxW, height: pxH),
                   from: .zero,
                   operation: .sourceOver,
                   fraction: 1.0)
        NSGraphicsContext.current = prev
        return ctx.makeImage()
    }

    /// 图片的物理尺寸（pt，72dpi 基准，应用 EXIF 方向）。
    public static func imagePixelSize(_ url: URL) -> CGSize? {
        if url.pathExtension.lowercased() == "svg" {
            guard let img = NSImage(contentsOf: url), img.size.width > 0, img.size.height > 0 else { return nil }
            return img.size
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let idx = url.pathExtension.lowercased() == "ico" ? largestFrameIndex(in: src) : 0
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, idx, nil) as? [CFString: Any],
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
    /// 使用 CoreImage 原生方向烘焙：正确处理 EXIF Orientation 1~8（尤其 5~8 的 90°/270°/镜像），
    /// 并保留原始色域（Display P3 等）。
    /// 复用的 CoreImage 上下文（CIContext 创建开销大，不应每次调用都新建）。
    private static let sharedCIContext = CIContext(options: nil)

    public static func orientedCGImage(from url: URL, frameIndex: Int? = nil) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" {
            return loadSVGImage(from: url)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        let idx = frameIndex ?? (ext == "ico" ? largestFrameIndex(in: src) : 0)
        guard idx >= 0, idx < count else { return nil }

        // 单帧且未指定 frameIndex 时沿用 CIImage(contentsOf:) 快速路径
        if frameIndex == nil && idx == 0 {
            if let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
               let cg = sharedCIContext.createCGImage(ci, from: ci.extent) {
                return cg
            }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        guard let raw = CGImageSourceCreateImageAtIndex(src, idx, nil) else { return nil }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, idx, nil) as? [CFString: Any],
           let orientRaw = props[kCGImagePropertyOrientation] as? Int32,
           orientRaw != 1,
           let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(orientRaw)) {
            let ci = CIImage(cgImage: raw).oriented(cgOrient)
            if let rotated = sharedCIContext.createCGImage(ci, from: ci.extent) {
                return rotated
            }
        }
        return raw
    }

    /// 返回图片对应的全部帧（多页 TIFF 返回全部页，ICO 返回最大帧，GIF 取首帧，SVG 渲染为单图）。
    public static func orientedCGImages(from url: URL) -> [CGImage] {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" {
            return loadSVGImage(from: url).map { [$0] } ?? []
        }
        if ext == "tif" || ext == "tiff" {
            let count = frameCount(of: url)
            guard count > 1 else {
                return orientedCGImage(from: url).map { [$0] } ?? []
            }
            var frames: [CGImage] = []
            frames.reserveCapacity(count)
            for i in 0..<count {
                if let img = orientedCGImage(from: url, frameIndex: i) {
                    frames.append(img)
                }
            }
            return frames
        }
        return orientedCGImage(from: url).map { [$0] } ?? []
    }
}
