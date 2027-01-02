// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import AppKit
@testable import PDFCoreKit
@testable import GerbeePDFApp

final class RichMediaAppRegressionTests: XCTestCase {

    // MARK: - 1. 外部 URL 安全协议白名单

    func testIsSafeExternalURLAllowsOnlyHttpHttpsMailto() {
        // 允许的合法链接
        XCTAssertEqual(
            RichMediaPlayerController.isSafeExternalURL("https://example.com/path?a=1")?.absoluteString,
            "https://example.com/path?a=1"
        )
        XCTAssertEqual(
            RichMediaPlayerController.isSafeExternalURL("HTTP://example.com")?.scheme?.lowercased(),
            "http"
        )
        XCTAssertEqual(
            RichMediaPlayerController.isSafeExternalURL("mailto:user@example.com")?.scheme?.lowercased(),
            "mailto"
        )
        XCTAssertEqual(
            RichMediaPlayerController.isSafeExternalURL("MAILTO:test@example.org")?.scheme?.lowercased(),
            "mailto"
        )
        // 无 scheme 时自动补 https://
        XCTAssertEqual(
            RichMediaPlayerController.isSafeExternalURL("www.example.com/docs")?.absoluteString,
            "https://www.example.com/docs"
        )

        // 严禁的危险协议与畸形输入
        let blocked = [
            "",
            "   ",
            "file:///etc/passwd",
            "FILE:///Applications/Calculator.app",
            "smb://10.0.0.1/share/payload.command",
            "ssh://root@127.0.0.1",
            "javascript:alert(1)",
            "JavaScript:void(0)",
            "gerbeepdf://open?path=/tmp/a.pdf",
            "data:text/html,<script>alert(1)</script>",
            "tel:+123456789",
            "//evil.example.com/path",
            "/Applications/Calculator.app",
            "https://",
            "mailto:",
            "https://example.com/\nX-Header: bad"
        ]
        for raw in blocked {
            XCTAssertNil(RichMediaPlayerController.isSafeExternalURL(raw), "危险或无效链接必须被拦截：\(raw)")
        }
    }

    // MARK: - 2. AppState 富媒体草稿持久化、脏状态与文档级停播隔离

    @MainActor
    func testAppStateRichMediaDraftDirtyStateAndPersistence() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-rm-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pdfURL = tmpDir.appendingPathComponent("sample.pdf")
        try makeSinglePagePDF(to: pdfURL)

        let state = AppState()
        let tab = DocumentTab(state: state)
        state.open(url: pdfURL)
        XCTAssertNotNil(state.document)
        XCTAssertFalse(state.hasUnappliedRichMediaEdits)
        XCTAssertFalse(tab.isDirty)

        // 模拟进入富媒体模式并添加未应用草稿
        state.isRichMediaMode = true
        let btn = RichMediaObject(
            id: "btn-test-1",
            kind: .button,
            pageIndex: 0,
            rect: CGRect(x: 60, y: 120, width: 140, height: 40),
            title: "测试按钮",
            buttonAction: .openURL,
            targetURL: "https://example.com"
        )
        state.richMediaObjectsByPage[0] = [btn]
        state.richMediaModifiedPages.insert(0)
        state.richMediaLoadedURL = pdfURL

        XCTAssertTrue(state.hasUnappliedRichMediaEdits)
        XCTAssertTrue(state.isRichMediaDraftDirty)
        XCTAssertTrue(tab.isDirty, "存在未应用的富媒体草稿时，DocumentTab.isDirty 必须为 true")

        // confirmSaveOrDiscardIfNeeded 必须触发未保存确认钩子
        var promptedTitle: String?
        state.confirmSaveDiscardHandler = { title in
            promptedTitle = title
            return false // 用户点击取消
        }
        XCTAssertFalse(state.confirmSaveOrDiscardIfNeeded(promptTitle: "关闭前确认"))
        XCTAssertEqual(promptedTitle, "关闭前确认")

