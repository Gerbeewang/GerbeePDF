// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// #31 批量打印：队列收集（递归/过滤/自然排序/去重）、页数统计、排序、合并顺序、加密/损坏文件与临时文件命名。
final class BatchPrintTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-batchprint-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - 测试素材

    /// 生成带页码文本的 N 页 PDF（每页文本 `Gerbee batch page <n>`，便于校验合并顺序）。
    static func makePDF(_ url: URL, pages: Int, prefix: String = "Gerbee batch page") throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw PDFEngineError.writeFailed(url.lastPathComponent)
        }
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            let attr = NSAttributedString(string: "\(prefix) \(i + 1)",
                                          attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func makeImage(_ url: URL, type: NSBitmapImageRep.FileType) throws {
        let w = 160, h = 120
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else {
            throw PDFEngineError.writeFailed(url.lastPathComponent)
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: type, properties: [:]) else {
            throw PDFEngineError.writeFailed(url.lastPathComponent)
        }
        try data.write(to: url)
    }

    // MARK: - 用例 1：5 页 PDF + JPG + PNG = 7 页

    func testFivePagePdfPlusJpgPlusPngEqualsSevenPages() throws {
        let pdf = tmp.appendingPathComponent("five.pdf")
        let jpg = tmp.appendingPathComponent("photo.jpg")
        let png = tmp.appendingPathComponent("scan.png")
        try Self.makePDF(pdf, pages: 5)
        try Self.makeImage(jpg, type: .jpeg)
        try Self.makeImage(png, type: .png)

        let plan = BatchPrintPlan.inspect(urls: [pdf, jpg, png])
        XCTAssertEqual(plan.sources.map(\.pageCount), [5, 1, 1])
        XCTAssertTrue(plan.sources.allSatisfy(\.isValid))
        XCTAssertEqual(plan.totalPages, 7)
        XCTAssertEqual(plan.validFileCount, 3)
        XCTAssertTrue(plan.canPrint)
        XCTAssertEqual(plan.summaryText, "3 个文件 · 共 7 页")
        XCTAssertEqual(plan.jobTitle, "批量打印：five.pdf 等 3 个文件（共 7 页）")

        let refs = plan.makePageRefs()
        XCTAssertEqual(refs.count, 7)
        // 顺序：PDF 第 1..5 页 → JPG → PNG
        XCTAssertEqual(refs.prefix(5).map(\.source), Array(repeating: pdf.standardizedFileURL, count: 5))
        XCTAssertEqual(refs.prefix(5).map(\.pageIndex), [0, 1, 2, 3, 4])
        XCTAssertEqual(refs[5].source, jpg.standardizedFileURL)
        XCTAssertEqual(refs[5].pageIndex, 0)
        XCTAssertEqual(refs[6].source, png.standardizedFileURL)
        XCTAssertEqual(refs[6].pageIndex, 0)
    }

    // MARK: - 用例 2：递归文件夹过滤、自然排序、去重

    func testCollectRecursiveFolderFiltersNaturalSortsAndDedupes() throws {
        let folder = tmp.appendingPathComponent("Batch", isDirectory: true)
        let sub = folder.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let a2 = folder.appendingPathComponent("a2.pdf")
        let a10 = folder.appendingPathComponent("a10.pdf")
        let img = folder.appendingPathComponent("b1.png")
        let txt = folder.appendingPathComponent("notes.txt")
        let hidden = folder.appendingPathComponent(".secret.pdf")
        let subPdf = sub.appendingPathComponent("c3.pdf")
        let subJpg = sub.appendingPathComponent("c10.jpg")
        try Self.makePDF(a2, pages: 1)
        try Self.makePDF(a10, pages: 1)
        try Self.makeImage(img, type: .png)
        try "hello".write(to: txt, atomically: true, encoding: .utf8)
        try Self.makePDF(hidden, pages: 1)
        try Self.makePDF(subPdf, pages: 1)
        try Self.makeImage(subJpg, type: .jpeg)

        let result = BatchPrintPlan.collect(urls: [folder])
        let names = result.urls.map(\.lastPathComponent)
        // 自然排序：a2 在 a10 前；子目录中 c3 在 c10 前；隐藏文件和不支持的 txt 不收
        XCTAssertEqual(names, ["a2.pdf", "a10.pdf", "b1.png", "c3.pdf", "c10.jpg"])
        XCTAssertEqual(Set(result.skipped), ["notes.txt"])
        XCTAssertFalse(result.urls.contains { $0.lastPathComponent == ".secret.pdf" })

        // 重复输入（文件 + 文件夹 + 同一路径不同形式）去重
        let deduped = BatchPrintPlan.collect(urls: [a10, folder])
        XCTAssertEqual(deduped.urls.filter { $0.lastPathComponent == "a10.pdf" }.count, 1)
        XCTAssertEqual(deduped.urls.count, 5)

        // recursive: false 时不进入子目录
        let flat = BatchPrintPlan.collect(urls: [folder], recursive: false)
        XCTAssertEqual(flat.urls.map(\.lastPathComponent), ["a2.pdf", "a10.pdf", "b1.png"])
    }

    func testCollectPreservesDirectFileOrderAndDropsMissing() throws {
        let first = tmp.appendingPathComponent("z.pdf")
        let second = tmp.appendingPathComponent("a.pdf")
        let missing = tmp.appendingPathComponent("missing.pdf")
        try Self.makePDF(first, pages: 2)
        try Self.makePDF(second, pages: 1)
        let result = BatchPrintPlan.collect(urls: [first, missing, second])
        XCTAssertEqual(result.urls.map(\.lastPathComponent), ["z.pdf", "a.pdf"])
        XCTAssertEqual(result.skipped, ["missing.pdf"])
    }

    // MARK: - 用例 3：排序/删除后 makePageRefs 顺序与合计一致

    func testReorderAndRemoveUpdateRefsAndTotals() throws {
        let pdf = tmp.appendingPathComponent("five.pdf")
        let jpg = tmp.appendingPathComponent("photo.jpg")
        let png = tmp.appendingPathComponent("scan.png")
        try Self.makePDF(pdf, pages: 5)
        try Self.makeImage(jpg, type: .jpeg)
        try Self.makeImage(png, type: .png)

        var plan = BatchPrintPlan.inspect(urls: [pdf, jpg, png])
        // 把 PNG 上移一位（5,1,1 → 5,1,1，先换 jpg/png）
        XCTAssertTrue(plan.moveUp(at: 2))
        XCTAssertEqual(plan.sources.map(\.displayName), ["five.pdf", "scan.png", "photo.jpg"])
        XCTAssertEqual(plan.totalPages, 7)
        var refs = plan.makePageRefs()
        XCTAssertEqual(refs[5].source, png.standardizedFileURL)
        XCTAssertEqual(refs[6].source, jpg.standardizedFileURL)

        // 把 PDF 下移一位：scan.png 第一
        XCTAssertTrue(plan.moveDown(at: 0))
        XCTAssertEqual(plan.sources.map(\.displayName), ["scan.png", "five.pdf", "photo.jpg"])
        XCTAssertFalse(plan.moveUp(at: 0))
        XCTAssertFalse(plan.moveDown(at: 2))
        refs = plan.makePageRefs()
        XCTAssertEqual(refs[0].source, png.standardizedFileURL)
        XCTAssertEqual(refs[1].source, pdf.standardizedFileURL)
        XCTAssertEqual(refs[6].source, jpg.standardizedFileURL)

        // 删除中间的 5 页 PDF → 剩 2 个文件 2 页
        plan.remove(at: IndexSet(integer: 1))
        XCTAssertEqual(plan.sources.map(\.displayName), ["scan.png", "photo.jpg"])
        XCTAssertEqual(plan.totalPages, 2)
        XCTAssertEqual(plan.makePageRefs().count, 2)
        XCTAssertEqual(plan.summaryText, "2 个文件 · 共 2 页")

        plan.removeAll()
        XCTAssertFalse(plan.canPrint)
        XCTAssertTrue(plan.makePageRefs().isEmpty)
        XCTAssertEqual(plan.summaryText, "尚未添加可打印的文件")
    }

    // MARK: - 用例 4：合并到临时 PDF 后页数与顺序正确

    func testComposePlanToTemporaryPDFKeepsOrder() throws {
        let pdf = tmp.appendingPathComponent("five.pdf")
        let png = tmp.appendingPathComponent("scan.png")
        try Self.makePDF(pdf, pages: 5)
        try Self.makeImage(png, type: .png)

        let plan = BatchPrintPlan.inspect(urls: [pdf, png])
        let out = BatchPrintPlan.makeTemporaryOutputURL()
        defer { try? FileManager.default.removeItem(at: out) }
        XCTAssertTrue(out.lastPathComponent.hasPrefix("gerbee-batchprint-"))
        XCTAssertEqual(out.pathExtension, "pdf")

        try PDFDocumentService.compose(pages: plan.makePageRefs(), options: MergeOptions(outputURL: out))
        let merged = try PDFDocumentService.open(url: out)
        XCTAssertEqual(merged.pageCount, 6)

        // PDF 页文本顺序 1..5；第 6 页为图片（无文本）
        for i in 0..<5 {
            XCTAssertTrue((merged.page(at: i)?.string ?? "").contains("Gerbee batch page \(i + 1)"),
                          "第 \(i + 1) 页应来自五页 PDF 的第 \(i + 1) 页")
        }
        XCTAssertFalse((merged.page(at: 5)?.string ?? "").contains("Gerbee batch page"))
    }

    // MARK: - 用例 5：加密 PDF 无密码标错、带密码成功；损坏 PDF 标错

    func testEncryptedAndCorruptSourcesAreHandled() throws {
        let plain = tmp.appendingPathComponent("plain.pdf")
        try Self.makePDF(plain, pages: 2)
        let enc = tmp.appendingPathComponent("locked.pdf")
        try DocumentEnhancement.encrypt(url: plain, userPassword: "secret", ownerPassword: "owner", outputURL: enc)

        let noPw = BatchPrintPlan.inspectSource(url: enc)
        XCTAssertFalse(noPw.isValid)
        XCTAssertTrue(noPw.needsPassword)
        XCTAssertNotNil(noPw.errorMessage)
        XCTAssertEqual(noPw.pageCount, 0)

        let wrongPw = BatchPrintPlan.inspectSource(url: enc, password: "wrong")
        XCTAssertFalse(wrongPw.isValid)
        XCTAssertTrue(wrongPw.needsPassword)

        let good = BatchPrintPlan.inspectSource(url: enc, password: "secret")
        XCTAssertTrue(good.isValid)
        XCTAssertEqual(good.pageCount, 2)
        XCTAssertEqual(good.password, "secret")

        // 混合加密/未加密文档：按 refs 携带各自密码可合并
        let plan = BatchPrintPlan(sources: [noPw, BatchPrintPlan.inspectSource(url: plain), good])
        XCTAssertEqual(plan.validFileCount, 2)
        XCTAssertEqual(plan.totalPages, 4)
        let refs = plan.makePageRefs()
        XCTAssertEqual(refs.count, 4)
        XCTAssertTrue(refs.suffix(2).allSatisfy { $0.password == "secret" })
        let out = BatchPrintPlan.makeTemporaryOutputURL()
        defer { try? FileManager.default.removeItem(at: out) }
        try PDFDocumentService.compose(pages: refs, options: MergeOptions(outputURL: out))
        XCTAssertEqual(try PDFDocumentService.summary(url: out).pageCount, 4)

        // 损坏 PDF
        let broken = tmp.appendingPathComponent("broken.pdf")
        try Data("not a real pdf".utf8).write(to: broken)
        let brokenSource = BatchPrintPlan.inspectSource(url: broken)
        XCTAssertFalse(brokenSource.isValid)
        XCTAssertFalse(brokenSource.needsPassword)
        XCTAssertNotNil(brokenSource.errorMessage)

        // 全失败/空计划不可打印
        XCTAssertFalse(BatchPrintPlan(sources: [brokenSource, noPw]).canPrint)
        XCTAssertFalse(BatchPrintPlan().canPrint)
        XCTAssertFalse(BatchPrintPlan.inspect(urls: []).canPrint)
    }

    // MARK: - 用例 6：空文件与非图片文件处理

    func testUnsupportedAndEmptyFiles() throws {
        let txt = tmp.appendingPathComponent("readme.txt")
        try "text".write(to: txt, atomically: true, encoding: .utf8)
        let collected = BatchPrintPlan.collect(urls: [txt])
        XCTAssertTrue(collected.urls.isEmpty)
        XCTAssertEqual(collected.skipped, ["readme.txt"])

        let unsupported = BatchPrintPlan.inspectSource(url: txt)
        XCTAssertFalse(unsupported.isValid)
        XCTAssertNotNil(unsupported.errorMessage)

        let badImage = tmp.appendingPathComponent("broken.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: badImage)
        let badImageSource = BatchPrintPlan.inspectSource(url: badImage)
        XCTAssertFalse(badImageSource.isValid)
        XCTAssertTrue(badImageSource.isImage)
        XCTAssertNotNil(badImageSource.errorMessage)
    }
}
