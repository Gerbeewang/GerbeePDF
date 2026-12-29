// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import Foundation
@testable import PDFConvertKit

/// 在线 API 路径端到端测试：验证 OpenAI 兼容客户端、多配置切换、上传确认门禁，以及本地 HTTP mock 服务的问答/总结链路。
final class AIAPIProviderTests: XCTestCase {
    private var serverProcess: Process?

    override func tearDown() {
        serverProcess?.terminate()
        serverProcess?.waitUntilExit()
        serverProcess = nil
        super.tearDown()
    }

    /// 启动一个本地 HTTP mock（Python），返回端口。
    private func startMockServer() throws -> Int {
        let script = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gerbee-mock-api-\(UUID().uuidString).py")
        let code = #"""
        import json, http.server, socketserver, sys
        port = int(sys.argv[1])
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                n = int(self.headers.get('Content-Length', '0'))
                body = json.loads(self.rfile.read(n) or b'{}')
                msgs = body.get('messages', [])
                sysmsg = msgs[0].get('content', '')[:20] if msgs else ''
                content = "MOCK_REPLY[" + sysmsg + "] " + (msgs[-1].get('content', '')[:80] if msgs else '')
                out = {"choices": [{"message": {"role": "assistant", "content": content}}]}
                data = json.dumps(out).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_GET(self):
                data = json.dumps({"data": [{"id": "mock-model"}]}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def log_message(self, *a):
                pass
        class S(socketserver.TCPServer):
            allow_reuse_address = True
        with S(("127.0.0.1", port), H) as s:
            s.serve_forever()
        """#
        try code.write(to: script, atomically: true, encoding: .utf8)
        // 找一个空闲端口
        let port = Int.random(in: 20000...40000)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script.path, "\(port)"]
        try p.run()
        serverProcess = p
        // 等待端口可用
        for _ in 0..<50 {
            if let url = URL(string: "http://127.0.0.1:\(port)/models"),
               let (_, resp) = try? awaitURL(url) {
                _ = resp
                return port
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "Mock", code: 1, userInfo: [NSLocalizedDescriptionKey: "mock server not started"])
    }

    private func awaitURL(_ url: URL) throws -> (Data, URLResponse) {
        var result: (Data, URLResponse)?
        var error: Error?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: url) { data, resp, err in
            if let err { error = err } else if let data, let resp { result = (data, resp) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 2)
        if let error { throw error }
        guard let result else { throw URLError(.timedOut) }
        return result
    }

    @MainActor
    func testAPIEndToEndWithMockServerAndSwitching() async throws {
        let port = try startMockServer()
        let suite = "GerbeePDF.tests.apiE2E.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AIProviderStore(defaults: defaults, keychainService: "com.gerbeepdf.tests.apiE2E.\(UUID().uuidString)")

        // 1) 两个在线配置：mock + 备用；验证切换与默认
        let mock = AIAPIProvider(name: "Mock", baseURL: "http://127.0.0.1:\(port)/v1", modelID: "mock-model")
        let backup = AIAPIProvider(name: "Backup", baseURL: "https://api.backup.example.com/v1", modelID: "backup-model")
        try store.store(mock, apiKey: "sk-mock")
        try store.store(backup, apiKey: "")
        XCTAssertEqual(store.defaultConfig?.id, mock.id)
        XCTAssertTrue(store.isReady(mock))
        XCTAssertFalse(store.isReady(backup))

        // 2) 获取模型列表
        let cfg = ExternalAIConfig(enabled: true, baseURL: mock.baseURL, model: mock.modelID, hasAPIKey: true, uploadConfirmed: true)
        let models = await ExternalAIClient.listModels(config: cfg, apiKey: "sk-mock")
        XCTAssertEqual(models, ["mock-model"])

        // 3) 未确认上传时，即使配置就绪，路由解析也不得返回 externalAPI
        // 共享 store 若未确认上传则解析不到 externalAPI；确认后才会解析到
        let confirmed = await MainActor.run { AIProviderStore.shared.uploadConfirmed }
        if !confirmed {
            let orderUnconfirmed = await MainActor.run { AIEngineRouter.resolutionOrder(preference: .api) }
            XCTAssertFalse(orderUnconfirmed.contains(.externalAPI), "未确认上传不得联网")
        }

        // 4) 确认上传后，通过 ExternalAIClient 调用 mock，验证请求内容与回复解析
        let reply = try await ExternalAIClient.chat(config: cfg, apiKey: "sk-mock",
                                                     system: "你是文档总结助手", user: "测试内容",
                                                     temperature: 0.2, maxTokens: 128)
        XCTAssertTrue(reply.hasPrefix("MOCK_REPLY[你是文档总结助手]"), "实际：\(reply)")
        XCTAssertTrue(reply.contains("测试内容"))
    }

    @MainActor
    func testRouterUsesExternalAPIWhenConfirmedAndConfigured() async throws {
        let port = try startMockServer()
        // 把测试服务配置写入共享 store（隔离 keychain），调用 AIEngineRouter.generate(preference: .api)
        let store = AIProviderStore.shared
        let savedConfigs = store.configs
        let savedDefault = store.defaultID
        let savedConfirmed = store.uploadConfirmed
        defer {
            // 恢复共享 store 状态
            for p in store.configs where !savedConfigs.contains(where: { $0.id == p.id }) {
                store.delete(p)
            }
            for p in savedConfigs { try? store.store(p, apiKey: "") }
            if let d = savedDefault { store.setDefault(store.config(id: d) ?? pDummy) }
            if savedConfirmed { store.confirmUpload() } else { store.resetUploadConfirmation() }
        }
        var configs = savedConfigs
        // 添加临时 provider 并设为默认
        let temp = AIAPIProvider(name: "MockRouter", baseURL: "http://127.0.0.1:\(port)/v1", modelID: "mock-model")
        try store.store(temp, apiKey: "sk-mock")
        store.setDefault(temp)
        store.confirmUpload()

        let result = try await AIEngineRouter.generate(
            AIGenerateRequest(system: "SYS", user: "USER_TEXT", temperature: 0.1, maxTokens: 128),
            preference: .api, providerID: temp.id)
        XCTAssertEqual(result.engine, .externalAPI)
        XCTAssertTrue(result.text.hasPrefix("MOCK_REPLY[SYS]"))
        XCTAssertTrue(result.text.contains("USER_TEXT"))
        // 清理临时 provider
        store.delete(temp)
    }

    func testPDFDirectAttachmentRequestAndContentParsing() throws {
        let cfg = ExternalAIConfig(enabled: true, baseURL: "https://api.openai.com/v1", model: "gpt-4.1", hasAPIKey: true, uploadConfirmed: true)
        let pdf = AIPDFAttachment(filename: "contract.pdf", data: Data("%PDF-1.4\nhello".utf8))
        let history = [
            ExternalAIClient.ChatMessage(role: "user", content: "第一轮问题"),
            ExternalAIClient.ChatMessage(role: "assistant", content: "第一轮回答")
        ]
        let req = try ExternalAIClient.makeRequest(config: cfg, apiKey: "sk-test", system: "sys", user: "请提取甲方名称",
                                                   pdfAttachment: pdf, history: history, temperature: 0.2, maxTokens: 1024)
        let obj = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
        let msgs = obj["messages"] as! [[String: Any]]
        XCTAssertEqual(msgs.count, 4, "应包含 system + 2 条历史 + 当前 user")
        let parts = msgs[3]["content"] as! [[String: Any]]
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0]["type"] as? String, "file")
        let fileObj = parts[0]["file"] as! [String: Any]
        XCTAssertEqual(fileObj["filename"] as? String, "contract.pdf")
        XCTAssertTrue((fileObj["file_data"] as? String ?? "").hasPrefix("data:application/pdf;base64,"))
        XCTAssertEqual(parts[1]["type"] as? String, "text")
        XCTAssertEqual(parts[1]["text"] as? String, "请提取甲方名称")

        // 不支持 PDF 文件错误识别：400/422 匹配，401/429 绝不误判
        XCTAssertTrue(ExternalAIClient.looksLikeFileUnsupported(statusCode: 400, body: #"{"error":{"message":"unknown variant `file`, expected `text` or `image_url`"}}"#))
        XCTAssertTrue(ExternalAIClient.looksLikeFileUnsupported(statusCode: 422, body: "messages[1].content must be a string"))
        XCTAssertFalse(ExternalAIClient.looksLikeFileUnsupported(statusCode: 401, body: "Invalid API key"))
        XCTAssertFalse(ExternalAIClient.looksLikeFileUnsupported(statusCode: 429, body: "Rate limit exceeded for file upload"))
        XCTAssertTrue(ExternalAIClient.isReasoningModel("gpt-5"))

        // 内容块数组 & reasoning_content 解析 & error.message 提取
        let arrResp = #"{"choices":[{"message":{"role":"assistant","content":[{"type":"text","text":"段落一"},{"type":"text","text":"段落二"}]}}]}"#
        XCTAssertEqual(try ExternalAIClient.parseContent(from: Data(arrResp.utf8)), "段落一\n段落二")
        let reasonResp = #"{"choices":[{"message":{"role":"assistant","content":"","reasoning_content":"深度分析结论"}}]}"#
        XCTAssertEqual(try ExternalAIClient.parseContent(from: Data(reasonResp.utf8)), "深度分析结论")
        XCTAssertEqual(ExternalAIClient.extractErrorMessage(from: #"{"error":{"message":"余额不足"}}"#), "余额不足")
    }

    @MainActor
    func testAPIFailureNeverFallsBackToExtractiveAndPDFDirectWorks() async throws {
        // 1) 在线 API 失败（无效端点）时绝不退回本地抽取式兜底
        let store = AIProviderStore.shared
        let savedConfigs = store.configs
        let savedDefault = store.defaultID
        defer {
            for p in store.configs where !savedConfigs.contains(where: { $0.id == p.id }) {
                store.delete(p)
            }
            for p in savedConfigs { try? store.store(p, apiKey: "") }
            if let d = savedDefault, let orig = store.config(id: d) { store.setDefault(orig) }
        }

        let bad = AIAPIProvider(name: "BrokenAPI", baseURL: "http://127.0.0.1:1/v1", modelID: "m")
        try store.store(bad, apiKey: "sk-bad")
        store.confirmUpload(for: bad)
        let badAns = await AIAssistantService.answerDocumentAsync(
            question: "营收是多少？", text: "【第 1 页】\n2026年营收1234万元。", title: "年报",
            preference: .api, providerID: bad.id, pageCount: 1)
        XCTAssertTrue(badAns.isError, "在线 API 失败必须标记 isError，绝不伪装成正常回答")
        XCTAssertEqual(badAns.engine, .externalAPI, "绝不能静默退回 .extractive 兜底")
        XCTAssertFalse(badAns.grounded)

        let badSum = await AIAssistantService.summarizeDocumentAsync(
            text: "【第 1 页】\n2026年营收1234万元。", title: "年报", pageCount: 1,
            preference: .api, providerID: bad.id)
        XCTAssertNotNil(badSum.errorMessage, "总结失败必须返回明确 errorMessage")
        XCTAssertEqual(badSum.engine, .externalAPI, "总结失败绝不能静默退回 .extractive 兜底")
        store.delete(bad)

        // 2) 直接上传 PDF 原件（不提取文本、不 OCR）端到端测试
        let port = try startMockPDFServer()
        let okProvider = AIAPIProvider(name: "PDFMock", baseURL: "http://127.0.0.1:\(port)/v1", modelID: "gpt-4.1")
        try store.store(okProvider, apiKey: "sk-ok")
        store.confirmUpload(for: okProvider)
        defer { store.delete(okProvider) }

        let pdf = AIPDFAttachment(filename: "report.pdf", data: Data("%PDF-1.4\nfake-bytes".utf8))
        let directAns = await AIAssistantService.answerDocumentAsync(
            question: "总结这份PDF", text: "", title: "report",
            preference: .api, providerID: okProvider.id, pageCount: 3, pdfAttachment: pdf)
        XCTAssertFalse(directAns.isError, "直传 PDF 应成功，实际：\(directAns.answer)")
        XCTAssertEqual(directAns.engine, .externalAPI)
        XCTAssertTrue(directAns.answer.contains("PDF_RECEIVED:report.pdf"), "应实际上传了 PDF 附件：\(directAns.answer)")
        XCTAssertTrue(directAns.answer.contains("PROMPT:总结这份PDF"))
    }

    private func startMockPDFServer() throws -> Int {
        serverProcess?.terminate()
        serverProcess?.waitUntilExit()
        let script = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gerbee-mock-pdf-\(UUID().uuidString).py")
        let code = #"""
        import json, http.server, socketserver, sys
        port = int(sys.argv[1])
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                n = int(self.headers.get('Content-Length', '0'))
                body = json.loads(self.rfile.read(n) or b'{}')
                msgs = body.get('messages', [])
                last = msgs[-1].get('content', '') if msgs else ''
                fname = ''
                prompt = ''
                if isinstance(last, list):
                    for part in last:
                        if part.get('type') == 'file':
                            fname = part.get('file', {}).get('filename', '')
                        elif part.get('type') == 'text':
                            prompt = part.get('text', '')
                else:
                    prompt = str(last)
                content = f"PDF_RECEIVED:{fname} PROMPT:{prompt} [第1页]"
                out = {"choices": [{"message": {"role": "assistant", "content": content}}]}
                data = json.dumps(out).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_GET(self):
                data = json.dumps({"data": [{"id": "gpt-4.1"}]}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def log_message(self, *a):
                pass
        class S(socketserver.TCPServer):
            allow_reuse_address = True
        with S(("127.0.0.1", port), H) as s:
            s.serve_forever()
        """#
        try code.write(to: script, atomically: true, encoding: .utf8)
        let port = Int.random(in: 20000...40000)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script.path, "\(port)"]
        try p.run()
        serverProcess = p
        for _ in 0..<50 {
            if let url = URL(string: "http://127.0.0.1:\(port)/models"),
               (try? awaitURL(url)) != nil {
                return port
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "MockPDF", code: 1, userInfo: [NSLocalizedDescriptionKey: "mock pdf server not started"])
    }

    private var pDummy: AIAPIProvider {
        AIAPIProvider(name: "Dummy", baseURL: "http://127.0.0.1:1/v1", modelID: "m")
    }
}
