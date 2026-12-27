// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// 从 PDF 中提取内嵌图片（XObject /Image），支持嵌套 Form XObject。
/// 纯 CoreGraphics 解析，不依赖第三方库。
public enum PDFImageExtractor {

    /// 原始格式（保持原样导出用）。
    public enum OriginalFormat: String, Sendable, Codable {
        case none, jpeg, jpx, png, tiff, raw, unknown
        public var displayName: String { rawValue.uppercased() }
    }

    public struct ExtractedImage: Sendable, Identifiable {
        public var id: String
        /// 第一次出现的页（0-based）。
        public var pageIndex: Int
        /// 该图片出现的所有页（去重合并后含全部页）。
        public var pages: [Int]
        public var resourceName: String
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var fileURL: URL?
        public var byteSize: Int64
        public var note: String
        public var originalFormat: OriginalFormat
        public var colorSpaceName: String
        public var bitsPerComponent: Int
        public var referenced: Bool
        public var duplicateOf: String?

        public init(id: String, pageIndex: Int, pages: [Int]? = nil, resourceName: String,
                    pixelWidth: Int, pixelHeight: Int, fileURL: URL?, byteSize: Int64, note: String,
                    originalFormat: OriginalFormat = .unknown, colorSpaceName: String = "",
                    bitsPerComponent: Int = 8, referenced: Bool = true, duplicateOf: String? = nil) {
            self.id = id
            self.pageIndex = pageIndex
            self.pages = pages ?? [pageIndex]
            self.resourceName = resourceName
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.fileURL = fileURL
            self.byteSize = byteSize
            self.note = note
            self.originalFormat = originalFormat
            self.colorSpaceName = colorSpaceName
            self.bitsPerComponent = bitsPerComponent
            self.referenced = referenced
            self.duplicateOf = duplicateOf
        }
    }

    public struct Options: Sendable {
        /// 输出格式：png（默认，无损）/ jpg（体积小）/ tiff / original（保持原格式）。
        public var format: ExportImageFormat
        public var jpegQuality: CGFloat
        public var minPixelSize: Int
        public var pageIndices: [Int]?
        public var deduplicate: Bool
        /// 保持原始格式：可原样导出的流（JPEG/JPX）逐字节写出，不重编码。
        public var keepOriginalFormat: Bool
        /// 保留透明通道（/SMask 或 /Mask 色键）。
        public var preserveAlpha: Bool
        /// 跳过未被内容流 /Do 引用的孤立图片对象。
        public var skipUnreferenced: Bool
        /// 仅导出指定图片 ID（nil = 全部；供 UI 勾选过滤）。
        public var onlyIDs: Set<String>?

        public init(format: ExportImageFormat = .png, jpegQuality: CGFloat = 0.9,
                    minPixelSize: Int = 16, pageIndices: [Int]? = nil, deduplicate: Bool = true,
                    keepOriginalFormat: Bool = false, preserveAlpha: Bool = true,
                    skipUnreferenced: Bool = false, onlyIDs: Set<String>? = nil) {
            self.format = format
            self.jpegQuality = jpegQuality
            self.minPixelSize = minPixelSize
            self.pageIndices = pageIndices
            self.deduplicate = deduplicate
            self.keepOriginalFormat = keepOriginalFormat
            self.preserveAlpha = preserveAlpha
            self.skipUnreferenced = skipUnreferenced
            self.onlyIDs = onlyIDs
        }
    }

