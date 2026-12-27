// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #20 修复增强：诊断清单、结构化报告（文本/JSON）、跳过/栅格化页可见、仅诊断、增量更新残留检测、
/// 空白页/尺寸异常/未嵌入字体检测、xref 流/对象流识别、纠偏接入。
final class RepairEnhancementTests: XCTestCase {
    private var tmp: URL!
    private var src: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-repair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        src = tmp.appendingPathComponent("src.pdf")
        try Self.makePDF(src, pages: 3)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int, blankPage: Bool = false) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw PDFEngineError.writeFailed("ctx") }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            if !(blankPage && i == pages - 1) {
                let attr = NSAttributedString(string: "Repair test page \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 22)])
                ctx.textPosition = CGPoint(x: 40, y: 760)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testDiagnoseHealthyPDF() {
        let report = PDFDiagnostics.diagnose(url: src)
        XCTAssertEqual(report.pageCount, 3)
        XCTAssertFalse(report.isEncrypted)
        XCTAssertEqual(report.eofCount, 1)
        XCTAssertTrue(report.textReport.contains("页数：3"))
        XCTAssertFalse(report.issues.contains { $0.kind == .blankPage })
    }

    func testDiagnoseBlankAndBrokenAndMultipleEOF() throws {
        let blank = tmp.appendingPathComponent("blank.pdf")
        try Self.makePDF(blank, pages: 2, blankPage: true)
        let r1 = PDFDiagnostics.diagnose(url: blank)
        XCTAssertTrue(r1.issues.contains { $0.kind == .blankPage && $0.pages == [1] }, "应识别第 2 页为空白页")

        // 增量更新残留：追加第二个 %%EOF
        let data = try Data(contentsOf: src)
        let multi = tmp.appendingPathComponent("multi.pdf")
        try (data + Data("\n%%EOF\n".utf8)).write(to: multi)
        let r2 = PDFDiagnostics.diagnose(url: multi)
        XCTAssertGreaterThanOrEqual(r2.eofCount, 2)
        XCTAssertTrue(r2.issues.contains { $0.kind == .multipleEOF })

        // 损坏文件：截断尾部 + garbage
        let broken = tmp.appendingPathComponent("broken.pdf")
        try (data.prefix(data.count - 120) + Data("garbage".utf8)).write(to: broken)
        let r3 = PDFDiagnostics.diagnose(url: broken)
        XCTAssertTrue(r3.issues.contains { $0.severity == .error })
    }

    func testRepairReportStructureAndJSON() throws {
        let data = try Data(contentsOf: src)
        let broken = tmp.appendingPathComponent("broken.pdf")
        try (data.prefix(data.count - 120) + Data("garbage".utf8)).write(to: broken)
        let out = tmp.appendingPathComponent("fixed.pdf")
        let r = try PDFRepairService.repair(url: broken, outputURL: out, options: RepairOptions(strength: .standard))
        XCTAssertEqual(r.pageCount, 3)
        XCTAssertTrue(r.report.success)
        XCTAssertEqual(r.report.pagesAfter, 3)
        XCTAssertTrue(r.report.skippedPages.isEmpty)
        XCTAssertTrue(r.report.rasterizedPages.isEmpty)
        XCTAssertTrue(r.report.textReport.contains("页数：3 → 3"))
        let json = r.report.jsonText()
        XCTAssertTrue(json.contains("\"pagesAfter\""))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(json.utf8)))
    }

    func testDiagnoseOnlyProducesNoFile() throws {
        let out = tmp.appendingPathComponent("should-not-exist.pdf")
        let r = try PDFRepairService.repair(url: src, outputURL: out, options: RepairOptions(diagnoseOnly: true))
        XCTAssertEqual(r.method, "仅诊断")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "--diagnose-only 不应产出文件")
    }

    func testEncryptedRepairRequiresPasswordAndWorks() throws {
        let enc = tmp.appendingPathComponent("enc.pdf")
        let doc = try PDFDocumentService.open(url: src)
        XCTAssertTrue(doc.write(to: enc, withOptions: [.userPasswordOption: "pw", .ownerPasswordOption: "pw"]))
        let out = tmp.appendingPathComponent("enc-fixed.pdf")
        XCTAssertThrowsError(try PDFRepairService.repair(url: enc, outputURL: out))
        let r = try PDFRepairService.repair(url: enc, outputURL: out, options: RepairOptions(password: "pw"))
        XCTAssertEqual(r.pageCount, 3)
    }

    func testXRefStreamDetectionAndObjectStreamWarning() throws {
        // 手工构造带 /Type /XRef 与 /ObjStm 关键字的 PDF 字节（仅诊断识别）
        let fake = tmp.appendingPathComponent("modern.pdf")
        try Data("%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n2 0 obj << /Type /ObjStm /N 1 >> endobj\n3 0 obj << /Type /XRef >> endobj\n%%EOF\n".utf8).write(to: fake)
        let r = PDFDiagnostics.diagnose(url: fake)
        XCTAssertTrue(r.usesXRefStream)
        XCTAssertTrue(r.usesObjectStream)
        XCTAssertTrue(r.issues.contains { $0.kind == .crossReferenceStream })
        XCTAssertTrue(r.issues.contains { $0.kind == .objectStream })
    }

    func testCorruptObjectDroppedIsRecorded() throws {
        // 构造 3 页文档后，把第 2 页整段对象流改坏，验证修复报告列出跳过/栅格化页，不静默丢页
        let data = try Data(contentsOf: src)
        let broken = tmp.appendingPathComponent("damaged.pdf")
        var brokenData = data
        // 在字节层替换 /Type /Page → /Type /PagX（仅 ASCII，长度相同不破坏对象偏移之外的流）
        let needle = Data("/Type /Page".utf8), repl = Data("/Type /PagX".utf8)
        var searchStart = brokenData.startIndex
        while let r = brokenData.range(of: needle, options: [], in: searchStart..<brokenData.endIndex) {
            brokenData.replaceSubrange(r, with: repl)
            searchStart = brokenData.index(r.startIndex, offsetBy: repl.count, limitedBy: brokenData.endIndex) ?? brokenData.endIndex
        }
        try brokenData.write(to: broken)
        // 修复后仍能 recover（CG 路径 / 栅格化兜底）或报告明确列出
        let out = tmp.appendingPathComponent("out.pdf")
        do {
            let r = try PDFRepairService.repair(url: broken, outputURL: out, options: RepairOptions(strength: .salvage))
            XCTAssertEqual(r.report.pagesBefore, r.report.pagesAfter + r.report.skippedPages.count, "修复前后页数差应等于明确列出的跳过页数，绝不静默丢页")
        } catch {
            // 若完全无法修复，应抛错而不是静默产出空文件
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        }
    }
}
