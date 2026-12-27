// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import AppKit
import WebKit
import CoreGraphics
import PDFKit

/// 离线安全的 HTML → PDF 服务（WKWebView 高保真渲染）。
///
/// 安全设计（必须同步满足）：
/// 1. 只允许加载本地 `file://` HTML，且 `loadFileURL(_:allowingReadAccessTo:)` 限制到 HTML 所在目录；
/// 2. 自定义 WKURLSchemeHandler / WKContentRuleList 拦截全部 `http(s)` 请求（含 CSS/图片/字体/脚本），
///    不发起任何外联；被拦截的外链资源数量通过 `blockedRequestCount` 返回；
/// 3. 禁用 JS（可选，默认关闭以保留静态排版；也可开启但网络仍被拦截）；
/// 4. 设置超时与加载失败错误提示。
///
/// 注意：WKWebView 必须在主线程创建与使用，所以整个类标注 `@MainActor`。
@MainActor
public final class HTMLToPDFService: NSObject, WKNavigationDelegate {

    public struct Options: Sendable {
        /// 纸张尺寸（pt，纵向基准；landscape 时交换）
        public var pageSize: CGSize
        public var landscape: Bool
        /// 页边距（pt）
        public var margin: CGFloat
        /// 缩放比例（1.0 = 100%）
        public var scale: CGFloat
        /// 是否允许 JS（网络仍被拦截）
        public var allowJavaScript: Bool
        /// 超时秒数
        public var timeout: TimeInterval

        public init(pageSize: CGSize = CGSize(width: 595.28, height: 841.89), landscape: Bool = false,
                    margin: CGFloat = 36, scale: CGFloat = 1.0, allowJavaScript: Bool = false,
                    timeout: TimeInterval = 30) {
            self.pageSize = pageSize
            self.landscape = landscape
            self.margin = max(0, margin)
            self.scale = max(0.3, min(scale, 3.0))
            self.allowJavaScript = allowJavaScript
            self.timeout = timeout
        }
    }

    public struct Result: Sendable {
        public var pageCount: Int
        /// 被拦截的外链资源请求数量（>0 表示 HTML 里含远程资源，已阻止外联）
        public var blockedRequestCount: Int
        public var blockedURLs: [String]
    }

    public enum HTMLError: Error, LocalizedError {
        case notFound(String)
        case loadFailed(String)
        case timeout
        case createPDFFailed

        public var errorDescription: String? {
            switch self {
            case .notFound(let p): return "HTML 文件不存在：\(p)"
            case .loadFailed(let m): return "HTML 加载失败：\(m)"
            case .timeout: return "HTML 渲染超时"
            case .createPDFFailed: return "HTML 转 PDF 失败"
            }
        }
    }

    public private(set) var blockedRequestCount = 0
    public private(set) var blockedURLs: [String] = []
    /// HTML 源码中静态扫描到的外链资源（CSP/decidePolicyFor 双保险拦截后仍应计入报告）
    private var staticBlockedURLs: [String] = []
    private var continuation: CheckedContinuation<Swift.Void, Error>?
    private var didResolve = false

    /// 把本地 HTML 文件高保真转为 PDF（离线安全）。
    /// 必须在主线程调用（@MainActor）。
    public static func convert(htmlURL: URL, outputURL: URL, options: Options = Options(),
                               progress: ProgressHandler? = nil) async throws -> Result {
        guard FileManager.default.fileExists(atPath: htmlURL.path) else {
            throw HTMLError.notFound(htmlURL.path)
        }
        let service = HTMLToPDFService()
        return try await service.run(htmlURL: htmlURL, outputURL: outputURL, options: options, progress: progress)
    }

