// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import PDFExtrasKit
@testable import PDFCompressKit
@testable import PDFOCRKit

/// #10 批量工作流：多文件/文件夹、Codable 往返、内置模板、失败策略、重试、dry-run、取消、并发、新步骤、报告。
final class WorkflowBatchTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-wfbatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    static func makePDF(_ url: URL, pages: Int = 2) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            let a = NSAttributedString(string: "Workflow page \(i + 1) 发票号码：12345678 开票日期：2026-01-01", attributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.textPosition = CGPoint(x: 40, y: 500); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    func testStepCodableRoundTrip() throws {
        let steps: [PDFWorkflowRunner.Step] = [
            .compress(preset: .strong, targetBytes: 500_000),
            .watermark(text: "机密", opacity: 0.2, layout: .tiled),
            .headerFooter(header: "|标题|", footer: "|{page}/{pages}|"),
            .setMetadata(title: "T", author: "A", subject: "S", keywords: "k1,k2"),
            .grayscale, .invert, .flatten, .ocr,
            .exportImages(format: .png, dpi: 150), .exportWordEditable,
            .rename(ruleID: "invoice", template: "{发票号码}_{日期:yyyyMMdd}", conflict: "suffix"),
            .extractFields(ruleID: "invoice", format: "csv"),
            .stamp(sealPath: "/tmp/seal.png", position: "bottom-right", marginMM: 15, page: "last", sizeMM: 40),
            .repair(strength: "standard"),
            .merge(inputs: ["a.pdf", "b.pdf"]),
            .split(mode: "each", n: 1),
            .encrypt(password: "pw"), .decrypt(password: "pw"),
            .redact(page: 1, rect: "40,700,200,40"),
            .outline(missingFont: "approx"),
            .move(destination: "/tmp/out"), .copy(destination: "/tmp/out2"),
        ]
        let data = try JSONEncoder().encode(steps)
        let decoded = try JSONDecoder().decode([PDFWorkflowRunner.Step].self, from: data)
        XCTAssertEqual(decoded, steps, "Step Codable 往返应完全一致")
    }

    func testWorkflowStoreSaveLoadAndTemplates() throws {
        let dir = tmp.appendingPathComponent("store")
        let wf = WorkflowDefinition(name: "测试工作流", steps: [.grayscale, .flatten], outputNaming: .suffix)
        try WorkflowStore.save(wf, directory: dir)
        let loaded = WorkflowStore.loadAll(directory: dir)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].name, "测试工作流")
        XCTAssertEqual(loaded[0].steps, [.grayscale, .flatten])
        // JSON 导出/导入
        let json = try WorkflowStore.exportJSON(wf)
        let imported = try WorkflowStore.importJSON(json)
        XCTAssertEqual(imported, wf)
        // 内置模板
        XCTAssertGreaterThanOrEqual(WorkflowDefinition.builtInTemplates.count, 3)
        XCTAssertTrue(WorkflowDefinition.builtInTemplates.contains { $0.name.contains("发票") })
    }

    func testBatchRunMultiFilesAndConcurrencyAndReport() throws {
        let inDir = tmp.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: inDir, withIntermediateDirectories: true)
        for i in 1...3 { try Self.makePDF(inDir.appendingPathComponent("f\(i).pdf")) }
        let outDir = tmp.appendingPathComponent("out")
        let wf = WorkflowDefinition(name: "灰度拍平", steps: [.grayscale, .flatten], outputNaming: .suffix)
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: .suffix, maxConcurrency: 2)
        let summary = WorkflowBatchRunner.run(inputs: WorkflowBatchRunner.collectInputs(paths: [inDir]), workflow: wf, options: options)
        XCTAssertEqual(summary.total, 3)
        XCTAssertEqual(summary.succeeded, 3)
        XCTAssertEqual(summary.failed, 0)
        for o in summary.outcomes {
            XCTAssertTrue(o.success)
            XCTAssertTrue(FileManager.default.fileExists(atPath: o.outputPath ?? ""))
            XCTAssertGreaterThan(o.duration, 0)
        }
        // 报告
        let csv = summary.csvReport()
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("f1.pdf") && csv.contains("成功"))
        let json = summary.jsonReport()
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(json.utf8)))
    }

    func testFailurePolicyAndRetry() throws {
        let dir = tmp.appendingPathComponent("fail")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let good = dir.appendingPathComponent("good.pdf")
        try Self.makePDF(good)
        let bad = dir.appendingPathComponent("bad.pdf")
        try Data("not a pdf".utf8).write(to: bad)
        let outDir = tmp.appendingPathComponent("out-fail")
        let wf = WorkflowDefinition(name: "flatten", steps: [.flatten])
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: .suffix)
        let summary = WorkflowBatchRunner.run(inputs: [good, bad], workflow: wf, options: options)
        XCTAssertEqual(summary.succeeded, 1)
        XCTAssertEqual(summary.failed, 1, "坏文件失败应记录且不影响好文件")
        let failed = try XCTUnwrap(summary.outcomes.first { !$0.success })
        XCTAssertNotNil(failed.error)
        // 单文件重试仍失败
        let retryResult = WorkflowBatchRunner.retry(outcome: failed, workflow: wf, options: options)
        XCTAssertFalse(retryResult.success)
        // stopOnError（continueOnError=false）：遇到失败即停止
        let optionsStop = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: .suffix, continueOnError: false)
        let stopSummary = WorkflowBatchRunner.run(inputs: [bad, good], workflow: wf, options: optionsStop)
        XCTAssertEqual(stopSummary.outcomes.count, 1, "遇错即停应只处理第一个文件")
    }

    func testDryRunNoFilesWritten() throws {
        let dir = tmp.appendingPathComponent("dry")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("a.pdf")
        try Self.makePDF(f)
        let outDir = tmp.appendingPathComponent("dry-out")
        let wf = WorkflowDefinition(name: "gray", steps: [.grayscale])
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: .suffix, dryRun: true)
        let summary = WorkflowBatchRunner.run(inputs: [f], workflow: wf, options: options)
        XCTAssertEqual(summary.succeeded, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("a-处理.pdf").path), "dry-run 不应生成输出文件")
        let plan = WorkflowBatchRunner.dryRunPlan(inputs: [f], workflow: wf, options: options)
        XCTAssertTrue(plan.joined().contains("试运行"))
    }

    func testCancelStopsProcessing() throws {
        let dir = tmp.appendingPathComponent("cancel")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...4 { try Self.makePDF(dir.appendingPathComponent("c\(i).pdf")) }
        let inputs = WorkflowBatchRunner.collectInputs(paths: [dir])
        let outDir = tmp.appendingPathComponent("cancel-out")
        let wf = WorkflowDefinition(name: "gray", steps: [.grayscale])
        var count = 0
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: outDir, naming: .suffix)
        let summary = WorkflowBatchRunner.run(inputs: inputs, workflow: wf, options: options,
                                              isCancelled: { count > 0 },
                                              onEvent: { event in
            if case .fileFinished = event.kind { count += 1 }
        })
        XCTAssertTrue(summary.cancelled, "取消后应标记 cancelled")
        XCTAssertLessThan(summary.outcomes.count, 4, "取消后不应继续处理全部文件")
    }

    func testNewStepsRepairOutlineEncryptDecryptRedactExtract() throws {
        let f = tmp.appendingPathComponent("newsteps.pdf")
        try Self.makePDF(f, pages: 2)
        let outDir = tmp.appendingPathComponent("new-out")
        // 修复步骤
        let r1 = WorkflowBatchRunner.runOne(input: f, workflow: WorkflowDefinition(name: "repair", steps: [.repair(strength: "standard")]),
                                            options: .init(outputDirectory: outDir, naming: .suffix))
        XCTAssertTrue(r1.success, r1.error ?? "")
        // 加密 → 解密
        let encOut = outDir.appendingPathComponent("enc")
        let rEnc = WorkflowBatchRunner.runOne(input: f, workflow: WorkflowDefinition(name: "enc", steps: [.encrypt(password: "pw")]),
                                              options: .init(outputDirectory: encOut, naming: .keep))
        XCTAssertTrue(rEnc.success, rEnc.error ?? "")
        let encFile = URL(fileURLWithPath: rEnc.outputPath ?? "")
        XCTAssertTrue(DocumentEnhancement.encryptionStatus(url: encFile).encrypted)
        let decOut = outDir.appendingPathComponent("dec")
        let rDec = WorkflowBatchRunner.runOne(input: encFile, workflow: WorkflowDefinition(name: "dec", steps: [.decrypt(password: "pw")]),
                                              options: .init(outputDirectory: decOut, naming: .keep, password: "pw"))
        XCTAssertTrue(rDec.success, rDec.error ?? "")
        let decFile = URL(fileURLWithPath: rDec.outputPath ?? "")
        XCTAssertFalse(try PDFDocumentService.open(url: decFile).isEncrypted)
        // 涂黑步骤
        let rRedact = WorkflowBatchRunner.runOne(input: f, workflow: WorkflowDefinition(name: "redact", steps: [.redact(page: 1, rect: "40,400,200,60")]),
                                                 options: .init(outputDirectory: outDir.appendingPathComponent("red"), naming: .keep))
        XCTAssertTrue(rRedact.success, rRedact.error ?? "")
        // 提取字段步骤（生成 json）
        let rExtract = WorkflowBatchRunner.runOne(input: f, workflow: WorkflowDefinition(name: "extract", steps: [.extractFields(ruleID: "generic", format: "json")]),
                                                  options: .init(outputDirectory: outDir.appendingPathComponent("fields"), naming: .keep))
        XCTAssertTrue(rExtract.success, rExtract.error ?? "")
        XCTAssertTrue(rExtract.producedFiles.contains { $0.hasSuffix(".json") }, "应产出字段 JSON，实际：\(rExtract.producedFiles)")
        // 文字转曲步骤
        let rOutline = WorkflowBatchRunner.runOne(input: f, workflow: WorkflowDefinition(name: "outline", steps: [.outline(missingFont: "approx")]),
                                                  options: .init(outputDirectory: outDir.appendingPathComponent("outline"), naming: .keep))
        XCTAssertTrue(rOutline.success, rOutline.error ?? "")
        let outlined = try PDFDocumentService.open(url: URL(fileURLWithPath: rOutline.outputPath ?? ""))
        XCTAssertEqual(outlined.pageCount, 2)
    }

    func testMergeSplitMoveCopySteps() throws {
        let dir = tmp.appendingPathComponent("steps")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf"), extra = dir.appendingPathComponent("extra.pdf")
        try Self.makePDF(a, pages: 2); try Self.makePDF(b, pages: 2); try Self.makePDF(extra, pages: 1)
        let outDir = tmp.appendingPathComponent("steps-out")
        // merge 步骤：把额外文件合并进来
        let mergeOut = outDir.appendingPathComponent("merged.pdf")
        let rMerge = try PDFWorkflowRunner.run(inputURL: a, outputURL: mergeOut,
                                               steps: [.merge(inputs: [extra.path])])
        let mergedDoc = try PDFDocumentService.open(url: mergeOut)
        XCTAssertEqual(mergedDoc.pageCount, 3, "merge 应把当前文档与额外输入合并")
        XCTAssertTrue(rMerge.log.joined().contains("合并"))
        // split 步骤：按每页拆分
        let splitOutDir = outDir.appendingPathComponent("split-base")
        let splitWorkDir = outDir.appendingPathComponent("split-work")
        try FileManager.default.createDirectory(at: splitWorkDir, withIntermediateDirectories: true)
        let splitBase = splitWorkDir.appendingPathComponent("split-src.pdf")
        let rSplit = try PDFWorkflowRunner.run(inputURL: a, outputURL: splitBase, steps: [.split(mode: "each", n: 1)])
        let splitFiles = rSplit.producedFiles.filter { $0.path.contains("拆分") && $0.lastPathComponent.hasPrefix("a-") }
        XCTAssertGreaterThanOrEqual(splitFiles.count, 2, "split 步骤应产出拆分的文件")
        _ = splitOutDir
        // move 步骤
        let moveDest = outDir.appendingPathComponent("moved")
        let moveBase = outDir.appendingPathComponent("move-work.pdf")
        let rMove = try PDFWorkflowRunner.run(inputURL: a, outputURL: moveBase, steps: [.move(destination: moveDest.path)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: rMove.finalURL.path), "move 结果应存在于目标目录")
        XCTAssertTrue(rMove.finalURL.path.hasPrefix(moveDest.path), "move 终态文件应位于目标目录")
        XCTAssertFalse(FileManager.default.fileExists(atPath: moveBase.path), "move 后原输出位置不应残留")
        // copy 步骤
        let copyDest = outDir.appendingPathComponent("copied")
        let copyBase = outDir.appendingPathComponent("copy-work.pdf")
        let rCopy = try PDFWorkflowRunner.run(inputURL: a, outputURL: copyBase, steps: [.copy(destination: copyDest.path)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyBase.path), "copy 应保留原输出")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rCopy.finalURL.path))
        XCTAssertTrue(rCopy.finalURL.path.hasPrefix(copyDest.path), "copy 终态文件应位于目标目录")
        XCTAssertTrue(rCopy.producedFiles.contains { $0.path == rCopy.finalURL.path })
    }

    func testMergeSplitMoveCopyInBatchRunner() throws {
        let dir = tmp.appendingPathComponent("batch-steps")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf")
        try Self.makePDF(a, pages: 2)
        let outDir = tmp.appendingPathComponent("batch-steps-out")
        // 批处理中 move 步骤
        let wf = WorkflowDefinition(name: "move", steps: [.grayscale, .move(destination: outDir.appendingPathComponent("moved").path)])
        let summary = WorkflowBatchRunner.run(inputs: [a], workflow: wf,
                                              options: .init(outputDirectory: outDir, naming: .suffix))
        XCTAssertEqual(summary.succeeded, 1)
        let outPath = summary.outcomes.first?.outputPath ?? ""
        XCTAssertTrue(outPath.contains("moved"), "批处理 move 结果路径应在目标目录，实际：\(outPath)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outPath))
        // 批处理中 split 步骤
        let wfSplit = WorkflowDefinition(name: "split", steps: [.split(mode: "each", n: 1)])
        let s2 = WorkflowBatchRunner.run(inputs: [a], workflow: wfSplit,
                                         options: .init(outputDirectory: outDir.appendingPathComponent("split-out"), naming: .suffix))
        XCTAssertEqual(s2.succeeded, 1)
        let produced = s2.outcomes.first?.producedFiles ?? []
        XCTAssertTrue(produced.contains { $0.contains("拆分") }, "批处理 split 应产出拆分文件，实际：\(produced)")
        // 批处理中 merge 步骤（额外输入不存在时应仍能成功，不崩溃）
        let wfMerge = WorkflowDefinition(name: "merge", steps: [.merge(inputs: [])])
        let s3 = WorkflowBatchRunner.run(inputs: [a], workflow: wfMerge,
                                         options: .init(outputDirectory: outDir.appendingPathComponent("merge-out"), naming: .suffix))
        XCTAssertEqual(s3.succeeded, 1)
    }

    func testCollectInputsFolderAndRecursive() throws {
        let root = tmp.appendingPathComponent("tree")
        let sub = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Self.makePDF(root.appendingPathComponent("a.pdf"))
        try Self.makePDF(sub.appendingPathComponent("b.pdf"))
        try Data("x".utf8).write(to: root.appendingPathComponent("note.txt"))
        XCTAssertEqual(WorkflowBatchRunner.collectInputs(paths: [root], recursive: false).count, 1)
        XCTAssertEqual(WorkflowBatchRunner.collectInputs(paths: [root], recursive: true).count, 2)
    }
}

