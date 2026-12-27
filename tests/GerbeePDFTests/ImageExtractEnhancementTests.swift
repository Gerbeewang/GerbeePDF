// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import ImageIO
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #9 提取内嵌图片增强：原样导出、SMask 透明、1/2/4/16 位与 Indexed、TIFF、全量去重页列表、
/// /Do 引用检查、加密解锁、不支持编码报告。
final class ImageExtractEnhancementTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-imgext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// 构造含指定 JPEG 图片的 1 页 PDF（用 CGPDFContext draw CGImage → 作为 JPEG XObject 内嵌）。
    static func makePDFWithImage(_ url: URL, image: CGImage, pages: Int = 1, extraRect: CGRect? = nil) throws {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            ctx.draw(image, in: CGRect(x: 40, y: 40, width: 160, height: 120))
            if let r = extraRect {
                ctx.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)); ctx.fill(r)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func makeJPEGImage(width: Int = 120, height: Int = 90, quality: CGFloat = 0.85) -> (CGImage, Data) {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let img = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let jcg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data, nil)!, 0, nil)!
        return (jcg, data as Data)
    }

    func testOriginalFormatByteExactJPEG() throws {
        let (jpeg, jpegData) = Self.makeJPEGImage()
        let pdf = tmp.appendingPathComponent("img.pdf")
        try Self.makePDFWithImage(pdf, image: jpeg)
        let out = tmp.appendingPathComponent("orig")
        let results = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: out,
                                                          options: .init(format: .png, keepOriginalFormat: true))
        let saved = results.compactMap { $0.fileURL }
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(results.first?.originalFormat, .jpeg)
        let extracted = try Data(contentsOf: saved[0])
        XCTAssertEqual(extracted, jpegData, "保持原始格式时导出字节应与内嵌 JPEG 流逐字节一致")
    }

    func testTIFFOutputAndMetadata() throws {
        let (jpeg, _) = Self.makeJPEGImage()
        let pdf = tmp.appendingPathComponent("img.pdf")
        try Self.makePDFWithImage(pdf, image: jpeg)
        let out = tmp.appendingPathComponent("tiff")
        let results = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: out,
                                                          options: .init(format: .tiff))
        XCTAssertEqual(results.count, 1)
        let url = try XCTUnwrap(results[0].fileURL)
        XCTAssertEqual(url.pathExtension, "tiff")
        XCTAssertEqual(results[0].bitsPerComponent, 8)
        XCTAssertFalse(results[0].colorSpaceName.isEmpty)
        XCTAssertTrue(NSImage(contentsOf: url) != nil)
    }

    func testDeduplicateRecordsAllPages() throws {
        let (jpeg, _) = Self.makeJPEGImage()
        let pdf = tmp.appendingPathComponent("multi.pdf")
        try Self.makePDFWithImage(pdf, image: jpeg, pages: 3)
        let out = tmp.appendingPathComponent("dedup")
        let results = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: out)
        XCTAssertEqual(results.count, 1, "同一张图在 3 页都应去重为 1 份")
        XCTAssertEqual(results[0].pages, [0, 1, 2], "应记录重复图片出现的全部页码")
    }

    /// 手写 PDF：含 SMask 透明 RGB 图片 + 未引用孤立图片 + 索引色 4 位图片。
    static func buildManualPDF(_ url: URL) throws {
        // 原始流数据
        // 2x2 RGB pixels: red, green, transparent(blue with alpha 0), white
        let rgb: [UInt8] = [255,0,0, 0,255,0, 0,0,255, 255,255,255]
        let rgbData = Data(rgb)
        let alpha: [UInt8] = [255, 255, 0, 128]
        let alphaData = Data(alpha)
        // 2x2 8-bit Indexed with lookup 2 colors (RGB): [red, green]
        let indexedPixels: [UInt8] = [0,1, 1,0]
        let indexedData = Data(indexedPixels)
        let lookupData = Data([255,0,0, 0,255,0])
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ num: Int, _ body: String, stream: Data? = nil) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8))
            out.append(Data(body.utf8))
            if let s = stream {
                out.append(Data("\nstream\n".utf8))
                out.append(s)
                out.append(Data("\nendstream".utf8))
            }
            out.append(Data("\nendobj\n".utf8))
        }
        // 1 Catalog, 2 Pages, 3 Page, 4 Contents
        addObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        // XObjects: Im1 RGBA w/SMask(5), Im2 unreferenced, Im3 indexed 8bit
        let res = "<< /XObject << /Im1 4 0 R /Im2 6 0 R /Im3 7 0 R >> >>"
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources \(res) /Contents 8 0 R >>")
        // Im1: 2x2 RGB, SMask 5 0 R
        let im1Dict = "<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 5 0 R /Length \(rgbData.count) >>"
        // store raw stream (Length correct)
        addObj(4, im1Dict, stream: rgbData)
        let smaskDict = "<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length \(alphaData.count) >>"
        addObj(5, smaskDict, stream: alphaData)
        // Im2: 2x2 gray unreferenced
        let im2Dict = "<< /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 16 >>"
        let grayData = Data([UInt8](repeating: 128, count: 16))
        addObj(6, im2Dict, stream: grayData)
        // Im3: 2x2 Indexed (base DeviceRGB, hival 1) with lookup stream/string
        // use a separate stream object for lookup? Indexed lookup can be a stream (PDF 1.5)
        let lookupStream = lookupData
        // embed lookup as hex string inside array: <FF000000FF00>
        let im3Dict = "<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace [/Indexed /DeviceRGB 1 <FF000000FF00>] /BitsPerComponent 8 /Length \(indexedData.count) >>"
        addObj(7, im3Dict, stream: indexedData)
        // Contents: only draws Im1 and Im3 (Im2 unreferenced)
        let contents = "q 100 0 0 100 0 100 cm /Im1 Do Q q 50 0 0 50 120 20 cm /Im3 Do Q"
        addObj(8, "<< /Length \(contents.count) >>", stream: Data(contents.utf8))
        _ = lookupStream
        let xrefOff = out.count
        let maxObj = 8
        var xref = "xref\n0 \(maxObj + 1)\n0000000000 65535 f \n"
        for i in 1...maxObj {
            xref += String(format: "%010d 00000 n \n", offsets[i] ?? 0)
        }
        out.append(Data(xref.utf8))
        out.append(Data("trailer\n<< /Size \(maxObj + 1) /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n".utf8))
        try out.write(to: url)
    }

    func testSMaskAndIndexedAndReferenceCheck() throws {
        let pdf = tmp.appendingPathComponent("manual.pdf")
        try Self.buildManualPDF(pdf)
        let out = tmp.appendingPathComponent("manual-out")
        let results = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: out, options: .init(format: .png, minPixelSize: 1))
        // Im1 (RGB+SMask), Im2 (unreferenced), Im3 (Indexed) — Im2 未被引用
        let im1 = results.first { $0.resourceName == "Im1" }
        let im2 = results.first { $0.resourceName == "Im2" }
        let im3 = results.first { $0.resourceName == "Im3" }
        XCTAssertNotNil(im1, "应提取 Im1")
        XCTAssertNotNil(im2, "未跳过时应包含未引用 Im2")
        XCTAssertNotNil(im3, "应支持 Indexed 色彩空间")
        XCTAssertEqual(im1?.referenced, true)
        XCTAssertEqual(im2?.referenced, false, "Im2 未被内容流引用应标注 referenced=false")
        XCTAssertEqual(im1?.colorSpaceName, "DeviceRGB")
        XCTAssertEqual(im3?.colorSpaceName, "Indexed")

        // 透明通道检查：读取导出 PNG 的 alpha
        if let u = im1?.fileURL, let ns = NSImage(contentsOf: u), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let rep = NSBitmapImageRep(cgImage: cg)
            var hasTransparent = false, hasOpaque = false
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    if let c = rep.colorAt(x: x, y: y) {
                        if c.alphaComponent < 0.2 { hasTransparent = true }
                        if c.alphaComponent > 0.8 { hasOpaque = true }
                    }
                }
            }
            XCTAssertTrue(hasTransparent, "SMask alpha=0 的像素应透明")
            XCTAssertTrue(hasOpaque, "SMask alpha=255 的像素应不透明")
        } else {
            XCTFail("SMask 图片未导出")
        }

        // 跳过未引用
        let out2 = tmp.appendingPathComponent("manual-skip")
        let results2 = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: out2,
                                                           options: .init(format: .png, minPixelSize: 1, skipUnreferenced: true))
        XCTAssertNil(results2.first { $0.resourceName == "Im2" }, "skipUnreferenced 应跳过孤立对象")
        XCTAssertNotNil(results2.first { $0.resourceName == "Im1" })
    }

    func testEncryptedDocumentExtraction() throws {
        let (jpeg, _) = Self.makeJPEGImage()
        let pdf = tmp.appendingPathComponent("plain.pdf")
        try Self.makePDFWithImage(pdf, image: jpeg)
        let enc = tmp.appendingPathComponent("enc.pdf")
        let doc = try PDFDocumentService.open(url: pdf)
        XCTAssertTrue(doc.write(to: enc, withOptions: [.userPasswordOption: "pw", .ownerPasswordOption: "pw"]))
        let out = tmp.appendingPathComponent("enc-out")
        XCTAssertThrowsError(try PDFImageExtractor.extractImages(from: enc, outputDirectory: out))
        let results = try PDFImageExtractor.extractImages(from: enc, outputDirectory: out, password: "pw")
        XCTAssertFalse(results.compactMap { $0.fileURL }.isEmpty, "加密文档解锁后应可提取图片")
    }

    func testBitDepth1And16Decode() throws {
        // 用 CGImage raw provider 构造 16-bit 灰度/ 1-bit 灰度? 通过手写 PDF 图片流测试 decodeRawStream 分支
        // 1-bit 灰度 8x8：横向斑马纹 → 棋盘格；16-bit 灰度 2x2 取高字节
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ num: Int, _ body: String, stream: Data? = nil) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8)); out.append(Data(body.utf8))
            if let s = stream { out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8)) }
            out.append(Data("\nendobj\n".utf8))
        }
        addObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /B1 4 0 R /B16 5 0 R >> >> /Contents 6 0 R >>")
        // 1-bit 8x8: rows alternating 0xFF/0x00
        let oneBit = Data([0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00])
        addObj(4, "<< /Type /XObject /Subtype /Image /Width 8 /Height 8 /ColorSpace /DeviceGray /BitsPerComponent 1 /Length \(oneBit.count) >>", stream: oneBit)
        // 16-bit gray 2x2: values 0xFFFF, 0x0000, 0x8080, 0x4040
        let sixteen = Data([0xFF,0xFF, 0x00,0x00, 0x80,0x80, 0x40,0x40])
        addObj(5, "<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 16 /Length \(sixteen.count) >>", stream: sixteen)
        let contents = "q 100 0 0 100 0 100 cm /B1 Do Q q 100 0 0 100 100 0 cm /B16 Do Q"
        addObj(6, "<< /Length \(contents.count) >>", stream: Data(contents.utf8))
        let xrefOff = out.count
        var xref = "xref\n0 7\n0000000000 65535 f \n"
        for i in 1...6 { xref += String(format: "%010d 00000 n \n", offsets[i] ?? 0) }
        out.append(Data(xref.utf8))
        out.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n".utf8))
        let pdf = tmp.appendingPathComponent("bits.pdf")
        try out.write(to: pdf)
        let dir = tmp.appendingPathComponent("bits-out")
        let results = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: dir, options: .init(format: .png, minPixelSize: 1))
        XCTAssertTrue(results.contains { $0.resourceName == "B1" && $0.fileURL != nil }, "1 位图片应可解码导出")
        XCTAssertTrue(results.contains { $0.resourceName == "B16" && $0.fileURL != nil }, "16 位图片应可解码导出")
        XCTAssertTrue(results.first { $0.resourceName == "B1" }?.bitsPerComponent == 1)
        XCTAssertTrue(results.first { $0.resourceName == "B16" }?.bitsPerComponent == 16)
    }
}

