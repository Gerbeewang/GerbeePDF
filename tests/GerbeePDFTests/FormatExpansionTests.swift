// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import PDFCoreKit
@testable import PDFExtrasKit
@testable import PDFOCRKit

final class FormatExpansionTests: XCTestCase {
    private var tmpDir: URL!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-fmt-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        super.tearDown()
    }

    private func makeSolidImage(width: Int, height: Int, color: NSColor) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    func testSupportedExtensionsIncludeNewImageAndOfficeFormats() {
        for ext in ["heic", "heif", "webp", "tif", "tiff", "bmp", "gif", "ico", "avif", "svg"] {
            XCTAssertTrue(ImageSupport.isSupportedImage(URL(fileURLWithPath: "/tmp/a.\(ext)")), "missing image ext: \(ext)")
            XCTAssertTrue(PDFImportService.isSupported(URL(fileURLWithPath: "/tmp/a.\(ext)")))
        }
        for ext in ["doc", "docx", "rtf", "ppt", "pptx", "xls", "xlsx", "csv", "txt", "md", "html"] {
            XCTAssertTrue(PDFImportService.isSupported(URL(fileURLWithPath: "/tmp/a.\(ext)")), "missing doc ext: \(ext)")
        }
    }

    func testMultiPageTiffExpandsAllPages() throws {
        let tiffURL = tmpDir.appendingPathComponent("multi.tiff")
        guard let dest = CGImageDestinationCreateWithURL(tiffURL as CFURL, UTType.tiff.identifier as CFString, 3, nil) else {
            return XCTFail("Failed to create TIFF destination")
        }
        CGImageDestinationAddImage(dest, makeSolidImage(width: 120, height: 160, color: .red), nil)
        CGImageDestinationAddImage(dest, makeSolidImage(width: 160, height: 120, color: .green), nil)
        CGImageDestinationAddImage(dest, makeSolidImage(width: 100, height: 100, color: .blue), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        XCTAssertEqual(ImageSupport.frameCount(of: tiffURL), 3)
        XCTAssertTrue(ImageSupport.isMultiPageTiff(tiffURL))

        let pdfURL = tmpDir.appendingPathComponent("multi.pdf")
        try PDFPageBuilder.writeImagePDF(images: [tiffURL], outputURL: pdfURL)
        let doc = try XCTUnwrap(PDFDocument(url: pdfURL))
        XCTAssertEqual(doc.pageCount, 3)

        let pdfURL2 = tmpDir.appendingPathComponent("multi-import.pdf")
        let importedPages = try PDFImportService.importToPDF(inputURL: tiffURL, outputURL: pdfURL2)
        XCTAssertEqual(importedPages, 3)
    }

    func testBmpGifAndSvgConvertToPDF() throws {
        let bmpURL = tmpDir.appendingPathComponent("sample.bmp")
        let gifURL = tmpDir.appendingPathComponent("sample.gif")
        let svgURL = tmpDir.appendingPathComponent("sample.svg")
        let img = makeSolidImage(width: 80, height: 60, color: .orange)

        let bmpDest = try XCTUnwrap(CGImageDestinationCreateWithURL(bmpURL as CFURL, UTType.bmp.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(bmpDest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(bmpDest))

        let gifDest = try XCTUnwrap(CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(gifDest, img, nil)
        CGImageDestinationAddImage(gifDest, makeSolidImage(width: 80, height: 60, color: .purple), nil)
        XCTAssertTrue(CGImageDestinationFinalize(gifDest))

        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
          <rect width="120" height="80" fill="#2563EB"/>
          <circle cx="60" cy="40" r="24" fill="#FFFFFF"/>
        </svg>
        """
        try svg.write(to: svgURL, atomically: true, encoding: .utf8)

        for (src, name) in [(bmpURL, "bmp"), (gifURL, "gif"), (svgURL, "svg")] {
            let out = tmpDir.appendingPathComponent("\(name).pdf")
            let pages = try PDFImportService.importToPDF(inputURL: src, outputURL: out)
            XCTAssertEqual(pages, 1, "expected 1 page for \(name)")
            XCTAssertEqual(PDFDocument(url: out)?.pageCount, 1)
        }
    }

    func testCsvImportsToSearchablePDF() throws {
        let csvURL = tmpDir.appendingPathComponent("data.csv")
        let content = "名称,数量,备注\n苹果,10,\"红色,新鲜\"\n香蕉,5,进口\n"
        try content.write(to: csvURL, atomically: true, encoding: .utf8)
        let out = tmpDir.appendingPathComponent("data.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: csvURL, outputURL: out)
        XCTAssertEqual(pages, 1)
        let doc = try XCTUnwrap(PDFDocument(url: out))
        let text = doc.string ?? ""
        XCTAssertTrue(text.contains("苹果"))
        XCTAssertTrue(text.contains("红色,新鲜"))
    }

    func testPptxWithoutLibreOfficeThrowsClearGuidance() throws {
        guard WordExporter.findLibreOffice() == nil else { return }
        let pptxURL = tmpDir.appendingPathComponent("deck.pptx")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: pptxURL)
        let out = tmpDir.appendingPathComponent("deck.pdf")
        XCTAssertThrowsError(try PDFImportService.importToPDF(inputURL: pptxURL, outputURL: out)) { err in
            XCTAssertTrue(err.localizedDescription.contains("LibreOffice"), "unexpected error: \(err.localizedDescription)")
        }
    }

    func testMultiPageTiffMergeAndBatchPrintPreserveAllPages() throws {
        let tiffURL = tmpDir.appendingPathComponent("scan3p.tiff")
        guard let dest = CGImageDestinationCreateWithURL(tiffURL as CFURL, UTType.tiff.identifier as CFString, 3, nil) else {
            return XCTFail("Failed to create TIFF destination")
        }
        CGImageDestinationAddImage(dest, makeSolidImage(width: 100, height: 140, color: .red), nil)
        CGImageDestinationAddImage(dest, makeSolidImage(width: 140, height: 100, color: .green), nil)
        CGImageDestinationAddImage(dest, makeSolidImage(width: 90, height: 90, color: .blue), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let bmpURL = tmpDir.appendingPathComponent("cover.bmp")
        let bmpDest = try XCTUnwrap(CGImageDestinationCreateWithURL(bmpURL as CFURL, UTType.bmp.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(bmpDest, makeSolidImage(width: 80, height: 80, color: .yellow), nil)
        XCTAssertTrue(CGImageDestinationFinalize(bmpDest))

        // 合并应展开全部 3 帧 + 1 页 BMP = 4 页
        let mergedURL = tmpDir.appendingPathComponent("merged.pdf")
        try PDFDocumentService.merge(inputs: [bmpURL, tiffURL], outputURL: mergedURL)
        XCTAssertEqual(PDFDocument(url: mergedURL)?.pageCount, 4)

        // 批量打印统计与展开应为 1 + 3 = 4 页
        let plan = BatchPrintPlan.inspect(urls: [bmpURL, tiffURL])
        XCTAssertEqual(plan.totalPages, 4)
        let batchOut = tmpDir.appendingPathComponent("batch.pdf")
        try PDFDocumentService.compose(pages: plan.makePageRefs(), options: MergeOptions(outputURL: batchOut))
        XCTAssertEqual(PDFDocument(url: batchOut)?.pageCount, 4)
    }

    func testOversizedSvgPreservesAspectRatio() throws {
        let svgURL = tmpDir.appendingPathComponent("wide.svg")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="8000" height="4000" viewBox="0 0 8000 4000">
          <rect width="8000" height="4000" fill="#2563EB"/>
        </svg>
        """
        try svg.write(to: svgURL, atomically: true, encoding: .utf8)
        let cg = try XCTUnwrap(ImageSupport.loadCGImage(from: svgURL))
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), 4096)
        let ratio = Double(cg.width) / Double(cg.height)
        XCTAssertEqual(ratio, 2.0, accuracy: 0.05)
    }

    func testUtf8BomCsvStripsLeadingBom() throws {
        let csvURL = tmpDir.appendingPathComponent("bom.csv")
        var bytes = Data([0xEF, 0xBB, 0xBF])
        bytes.append("名称,分类\n苹果,水果\n".data(using: .utf8)!)
        try bytes.write(to: csvURL)
        let out = tmpDir.appendingPathComponent("bom.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: csvURL, outputURL: out)
        XCTAssertEqual(pages, 1)
        let text = try XCTUnwrap(PDFDocument(url: out)?.string)
        XCTAssertFalse(text.unicodeScalars.contains("\u{FEFF}"), "BOM should be stripped: \(text)")
        XCTAssertTrue(text.contains("名称"), "extracted text: \(text)")
        XCTAssertTrue(text.contains("苹果"), "extracted text: \(text)")
    }
}
