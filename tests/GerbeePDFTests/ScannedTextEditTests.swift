// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import GerbeePDFApp

/// Issue #36：扫描页 OCR 编辑、近原字体/字号/基线匹配、保表格线背景修复、可搜索写回、撤销重做与混合页去重。
final class ScannedTextEditTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-scanedit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let directory = ProcessInfo.processInfo.environment["GERBEE_SCAN_TEST_OUTPUT_DIR"] else { return }
        let selected = [
            ("testKnownCharacterDeletionPersistsAndCanBeDeletedAgainWithoutOldTextResurrection", "known-deletion"),
            ("testScannedOverlaysKeepMediaCoordinatesWithNonzeroCropAndRotation", "rotated-crop"),
            ("testNestedLegacyAndOwnedHiddenFormsAreRemovedWithoutChangingSharedPage", "nested-hidden"),
            ("testRealInvoiceRangeDeletionPreservesOriginalInkAfterSaveReopenAndSecondDeletion", "invoice-range"),
            ("testRealProformaInvoiceEndToEndScannedEditing", "invoice-edit"),
        ]
        guard let subdirectory = selected.first(where: { name.contains($0.0) })?.1 else { return }
        let output = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(subdirectory, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: output.path])
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) where ["pdf", "png"].contains(file.pathExtension) {
            try FileManager.default.copyItem(at: file, to: output.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// 构造无文本层扫描页 PDF：暖灰纸张底色 + 清晰表格框线 + 三行无衬线文字，可选叠加原生页脚文字构造混合页。
    private func makeScannedLikePDF(url: URL, includeNativeTextLayer: Bool = false) throws {
        let size = CGSize(width: 612, height: 792)
        let scale: CGFloat = 3.0
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.965, green: 0.960, blue: 0.945, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // 表格框线：x 60..552，y(左下原点) 420..680；横线 y=650、y=590；竖线 x=380
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.setStrokeColor(CGColor(red: 0.2, green: 0.2, blue: 0.22, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.stroke(CGRect(x: 60, y: 420, width: 492, height: 260))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 60, y: 650)); ctx.addLine(to: CGPoint(x: 552, y: 650))
        ctx.move(to: CGPoint(x: 60, y: 590)); ctx.addLine(to: CGPoint(x: 552, y: 590))
        ctx.move(to: CGPoint(x: 380, y: 420)); ctx.addLine(to: CGPoint(x: 380, y: 590))
        ctx.strokePath()

        drawTextAtPagePt("INVOICE", font: NSFont(name: "Helvetica", size: 28)!, xPt: 255, baselineYPt: 660, scale: scale, ctx: ctx)
        drawTextAtPagePt("AMOUNT DUE", font: NSFont(name: "Helvetica-Bold", size: 18)!, xPt: 80, baselineYPt: 550, scale: scale, ctx: ctx)
        drawTextAtPagePt("USD 1280.50", font: NSFont(name: "HelveticaNeue", size: 18)!, xPt: 405, baselineYPt: 550, scale: scale, ctx: ctx)
        ctx.restoreGState()

        guard let cg = ctx.makeImage() else { throw XCTSkip("位图生成失败") }
        var box = CGRect(origin: .zero, size: size)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw XCTSkip("PDF Context 创建失败")
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.draw(cg, in: box)
        if includeNativeTextLayer {
            let attr = NSAttributedString(string: "NativeFooterNote789", attributes: [.font: NSFont.systemFont(ofSize: 14)])
            pdfCtx.textPosition = CGPoint(x: 60, y: 90)
            CTLineDraw(CTLineCreateWithAttributedString(attr), pdfCtx)
        }
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
    }

    private func drawTextAtPagePt(_ s: String, font: NSFont, xPt: CGFloat, baselineYPt: CGFloat, scale: CGFloat, ctx: CGContext) {
        let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.saveGState()
        ctx.textPosition = CGPoint(x: xPt, y: baselineYPt)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    func testScannedPageOCREditSaveAndReopenSearchableWithoutOldGlyphGhost() throws {
        let src = tmp.appendingPathComponent("scan.pdf")
        try makeScannedLikePDF(url: src)

        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        XCTAssertTrue(info.isScannedPage, "应为扫描页")
        XCTAssertFalse(info.isMixedPage)
        XCTAssertGreaterThanOrEqual(blocks.count, 3, "应识别出扫描行")

        guard let target = blocks.first(where: { $0.originalText.contains("1280") }) else {
            return XCTFail("未识别到 USD 1280.50，实际行：\(blocks.map(\.originalText))")
        }
        XCTAssertTrue(target.isScannedBlock)
        XCTAssertNotNil(target.ocrConfidence)
        XCTAssertTrue(target.fontSize > 10 && target.fontSize < 34, "字号估计应在合理范围，实际 \(target.fontSize)")

        var updatedBlocks = blocks
        let idx = updatedBlocks.firstIndex(where: { $0.id == target.id })!
        updatedBlocks[idx].editedText = "USD 9999.75"

        let out = tmp.appendingPathComponent("scan-edited.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: updatedBlocks], removeUnderlyingText: false, outputURL: out)

        let reopened = try PDFDocumentService.open(url: out)
        XCTAssertEqual(reopened.pageCount, 1)
        let text = reopened.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("USD 9999.75"), "新文字必须可选中、可搜索；实际文本：\(text)")
        XCTAssertFalse(text.contains("1280.50"), "原文字不应再作为旧文本命中；实际文本：\(text)")

        // 表格横线（y=590pt，距顶部 202pt）像素保留校验
        let origDoc = PDFDocument(url: src)!
        let origPage = origDoc.page(at: 0)!
        guard let origImg = Rasterizer.render(page: origPage, dpi: 144),
              let outImg = Rasterizer.render(page: reopened.page(at: 0)!, dpi: 144) else {
            return XCTFail("渲染失败")
        }
        let lineYTopPt: CGFloat = 792 - 590
        let origLineDark = countDarkPixelsInBand(img: origImg, pageH: 792, yCenterPt: lineYTopPt, xStartPt: 62, xEndPt: 365)
        let outLineDark = countDarkPixelsInBand(img: outImg, pageH: 792, yCenterPt: lineYTopPt, xStartPt: 62, xEndPt: 365)
        XCTAssertGreaterThan(origLineDark, 100, "原图横线采样应命中")
        XCTAssertGreaterThan(outLineDark, Int(Double(origLineDark) * 0.7), "修改后表格横线应完整保留")

        // 原 USD 1280.50 墨迹区域上方未被新字覆盖的区域不应有白色矩形补丁（平均色接近纸张色而非纯白）
        let bgSample = averageRGB(img: outImg, xRangePt: 406..<500, yFromTopPt: 240..<244, pageW: 612, pageH: 792)
        XCTAssertLessThan(bgSample.r, 0.99, "纸张底色修复不应出现刺眼纯白块，R=\(bgSample.r)")
    }

    private func countDarkPixelsInBand(img: CGImage, pageH: CGFloat, yCenterPt: CGFloat, xStartPt: CGFloat, xEndPt: CGFloat) -> Int {
        guard let data = img.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
        let sx = CGFloat(img.width) / 612.0, sy = CGFloat(img.height) / pageH
        let yPx = Int(yCenterPt * sy)
        var count = 0
        for dy in -3...3 {
            let y = yPx + dy
            guard y >= 0 && y < img.height else { continue }
            for px in stride(from: Int(xStartPt * sx), to: Int(xEndPt * sx), by: 2) where px >= 0 && px < img.width {
                let o = y * img.bytesPerRow + px * 4
                if Int(ptr[o]) < 160 { count += 1 }
            }
        }
        return count
    }

    private func averageRGB(img: CGImage, xRangePt: Range<CGFloat>, yFromTopPt: Range<CGFloat>, pageW: CGFloat, pageH: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let data = img.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return (1, 1, 1) }
        let sx = CGFloat(img.width) / pageW, sy = CGFloat(img.height) / pageH
        var rs = 0, gs = 0, bs = 0, n = 0
        for y in Int(yFromTopPt.lowerBound * sy)..<min(img.height, Int(yFromTopPt.upperBound * sy)) {
            for x in Int(xRangePt.lowerBound * sx)..<min(img.width, Int(xRangePt.upperBound * sx)) where y >= 0 {
                let o = y * img.bytesPerRow + x * 4
                rs += Int(ptr[o]); gs += Int(ptr[o + 1]); bs += Int(ptr[o + 2]); n += 1
            }
        }
        guard n > 0 else { return (1, 1, 1) }
        return (CGFloat(rs) / CGFloat(n) / 255, CGFloat(gs) / CGFloat(n) / 255, CGFloat(bs) / CGFloat(n) / 255)
    }

    func testMixedPageMergesNativeAndOCRWithoutDuplicatingExistingText() throws {
        let src = tmp.appendingPathComponent("mixed.pdf")
        try makeScannedLikePDF(url: src, includeNativeTextLayer: true)

        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        XCTAssertFalse(info.isScannedPage, "有原生文本层时不应标记为纯扫描页")
        XCTAssertTrue(info.isMixedPage, "大面积图像+部分文本层应识别为混合页")
        let nativeBlocks = blocks.filter { !$0.isScannedBlock }
        let scannedBlocks = blocks.filter { $0.isScannedBlock }
        XCTAssertTrue(nativeBlocks.contains(where: { $0.originalText.contains("NativeFooterNote789") }))
        XCTAssertFalse(scannedBlocks.isEmpty)
        XCTAssertFalse(scannedBlocks.contains(where: { $0.originalText.contains("NativeFooterNote789") }))
    }

    func testNativeTextPDFDoesNotTriggerOCR() throws {
        let src = tmp.appendingPathComponent("native.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(box)
        for i in 0..<5 {
            let attr = NSAttributedString(string: "Native line \(i + 1) invoice total payment statement",
                                          attributes: [.font: NSFont.systemFont(ofSize: 14)])
            ctx.textPosition = CGPoint(x: 50, y: 700 - CGFloat(i) * 30)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()

        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        XCTAssertFalse(info.isScannedPage)
        XCTAssertFalse(info.isMixedPage)
        XCTAssertTrue(blocks.allSatisfy { !$0.isScannedBlock })
        XCTAssertFalse(blocks.isEmpty)
    }

    @MainActor
    func testTextEditDraftUndoRedoAndCancelWorkflow() throws {
        let src = tmp.appendingPathComponent("undo-src.pdf")
        try makeScannedLikePDF(url: src)

        let state = AppState()
        state.open(url: src)
        state.isTextEditMode = true
        let blocks = try PDFTextEditService.extractEditableBlocks(url: src, pageIndex: 0)
        state.textEditBlocksByPage = [0: blocks]
        XCTAssertFalse(state.canUndo)

        state.recordTextEditDraftSnapshot()
        var edited = blocks
        edited[0].editedText = edited[0].originalText + " MODIFIED"
        edited[0].editedBoundsDisplay.origin.x += 25
        state.textEditBlocksByPage = [0: edited]
        XCTAssertTrue(state.textEditCanUndoDraft)
        XCTAssertTrue(state.canUndo)
        XCTAssertTrue(state.textEditBlocksByPage[0]!.contains(where: { $0.isModified }))

        XCTAssertTrue(state.undoTextEditDraft())
        XCTAssertFalse(state.textEditBlocksByPage[0]!.contains(where: { $0.isModified }))
        XCTAssertTrue(state.isTextEditMode)
        XCTAssertTrue(state.textEditCanRedoDraft)

        XCTAssertTrue(state.redoTextEditDraft())
        XCTAssertTrue(state.textEditBlocksByPage[0]!.contains(where: { $0.isModified }))

        let out = state.makeWorkingSnapshotURL(prefix: "test-scan-edit")
        try PDFTextEditService.applyEdits(url: src, editsByPage: state.textEditBlocksByPage, removeUnderlyingText: false, outputURL: out)
        state.openEditedResult(url: out, password: nil, actionName: "扫描文字修改测试", keepingPage: 0,
                               selectedPages: [], keepSaveTarget: true, markUnsaved: true)
        state.isTextEditMode = false
        XCTAssertTrue(state.canUndo)
        XCTAssertTrue(state.hasUnsavedChanges)
        XCTAssertTrue((state.document?.string ?? "").contains("MODIFIED"))

        state.undo()
        XCTAssertFalse((state.document?.string ?? "").contains("MODIFIED"), "文档撤销后恢复原文档快照")

        state.isTextEditMode = true
        state.textEditBlocksByPage = [0: edited]
        XCTAssertTrue(state.hasUnappliedTextEdits)
        state.textEditBlocksByPage.removeAll()
        state.clearTextEditDraftHistory()
        state.isTextEditMode = false
        XCTAssertFalse(state.hasUnappliedTextEdits)
        state.dispose()
    }

    /// 使用用户提供的真实扫描形式发票验证端到端：OCR 识别 -> 改标题与金额 -> 保存重开可搜索、旧字不可命中、印章区域像素零改动。
    func testRealProformaInvoiceEndToEndScannedEditing() throws {
        let url = URL(fileURLWithPath: "/Users/gerbee/Desktop/PROFORMA INVOICE -Shanghai Texfuture Exhibition Co.,Ltd.( 2026 October) .pdf")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("本机未提供该桌面测试发票，跳过实样用例")
        }
        let sourceBytes = try Data(contentsOf: url)
        defer { XCTAssertEqual(try? Data(contentsOf: url), sourceBytes, "用户发票原件必须保持只读、不入库、不上传") }
        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: url, pageIndex: 0)
        XCTAssertTrue(info.isScannedPage)
        XCTAssertGreaterThanOrEqual(blocks.count, 20, "真实发票应识别出至少 20 行文字，实际 \(blocks.count)")

        XCTAssertNotNil(blocks.first { $0.originalText == "INVOICE" })
        XCTAssertNotNil(blocks.first { $0.originalText.contains("USD838") })
        if let fare = blocks.first(where: { $0.originalText.contains("USD838") }) {
            XCTAssertTrue(fare.fontSize > 10 && fare.fontSize < 40)
        }

        var edited = blocks
        var editedTopCompany = false
        for i in edited.indices {
            if edited[i].originalText == "INVOICE" {
                edited[i].editedText = "PROFORMA INVOICE"
            } else if edited[i].originalText.contains("TOP AND BEST") && edited[i].originalBoundsDisplay.minY > 1200 {
                edited[i].editedText = "TOP AND BEST TRAVEL SERVICE CO.,LT"
            } else if edited[i].originalText.contains("SONG JIANG") && edited[i].originalBoundsDisplay.minY > 1200 {
                edited[i].editedText = "5F-1,NO.158,SONG JIANG ROAD,TAIPEI,TAIWAN R.O"
            } else if edited[i].originalText.contains("25626300") && edited[i].originalBoundsDisplay.minY > 1200 {
                edited[i].editedText = "TEL : 886 2 25626300 FAX : 886 2 25626335"
            } else if !editedTopCompany && edited[i].originalText.contains("Shanghai Texfuture") && edited[i].originalBoundsDisplay.minY > 1200 {
                edited[i].editedText = "Shanghai Texfuture Exhibition Co.,Ltd"
                editedTopCompany = true
            } else if edited[i].originalText.contains("USD838") {
                edited[i].editedText = edited[i].originalText.replacingOccurrences(of: "USD838", with: "USD950")
            } else if edited[i].originalText == "USD 838.-" {
                edited[i].editedText = "USD 950.-"
            }
        }

        // 断言用户图 1 中的全部 4 行长文本字号估算均合理（绝不因行长×倾斜角塌缩为 6pt 蚂蚁字）
        for keyword in ["TOP AND BEST", "SONG JIANG", "25626300", "Shanghai Texfuture"] {
            if let b = blocks.first(where: { $0.originalText.contains(keyword) }) {
                print("[SCAN_DIAG] \(keyword) => font=\(b.selectedFontName) size=\(String(format: "%.2f", b.fontSize)) kern=\(String(format: "%.2f", b.characterSpacing)) skewDeg=\(String(format: "%.2f", b.skewAngleRadians * 180 / .pi)) rectH=\(String(format: "%.1f", b.originalBoundsDisplay.height))")
                XCTAssertGreaterThanOrEqual(b.fontSize, 18.0, "长行「\(keyword)」字号不得塌缩，实际 \(b.fontSize)")
                XCTAssertLessThanOrEqual(b.fontSize, 40.0, "长行「\(keyword)」字号异常偏大，实际 \(b.fontSize)")
            }
        }

        let out = tmp.appendingPathComponent("proforma-edited.pdf")
        try PDFTextEditService.applyEdits(url: url, editsByPage: [0: edited], removeUnderlyingText: false, outputURL: out)

        let reopened = try PDFDocumentService.open(url: out)
        let text = reopened.string ?? ""
        XCTAssertTrue(text.contains("PROFORMA INVOICE"))
        XCTAssertTrue(text.contains("USD950") || text.contains("USD 950.-"))
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertFalse(lines.contains("INVOICE"), "不应残留独立的旧标题行")

        let origDoc = PDFDocument(url: url)!
        guard let origImg = Rasterizer.render(page: origDoc.page(at: 0)!, dpi: 144),
              let outImg = Rasterizer.render(page: reopened.page(at: 0)!, dpi: 144) else { return XCTFail("渲染失败") }
        XCTAssertEqual(origImg.width, outImg.width)
        XCTAssertEqual(origImg.height, outImg.height)
        let stampDiff = diffRatio(imgA: origImg, imgB: outImg, xRangePt: 800..<1100, yFromTopPt: 1470..<1690, pageW: 1234.45, pageH: 1778.55)
        XCTAssertLessThan(stampDiff, 0.01, "未编辑印章区域应保持原样，差异率 \(stampDiff)")
        let neighbor = try XCTUnwrap(blocks.first { $0.originalText.contains("Room 1902") })
        let neighborGlyphs = zip(neighbor.originalText, neighbor.currentCharacterBoundsDisplay)
            .filter { !$0.0.isWhitespace }.map { $0.1 }
        try assertKeptGlyphPixels(before: origImg, after: outImg, bounds: neighborGlyphs,
                                 pageSize: try XCTUnwrap(origDoc.page(at: 0)).gerbeeDisplaySize)

        // 只在显式选择导出时保留私有实样的目检副本，默认随本测试临时目录清理。
        if ProcessInfo.processInfo.environment["GERBEE_SCAN_TEST_OUTPUT_DIR"] != nil,
           let crop = outImg.cropping(to: CGRect(x: 0, y: 0, width: outImg.width, height: min(outImg.height, 920))),
           let png = Rasterizer.encode(crop, format: .png) {
            try png.write(to: tmp.appendingPathComponent("real-invoice-top-check.png"))
        }
    }

    private func diffRatio(imgA: CGImage, imgB: CGImage, xRangePt: Range<CGFloat>, yFromTopPt: Range<CGFloat>, pageW: CGFloat, pageH: CGFloat) -> Double {
        guard let dA = imgA.dataProvider?.data, let pA = CFDataGetBytePtr(dA),
              let dB = imgB.dataProvider?.data, let pB = CFDataGetBytePtr(dB) else { return 1 }
        let sx = CGFloat(imgA.width) / pageW, sy = CGFloat(imgA.height) / pageH
        var diff = 0, total = 0
        for y in stride(from: Int(yFromTopPt.lowerBound * sy), to: Int(yFromTopPt.upperBound * sy), by: 2) where y >= 0 && y < imgA.height {
            for x in stride(from: Int(xRangePt.lowerBound * sx), to: Int(xRangePt.upperBound * sx), by: 2) where x >= 0 && x < imgA.width {
                let o = y * imgA.bytesPerRow + x * 4
                if abs(Int(pA[o]) - Int(pB[o])) > 20 { diff += 1 }
                total += 1
            }
        }
        return total > 0 ? Double(diff) / Double(total) : 0
    }

    func testEncryptedScannedPDFCanExtractOCRBlocksWithPassword() throws {
        let plainScan = tmp.appendingPathComponent("scan.pdf")
        try makeScannedLikePDF(url: plainScan)
        let encURL = tmp.appendingPathComponent("scan-encrypted.pdf")
        guard let doc = PDFDocument(url: plainScan),
              doc.write(to: encURL, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "secret"]) else {
            return XCTFail("加密扫描测试 PDF 写出失败")
        }

        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: encURL, pageIndex: 0, password: "secret")
        XCTAssertTrue(info.isScannedPage, "加密扫描页解锁后应识别为扫描页")
        XCTAssertFalse(blocks.isEmpty, "加密扫描页解锁后应成功提取 OCR 文本块")
    }

    /// 不运行 OCR，以彼此不重叠的已知原字框验证实际 UTF-16 编辑范围的身份映射。
    private func makeMappedScannedBlock(_ text: String) -> EditableTextBlock {
        let boxes = text.enumerated().map { index, _ in
            CGRect(x: 60 + CGFloat(index) * 18, y: 400, width: 12, height: 20)
        }
        let bounds = boxes.reduce(CGRect.null) { $0.union($1) }
        let match = PDFFontMatcher.match(pdfFontName: "Helvetica", sampleText: text, size: 20)
        return EditableTextBlock(
            pageIndex: 0, originalText: text, editedText: text,
            originalBoundsDisplay: bounds, editedBoundsDisplay: bounds,
            originalPDFFontName: "Helvetica", fontMatch: match, selectedFontName: "Helvetica",
            originalFontSize: 20, fontSize: 20, originalColorRGBA: [0, 0, 0, 1], colorRGBA: [0, 0, 0, 1],
            backgroundColorRGBA: [0.965, 0.960, 0.945, 1], isNewBlock: false,
            isScannedBlock: true, ocrConfidence: 1, originalBaselineDisplayY: 400,
            originalInkLeftDisplayX: bounds.minX, ocrCharBoundsDisplay: boxes
        )
    }

    func testActualUTF16DeletionDistinguishesFirstMiddleAndLastRepeatedGlyph() throws {
        let original = makeMappedScannedBlock("AAA")
        for deletedIndex in 0..<3 {
            var block = original
            XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: deletedIndex, length: 1), with: ""))
            XCTAssertEqual(block.editedText, "AA")
            XCTAssertTrue(block.preservesScannedPixels)
            XCTAssertTrue(block.isPureDeletionEdit)
            let kept = original.ocrCharBoundsDisplay.enumerated().compactMap { index, rect in
                index == deletedIndex ? nil : rect
            }
            XCTAssertEqual(block.currentCharacterBoundsDisplay, kept, "AAA 删不同位置必须保留不同的原字身份")
            let patches = try block.validatedDeletionPatchRects(pageSize: CGSize(width: 612, height: 792))
            XCTAssertEqual(patches.count, 1)
            let patch = try XCTUnwrap(patches.first, "必须生成对应实际删除字符的补丁")
            XCTAssertTrue(patch.intersects(original.ocrCharBoundsDisplay[deletedIndex]))
            XCTAssertTrue(kept.allSatisfy { !$0.intersects(patch) }, "擦除补丁不能覆盖任一存活原字")
        }
        XCTAssertEqual(original.editedText, "AAA", "编辑副本不得改动值语义原稿")
        XCTAssertFalse(original.isModified)
    }

    func testSuccessiveNonContiguousDeletionsKeepOriginalCoordinatesAndUndoValues() throws {
        let original = makeMappedScannedBlock("ABACADA")
        var block = original
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 0, length: 1), with: ""))
        let firstSnapshot = block
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 2, length: 2), with: ""))
        let secondSnapshot = block
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 3, length: 1), with: ""))
        XCTAssertEqual(block.editedText, "BAD")
        XCTAssertEqual(block.currentCharacterBoundsDisplay, [1, 2, 5].map { original.ocrCharBoundsDisplay[$0] })
        XCTAssertTrue(block.preservesScannedPixels)
        XCTAssertEqual(try block.validatedDeletionPatchRects(pageSize: CGSize(width: 612, height: 792)).count, 4)

        block = firstSnapshot
        XCTAssertEqual(block.editedText, "BACADA")
        XCTAssertEqual(block.currentCharacterBoundsDisplay, Array(original.ocrCharBoundsDisplay.dropFirst()))
        block = secondSnapshot
        XCTAssertEqual(block.editedText, "BADA")
        XCTAssertEqual(block.currentCharacterBoundsDisplay, [1, 2, 5, 6].map { original.ocrCharBoundsDisplay[$0] })
        XCTAssertEqual(original.currentCharacterBoundsDisplay, original.ocrCharBoundsDisplay)
        XCTAssertFalse(original.isModified)
    }

    func testUTF16DeletionRejectsSplitEmojiAndCombiningGraphemesWithoutMutation() throws {
        let original = makeMappedScannedBlock("A 👩‍💻e\u{301} B")
        XCTAssertEqual(original.currentCharacterUTF16Ranges, [
            NSRange(location: 0, length: 1), NSRange(location: 1, length: 1),
            NSRange(location: 2, length: 5), NSRange(location: 7, length: 2),
            NSRange(location: 9, length: 1), NSRange(location: 10, length: 1),
        ])
        for range in [NSRange(location: 2, length: 1), NSRange(location: 3, length: 1),
                      NSRange(location: 4, length: 3), NSRange(location: 7, length: 1),
                      NSRange(location: 8, length: 1), NSRange(location: NSNotFound, length: 0),
                      NSRange(location: 12, length: 0), NSRange(location: 0, length: 12)] {
            var invalid = original
            XCTAssertFalse(invalid.replaceText(inUTF16Range: range, with: ""), "不得拆开扩展字素或接受越界范围：\(range)")
            XCTAssertEqual(invalid, original, "拒绝非法范围时不得改动任何草稿状态")
        }
        var block = original
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 2, length: 7), with: ""))
        XCTAssertEqual(block.editedText, "A  B")
        XCTAssertEqual(block.currentCharacterBoundsDisplay, [0, 1, 4, 5].map { original.ocrCharBoundsDisplay[$0] })
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: ""))
        XCTAssertEqual(block.editedText, "A B")
        XCTAssertEqual(block.currentCharacterBoundsDisplay, [0, 4, 5].map { original.ocrCharBoundsDisplay[$0] })
        XCTAssertTrue(block.preservesScannedPixels)
    }

    func testUnchangedAndSameTextReplacementPreserveOriginalGlyphIdentity() {
        var block = makeMappedScannedBlock("AAA")
        let original = block
        XCTAssertTrue(block.preservesScannedPixels)
        XCTAssertFalse(block.isPureDeletionEdit)
        XCTAssertFalse(block.isModified)
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: "A"))
        XCTAssertEqual(block, original, "同文替换是 no-op，不得把原字标为新增字")
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 0), with: ""))
        XCTAssertEqual(block, original)
    }

    func testDeletingThenReinsertingSameTextDoesNotPretendToBeClean() throws {
        var block = makeMappedScannedBlock("AAA")
        let original = block
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: ""))
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 0), with: "A"))
        XCTAssertEqual(block.editedText, original.originalText)
        XCTAssertTrue(block.isModified, "文字相同但原字身份已换成新增字，必须写回而不是误判 clean")
        XCTAssertFalse(block.preservesScannedPixels)
        XCTAssertFalse(block.isPureDeletionEdit)
        let currentBounds = block.currentCharacterBoundsDisplay
        XCTAssertEqual(currentBounds.count, 3)
        guard currentBounds.count == 3 else { return }
        XCTAssertEqual(currentBounds[0], original.ocrCharBoundsDisplay[0])
        XCTAssertTrue(currentBounds[1].isNull)
        XCTAssertEqual(currentBounds[2], original.ocrCharBoundsDisplay[2])
    }

    func testClearingWholeScannedLineRemainsLocalizedDeletion() throws {
        var block = makeMappedScannedBlock("A A")
        let original = block
        XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 0, length: block.editedText.utf16.count), with: ""))
        XCTAssertTrue(block.preservesScannedPixels)
        XCTAssertTrue(block.isPureDeletionEdit)
        XCTAssertTrue(block.isModified)
        XCTAssertTrue(block.currentCharacterBoundsDisplay.isEmpty)
        XCTAssertTrue(block.currentCharacterUTF16Ranges.isEmpty)
        XCTAssertEqual(try block.validatedDeletionPatchRects(pageSize: CGSize(width: 612, height: 792)).count, 2,
                       "空格没有墨迹，不应生成扩大到整行的擦除块")
        var deleted = original
        deleted.isDeleted = true
        XCTAssertTrue(deleted.preservesScannedPixels)
        XCTAssertTrue(deleted.isPureDeletionEdit)
        XCTAssertTrue(deleted.currentCharacterBoundsDisplay.isEmpty)
    }

    func testEveryScannedGeometryAndStyleChangeExitsPixelPreservation() {
        let original = makeMappedScannedBlock("AAA")
        let changes: [(String, (inout EditableTextBlock) -> Void)] = [
            ("x", { $0.editedBoundsDisplay.origin.x += 0.01 }),
            ("y", { $0.editedBoundsDisplay.origin.y += 0.01 }),
            ("width", { $0.editedBoundsDisplay.size.width += 0.01 }),
            ("height", { $0.editedBoundsDisplay.size.height += 0.01 }),
            ("font", { $0.selectedFontName = "Courier" }),
            ("fontSize", { $0.fontSize += 0.01 }),
            ("spacing", { $0.characterSpacing += 0.01 }),
            ("color", { $0.colorRGBA = [0.1, 0, 0, 1] }),
            ("background", { $0.backgroundColorRGBA = [1, 1, 1, 1] }),
            ("skew", { $0.skewAngleRadians += 0.001 }),
            ("baseline", { $0.originalBaselineDisplayY += 0.01 }),
            ("inkLeft", { $0.originalInkLeftDisplayX = 61 }),
        ]
        for (name, change) in changes {
            var block = original
            XCTAssertTrue(block.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: ""))
            change(&block)
            XCTAssertFalse(block.preservesScannedPixels, "\(name) 变更后不能继续假装保留原字")
            XCTAssertFalse(block.isPureDeletionEdit, "\(name) 变更后必须退出纯删除")
            XCTAssertTrue(block.isModified)
        }
    }

    /// 已知真实 glyph 框的扫描底图：不依赖 Vision 的识别结果/框抖动来验证持久化。
    private func makeKnownCharacterScannedPDF(url: URL, text: String = "ABCD",
                                              includeNativeTextLayer: Bool = false,
                                              includeLegacyHiddenText: Bool = false) throws -> EditableTextBlock {
        let size = CGSize(width: 320, height: 240)
        let scale: CGFloat = 3
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let canvas = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(CGColor(red: 0.965, green: 0.960, blue: 0.945, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.scaleBy(x: scale, y: scale)
        canvas.setStrokeColor(CGColor(gray: 0.25, alpha: 1))
        canvas.setLineWidth(1)
        canvas.stroke(CGRect(x: 24, y: 126, width: 270, height: 70))
        let font = try XCTUnwrap(NSFont(name: "Helvetica", size: 22))
        var boxes: [CGRect] = []
        var nextX: CGFloat = 48
        for character in text {
            let origin = CGPoint(x: nextX, y: 150)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [
                .font: font, .foregroundColor: NSColor.black,
            ]))
            canvas.textPosition = origin
            CTLineDraw(line, canvas)
            nextX += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            boxes.append(glyphBounds.isEmpty
                         ? CGRect(x: origin.x, y: origin.y, width: 10, height: 22)
                         : glyphBounds.offsetBy(dx: origin.x, dy: origin.y))
        }
        let image = try XCTUnwrap(canvas.makeImage())
        var mediaBox = CGRect(origin: .zero, size: size)
        let pdf = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: mediaBox)
        if includeNativeTextLayer {
            let footer = NSAttributedString(string: "NativeFooterNote789", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
            ])
            pdf.textPosition = CGPoint(x: 35, y: 40)
            CTLineDraw(CTLineCreateWithAttributedString(footer), pdf)
        }
        if includeLegacyHiddenText {
            pdf.saveGState()
            pdf.setTextDrawingMode(.invisible)
            pdf.textPosition = CGPoint(x: 48, y: 150)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), pdf)
            pdf.restoreGState()
        }
        pdf.endPDFPage()
        pdf.closePDF()
        let bounds = boxes.reduce(CGRect.null) { $0.union($1) }
        let match = PDFFontMatcher.match(pdfFontName: font.fontName, sampleText: text, size: 22)
        return EditableTextBlock(
            pageIndex: 0, originalText: text, editedText: text,
            originalBoundsDisplay: bounds, editedBoundsDisplay: bounds,
            originalPDFFontName: font.fontName, fontMatch: match, selectedFontName: font.fontName,
            originalFontSize: 22, fontSize: 22, originalColorRGBA: [0, 0, 0, 1], colorRGBA: [0, 0, 0, 1],
            backgroundColorRGBA: [0.965, 0.960, 0.945, 1], isNewBlock: false,
            isScannedBlock: true, ocrConfidence: 1, originalBaselineDisplayY: 150,
            originalInkLeftDisplayX: bounds.minX, ocrCharBoundsDisplay: boxes
        )
    }

    private func assertCharacterBounds(_ actual: [CGRect], equal expected: [CGRect],
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (got, wanted) in zip(actual, expected) {
            XCTAssertEqual(got.minX, wanted.minX, accuracy: 0.0000001, file: file, line: line)
            XCTAssertEqual(got.minY, wanted.minY, accuracy: 0.0000001, file: file, line: line)
            XCTAssertEqual(got.width, wanted.width, accuracy: 0.0000001, file: file, line: line)
            XCTAssertEqual(got.height, wanted.height, accuracy: 0.0000001, file: file, line: line)
        }
    }

    /// 逐像素比较完整 glyph（含抗锯齿边缘）；要求命中真实墨迹，不能采到空白后假通过。
    private func pixelCounts(before: CGImage, after: CGImage, rectDisplay: CGRect, pageSize: CGSize) throws
        -> (changed: Int, beforeDark: Int, afterDark: Int) {
        XCTAssertEqual(before.width, after.width)
        XCTAssertEqual(before.height, after.height)
        XCTAssertEqual(before.bitsPerPixel, 32)
        XCTAssertEqual(after.bitsPerPixel, 32)
        let beforeData = try XCTUnwrap(before.dataProvider?.data)
        let afterData = try XCTUnwrap(after.dataProvider?.data)
        let a = try XCTUnwrap(CFDataGetBytePtr(beforeData))
        let b = try XCTUnwrap(CFDataGetBytePtr(afterData))
        let sx = CGFloat(before.width) / pageSize.width, sy = CGFloat(before.height) / pageSize.height
        let x0 = max(0, Int(floor(rectDisplay.minX * sx)))
        let x1 = min(before.width, Int(ceil(rectDisplay.maxX * sx)))
        let y0 = max(0, Int(floor((pageSize.height - rectDisplay.maxY) * sy)))
        let y1 = min(before.height, Int(ceil((pageSize.height - rectDisplay.minY) * sy)))
        guard x1 > x0, y1 > y0 else { throw NSError(domain: "ScannedTextEditTests.EmptyPixelSample", code: 1) }
        var changed = 0, beforeDark = 0, afterDark = 0
        let diagnostics = ProcessInfo.processInfo.environment["GERBEE_SCAN_TEST_DIAGNOSTICS"] == "1"
        var changes: [String] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                let ao = y * before.bytesPerRow + x * 4
                let bo = y * after.bytesPerRow + x * 4
                if a[ao] != b[bo] || a[ao + 1] != b[bo + 1] || a[ao + 2] != b[bo + 2] {
                    changed += 1
                    if diagnostics && changes.count < 20 {
                        changes.append("(\(x),\(y)) \(a[ao]),\(a[ao + 1]),\(a[ao + 2]) -> \(b[bo]),\(b[bo + 1]),\(b[bo + 2])")
                    }
                }
                if min(a[ao], a[ao + 1], a[ao + 2]) < 160 { beforeDark += 1 }
                if min(b[bo], b[bo + 1], b[bo + 2]) < 160 { afterDark += 1 }
            }
        }
        if diagnostics && changed > 0 { print("[SCAN_PIXEL] rect=\(rectDisplay) changes=\(changed) samples=\(changes)") }
        return (changed, beforeDark, afterDark)
    }

    private func assertKeptGlyphPixels(before: CGImage, after: CGImage, bounds: [CGRect], pageSize: CGSize,
                                       file: StaticString = #filePath, line: UInt = #line) throws {
        for rect in bounds {
            let pixels = try pixelCounts(before: before, after: after, rectDisplay: rect, pageSize: pageSize)
            XCTAssertGreaterThan(pixels.beforeDark, 2, "存活字采样必须覆盖实际墨迹，而不是空白区域", file: file, line: line)
            XCTAssertEqual(pixels.changed, 0, "未删原字必须逐像素相同，不能靠整行容差掩盖重绘", file: file, line: line)
        }
    }

    private func scanState(page: PDFPage) throws -> [String: Any] {
        let dictionary = try XCTUnwrap(page.pageRef?.dictionary)
        var string: CGPDFStringRef?
        XCTAssertTrue(CGPDFDictionaryGetString(dictionary, "GerbeeScanEditsV1", &string), "保存后必须有可恢复的扫描状态")
        let value = try XCTUnwrap(string)
        let bytes = try XCTUnwrap(CGPDFStringGetBytePtr(value))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(bytes: bytes, count: CGPDFStringGetLength(value))) as? [String: Any])
    }

    func testKnownCharacterDeletionPersistsAndCanBeDeletedAgainWithoutOldTextResurrection() throws {
        let src = tmp.appendingPathComponent("known-scan.pdf")
        let original = try makeKnownCharacterScannedPDF(url: src)
        let sourceBytes = try Data(contentsOf: src)
        let originalDocument = try PDFDocumentService.open(url: src)
        let originalPage = try XCTUnwrap(originalDocument.page(at: 0))
        let pageSize = originalPage.gerbeeDisplaySize
        let originalImage = try XCTUnwrap(Rasterizer.render(page: originalPage, dpi: 144))

        var first = original
        XCTAssertTrue(first.replaceText(inUTF16Range: NSRange(location: 3, length: 1), with: ""))
        let firstURL = tmp.appendingPathComponent("known-first.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [first]], outputURL: firstURL)
        let firstDocument = try PDFDocumentService.open(url: firstURL)
        let firstPage = try XCTUnwrap(firstDocument.page(at: 0))
        XCTAssertTrue((firstPage.string ?? "").contains("ABC"))
        XCTAssertTrue(firstDocument.findString("ABCD", withOptions: []).isEmpty)
        XCTAssertFalse(firstDocument.findString("ABC", withOptions: []).isEmpty)
        let (restored, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: firstURL, pageIndex: 0)
        XCTAssertTrue(info.isScannedPage)
        XCTAssertFalse(info.isMixedPage)
        XCTAssertEqual(restored.count, 1, "隐藏文字层不得变成第二份原生文字块")
        var second = try XCTUnwrap(restored.first)
        XCTAssertTrue(second.isScannedBlock)
        XCTAssertEqual(second.id, original.id)
        XCTAssertEqual(second.originalText, "ABC")
        XCTAssertEqual(second.editedText, "ABC")
        XCTAssertFalse(second.isModified)
        XCTAssertTrue(second.preservesScannedPixels)
        assertCharacterBounds(second.currentCharacterBoundsDisplay, equal: Array(original.ocrCharBoundsDisplay.prefix(3)))
        XCTAssertEqual(second.originalBaselineDisplayY, original.originalBaselineDisplayY, accuracy: 0.0000001)
        let state = try scanState(page: firstPage)
        XCTAssertEqual(state["version"] as? Int, 1)
        XCTAssertEqual(state["coordinateSpace"] as? String, "display-top-left-points")
        XCTAssertEqual(state["pageWidth"] as? Double, Double(pageSize.width))
        XCTAssertEqual(state["pageHeight"] as? Double, Double(pageSize.height))
        let records = try XCTUnwrap(state["blocks"] as? [[String: Any]])
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?["text"] as? String, "ABC")
        XCTAssertEqual((records.first?["charBounds"] as? [[Double]])?.count, 3)
        XCTAssertNil(records.first?["originalText"], "状态只能记录当前文字，不能携带删前原文")
        let firstImage = try XCTUnwrap(Rasterizer.render(page: firstPage, dpi: 144))
        try assertKeptGlyphPixels(before: originalImage, after: firstImage,
                                 bounds: Array(original.ocrCharBoundsDisplay.prefix(3)), pageSize: pageSize)
        let firstErased = try pixelCounts(before: originalImage, after: firstImage,
                                         rectDisplay: original.ocrCharBoundsDisplay[3], pageSize: pageSize)
        XCTAssertGreaterThan(firstErased.beforeDark, 20)
        XCTAssertLessThanOrEqual(firstErased.afterDark, 2, "第一次删除的 D 墨迹必须实际消失")

        XCTAssertTrue(second.replaceText(inUTF16Range: NSRange(location: 2, length: 1), with: ""))
        XCTAssertTrue(second.isPureDeletionEdit)
        let secondURL = tmp.appendingPathComponent("known-second.pdf")
        try PDFTextEditService.applyEdits(url: firstURL, editsByPage: [0: [second]], outputURL: secondURL)
        let secondDocument = try PDFDocumentService.open(url: secondURL)
        let secondPage = try XCTUnwrap(secondDocument.page(at: 0))
        XCTAssertFalse(secondDocument.findString("AB", withOptions: []).isEmpty)
        for old in ["ABC", "ABCD", "C", "D"] {
            XCTAssertTrue(secondDocument.findString(old, withOptions: []).isEmpty, "旧隐藏层文字不能复活：\(old)")
        }
        XCTAssertEqual((secondPage.string ?? "").filter { !$0.isWhitespace }, "AB", "当前搜索层只能出现一次存活文字")
        let (again, againInfo) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: secondURL, pageIndex: 0)
        XCTAssertTrue(againInfo.isScannedPage)
        XCTAssertEqual(again.count, 1)
        let final = try XCTUnwrap(again.first)
        XCTAssertTrue(final.isScannedBlock)
        XCTAssertEqual(final.originalText, "AB")
        assertCharacterBounds(final.currentCharacterBoundsDisplay, equal: Array(original.ocrCharBoundsDisplay.prefix(2)))
        let secondImage = try XCTUnwrap(Rasterizer.render(page: secondPage, dpi: 144))
        try assertKeptGlyphPixels(before: originalImage, after: secondImage,
                                 bounds: Array(original.ocrCharBoundsDisplay.prefix(2)), pageSize: pageSize)
        for deleted in original.ocrCharBoundsDisplay.suffix(2) {
            let pixels = try pixelCounts(before: originalImage, after: secondImage, rectDisplay: deleted, pageSize: pageSize)
            XCTAssertGreaterThan(pixels.beforeDark, 20)
            XCTAssertLessThanOrEqual(pixels.afterDark, 2, "两轮删除后的 C/D 均不得留下原墨迹")
        }
        var third = final
        XCTAssertTrue(third.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: ""))
        XCTAssertTrue(third.isPureDeletionEdit)
        let thirdURL = tmp.appendingPathComponent("known-third.pdf")
        try PDFTextEditService.applyEdits(url: secondURL, editsByPage: [0: [third]], outputURL: thirdURL)
        let thirdDocument = try PDFDocumentService.open(url: thirdURL)
        let thirdPage = try XCTUnwrap(thirdDocument.page(at: 0))
        XCTAssertEqual((thirdPage.string ?? "").filter { !$0.isWhitespace }, "A")
        XCTAssertFalse(thirdDocument.findString("A", withOptions: []).isEmpty)
        for old in ["ABCD", "ABC", "AB", "B", "C", "D"] {
            XCTAssertTrue(thirdDocument.findString(old, withOptions: []).isEmpty, "第三轮旧搜索文字不能复活：\(old)")
        }
        let (thirdBlocks, thirdInfo) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: thirdURL, pageIndex: 0)
        XCTAssertTrue(thirdInfo.isScannedPage)
        XCTAssertEqual(thirdBlocks.count, 1)
        let thirdBlock = try XCTUnwrap(thirdBlocks.first)
        XCTAssertEqual(thirdBlock.id, original.id)
        XCTAssertEqual(thirdBlock.originalText, "A")
        assertCharacterBounds(thirdBlock.currentCharacterBoundsDisplay, equal: Array(original.ocrCharBoundsDisplay.prefix(1)))
        for dpi: CGFloat in [144, 300] {
            let before = try XCTUnwrap(Rasterizer.render(page: originalPage, dpi: dpi))
            let after = try XCTUnwrap(Rasterizer.render(page: thirdPage, dpi: dpi))
            try assertKeptGlyphPixels(before: before, after: after,
                                     bounds: Array(original.ocrCharBoundsDisplay.prefix(1)), pageSize: pageSize)
            for deleted in original.ocrCharBoundsDisplay.suffix(3) {
                let pixels = try pixelCounts(before: before, after: after, rectDisplay: deleted, pageSize: pageSize)
                XCTAssertGreaterThan(pixels.beforeDark, 20)
                XCTAssertLessThanOrEqual(pixels.afterDark, 2, "第三轮删除的 B/C/D 在 \(dpi) DPI 均不得残留")
            }
        }
        XCTAssertEqual(try Data(contentsOf: src), sourceBytes, "写回必须生成新文件而非改动原稿")
    }

    func testMixedVisibleNativeTextSurvivesReplacingLegacyAndCurrentHiddenLayers() throws {
        let src = tmp.appendingPathComponent("known-mixed-legacy.pdf")
        var edited = try makeKnownCharacterScannedPDF(url: src, includeNativeTextLayer: true, includeLegacyHiddenText: true)
        let originalDocument = try PDFDocumentService.open(url: src)
        let originalPage = try XCTUnwrap(originalDocument.page(at: 0))
        let originalImage = try XCTUnwrap(Rasterizer.render(page: originalPage, dpi: 144))
        var currentURL = src
        var pageBlocks = [edited]
        for round in 0..<2 {
            XCTAssertTrue(edited.replaceText(inUTF16Range: NSRange(location: edited.editedText.utf16.count - 1, length: 1), with: ""))
            if let index = pageBlocks.firstIndex(where: { $0.id == edited.id }) { pageBlocks[index] = edited }
            let out = tmp.appendingPathComponent("known-mixed-round-\(round).pdf")
            try PDFTextEditService.applyEdits(url: currentURL, editsByPage: [0: pageBlocks], outputURL: out)
            let document = try PDFDocumentService.open(url: out)
            let page = try XCTUnwrap(document.page(at: 0))
            let searchable = page.string ?? ""
            XCTAssertEqual(searchable.components(separatedBy: "NativeFooterNote789").count - 1, 1,
                           "可见原生文字不能被当作隐藏 OCR 层移除或复制")
            XCTAssertTrue(document.findString(round == 0 ? "ABCD" : "ABC", withOptions: []).isEmpty)
            let image = try XCTUnwrap(Rasterizer.render(page: page, dpi: 144))
            try assertKeptGlyphPixels(before: originalImage, after: image,
                                     bounds: [CGRect(x: 32, y: 27, width: 240, height: 30)], pageSize: originalPage.gerbeeDisplaySize)
            let (restored, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: out, pageIndex: 0)
            XCTAssertFalse(info.isScannedPage)
            XCTAssertTrue(info.isMixedPage)
            XCTAssertEqual(restored.filter(\.isScannedBlock).count, 1)
            XCTAssertEqual(restored.filter { !$0.isScannedBlock && $0.originalText.contains("NativeFooterNote789") }.count, 1)
            XCTAssertFalse(restored.contains { !$0.isScannedBlock && $0.originalText.contains(edited.editedText) },
                           "本应用隐藏层不能被恢复成可见原生块")
            pageBlocks = restored
            edited = try XCTUnwrap(restored.first(where: \.isScannedBlock))
            XCTAssertEqual(edited.originalText, round == 0 ? "ABC" : "AB")
            currentURL = out
        }
    }

    func testReplacedGlyphPathsRemainVisibleAndBecomeStableOriginalPixelsForNextDeletion() throws {
        let src = tmp.appendingPathComponent("known-replace.pdf")
        var replaced = try makeKnownCharacterScannedPDF(url: src)
        XCTAssertTrue(replaced.replaceText(inUTF16Range: NSRange(location: 0, length: 4), with: "WXYZ"))
        XCTAssertFalse(replaced.preservesScannedPixels)
        let firstURL = tmp.appendingPathComponent("known-replaced-paths.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [replaced]], outputURL: firstURL)
        let firstDocument = try PDFDocumentService.open(url: firstURL)
        let firstPage = try XCTUnwrap(firstDocument.page(at: 0))
        XCTAssertFalse(firstDocument.findString("WXYZ", withOptions: []).isEmpty)
        XCTAssertTrue(firstDocument.findString("ABCD", withOptions: []).isEmpty)
        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: firstURL, pageIndex: 0)
        XCTAssertTrue(info.isScannedPage)
        XCTAssertEqual(blocks.count, 1)
        var next = try XCTUnwrap(blocks.first)
        XCTAssertTrue(next.isScannedBlock)
        XCTAssertEqual(next.originalText, "WXYZ")
        XCTAssertTrue(next.preservesScannedPixels)
        assertCharacterBounds(next.currentCharacterBoundsDisplay, equal: ScannedTextEditSupport.drawnCharacterBounds(for: replaced))
        let firstImage = try XCTUnwrap(Rasterizer.render(page: firstPage, dpi: 144))
        let kept = Array(next.currentCharacterBoundsDisplay.prefix(3))
        let deletedRect = try XCTUnwrap(next.currentCharacterBoundsDisplay.last)
        XCTAssertTrue(next.replaceText(inUTF16Range: NSRange(location: 3, length: 1), with: ""))
        XCTAssertTrue(next.isPureDeletionEdit)
        let secondURL = tmp.appendingPathComponent("known-paths-deleted.pdf")
        try PDFTextEditService.applyEdits(url: firstURL, editsByPage: [0: [next]], outputURL: secondURL)
        let secondDocument = try PDFDocumentService.open(url: secondURL)
        let secondPage = try XCTUnwrap(secondDocument.page(at: 0))
        XCTAssertEqual((secondPage.string ?? "").filter { !$0.isWhitespace }, "WXY")
        XCTAssertFalse(secondDocument.findString("WXY", withOptions: []).isEmpty)
        for old in ["WXYZ", "ABCD", "Z"] {
            XCTAssertTrue(secondDocument.findString(old, withOptions: []).isEmpty, "旧搜索文字不能随路径重开而复活：\(old)")
        }
        let secondImage = try XCTUnwrap(Rasterizer.render(page: secondPage, dpi: 144))
        try assertKeptGlyphPixels(before: firstImage, after: secondImage, bounds: kept, pageSize: firstPage.gerbeeDisplaySize)
        let pixels = try pixelCounts(before: firstImage, after: secondImage, rectDisplay: deletedRect, pageSize: firstPage.gerbeeDisplaySize)
        XCTAssertGreaterThan(pixels.beforeDark, 20, "替换后必须真的绘出可见 glyph paths")
        XCTAssertLessThanOrEqual(pixels.afterDark, 2)
        let (final, finalInfo) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: secondURL, pageIndex: 0)
        XCTAssertTrue(finalInfo.isScannedPage)
        XCTAssertEqual(final.count, 1)
        XCTAssertEqual(final.first?.originalText, "WXY")
        assertCharacterBounds(try XCTUnwrap(final.first).currentCharacterBoundsDisplay, equal: kept)
    }

    func testPartialScannedSubmissionPreservesOtherOCRBlocksAcrossSaves() throws {
        let src = tmp.appendingPathComponent("partial-ocr.pdf")
        try makeScannedLikePDF(url: src)
        let (originals, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        let title = try XCTUnwrap(originals.first { $0.originalText == "INVOICE" })
        XCTAssertGreaterThanOrEqual(originals.count, 3)
        var edited = title
        XCTAssertTrue(edited.replaceText(inUTF16Range: NSRange(location: 0, length: title.editedText.utf16.count), with: "UPDATED TITLE"))
        let firstURL = tmp.appendingPathComponent("partial-first.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [edited]], outputURL: firstURL)
        let firstDocument = try PDFDocumentService.open(url: firstURL)
        let (firstBlocks, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: firstURL, pageIndex: 0)
        XCTAssertEqual(firstBlocks.filter(\.isScannedBlock).count, originals.count,
                       "首次只提交一行时，其他 OCR 块也必须成为可恢复的当前状态")
        for original in originals where original.id != title.id {
            XCTAssertFalse(firstDocument.findString(original.originalText, withOptions: []).isEmpty,
                           "未提交的扫描行仍须可搜索：\(original.originalText)")
            XCTAssertTrue(firstBlocks.contains { $0.originalText == original.originalText })
        }
        var second = try XCTUnwrap(firstBlocks.first { $0.id == title.id })
        XCTAssertEqual(second.originalText, "UPDATED TITLE")
        XCTAssertTrue(second.replaceText(inUTF16Range: NSRange(location: 0, length: second.editedText.utf16.count), with: "FINAL TITLE"))
        let secondURL = tmp.appendingPathComponent("partial-second.pdf")
        try PDFTextEditService.applyEdits(url: firstURL, editsByPage: [0: [second]], outputURL: secondURL)
        let finalDocument = try PDFDocumentService.open(url: secondURL)
        let (finalBlocks, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: secondURL, pageIndex: 0)
        XCTAssertEqual(finalBlocks.filter(\.isScannedBlock).count, originals.count)
        XCTAssertEqual(finalBlocks.first { $0.id == title.id }?.originalText, "FINAL TITLE")
        for original in firstBlocks where original.id != title.id {
            let restored = try XCTUnwrap(finalBlocks.first { $0.id == original.id })
            XCTAssertEqual(restored.originalText, original.originalText)
            assertCharacterBounds(restored.currentCharacterBoundsDisplay, equal: original.currentCharacterBoundsDisplay)
            XCTAssertFalse(finalDocument.findString(original.originalText, withOptions: []).isEmpty)
        }
    }

    func testPartialStoredSubmissionUsesIDsRatherThanOverlappingLineBounds() throws {
        let imageURL = tmp.appendingPathComponent("overlap-line-image.pdf")
        let original = try makeKnownCharacterScannedPDF(url: imageURL)
        func part(_ text: String, boxes: [CGRect]) -> EditableTextBlock {
            EditableTextBlock(pageIndex: 0, originalText: text, editedText: text,
                              originalBoundsDisplay: original.originalBoundsDisplay,
                              editedBoundsDisplay: original.originalBoundsDisplay,
                              originalPDFFontName: original.originalPDFFontName, fontMatch: original.fontMatch,
                              selectedFontName: original.selectedFontName, originalFontSize: original.fontSize,
                              fontSize: original.fontSize, originalColorRGBA: original.colorRGBA, colorRGBA: original.colorRGBA,
                              backgroundColorRGBA: original.backgroundColorRGBA, isNewBlock: false, isScannedBlock: true,
                              ocrConfidence: 1, originalBaselineDisplayY: original.originalBaselineDisplayY,
                              originalInkLeftDisplayX: boxes.first?.minX, ocrCharBoundsDisplay: boxes)
        }
        var first = part("AB", boxes: Array(original.ocrCharBoundsDisplay.prefix(2)))
        let other = part("CD", boxes: Array(original.ocrCharBoundsDisplay.suffix(2)))
        let updater = try PDFIncrementalUpdater(url: imageURL)
        let reference = try XCTUnwrap(updater.pageReferences().first)
        updater.updateDictionary(reference, updates: [ScannedEditPersistence.pageKey:
            try ScannedEditPersistence.encodedState(blocks: [first, other], pageSize: CGSize(width: 320, height: 240))])
        let src = tmp.appendingPathComponent("overlap-stored.pdf")
        _ = try updater.writeIncremental(outputURL: src)
        XCTAssertTrue(first.replaceText(inUTF16Range: NSRange(location: 1, length: 1), with: ""))
        let out = tmp.appendingPathComponent("overlap-edited.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [first]], outputURL: out)
        let (restored, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: out, pageIndex: 0)
        XCTAssertEqual(restored.count, 2, "已持久化的不同 ID 不能因行框相交而被当成同一块")
        let untouched = try XCTUnwrap(restored.first { $0.id == other.id })
        XCTAssertEqual(untouched.originalText, "CD")
        assertCharacterBounds(untouched.currentCharacterBoundsDisplay, equal: other.currentCharacterBoundsDisplay)
        XCTAssertFalse(try PDFDocumentService.open(url: out).findString("CD", withOptions: []).isEmpty)
    }

    func testScannedOverlaysKeepMediaCoordinatesWithNonzeroCropAndRotation() throws {
        let baseURL = tmp.appendingPathComponent("coordinate-image.pdf")
        let original = try makeKnownCharacterScannedPDF(url: baseURL)
        for rotation in [0, 90, 180, 270] {
            let updater = try PDFIncrementalUpdater(url: baseURL)
            let reference = try XCTUnwrap(updater.pageReferences().first)
            let pageDictionary = try XCTUnwrap(updater.resolvedRefDictionary(reference))
            let originalContents = try ScannedEditPersistence.contents(pageDictionary["Contents"], updater: updater)
            let width = rotation == 90 || rotation == 270 ? 240 : 320
            let height = rotation == 90 || rotation == 270 ? 320 : 240
            let x = 37, y = 53
            let inverse: String
            switch rotation {
            case 90: inverse = "0 1 -1 0 \(x + width) \(y)"
            case 180: inverse = "-1 0 0 -1 \(x + width) \(y + height)"
            case 270: inverse = "0 -1 1 0 \(x) \(y + height)"
            default: inverse = "1 0 0 1 \(x) \(y)"
            }
            let prefix = updater.addObject(.stream(dict: [:], data: Data("q \(inverse) cm\n".utf8), compressed: true))
            let suffix = updater.addObject(.stream(dict: [:], data: Data("\nQ\n".utf8), compressed: true))
            updater.updateDictionary(reference, updates: [
                "MediaBox": .array([x, y, x + width, y + height].map { .integer($0) }),
                "CropBox": .array([x + 11, y + 13, x + width - 17, y + height - 19].map { .integer($0) }),
                "Rotate": .integer(rotation),
                "Contents": .array([.ref(prefix)] + originalContents + [.ref(suffix)]),
            ])
            let src = tmp.appendingPathComponent("coordinates-\(rotation).pdf")
            _ = try updater.writeIncremental(outputURL: src)
            let sourceDocument = try PDFDocumentService.open(url: src)
            let sourcePage = try XCTUnwrap(sourceDocument.page(at: 0))
            XCTAssertEqual(sourcePage.gerbeeDisplaySize, CGSize(width: 320, height: 240))
            let before = try XCTUnwrap(Rasterizer.render(page: sourcePage, dpi: 144))
            var edited = original
            XCTAssertTrue(edited.replaceText(inUTF16Range: NSRange(location: 3, length: 1), with: ""))
            let out = tmp.appendingPathComponent("coordinates-edited-\(rotation).pdf")
            try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [edited]], outputURL: out)
            let outputDocument = try PDFDocumentService.open(url: out)
            let outputPage = try XCTUnwrap(outputDocument.page(at: 0))
            XCTAssertEqual(outputPage.rotation, rotation)
            XCTAssertEqual(outputPage.bounds(for: .mediaBox), sourcePage.bounds(for: .mediaBox))
            XCTAssertEqual(outputPage.bounds(for: .cropBox), sourcePage.bounds(for: .cropBox))
            let after = try XCTUnwrap(Rasterizer.render(page: outputPage, dpi: 144))
            try assertKeptGlyphPixels(before: before, after: after,
                                     bounds: Array(original.ocrCharBoundsDisplay.prefix(3)), pageSize: sourcePage.gerbeeDisplaySize)
            let deleted = try pixelCounts(before: before, after: after, rectDisplay: original.ocrCharBoundsDisplay[3],
                                          pageSize: sourcePage.gerbeeDisplaySize)
            XCTAssertGreaterThan(deleted.beforeDark, 20, "旋转 \(rotation) 的测试必须采中实际原字")
            XCTAssertLessThanOrEqual(deleted.afterDark, 2, "旋转 \(rotation) 的补丁不能遗漏或偏移")
            let selection = try XCTUnwrap(outputDocument.findString("ABC", withOptions: []).first)
            let selected = selection.bounds(for: outputPage).applying(outputPage.transform(for: .mediaBox)).standardized
            let ink = original.ocrCharBoundsDisplay.prefix(3).reduce(CGRect.null) { $0.union($1) }
            XCTAssertTrue(selected.insetBy(dx: -1, dy: -1).contains(ink), "搜索高亮与原字须同位：\(selected) / \(ink)")
            let (restored, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: out, pageIndex: 0)
            assertCharacterBounds(try XCTUnwrap(restored.first { $0.id == original.id }).currentCharacterBoundsDisplay,
                                  equal: Array(original.ocrCharBoundsDisplay.prefix(3)))
        }
    }

    func testNestedLegacyAndOwnedHiddenFormsAreRemovedWithoutChangingSharedPage() throws {
        let baseURL = tmp.appendingPathComponent("nested-image.pdf")
        var edited = try makeKnownCharacterScannedPDF(url: baseURL, includeNativeTextLayer: true, includeLegacyHiddenText: true)
        let updater = try PDFIncrementalUpdater(url: baseURL)
        let firstRef = try XCTUnwrap(updater.pageReferences().first)
        let firstDictionary = try XCTUnwrap(updater.resolvedRefDictionary(firstRef))
        var resources = try XCTUnwrap(ScannedEditPersistence.resolve(firstDictionary["Resources"], updater: updater)?.asDictionary)
        var bytes = Data()
        for item in try ScannedEditPersistence.contents(firstDictionary["Contents"], updater: updater) {
            guard case .ref(let reference) = item else { return XCTFail("测试内容必须是间接流") }
            bytes.append(try XCTUnwrap(updater.decodedStreamBytes(reference.number)))
            bytes.append(10)
        }
        let font = updater.addObject(.dictionary(["Type": .name("Font"), "Subtype": .name("Type1"), "BaseFont": .name("Helvetica")]))
        let formBox: PDFValue = .array([0, 0, 320, 240].map { .integer($0) })
        var xobjects = ScannedEditPersistence.resolve(resources["XObject"], updater: updater)?.asDictionary ?? [:]
        for (name, marker, text) in [("OwnedCurrent", "GerbeeScanLayerV1", "OwnedCurrentGhost"),
                                     ("OwnedLegacy", "GerbeeScanTextLayerV1", "OwnedLegacyGhost")] {
            let form = updater.addObject(.stream(dict: [
                "Type": .name("XObject"), "Subtype": .name("Form"), "BBox": formBox, marker: .bool(true),
                "Resources": .dictionary([
                    "Font": .dictionary(["F1": .ref(font)]),
                    "ExtGState": .dictionary(["Transparent": .dictionary(["Type": .name("ExtGState"), "ca": .integer(0), "CA": .integer(0)])]),
                ]),
            ], data: Data("q /Transparent gs BT /F1 12 Tf 35 75 Td (\(text)) Tj ET Q\n".utf8), compressed: true))
            xobjects[name] = .ref(form)
            bytes.append(Data("q /\(name) Do Q\n".utf8))
        }
        resources["XObject"] = .dictionary(xobjects)
        let inner = updater.addObject(.stream(dict: [
            "Type": .name("XObject"), "Subtype": .name("Form"), "BBox": formBox, "Resources": .dictionary(resources),
        ], data: bytes, compressed: true))
        let outer = updater.addObject(.stream(dict: [
            "Type": .name("XObject"), "Subtype": .name("Form"), "BBox": formBox,
            "Resources": .dictionary(["XObject": .dictionary(["Inner": .ref(inner)])]),
        ], data: Data("q /Inner Do Q\n".utf8), compressed: true))
        let content = updater.addObject(.stream(dict: [:], data: Data("q /Outer Do Q\n".utf8), compressed: true))
        let pageResources: PDFValue = .dictionary(["XObject": .dictionary(["Outer": .ref(outer)])])
        updater.updateDictionary(firstRef, updates: ["Contents": .ref(content), "Resources": pageResources])
        var secondDictionary = firstDictionary
        secondDictionary["Contents"] = .ref(content)
        secondDictionary["Resources"] = pageResources
        let secondRef = updater.addObject(.dictionary(secondDictionary))
        guard case .ref(let parent) = firstDictionary["Parent"] else { return XCTFail("测试页缺 Parent") }
        updater.updateDictionary(parent, updates: ["Kids": .array([.ref(firstRef), .ref(secondRef)]), "Count": .integer(2)])
        let src = tmp.appendingPathComponent("nested-shared.pdf")
        _ = try updater.writeIncremental(outputURL: src)
        let sourceDocument = try PDFDocumentService.open(url: src)
        let uneditedPage = try XCTUnwrap(sourceDocument.page(at: 1))
        let originalText = uneditedPage.string ?? ""
        for old in ["ABCD", "OwnedCurrentGhost", "OwnedLegacyGhost", "NativeFooterNote789"] {
            XCTAssertTrue(originalText.contains(old), "测试源必须真的包含旧搜索文字：\(old)")
        }
        let originalImage = try XCTUnwrap(Rasterizer.render(page: uneditedPage, dpi: 144))
        XCTAssertTrue(edited.replaceText(inUTF16Range: NSRange(location: 3, length: 1), with: ""))
        let out = tmp.appendingPathComponent("nested-edited.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: [edited]], outputURL: out)
        let outputDocument = try PDFDocumentService.open(url: out)
        let page = try XCTUnwrap(outputDocument.page(at: 0))
        let resultText = page.string ?? ""
        XCTAssertTrue(resultText.contains("ABC"))
        XCTAssertEqual(resultText.components(separatedBy: "NativeFooterNote789").count - 1, 1)
        for old in ["ABCD", "OwnedCurrentGhost", "OwnedLegacyGhost"] {
            XCTAssertFalse(resultText.contains(old), "两层 Form 内的旧透明文字不得残留：\(old)")
        }
        let secondPage = try XCTUnwrap(outputDocument.page(at: 1))
        XCTAssertEqual(secondPage.string, originalText, "共享 Form 的未编辑页，搜索内容必须完全不变")
        let secondImage = try XCTUnwrap(Rasterizer.render(page: secondPage, dpi: 144))
        XCTAssertEqual(try pixelCounts(before: originalImage, after: secondImage,
                                      rectDisplay: CGRect(x: 0, y: 0, width: 320, height: 240),
                                      pageSize: CGSize(width: 320, height: 240)).changed, 0)
        let (restored, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: out, pageIndex: 0)
        XCTAssertEqual(restored.filter(\.isScannedBlock).count, 1)
        XCTAssertEqual(restored.filter { !$0.isScannedBlock }.map(\.originalText), ["NativeFooterNote789"])
    }

    /// 私有实样只读使用；CI 不含用户桌面文件时明确跳过，不能把缺样本当成测试通过。
    func testRealInvoiceRangeDeletionPreservesOriginalInkAfterSaveReopenAndSecondDeletion() throws {
        let src = URL(fileURLWithPath: "/Users/gerbee/Desktop/PROFORMA INVOICE -Shanghai Texfuture Exhibition Co.,Ltd.( 2026 October) .pdf")
        guard FileManager.default.fileExists(atPath: src.path) else {
            throw XCTSkip("CI/当前主机无用户授权的桌面发票；实样纯删持久化用例未执行")
        }
        let sourceBytes = try Data(contentsOf: src)
        let (blocks, info) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        XCTAssertTrue(info.isScannedPage)
        let index = try XCTUnwrap(blocks.firstIndex { $0.originalText == "INVOICE" })
        let original = blocks[index]
        XCTAssertEqual(original.ocrCharBoundsDisplay.count, 7)
        let sourceDocument = try PDFDocumentService.open(url: src)
        let sourcePage = try XCTUnwrap(sourceDocument.page(at: 0))
        let sourceImage = try XCTUnwrap(Rasterizer.render(page: sourcePage, dpi: 144))
        var edits = blocks
        XCTAssertTrue(edits[index].replaceText(inUTF16Range: NSRange(location: 0, length: 2), with: ""))
        XCTAssertEqual(edits[index].editedText, "VOICE")
        XCTAssertTrue(edits[index].preservesScannedPixels)
        let firstURL = tmp.appendingPathComponent("invoice-range-deletion-first.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: edits], outputURL: firstURL)
        let firstDocument = try PDFDocumentService.open(url: firstURL)
        let firstPage = try XCTUnwrap(firstDocument.page(at: 0))
        let firstImage = try XCTUnwrap(Rasterizer.render(page: firstPage, dpi: 144))
        try assertKeptGlyphPixels(before: sourceImage, after: firstImage,
                                 bounds: Array(original.ocrCharBoundsDisplay.dropFirst(2)), pageSize: sourcePage.gerbeeDisplaySize)
        for glyph in original.ocrCharBoundsDisplay.prefix(2) {
            let erased = try pixelCounts(before: sourceImage, after: firstImage, rectDisplay: glyph,
                                         pageSize: sourcePage.gerbeeDisplaySize)
            XCTAssertGreaterThan(erased.beforeDark, 20, "真实发票首次删除必须覆盖 I/N 原墨迹")
            XCTAssertLessThanOrEqual(erased.afterDark, 2, "真实发票首次删除的 I/N 墨迹必须实际消失")
        }
        let (restored, restoredInfo) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: firstURL, pageIndex: 0)
        XCTAssertTrue(restoredInfo.isScannedPage)
        let restoredIndex = try XCTUnwrap(restored.firstIndex { $0.id == original.id })
        XCTAssertEqual(restored[restoredIndex].originalText, "VOICE")
        XCTAssertTrue(restored[restoredIndex].isScannedBlock)
        assertCharacterBounds(restored[restoredIndex].currentCharacterBoundsDisplay, equal: Array(original.ocrCharBoundsDisplay.dropFirst(2)))
        XCTAssertFalse(firstDocument.findString("VOICE", withOptions: []).isEmpty)
        XCTAssertFalse((firstPage.string ?? "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.contains("INVOICE"))

        var secondEdits = restored
        XCTAssertTrue(secondEdits[restoredIndex].replaceText(inUTF16Range: NSRange(location: 0, length: 1), with: ""))
        XCTAssertTrue(secondEdits[restoredIndex].isPureDeletionEdit)
        let secondURL = tmp.appendingPathComponent("invoice-range-deletion-second.pdf")
        try PDFTextEditService.applyEdits(url: firstURL, editsByPage: [0: secondEdits], outputURL: secondURL)
        let secondDocument = try PDFDocumentService.open(url: secondURL)
        let secondPage = try XCTUnwrap(secondDocument.page(at: 0))
        let secondImage = try XCTUnwrap(Rasterizer.render(page: secondPage, dpi: 144))
        try assertKeptGlyphPixels(before: sourceImage, after: secondImage,
                                 bounds: Array(original.ocrCharBoundsDisplay.dropFirst(3)), pageSize: sourcePage.gerbeeDisplaySize)
        for glyph in original.ocrCharBoundsDisplay.prefix(3) {
            let erased = try pixelCounts(before: sourceImage, after: secondImage, rectDisplay: glyph,
                                         pageSize: sourcePage.gerbeeDisplaySize)
            XCTAssertGreaterThan(erased.beforeDark, 20, "真实发票二次删除必须覆盖 I/N/V 原墨迹")
            XCTAssertLessThanOrEqual(erased.afterDark, 2, "保留原字零差异的同时，I/N/V 墨迹不能残留")
        }
        XCTAssertFalse(secondDocument.findString("OICE", withOptions: []).isEmpty)
        let lines = (secondPage.string ?? "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains("OICE"))
        XCTAssertFalse(lines.contains("INVOICE"))
        XCTAssertFalse(lines.contains("VOICE"))
        let (final, finalInfo) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: secondURL, pageIndex: 0)
        XCTAssertTrue(finalInfo.isScannedPage)
        let title = try XCTUnwrap(final.first { $0.id == original.id })
        XCTAssertTrue(title.isScannedBlock)
        XCTAssertEqual(title.originalText, "OICE")
        assertCharacterBounds(title.currentCharacterBoundsDisplay, equal: Array(original.ocrCharBoundsDisplay.dropFirst(3)))
        XCTAssertEqual(try Data(contentsOf: src), sourceBytes, "用户发票原件必须保持只读、不入库、不上传")
    }

    /// 任务 2：扫描件「纯删字编辑」保留未删原字（删末尾字母、删开头词、删中间词），仅局部擦除被删字符且写入不可见可搜索文字层。
    func testPureDeletionPreservesUntouchedScannedGlyphs() throws {
        let src = tmp.appendingPathComponent("pure-del-scan.pdf")
        try makeScannedLikePDF(url: src)

        let (blocks, _) = try PDFTextEditService.extractEditableBlocksWithScanInfo(url: src, pageIndex: 0)
        guard let target = blocks.first(where: { $0.originalText.contains("1280") }) else {
            return XCTFail("未识别到 USD 1280.50")
        }
        XCTAssertEqual(target.ocrCharBoundsDisplay.count, target.originalText.count, "应保留逐字符显示坐标框")

        // 1) 删末尾字符：USD 1280.50 -> USD 1280.5
        var suffixBlock = target
        let lastRange = try XCTUnwrap(target.currentCharacterUTF16Ranges.last)
        XCTAssertTrue(suffixBlock.replaceText(inUTF16Range: lastRange, with: ""))
        XCTAssertTrue(suffixBlock.isPureDeletionEdit, "删末尾字符应识别为纯删字编辑")
        let suffixRects = suffixBlock.pureDeletionPatchRects(pageSize: CGSize(width: 612, height: 792))
        if ProcessInfo.processInfo.environment["GERBEE_SCAN_TEST_DIAGNOSTICS"] == "1" {
            print("[SCAN_PATCH] text=\(target.originalText) boxes=\(target.ocrCharBoundsDisplay) patches=\(suffixRects)")
        }
        XCTAssertEqual(suffixRects.count, 1)
        let suffixRect = try XCTUnwrap(suffixRects.first, "纯删字必须生成真实末字的局部补丁")
        XCTAssertLessThan(suffixRect.width, target.originalBoundsDisplay.width * 0.4, "纯删字补丁宽度应仅覆盖被删字符而非整行")

        // 2) 删开头词：USD 1280.50 -> 1280.50
        var prefixBlock = target
        XCTAssertTrue(prefixBlock.replaceText(inUTF16Range: (target.originalText as NSString).range(of: "USD "), with: ""))
        XCTAssertTrue(prefixBlock.isPureDeletionEdit, "删开头词应识别为纯删字编辑")

        // 3) 删中间段：AMOUNT DUE -> AMT DUE
        if let amt = blocks.first(where: { $0.originalText.contains("AMOUNT") }) {
            var midBlock = amt
            XCTAssertTrue(midBlock.replaceText(inUTF16Range: (amt.originalText as NSString).range(of: "OUN"), with: ""))
            XCTAssertTrue(midBlock.isPureDeletionEdit, "删中间字符段应识别为纯删字编辑")
        }

        // 4) 改动字号或替换成新字 -> 退出纯删字模式，走整行重绘
        var resized = suffixBlock
        resized.fontSize += 2
        XCTAssertFalse(resized.isPureDeletionEdit, "主动修改字号后应退出纯删字模式")
        var replaced = target
        replaced.editedText = "USD 9999.75"
        XCTAssertFalse(replaced.isPureDeletionEdit, "替换成新字应退出纯删字模式")

        // 5) 端到端写回：删末尾字符后，前半段未删原字像素差异应接近 0，且搜索命中删后文本
        var editedBlocks = blocks
        let idx = editedBlocks.firstIndex(where: { $0.id == target.id })!
        editedBlocks[idx] = suffixBlock

        let out = tmp.appendingPathComponent("pure-del-out.pdf")
        try PDFTextEditService.applyEdits(url: src, editsByPage: [0: editedBlocks], removeUnderlyingText: false, outputURL: out)

        let reopened = try PDFDocumentService.open(url: out)
        let text = reopened.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains(suffixBlock.editedText), "纯删字后应写入不可见可搜索文字层，实际：\(text)")
        XCTAssertFalse(text.contains(target.originalText), "旧完整字符串不应再被搜索到，实际：\(text)")

        let origDoc = PDFDocument(url: src)!
        guard let origImg = Rasterizer.render(page: origDoc.page(at: 0)!, dpi: 144),
              let outImg = Rasterizer.render(page: reopened.page(at: 0)!, dpi: 144) else {
            return XCTFail("渲染失败")
        }
        // OCR 框为显示左下坐标。逐个非空白存活原字取样（转换为图像 top-left），不得误采空白或放宽整行容差。
        let keptGlyphBounds = zip(suffixBlock.editedText, suffixBlock.currentCharacterBoundsDisplay)
            .filter { !$0.0.isWhitespace }.map { $0.1 }
        XCTAssertFalse(keptGlyphBounds.isEmpty)
        try assertKeptGlyphPixels(before: origImg, after: outImg, bounds: keptGlyphBounds,
                                 pageSize: CGSize(width: 612, height: 792))
        let erased = try pixelCounts(before: origImg, after: outImg,
                                     rectDisplay: try XCTUnwrap(target.ocrCharBoundsDisplay.last),
                                     pageSize: CGSize(width: 612, height: 792))
        XCTAssertGreaterThan(erased.beforeDark, 20, "末字删除必须采到原字墨迹")
        XCTAssertLessThanOrEqual(erased.afterDark, 2, "保留其它原字的同时，末字墨迹必须实际消失")
    }
}