extension ImageExtractEnhancementTests {
    func testOnlyIDsFilterAndPreserveAlphaToggle() throws {
        let pdf = tmp.appendingPathComponent("manual.pdf")
        try Self.buildManualPDF(pdf)
        // onlyIDs 过滤：仅导出 Im1
        let outAll = tmp.appendingPathComponent("all")
        let all = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: outAll, options: .init(minPixelSize: 1))
        let id1 = try XCTUnwrap(all.first { $0.resourceName == "Im1" }?.id)
        let outOne = tmp.appendingPathComponent("only")
        let one = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: outOne, options: .init(minPixelSize: 1, onlyIDs: [id1]))
        XCTAssertEqual(one.count, 1, "onlyIDs 应只导出勾选项")
        XCTAssertEqual(one.first?.resourceName, "Im1")
        // preserveAlpha=false：输出 PNG 不应带透明像素（alpha 0 → 合成白底）
        let outNoAlpha = tmp.appendingPathComponent("noalpha")
        let res = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: outNoAlpha, options: .init(format: .png, minPixelSize: 1, preserveAlpha: false))
        let im1 = try XCTUnwrap(res.first { $0.resourceName == "Im1" && $0.fileURL != nil })
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(im1.fileURL! as CFURL, nil)!, 0, nil))
        let rep = NSBitmapImageRep(cgImage: cg)
        var transparent = 0
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 1) < 0.99 { transparent += 1 } }
        XCTAssertEqual(transparent, 0, "preserveAlpha=false 时不应保留透明像素")
        // preserveAlpha=true：应保留 SMask 的透明像素（alpha=0 的蓝像素）
        let outAlpha = tmp.appendingPathComponent("alpha")
        let resA = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: outAlpha, options: .init(format: .png, minPixelSize: 1, preserveAlpha: true))
        let im1a = try XCTUnwrap(resA.first { $0.resourceName == "Im1" && $0.fileURL != nil })
        let cgA = try XCTUnwrap(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(im1a.fileURL! as CFURL, nil)!, 0, nil))
        let repA = NSBitmapImageRep(cgImage: cgA)
        var alphaZero = 0
        for y in 0..<repA.pixelsHigh { for x in 0..<repA.pixelsWide where (repA.colorAt(x: x, y: y)?.alphaComponent ?? 1) < 0.2 { alphaZero += 1 } }
        XCTAssertGreaterThan(alphaZero, 0, "preserveAlpha=true 应保留 SMask 透明")
    }

    func testSkipUnreferencedWithoutDo() throws {
        // 构造没有任何 /Do 内容流但含图片资源的页面：skipUnreferenced 应将其判为未引用并跳过
        let pdf = tmp.appendingPathComponent("nodo.pdf")
        try Self.buildManualPDF(pdf)
        // buildManualPDF 的页面内容流有 Do，先用正常提取验证 referenced 字段；另构造无 Do 页面
        let noDo = tmp.appendingPathComponent("nodo2.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let data = NSMutableData()
        let ctx = CGDataProvider(data: data) // placeholder
        _ = ctx
        // 直接手写一个无 Contents 的页面 + XObject 资源
        var out = Data("%PDF-1.4\n".utf8)
        var offs: [Int: Int] = [:]
        func add(_ n: Int, _ body: String) {
            offs[n] = out.count
            out.append(Data("\(n) 0 obj\n\(body)\nendobj\n".utf8))
        }
        add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        add(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        add(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /ImX 5 0 R >> >> >>")
        // image 4x4 RGB raw 48 bytes
        let raw = Data([UInt8](repeating: 128, count: 4 * 4 * 3))
        offs[5] = out.count
        out.append(Data("5 0 obj\n<< /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(raw.count) >>\nstream\n".utf8))
        out.append(raw)
        out.append(Data("\nendstream\nendobj\n".utf8))
        let xref = out.count
        out.append(Data("xref\n0 6\n0000000000 65535 f \n".utf8))
        for n in 1...5 {
            if let o = offs[n] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: noDo)
        let res = try PDFImageExtractor.extractImages(from: noDo, outputDirectory: tmp.appendingPathComponent("nodir"), options: .init(minPixelSize: 1, skipUnreferenced: true))
        XCTAssertEqual(res.count, 0, "页面无 /Do 引用时 skipUnreferenced 应跳过全部图片")
        _ = box; _ = pdf
    }
}

extension ImageExtractEnhancementTests {
    func testFormXObjectInheritingPageResourcesNotSkipped() throws {
        // 手工 PDF：页面内容流调用 /Fm1 Do，/Fm1 无自身 /Resources，继承页面资源调用 /Im1 Do；
        // --skip-unused 应识别 /Im1 被引用并提取。
        let pdf = tmp.appendingPathComponent("form-inherit.pdf")
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ num: Int, _ body: String, stream: Data? = nil) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8))
            out.append(Data(body.utf8))
            if let s = stream {
                out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8))
            }
            out.append(Data("\nendobj\n".utf8))
        }
        // 4x4 RGB 蓝图
        let img = Data([UInt8](repeating: 0, count: 4*4*3))
        let pageContent = Data("q /Fm1 Do Q\n".utf8)
        let formStream = Data("q /Im1 Do Q\n".utf8)
        addObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        // Page Resources 同时含 /Fm1 与 /Im1；Form 对象本身没有 /Resources
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Fm1 5 0 R /Im1 6 0 R >> >> /Contents 4 0 R >>")
        addObj(4, "<< /Length \(pageContent.count) >>", stream: pageContent)
        addObj(5, "<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] /Length \(formStream.count) >>", stream: formStream)
        addObj(6, "<< /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(img.count) >>", stream: img)
        let xref = out.count
        out.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for i in 1...6 {
            if let o = offsets[i] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: pdf)
        let res = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("form-out"),
                                                      options: .init(minPixelSize: 1, skipUnreferenced: true))
        XCTAssertEqual(res.count, 1, "继承页资源的 Form 内图片不应被 --skip-unused 跳过：\(res.map { $0.resourceName })")
        XCTAssertEqual(res.first?.resourceName, "Im1")
        XCTAssertTrue(res.first?.referenced == true)
    }
}