    private func run(htmlURL: URL, outputURL: URL, options: Options, progress: ProgressHandler?) async throws -> Result {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = options.allowJavaScript
        // 自定义 scheme handler 拦截文件读取：只允许 html 所在目录内的文件
        let baseDir = htmlURL.deletingLastPathComponent().standardizedFileURL
        let handler = LocalFileSchemeHandler(allowedRoot: baseDir)
        config.setURLSchemeHandler(handler, forURLScheme: "gerbeefile")
        // 不持久化任何网站数据
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        // 内容规则列表自动拦截 http/https（WKContentRuleListStore 需要在已编译/可编译后才能用；
        // 这里用 navigationDelegate decidePolicyFor 做最终拦截，双保险）
        // 统一排版宽度：纸张内容区 pt → CSS px（96/72），与 configPDF.rect.width 完全一致，避免固定 800 导致裁宽
        let pageW0 = options.landscape ? options.pageSize.height : options.pageSize.width
        let contentWidthPt = max(72, pageW0 - options.margin * 2)
        let contentWidthCSS = contentWidthPt * 96.0 / 72.0 * options.scale
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: contentWidthCSS, height: 1000), configuration: config)
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.isHidden = true
        self.webView = view
        self.baseDir = baseDir
        self.options = options

        // 读取本地 HTML 文本并改写相对资源为受限 scheme（避免 WKWebView 默认加载本地任意文件）
        let rawHTML = try String(contentsOf: htmlURL, encoding: .utf8)
        let localized = LocalFileSchemeHandler.rewriteHTML(rawHTML, baseDir: baseDir, allowJavaScript: options.allowJavaScript)
        // 静态扫描 http(s) 外链资源（img/src、link/href、@import、url(...)），CSP 会拦截并计入统计
        staticBlockedURLs = LocalFileSchemeHandler.externalReferences(in: rawHTML)
        blockedURLs = staticBlockedURLs
        blockedRequestCount = max(blockedRequestCount, staticBlockedURLs.count)
        let baseURL = URL(string: "gerbeefile://local/\(htmlURL.lastPathComponent)")!
        // 写到同目录临时文件由受限 scheme 提供？直接 loadHTMLString 并重写资源路径到 gerbeefile scheme
        view.loadHTMLString(localized, baseURL: baseURL)

        let timeout = options.timeout
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Swift.Void, Error>) in
            self.continuation = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(HTMLError.timeout))
            }
        }
        progress?(0.6)
        // 等待渲染稳定
        try? await Task.sleep(nanoseconds: 250_000_000)

        let pageW = options.landscape ? options.pageSize.height : options.pageSize.width
        let pageH = options.landscape ? options.pageSize.width : options.pageSize.height
        let configPDF = WKPDFConfiguration()
        // 让页面宽度匹配纸张（WKWebView 按 CSS 像素 96dpi 渲染）
        let scale = options.scale
        configPDF.rect = CGRect(x: 0, y: 0, width: (pageW - options.margin * 2) * scale, height: pageH * scale)
        let pdfData: Data
        do {
            pdfData = try await view.pdf(configuration: configPDF)
        } catch {
            throw HTMLError.createPDFFailed
        }
        guard !pdfData.isEmpty else { throw HTMLError.createPDFFailed }
        progress?(0.85)

        // 若页面高度超过单页高度，WKWebView.pdf(configuration:) 默认只输出 rect 区域；
        // 为了分页完整，先测量内容总高度，再分段截取并合并。
        let contentHeight: CGFloat = await measureContentHeight(view: view)
        let finalData: Data
        if contentHeight > configPDF.rect!.height + 2 {
            finalData = try await multiPagePDF(view: view, data: pdfData, contentHeight: contentHeight,
                                               config: configPDF, pageH: pageH)
        } else {
            finalData = pdfData
        }
        // 写入输出（若多页则已分页）
        try finalData.write(to: outputURL, options: .atomic)
        progress?(1.0)
        let pageCount = PDFDocument(data: finalData)?.pageCount ?? 1
        return Result(pageCount: pageCount, blockedRequestCount: blockedRequestCount, blockedURLs: blockedURLs)
    }

    private var webView: WKWebView?
    private var baseDir: URL?
    private var options: Options = Options()

    private func measureContentHeight(view: WKWebView) async -> CGFloat {
        await withCheckedContinuation { cont in
            view.evaluateJavaScript("document.documentElement.scrollHeight") { result, _ in
                cont.resume(returning: CGFloat((result as? NSNumber)?.doubleValue ?? 0))
            }
        }
    }

    /// 超过一页时的简易分页：按页高逐段 createPDF（rect 平移）后合并为多页 PDF。
    private func multiPagePDF(view: WKWebView, data: Data, contentHeight: CGFloat,
                              config: WKPDFConfiguration, pageH: CGFloat) async throws -> Data {
        let rectW = config.rect!.width
        let rectH = config.rect!.height
        // 分页：先等待 WebKit 按 print CSS（page-break-inside: avoid）完成排版；仍超出时按页高切片，
        // 每片之间保留上下边距带，避免把文字行从中间硬切。
        let marginPx = options.margin * 96.0 / 72.0
        let usableH = max(32, rectH - marginPx * 2)
        let total = max(1, Int(ceil(contentHeight / usableH)))
        guard total > 1 else { return data }
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-html-pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        var urls: [URL] = []
        for i in 0..<min(total, 200) {
            let cfg = WKPDFConfiguration()
            cfg.rect = CGRect(x: 0, y: CGFloat(i) * usableH, width: rectW, height: rectH)
            do {
                let part = try await view.pdf(configuration: cfg)
                let u = tmpDir.appendingPathComponent("p\(i).pdf")
                try part.write(to: u)
                urls.append(u)
            } catch { break }
        }
        guard urls.count > 1 else { return data }
        let merged = tmpDir.appendingPathComponent("merged.pdf")
        try PDFDocumentService.merge(inputs: urls, outputURL: merged)
        return try Data(contentsOf: merged)
    }

    private func finish(_ result: Swift.Result<Swift.Void, Error>) {
        guard !didResolve else { return }
        didResolve = true
        let c = continuation
        continuation = nil
        c?.resume(with: result)
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(HTMLError.loadFailed(error.localizedDescription)))
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(HTMLError.loadFailed(error.localizedDescription)))
    }

    /// 网络拦截：只允许 gerbeefile:// 与 about:blank/data；其余 http/https/ftp 一律取消并计数。
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        if isBlockedExternal(url) {
            blockedRequestCount += 1
            if let s = url?.absoluteString, !blockedURLs.contains(s) { blockedURLs.append(s) }
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func isBlockedExternal(_ url: URL?) -> Bool {
        Self.isBlockedExternalURL(url)
    }

    /// 静态版本：网络与任意 file:// 一律拦截（仅 gerbeefile:// 受限目录与内联 data/about 允许）。
    nonisolated public static func isBlockedExternalURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" || scheme == "ftp" || scheme == "ws" || scheme == "wss" { return true }
        if scheme == "file" { return true }
        return false
    }
}

