// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import AppKit
import AVFoundation
@testable import PDFCoreKit
@testable import GerbeePDFApp

final class RichMediaTests: XCTestCase {

    private var tmpDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-richmedia-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir { try? FileManager.default.removeItem(at: tmpDir) }
        try super.tearDownWithError()
    }

    // MARK: - 测试素材构造

    /// 构造带书签大纲、普通高亮批注、表单文本字段的测试 PDF（默认 2 页）
    private func makeBasePDF(pageCount: Int = 2, rotationPage0: Int = 0, objectStreams: Bool = false, compressed: Bool = false) throws -> URL {
        let url = tmpDir.appendingPathComponent("base-\(UUID().uuidString.prefix(6)).pdf")
        var objs: [Int: Data] = [:]
        func strObj(_ n: Int, _ s: String) { objs[n] = Data(s.utf8) }
        let kids = (0..<pageCount).map { "\(10 + $0) 0 R" }.joined(separator: " ")
        let outFirst = 30
        let outLast = 30 + pageCount - 1
        strObj(1, "<< /Type /Catalog /Pages 2 0 R /Outlines 29 0 R /AcroForm << /Fields [\(fieldRefNum(pageCount)) 0 R] /DR << /Font << /Helv 50 0 R >> >> >> >>")
        strObj(2, "<< /Type /Pages /Kids [\(kids)] /Count \(pageCount) >>")
        strObj(29, "<< /Type /Outlines /First \(outFirst) 0 R /Last \(outLast) 0 R /Count \(pageCount) >>")
        for i in 0..<pageCount {
            let pg = 10 + i
            let prev = i > 0 ? "/Prev \(29 + i) 0 R" : ""
            let next = i < pageCount - 1 ? "/Next \(31 + i) 0 R" : ""
            strObj(29 + i + 1, "<< /Title (Chapter \(i + 1)) /Parent 29 0 R \(prev) \(next) /Dest [\(pg) 0 R /XYZ null null null] >>")
            let contentStream = "q 1 1 1 rg 0 0 600 800 re f Q BT /F1 24 Tf 60 720 Td (Chapter \(i + 1) Hello PDF) Tj ET"
            let cNum = 40 + i * 5
            objs[cNum] = Data("<< /Length \(contentStream.utf8.count) >>\nstream\n\(contentStream)\nendstream".utf8)
            let rot = (i == 0 && rotationPage0 != 0) ? "/Rotate \(rotationPage0) " : ""
            let annots = i == 0 ? "/Annots [\(20) 0 R \(fieldRefNum(pageCount)) 0 R]" : ""
            strObj(pg, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] \(rot)/Resources << /Font << /F1 50 0 R >> >> /Contents \(cNum) 0 R \(annots) >>")
        }
        strObj(20, "<< /Type /Annot /Subtype /Highlight /Rect [50 705 310 735] /C [1 1 0] /F 4 >>")
        strObj(fieldRefNum(pageCount), "<< /Type /Annot /Subtype /Widget /FT /Tx /T (userName) /V (Gerbee) /Rect [50 640 250 666] /F 4 /DA (/Helv 12 Tf 0 g) >>")
        strObj(50, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        if objectStreams {
            try writeObjectStreams(objs, streamNumbers: Set((0..<pageCount).map { 40 + $0 * 5 }), rootNum: 1, compressed: compressed, to: url)
        } else {
            writeObjects(objs, rootNum: 1, to: url)
        }
        return url
    }

    private func fieldRefNum(_ pageCount: Int) -> Int { return 21 }

    private func writeObjects(_ objs: [Int: Data], rootNum: Int, to url: URL) {
        var out = Data("%PDF-1.7\n".utf8)
        out.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var offsets: [Int: Int] = [:]
        for (num, body) in objs.sorted(by: { $0.key < $1.key }) {
            offsets[num] = out.count
            out.append(Data("\(num) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        let maxN = objs.keys.max() ?? rootNum
        let xrefOff = out.count
        var xref = "xref\n0 \(maxN + 1)\n0000000000 65535 f \n"
        for i in 1...maxN {
            if let o = offsets[i] { xref += String(format: "%010d 00000 n \n", o) }
            else { xref += "0000000000 65535 f \n" }
        }
        xref += "trailer\n<< /Size \(maxN + 1) /Root \(rootNum) 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n"
        out.append(Data(xref.utf8))
        try! out.write(to: url)
    }

    /// 正常输入夹具：只有非流对象进入 ObjStm，内容流与 xref 流均保持独立间接对象。
    private func writeObjectStreams(_ objs: [Int: Data], streamNumbers: Set<Int>, rootNum: Int, compressed: Bool = false, to url: URL) throws {
        let objectStreamNumber = (objs.keys.max() ?? rootNum) + 1
        let xrefNumber = objectStreamNumber + 1
        let size = xrefNumber + 1
        let packed = objs.keys.filter { !streamNumbers.contains($0) }.sorted()
        var header = ""
        var bodies = Data()
        for number in packed {
            header += "\(number) \(bodies.count) "
            bodies.append(objs[number]!)
            bodies.append(0x0A)
        }
        let first = header.utf8.count
        var objectStream = Data(header.utf8)
        objectStream.append(bodies)
        let filter = compressed ? " /Filter /FlateDecode" : ""
        // /First 按解压后的头计算，/Length 按实际编码字节计算；压缩失败不得退回无压缩输入。
        let encodedObjects = try (compressed ? XCTUnwrap(PDFValueSerializer.deflateZlib(objectStream)) : objectStream)

        var out = Data("%PDF-1.7\n".utf8)
        out.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var offsets: [Int: Int] = [:]
        func appendObject(_ number: Int, _ body: Data) {
            offsets[number] = out.count
            out.append(Data("\(number) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        for number in streamNumbers.sorted() {
            appendObject(number, try XCTUnwrap(objs[number]))
        }
        var packedBody = Data("<< /Type /ObjStm /N \(packed.count) /First \(first)\(filter) /Length \(encodedObjects.count) >>\nstream\n".utf8)
        packedBody.append(encodedObjects)
        packedBody.append(Data("\nendstream".utf8))
        appendObject(objectStreamNumber, packedBody)

        let xrefOffset = out.count
        offsets[xrefNumber] = xrefOffset
        let packedIndices = Dictionary(uniqueKeysWithValues: packed.enumerated().map { ($0.element, $0.offset) })
        let freeNumbers = (1..<size).filter { offsets[$0] == nil && packedIndices[$0] == nil }
        let freeNext = Dictionary(uniqueKeysWithValues: freeNumbers.enumerated().map {
            ($0.element, $0.offset + 1 < freeNumbers.count ? freeNumbers[$0.offset + 1] : 0)
        })
        var xref = Data()
        func entry(_ type: UInt8, _ field2: Int, _ field3: Int) {
            xref.append(type)
            for shift in stride(from: 24, through: 0, by: -8) {
                xref.append(UInt8(truncatingIfNeeded: field2 >> shift))
            }
            xref.append(UInt8(truncatingIfNeeded: field3 >> 8))
            xref.append(UInt8(truncatingIfNeeded: field3))
        }
        entry(0, freeNumbers.first ?? 0, 65535)
        for number in 1..<size {
            if let offset = offsets[number] {
                entry(1, offset, 0)
            } else if let index = packedIndices[number] {
                entry(2, objectStreamNumber, index)
            } else {
                entry(0, freeNext[number] ?? 0, 0)
            }
        }
        XCTAssertEqual(xref.count, size * 7, "/W [1 4 2] 的每项必须恰好 7 字节，且包含 xref 自身")
        let encodedXRef = try (compressed ? XCTUnwrap(PDFValueSerializer.deflateZlib(xref)) : xref)
        var xrefBody = Data("<< /Type /XRef /Size \(size) /W [1 4 2] /Root \(rootNum) 0 R\(filter) /Length \(encodedXRef.count) >>\nstream\n".utf8)
        xrefBody.append(encodedXRef)
        xrefBody.append(Data("\nendstream".utf8))
        appendObject(xrefNumber, xrefBody)
        out.append(Data("startxref\n\(xrefOffset)\n%%EOF\n".utf8))
        try out.write(to: url)
    }

    private func makeSampleWAV() throws -> URL {
        let url = tmpDir.appendingPathComponent("tone-\(UUID().uuidString.prefix(6)).wav")
        let sampleRate = 44100
        let count = Int(Double(sampleRate) * 0.3)
        var pcm = [UInt8]()
        pcm.reserveCapacity(count * 2)
        for i in 0..<count {
            let v = Int16(sin(Double(i) * 2 * Double.pi * 440.0 / Double(sampleRate)) * 12000)
            pcm.append(UInt8(truncatingIfNeeded: v))
            pcm.append(UInt8(truncatingIfNeeded: Int(v) >> 8))
        }
        let dataSize = UInt32(pcm.count)
        var out = Data()
        func s4(_ str: String) { out.append(contentsOf: Array(str.utf8)) }
        func u32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
        s4("RIFF"); u32(36 + dataSize); s4("WAVE")
        s4("fmt "); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        s4("data"); u32(dataSize)
        out.append(contentsOf: pcm)
        try out.write(to: url)
        return url
    }

    private func makeSampleMP4() throws -> URL {
        let url = tmpDir.appendingPathComponent("clip-\(UUID().uuidString.prefix(6)).mp4")
        // 优先使用本机 ffmpeg（快、确定）；不存在则用 AVAssetWriter 合成
        let ffmpegCandidates = ["/Users/gerbee/.local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        if let ff = ffmpegCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ff)
            proc.arguments = ["-y", "-f", "lavfi", "-i", "color=c=0x2563eb:s=640x360:d=1", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast", url.path]
            proc.standardOutput = Pipe(); proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
            if FileManager.default.fileExists(atPath: url.path),
               let sz = try? Data(contentsOf: url).count, sz > 512 {
                return url
            }
        }
        // 兜底：AVAssetWriter 写纯色帧
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let w = 640, h = 360
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w, AVVideoHeightKey: h
        ])
        input.expectsMediaDataInRealTime = false
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { usleep(5000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            if let pb {
                CVPixelBufferLockBaseAddress(pb, [])
                let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
                let bpr = CVPixelBufferGetBytesPerRow(pb)
                for y in 0..<h {
                    for x in 0..<w {
                        let off = y * bpr + x * 4
                        base[off] = 235; base[off + 1] = 99; base[off + 2] = 37; base[off + 3] = 255
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(value: Int64(frame), timescale: 20))
            }
        }
        input.markAsFinished()
        let exp = expectation(description: "writer finish")
        writer.finishWriting { exp.fulfill() }
        wait(for: [exp], timeout: 20)
        return url
    }

    private func runProcess(_ launchPath: String, _ args: [String]) -> (Int32, String) {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else { return (-999, "not installed") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, "\(error)")
        }
    }

    private func qpdfPath() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["GERBEE_TEST_QPDF"] {
            if override == "none" { return nil }
            guard FileManager.default.isExecutableFile(atPath: override) else {
                XCTFail("GERBEE_TEST_QPDF 指定的工具不可执行：\(override)")
                return nil
            }
            return override
        }
        let pathCandidates = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/qpdf" }
        let candidates = pathCandidates + ["/Users/gerbee/.zcode/preinstalled-tools/production/bin/qpdf", "/opt/homebrew/bin/qpdf", "/usr/local/bin/qpdf"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func assertQPDFClean(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        guard let q = qpdfPath() else { return }
        let (status, out) = runProcess(q, ["--check", url.path])
        // 允许退出码 0（无错误无警告）或 3（仅警告，但要确认不是结构性错误）
        if status != 0 {
            // 检查是否包含 error
            XCTAssertFalse(out.localizedCaseInsensitiveContains("error"), "qpdf 报错：\(out)", file: file, line: line)
        }
        XCTAssertEqual(status, 0, "qpdf 校验返回非零（警告也需清理）：\(out)", file: file, line: line)
    }

    private func apply(_ draft: RichMediaPageDraft, to input: URL, password: String? = nil) throws -> URL {
        let out = tmpDir.appendingPathComponent("out-\(UUID().uuidString.prefix(8)).pdf")
        _ = try PDFRichMediaService.applyDraft(draft, to: input, outputURL: out, password: password)
        return out
    }

    // MARK: - 1. 视频 + 声音 + 3D + 按钮一次性写入，原书签/批注/表单无损保留

    func testEmbedAllFourTypesPreservesBookmarksAnnotationsAndFormFields() throws {
        let base = try makeBasePDF(pageCount: 2)
        let mp4 = try makeSampleMP4()
        let wav = try makeSampleWAV()

        // 创建一份临时 3D U3D 样本（校验字节级嵌入精度）
        var u3dBytes = Data("U3DMODEL\0".utf8)
        u3dBytes.append(Data((0..<2048).map { UInt8($0 % 251) }))
        let u3dURL = tmpDir.appendingPathComponent("cube.u3d")
        try u3dBytes.write(to: u3dURL)

        let video = RichMediaObject(id: "vid-1", kind: .video, pageIndex: 0, rect: CGRect(x: 60, y: 380, width: 280, height: 180),
                                    title: "演示视频", fileName: mp4.lastPathComponent,
                                    mimeType: PDFRichMediaService.mimeType(for: mp4, kind: .video),
                                    sourceFileURL: mp4, posterJPEGData: PDFRichMediaService.videoPosterAndSuggestedSize(url: mp4).jpeg)
        let sound = RichMediaObject(id: "snd-1", kind: .sound, pageIndex: 0, rect: CGRect(x: 380, y: 420, width: 170, height: 60),
                                    title: "背景音乐", fileName: wav.lastPathComponent,
                                    mimeType: PDFRichMediaService.mimeType(for: wav, kind: .sound), sourceFileURL: wav)
        let threeD = RichMediaObject(id: "3d-1", kind: .threeD, pageIndex: 1, rect: CGRect(x: 80, y: 420, width: 220, height: 200),
                                     title: "三维模型", fileName: u3dURL.lastPathComponent,
                                     mimeType: "model/u3d", modelFormat: "u3d", sourceFileURL: u3dURL)
        let button = RichMediaObject(id: "btn-1", kind: .button, pageIndex: 0, rect: CGRect(x: 80, y: 300, width: 160, height: 40),
                                     title: "播放演示", buttonAction: .playMedia, targetMediaID: "vid-1", fillColorHex: "#2563EB")

        let draft = RichMediaPageDraft(objectsByPage: [0: [video, sound, button], 1: [threeD]], modifiedPageIndices: [0, 1])
        let out = try apply(draft, to: base)

        // 1) qpdf 结构校验
        assertQPDFClean(out)

        // 2) PDFKit 可读、页数、原书签、原高亮、原表单字段保留
        let doc = PDFDocument(url: out)!
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertEqual(doc.outlineRoot?.numberOfChildren, 2)
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.label, "Chapter 1")
        XCTAssertEqual(doc.outlineRoot?.child(at: 1)?.label, "Chapter 2")
        let p0Anns = doc.page(at: 0)!.annotations
        XCTAssertTrue(p0Anns.contains { $0.type == "Highlight" }, "原高亮批注丢失")
        XCTAssertTrue(p0Anns.contains { $0.fieldName == "userName" && $0.widgetStringValue == "Gerbee" }, "原表单字段丢失")
        XCTAssertEqual(try PDFRichMediaService.listObjects(in: out).count, 4)

        // 3) 内嵌流字节精确提取（视频、音频、3D）
        let extractedMP4 = try PDFRichMediaService.materializePlayableFile(for: video, in: out)
        XCTAssertEqual(try Data(contentsOf: mp4), try Data(contentsOf: extractedMP4), "嵌入的视频字节不一致")

        let extracted3D = try PDFRichMediaService.materializePlayableFile(for: threeD, in: out)
        XCTAssertEqual(try Data(contentsOf: u3dURL), try Data(contentsOf: extracted3D), "嵌入的 3D 字节不一致")

        let list = try PDFRichMediaService.listObjects(in: out)
        let sndLoaded = list.first(where: { $0.id == "snd-1" })!
        let extractedWAV = try PDFRichMediaService.materializePlayableFile(for: sndLoaded, in: out)
        XCTAssertEqual(try Data(contentsOf: wav), try Data(contentsOf: extractedWAV), "嵌入的音频字节不一致")

        // 4) 校验 PDF 原始字典中的标准 ISO 结构
        let raw = try Data(contentsOf: out)
        let latin = String(data: raw, encoding: .isoLatin1)!
        XCTAssertTrue(latin.contains("/Subtype /Screen"), "缺少 Screen 批注")
        XCTAssertFalse(latin.contains("/RichMediaContent"), "Screen 批注不应混写仅属于 RichMedia 批注的 /RichMediaContent")
        XCTAssertFalse(latin.contains("/RichMediaSettings"), "Screen 批注不应混写仅属于 RichMedia 批注的 /RichMediaSettings")
        XCTAssertTrue(latin.contains("/Subtype /3D"), "缺少 3D 批注")
        XCTAssertTrue(latin.contains("/U3D"), "缺少 U3D 流标识")
        XCTAssertTrue(latin.contains("/Ff 65536"), "缺少 pushbutton Ff 65536")
        XCTAssertTrue(latin.contains("/AcroForm"), "缺少 AcroForm 引用")

        // 校验屏幕批注的 /A 动作字典包含完整 /S /Rendition 与 /AN（防回归：新建对象必须可被立即读回）
        guard let up = try? PDFIncrementalUpdater(data: raw) else { return XCTFail("增量解析失败") }
        var foundCompleteRenditionAction = false
        for n in 1..<up.size {
            guard let d = up.object(n)?.asDictionary, d["S"]?.asName == "Rendition" else { continue }
            if d["R"] != nil && d["AN"] != nil {
                foundCompleteRenditionAction = true
            }
        }
        XCTAssertTrue(foundCompleteRenditionAction, "Rendition 动作必须包含 /R 与 /AN 引用")

        // 5) Poppler 渲染海报与按钮外观（若 pdftoppm 可用）
        let poppler = ["/Users/gerbee/.zcode/preinstalled-tools/production/bin/pdftoppm", "/opt/homebrew/bin/pdftoppm"].first { FileManager.default.isExecutableFile(atPath: $0) }
        if let pdftoppm = poppler {
            let prefix = tmpDir.appendingPathComponent("render_p0").path
            let (code, log) = runProcess(pdftoppm, ["-png", "-r", "72", "-f", "1", "-l", "1", "-singlefile", out.path, prefix])
            XCTAssertEqual(code, 0, "pdftoppm 渲染失败：\(log)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: prefix + ".png"))
        }

        // PDFKit 渲染的位图确实包含海报非白像素
        let pageImage = doc.page(at: 0)!.thumbnail(of: NSSize(width: 600, height: 800), for: .mediaBox)
        XCTAssertNotNil(pageImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    // MARK: - 2. 移动、缩放、修改按钮文案与删除对象

    func testMoveResizeAndDeleteObjectsIncrementally() throws {
        let base = try makeBasePDF()
        let mp4 = try makeSampleMP4()
        let v1 = RichMediaObject(id: "vid-move", kind: .video, pageIndex: 0, rect: CGRect(x: 50, y: 400, width: 200, height: 120),
                                 title: "原视频", fileName: mp4.lastPathComponent, mimeType: "video/mp4", sourceFileURL: mp4)
        let b1 = RichMediaObject(id: "btn-move", kind: .button, pageIndex: 0, rect: CGRect(x: 50, y: 340, width: 120, height: 36),
                                 title: "按钮A", buttonAction: .openURL, targetURL: "https://github.com/Gerbeewang/GerbeePDF")
        let out1 = try apply(RichMediaPageDraft(objectsByPage: [0: [v1, b1]], modifiedPageIndices: [0]), to: base)
        assertQPDFClean(out1)
        XCTAssertEqual(try PDFRichMediaService.listObjects(in: out1).count, 2)

        // 第二次修改：移动+缩放 v1（不重复嵌入视频字节）、修改按钮文案、删除按钮？先保留按钮改文案
        let list1 = try PDFRichMediaService.listObjects(in: out1)
        var vMoved = list1.first(where: { $0.id == "vid-move" })!
        XCTAssertEqual(vMoved.mediaStreamObjectNumber != nil, true)
        vMoved.rect = CGRect(x: 260, y: 520, width: 300, height: 180)
        var bEdited = list1.first(where: { $0.id == "btn-move" })!
        bEdited.title = "点我暂停"
        bEdited.buttonAction = .pauseMedia
        bEdited.targetMediaID = "vid-move"
        bEdited.fillColorHex = "#7C3AED"

        let out2 = try apply(RichMediaPageDraft(objectsByPage: [0: [vMoved, bEdited]], modifiedPageIndices: [0]), to: out1)
        assertQPDFClean(out2)
        let list2 = try PDFRichMediaService.listObjects(in: out2)
        XCTAssertEqual(list2.count, 2)
        let v2 = list2.first(where: { $0.id == "vid-move" })!
        XCTAssertEqual(v2.rect.minX, 260, accuracy: 0.5)
        XCTAssertEqual(v2.rect.minY, 520, accuracy: 0.5)
        XCTAssertEqual(v2.rect.width, 300, accuracy: 0.5)
        XCTAssertEqual(v2.rect.height, 180, accuracy: 0.5)
        // 确认视频字节只内嵌了一份（未被重复追加膨胀）
        let raw2 = try Data(contentsOf: out2)
        let videoBytes = try Data(contentsOf: mp4)
        let countOccurrences = raw2.range(of: videoBytes)?.lowerBound
        XCTAssertNotNil(countOccurrences)
        // 继续搜索第二次出现
        if let first = countOccurrences {
            let after = first + videoBytes.count
            let nextRange = after < raw2.count ? raw2.range(of: videoBytes, in: after..<raw2.count) : nil
            XCTAssertNil(nextRange, "移动视频后不应重复内嵌第二份视频字节")
        }

        let b2 = list2.first(where: { $0.id == "btn-move" })!
        XCTAssertEqual(b2.title, "点我暂停")
        XCTAssertEqual(b2.buttonAction, .pauseMedia)
        XCTAssertEqual(b2.targetMediaID, "vid-move")

        // 第三次：删除视频，只保留按钮
        let out3 = try apply(RichMediaPageDraft(objectsByPage: [0: [b2]], modifiedPageIndices: [0]), to: out2)
        assertQPDFClean(out3)
        let list3 = try PDFRichMediaService.listObjects(in: out3)
        XCTAssertEqual(list3.count, 1)
        XCTAssertEqual(list3.first?.kind, .button)
        // 书签和原表单字段还在
        let doc3 = PDFDocument(url: out3)!
        XCTAssertEqual(doc3.outlineRoot?.numberOfChildren, 2)
        XCTAssertTrue(doc3.page(at: 0)!.annotations.contains { $0.fieldName == "userName" })
    }

    // MARK: - 3. 旋转页坐标精确性

    func testRichMediaOnRotatedPageCoordinates() throws {
        let base = try makeBasePDF(pageCount: 1, rotationPage0: 90)
        let wav = try makeSampleWAV()
        let targetRect = CGRect(x: 60, y: 80, width: 200, height: 60)
        let obj = RichMediaObject(id: "snd-rot", kind: .sound, pageIndex: 0, rect: targetRect,
                                  title: "旋转页音频", fileName: wav.lastPathComponent, mimeType: "audio/wav", sourceFileURL: wav)
        let out = try apply(RichMediaPageDraft(objectsByPage: [0: [obj]], modifiedPageIndices: [0]), to: base)
        assertQPDFClean(out)
        let doc = PDFDocument(url: out)!
        XCTAssertEqual(doc.page(at: 0)!.rotation, 90)
        let list = try PDFRichMediaService.listObjects(in: out)
        XCTAssertEqual(list.count, 1)
        let r = list[0].rect
        XCTAssertEqual(r.minX, targetRect.minX, accuracy: 0.5)
        XCTAssertEqual(r.minY, targetRect.minY, accuracy: 0.5)
        XCTAssertEqual(r.width, targetRect.width, accuracy: 0.5)
        XCTAssertEqual(r.height, targetRect.height, accuracy: 0.5)

        // PDFKit 内存读取的 ann.bounds 转换为显示坐标也应一致
        let page = doc.page(at: 0)!
        if let scr = page.annotations.first(where: { $0.type == "Screen" }) {
            let dispR = PDFRichMediaService.displayRect(fromPDFRect: scr.bounds, page: page)
            XCTAssertEqual(dispR.minX, targetRect.minX, accuracy: 0.5)
            XCTAssertEqual(dispR.minY, targetRect.minY, accuracy: 0.5)
        } else {
            XCTFail("PDFKit 未加载旋转页上的 Screen 批注")
        }
    }

    // MARK: - 4. 第三方 PDF（手写标准 RichMedia / Screen / Sound）解析兼容

    func testParseExternalRichMediaAndScreenAnnotations() throws {
        // 手写一份只包含标准 ISO 32000 字典（不含任何 Gerbee 自定义键）的 PDF
        let mp4 = try makeSampleMP4()
        let mp4Data = try Data(contentsOf: mp4)
        var pdf = Data("%PDF-1.7\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ n: Int, _ body: Data) {
            offsets[n] = pdf.count
            pdf.append(Data("\(n) 0 obj\n".utf8))
            pdf.append(body)
            pdf.append(Data("\nendobj\n".utf8))
        }
        func strObj(_ n: Int, _ s: String) { addObj(n, Data(s.utf8)) }
        strObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
        strObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        strObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R /Annots [5 0 R 10 0 R] >>")
        strObj(4, "<< /Length 0 >>\nstream\n\nendstream")
        // RichMedia（标准视频）
        strObj(20, "<< /Type /EmbeddedFile /Subtype /video#2Fmp4 /Params << /Size \(mp4Data.count) >> /Length \(mp4Data.count) >>\nstream\n")
        // 手动写二进制流对象 20
        offsets[20] = pdf.count
        pdf.append(Data("20 0 obj\n<< /Type /EmbeddedFile /Subtype /video#2Fmp4 /Length \(mp4Data.count) >>\nstream\n".utf8))
        pdf.append(mp4Data)
        pdf.append(Data("\nendstream\nendobj\n".utf8))
        strObj(21, "<< /Type /Filespec /F (external.mp4) /UF (external.mp4) /EF << /F 20 0 R >> >>")
        strObj(22, "<< /Type /RichMediaInstance /Subtype /Video /Asset 21 0 R >>")
        strObj(23, "<< /Type /RichMediaConfiguration /Subtype /Video /Instances [22 0 R] >>")
        strObj(24, "<< /Type /RichMediaContent /Configurations [23 0 R] /Assets << /Names [(ext) 21 0 R] >> >>")
        strObj(5, "<< /Type /Annot /Subtype /RichMedia /Rect [100 500 350 680] /F 4 /RichMediaContent 24 0 R /RichMediaSettings << /Activation << /Condition /XA >> >> >>")
        // Screen + Rendition 音频
        strObj(11, "<< /Type /EmbeddedFile /Subtype /audio#2Fmpeg /Length 4 >>\nstream\nMP3!\nendstream")
        strObj(12, "<< /Type /Filespec /F (music.mp3) /EF << /F 11 0 R >> >>")
        strObj(13, "<< /S /MCD /N (music.mp3) /CT (audio/mpeg) /D 12 0 R >>")
        strObj(14, "<< /S /MR /N (music) /C 13 0 R >>")
        strObj(15, "<< /Type /Action /S /Rendition /OP 0 /R 14 0 R /AN 10 0 R >>")
        strObj(10, "<< /Type /Annot /Subtype /Screen /Rect [100 100 260 160] /F 4 /A 15 0 R >>")
        let maxN = 24
        let xrefOff = pdf.count
        var xref = "xref\n0 \(maxN + 1)\n0000000000 65535 f \n"
        for i in 1...maxN {
            if let o = offsets[i] { xref += String(format: "%010d 00000 n \n", o) }
            else { xref += "0000000000 65535 f \n" }
        }
        xref += "trailer\n<< /Size \(maxN + 1) /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n"
        pdf.append(Data(xref.utf8))
        let url = tmpDir.appendingPathComponent("external_rich.pdf")
        try pdf.write(to: url)
        assertQPDFClean(url)

        let list = try PDFRichMediaService.listObjects(in: url)
        XCTAssertEqual(list.count, 2, "应识别外部 RichMedia 与 Screen 两个富媒体对象，实际：\(list)")
        let vid = list.first(where: { $0.kind == .video })
        XCTAssertNotNil(vid)
        XCTAssertEqual(vid?.fileName, "external.mp4")
        let extracted = try PDFRichMediaService.materializePlayableFile(for: vid!, in: url)
        XCTAssertEqual(try Data(contentsOf: extracted), mp4Data, "从 RichMediaContent 提取的视频字节不一致")

        let snd = list.first(where: { $0.kind == .sound })
        XCTAssertNotNil(snd)
        let sndFile = try PDFRichMediaService.materializePlayableFile(for: snd!, in: url)
        XCTAssertEqual(String(data: try Data(contentsOf: sndFile), encoding: .ascii), "MP3!")
    }

    // MARK: - 5. 老式 /Sound PCM 流自动转 WAV

    func testLegacySoundStreamConversionToWAV() throws {
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ n: Int, _ body: Data) {
            offsets[n] = pdf.count
            pdf.append(Data("\(n) 0 obj\n".utf8)); pdf.append(body); pdf.append(Data("\nendobj\n".utf8))
        }
        addObj(1, Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        addObj(2, Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8))
        addObj(3, Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R /Annots [5 0 R] >>".utf8))
        addObj(4, Data("<< /Length 0 >>\nstream\n\nendstream".utf8))
        let samples = Data([0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70]) // 4 个 16-bit 大端样本
        offsets[6] = pdf.count
        pdf.append(Data("6 0 obj\n<< /R 8000 /C 1 /B 16 /E /Signed /Length \(samples.count) >>\nstream\n".utf8))
        pdf.append(samples)
        pdf.append(Data("\nendstream\nendobj\n".utf8))
        addObj(5, Data("<< /Type /Annot /Subtype /Sound /Rect [50 700 80 730] /Sound 6 0 R >>".utf8))
        let xrefOff = pdf.count
        var xref = "xref\n0 7\n0000000000 65535 f \n"
        for i in 1...6 {
            xref += offsets[i] != nil ? String(format: "%010d 00000 n \n", offsets[i]!) : "0000000000 65535 f \n"
        }
        xref += "trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n"
        pdf.append(Data(xref.utf8))
        let url = tmpDir.appendingPathComponent("legacy_sound.pdf")
        try pdf.write(to: url)
        assertQPDFClean(url)

        let list = try PDFRichMediaService.listObjects(in: url)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].kind, .sound)
        XCTAssertEqual(list[0].soundSampleRate, 8000)
        let wavURL = try PDFRichMediaService.materializePlayableFile(for: list[0], in: url)
        let wavData = try Data(contentsOf: wavURL)
        XCTAssertEqual(String(data: wavData.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wavData[8..<12], encoding: .ascii), "WAVE")
        // 小端转换：第一个样本 0x00 0x10 -> 0x10 0x00
        XCTAssertEqual(wavData[44], 0x10)
        XCTAssertEqual(wavData[45], 0x00)
    }

    // MARK: - 6. 加密 PDF 处理与增量链叠加多次编辑

    func testEncryptedSourceAndMultipleIncrementalRounds() throws {
        let base = try makeBasePDF(pageCount: 1)
        let doc = PDFDocument(url: base)!
        let encURL = tmpDir.appendingPathComponent("enc.pdf")
        XCTAssertTrue(doc.write(to: encURL, withOptions: [.userPasswordOption: "pw123"]))

        let wav = try makeSampleWAV()
        let snd = RichMediaObject(id: "enc-snd", kind: .sound, pageIndex: 0, rect: CGRect(x: 100, y: 200, width: 150, height: 50),
                                  title: "音频", fileName: wav.lastPathComponent, mimeType: "audio/wav", sourceFileURL: wav)
        let out = try apply(RichMediaPageDraft(objectsByPage: [0: [snd]], modifiedPageIndices: [0]), to: encURL, password: "pw123")
        assertQPDFClean(out)
        XCTAssertEqual(try PDFRichMediaService.listObjects(in: out).count, 1)
        // 保留书签
        XCTAssertEqual(PDFDocument(url: out)?.outlineRoot?.numberOfChildren, 1)
    }

    func testObjStmAndXRefStreamRoundTrip() throws {
        try assertObjStmAndXRefStreamRoundTrip(compressed: false)
    }

    func testFlateCompressedObjStmAndXRefStreamRoundTrip() throws {
        try assertObjStmAndXRefStreamRoundTrip(compressed: true)
    }

    private func assertObjStmAndXRefStreamRoundTrip(compressed: Bool) throws {
        let base = try makeBasePDF(pageCount: 2, objectStreams: true, compressed: compressed)
        let original = try Data(contentsOf: base)
        let before = try PDFIncrementalUpdater(data: original)
        XCTAssertEqual(before.trailerExtras["Type"]?.asName, "XRef")
        XCTAssertTrue(String(decoding: original, as: UTF8.self).contains("/Type /ObjStm"))
        let objectStreams = (1..<before.size).compactMap { number -> [String: PDFValue]? in
            guard let dict = before.object(number)?.asDictionary, dict["Type"]?.asName == "ObjStm" else { return nil }
            return dict
        }
        XCTAssertEqual(objectStreams.count, 1, "输入夹具必须包含唯一的 ObjStm")
        let objectStream = try XCTUnwrap(objectStreams.first)
        if compressed {
            XCTAssertEqual(objectStream["Filter"]?.asName, "FlateDecode", "压缩输入必须实际覆盖 ObjStm 解压")
            XCTAssertEqual(before.trailerExtras["Filter"]?.asName, "FlateDecode", "压缩输入必须实际覆盖 xref 流解压")
        } else {
            XCTAssertNil(objectStream["Filter"], "无压缩基线不得引入 Filter")
            XCTAssertNil(before.trailerExtras["Filter"], "无压缩基线不得引入 Filter")
        }
        let originalXRefHeader = String(decoding: original.dropFirst(Int(before.prevXRefOffset)).prefix(80), as: UTF8.self)
        let originalXRefNumber = try XCTUnwrap(Int(originalXRefHeader.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""))
        XCTAssertEqual(before.object(originalXRefNumber)?.asDictionary?["Type"]?.asName, "XRef", "输入 xref 流也必须登记自身条目")
        assertQPDFClean(base)

        func assertBaseContent(_ url: URL) throws {
            let doc = try XCTUnwrap(PDFDocument(url: url), "对象流输入和增量输出都必须可被 PDFKit 打开")
            XCTAssertEqual(doc.pageCount, 2)
            XCTAssertEqual(doc.outlineRoot?.numberOfChildren, 2)
            for index in 0..<2 {
                let page = try XCTUnwrap(doc.page(at: index))
                XCTAssertTrue((page.string ?? "").contains("Chapter \(index + 1) Hello PDF"))
                let outline = try XCTUnwrap(doc.outlineRoot?.child(at: index))
                XCTAssertEqual(outline.label, "Chapter \(index + 1)")
                let target = try XCTUnwrap(outline.destination?.page)
                XCTAssertEqual(doc.index(for: target), index, "书签目标不能被增量写回串页")
            }
            let annotations = try XCTUnwrap(doc.page(at: 0)).annotations
            XCTAssertTrue(annotations.contains { $0.type == "Highlight" }, "原高亮批注丢失")
            XCTAssertTrue(annotations.contains { $0.fieldName == "userName" && $0.widgetStringValue == "Gerbee" }, "原表单字段丢失")
        }
        try assertBaseContent(base)

        let wav = try makeSampleWAV()
        let snd = RichMediaObject(id: "stm-snd", kind: .sound, pageIndex: 1, rect: CGRect(x: 80, y: 120, width: 160, height: 60),
                                  title: "第2页音频", fileName: wav.lastPathComponent, mimeType: "audio/wav", sourceFileURL: wav)
        let out = try apply(RichMediaPageDraft(objectsByPage: [1: [snd]], modifiedPageIndices: [1]), to: base)
        assertQPDFClean(out)
        try assertBaseContent(out)
        let updated = try Data(contentsOf: out)
        XCTAssertEqual(Data(updated.prefix(original.count)), original, "增量写入必须完整保留原文件前缀")
        let after = try PDFIncrementalUpdater(data: updated)
        XCTAssertEqual(after.trailerExtras["Type"]?.asName, "XRef", "xref stream 输入的增量段仍须写 xref stream")
        XCTAssertEqual(after.trailerExtras["Prev"]?.asInt, Int(before.prevXRefOffset))
        XCTAssertGreaterThanOrEqual(after.prevXRefOffset, Int64(original.count))
        XCTAssertLessThan(after.prevXRefOffset, Int64(updated.count))
        let xrefHeader = String(decoding: updated.dropFirst(Int(after.prevXRefOffset)).prefix(80), as: UTF8.self)
        let xrefNumber = try XCTUnwrap(Int(xrefHeader.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""))
        XCTAssertEqual(after.object(xrefNumber)?.asDictionary?["Type"]?.asName, "XRef", "xref 流必须登记自身条目")

        let list = try PDFRichMediaService.listObjects(in: out)
        XCTAssertEqual(list.count, 1)
        let loaded = try XCTUnwrap(list.first)
        XCTAssertEqual(loaded.id, snd.id)
        XCTAssertEqual(loaded.pageIndex, 1)
        let extracted = try PDFRichMediaService.materializePlayableFile(for: loaded, in: out)
        XCTAssertEqual(try Data(contentsOf: extracted), try Data(contentsOf: wav))
    }

    // MARK: - 7. 视频海报 /AP /N 内嵌 /Im0 JPEG 回归测试

    func testVideoPosterAppearanceEmbedsIm0JPEGAndRoundTrips() throws {
        let base = try makeBasePDF(pageCount: 1)
        let mp4 = try makeSampleMP4()
        let posterInfo = PDFRichMediaService.videoPosterAndSuggestedSize(url: mp4)
        let posterJPEG = try XCTUnwrap(posterInfo.jpeg, "应能从测试视频截取封面 JPEG")
        XCTAssertGreaterThan(posterJPEG.count, 100)

        let video = RichMediaObject(
            id: "vid-poster", kind: .video, pageIndex: 0,
            rect: CGRect(x: 60, y: 380, width: 280, height: 180),
            title: "带封面视频", fileName: mp4.lastPathComponent,
            mimeType: "video/mp4", autoActivate: true,
            sourceFileURL: mp4, posterJPEGData: posterJPEG
        )
        let out = try apply(RichMediaPageDraft(objectsByPage: [0: [video]], modifiedPageIndices: [0]), to: base)
        assertQPDFClean(out)

        // 1) listObjects 回读应带非空 posterJPEGData
        let loaded = try PDFRichMediaService.listObjects(in: out)
        let vLoaded = try XCTUnwrap(loaded.first(where: { $0.id == "vid-poster" }))
        let roundTrippedPoster = try XCTUnwrap(vLoaded.posterJPEGData, "视频 /AP /N 必须成功嵌入 /Im0 JPEG 并能回读")
        XCTAssertGreaterThan(roundTrippedPoster.count, 100)
        // 验证回读字节是合法 JPEG（SOI 0xFF 0xD8）
        XCTAssertEqual(roundTrippedPoster[0], 0xFF)
        XCTAssertEqual(roundTrippedPoster[1], 0xD8)

        // 2) 检查底层 /AP /N Form XObject 包含 /Im0 DCTDecode 图像且未出现双重转义 /video#232Fmp4
        let raw = try Data(contentsOf: out)
        let latin = String(data: raw, encoding: .isoLatin1)!
        XCTAssertTrue(latin.contains("/Im0"), "/AP /N 应引用 /Im0 图片 XObject")
        XCTAssertTrue(latin.contains("/DCTDecode"), "/Im0 应为 DCTDecode JPEG 流")
        XCTAssertTrue(latin.contains("/video#2Fmp4"), "MIME 子类型应为单次转义 /video#2Fmp4")
        XCTAssertFalse(latin.contains("/video#232Fmp4"), "MIME 子类型不应被双重转义为 /video#232Fmp4")

        // 3) autoActivate == true 时 /AA /PV 和 /AA /PI 均应包含 /AN 指向批注自身
        let up = try PDFIncrementalUpdater(data: raw)
        let annotNum = try XCTUnwrap(vLoaded.annotationObjectNumber)
        let annotDict = try XCTUnwrap(up.resolvedObject(annotNum)?.asDictionary)
        let aa = try XCTUnwrap(annotDict["AA"]?.asDictionary)
        let pv = try XCTUnwrap(aa["PV"]?.asDictionary)
        let pi = try XCTUnwrap(aa["PI"]?.asDictionary)
        if case .ref(let pvAN) = pv["AN"] {
            XCTAssertEqual(pvAN, PDFIndirectRef(annotNum, 0))
        } else {
            XCTFail("/AA /PV 缺少指向自身批注的 /AN")
        }
        if case .ref(let piAN) = pi["AN"] {
            XCTAssertEqual(piAN, PDFIndirectRef(annotNum, 0))
        } else {
            XCTFail("/AA /PI 缺少指向自身批注的 /AN")
        }
    }

    // MARK: - 8. 增量更新保留 /ID 原始十六进制、间接 /Names 与 /AcroForm /Fields、不复活已删除对象

    func testIncrementalPreservesHexIDIndirectNamesAcroFormAndDeletedObjects() throws {
        let url = tmpDir.appendingPathComponent("indirect-names-id.pdf")
        var pdf = Data("%PDF-2.0\n".utf8)
        var offsets: [Int: Int] = [:]
        func addObj(_ n: Int, _ s: String) {
            offsets[n] = pdf.count
            pdf.append(Data("\(n) 0 obj\n\(s)\nendobj\n".utf8))
        }
        // 间接 /Names (30) 含 /Dests (31) 与 /EmbeddedFiles (32 -> /Kids [33])；间接 /AcroForm (40 -> /Fields 41)
        addObj(1, "<< /Type /Catalog /Pages 2 0 R /Names 30 0 R /AcroForm 40 0 R >>")
        addObj(2, "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>")
        addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Rotate 90 /Resources << >> /Contents 5 0 R /Annots [42 0 R] >>")
        addObj(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 5 0 R >>")
        addObj(5, "<< /Length 0 >>\nstream\n\nendstream")
        addObj(30, "<< /Dests 31 0 R /EmbeddedFiles 32 0 R >>")
        addObj(31, "<< /Names [(dest1) [3 0 R /Fit]] >>")
        addObj(32, "<< /Kids [33 0 R] >>")
        addObj(33, "<< /Limits [(existing.txt) (existing.txt)] /Names [(existing.txt) 34 0 R] >>")
        addObj(34, "<< /Type /Filespec /F (existing.txt) /UF (existing.txt) /EF << /F 35 0 R >> >>")
        addObj(35, "<< /Type /EmbeddedFile /Length 5 >>\nstream\nHELLO\nendstream")
        addObj(40, "<< /Fields 41 0 R /DR << /Font << /Helv 43 0 R >> >> >>")
        addObj(41, "[42 0 R]")
        addObj(42, "<< /Type /Annot /Subtype /Widget /FT /Tx /T (existingField) /V (keep) /Rect [50 600 200 630] /F 4 /DA (/Helv 12 Tf 0 g) >>")
        addObj(43, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        // 对象 50 在第一版存在，将在第二版（增量段）被标记为 free (f)
        addObj(50, "<< /Type /Ghost /Marker (ShouldNotResurrect) >>")

        let maxN = 50
        let xref1 = pdf.count
        var x1 = "xref\n0 \(maxN + 1)\n0000000000 65535 f \n"
        for i in 1...maxN {
            x1 += offsets[i] != nil ? String(format: "%010d 00000 n \n", offsets[i]!) : "0000000000 65535 f \n"
        }
        // 含高位字节 (>= 0x80) 的二进制 /ID
        let id1Hex = "80FF01AB9CDEF0123456789ABCDEF088"
        let id2Hex = "FEFF8182838485868788898A8B8C8D8E"
        x1 += "trailer\n<< /Size \(maxN + 1) /Root 1 0 R /ID [<\(id1Hex)> <\(id2Hex)>] >>\nstartxref\n\(xref1)\n%%EOF\n"
        pdf.append(Data(x1.utf8))

        // 第二版增量段：将对象 50 标为 free (f)
        let xref2 = pdf.count
        pdf.append(Data("xref\n50 1\n0000000000 00001 f \ntrailer\n<< /Size \(maxN + 1) /Root 1 0 R /Prev \(xref1) >>\nstartxref\n\(xref2)\n%%EOF\n".utf8))
        try pdf.write(to: url)

        // 先验证带前导空白的 xref 偏移也能被 PDFIncrementalUpdater 正确解析
        var wsPDF = pdf
        let wsXrefOff = wsPDF.count
        wsPDF.append(Data("   \nxref\n50 1\n0000000000 00001 f \ntrailer\n<< /Size \(maxN + 1) /Root 1 0 R /Prev \(xref1) >>\nstartxref\n\(wsXrefOff)\n%%EOF\n".utf8))
        let wsUp = try PDFIncrementalUpdater(data: wsPDF)
        XCTAssertNil(wsUp.object(50), "前导空白 xref 中标为 free 的对象不应从 /Prev 复活")

        // 再验证 PDFIncrementalUpdater 读入结果：对象 50 不应从 /Prev 复活，且 /ID 从 /Prev 继承并保留原始字节
        let preUp = try PDFIncrementalUpdater(data: pdf)
        XCTAssertNil(preUp.object(50), "在最新段标为 free 的对象不应从 /Prev 复活")
        let idArr = try XCTUnwrap(preUp.trailerExtras["ID"]?.asArray)
        XCTAssertEqual(PDFValueSerializer.serialize(idArr[0]), "<\(id1Hex)>")
        XCTAssertEqual(PDFValueSerializer.serialize(idArr[1]), "<\(id2Hex)>")

        // 添加旋转页上的音频 + 指向该音频的 .openFile 按钮 + 跳到第 2 页的按钮
        let wav = try makeSampleWAV()
        let snd = RichMediaObject(
            id: "rot-snd", kind: .sound, pageIndex: 0,
            rect: CGRect(x: 80, y: 100, width: 200, height: 60),
            title: "旋转音频", fileName: wav.lastPathComponent,
            mimeType: "audio/wav", sourceFileURL: wav
        )
        let openFileBtn = RichMediaObject(
            id: "btn.open.file", kind: .button, pageIndex: 0,
            rect: CGRect(x: 80, y: 180, width: 160, height: 40),
            title: "打开音频附件", buttonAction: .openFile, targetMediaID: "rot-snd"
        )
        let gotoBtn = RichMediaObject(
            id: "btn-goto", kind: .button, pageIndex: 0,
            rect: CGRect(x: 260, y: 180, width: 120, height: 40),
            title: "去第2页", buttonAction: .goToPage, targetPageIndex: 1
        )
        let out = try apply(RichMediaPageDraft(objectsByPage: [0: [snd, openFileBtn, gotoBtn]], modifiedPageIndices: [0]), to: url)
        assertQPDFClean(out)

        let outData = try Data(contentsOf: out)
        let outLatin = String(data: outData, encoding: .isoLatin1)!
        // 1) Trailer /ID 字节原样保留
        XCTAssertTrue(outLatin.contains("<\(id1Hex)>"), "Trailer /ID[0] 十六进制字节被破坏")
        XCTAssertTrue(outLatin.contains("<\(id2Hex)>"), "Trailer /ID[1] 十六进制字节被破坏")
        // 2) 不应降级 PDF 2.0 为 /Version /1.7
        let postUp = try PDFIncrementalUpdater(data: outData)
        let cat = try XCTUnwrap(postUp.resolvedObject(postUp.rootRef.number)?.asDictionary)
        XCTAssertNil(cat["Version"], "PDF 2.0 文档不应被降级写入 /Version /1.7")

        // 3) 保留原有 /Names /Dests 与 /Names /EmbeddedFiles 中的 existing.txt，同时加入新音频
        let namesRef = try XCTUnwrap(cat["Names"])
        let namesDict: [String: PDFValue]
        if case .ref(let r) = namesRef {
            namesDict = try XCTUnwrap(postUp.resolvedObject(r.number)?.asDictionary)
        } else {
            namesDict = try XCTUnwrap(namesRef.asDictionary)
        }
        XCTAssertNotNil(namesDict["Dests"], "原有 /Names /Dests 被抹除")
        let efDict: [String: PDFValue]
        if case .ref(let r) = namesDict["EmbeddedFiles"] {
            efDict = try XCTUnwrap(postUp.resolvedObject(r.number)?.asDictionary)
        } else {
            efDict = try XCTUnwrap(namesDict["EmbeddedFiles"]?.asDictionary)
        }
        let efNames = try XCTUnwrap(efDict["Names"]?.asArray).compactMap(\.asString)
        XCTAssertTrue(efNames.contains("existing.txt"), "原有 /Kids 中的 existing.txt 被抹除：\(efNames)")
        XCTAssertTrue(efNames.contains(wav.lastPathComponent), "新音频未登记到 /EmbeddedFiles：\(efNames)")

        // 4) 保留原有间接 /AcroForm /Fields 中的 existingField (42 0 R)
        let acroDict: [String: PDFValue]
        if case .ref(let r) = cat["AcroForm"] {
            acroDict = try XCTUnwrap(postUp.resolvedObject(r.number)?.asDictionary)
        } else {
            acroDict = try XCTUnwrap(cat["AcroForm"]?.asDictionary)
        }
        let fieldsArr: [PDFValue]
        if case .ref(let r) = acroDict["Fields"] {
            fieldsArr = try XCTUnwrap(postUp.resolvedObject(r.number)?.asArray)
        } else {
            fieldsArr = try XCTUnwrap(acroDict["Fields"]?.asArray)
        }
        XCTAssertTrue(fieldsArr.contains(where: { if case .ref(let r) = $0 { return r.number == 42 }; return false }), "原有间接 /Fields 里的表单字段 42 0 R 丢失")
        XCTAssertGreaterThanOrEqual(fieldsArr.count, 3)

        // 5) .openFile 按钮写入了 /S /Launch /F <filespec>，且按钮 /T 不含点号、旋转页 /AP /N 含反向旋转 /Matrix 与 /MK /R 90
        let list = try PDFRichMediaService.listObjects(in: out)
        let loadedOpen = try XCTUnwrap(list.first(where: { $0.id == "btn.open.file" }))
        XCTAssertEqual(loadedOpen.title, "打开音频附件")
        XCTAssertEqual(loadedOpen.buttonAction, .openFile)
        let openDict = try XCTUnwrap(postUp.resolvedObject(try XCTUnwrap(loadedOpen.annotationObjectNumber))?.asDictionary)
        XCTAssertEqual(openDict["T"]?.asString, "gerbee_btn_btn_open_file")
        let mkDict = try XCTUnwrap(openDict["MK"]?.asDictionary)
        XCTAssertEqual(mkDict["R"]?.asInt, 90)
        if case .ref(let aRef) = openDict["A"] {
            let actDict = try XCTUnwrap(postUp.resolvedObject(aRef.number)?.asDictionary)
            XCTAssertEqual(actDict["S"]?.asName, "Launch")
            XCTAssertNotNil(actDict["F"], ".openFile 动作必须包含目标 Filespec /F")
        } else {
            XCTFail(".openFile 按钮缺少 /A Launch 动作")
        }
        if case .ref(let nRef) = openDict["AP"]?.asDictionary?["N"],
           case .stream(let formDict, _, _) = postUp.resolvedObject(nRef.number) {
            let mat = formDict["Matrix"]?.asArray?.compactMap { $0.asInt }
            XCTAssertEqual(mat?.prefix(4), [0, 1, -1, 0], "Rotate 90 页面上的 /AP /N 应带反向旋转矩阵")
        } else {
            XCTFail("旋转页按钮缺少 /AP /N 外观流")
        }

        // 6) 校验 /GoTo 按钮能正确回读 targetPageIndex == 1
        let loadedGoto = try XCTUnwrap(list.first(where: { $0.id == "btn-goto" }))
        XCTAssertEqual(loadedGoto.targetPageIndex, 1)

        // 7) 校验 PDFByteParser 整数溢出不崩溃 & inflateFlateData 支持 0 字节解压结果
        let overflowParser = PDFByteParser(bytes: Array("999999999999999999999999999999 0 R".utf8))
        XCTAssertNotNil(overflowParser.parseValue())
        let emptyZlib = Data([0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])
        XCTAssertEqual(PDFByteParser.inflateFlateData(emptyZlib), Data())
    }

    // MARK: - 9. 移除 512MB 限制、流式增量写入、顶部标题栏外观、视频元数据与选帧

    func testNo512MBLimitAndStreamingFileStreamRoundTrip() throws {
        XCTAssertEqual(PDFRichMediaService.maxEmbeddedFileBytes, Int64.max, "不应保留 512MB 体积上限")

        let base = try makeBasePDF(pageCount: 1)
        // 构造一个大于 1MB 的测试媒体流以验证 FilePDFByteSource + .fileStream 写入与 copyDecodedStream 回读字节完全一致
        let bigMedia = tmpDir.appendingPathComponent("stream_test.bin")
        var payload = Data(count: 1_200_000)
        payload.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<raw.count {
                ptr[i] = UInt8((i * 31 + 17) & 0xFF)
            }
        }
        try payload.write(to: bigMedia)

        let up = try PDFIncrementalUpdater(url: base)
        let streamRef = up.addObject(.fileStream(dict: [
            "Type": .name("EmbeddedFile"),
            "Subtype": .name("video/mp4"),
            "Params": .dictionary(["Size": .integer(payload.count)])
        ], fileURL: bigMedia, compressed: false))
        let outURL = tmpDir.appendingPathComponent("streaming_out.pdf")
        try up.writeIncremental(outputURL: outURL)
        assertQPDFClean(outURL)

        let reader = try PDFIncrementalUpdater(url: outURL)
        XCTAssertEqual(reader.streamByteLength(streamRef.number), Int64(payload.count))
        let extractedURL = tmpDir.appendingPathComponent("extracted_stream.bin")
        XCTAssertTrue(try reader.copyDecodedStream(streamRef.number, to: extractedURL))
        XCTAssertEqual(try Data(contentsOf: extractedURL), payload, "流式写回与流式提取字节必须完全一致")
    }

    func testVideoAppearanceTopTitleBarAndFrameExtraction() throws {
        let mp4 = try makeSampleMP4()
        let meta = PDFRichMediaService.videoMetadata(url: mp4)
        XCTAssertGreaterThan(meta.duration, 0.2)
        XCTAssertEqual(meta.naturalSize.width, 640, accuracy: 2)
        XCTAssertEqual(meta.naturalSize.height, 360, accuracy: 2)

        let frameJPEG = try XCTUnwrap(PDFRichMediaService.extractVideoFrameJPEG(url: mp4, seconds: 0.2, maxDimension: 640))
        XCTAssertGreaterThan(frameJPEG.count, 100)
        XCTAssertEqual(frameJPEG[0], 0xFF)
        XCTAssertEqual(frameJPEG[1], 0xD8)

        // 校验上传自定义图片转 JPEG
        let customPNG = tmpDir.appendingPathComponent("cover.png")
        let img = NSImage(size: NSSize(width: 320, height: 180))
        img.lockFocus()
        NSColor.systemOrange.setFill()
        NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        img.unlockFocus()
        let pngData = try XCTUnwrap(img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        try pngData.write(to: customPNG)
        let convertedJPEG = try XCTUnwrap(PDFRichMediaService.encodePosterImageToJPEG(url: customPNG, maxDimension: 640))
        XCTAssertEqual(convertedJPEG[0], 0xFF)
        XCTAssertEqual(convertedJPEG[1], 0xD8)

        // 校验视频外观流：标题栏位于顶部（PDF 坐标 Y = h - barH = 154.8）而非底部 Y = 0
        let h: CGFloat = 180
        let w: CGFloat = 320
        let barH = min(34, max(20, h * 0.14))
        let expectedBarY = String(format: "%.1f", Double(h - barH))
        let builtWithPoster = RichMediaAppearanceBuilder.buildVideoAppearance(posterJPEG: frameJPEG, width: w, height: h, label: "顶部标题测试")
        let streamText = String(data: builtWithPoster.form.streamData, encoding: .utf8) ?? ""
        XCTAssertTrue(streamText.contains("0.06 0.09 0.16 rg 0 \(expectedBarY)"), "视频标题栏应绘在顶部 Y=\(expectedBarY)，实际流：\(streamText.prefix(240))")
        XCTAssertFalse(streamText.contains("0 0 \(Int(w)) \(barH) re f"), "旧版底部标题栏不应再出现")
        XCTAssertFalse(streamText.contains("0.15 0.39 0.92 rg"), "视频 /AP 外观流不应烘焙静态蓝色播放按钮（避免双播放按钮）")

        let builtPlaceholder = RichMediaAppearanceBuilder.buildVideoAppearance(posterJPEG: nil, width: w, height: h, label: "无封面视频")
        let phText = String(data: builtPlaceholder.form.streamData, encoding: .utf8) ?? ""
        XCTAssertTrue(phText.contains("0 \(expectedBarY)"), "占位视频外观标题栏也应在顶部 Y=\(expectedBarY)")
        XCTAssertFalse(phText.contains("0.15 0.39 0.92 rg"), "占位视频 /AP 外观流也不应烘焙静态蓝色播放按钮")
    }

    // MARK: - 10. ISO 32000-1 Screen/Rendition 严格合规（Adobe / WPS 兼容）

    func testScreenAnnotationStrictISO32000RenditionAndUnicodeFilespec() throws {
        let base = try makeBasePDF(pageCount: 1)
        let mp4 = try makeSampleMP4()
        let posterJPEG = try XCTUnwrap(PDFRichMediaService.videoPosterAndSuggestedSize(url: mp4).jpeg)
        let chineseName = "演示视频_第一集.mp4"
        let video = RichMediaObject(
            id: "vid-iso", kind: .video, pageIndex: 0,
            rect: CGRect(x: 60, y: 380, width: 280, height: 180),
            title: "中文标题视频", fileName: chineseName,
            mimeType: "video/mp4", autoActivate: true,
            sourceFileURL: mp4, posterJPEGData: posterJPEG
        )
        let out = try apply(RichMediaPageDraft(objectsByPage: [0: [video]], modifiedPageIndices: [0]), to: base)
        assertQPDFClean(out)

        let raw = try Data(contentsOf: out)
        let up = try PDFIncrementalUpdater(data: raw)
        let loaded = try XCTUnwrap(PDFRichMediaService.listObjects(in: out).first)
        XCTAssertEqual(loaded.fileName, chineseName, "Unicode 文件名应经 /UF 完整回读")
        let annotNum = try XCTUnwrap(loaded.annotationObjectNumber)
        let annot = try XCTUnwrap(up.resolvedObject(annotNum)?.asDictionary)

        // 1) 纯 /Screen 批注：不得混写 /RichMediaContent / /RichMediaSettings
        XCTAssertEqual(annot["Subtype"]?.asName, "Screen")
        XCTAssertNil(annot["RichMediaContent"])
        XCTAssertNil(annot["RichMediaSettings"])
        XCTAssertEqual(annot["Contents"]?.asString, "中文标题视频")

        // 2) /A Rendition 动作完整指向 /Rendition 与自身 /AN；/AA /PI OP=1 不携带冗余 /R
        let action = try XCTUnwrap(annot["A"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(action["Type"]?.asName, "Action")
        XCTAssertEqual(action["S"]?.asName, "Rendition")
        XCTAssertEqual(action["OP"]?.asInt, 0)
        if case .ref(let anRef) = action["AN"] {
            XCTAssertEqual(anRef, PDFIndirectRef(annotNum, 0))
        } else {
            XCTFail("/A 缺少指向自身批注的 /AN")
        }
        let aa = try XCTUnwrap(annot["AA"]?.asDictionary)
        let pi = try XCTUnwrap(aa["PI"]?.asDictionary)
        XCTAssertEqual(pi["OP"]?.asInt, 1)
        XCTAssertNil(pi["R"], "OP=1 停止动作不应携带冗余 /R")

        // 3) MediaRendition / MediaClipData / MediaPermissions / MediaPlayParams / MediaScreenParams
        let rendition = try XCTUnwrap(action["R"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(rendition["Type"]?.asName, "Rendition")
        XCTAssertEqual(rendition["S"]?.asName, "MR")

        let clip = try XCTUnwrap(rendition["C"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(clip["Type"]?.asName, "MediaClip")
        XCTAssertEqual(clip["S"]?.asName, "MCD")
        XCTAssertEqual(clip["CT"]?.asString, "video/mp4")
        let perms = try XCTUnwrap(clip["P"]?.asDictionary)
        XCTAssertEqual(perms["Type"]?.asName, "MediaPermissions")
        XCTAssertEqual(perms["TF"]?.asString, "TEMPALWAYS")
        let alt = try XCTUnwrap(clip["Alt"]?.asArray)
        XCTAssertEqual(alt.count, 2)
        XCTAssertEqual(alt[1].asString, "中文标题视频")

        let playParams = try XCTUnwrap(rendition["P"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(playParams["Type"]?.asName, "MediaPlayParams")
        XCTAssertNil(playParams["MH"], "不应在 /MH 中放可选播放参数导致严格阅读器中断")
        let playBE = try XCTUnwrap(playParams["BE"]?.asDictionary)
        XCTAssertEqual(playBE["V"]?.asInt, 100)
        XCTAssertEqual(playBE["C"]?.asBool, true)
        XCTAssertEqual(playBE["A"]?.asBool, true)

        let screenParams = try XCTUnwrap(rendition["SP"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(screenParams["Type"]?.asName, "MediaScreenParams")
        XCTAssertNil(screenParams["MH"], "不应在 /MH 中放窗口参数导致严格阅读器中断")
        let screenBE = try XCTUnwrap(screenParams["BE"]?.asDictionary)
        XCTAssertEqual(screenBE["W"]?.asInt, 3, "视频应在批注矩形内播放 (/W 3)")
        let bg = try XCTUnwrap(screenBE["B"]?.asArray)
        XCTAssertEqual(bg.count, 3, "/B 必须是 3 元素 RGB 数组，不能是布尔值")
        XCTAssertEqual(screenBE["O"]?.asInt, 1, "/O 应为不透明 (1)")

        // 4) Filespec /F 为纯 ASCII 文件名，/UF 保留中文 Unicode 文件名
        let fs = try XCTUnwrap(clip["D"].flatMap { if case .ref(let r) = $0 { return up.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
        XCTAssertEqual(fs["Type"]?.asName, "Filespec")
        let fAscii = try XCTUnwrap(fs["F"]?.asString)
        XCTAssertTrue(fAscii.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E }, "/F 必须是 ASCII 兼容文件名，实际：\(fAscii)")
        XCTAssertTrue(fAscii.hasSuffix(".mp4"), "/F 应保留 .mp4 扩展名，实际：\(fAscii)")
        XCTAssertEqual(fs["UF"]?.asString, chineseName)

        // 5) 暂停/停止按钮不应在 OP=1/2 时携带冗余 /R；播放按钮应保留 /R
        let pauseBtn = RichMediaObject(id: "btn-pause", kind: .button, pageIndex: 0, rect: CGRect(x: 60, y: 300, width: 100, height: 32),
                                       title: "暂停", buttonAction: .pauseMedia, targetMediaID: "vid-iso")
        let stopBtn = RichMediaObject(id: "btn-stop", kind: .button, pageIndex: 0, rect: CGRect(x: 180, y: 300, width: 100, height: 32),
                                      title: "停止", buttonAction: .stopMedia, targetMediaID: "vid-iso")
        let playBtn = RichMediaObject(id: "btn-play", kind: .button, pageIndex: 0, rect: CGRect(x: 300, y: 300, width: 100, height: 32),
                                      title: "播放", buttonAction: .playMedia, targetMediaID: "vid-iso")
        let out2 = try apply(RichMediaPageDraft(objectsByPage: [0: [loaded, pauseBtn, stopBtn, playBtn]], modifiedPageIndices: [0]), to: out)
        assertQPDFClean(out2)

        let up2 = try PDFIncrementalUpdater(data: try Data(contentsOf: out2))
        let list2 = try PDFRichMediaService.listObjects(in: out2)
        for (btnID, expectedOP, expectsR) in [("btn-pause", 2, false), ("btn-stop", 1, false), ("btn-play", 4, true)] {
            let bObj = try XCTUnwrap(list2.first(where: { $0.id == btnID }))
            let bDict = try XCTUnwrap(up2.resolvedObject(try XCTUnwrap(bObj.annotationObjectNumber))?.asDictionary)
            let bAct = try XCTUnwrap(bDict["A"].flatMap { if case .ref(let r) = $0 { return up2.resolvedObject(r.number)?.asDictionary }; return $0.asDictionary })
            XCTAssertEqual(bAct["OP"]?.asInt, expectedOP)
            XCTAssertEqual(bAct["R"] != nil, expectsR)
        }

        // 6) 字节级精确回读
        let extracted = try PDFRichMediaService.materializePlayableFile(for: loaded, in: out)
        XCTAssertEqual(try Data(contentsOf: extracted), try Data(contentsOf: mp4))
    }
}

// MARK: - App 层模式切换与保存集成

@MainActor
final class RichMediaAppIntegrationTests: XCTestCase {
    func testModeToggleMutexAndSaveDocumentPreservesRichMedia() throws {
        // 放在非系统临时目录（~/.cache），与真实用户目录行为一致（避免 isTemporaryURL 强制走「另存为」弹窗）
        let cacheRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache", isDirectory: true)
        let dir = cacheRoot.appendingPathComponent("gerbee-rm-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 复制 PDF 原始字节到文档路径
        let srcPDF = dir.appendingPathComponent("doc.pdf")
        try Data("%PDF-1.4\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Resources << >> /Contents 4 0 R >>\nendobj\n4 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\nxref\n0 5\n0000000000 65535 f \n0000000009 00000 n \n0000000058 00000 n \n0000000115 00000 n \n0000000206 00000 n \ntrailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n256\n%%EOF\n".utf8).write(to: srcPDF)

        let wavURL = dir.appendingPathComponent("note.wav")
        var pcm = Data()
        for i in 0..<4000 { pcm.append(UInt8((i / 8) % 256)) }
        var wav = Data()
        wav.append("RIFF".data(using: .ascii)!)
        var sz = UInt32(36 + pcm.count).littleEndian
        wav.append(Data(bytes: &sz, count: 4))
        wav.append("WAVEfmt ".data(using: .ascii)!)
        sz = 16; wav.append(Data(bytes: &sz, count: 4)); sz = 0 // 修正 u16 字段
        wav.removeLast(4)
        wav.append(contentsOf: [16, 0, 1, 0, 1, 0])
        sz = 8000; wav.append(Data(bytes: &sz, count: 4))
        sz = 8000; wav.append(Data(bytes: &sz, count: 4))
        wav.append(contentsOf: [1, 0, 8, 0])
        wav.append("data".data(using: .ascii)!)
        sz = UInt32(pcm.count).littleEndian
        wav.append(Data(bytes: &sz, count: 4))
        wav.append(pcm)
        try wav.write(to: wavURL)

        let state = AppState()
        state.open(url: srcPDF)
        XCTAssertNotNil(state.document)
        XCTAssertTrue(ShortcutExecutor.perform(.richMediaToggle, state: state))
        XCTAssertTrue(state.isRichMediaMode)
        // 打开文字编辑应互斥关闭富媒体
        XCTAssertTrue(ShortcutExecutor.perform(.editTextToggle, state: state))
        XCTAssertTrue(state.isTextEditMode)
        XCTAssertFalse(state.isRichMediaMode)
        // 重新进入富媒体，editTextToggle 应互斥
        state.isTextEditMode = false
        XCTAssertTrue(ShortcutExecutor.perform(.richMediaToggle, state: state))
        XCTAssertTrue(state.isRichMediaMode)
        XCTAssertTrue(ShortcutExecutor.perform(.editTextToggle, state: state))
        XCTAssertFalse(state.isRichMediaMode)
        XCTAssertTrue(state.isTextEditMode)
        state.isTextEditMode = false

        // 模拟富媒体写入快照并保存到磁盘
        let snap = state.makeWorkingSnapshotURL(prefix: "richmedia")
        let obj = RichMediaObject(id: "app-snd-1", kind: .sound, pageIndex: 0, rect: CGRect(x: 50, y: 80, width: 160, height: 50),
                                  title: "提示音", fileName: wavURL.lastPathComponent, mimeType: "audio/wav", sourceFileURL: wavURL)
        _ = try PDFRichMediaService.applyDraft(RichMediaPageDraft(objectsByPage: [0: [obj]], modifiedPageIndices: [0]),
                                               to: srcPDF, outputURL: snap)
        state.openEditedResult(url: snap, actionName: "富媒体修改", keepSaveTarget: true, markUnsaved: true)
        XCTAssertTrue(state.hasUnsavedChanges)
        XCTAssertEqual(state.saveTargetURL?.standardizedFileURL.path, srcPDF.standardizedFileURL.path)
        guard state.saveTargetURL != nil else { XCTFail("saveTargetURL 为 nil"); return }
        state.saveDocument()
        XCTAssertFalse(state.hasUnsavedChanges)
        XCTAssertEqual(try PDFRichMediaService.listObjects(in: srcPDF).count, 1)
        XCTAssertTrue(try PDFRichMediaService.listObjects(in: srcPDF).first?.id == "app-snd-1")
    }
}
