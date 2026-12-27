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
            let a = NSAttributedString(string: "Workflow page \(i + 1) 发票号码：12345678", attributes: [.font: NSFont.systemFont(ofSize: 20)])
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
