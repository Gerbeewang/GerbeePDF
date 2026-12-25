// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// 从 PDF 中提取内嵌图片（XObject /Image），支持嵌套 Form XObject。
/// 纯 CoreGraphics 解析，不依赖第三方库。
public enum PDFImageExtractor {

    public struct ExtractedImage: Sendable, Identifiable {
        public var id: String
        public var pageIndex: Int
        public var resourceName: String
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var fileURL: URL?
        public var byteSize: Int64
        public var note: String
    }

    public struct Options: Sendable {
        /// 输出格式：png（默认，无损）或 jpg（体积小）
        public var format: ExportImageFormat
        public var jpegQuality: CGFloat
        /// 最小像素边（过滤极小装饰图，默认 16）
        public var minPixelSize: Int
        /// 仅提取指定页（0-based，nil 为全部）
        public var pageIndices: [Int]?
        /// 相似图片去重（相同像素数据只保留第一份，默认 true）
        public var deduplicate: Bool

        public init(format: ExportImageFormat = .png, jpegQuality: CGFloat = 0.9,
                    minPixelSize: Int = 16, pageIndices: [Int]? = nil, deduplicate: Bool = true) {
            self.format = format
            self.jpegQuality = jpegQuality
            self.minPixelSize = minPixelSize
            self.pageIndices = pageIndices
            self.deduplicate = deduplicate
        }
    }