extension WorkflowBatchTests {
    static func makeSealPNG(_ url: URL) throws {
        let w = 200, h = 100
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 0.95))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }

    func testRenameStepAppliesTemplateWithoutTouchingInput() throws {
        let dir = tmp.appendingPathComponent("rename-step")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("原始文件.pdf")
        try Self.makePDF(input, pages: 1)
        let originalData = try Data(contentsOf: input)
        let outDir = tmp.appendingPathComponent("rename-out")

        // 发票规则：发票号码 + 开票日期（文本来自 makePDF：发票号码：12345678）
        let r = try PDFWorkflowRunner.run(inputURL: input, outputURL: outDir.appendingPathComponent("未命名.pdf"),
                                          steps: [.rename(ruleID: "invoice", template: "{发票号码}_{开票日期:yyyyMMdd}", conflict: "suffix")])
        XCTAssertEqual(r.finalURL.lastPathComponent, "12345678_20260101.pdf", "应按模板生成新文件名，实际：\(r.finalURL.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.finalURL.path))
        XCTAssertTrue(r.log.joined().contains("重命名"))
        // 原输入文件必须保持不变，不被 move 走或修改
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
        XCTAssertEqual(try Data(contentsOf: input), originalData, "rename 步骤不得修改原输入文件")
        // 输入目录不应多出重命名后的文件
        let dirFiles = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(dirFiles, ["原始文件.pdf"])

        // 字段缺失时自动跳过重命名，保留默认输出名并成功完成
        let rMissing = try PDFWorkflowRunner.run(inputURL: input, outputURL: outDir.appendingPathComponent("missing.pdf"),
                                                 steps: [.rename(ruleID: "contract", template: "{合同编号}_{日期:yyyyMMdd}", conflict: "skip")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: rMissing.finalURL.path))
        XCTAssertEqual(rMissing.finalURL.lastPathComponent, "missing.pdf", "缺字段时应保留默认输出名")
        XCTAssertTrue(rMissing.log.joined().contains("跳过"), "缺字段应记录跳过日志：\(rMissing.log)")
    }

    func testRenameStepInBatchRunner() throws {
        let dir = tmp.appendingPathComponent("rename-batch")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("a.pdf")
        try Self.makePDF(input, pages: 1)
        let outDir = tmp.appendingPathComponent("rename-batch-out")
        let wf = WorkflowDefinition(name: "重命名", steps: [
            .rename(ruleID: "invoice", template: "{发票号码}_{开票日期:yyyyMMdd}", conflict: "suffix"),
        ])
        let summary = WorkflowBatchRunner.run(inputs: [input], workflow: wf,
                                              options: .init(outputDirectory: outDir, naming: .suffix))
        XCTAssertEqual(summary.succeeded, 1, summary.outcomes.first?.error ?? "")
        let outPath = summary.outcomes.first?.outputPath ?? ""
        XCTAssertEqual(URL(fileURLWithPath: outPath).lastPathComponent, "12345678_20260101.pdf", "批量运行 rename 输出应按模板命名，实际：\(outPath)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path), "批量 rename 不应移动原输入")
    }

    func testStampStepSingleAndBatchRunner() throws {
        let dir = tmp.appendingPathComponent("stamp-step")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("doc.pdf")
        try Self.makePDF(input, pages: 2)
        let seal = tmp.appendingPathComponent("seal.png")
        try Self.makeSealPNG(seal)
        let outDir = tmp.appendingPathComponent("stamp-out")

        // 单文件：盖到最后一页右下角
        let out = outDir.appendingPathComponent("stamped.pdf")
        let r = try PDFWorkflowRunner.run(inputURL: input, outputURL: out,
                                          steps: [.stamp(sealPath: seal.path, position: "bottom-right", marginMM: 15, page: "last", sizeMM: 40)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.finalURL.path))
        XCTAssertTrue(r.log.joined().contains("盖章"))
        let doc = try PDFDocumentService.open(url: r.finalURL)
        XCTAssertEqual(doc.pageCount, 2)
        // 渲染第 2 页右下角区域，应出现章图红色像素；第 1 页不应出现
        func redPixelCount(page: PDFPage) -> Int {
            guard let img = PDFExtrasSupport.renderRGB(page: page, dpi: 72) else { return 0 }
            let rep = NSBitmapImageRep(cgImage: img)
            var c = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    if let col = rep.colorAt(x: x, y: y), col.redComponent > 0.5, col.greenComponent < 0.35 { c += 1 }
                }
            }
            return c
        }
        XCTAssertGreaterThan(redPixelCount(page: doc.page(at: 1)!), 100, "末页应盖上红色章图")
        XCTAssertEqual(redPixelCount(page: doc.page(at: 0)!), 0, "首页不应被盖章（page=last）")

        // 批量运行：两页都盖（page=all）
        let wf = WorkflowDefinition(name: "盖章", steps: [
            .stamp(sealPath: seal.path, position: "top-right", marginMM: 10, page: "all", sizeMM: 30),
        ])
        let summary = WorkflowBatchRunner.run(inputs: [input], workflow: wf,
                                              options: .init(outputDirectory: outDir.appendingPathComponent("batch"), naming: .suffix))
        XCTAssertEqual(summary.succeeded, 1, summary.outcomes.first?.error ?? "")
        let outPath = summary.outcomes.first?.outputPath ?? ""
        let stamped = try PDFDocumentService.open(url: URL(fileURLWithPath: outPath))
        XCTAssertGreaterThan(redPixelCount(page: stamped.page(at: 0)!), 100, "all 模式下首页应盖章")
        XCTAssertGreaterThan(redPixelCount(page: stamped.page(at: 1)!), 100, "all 模式下末页应盖章")

        // 章图缺失应明确失败（而不是静默不盖章）
        let bad = WorkflowBatchRunner.runOne(input: input,
                                             workflow: WorkflowDefinition(name: "bad", steps: [.stamp(sealPath: "/tmp/no-such-seal-\(UUID().uuidString).png", position: "center", marginMM: 10, page: "first", sizeMM: 30)]),
                                             options: .init(outputDirectory: outDir.appendingPathComponent("bad"), naming: .keep))
        XCTAssertFalse(bad.success, "章图不存在时步骤应失败")
        XCTAssertNotNil(bad.error)
    }
}

