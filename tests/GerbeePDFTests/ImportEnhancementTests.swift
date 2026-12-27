// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import CoreGraphics
import AppKit
@testable import PDFCoreKit
@testable import PDFExtrasKit

/// #23 导入增强：WebKit HTML（离线拦截/目录限制）、Markdown 表格/代码块/嵌套列表/引用、
/// 图片→PDF 分派与适配、mm/缩放/纸张、LibreOffice 可选路径、批量与重试。
final class ImportEnhancementTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func testWebKitHTMLConversionOfflineAndBlocksExternal() throws {
        let html = tmp.appendingPathComponent("styled.html")
        let htmlContent = """
        <!doctype html><html><head><meta charset="utf-8"><style>
        h1 { color: #cc0000; } .box { display:flex; gap:8px; } .box div { flex:1; background:#eef; padding:8px; }
        @page { margin: 20mm; }
        </style></head><body>
        <h1>WebKit 标题</h1>
        <p>Chinese 中文 CSS 排版</p>
        <div class="box"><div>Flex A</div><div>Flex B</div></div>
        <img src="http://example.invalid/remote.png">
        <link rel="stylesheet" href="https://example.invalid/remote.css">
        <script>document.write('SCRIPT_RAN')</script>
        </body></html>
        """
        try htmlContent.write(to: html, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("web.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: html, outputURL: out,
                                                     options: .init(pageSize: CGSize(width: 595.28, height: 841.89),
                                                                    margin: 36, htmlEngine: .webkit))
        XCTAssertEqual(pages, 1)
        let doc = try PDFDocumentService.open(url: out)
        let text = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("WebKit 标题"), "WebKit 应渲染中文字体，实际：\(text)")
        XCTAssertTrue(text.contains("Flex A") && text.contains("Flex B"), "CSS flex 双栏内容应渲染")
        XCTAssertFalse(text.contains("SCRIPT_RAN"), "默认禁用 JS，脚本不应执行/输出")
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 595.28, accuracy: 1)
        XCTAssertEqual(size.height, 841.89, accuracy: 1)
    }

    func testHTMLEngineTextFallbackStillWorks() throws {
        let html = tmp.appendingPathComponent("plain.html")
        try "<html><body><h1>标题</h1><p>Fallback 中文</p></body></html>".write(to: html, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("plain.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: html, outputURL: out,
                                                     options: .init(htmlEngine: .text))
        XCTAssertEqual(pages, 1)
        let doc = try PDFDocumentService.open(url: out)
        let text = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("标题"))
    }

    func testHTMLSecurityRewriteAndDirectoryConfinement() {
        let html = "<html><head></head><body><img src=\"pic.png\"><a href=\"https://evil.com/x\">x</a><img src='/abs.png'></body></html>"
        let root = URL(fileURLWithPath: "/tmp/some/dir")
        let rewritten = LocalFileSchemeHandler.rewriteHTML(html, baseDir: root)
        XCTAssertTrue(rewritten.contains("Content-Security-Policy"), "应注入 CSP 阻断外链")
        XCTAssertTrue(rewritten.contains("connect-src 'none'") || rewritten.contains("default-src"))
        XCTAssertTrue(rewritten.contains("gerbeefile://local/pic.png"), "相对资源应重写到受限 scheme")
        XCTAssertTrue(rewritten.contains("https://evil.com/x"), "外链保留原位但将被拦截")

        // 受限 scheme handler 目录限制逻辑：验证静态 isBlockedExternal
        XCTAssertTrue(HTMLToPDFService.isBlockedExternalURL(URL(string: "http://example.com/a.png")))
        XCTAssertTrue(HTMLToPDFService.isBlockedExternalURL(URL(string: "https://example.com/a.png")))
        XCTAssertTrue(HTMLToPDFService.isBlockedExternalURL(URL(string: "file:///etc/passwd")))
        XCTAssertFalse(HTMLToPDFService.isBlockedExternalURL(URL(string: "about:blank")))
        XCTAssertFalse(HTMLToPDFService.isBlockedExternalURL(URL(string: "data:image/png;base64,AAAA")))
    }

    func testMarkdownTablesCodeNestedListsBlockquotes() throws {
        let md = tmp.appendingPathComponent("doc.md")
        let content = """
        # 标题一

        > 引用第一行
        > 引用第二行

        | 姓名 | 金额 | 备注 |
        |------|-----:|------|
        | 张三 | 100 | 测试 |
        | 李四 | 2000 | 中文 |

        ```
        let x = 1
        print(x)
        ```

        - 一级项
          - 二级项
            - 三级项
        1. 有序一
        2. 有序二
        """
        try content.write(to: md, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("doc.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: md, outputURL: out)
        XCTAssertGreaterThanOrEqual(pages, 1)
        let doc = try PDFDocumentService.open(url: out)
        let text = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("标题一"))
        XCTAssertTrue(text.contains("引用第一行"))
        XCTAssertTrue(text.contains("张三") && text.contains("2000"), "Markdown 表格内容应渲染")
        XCTAssertTrue(text.contains("let x = 1"), "围栏代码块应保留代码")
        XCTAssertTrue(text.contains("一级项") && text.contains("二级项") && text.contains("三级项"), "嵌套列表应保留全部层级文字")
        XCTAssertTrue(text.contains("有序一"))
    }

    func testImageDispatchAndFitModes() throws {
        // 构造 400x200 PNG
        let imgURL = tmp.appendingPathComponent("pic.png")
        let ctx = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let img = ctx.makeImage()!
        let rep = NSBitmapImageRep(cgImage: img)
        try rep.representation(using: .png, properties: [:])!.write(to: imgURL)

        XCTAssertEqual(PDFImportService.kind(for: imgURL), .image)
        // contain → 1 页 A4
        let out1 = tmp.appendingPathComponent("contain.pdf")
        XCTAssertEqual(try PDFImportService.importToPDF(inputURL: imgURL, outputURL: out1,
                                                        options: .init(pageSize: CGSize(width: 595.28, height: 841.89), margin: 20, imageFit: .contain)), 1)
        let s1 = try PDFDocumentService.open(url: out1).page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(s1.width, 595.28, accuracy: 1)
        XCTAssertEqual(s1.height, 841.89, accuracy: 1)
        // original → 页面尺寸=图片像素尺寸
        let out2 = tmp.appendingPathComponent("orig.pdf")
        XCTAssertEqual(try PDFImportService.importToPDF(inputURL: imgURL, outputURL: out2,
                                                        options: .init(imageFit: .original)), 1)
        let s2 = try PDFDocumentService.open(url: out2).page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(s2, CGSize(width: 400, height: 200))
        // cover → 1 页 A4
        let out3 = tmp.appendingPathComponent("cover.pdf")
        XCTAssertEqual(try PDFImportService.importToPDF(inputURL: imgURL, outputURL: out3,
                                                        options: .init(pageSize: CGSize(width: 595.28, height: 841.89), margin: 20, imageFit: .cover)), 1)
    }

    func testPaperScaleAndOptions() throws {
        let txt = tmp.appendingPathComponent("hello.txt")
        try "Hello world 中文测试\n第二行".write(to: txt, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("scaled.pdf")
        let pages = try PDFImportService.importToPDF(inputURL: txt, outputURL: out,
                                                     options: .init(pageSize: CGSize(width: 419.53, height: 595.28),
                                                                    margin: 20, fontSize: 14, scale: 1.5))
        XCTAssertEqual(pages, 1)
        let doc = try PDFDocumentService.open(url: out)
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 419.53, accuracy: 1)
        XCTAssertEqual(size.height, 595.28, accuracy: 1)
        XCTAssertEqual(LengthUnit.parsePoints("10mm") ?? 0, 28.3465, accuracy: 0.001)
    }
}