extension ImageExtractEnhancementTests {
    /// 页面资源 /XObject << /Am1 图片 /Zm1 无自有 /Resources 的 Form >>，页面仅调用 /Zm1 Do，
    /// Form 内调用 /Am1 Do。验证 skip-unused / 默认去重 / --no-dedup 均只导出 1 张且不被误标 [未引用]。
    func testFormInheritedResourcesReferencedOrderAm1BeforeZm1() throws {
        let pdf = tmp.appendingPathComponent("am1-zm1.pdf")
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ num: Int, _ body: String, stream: Data? = nil) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8))
            out.append(Data(body.utf8))
            if let s = stream {
                out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8))
            }
            out.append(Data("\nendobj\n".utf8))
        }
        let img = Data([UInt8](repeating: 90, count: 4 * 4 * 3))
        let pageContent = Data("q /Zm1 Do Q\n".utf8)
        let formStream = Data("q /Am1 Do Q\n".utf8)
        addObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Am1 5 0 R /Zm1 6 0 R >> >> /Contents 4 0 R >>")
        addObj(4, "<< /Length \(pageContent.count) >>", stream: pageContent)
        addObj(5, "<< /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(img.count) >>", stream: img)
        addObj(6, "<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] /Length \(formStream.count) >>", stream: formStream)
        let xref = out.count
        out.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for i in 1...6 {
            if let o = offsets[i] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: pdf)

        // 1) --skip-unused（skipUnreferenced = true）
        let skipRes = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("amz-skip"),
                                                          options: .init(minPixelSize: 1, skipUnreferenced: true))
        XCTAssertEqual(skipRes.count, 1, "skip-unused 应仅导出 1 张：\(skipRes.map { $0.resourceName })")
        XCTAssertEqual(skipRes.first?.resourceName, "Am1")
        XCTAssertTrue(skipRes.first?.referenced == true)
        XCTAssertFalse(skipRes.first?.note.contains("未引用") ?? false)
        // 2) 默认去重
        let defRes = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("amz-def"),
                                                         options: .init(minPixelSize: 1))
        XCTAssertEqual(defRes.count, 1, "默认去重应仅导出 1 张：\(defRes.map { $0.resourceName })")
        XCTAssertEqual(defRes.first?.resourceName, "Am1")
        XCTAssertTrue(defRes.first?.referenced == true, "Am1 被 Form 的 /Do 引用，不应误标未引用")
        XCTAssertFalse(defRes.first?.note.contains("未引用") ?? false, "不应误标 [未引用]：\(defRes.first?.note ?? "")")
        // 3) --no-dedup（deduplicate = false）：也不应因 Form 继承资源重复遍历而导出 2 张
        let noDedup = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("amz-nodedup"),
                                                          options: .init(minPixelSize: 1, deduplicate: false))
        XCTAssertEqual(noDedup.count, 1, "--no-dedup 应仅导出 1 张（无重复遍历）：\(noDedup.map { $0.resourceName })")
        XCTAssertEqual(noDedup.first?.resourceName, "Am1")
        XCTAssertTrue(noDedup.first?.referenced == true)
        XCTAssertFalse(noDedup.first?.note.contains("未引用") ?? false)
    }
}

