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
}
