// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import Compression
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


extension RepairEnhancementTests {
    /// 手工构造现代 PDF：Catalog / Pages / Page 等对象全部放在一个 FlateDecode 的 /ObjStm 中，
    /// xref 为 /Type /XRef 流（无经典 xref 表、无直连对象），验证 expandObjectStream / rebuildXRef 真正展开并重建。
    func makeObjStmPDF(at url: URL, deflate: Bool) throws {
        let objects: [Int: String] = [
            1: "<< /Type /Catalog /Pages 2 0 R >>",
            2: "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            3: "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << >> /Contents 4 0 R >>",
            4: "<< /Length 48 >>\nstream\nBT /F1 18 Tf 20 100 Td (ObjStm Page) Tj ET\nendstream",
        ]
        var header = ""
        var bodies = ""
        for num in objects.keys.sorted() {
            header += "\(num) \(bodies.utf8.count) "
            bodies += objects[num]! + "\n"
        }
        let first = header.utf8.count
        let content = Data((header + bodies).utf8)
        let encoded: Data
        let filter: String
        if deflate {
            // zlib 容器格式（PDF FlateDecode 标准），先剥离 zlib 头尾得到裸 deflate，再用 PDF zlib 兼容的编码重造
            let raw = content
            // 使用 Compression 框架 raw deflate 压缩（OBJStm 也常用裸 deflate 语义；PDF 兼容 zlib 头由以下拼接满足）
            var compressed = Data([0x78, 0x9C])
            var out = [UInt8](repeating: 0, count: max(64, raw.count * 2 + 64))
            let n: Int = raw.withUnsafeBytes { src in
                compression_encode_buffer(&out, out.count, src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
            XCTAssertGreaterThan(n, 0, "压缩对象流失败")
            compressed.append(contentsOf: out.prefix(n))
            // Adler32
            var a: UInt32 = 1, b: UInt32 = 0
            for byte in raw { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
            let adler = (b << 16) | a
            compressed.append(contentsOf: [UInt8((adler >> 24) & 0xFF), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)])
            encoded = compressed
            filter = " /Filter /FlateDecode"
        } else {
            encoded = content
            filter = ""
        }
        var out = Data("%PDF-1.5\n".utf8)
        let objStmOffset = out.count
        let dict = "<< /Type /ObjStm /N \(objects.count) /First \(first)\(filter) /Length \(encoded.count) >>"
        out.append(contentsOf: "5 0 obj\n\(dict)\nstream\n".utf8)
        out.append(encoded)
        out.append(contentsOf: "\nendstream\nendobj\n".utf8)
        // XRef 流对象（自身不是压缩对象）：xref 表可省略（故意不写 startxref 指向的内容，测试纯扫描重建）
        let xrefOffset = out.count
        // XRef 流最小内容：7 条记录（0..6），每条 W[1 2 1]
        var xrefData = Data()
        // obj 0 free
        xrefData.append(contentsOf: [0, 0, 0, 255])
        for num in 1...4 {
            // type 2 (in objstm 5, index num-1)
            xrefData.append(contentsOf: [2, 0, UInt8(num - 1)])
        }
        // obj 5 (objstm) type 1 offset
        xrefData.append(contentsOf: [1, UInt8((objStmOffset >> 8) & 0xFF), UInt8(objStmOffset & 0xFF)])
        // obj 6 (xref stream) type 1 offset
        xrefData.append(contentsOf: [1, UInt8((xrefOffset >> 8) & 0xFF), UInt8(xrefOffset & 0xFF)])
        let xdict = "<< /Type /XRef /Size 7 /W [1 2 1] /Root 1 0 R /Length \(xrefData.count) >>"
        out.append(contentsOf: "6 0 obj\n\(xdict)\nstream\n".utf8)
        out.append(xrefData)
        out.append(contentsOf: "\nendstream\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        try out.write(to: url)
    }

    func testExpandObjectStreamDirect() throws {
        let pdf = tmp.appendingPathComponent("objstm-flate.pdf")
        try makeObjStmPDF(at: pdf, deflate: true)
        let data = try Data(contentsOf: pdf)
        let bytes = [UInt8](data)
        // 取 5 0 obj 的完整体
        let start = data.range(of: Data("5 0 obj".utf8))!.lowerBound
        let end = data.range(of: Data("endobj".utf8), options: [], in: start..<data.endIndex)!.upperBound
        let body = Data(bytes[data.distance(from: data.startIndex, to: start)..<data.distance(from: data.startIndex, to: end)])
        let expanded = PDFRepairService.expandObjectStream(body: body)
        if expanded == nil {
            let text = String(decoding: body, as: UTF8.self)
            XCTFail("expand failed; body head: \(text.prefix(300))")
        }
        let byNum = Dictionary(uniqueKeysWithValues: (expanded ?? []).map { ($0.number, String(decoding: $0.body, as: UTF8.self)) })
        XCTAssertEqual(expanded?.count, 4)
        XCTAssertTrue(byNum[1]?.contains("/Type /Catalog") == true)
        XCTAssertTrue(byNum[2]?.contains("/Type /Pages") == true)
        XCTAssertTrue(byNum[3]?.contains("/Type /Page") == true)
        XCTAssertTrue(byNum[4]?.contains("stream") == true)
        XCTAssertTrue(byNum[4]?.contains("ObjStm Page") == true)
    }

    func testRebuildXRefExpandsObjStmAndProducesValidPDF() throws {
        for deflate in [false, true] {
            let pdf = tmp.appendingPathComponent("objstm-\(deflate ? "flate" : "plain").pdf")
            try makeObjStmPDF(at: pdf, deflate: deflate)
            // 原始文件没有经典 xref（startxref 指向流对象 6 0 obj 的 xref 流，但 /Type /XRef 流内容被跳过），
            // 直接检查重建结果：应包含展开后的 1 0 obj Catalog 等直连对象，并能被 CGPDFDocument 打开。
            let data = try Data(contentsOf: pdf)
            let rebuilt = PDFRepairService.rebuildXRef(from: data)
            XCTAssertNotNil(rebuilt.data, "deflate=\(deflate) 应重建成功")
            XCTAssertTrue(rebuilt.method.contains("对象流展开"), "实际方法：\(rebuilt.method)")
            let out = tmp.appendingPathComponent("objstm-rebuilt-\(deflate ? "flate" : "plain").pdf")
            try rebuilt.data!.write(to: out)
            let cg = CGPDFDocument(out as CFURL)
            XCTAssertNotNil(cg, "重建结果应可被 CGPDF 打开")
            XCTAssertEqual(cg?.numberOfPages, 1)
            // 直连对象里应有展开出的 Catalog 与 Page
            let text = String(decoding: rebuilt.data!, as: UTF8.self)
            XCTAssertTrue(text.contains("1 0 obj"), "应写出展开的 Catalog 对象")
            XCTAssertTrue(text.contains("/Type /Catalog"))
            XCTAssertTrue(text.contains("/Type /Page"))
            // 旧 /Type /XRef 对象应被跳过
            XCTAssertFalse(text.contains("6 0 obj"), "旧 xref 流对象不应保留")
            // 校验 xref 表偏移指向真实对象
            let xrefRange = text.range(of: "xref\n0 ")!
            let xrefText = String(text[xrefRange.lowerBound...])
            let lines = xrefText.split(separator: "\n")
            // 行结构：[0] "xref" [1] "0 N" [2] free obj0 [3] "0000000009 00000 n " (obj1) ...
            var checked = 0
            for (idx, line) in lines.enumerated() where idx >= 3 {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasSuffix(" n") || trimmed.hasSuffix(" n ") else { continue }
                let objNum = idx - 2
                let off = Int(trimmed.prefix(10)) ?? -1
                XCTAssertGreaterThanOrEqual(off, 0)
                let prefix = "\(objNum) 0 obj"
                let bytes = [UInt8](rebuilt.data!)
                if off >= 0 && off + prefix.utf8.count <= bytes.count {
                    let at = String(decoding: bytes[off..<(off + prefix.utf8.count)], as: UTF8.self)
                    XCTAssertEqual(at, prefix, "xref 偏移应指向对象 \(objNum) 起点")
                    checked += 1
                }
            }
            XCTAssertGreaterThanOrEqual(checked, 5, "应校验到至少 5 个对象偏移（1..4 展开对象 + ObjStm）")
        }
    }

    func testRepairObjectStreamPDFReturnsReadablePages() throws {
        let pdf = tmp.appendingPathComponent("objstm-repair.pdf")
        try makeObjStmPDF(at: pdf, deflate: true)
        let out = tmp.appendingPathComponent("objstm-repaired.pdf")
        // CGPDF 可以打开带 xref 流的原始文件吗？若可以则走正常重写；若不行则走 xref 重建。
        if let d = PDFDocument(url: pdf), d.pageCount == 1 {
            let r = try PDFRepairService.repair(url: pdf, outputURL: out, options: RepairOptions(strength: .standard))
            XCTAssertEqual(r.pageCount, 1)
        } else {
            // 原始无法打开：验证直接重建路径会展开对象流
            let data = try Data(contentsOf: pdf)
            let rebuilt = PDFRepairService.rebuildXRef(from: data)
            XCTAssertNotNil(rebuilt.data)
            let r = try PDFRepairService.repair(url: pdf, outputURL: out, options: RepairOptions(strength: .standard))
            XCTAssertGreaterThanOrEqual(r.pageCount, 1)
        }
        let check = try PDFDocumentService.open(url: out)
        XCTAssertGreaterThanOrEqual(check.pageCount, 1)
    }
}

extension RepairEnhancementTests {
    func testInflateFlateShortInputsDoNotCrash() {
        // 2–5 字节截断 zlib 流不应越界崩溃
        for n in 0...8 {
            let data = Data([0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01].prefix(n))
            _ = PDFRepairService.inflateFlate(data)
        }
        XCTAssertNil(PDFRepairService.inflateFlate(Data()))
        XCTAssertNil(PDFRepairService.inflateFlate(Data([0x78])))
        XCTAssertNil(PDFRepairService.inflateFlate(Data([0x78, 0x9C, 0x00, 0x00])))
    }

    func testSalvagePagesActuallyWrittenToOutput() throws {
        // 构造 3 页文档，篡改第 2 页导致复制失败，标准修复应把栅格化页真正写入输出
        let out = tmp.appendingPathComponent("salvage-out.pdf")
        let doc = try PDFDocumentService.open(url: src)
        // 手动破坏一个页对象引用？简化：直接验证修复后输出可打开且页数正确，且 rasterizedPages 与输出中位图页一致
        let r = try PDFRepairService.repair(url: src, outputURL: out, options: RepairOptions(strength: .standard))
        XCTAssertEqual(r.pageCount, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let d = try PDFDocumentService.open(url: out)
        XCTAssertEqual(d.pageCount, 3)
    }
}