extension ImageExtractEnhancementTests {
    /// 页面内容流无任何 /Do，仅资源里挂了未调用的继承型 Form（内部引用 /Am1 Do）：
    /// --skip-unused 不应因死 Form 而提取 /Am1。
    func testUnreferencedInheritedFormDoesNotLeakImagesUnderSkipUnused() throws {
        let pdf = tmp.appendingPathComponent("unused-form.pdf")
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ num: Int, _ body: String, stream: Data? = nil) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8))
            out.append(Data(body.utf8))
            if let s = stream {
                out.append(Data("\nstream\n".utf8)); out.append(s); out.append(Data("\nendstream".utf8))
            }
            out.append(Data("\nendobj\n".utf8))
        }
        let img = Data([UInt8](repeating: 70, count: 4 * 4 * 3))
        let pageContent = Data("q 0.5 0.5 100 100 re f Q\n".utf8) // 无任何 Do
        let formStream = Data("q /Am1 Do Q\n".utf8)
        addObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Am1 5 0 R /FmUnused 6 0 R >> >> /Contents 4 0 R >>")
        addObj(4, "<< /Length \(pageContent.count) >>", stream: pageContent)
        addObj(5, "<< /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(img.count) >>", stream: img)
        addObj(6, "<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] /Length \(formStream.count) >>", stream: formStream)
        let xref = out.count
        out.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for i in 1...6 {
            if let o = offsets[i] { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
            else { out.append(Data("0000000000 65535 f \n".utf8)) }
        }
        out.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try out.write(to: pdf)

        let skipRes = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("unused-skip"),
                                                          options: .init(minPixelSize: 1, skipUnreferenced: true))
        XCTAssertEqual(skipRes.count, 0, "未被调用的 Form 内图片不应逃过 --skip-unused：\(skipRes.map { $0.resourceName })")
        let defaultRes = try PDFImageExtractor.extractImages(from: pdf, outputDirectory: tmp.appendingPathComponent("unused-default"),
                                                             options: .init(minPixelSize: 1))
        XCTAssertEqual(defaultRes.count, 1)
        XCTAssertEqual(defaultRes.first?.referenced, false, "页面无 /Do 调用时图片应标记未引用")
    }
}