/// 受限本地文件 scheme handler：只从 HTML 所在目录读取资源，拒绝越权路径。
final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    let allowedRoot: URL

    init(allowedRoot: URL) {
        self.allowedRoot = allowedRoot.standardizedFileURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "GerbeeHTML", code: 400))
            return
        }
        // gerbeefile://local/<relative-path>
        var relativePath = url.path
        if relativePath.hasPrefix("/") { relativePath.removeFirst() }
        // 防目录穿越
        let candidate = allowedRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard candidate.path.hasPrefix(allowedRoot.path + "/") || candidate.path == allowedRoot.path else {
            urlSchemeTask.didFailWithError(NSError(domain: "GerbeeHTML", code: 403,
                                                   userInfo: [NSLocalizedDescriptionKey: "拒绝读取可读目录之外的文件"]))
            return
        }
        guard let data = try? Data(contentsOf: candidate) else {
            urlSchemeTask.didFailWithError(NSError(domain: "GerbeeHTML", code: 404))
            return
        }
        let mime = Self.mimeType(for: candidate.pathExtension.lowercased())
        let response = URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    /// 提取 HTML 中的 http(s) 外部引用（用于离线拦截统计）。
    static func externalReferences(in html: String) -> [String] {
        let pattern = #"(?:src|href|url)\s*[=(]\s*[\"']?(https?://[^\"'>)\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var out: [String] = []
        var seen = Set<String>()
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let u = ns.substring(with: m.range(at: 1))
            if seen.insert(u).inserted { out.append(u) }
        }
        return out
    }

    static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js": return "application/javascript"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        default: return "application/octet-stream"
        }
    }

    /// 改写 HTML 里的相对资源路径为受限 gerbeefile:// 协议；外链 http(s) 保留但会被导航委托/资源加载拦截。
    static func rewriteHTML(_ html: String, baseDir: URL, allowJavaScript: Bool = false) -> String {
        // 注入 <base> 与 CSP 阻断外链（双保险：CSP 让 WebKit 直接不发起 http(s) 请求）；
        // 允许 JS 时放开内联脚本，但 connect-src/http 仍保持阻断。
        let scriptPolicy = allowJavaScript ? "script-src 'self' gerbeefile: 'unsafe-inline'" : "script-src 'none'"
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'self' gerbeefile: data: blob:; img-src 'self' gerbeefile: data: blob:; style-src 'self' gerbeefile: 'unsafe-inline'; font-src 'self' gerbeefile: data:; \(scriptPolicy); connect-src 'none'; frame-src 'none'\">"
        // 把 src="xxx.png" / href="style.css" 等相对路径改写为 gerbeefile://local/xxx.png
        var out = html
        out = out.replacingOccurrences(of: "src=\"", with: "src=\"gerbeefile://local/")
        out = out.replacingOccurrences(of: "src='", with: "src='gerbeefile://local/")
        out = out.replacingOccurrences(of: "href=\"", with: "href=\"gerbeefile://local/")
        out = out.replacingOccurrences(of: "href='", with: "href='gerbeefile://local/")
        // 修正被误改的绝对 URL（http/https/data/file/gerbeefile 已有协议）
        out = out.replacingOccurrences(of: "gerbeefile://local/http://", with: "http://")
        out = out.replacingOccurrences(of: "gerbeefile://local/https://", with: "https://")
        out = out.replacingOccurrences(of: "gerbeefile://local/data:", with: "data:")
        out = out.replacingOccurrences(of: "gerbeefile://local/file://", with: "file://")
        out = out.replacingOccurrences(of: "gerbeefile://local/gerbeefile://", with: "gerbeefile://")
        out = out.replacingOccurrences(of: "gerbeefile://local/#", with: "#")
        // 注入排版样式：统一内容宽度、自动换行、打印分页不腰斩文本行
        let printStyle = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>html,body{width:100%;margin:0;padding:0;overflow-wrap:break-word;word-break:break-word}img,table,pre,blockquote{max-width:100%;page-break-inside:avoid;break-inside:avoid}p,li,h1,h2,h3,h4,h5,h6{orphans:2;widows:2}</style>"
        if let range = out.range(of: "<head", options: .caseInsensitive) {
            if let close = out[range.lowerBound...].firstIndex(of: ">") {
                let insertAt = out.index(after: close)
                out.insert(contentsOf: csp + printStyle, at: insertAt)
            }
        } else {
            out = csp + out
        }
        _ = baseDir
        return out
    }
}
