// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
import CoreText
@testable import PDFCoreKit
@testable import PDFConvertKit

/// 本地 GGUF 模型端到端集成测试：
/// - 环境变量 `GERBEE_LLM_TEST_MODEL=/path/to/model.gguf` 指定模型时，真实调用 LLMHelper 生成摘要与问答；
/// - 未指定时跳过（CI 不下载多 GB 权重）。
final class AILocalIntegrationTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-llm-\\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func testModelPath() -> String? {
        guard let p = ProcessInfo.processInfo.environment["GERBEE_LLM_TEST_MODEL"], !p.isEmpty,
              FileManager.default.fileExists(atPath: p) else { return nil }
        return p
    }

    private func makeReportPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        let pages: [[(String, CGFloat, Bool)]] = [
            [("年度报告 2026", 30, true), ("第一章 公司概况", 22, true),
             ("本公司成立于2020年，专注于办公软件研发，总部位于北京。", 13, false),
             ("公司坚持本地离线处理与数据隐私保护。", 13, false)],
            [("第二章 财务数据", 22, true),
             ("2026 年全年营收为 1234 万元，同比增长 25%。", 13, false),
             ("净利润为 300 万元，主要来自企业授权业务。", 13, false)],
            [("第三章 未来规划", 22, true),
             ("未来三年将扩展移动端与云端协作能力，并持续投入人工智能研发。", 13, false)],
        ]
        for page in pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
            var y: CGFloat = 760
            for (text, size, bold) in page {
                let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
                let attr = NSAttributedString(string: text, attributes: [.font: font])
                ctx.textPosition = CGPoint(x: 50, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= size + 18
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    @MainActor
    func testLocalGGUFEndToEndSummaryAndQAWhenModelProvided() async throws {
        guard let modelPath = testModelPath() else {
            throw XCTSkip("未设置 GERBEE_LLM_TEST_MODEL，跳过真实本地模型集成测试")
        }
        // 备份并隔离注册表/用户默认值
        let suite = "GerbeePDF.tests.localLLM.\\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let pdf = tmp.appendingPathComponent("report.pdf")
        try makeReportPDF(pdf)
        let extracted = try AIDocumentTextExtractor.extract(url: pdf)
        XCTAssertTrue(extracted.fullText.contains("1234"))
        XCTAssertEqual(extracted.pages.count, 3)

        // 直接把测试模型登记进注册表（不复制文件）
        guard let model = LLMModelRegistry.inspect(gguf: URL(fileURLWithPath: modelPath)) else {
            XCTFail("无法读取测试模型的 GGUF 头：\\(modelPath)")
            return
        }
        let registry = LLMModelRegistry.shared
        let previousModels = registry.models
        let previousSelected = registry.selectedModelID
        registry.register(model)
        registry.selectedModelID = model.id
        defer {
            registry.setModelsForTesting(previousModels, selectedID: previousSelected)
            LocalLLMService.shared.releaseMemory()
        }

        var errors: [String] = []
        let summary = await AIAssistantService.summarizeDocumentAsync(
            text: extracted.fullText, title: "年度报告 2026", pageCount: 3,
            preference: .local, onError: { msg in errors.append(msg) })
        XCTAssertEqual(summary.engine, .localLLM, "应使用本地 GGUF 模型生成总结；错误：\\(errors)")
        XCTAssertFalse(summary.abstract.isEmpty, "应有一句话总结/摘要")
        XCTAssertFalse(summary.sections.isEmpty, "应有分章概述")
        let allText = summary.abstract + summary.keyPoints.joined() + summary.sections.map { $0.summary }.joined()
        XCTAssertTrue(allText.contains("1234") || allText.contains("营收") || allText.contains("2026"),
                      "总结应包含文档关键信息，实际：\\(allText.prefix(300))")

        errors.removeAll()
        let answer = await AIAssistantService.answerDocumentAsync(
            question: "2026 年全年营收是多少？", text: extracted.fullText, title: "年度报告 2026",
            preference: .local, onError: { msg in errors.append(msg) })
        XCTAssertEqual(answer.engine, .localLLM, "应使用本地 GGUF 模型回答；错误：\\(errors)")
        XCTAssertTrue(answer.answer.contains("1234") || answer.answer.contains("25"), "回答应包含营收数据，实际：\\(answer.answer.prefix(300))")
        XCTAssertTrue(answer.grounded)
    }

    /// 回归（真实模型）：长文档总结不得因「最终聚合输入超出上下文」而失败。
    /// 修复前约 3 万字以上文档的 partials 拼接会远超 n_ctx，LLMHelper 直接拒绝
    /// （"输入超出上下文长度"），总结静默退回抽取式；修复后应走多轮压缩并成功。
    @MainActor
    func testLongDocumentSummaryStaysWithinContextWhenModelProvided() async throws {
        guard let modelPath = testModelPath() else {
            throw XCTSkip("未设置 GERBEE_LLM_TEST_MODEL，跳过真实本地模型集成测试")
        }
        guard let model = LLMModelRegistry.inspect(gguf: URL(fileURLWithPath: modelPath)) else {
            XCTFail("无法读取测试模型的 GGUF 头：\(modelPath)")
            return
        }
        let registry = LLMModelRegistry.shared
        let previousModels = registry.models
        let previousSelected = registry.selectedModelID
        registry.register(model)
        registry.selectedModelID = model.id
        defer {
            registry.setModelsForTesting(previousModels, selectedID: previousSelected)
            LocalLLMService.shared.releaseMemory()
        }

        // 约 3.4 万字：分块后最终聚合输入必然超出默认 8192 上下文
        let para = "这是一段用于验证长文档分块总结的中文正文内容，包含大量文字以占用模型上下文窗口。"
        let longText = (0..<60).map { "第 \($0 + 1) 页：" + String(repeating: para, count: 14) }.joined()
        XCTAssertGreaterThan(longText.count, 30000, "前置条件：文档需足够长以触发多轮压缩")

        var errors: [String] = []
        let summary = await AIAssistantService.summarizeDocumentAsync(
            text: longText, title: "长文档回归", pageCount: 60,
            preference: .local, onError: { msg in errors.append(msg) })

        XCTAssertFalse(errors.contains { $0.contains("输入超出上下文长度") },
                       "不得再出现上下文溢出；实际错误：\(errors)")
        XCTAssertEqual(summary.engine, .localLLM,
                       "长文档总结应由本地大模型完成而非退回抽取式；错误：\(errors)")
        XCTAssertFalse(summary.abstract.isEmpty, "应有一句话总结")
    }
}