        // 切换模式时（ShortcutExecutor）若用户取消确认，应留在富媒体模式且草稿保留
        XCTAssertFalse(ShortcutExecutor.perform(.viewReaderMode, state: state))
        XCTAssertTrue(state.isRichMediaMode)
        XCTAssertTrue(state.hasUnappliedRichMediaEdits)

        // 同步提交草稿应写入新快照并清理未应用草稿标记、转入 hasUnsavedChanges
        state.confirmSaveDiscardHandler = nil
        XCTAssertTrue(state.commitRichMediaDraftSynchronously(exitMode: false))
        XCTAssertFalse(state.hasUnappliedRichMediaEdits)
        XCTAssertFalse(state.isRichMediaDraftDirty)
        XCTAssertTrue(state.hasUnsavedChanges)
        XCTAssertEqual(state.richMediaObjectsByPage[0]?.count, 1)

        // 撤销应清空旧草稿缓存，允许重新加载
        state.undo()
        XCTAssertTrue(state.richMediaObjectsByPage.isEmpty)
        XCTAssertNil(state.richMediaLoadedURL)
        XCTAssertFalse(state.hasUnappliedRichMediaEdits)

        state.dispose()
    }

    @MainActor
    func testRichMediaPlayerStopIsScopedByOwnerDocumentID() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-rm-owner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let wavURL = tmpDir.appendingPathComponent("tone.wav")
        try makeTinyWAV(to: wavURL)

        let ownerA = UUID()
        let ownerB = UUID()
        let obj = RichMediaObject(
            id: "snd-owner-test",
            kind: .sound,
            pageIndex: 0,
            rect: CGRect(x: 20, y: 20, width: 160, height: 60),
            title: "测试音频",
            fileName: "tone.wav",
            mimeType: "audio/wav",
            sourceFileURL: wavURL
        )

        let controller = RichMediaPlayerController.shared
        defer { controller.stop() }

        controller.playLocal(url: wavURL, for: obj, ownerDocumentID: ownerA)
        XCTAssertEqual(controller.activeObjectID, obj.id)
        XCTAssertEqual(controller.ownerDocumentID, ownerA)
        XCTAssertNotNil(controller.player)

        // 其他窗口/标签停播不得误杀 ownerA 的播放
        controller.stop(forOwnerDocumentID: ownerB)
        XCTAssertEqual(controller.activeObjectID, obj.id)
        XCTAssertNotNil(controller.player)

        // ownerA 自身停播才真正释放
        controller.stop(forOwnerDocumentID: ownerA)
        XCTAssertNil(controller.activeObjectID)
        XCTAssertNil(controller.ownerDocumentID)
        XCTAssertNil(controller.player)
    }

    @MainActor
    func testReaderOverlayButtonHitTestAndTeardownIsolation() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-rm-overlay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let basePDF = tmpDir.appendingPathComponent("base.pdf")
        let outPDF = tmpDir.appendingPathComponent("with-btn.pdf")
        try makeSinglePagePDF(to: basePDF)

        let btn = RichMediaObject(
            id: "btn-overlay-hit",
            kind: .button,
            pageIndex: 0,
            rect: CGRect(x: 100, y: 200, width: 180, height: 50),
            title: "点我",
            buttonAction: .none
        )
        let draft = RichMediaPageDraft(objectsByPage: [0: [btn]], modifiedPageIndices: [0])
        _ = try PDFRichMediaService.applyDraft(draft, to: basePDF, outputURL: outPDF)

        let state = AppState()
        state.open(url: outPDF)
        let doc = try XCTUnwrap(state.document)

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        let pdfView = PDFView(frame: host.bounds)
        pdfView.document = doc
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        host.addSubview(pdfView)

        let overlay = RichMediaReaderOverlayView(frame: host.bounds)
        host.addSubview(overlay)
        overlay.bind(pdfView: pdfView, state: state)
        overlay.refresh()

        // 等待后台异步 listObjects 完成并同步几何框
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 25_000_000)
            overlay.refresh()
            if let page = doc.page(at: 0) {
                let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: btn.rect, page: page)
                let viewR = pdfView.convert(pdfR, from: page)
                let centerInHost = pdfView.convert(NSPoint(x: viewR.midX, y: viewR.midY), to: host)
                if overlay.hitTest(centerInHost) === overlay {
                    break
                }
            }
        }

        let page = try XCTUnwrap(doc.page(at: 0))
        let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: btn.rect, page: page)
        let viewR = pdfView.convert(pdfR, from: page)
        let centerInHost = pdfView.convert(NSPoint(x: viewR.midX, y: viewR.midY), to: host)
        XCTAssertTrue(overlay.hitTest(centerInHost) === overlay, "阅读态富媒体按钮本体区域必须可被 hitTest 命中")

        // 验证另一个文档正在播放时，本 overlay 的 teardown() / stopInlinePlayer() 不会误杀全局播放器
        let wavURL = tmpDir.appendingPathComponent("other.wav")
        try makeTinyWAV(to: wavURL)
        let otherOwner = UUID()
        let otherSound = RichMediaObject(
            id: "snd-other-win",
            kind: .sound,
            pageIndex: 0,
            rect: CGRect(x: 10, y: 10, width: 120, height: 40),
            title: "其他窗口音频",
            fileName: "other.wav",
            mimeType: "audio/wav",
            sourceFileURL: wavURL
        )
        let controller = RichMediaPlayerController.shared
        defer { controller.stop() }
        controller.playLocal(url: wavURL, for: otherSound, ownerDocumentID: otherOwner)

        overlay.stopInlinePlayer()
        overlay.teardown()
        XCTAssertEqual(controller.activeObjectID, otherSound.id, "未持有播放器的叠加层卸载/停止时绝不能误杀其他窗口的播放")
        XCTAssertNil(overlay.superview)

        state.dispose()
    }

    @MainActor
    func testReaderOverlayVideoCenterHitTestWithoutCornerBadge() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-rm-video-hit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let basePDF = tmpDir.appendingPathComponent("base.pdf")
        let outPDF = tmpDir.appendingPathComponent("with-vid.pdf")
        try makeSinglePagePDF(to: basePDF)

        let fakeMP4 = tmpDir.appendingPathComponent("sample.mp4")
        try Data("ftypisom".utf8 + Data(repeating: 1, count: 1024)).write(to: fakeMP4)

        let vid = RichMediaObject(
            id: "vid-center-hit",
            kind: .video,
            pageIndex: 0,
            rect: CGRect(x: 100, y: 260, width: 280, height: 160),
            title: "居中点击播放视频",
            fileName: "sample.mp4",
            mimeType: "video/mp4",
            sourceFileURL: fakeMP4
        )
        let draft = RichMediaPageDraft(objectsByPage: [0: [vid]], modifiedPageIndices: [0])
        _ = try PDFRichMediaService.applyDraft(draft, to: basePDF, outputURL: outPDF)

        let state = AppState()
        state.open(url: outPDF)
        let doc = try XCTUnwrap(state.document)

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        let pdfView = PDFView(frame: host.bounds)
        pdfView.document = doc
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        host.addSubview(pdfView)

        let overlay = RichMediaReaderOverlayView(frame: host.bounds)
        host.addSubview(overlay)
        overlay.bind(pdfView: pdfView, state: state)
        overlay.refresh()

        let page = try XCTUnwrap(doc.page(at: 0))
        let pdfR = PDFRichMediaService.pdfRect(fromDisplayRect: vid.rect, page: page)
        let viewR = pdfView.convert(pdfR, from: page)
        let centerInHost = pdfView.convert(NSPoint(x: viewR.midX, y: viewR.midY), to: host)
        let outsideInHost = pdfView.convert(NSPoint(x: max(2, viewR.minX - 24), y: viewR.midY), to: host)

        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 25_000_000)
            overlay.refresh()
            if overlay.hitTest(centerInHost) === overlay { break }
        }
        XCTAssertTrue(overlay.hitTest(centerInHost) === overlay, "视频中间蓝色播放按钮区域必须可点击命中")
        XCTAssertNil(overlay.hitTest(outsideInHost), "视频区域外必须穿透给 PDFView 正常选字")
        XCTAssertTrue(overlay.subviews.isEmpty, "阅读态未播放时不应再挂载右上角旧版播放角标子视图")

        overlay.teardown()
        state.dispose()
    }

    @MainActor
    func testReaderOverlayClipsAndDoesNotHitTestAboveViewport() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-rm-clip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let basePDF = tmpDir.appendingPathComponent("base.pdf")
        let outPDF = tmpDir.appendingPathComponent("with-btn-top.pdf")
        try makeSinglePagePDF(to: basePDF)

        let btn = RichMediaObject(
            id: "btn-top-clip",
            kind: .button,
            pageIndex: 0,
            rect: CGRect(x: 100, y: 20, width: 180, height: 80),
            title: "顶部裁剪",
            buttonAction: .none
        )
        let draft = RichMediaPageDraft(objectsByPage: [0: [btn]], modifiedPageIndices: [0])
        _ = try PDFRichMediaService.applyDraft(draft, to: basePDF, outputURL: outPDF)

        let state = AppState()
        state.open(url: outPDF)
        let doc = try XCTUnwrap(state.document)

        let parentHost = NSView(frame: NSRect(x: 0, y: 0, width: 612, height: 900))
        let container = PDFViewportContainerView(frame: NSRect(x: 0, y: 0, width: 612, height: 700))
        parentHost.addSubview(container)

        container.pdfView.document = doc
        container.pdfView.autoScales = false
        container.pdfView.scaleFactor = 1.0

        let overlay = RichMediaReaderOverlayView(frame: container.bounds)
        overlay.bind(pdfView: container.pdfView, state: state)
        container.installOverlay(overlay)
        overlay.refresh()

        XCTAssertTrue(container.clipsToBounds)
        XCTAssertEqual(container.layer?.masksToBounds, true)
        XCTAssertTrue(container.pdfView.clipsToBounds)
        XCTAssertTrue(overlay.clipsToBounds)
        XCTAssertTrue(overlay.superview === container)

        // 把页面滚上去，使按钮上半部分越出视口顶部（进入模拟顶栏 y=720 区域）
        if let sv = container.pdfView.subviews.compactMap({ $0 as? NSScrollView }).first,
           let dv = sv.documentView {
            sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, dv.bounds.height - sv.contentView.bounds.height + 50)))
            sv.reflectScrolledClipView(sv.contentView)
        }
        overlay.refresh()

        // 视口顶部之上的点（y = 740 > container.frame.maxY = 700）绝不能被 overlay 命中
        let aboveViewportPoint = NSPoint(x: 190, y: 740)
        XCTAssertNil(overlay.hitTest(aboveViewportPoint), "越过视口顶部的区域不得被富媒体叠加层拦截")
        // 即使直接用 superview 坐标传入负/越界本地坐标也必须返回 nil
        XCTAssertNil(overlay.hitTest(NSPoint(x: 190, y: -10)))
        XCTAssertNil(overlay.hitTest(NSPoint(x: 190, y: 710)))

        overlay.teardown()
        state.dispose()
    }

    // MARK: - Helpers

    private func makeSinglePagePDF(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "Test", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(box)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private func makeTinyWAV(to url: URL) throws {
        let sampleRate = 8000
        let count = 800
        var pcm = [UInt8](repeating: 0, count: count * 2)
        for i in 0..<count {
            let v = Int16(sin(Double(i) * 0.2) * 8000)
            pcm[i * 2] = UInt8(truncatingIfNeeded: v)
            pcm[i * 2 + 1] = UInt8(truncatingIfNeeded: Int(v) >> 8)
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
    }
}