extension ImportEnhancementTests {
    func testHTMLRewriteCSPAdaptsToJavaScriptOptionAndCountsExternal() {
        let html = """
        <html><head><title>T</title><link rel="stylesheet" href="https://cdn.example.com/a.css"></head>
        <body><img src="https://cdn.example.com/x.png"><p>Hi</p></body></html>
        """
        let off = LocalFileSchemeHandler.rewriteHTML(html, baseDir: URL(fileURLWithPath: "/tmp"), allowJavaScript: false)
        XCTAssertTrue(off.contains("script-src 'none'"), "未允许 JS 时 CSP 应保持 script-src 'none'")
        let on = LocalFileSchemeHandler.rewriteHTML(html, baseDir: URL(fileURLWithPath: "/tmp"), allowJavaScript: true)
        XCTAssertTrue(on.contains("'unsafe-inline'"), "允许 JS 时 CSP 应放开内联脚本")
        XCTAssertTrue(on.contains("connect-src 'none'"), "外联仍应被阻断")
        let refs = LocalFileSchemeHandler.externalReferences(in: html)
        XCTAssertEqual(refs.count, 2, "应静态扫描到 2 个外部引用，实际：\(refs)")
        XCTAssertTrue(refs.contains("https://cdn.example.com/x.png"))
    }

    func testMarkdownEmbedsLocalImageViaBaseDir() throws {
        let dir = tmp.appendingPathComponent("mdimg")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 写一张本地 PNG
        let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        try png.write(to: dir.appendingPathComponent("pic.png"))
        let md = "# 标题\n\n这是正文\n\n![示例](pic.png)\n\n结尾"
        let attr = MarkdownRenderer.render(md, fontSize: 14, baseDir: dir)
        var foundAttachment = false
        attr.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attr.length)) { value, _, _ in
            if value != nil { foundAttachment = true }
        }
        XCTAssertTrue(foundAttachment, "Markdown 本地图片应嵌入为附件")
    }

    func testInvoiceTrimWhitespaceCropsContent() throws {
        // 构造含大量白边、中心有小块内容的页面，验证 trimWhitespace 裁白边返回更小包围盒
        let src = tmp.appendingPathComponent("inv-blank.pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 400)
        let ctx = CGContext(src as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(box)
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 250, y: 150, width: 100, height: 60))
        ctx.endPDFPage(); ctx.closePDF()
        let doc = try PDFDocumentService.open(url: src)
        let page = doc.page(at: 0)!
        let bbox = InvoiceService.contentBoundingBox(page: page, displaySize: CGSize(width: 600, height: 400))
        XCTAssertNotNil(bbox)
        XCTAssertLessThan(bbox!.width, 300, "裁白边后宽度应明显小于整页")
        XCTAssertLessThan(bbox!.height, 200, "裁白边后高度应明显小于整页")
    }
}
