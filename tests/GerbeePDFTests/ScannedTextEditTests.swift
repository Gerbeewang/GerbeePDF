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
        try? FileManager.default.removeItem(at: tmp)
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

        // 保存测试输出副本与顶部四行对比图供目检
        try? FileManager.default.createDirectory(atPath: "/tmp/gerbee_smoke", withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: "/tmp/gerbee_smoke/real_invoice_engine_test.pdf")
        try? FileManager.default.copyItem(at: out, to: URL(fileURLWithPath: "/tmp/gerbee_smoke/real_invoice_engine_test.pdf"))
        if let crop = outImg.cropping(to: CGRect(x: 0, y: 0, width: outImg.width, height: min(outImg.height, 920))),
           let png = Rasterizer.encode(crop, format: .png) {
            try? png.write(to: URL(fileURLWithPath: "/tmp/gerbee_smoke/real_invoice_top_check.png"))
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
        suffixBlock.editedText = String(target.originalText.dropLast())
        XCTAssertTrue(suffixBlock.isPureDeletionEdit, "删末尾字符应识别为纯删字编辑")
        let suffixRects = suffixBlock.pureDeletionPatchRects(pageSize: CGSize(width: 612, height: 792))
        XCTAssertEqual(suffixRects.count, 1)
        XCTAssertLessThan(suffixRects[0].width, target.originalBoundsDisplay.width * 0.4, "纯删字补丁宽度应仅覆盖被删字符而非整行")

        // 2) 删开头词：USD 1280.50 -> 1280.50
        var prefixBlock = target
        prefixBlock.editedText = target.originalText.replacingOccurrences(of: "USD ", with: "")
        XCTAssertTrue(prefixBlock.isPureDeletionEdit, "删开头词应识别为纯删字编辑")

        // 3) 删中间段：AMOUNT DUE -> AMT DUE
        if let amt = blocks.first(where: { $0.originalText.contains("AMOUNT") }) {
            var midBlock = amt
            midBlock.editedText = amt.originalText.replacingOccurrences(of: "OUN", with: "")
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
        // 前半段 "USD 128" 区域（约占行宽前 60%）应与原扫描稿像素完全一致（diff ≈ 0）
        let keptX0 = target.originalBoundsDisplay.minX
        let keptX1 = target.originalBoundsDisplay.minX + target.originalBoundsDisplay.width * 0.60
        let yTop0 = 792 - target.originalBoundsDisplay.maxY
        let yTop1 = 792 - target.originalBoundsDisplay.minY
        let keptDiff = diffRatio(imgA: origImg, imgB: outImg, xRangePt: keptX0..<keptX1, yFromTopPt: yTop0..<yTop1, pageW: 612, pageH: 792)
        XCTAssertLessThan(keptDiff, 0.005, "纯删字未删部分原扫描像素必须保持原稿不变，实际差异率 \(keptDiff)")
    }
}