    /// 提取 PDF 内嵌图片到输出目录。
    public static func extractImages(from url: URL, outputDirectory: URL, options: Options = Options(),
                                     password: String? = nil, progress: ProgressHandler? = nil) throws -> [ExtractedImage] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PDFEngineError.fileNotFound(url.path)
        }
        var cgDoc: CGPDFDocument?
        var tmpDecrypted: URL?
        defer { if let t = tmpDecrypted { try? FileManager.default.removeItem(at: t) } }
        let probe = try PDFDocumentService.open(url: url, password: password)
        if probe.isEncrypted {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-images-\(UUID().uuidString).pdf")
            let fresh = PDFDocument()
            for i in 0..<probe.pageCount {
                if let p = probe.page(at: i)?.copy() as? PDFPage { fresh.insert(p, at: fresh.pageCount) }
            }
            guard fresh.write(to: tmp) else { throw PDFEngineError.writeFailed(tmp.lastPathComponent) }
            tmpDecrypted = tmp
            cgDoc = CGPDFDocument(tmp as CFURL)
        } else {
            cgDoc = CGPDFDocument(url as CFURL)
        }
        guard let doc = cgDoc else { throw PDFEngineError.cannotOpen(url.lastPathComponent) }
        if doc.isEncrypted && !doc.isUnlocked {
            guard let password, !password.isEmpty else { throw PDFEngineError.passwordRequired }
            guard doc.unlockWithPassword(password) else { throw PDFEngineError.wrongPassword }
        }
        let total = doc.numberOfPages
        guard total > 0 else { throw PDFEngineError.emptyDocument }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let indices = (options.pageIndices ?? Array(0..<total)).filter { $0 >= 0 && $0 < total }
        var results: [ExtractedImage] = []
        var seenHashes: [String: Int] = [:]
        let baseName = url.deletingPathExtension().lastPathComponent
        var counters: [Int: Int] = [:]

        for (idx, pageIndex) in indices.enumerated() {
            guard let page = doc.page(at: pageIndex + 1), let dict = page.dictionary else { continue }
            let pageReferenced = collectReferencedXObjectNames(for: page)
            guard let resources = inheritedResources(of: dict) else {
                progress?(Double(idx + 1) / Double(max(1, indices.count)))
                continue
            }
            // 先合并「省略自有 /Resources、继承页面资源」的 Form 的 /Do 引用，
            // 再统一枚举页面资源，避免父层与 Form 重复遍历同一资源字典导致重复导出或 [未引用] 误标。
            let referenced = mergedReferencedNames(base: pageReferenced, resources: resources, depth: 0)
            var visitedForms = Set<UInt>()
            extractFromResources(resources, pageIndex: pageIndex, options: options,
                                 outputDirectory: outputDirectory, baseName: baseName,
                                 counters: &counters, seenHashes: &seenHashes, visitedForms: &visitedForms,
                                 results: &results, referencedNames: referenced)
            progress?(Double(idx + 1) / Double(max(1, indices.count)))
        }
        return results
    }

    // MARK: - 引用检查（/Do）

    private final class DoCollectorBox { var names = Set<String>() }

    /// 收集页面（及递归 Form XObject）内容流中 /Do 操作符引用的 XObject 名称。
    private static func collectReferencedXObjectNames(for page: CGPDFPage) -> Set<String> {
        let names = Set<String>()
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        guard let table = CGPDFOperatorTableCreate() else { return names }
        defer { CGPDFOperatorTableRelease(table) }
        let box = DoCollectorBox()
        CGPDFOperatorTableSetCallback(table, "Do", { scanner, info in
            guard let info else { return }
            let b = Unmanaged<DoCollectorBox>.fromOpaque(info).takeUnretainedValue()
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let namePtr {
                b.names.insert(String(cString: namePtr))
            }
        })
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(box).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        return box.names
    }

    /// 收集 Form XObject 内容流中的 /Do 引用名。
    private static func collectReferencedNames(inStream stream: CGPDFStreamRef,
                                               fallbackResources: CGPDFDictionaryRef? = nil) -> Set<String> {
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        let box = DoCollectorBox()
        CGPDFOperatorTableSetCallback(table, "Do", { scanner, info in
            guard let info else { return }
            let b = Unmanaged<DoCollectorBox>.fromOpaque(info).takeUnretainedValue()
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let namePtr {
                b.names.insert(String(cString: namePtr))
            }
        })
        guard let formDict = CGPDFStreamGetDictionary(stream) else { return [] }
        var res: CGPDFDictionaryRef?
        var parentRes: CGPDFDictionaryRef?
        var dict: CGPDFDictionaryRef? = formDict
        var depth = 0
        while let d = dict, depth < 16 {
            if CGPDFDictionaryGetDictionary(d, "Resources", &res), let r = res {
                if depth == 0 { parentRes = r }
                break
            }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "Parent", &parent), let p = parent {
                dict = p; depth += 1
            } else { break }
        }
        // Form 省略自身 /Resources 时继承外层页面的 resources
        let effectiveRes = parentRes ?? fallbackResources
        if let effectiveRes {
            let stream2 = CGPDFContentStreamCreateWithStream(stream, effectiveRes, unsafeBitCast(0, to: CGPDFContentStreamRef.self))
            defer { CGPDFContentStreamRelease(stream2) }
            let scanner = CGPDFScannerCreate(stream2, table, Unmanaged.passUnretained(box).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
        }
        return box.names
    }

    /// 合并某资源作用域内「继承该资源字典的 Form」内容流的 /Do 引用名。
    /// 自带 /Resources 的 Form 属于独立作用域，不合并到当前作用域（由其递归提取时单独处理）。
    /// 仅从 base 出发做可达闭包：未被任何内容流 /Do 调用的 Form 不合并其内部引用，
    /// 避免死 Form 内图片逃过 --skip-unused。
    private static func mergedReferencedNames(base: Set<String>, resources: CGPDFDictionaryRef,
                                              depth: Int) -> Set<String> {
        var result = base
        guard depth < 12, !base.isEmpty else { return result }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return result }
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
        var queue = Array(base)
        var visitedForms = Set<UInt>()
        var steps = 0
        while !queue.isEmpty, steps < 512 {
            steps += 1
            let key = queue.removeLast()
            guard let stream = box.dict[key], let sd = CGPDFStreamGetDictionary(stream) else { continue }
            var subtypePtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(sd, "Subtype", &subtypePtr), let subtypePtr,
                  String(cString: subtypePtr) == "Form" else { continue }
            // 只处理省略自有 /Resources、继承当前作用域的 Form
            var ownResources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(sd, "Resources", &ownResources), ownResources != nil { continue }
            let formID = UInt(bitPattern: unsafeBitCast(stream, to: UnsafeRawPointer.self))
            guard visitedForms.insert(formID).inserted else { continue }
            for ref in collectReferencedNames(inStream: stream, fallbackResources: resources)
                where result.insert(ref).inserted {
                queue.append(ref)
            }
        }
        return result
    }

    // MARK: - 遍历资源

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
            } else { break }
        }
        return nil
    }

    private final class StreamBox {
        var keys: [String] = []
        var dict: [String: CGPDFStreamRef] = [:]
    }

    private static func extractFromResources(_ resources: CGPDFDictionaryRef, pageIndex: Int,
                                             options: Options,
                                             outputDirectory: URL, baseName: String,
                                             counters: inout [Int: Int], seenHashes: inout [String: Int],
                                             visitedForms: inout Set<UInt>, results: inout [ExtractedImage],
                                             referencedNames: Set<String>, depth: Int = 0) {
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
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

        let referencedInThisResource: Set<String> = referencedNames.isEmpty ? [] : referencedNames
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
                    // Form 自带 /Resources：独立作用域，递归提取其资源（并合并其内部继承型 Form 的引用）
                    if depth < 12 {
                        let base = collectReferencedNames(inStream: stream, fallbackResources: formResources)
                        let effective = mergedReferencedNames(base: base, resources: formResources, depth: depth + 1)
                        extractFromResources(formResources, pageIndex: pageIndex, options: options,
                                             outputDirectory: outputDirectory, baseName: baseName,
                                             counters: &counters, seenHashes: &seenHashes,
                                             visitedForms: &visitedForms, results: &results,
                                             referencedNames: effective, depth: depth + 1)
                    }
                }
                // 省略自有 /Resources 的 Form 复用当前父资源作用域：
                // 其 /Do 引用已在进入本作用域前合并到 referencedNames，这里不再递归枚举父资源，避免重复遍历。
                continue
            }
            guard subtype == "Image" else { continue }

            var width: CGPDFInteger = 0, height: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(sd, "Width", &width)
            CGPDFDictionaryGetInteger(sd, "Height", &height)
            guard width > 0, height > 0 else { continue }
            guard Int(width) >= options.minPixelSize && Int(height) >= options.minPixelSize else { continue }

            var isMask = false
            if CGPDFDictionaryGetBoolean(sd, "ImageMask", &isMask), isMask { continue }

            // 引用检查：/Do 引用名集合为空表示本资源层没有任何内容流引用 → 视为未引用（孤立对象）
            let referenced = referencedInThisResource.contains(key)
            if options.skipUnreferenced && !referenced { continue }
            if let only = options.onlyIDs, !only.contains("p\(pageIndex)-\(key)") { continue }

            var fmt = CGPDFDataFormat.raw
            guard let rawData = CGPDFStreamCopyData(stream, &fmt) else { continue }
            let data = rawData as Data
            guard !data.isEmpty else { continue }

            let isJPEG = fmt.rawValue == CGPDFDataFormat.jpegEncoded.rawValue
            let filterName = streamFilterName(sd)
            let originalFormat: OriginalFormat
            if isJPEG || filterName == "DCTDecode" { originalFormat = .jpeg }
            else if filterName == "JPXDecode" { originalFormat = .jpx }
            else if filterName == "JBIG2Decode" { originalFormat = .unknown }
            else if filterName == "CCITTFaxDecode" { originalFormat = .unknown }
            else { originalFormat = .raw }

            let meta = readMetadata(dict: sd, width: Int(width), height: Int(height))

            // 全量 SHA-256 去重（含宽高 + 流数据）；重复时把当前页合并到原结果
            let hash = contentHash(data, width: Int(width), height: Int(height))
            if options.deduplicate, let existingIdx = seenHashes[hash], existingIdx < results.count {
                if !results[existingIdx].pages.contains(pageIndex) {
                    results[existingIdx].pages.append(pageIndex)
                }
                continue
            }

            // 解码 / 原始格式导出
            var cgImage: CGImage?
            var exportData: Data?
            var ext = options.format.fileExtension
            let note = ""

            if options.keepOriginalFormat, originalFormat == .jpeg || originalFormat == .jpx {
                // 逐字节原样导出：直接写 CGPDFStreamCopyData 拿到的原始编码字节
                exportData = data
                ext = originalFormat == .jpeg ? "jpg" : "jp2"
                if cgImage == nil, let src = CGImageSourceCreateWithData(data as CFData, nil) {
                    cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }
            }
            if cgImage == nil, originalFormat == .jpeg || originalFormat == .jpx {
                if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                    cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }
            }
            if cgImage == nil {
                cgImage = decodeRawStream(data: data, dict: sd, width: Int(width), height: Int(height), options: options)
            }
            if cgImage == nil, let src = CGImageSourceCreateWithData(data as CFData, nil) {
                cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
            }
            if let base = cgImage, exportData == nil {
                // 非原样导出：JPEG / Indexed 解码结果需统一叠加 /SMask alpha，并按 preserveAlpha 决定保留或剥离
                cgImage = applyAlphaPolicy(base, dict: sd, width: Int(width), height: Int(height), options: options)
            }
            guard let image = cgImage else {
                let label: String
                if filterName == "JBIG2Decode" { label = "JBIG2" }
                else if filterName == "JPXDecode" { label = "JPEG2000" }
                else { label = filterName ?? (meta.colorSpaceName.isEmpty ? "未知色彩空间" : meta.colorSpaceName) }
                let idx0 = results.count
                seenHashes[hash] = idx0
                results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                              pixelWidth: Int(width), pixelHeight: Int(height), fileURL: nil,
                                              byteSize: Int64(data.count),
                                              note: "不支持的编码：\(label)，已跳过",
                                              originalFormat: originalFormat, colorSpaceName: meta.colorSpaceName,
                                              bitsPerComponent: meta.bpc, referenced: referenced))
                continue
            }

            let index = (counters[pageIndex] ?? 0) + 1
            counters[pageIndex] = index
            let outBase = "\(baseName)-p\(String(format: "%03d", pageIndex + 1))-img\(String(format: "%02d", index))"
            let outURL = PDFDocumentService.uniqueFileURL(directory: outputDirectory, baseName: outBase, ext: ext)
            let saved: Bool
            if let exportData {
                do { try exportData.write(to: outURL, options: .atomic); saved = true }
                catch { saved = false }
            } else if options.format == .png {
                saved = writeImage(image, to: outURL, type: .png)
            } else if options.format == .jpeg {
                saved = writeImage(image, to: outURL, type: .jpeg, quality: options.jpegQuality)
            } else if options.format == .tiff {
                saved = writeImage(image, to: outURL, type: .tiff)
            } else {
                saved = writeImage(image, to: outURL, type: .png)
            }
            if !saved {
                results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                              pixelWidth: image.width, pixelHeight: image.height,
                                              fileURL: nil, byteSize: Int64(data.count), note: "写出图片失败",
                                              originalFormat: originalFormat, colorSpaceName: meta.colorSpaceName,
                                              bitsPerComponent: meta.bpc, referenced: referenced))
                continue
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            var finalNote = note
            if options.deduplicate { seenHashes[hash] = results.count }
            if !referenced { finalNote = finalNote.isEmpty ? "未被内容流引用（孤立对象）" : finalNote + "；未被内容流引用" }
            results.append(ExtractedImage(id: "p\(pageIndex)-\(key)", pageIndex: pageIndex, resourceName: key,
                                          pixelWidth: image.width, pixelHeight: image.height,
                                          fileURL: outURL, byteSize: size, note: finalNote,
                                          originalFormat: originalFormat, colorSpaceName: meta.colorSpaceName,
                                          bitsPerComponent: meta.bpc, referenced: referenced))
        }
    }

    private static func streamFilterName(_ dict: CGPDFDictionaryRef) -> String? {
        var namePtr: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dict, "Filter", &namePtr), let n = namePtr {
            return String(cString: n)
        }
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dict, "Filter", &array), let array {
            var first: UnsafePointer<CChar>?
            if CGPDFArrayGetName(array, 0, &first), let first {
                return String(cString: first)
            }
        }
        return nil
    }

    private struct ImageMeta {
        var bpc: Int
        var colorSpaceName: String
        var components: Int
        var colorSpace: CGColorSpace?
        var indexLookup: [UInt8]?
        var indexBase: Int
        var indexHival: Int
    }

    // MARK: - 位深 / 色彩空间 / 透明解码

    private static func readMetadata(dict: CGPDFDictionaryRef, width: Int, height: Int) -> ImageMeta {
        var bpc: CGPDFInteger = 8
        CGPDFDictionaryGetInteger(dict, "BitsPerComponent", &bpc)
        var meta = ImageMeta(bpc: Int(bpc), colorSpaceName: "DeviceGray", components: 1,
                             colorSpace: CGColorSpaceCreateDeviceGray(), indexLookup: nil, indexBase: 0, indexHival: 255)
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dict, "ColorSpace", &obj), let obj else { return meta }
        var namePtr: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(obj, .name, &namePtr), let namePtr {
            meta.colorSpaceName = String(cString: namePtr)
            switch meta.colorSpaceName {
            case "DeviceRGB", "RGB": meta.components = 3; meta.colorSpace = CGColorSpaceCreateDeviceRGB()
            case "DeviceGray", "G": meta.components = 1; meta.colorSpace = CGColorSpaceCreateDeviceGray()
            case "DeviceCMYK", "CMYK": meta.components = 4; meta.colorSpace = CGColorSpaceCreateDeviceCMYK()
            default: break
            }
            return meta
        }
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(obj, .array, &array), let array {
            var first: UnsafePointer<CChar>?
            guard CGPDFArrayGetName(array, 0, &first), let first else { return meta }
            let csName = String(cString: first)
            meta.colorSpaceName = csName
            switch csName {
            case "ICCBased":
                var comps = 3
                var ref: CGPDFObjectRef?
                if CGPDFArrayGetObject(array, 1, &ref), let ref {
                    var stream: CGPDFStreamRef?
                    if CGPDFObjectGetValue(ref, .stream, &stream), let stream, let sd = CGPDFStreamGetDictionary(stream) {
                        var n: CGPDFInteger = 0
                        if CGPDFDictionaryGetInteger(sd, "N", &n), n > 0 { comps = Int(n) }
                    }
                }
                meta.components = comps
                meta.colorSpace = spaceFor(components: comps)
            case "CalRGB": meta.components = 3; meta.colorSpace = CGColorSpaceCreateDeviceRGB()
            case "CalGray": meta.components = 1; meta.colorSpace = CGColorSpaceCreateDeviceGray()
            case "Indexed":
                // [/Indexed base hival lookup]
                meta.components = 1
                var hival: CGPDFInteger = 255
                if CGPDFArrayGetInteger(array, 2, &hival) { meta.indexHival = Int(hival) }
                // base color space
                var baseObj: CGPDFObjectRef?
                var baseComps = 3
                if CGPDFArrayGetObject(array, 1, &baseObj), let baseObj {
                    var baseName: UnsafePointer<CChar>?
                    if CGPDFObjectGetValue(baseObj, .name, &baseName), let baseName {
                        switch String(cString: baseName) {
                        case "DeviceGray", "CalGray", "G": baseComps = 1
                        case "DeviceRGB", "CalRGB", "RGB": baseComps = 3
                        case "DeviceCMYK", "CMYK": baseComps = 4
                        default: baseComps = 3
                        }
                    }
                }
                meta.components = baseComps
                meta.colorSpace = spaceFor(components: baseComps)
                // lookup table: can be a stream (CGPDFStreamCopyData) or string
                var lookupObj: CGPDFObjectRef?
                if CGPDFArrayGetObject(array, 3, &lookupObj), let lookupObj {
                    var lookupStream: CGPDFStreamRef?
                    if CGPDFObjectGetValue(lookupObj, .stream, &lookupStream), let lookupStream {
                        var fmt = CGPDFDataFormat.raw
                        if let d = CGPDFStreamCopyData(lookupStream, &fmt) {
                            meta.indexLookup = [UInt8](d as Data)
                        }
                    } else {
                        // Try string via CGPDFStringGetBytePtr
                        var strRef: CGPDFStringRef?
                        if CGPDFObjectGetValue(lookupObj, .string, &strRef), let strRef,
                           let bytes = CGPDFStringGetBytePtr(strRef) {
                            let len = CGPDFStringGetLength(strRef)
                            meta.indexLookup = Array(UnsafeBufferPointer(start: bytes, count: len))
                        }
                    }
                }
            case "Separation", "DeviceN", "DeviceGray", "DeviceRGB":
                meta.components = 1
                meta.colorSpace = CGColorSpaceCreateDeviceGray()
            default:
                meta.components = 1
                meta.colorSpace = CGColorSpaceCreateDeviceGray()
            }
        }
        return meta
    }

    private static func spaceFor(components: Int) -> CGColorSpace? {
        switch components {
        case 1: return CGColorSpaceCreateDeviceGray()
        case 3: return CGColorSpaceCreateDeviceRGB()
        case 4: return CGColorSpaceCreateDeviceCMYK()
        default: return nil
        }
    }

    private static func decodeRawStream(data: Data, dict: CGPDFDictionaryRef,
                                        width: Int, height: Int, options: Options) -> CGImage? {
        let meta = readMetadata(dict: dict, width: width, height: height)
        // Indexed 色彩空间：按字节查表 → RGB/Gray/CMYK
        if meta.colorSpaceName == "Indexed", let lookup = meta.indexLookup {
            return decodeIndexed(data: data, width: width, height: height, lookup: lookup,
                                 baseComponents: meta.components, bpc: meta.bpc,
                                 hival: meta.indexHival)
        }
        guard let colorSpace = meta.colorSpace, meta.components > 0 else { return nil }
        let bpc = max(1, min(meta.bpc, 16))
        // 计算每行字节数：ceil(width * components * bpc / 8)
        let bitsPerPixel = meta.components * bpc
        let bytesPerRow = (width * bitsPerPixel + 7) / 8
        guard data.count >= bytesPerRow * height else { return nil }

        // SMask / Mask 透明处理
        let alphaData = decodeSMask(dict: dict, width: width, height: height)

        if bpc == 8 && alphaData == nil && !hasColorKeyMask(dict) {
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            let out = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: meta.components * 8,
                              bytesPerRow: bytesPerRow, space: colorSpace,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            return out
        }
        // 展开为 8 位 RGBA（支持 1/2/4/16 位、透明通道与色键掩码）
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorKey = colorKeyMask(dict)
        // 逐像素读取原始分量
        func sample(row: Int, col: Int, comp: Int) -> Int {
            let bitIndex = col * bitsPerPixel + comp * bpc
            let byteIndex = row * bytesPerRow + bitIndex / 8
            if bpc == 8 { return Int(data[byteIndex]) }
            if bpc == 16 {
                let hi = byteIndex < data.count ? Int(data[byteIndex]) : 0
                return hi // 高 8 位
            }
            // 1/2/4 位：从字节中提取
            let bitOffset = bitIndex % 8
            let byte = byteIndex < data.count ? data[byteIndex] : 0
            let shift = 8 - bpc - bitOffset
            let mask = (1 << bpc) - 1
            let val = (Int(byte) >> shift) & mask
            // 扩展到 0...255
            return val * 255 / mask
        }
        let comps = meta.components
        for y in 0..<height {
            for x in 0..<width {
                var compsVal = [Int](repeating: 0, count: comps)
                for c in 0..<comps { compsVal[c] = sample(row: y, col: x, comp: c) }
                var r = 0, g = 0, b = 0
                switch meta.colorSpaceName {
                case "DeviceGray", "CalGray", "G":
                    r = compsVal[0]; g = r; b = r
                case "DeviceCMYK", "CMYK":
                    if comps >= 4 {
                        let c0 = Double(compsVal[0]) / 255, m0 = Double(compsVal[1]) / 255
                        let y0 = Double(compsVal[2]) / 255, k0 = Double(compsVal[3]) / 255
                        r = Int(255 * (1 - c0) * (1 - k0)); g = Int(255 * (1 - m0) * (1 - k0)); b = Int(255 * (1 - y0) * (1 - k0))
                    }
                default:
                    r = compsVal[0]
                    g = comps >= 2 ? compsVal[1] : r
                    b = comps >= 3 ? compsVal[2] : r
                }
                var a = 255
                if let sm = alphaData, y < sm.h, x < sm.w {
                    a = Int(sm.bytes[y * sm.w + x])
                } else if let ck = colorKey, comps >= 1, ck.count >= 2 {
                    // ColorKey 数组 [min1 max1 min2 max2 ...]：若所有分量都落在掩码区间 → 透明
                    var masked = true
                    for c in 0..<min(comps, ck.count / 2) {
                        let v = compsVal[c]
                        if v < ck[c * 2] || v > ck[c * 2 + 1] { masked = false; break }
                    }
                    if masked { a = 0 }
                }
                let o = (y * width + x) * 4
                rgba[o] = UInt8(clamping: r); rgba[o + 1] = UInt8(clamping: g)
                rgba[o + 2] = UInt8(clamping: b); rgba[o + 3] = UInt8(clamping: a)
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 给已解码图像叠加 /SMask（或 /Mask 色键），再按 preserveAlpha 决定保留还是转为不透明白底。
    private static func applyAlphaPolicy(_ image: CGImage, dict: CGPDFDictionaryRef, width: Int, height: Int, options: Options) -> CGImage {
        if !options.preserveAlpha {
            // 剥离 alpha：合成到白底 RGB
            guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return ctx.makeImage() ?? image
        }
        // 保留透明：解析 /SMask，若原图没有 alpha 通道或不透明则叠加
        guard let sm = decodeSMask(dict: dict, width: width, height: height) else { return image }
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let data = ctx.data {
            let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    // SMask 尺寸与原图一致时按像素取 alpha；否则按比例采最近邻
                    let sx = min(sm.w - 1, x * sm.w / max(1, w))
                    let sy = min(sm.h - 1, y * sm.h / max(1, h))
                    let a = sm.bytes[sy * sm.w + sx]
                    let idx = (y * w + x) * 4
                    // 先按预乘格式还原再乘 alpha
                    let r = Int(ptr[idx]), g = Int(ptr[idx + 1]), b = Int(ptr[idx + 2])
                    ptr[idx] = UInt8(r * Int(a) / 255)
                    ptr[idx + 1] = UInt8(g * Int(a) / 255)
                    ptr[idx + 2] = UInt8(b * Int(a) / 255)
                    ptr[idx + 3] = a
                }
            }
        }
        return ctx.makeImage() ?? image
    }

    private static func decodeIndexed(data: Data, width: Int, height: Int, lookup: [UInt8],
                                      baseComponents: Int, bpc: Int, hival: Int) -> CGImage? {
        let b = max(1, min(bpc, 8))
        let bytesPerRow = (width * b + 7) / 8
        guard data.count >= bytesPerRow * height else { return nil }
        let maxIndex = max(0, min(hival, lookup.count / max(1, baseComponents) - 1))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let bitIndex = x * b
                let byte = data[y * bytesPerRow + bitIndex / 8]
                let shift = 8 - b - (bitIndex % 8)
                let raw = (Int(byte) >> shift) & ((1 << b) - 1)
                let idx = min(raw, max(0, maxIndex)) * baseComponents
                var r = 0, g = 0, bl = 0
                switch baseComponents {
                case 1:
                    r = idx < lookup.count ? Int(lookup[idx]) : 0; g = r; bl = r
                case 4:
                    if idx + 3 < lookup.count {
                        let c0 = Double(lookup[idx]) / 255, m0 = Double(lookup[idx + 1]) / 255
                        let y0 = Double(lookup[idx + 2]) / 255, k0 = Double(lookup[idx + 3]) / 255
                        r = Int(255 * (1 - c0) * (1 - k0)); g = Int(255 * (1 - m0) * (1 - k0)); bl = Int(255 * (1 - y0) * (1 - k0))
                    }
                default:
                    if idx + 2 < lookup.count {
                        r = Int(lookup[idx]); g = Int(lookup[idx + 1]); bl = Int(lookup[idx + 2])
                    }
                }
                let o = (y * width + x) * 4
                rgba[o] = UInt8(clamping: r); rgba[o + 1] = UInt8(clamping: g); rgba[o + 2] = UInt8(clamping: bl); rgba[o + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        let baseImage = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        return baseImage
    }

    /// 解析 /SMask（灰阶 Image XObject）为 alpha 数组。
    private static func decodeSMask(dict: CGPDFDictionaryRef, width: Int, height: Int) -> (w: Int, h: Int, bytes: [UInt8])? {
        var maskObj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dict, "SMask", &maskObj), let maskObj else { return nil }
        var maskStream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(maskObj, .stream, &maskStream), let maskStream,
              let md = CGPDFStreamGetDictionary(maskStream) else { return nil }
        var mw: CGPDFInteger = 0, mh: CGPDFInteger = 0
        CGPDFDictionaryGetInteger(md, "Width", &mw)
        CGPDFDictionaryGetInteger(md, "Height", &mh)
        guard mw > 0, mh > 0 else { return nil }
        var mbpc: CGPDFInteger = 8
        CGPDFDictionaryGetInteger(md, "BitsPerComponent", &mbpc)
        var fmt = CGPDFDataFormat.raw
        guard let raw = CGPDFStreamCopyData(maskStream, &fmt) else { return nil }
        let mdata = raw as Data
        let w = Int(mw), h = Int(mh), bpc = max(1, min(Int(mbpc), 8))
        let bytesPerRow = (w * bpc + 7) / 8
        guard mdata.count >= bytesPerRow * h else { return nil }
        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let bitIndex = x * bpc
                let byte = mdata[y * bytesPerRow + bitIndex / 8]
                if bpc == 8 { out[y * w + x] = byte }
                else {
                    let shift = 8 - bpc - (bitIndex % 8)
                    let val = (Int(byte) >> shift) & ((1 << bpc) - 1)
                    out[y * w + x] = UInt8(val * 255 / ((1 << bpc) - 1))
                }
            }
        }
        return (w, h, out)
    }

    private static func hasColorKeyMask(_ dict: CGPDFDictionaryRef) -> Bool {
        colorKeyMask(dict) != nil
    }

    private static func colorKeyMask(_ dict: CGPDFDictionaryRef) -> [Int]? {
        var maskObj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dict, "Mask", &maskObj), let maskObj else { return nil }
        var array: CGPDFArrayRef?
        guard CGPDFObjectGetValue(maskObj, .array, &array), let array else { return nil }
        let count = CGPDFArrayGetCount(array)
        guard count > 0 else { return nil }
        var vals: [Int] = []
        for i in 0..<count {
            var v: CGPDFInteger = 0
            if CGPDFArrayGetInteger(array, i, &v) { vals.append(Int(v)) }
        }
        return vals.isEmpty ? nil : vals
    }

    // MARK: - 辅助

    /// 完整 SHA256 哈希（宽高 + 全部流数据，避免采样哈希碰撞误去重）。
    private static func contentHash(_ data: Data, width: Int, height: Int) -> String {
        var hasher = SHA256()
        withUnsafeBytes(of: Int64(width)) { hasher.update(bufferPointer: $0) }
        withUnsafeBytes(of: Int64(height)) { hasher.update(bufferPointer: $0) }
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func writeImage(_ image: CGImage, to url: URL, type: UTType, quality: CGFloat? = nil) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = max(0.05, min(1.0, quality)) }
        CGImageDestinationAddImage(dest, image, props.isEmpty ? nil : props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