extension WorkflowBatchTests {
    func testOverwriteFailureDoesNotDeleteSource() throws {
        let dir = tmp.appendingPathComponent("overwrite")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("keep.pdf")
        try Self.makePDF(input, pages: 1)
        let original = try Data(contentsOf: input)
        // 用必然失败的步骤（章图缺失），naming=.overwrite 且输出目录=输入目录
        let wf = WorkflowDefinition(name: "会失败", steps: [.stamp(sealPath: "/tmp/does-not-exist-\(UUID().uuidString).png", position: "center", marginMM: 10, page: "first", sizeMM: 20)])
        let summary = WorkflowBatchRunner.run(inputs: [input], workflow: wf,
                                              options: .init(outputDirectory: dir, naming: .overwrite))
        XCTAssertEqual(summary.failed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path), "overwrite 失败绝不能删除源文件")
        XCTAssertEqual(try Data(contentsOf: input), original, "源文件内容必须保持不变")
    }

    func testEncryptThenNextStepUsesNewPassword() throws {
        let input = tmp.appendingPathComponent("enc-flow.pdf")
        try Self.makePDF(input, pages: 1)
        let out = tmp.appendingPathComponent("enc-flow-out.pdf")
        // 加密后紧跟灰度步骤：必须用新密码打开刚加密的中间文件
        let r = try PDFWorkflowRunner.run(inputURL: input, outputURL: out, steps: [
            .encrypt(password: "secret"),
            .grayscale,
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.finalURL.path))
        let doc = try PDFDocumentService.open(url: r.finalURL, password: "secret")
        XCTAssertEqual(doc.pageCount, 1)
        // 解密后继续步骤也应成功
        let out2 = tmp.appendingPathComponent("enc-flow-out2.pdf")
        let r2 = try PDFWorkflowRunner.run(inputURL: input, outputURL: out2, steps: [
            .encrypt(password: "secret"),
            .decrypt(password: "secret"),
            .grayscale,
        ])
        let d2 = try PDFDocumentService.open(url: r2.finalURL)
        XCTAssertEqual(d2.pageCount, 1)
    }

    func testExtractFieldsAloneDoesNotFailOnExistingOutput() throws {
        let input = tmp.appendingPathComponent("extract-solo.pdf")
        try Self.makePDF(input, pages: 1)
        let out = tmp.appendingPathComponent("extract-solo-out.pdf")
        // 预置同名输出，验证 extractFields 作为最后一步不会因 copy 覆盖报错
        try Data("occupied".utf8).write(to: out)
        let r = try PDFWorkflowRunner.run(inputURL: input, outputURL: out, steps: [.extractFields(ruleID: "invoice", format: "json")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.finalURL.path))
        XCTAssertGreaterThan(try Data(contentsOf: out).count, 100)
    }

    func testConcurrentContinueOnErrorFalseAndUniqueOutputs() throws {
        let dir = tmp.appendingPathComponent("conc-src")
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        // 两个不同目录但同名 base 的文件，并发输出不能互相覆盖
        try Self.makePDF(dir.appendingPathComponent("same.pdf"), pages: 1)
        try Self.makePDF(sub.appendingPathComponent("same.pdf"), pages: 2)
        let outDir = tmp.appendingPathComponent("conc-out")
        let wf = WorkflowDefinition(name: "灰度", steps: [.grayscale])
        let summary = WorkflowBatchRunner.run(inputs: [dir.appendingPathComponent("same.pdf"), sub.appendingPathComponent("same.pdf")],
                                              workflow: wf,
                                              options: .init(outputDirectory: outDir, naming: .suffix, maxConcurrency: 2))
        XCTAssertEqual(summary.succeeded, 2)
        let paths = Set(summary.outcomes.compactMap { $0.outputPath })
        XCTAssertEqual(paths.count, 2, "并发同名输入应预占不同输出文件")
        // continueOnError=false：并发遇到失败后不应继续全部成功
        let bad = dir.appendingPathComponent("bad.pdf")
        try Data("not pdf".utf8).write(to: bad)
        let dir2 = tmp.appendingPathComponent("conc-src2")
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let good1 = dir2.appendingPathComponent("g1.pdf"), good2 = dir2.appendingPathComponent("g2.pdf"), bad2 = dir2.appendingPathComponent("bad2.pdf")
        try Self.makePDF(good1, pages: 1); try Self.makePDF(good2, pages: 1)
        try Data("bad".utf8).write(to: bad2)
        let summaryStop = WorkflowBatchRunner.run(inputs: [bad2, good1, good2], workflow: wf,
                                                  options: .init(outputDirectory: tmp.appendingPathComponent("conc-out2"), naming: .suffix, continueOnError: false, maxConcurrency: 2))
        XCTAssertLessThan(summaryStop.outcomes.count, 3, "并发模式下 continueOnError=false 应在失败后停止调度")
    }
}
