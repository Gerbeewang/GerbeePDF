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

    func testLibreOfficeMacOSCjkTargetsAndRegistryXcuAreValid() throws {
        let targets = PDFImportService.resolveMacOSCJKFontTargets()
        XCTAssertFalse(targets.sans.isEmpty)
        XCTAssertFalse(targets.serif.isEmpty)
        // 绝不指向可能触发 macOS 15/26 hvgl 豆腐块的 PingFang 或日文字体 Hiragino Sans
        XCTAssertNotEqual(targets.sans, "PingFang SC")
        XCTAssertNotEqual(targets.sans, "苹方-简")
        XCTAssertNotEqual(targets.sans, "Hiragino Sans")

        let xcu = PDFImportService.buildLibreOfficeRegistryXcu(sansTarget: targets.sans, serifTarget: targets.serif)
        XCTAssertTrue(xcu.contains(#"<prop oor:name="UseSkia" oor:op="fuse"><value>false</value></prop>"#))
        XCTAssertTrue(xcu.contains(#"<prop oor:name="CJKFont" oor:op="fuse"><value>true</value></prop>"#))
        XCTAssertTrue(xcu.contains(#"<prop oor:name="DefaultLocale_CJK" oor:op="fuse"><value>zh-CN</value></prop>"#))
        XCTAssertTrue(xcu.contains(#"<prop oor:name="ReplaceFont" oor:op="fuse"><value>Microsoft YaHei</value></prop>"#))
        XCTAssertTrue(xcu.contains(#"<prop oor:name="ReplaceFont" oor:op="fuse"><value>宋体</value></prop>"#))
        XCTAssertTrue(xcu.contains(#"<prop oor:name="ReplaceFont" oor:op="fuse"><value>等线</value></prop>"#))
        // 严禁包含会导致 LibreOffice 整份配置失效的无效 schema 路径
        XCTAssertFalse(xcu.contains("/org.openoffice.VCL/DefaultFonts"))
        // 确认是合法 XML
        let parsed = try XMLDocument(xmlString: xcu)
        XCTAssertNotNil(parsed.rootElement())

        // 校验 Fontconfig 配置包含 macOS 系统字体目录与中文字体别名
        let fcXml = PDFImportService.buildMacOSFontconfigXml(
            libreOffice: URL(fileURLWithPath: "/Applications/LibreOffice.app/Contents/MacOS/soffice"),
            cacheDir: tmpDir
        )
        XCTAssertTrue(fcXml.contains("/System/Library/Fonts"))
        XCTAssertTrue(fcXml.contains("Hiragino Sans GB"))
        XCTAssertTrue(fcXml.contains("Microsoft YaHei"))
        XCTAssertTrue(fcXml.contains("宋体"))
        let fcParsed = try XMLDocument(xmlString: fcXml)
        XCTAssertNotNil(fcParsed.rootElement())
    }

    func testLibreOfficeEndToEndWordAndExcelEmbedCjkFonts() throws {
        guard WordExporter.findLibreOffice() != nil else { return }

        // 构造一个含中文与西文字体声明的 .xlsx 并走真实 LibreOffice 转换
        let xlsxSrcDir = tmpDir.appendingPathComponent("e2e-xlsx")
        try FileManager.default.createDirectory(at: xlsxSrcDir.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: xlsxSrcDir.appendingPathComponent("xl/_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: xlsxSrcDir.appendingPathComponent("xl/worksheets"), withIntermediateDirectories: true)
        try #"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>"#.write(
            to: xlsxSrcDir.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>"#.write(
            to: xlsxSrcDir.appendingPathComponent("_rels/.rels"), atomically: true, encoding: .utf8)
        try #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>"#.write(
            to: xlsxSrcDir.appendingPathComponent("xl/_rels/workbook.xml.rels"), atomically: true, encoding: .utf8)
        try #"<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="课程表" sheetId="1" r:id="rId1"/></sheets></workbook>"#.write(
            to: xlsxSrcDir.appendingPathComponent("xl/workbook.xml"), atomically: true, encoding: .utf8)
        try #"<?xml version="1.0" encoding="UTF-8"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="12"/><name val="宋体"/></font></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0"/></cellXfs></styleSheet>"#.write(
            to: xlsxSrcDir.appendingPathComponent("xl/styles.xml"), atomically: true, encoding: .utf8)
        try #"<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr" s="1"><is><t>课程名称</t></is></c><c r="B1" t="inlineStr" s="0"><is><t>基础概念与工具</t></is></c></row></sheetData></worksheet>"#.write(
            to: xlsxSrcDir.appendingPathComponent("xl/worksheets/sheet1.xml"), atomically: true, encoding: .utf8)

        let xlsxURL = tmpDir.appendingPathComponent("e2e-zh.xlsx")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = xlsxSrcDir
        zip.arguments = ["-qq", "-r", xlsxURL.path, "."]
        try zip.run(); zip.waitUntilExit()

        let outPdf = tmpDir.appendingPathComponent("e2e-zh.pdf")
        let pages = try PDFImportService.importToPDF(
            inputURL: xlsxURL,
            outputURL: outPdf,
            options: PDFImportService.Options(useLibreOffice: true)
        )
        XCTAssertGreaterThanOrEqual(pages, 1)
        let pdfBytes = try Data(contentsOf: outPdf)
        let latin = String(data: pdfBytes, encoding: .isoLatin1) ?? ""
        // 必须嵌入真实的系统 CJK 字体（绝不能退化为只有 OpenSymbol/LinuxLibertineG 豆腐块）
        let hasCjkFont = ["HiraginoSansGB", "STSongti", "STHeiti", "ArialUnicodeMS", "SourceHan", "PingFang"].contains {
            latin.contains($0)
        }
        XCTAssertTrue(hasCjkFont, "转换后的 Excel PDF 未嵌入任何中文字体，可能出现豆腐块")
        let text = try XCTUnwrap(PDFDocument(url: outPdf)?.string)
        XCTAssertTrue(text.contains("课程名称"), "提取文本异常：\(text)")
        XCTAssertTrue(text.contains("基础概念与工具"), "提取文本异常：\(text)")

        // 同步验证 PDF → 保版面 Word（必须使用 writer_pdf_import，不再退出码 1）
        let backDocx = tmpDir.appendingPathComponent("e2e-back.docx")
        try WordExporter.export(url: outPdf, to: backDocx, strategy: .layoutPreserving)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backDocx.path))
        let backAttrs = try FileManager.default.attributesOfItem(atPath: backDocx.path)
        XCTAssertGreaterThan((backAttrs[.size] as? NSNumber)?.intValue ?? 0, 1000)
    }

    func testOoxmlNormalizationRepairsCjkDocxAndXlsxAndSkipsPureAscii() throws {
        // 1) DOCX XML 规范化：保留原 w:lang 避免 Writer 东亚网格撑大行高，仅修复西文 w:eastAsia 与 theme <a:ea typeface=""/>
        let stylesXml = #"<w:rPr><w:rFonts w:ascii="Cambria" w:hAnsi="Cambria" w:eastAsia="Cambria"/><w:lang w:val="en-US" w:eastAsia="en-US"/></w:rPr>"#
        let normStyles = PDFImportService.normalizeOoxmlXml(stylesXml, ext: "docx", relPath: "word/styles.xml",
                                                            sansTarget: "冬青黑体简体中文", serifTarget: "宋体-简")
        XCTAssertTrue(normStyles.contains(#"w:lang w:val="en-US" w:eastAsia="en-US""#))
        XCTAssertTrue(normStyles.contains(#"w:eastAsia="冬青黑体简体中文""#))
        XCTAssertTrue(normStyles.contains(#"w:ascii="Cambria""#))

        let themeXml = #"<a:minorFont><a:latin typeface="Cambria"/><a:ea typeface=""/><a:font script="Hans" typeface="宋体"/></a:minorFont>"#
        let normTheme = PDFImportService.normalizeOoxmlXml(themeXml, ext: "docx", relPath: "word/theme/theme1.xml",
                                                           sansTarget: "冬青黑体简体中文", serifTarget: "宋体-简")
        XCTAssertTrue(normTheme.contains(#"<a:ea typeface="冬青黑体简体中文"/>"#))
        XCTAssertTrue(normTheme.contains(#"script="Hans" typeface="宋体-简""#))

        // 2) XLSX XML 规范化：将含中文工作簿里的 Calibri/Arial 字体替换为安全 CJK 字体，但保留已有中文字体交给替换表
        let xlStyles = #"<fonts><font><name val="Calibri"/></font><font><name val="宋体"/></font></fonts>"#
        let normXl = PDFImportService.normalizeOoxmlXml(xlStyles, ext: "xlsx", relPath: "xl/styles.xml",
                                                        sansTarget: "冬青黑体简体中文", serifTarget: "宋体-简")
        XCTAssertTrue(normXl.contains(#"<name val="冬青黑体简体中文"/>"#))
        XCTAssertTrue(normXl.contains(#"<name val="宋体"/>"#))

        // 3) 真实 zip 归档：纯英文 .xlsx 应原样返回原路径不做修改
        let asciiDir = tmpDir.appendingPathComponent("ascii-xlsx-src")
        try FileManager.default.createDirectory(at: asciiDir.appendingPathComponent("xl"), withIntermediateDirectories: true)
        try #"<styles><font><name val="Calibri"/></font></styles>"#.write(
            to: asciiDir.appendingPathComponent("xl/styles.xml"), atomically: true, encoding: .utf8)
        let asciiXlsx = tmpDir.appendingPathComponent("ascii.xlsx")
        let zip1 = Process()
        zip1.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip1.currentDirectoryURL = asciiDir
        zip1.arguments = ["-qq", "-r", asciiXlsx.path, "."]
        try zip1.run(); zip1.waitUntilExit()
        let outAscii = PDFImportService.prepareOoxmlForLibreOffice(inputURL: asciiXlsx, workDir: tmpDir,
                                                                   sansTarget: "冬青黑体简体中文", serifTarget: "宋体-简")
        XCTAssertEqual(outAscii.path, asciiXlsx.path)

        // 4) 含中文的 .xlsx 应生成规范化副本而不改动原文件
        let zhDir = tmpDir.appendingPathComponent("zh-xlsx-src")
        try FileManager.default.createDirectory(at: zhDir.appendingPathComponent("xl"), withIntermediateDirectories: true)
        try #"<styles><font><name val="Calibri"/></font></styles>"#.write(
            to: zhDir.appendingPathComponent("xl/styles.xml"), atomically: true, encoding: .utf8)
        try #"<worksheet><t>中文课程表</t></worksheet>"#.write(
            to: zhDir.appendingPathComponent("xl/sheet1.xml"), atomically: true, encoding: .utf8)
        let zhXlsx = tmpDir.appendingPathComponent("zh.xlsx")
        let zip2 = Process()
        zip2.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip2.currentDirectoryURL = zhDir
        zip2.arguments = ["-qq", "-r", zhXlsx.path, "."]
        try zip2.run(); zip2.waitUntilExit()
        let originalData = try Data(contentsOf: zhXlsx)
        let outZh = PDFImportService.prepareOoxmlForLibreOffice(inputURL: zhXlsx, workDir: tmpDir,
                                                                sansTarget: "冬青黑体简体中文", serifTarget: "宋体-简")
        XCTAssertNotEqual(outZh.path, zhXlsx.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outZh.path))
        XCTAssertEqual(try Data(contentsOf: zhXlsx), originalData, "原文件不应被修改")
    }
}
