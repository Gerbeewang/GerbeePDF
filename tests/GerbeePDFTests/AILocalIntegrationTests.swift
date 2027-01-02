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
/// - 未指定时跳过（CI 不下载多 GB 权重），显式指定但无效的路径必须失败；
/// - defaults 与 Application Support 从测试进程首次访问起共用隔离上下文，进程退出时清理。
final class AILocalIntegrationTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-llm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmp { try FileManager.default.removeItem(at: tmp) }
    }

    private func testModelURL() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["GERBEE_LLM_TEST_MODEL"] else {
            throw XCTSkip("未设置 GERBEE_LLM_TEST_MODEL，跳过真实本地模型集成测试")
        }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "AILocalIntegrationTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "GERBEE_LLM_TEST_MODEL 已设置但为空，请指定可读的 GGUF 文件"
            ])
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 0,
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw NSError(domain: "AILocalIntegrationTests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "GERBEE_LLM_TEST_MODEL 不是可读的非空模型文件：\(url.path)"
            ])
        }
        return url
    }

    /// 只操作独立 suite/root；即使其他测试已访问 shared，也不会读取或恢复用户真实配置。
    @MainActor
    private func withIsolatedModel(at modelURL: URL,
                                   operation: @MainActor () async throws -> Void) async throws {
        let storage = try XCTUnwrap(GerbeeAIPaths.testStorage, "访问任何 shared 前必须已启用进程级测试隔离")
        XCTAssertTrue(GerbeeAIPaths.defaults === storage.defaults)
        XCTAssertEqual(GerbeeAIPaths.appSupport, storage.appSupport)
        XCTAssertEqual(GerbeeAIPaths.llmModels, storage.appSupport.appendingPathComponent("LLMModels", isDirectory: true))
        XCTAssertEqual(GerbeeAIPaths.logs, storage.appSupport.appendingPathComponent("Logs", isDirectory: true))
        XCTAssertEqual(GerbeeAIPaths.llmRegistry, storage.appSupport.appendingPathComponent("Config/llm_models.json"))
        XCTAssertFalse(modelURL.path.hasPrefix(storage.root.path + "/"), "模型应只引用外部文件，不复制进隔离目录")
        let model = try XCTUnwrap(LLMModelRegistry.inspect(gguf: modelURL), "无法读取测试模型的 GGUF 头：\(modelURL.path)")
        let registry = LLMModelRegistry.shared
        let service = LocalLLMService.shared
        let previousModels = registry.models
        let previousSelected = registry.selectedModelID
        let previousDomain = storage.defaults.persistentDomain(forName: storage.suiteName)
        let previousParameters = (contextLength: service.contextLength, temperature: service.temperature,
                                  topP: service.topP, topK: service.topK, maxTokens: service.maxTokens,
                                  gpuLayers: service.gpuLayers, idleTimeout: service.idleTimeout)
        defer {
            service.releaseMemory()
            registry.setModelsForTesting(previousModels, selectedID: previousSelected)
            service.contextLength = previousParameters.contextLength
            service.temperature = previousParameters.temperature
            service.topP = previousParameters.topP
            service.topK = previousParameters.topK
            service.maxTokens = previousParameters.maxTokens
            service.gpuLayers = previousParameters.gpuLayers
            service.idleTimeout = previousParameters.idleTimeout
            // 不只回滚内存：精确恢复本次测试前的独立持久域，包括原本不存在的 key。
            if let previousDomain {
                storage.defaults.setPersistentDomain(previousDomain, forName: storage.suiteName)
            } else {
                storage.defaults.removePersistentDomain(forName: storage.suiteName)
            }
            _ = storage.defaults.synchronize()
            let restored = storage.defaults.persistentDomain(forName: storage.suiteName) ?? [:]
            XCTAssertEqual(restored["GerbeePDF.llm.registry"] as? Data,
                           previousDomain?["GerbeePDF.llm.registry"] as? Data)
            XCTAssertEqual(restored[LLMModelRegistry.selectedKey] as? String,
                           previousDomain?[LLMModelRegistry.selectedKey] as? String)
            XCTAssertEqual(registry.models, previousModels)
            XCTAssertEqual(registry.selectedModelID, previousSelected)
            XCTAssertTrue(model.exists, "测试结束不得移动、删除或改写外部模型")
        }

        // 两例使用相同固定参数，不继承用户设置或同执行器中其他测试的参数。
        service.contextLength = 8192
        service.maxTokens = 2048
        service.temperature = 0
        service.topP = 0.9
        service.topK = 40
        service.gpuLayers = -1
        service.idleTimeout = 600
        registry.register(model) // 只登记外部路径，不 import/copy/delete 权重。
        registry.selectedModelID = model.id
        AIEnginePreference.local.savePreference()

        XCTAssertEqual(service.contextLength, 8192)
        XCTAssertEqual(storage.defaults.integer(forKey: "GerbeePDF.llm.contextLength"), 8192)
        XCTAssertEqual(storage.defaults.integer(forKey: "GerbeePDF.llm.maxTokens"), 2048)
        XCTAssertEqual(storage.defaults.integer(forKey: "GerbeePDF.llm.gpuLayers"), -1)
        XCTAssertEqual(storage.defaults.string(forKey: AIEnginePreference.defaultsKey), AIEnginePreference.local.rawValue)
        XCTAssertEqual(AIEnginePreference.loadPreference(), .local)
        XCTAssertEqual(registry.selectedModel?.path, modelURL.path)
        let savedRegistry = try XCTUnwrap(storage.defaults.data(forKey: "GerbeePDF.llm.registry"))
        let savedModels = try JSONDecoder().decode([InstalledLLMModel].self, from: savedRegistry)
        XCTAssertTrue(savedModels.contains { $0.id == model.id && $0.path == modelURL.path })
        XCTAssertEqual(AIEngineRouter.resolutionOrder(preference: .local), [.localLLM])
        let status = AIEngineRouter.status(preference: .local)
        XCTAssertTrue(status.localModelInstalled)
        XCTAssertNil(status.apiProviderName, "本地路由不能初始化或读取在线服务商")
        XCTAssertFalse(status.apiReady)
        XCTAssertFalse(status.uploadConfirmed)
        GerbeeAIPaths.log("isolated local LLM integration test")
        XCTAssertTrue(FileManager.default.fileExists(atPath: GerbeeAIPaths.logs.appendingPathComponent("ai.log").path))

        try await operation()
        XCTAssertGreaterThan(service.lastPromptTokens, 0, "必须实际调用本地 Helper")
        XCTAssertGreaterThan(service.lastGenTokens, 0, "必须实际生成 token，不能仅靠引擎标签通过")
    }

    /// 不需要真实模型；证明专用 suite/目录有真实 UUID，清理会删除持久域与文件而非只清内存。
    @MainActor
    func testIsolatedStorageCleanupRemovesPersistentDefaultsAndFiles() throws {
        let storage = GerbeeAIPaths.TestStorage()
        defer { storage.cleanUp() }
        let prefix = "GerbeePDF.tests.localLLM."
        XCTAssertTrue(storage.suiteName.hasPrefix(prefix))
        XCTAssertNotNil(UUID(uuidString: String(storage.suiteName.dropFirst(prefix.count))))
        XCTAssertTrue((storage.defaults.persistentDomain(forName: storage.suiteName) ?? [:]).isEmpty)
        let logs = storage.appSupport.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("isolated log".utf8).write(to: logs.appendingPathComponent("ai.log"))
        storage.defaults.set(Data("[]".utf8), forKey: "GerbeePDF.llm.registry")
        storage.defaults.set("test-model", forKey: LLMModelRegistry.selectedKey)
        _ = storage.defaults.synchronize()
        XCTAssertNotNil(storage.defaults.persistentDomain(forName: storage.suiteName)?["GerbeePDF.llm.registry"])

        storage.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.root.path))
        XCTAssertTrue((storage.defaults.persistentDomain(forName: storage.suiteName) ?? [:]).isEmpty)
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
        let modelURL = try testModelURL()
        try await withIsolatedModel(at: modelURL) {
            let pdf = tmp.appendingPathComponent("report.pdf")
            try makeReportPDF(pdf)
            let extracted = try AIDocumentTextExtractor.extract(url: pdf)
            XCTAssertTrue(extracted.fullText.contains("1234"))
            XCTAssertEqual(extracted.pages.count, 3)

            let summaryErrors = LocalLLMTestErrors()
            let summary = await AIAssistantService.summarizeDocumentAsync(
                text: extracted.fullText, title: "年度报告 2026", pageCount: 3,
                preference: .local, onError: { summaryErrors.append($0) })
            XCTAssertTrue(summaryErrors.messages.isEmpty, "总结不应有模型错误：\(summaryErrors.messages)")
            XCTAssertNil(summary.errorMessage)
            XCTAssertEqual(summary.engine, .localLLM, "应使用本地 GGUF 模型生成总结")
            XCTAssertFalse(summary.abstract.isEmpty, "应有一句话总结/摘要")
            XCTAssertFalse(summary.sections.isEmpty, "应有分章概述")
            let allText = summary.abstract + summary.keyPoints.joined() + summary.sections.map { $0.summary }.joined()
            XCTAssertTrue(allText.contains("1234") || allText.contains("营收") || allText.contains("2026"),
                          "总结应包含文档关键信息，实际：\(allText.prefix(300))")

            let answerErrors = LocalLLMTestErrors()
            let answer = await AIAssistantService.answerDocumentAsync(
                question: "2026 年全年营收是多少？", text: extracted.fullText, title: "年度报告 2026",
                preference: .local, pageCount: 3, onError: { answerErrors.append($0) })
            XCTAssertTrue(answerErrors.messages.isEmpty, "问答不应有模型错误：\(answerErrors.messages)")
            XCTAssertFalse(answer.isError)
            XCTAssertEqual(answer.engine, .localLLM, "应使用本地 GGUF 模型回答")
            XCTAssertTrue(answer.answer.contains("1234"), "回答应包含全年营收 1234，不能仅命中增长率；实际：\(answer.answer.prefix(300))")
            XCTAssertTrue(answer.grounded)
        }
    }

    /// 回归（真实模型）：长文档总结不得因「最终聚合输入超出上下文」而失败。
    @MainActor
    func testLongDocumentSummaryStaysWithinContextWhenModelProvided() async throws {
        let modelURL = try testModelURL()
        try await withIsolatedModel(at: modelURL) {
            // 约 3.4 万字：分块后最终聚合输入需经过上下文预算约束。
            let para = "这是一段用于验证长文档分块总结的中文正文内容，包含大量文字以占用模型上下文窗口。"
            let longText = (0..<60).map { "第 \($0 + 1) 页：" + String(repeating: para, count: 14) }.joined()
            XCTAssertGreaterThan(longText.count, 30000, "前置条件：文档需足够长以触发多轮压缩")

            let errors = LocalLLMTestErrors()
            let summary = await AIAssistantService.summarizeDocumentAsync(
                text: longText, title: "长文档回归", pageCount: 60,
                preference: .local, onError: { errors.append($0) })
            XCTAssertFalse(errors.messages.contains { $0.contains("输入超出上下文长度") },
                           "不得再出现上下文溢出；实际错误：\(errors.messages)")
            XCTAssertTrue(errors.messages.isEmpty, "长文档总结不得有分块或汇总错误：\(errors.messages)")
            XCTAssertNil(summary.errorMessage, "不能仅靠 .localLLM 引擎标签掩盖失败")
            XCTAssertEqual(summary.engine, .localLLM, "长文档总结应由本地大模型完成")
            XCTAssertFalse(summary.abstract.isEmpty, "应有一句话总结")
        }
    }
}

private final class LocalLLMTestErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        values.append(message)
    }

    var messages: [String] {
        lock.lock(); defer { lock.unlock() }
        return values
    }
}