    /// 提取 PDF 内嵌图片到输出目录。
    public static func extractImages(from url: URL, outputDirectory: URL, options: Options = Options(),
                                     password: String? = nil, progress: ProgressHandler? = nil) throws -> [ExtractedImage] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }
        guard let cgDoc = CGPDFDocument(url as CFURL) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        if cgDoc.isEncrypted && !cgDoc.isUnlocked {
            guard let password, !password.isEmpty else { throw PDFEngineError.passwordRequired }
            guard cgDoc.unlockWithPassword(password) else { throw PDFEngineError.wrongPassword }
        }
        let total = cgDoc.numberOfPages
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let indices = (options.pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        var results: [ExtractedImage] = []
        var seenHashes = Set<String>()
        let baseName = url.deletingPathExtension().lastPathComponent
        var counters: [Int: Int] = [:]

        for (idx, pageIndex) in indices.enumerated() {
            guard let page = cgDoc.page(at: pageIndex + 1), let dict = page.dictionary else { continue }
            guard let resources = inheritedResources(of: dict) else {
                progress?(Double(idx + 1) / Double(max(1, indices.count)))
                continue
            }
            var visitedForms = Set<UInt>()
            extractFromResources(resources, pageIndex: pageIndex, options: options,
                                 outputDirectory: outputDirectory, baseName: baseName,
                                 counters: &counters, seenHashes: &seenHashes, visitedForms: &visitedForms,
                                 results: &results)
            progress?(Double(idx + 1) / Double(max(1, indices.count)))
        }
        return results
    }

    /// 查找页面资源字典：先读当前页 /Resources，缺失时沿 /Parent 向上继承。
    private static func inheritedResources(of dict: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var current: CGPDFDictionaryRef? = dict
        var depth = 0
        while let d = current, depth < 32 {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Resources", &resources), let resources {
                return resources
            }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Parent", &parent), let parent {
                current = parent
                depth += 1
            } else {
                break
            }
        }
        return nil
    }

    // MARK: - 遍历资源

    private final class StreamBox {
        var keys: [String] = []
        var dict: [String: CGPDFStreamRef] = [:]
    }

    private static func extractFromResources(_ resources: CGPDFDictionaryRef, pageIndex: Int,
                                             options: Options,
                                             outputDirectory: URL, baseName: String,
                                             counters: inout [Int: Int], seenHashes: inout Set<String>,
                                             visitedForms: inout Set<UInt>, results: inout [ExtractedImage]) {
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }

        // 收集 XObject 名称并排序，保证输出顺序稳定（CGPDFDictionaryApplyFunction 顺序不保证）
        let box = StreamBox()
        CGPDFDictionaryApplyFunction(xobjects, { key, obj, info in
            guard let info else { return }
            let b = Unmanaged<StreamBox>.fromOpaque(info).takeUnretainedValue()
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(obj, .stream, &stream), let stream {
                let name = String(cString: key)
                b.keys.append(name)
                b.dict[name] = stream
            }
        }, Unmanaged.passUnretained(box).toOpaque())

        for key in box.keys.sorted() {
            guard let stream = box.dict[key], let sd = CGPDFStreamGetDictionary(stream) else { continue }
            var subtypePtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(sd, "Subtype", &subtypePtr), let subtypePtr else { continue }
            let subtype = String(cString: subtypePtr)

            if subtype == "Form" {
                let formID = UInt(bitPattern: unsafeBitCast(stream, to: UnsafeRawPointer.self))
                guard !visitedForms.contains(formID) else { continue }
                visitedForms.insert(formID)
                var formResources: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(sd, "Resources", &formResources), let formResources {
                    extractFromResources(formResources, pageIndex: pageIndex, options: options,
                                         outputDirectory: outputDirectory, baseName: baseName,
                                         counters: &counters, seenHashes: &seenHashes,
                                         visitedForms: &visitedForms, results: &results)
                }
                continue
            }
            guard subtype == "Image" else { continue }

            var width: CGPDFInteger = 0, height: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(sd, "Width", &width)
            CGPDFDictionaryGetInteger(sd, "Height", &height)
            guard width > 0, height > 0 else { continue }
            guard Int(width) >= options.minPixelSize && Int(height) >= options.minPixelSize else { continue }

            // ImageMask 是模板蒙版，不是独立图片
            var isMask = false
            if CGPDFDictionaryGetBoolean(sd, "ImageMask", &isMask), isMask { continue }

            var fmt = CGPDFDataFormat.raw
            guard let rawData = CGPDFStreamCopyData(stream, &fmt) else { continue }
            let data = rawData as Data
            guard !data.isEmpty else { continue }

            if options.deduplicate {
                let h = contentHash(data, width: Int(width), height: Int(height))
                if seenHashes.contains(h) { continue }
                seenHashes.insert(h)
            }

            // 解码为 CGImage
            var cgImage: CGImage?
            if fmt.rawValue == CGPDFDataFormat.jpegEncoded.rawValue {
                if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                    cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }
            }
            if cgImage == nil {
                cgImage = decodeRawStream(data: data, dict: sd, width: Int(width), height: Int(height))
            }
            guard let cgImage else {
                results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                              pixelWidth: Int(width), pixelHeight: Int(height), fileURL: nil,
                                              byteSize: Int64(data.count), note: "编码方式暂不支持解码，已跳过"))
                continue
            }

            let index = (counters[pageIndex] ?? 0) + 1
            counters[pageIndex] = index
            let outBase = "\(baseName)-p\(String(format: "%03d", pageIndex + 1))-img\(String(format: "%02d", index))"
            // 防重名：同一目录重复提取时自动追加 -2、-3 …，不覆盖旧图片
            let outURL = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: outBase, ext: options.format.fileExtension)
            let saved: Bool
            if options.format == .png {
                saved = writePNG(cgImage, to: outURL)
            } else {
                saved = writeJPEG(cgImage, to: outURL, quality: options.jpegQuality)
            }
            if !saved {
                results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                              pixelWidth: cgImage.width, pixelHeight: cgImage.height,
                                              fileURL: nil, byteSize: Int64(data.count), note: "写出图片失败"))
                continue
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                          pixelWidth: cgImage.width, pixelHeight: cgImage.height,
                                          fileURL: outURL, byteSize: size, note: ""))
        }
    }

    // MARK: - 原始像素解码

    /// 解码 DCT 之外的原始图片流（CGPDFStreamCopyData 已完成 Flate 解压）。
    private static func decodeRawStream(data: Data, dict: CGPDFDictionaryRef,
                                        width: Int, height: Int) -> CGImage? {
        var bpc: CGPDFInteger = 8
        CGPDFDictionaryGetInteger(dict, "BitsPerComponent", &bpc)
        // 常见 8-bit 灰度 / RGB / CMYK；其他位深暂不支持
        guard bpc == 8 else { return nil }

        let (components, colorSpace) = colorInfo(dict: dict)
        guard components > 0, let colorSpace = colorSpace else { return nil }
        let bytesPerRow = width * components
        guard data.count >= bytesPerRow * height else { return nil }

        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: components * 8,
                       bytesPerRow: bytesPerRow, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func colorInfo(dict: CGPDFDictionaryRef) -> (Int, CGColorSpace?) {
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dict, "ColorSpace", &obj), let obj else { return (0, nil) }
        var namePtr: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(obj, .name, &namePtr), let namePtr {
            switch String(cString: namePtr) {
            case "DeviceRGB", "RGB": return (3, CGColorSpaceCreateDeviceRGB())
            case "DeviceGray", "G": return (1, CGColorSpaceCreateDeviceGray())
            case "DeviceCMYK", "CMYK": return (4, CGColorSpaceCreateDeviceCMYK())
            default: return (0, nil)
            }
        }
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(obj, .array, &array), let array {
            var first: UnsafePointer<CChar>?
            if CGPDFArrayGetName(array, 0, &first), let first {
                let csName = String(cString: first)
                if csName == "ICCBased", CGPDFArrayGetCount(array) >= 2 {
                    // ICCBased 分量数从 ICC 流字典 /N 读取；解析不到时按最常见的 3 通道处理
                    var components = 3
                    var ref: CGPDFObjectRef?
                    if CGPDFArrayGetObject(array, 1, &ref), let ref {
                        var stream: CGPDFStreamRef?
                        if CGPDFObjectGetValue(ref, .stream, &stream), let stream,
                           let sd = CGPDFStreamGetDictionary(stream) {
                            var n: CGPDFInteger = 0
                            if CGPDFDictionaryGetInteger(sd, "N", &n), n > 0 { components = Int(n) }
                        }
                    }
                    return (components, spaceFor(components: components))
                } else if csName == "CalRGB" {
                    return (3, CGColorSpaceCreateDeviceRGB())
                } else if csName == "CalGray" {
                    return (1, CGColorSpaceCreateDeviceGray())
                }
            }
        }
        return (0, nil)
    }

    private static func spaceFor(components: Int) -> CGColorSpace? {
        switch components {
        case 1: return CGColorSpaceCreateDeviceGray()
        case 3: return CGColorSpaceCreateDeviceRGB()
        case 4: return CGColorSpaceCreateDeviceCMYK()
        default: return nil
        }
    }

    // MARK: - 辅助

    /// 完整 SHA256 哈希（避免随机种子采样哈希碰撞误去重）。
    private static func contentHash(_ data: Data, width: Int, height: Int) -> String {
        var hasher = SHA256()
        withUnsafeBytes(of: Int64(width)) { hasher.update(bufferPointer: $0) }
        withUnsafeBytes(of: Int64(height)) { hasher.update(bufferPointer: $0) }
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: max(0.05, min(1.0, quality))] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
