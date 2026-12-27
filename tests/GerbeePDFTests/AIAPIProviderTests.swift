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

    private var pDummy: AIAPIProvider {
        AIAPIProvider(name: "Dummy", baseURL: "http://127.0.0.1:1/v1", modelID: "m")
    }
}
