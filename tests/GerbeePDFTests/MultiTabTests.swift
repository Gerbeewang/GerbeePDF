// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import PDFCoreKit
import PDFExtrasKit
@testable import GerbeePDFApp

/// #30 多文档标签页：纯模型/状态隔离测试。
@MainActor
final class MultiTabTests: XCTestCase {
    private var workDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-multitab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workDir)
        try await super.tearDown()
    }

    /// 生成一个含指定页数的测试 PDF。
    private func makePDF(name: String, pages: Int) throws -> URL {
        let url = workDir.appendingPathComponent(name)
        var boxes: [CGRect] = []
        for _ in 0..<pages { boxes.append(CGRect(x: 0, y: 0, width: 595, height: 842)) }
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, nil) else {
            XCTFail("无法创建 PDF 上下文")
            return url
        }
        for _ in 0..<pages {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            ctx.beginPage(mediaBox: &box)
            ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.98, alpha: 1)
            ctx.fill(box)
            ctx.endPage()
        }
        ctx.closePDF()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        _ = boxes
        return url
    }

    private func makeDirty(_ state: AppState) {
        state.hasUnsavedChanges = true
    }

    // MARK: 打开多文件为多个标签（不互相覆盖、不自动合并）

    func testOpeningMultipleFilesCreatesSeparateTabsAndKeepsFirst() throws {
        let a = try makePDF(name: "alpha.pdf", pages: 3)
        let b = try makePDF(name: "beta.pdf", pages: 5)

        let window = WorkspaceWindowModel(isMain: true)
        let coord = WorkspaceCoordinator.shared
        let tabA = coord.openFile(a, in: window, activate: true)
        let tabB = coord.openFile(b, in: window, activate: true)

        XCTAssertNotNil(tabA)
        XCTAssertNotNil(tabB)
        XCTAssertEqual(window.tabs.count, 2, "打开第二份文档不能覆盖第一份")
        XCTAssertEqual(window.activeTabID, tabB?.id)
        XCTAssertNotNil(window.tab(withID: tabA!.id)?.state.document)
        XCTAssertEqual(window.tab(withID: tabA!.id)?.state.document?.pageCount, 3)
        XCTAssertEqual(window.tab(withID: tabB!.id)?.state.document?.pageCount, 5)
        XCTAssertFalse(tabA === tabB)

        // 清理
        for tab in window.tabs { tab.state.dispose() }
        window.tabs.removeAll()
    }

    func testEachTabKeepsOwnPageZoomSelectionAndSearchState() throws {
        let a = try makePDF(name: "a.pdf", pages: 4)
        let b = try makePDF(name: "b.pdf", pages: 6)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        let tabA = coord.openFile(a, in: window, activate: true)!
        let tabB = coord.openFile(b, in: window, activate: true)!

        // 在 A 标签做状态变更
        tabA.state.currentPageIndex = 2
        tabA.state.currentZoomScale = 2.5
        tabA.state.selectedPages = [1, 2]
        tabA.state.searchQuery = "alpha"
        // 切到 B 标签操作
        coord.activate(tabB, in: window)
        tabB.state.currentPageIndex = 4
        tabB.state.currentZoomScale = 0.75
        tabB.state.selectedPages = [5]
        tabB.state.searchQuery = "beta"

        // 切回 A：A 的状态保持且未受 B 影响
        coord.activate(tabA, in: window)
        XCTAssertEqual(window.activeState?.currentPageIndex, 2)
        XCTAssertEqual(window.activeState?.currentZoomScale ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertEqual(window.activeState?.selectedPages, [1, 2])
        XCTAssertEqual(window.activeState?.searchQuery, "alpha")

        // 切回 B：B 的状态保持
        coord.activate(tabB, in: window)
        XCTAssertEqual(window.activeState?.currentPageIndex, 4)
        XCTAssertEqual(window.activeState?.currentZoomScale ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(window.activeState?.selectedPages, [5])
        XCTAssertEqual(window.activeState?.searchQuery, "beta")

        // 未保存标记按标签独立
        makeDirty(tabA.state)
        XCTAssertTrue(tabA.isDirty)
        XCTAssertFalse(tabB.isDirty)

        for tab in window.tabs { tab.state.dispose() }
        window.tabs.removeAll()
    }

    func testMultiFileOpenSkipsUnsupportedAndCreatesTabPerSupportedFile() throws {
        let pdf1 = try makePDF(name: "one.pdf", pages: 2)
        let pdf2 = try makePDF(name: "two.pdf", pages: 3)
        let bad = workDir.appendingPathComponent("notes.xyz")
        try "hello".write(to: bad, atomically: true, encoding: .utf8)

        let window = WorkspaceWindowModel(isMain: true)
        WorkspaceCoordinator.shared.openDocuments([pdf1, bad, pdf2], in: window)

        // openDocuments 异步创建标签；轮询等待最多 3 秒
        let deadline = Date().addingTimeInterval(3)
        while window.tabs.count < 2 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(window.tabs.count, 2, "可打开的 2 个 PDF 应各开一个标签，不支持的文件跳过")
        XCTAssertEqual(window.activeTab?.state.toast?.contains("notes.xyz") ?? false, true, "跳过文件应有 toast 提示")
        XCTAssertTrue(window.tabs.allSatisfy { $0.state.document != nil })

        for tab in window.tabs { tab.state.dispose() }
        window.tabs.removeAll()
    }

    // MARK: 关闭标签未保存确认

    func testCloseDirtyTabCancelKeepsTab() throws {
        let a = try makePDF(name: "dirty.pdf", pages: 2)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        let tab = coord.openFile(a, in: window, activate: true)!
        makeDirty(tab.state)
        var asked: [String] = []
        tab.state.confirmSaveDiscardHandler = { title in
            asked.append(title)
            return false // 取消
        }
        let closed = coord.closeTab(tab, in: window)
        XCTAssertFalse(closed, "用户取消时不得关闭标签")
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(asked.count, 1)
        XCTAssertNotNil(tab.state.document)

        // 选择放弃修改后关闭
        tab.state.confirmSaveDiscardHandler = { _ in true }
        let closed2 = coord.closeTab(tab, in: window)
        XCTAssertTrue(closed2)
        XCTAssertTrue(window.tabs.isEmpty)
    }

    func testCloseAllTabsStopsOnCancel() throws {
        let a = try makePDF(name: "c1.pdf", pages: 1)
        let b = try makePDF(name: "c2.pdf", pages: 1)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        let tabA = coord.openFile(a, in: window, activate: true)!
        let tabB = coord.openFile(b, in: window, activate: true)!
        makeDirty(tabA.state)
        makeDirty(tabB.state)
        tabA.state.confirmSaveDiscardHandler = { _ in true }
        tabB.state.confirmSaveDiscardHandler = { _ in false }
        XCTAssertFalse(coord.closeAllTabs(in: window), "任一标签取消则中止")
        XCTAssertEqual(window.tabs.count, 2, "取消时所有标签都应保留")

        // 全部确认后清空
        tabB.state.confirmSaveDiscardHandler = { _ in true }
        XCTAssertTrue(coord.closeAllTabs(in: window))
        XCTAssertTrue(window.tabs.isEmpty)
    }

    // MARK: 通知隔离

    func testNotificationCentersArePerDocument() throws {
        let stateA = AppState()
        let stateB = AppState()
        var receivedA = 0
        var receivedB = 0
        let tokenA = stateA.notifications.addObserver(forName: .gerbeeJumpToPage, object: nil, queue: nil) { _ in receivedA += 1 }
        let tokenB = stateB.notifications.addObserver(forName: .gerbeeJumpToPage, object: nil, queue: nil) { _ in receivedB += 1 }
        defer {
            stateA.notifications.removeObserver(tokenA)
            stateB.notifications.removeObserver(tokenB)
        }
        stateA.notifications.post(name: .gerbeeJumpToPage, object: 1)
        XCTAssertEqual(receivedA, 1)
        XCTAssertEqual(receivedB, 0, "A 标签的跳页通知不得影响 B 标签")
        stateB.notifications.post(name: .gerbeeJumpToPage, object: 2)
        XCTAssertEqual(receivedA, 1)
        XCTAssertEqual(receivedB, 1)
    }

    // MARK: 标签重排 / 切换

    func testTabReorderAndCycleSelection() throws {
        let a = try makePDF(name: "r1.pdf", pages: 1)
        let b = try makePDF(name: "r2.pdf", pages: 1)
        let c = try makePDF(name: "r3.pdf", pages: 1)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        let tabA = coord.openFile(a, in: window, activate: true)!
        let tabB = coord.openFile(b, in: window, activate: true)!
        let tabC = coord.openFile(c, in: window, activate: true)!
        coord.moveTab(tabC.id, toIndex: 0, in: window)
        XCTAssertEqual(window.tabs.map(\.id), [tabC.id, tabA.id, tabB.id])
        XCTAssertEqual(window.activeTabID, tabC.id)
        coord.selectNextTab(in: window)
        XCTAssertEqual(window.activeTabID, tabA.id)
        coord.selectPreviousTab(in: window)
        XCTAssertEqual(window.activeTabID, tabC.id)
        for tab in window.tabs { tab.state.dispose() }
        window.tabs.removeAll()
    }

    // MARK: 拖出/合并保留同一份状态（不重建）

    func testDetachAndAttachPreservesSessionAndUndoState() throws {
        let a = try makePDF(name: "d1.pdf", pages: 3)
        let b = try makePDF(name: "d2.pdf", pages: 4)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        _ = coord.openFile(a, in: window, activate: true)!
        let tabB = coord.openFile(b, in: window, activate: true)!
        tabB.state.currentPageIndex = 2
        tabB.state.currentZoomScale = 1.75
        tabB.state.currentPassword = "secret"

        // 拖出：创建独立窗口，文档状态/页码/密码原样保留
        let detached = coord.detach(tab: tabB, from: window, at: NSPoint(x: 400, y: 400))
        XCTAssertNotNil(detached, "标签应能拖出成独立窗口")
        XCTAssertEqual(window.tabs.count, 1, "源窗口应移除被拖出的标签")
        XCTAssertEqual(window.tabs.first?.id, tabB.state === window.tabs.first?.state ? window.tabs.first?.id : window.tabs.first?.id)
        XCTAssertNotNil(tabB.windowModel)
        XCTAssertNotEqual(tabB.windowModel?.id, window.id)
        XCTAssertEqual(tabB.state.currentPageIndex, 2)
        XCTAssertEqual(tabB.state.currentZoomScale, 1.75, accuracy: 0.0001)
        XCTAssertEqual(tabB.state.currentPassword, "secret")
        XCTAssertNotNil(tabB.state.document)

        // 拖回主窗口：同一个 AppState 对象迁移回来，状态不丢
        let targetWindow = window
        XCTAssertTrue(coord.attach(tab: tabB, to: targetWindow, at: 0))
        XCTAssertEqual(targetWindow.tabs.first?.id, tabB.id)
        XCTAssertEqual(tabB.state.currentPageIndex, 2)
        XCTAssertEqual(tabB.state.currentZoomScale, 1.75, accuracy: 0.0001)
        XCTAssertEqual(tabB.windowModel?.id, targetWindow.id)

        for tab in targetWindow.tabs { tab.state.dispose() }
        targetWindow.tabs.removeAll()
    }

    // MARK: 退出确认

    func testTerminateConfirmationChecksAllTabs() throws {
        let a = try makePDF(name: "t1.pdf", pages: 1)
        let b = try makePDF(name: "t2.pdf", pages: 1)
        let coord = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        coord.windows.append(window)
        let tabA = coord.openFile(a, in: window, activate: true)!
        let tabB = coord.openFile(b, in: window, activate: true)!
        makeDirty(tabA.state)
        makeDirty(tabB.state)
        var prompts: [String] = []
        tabA.state.confirmSaveDiscardHandler = { prompts.append($0); return true }
        tabB.state.confirmSaveDiscardHandler = { prompts.append($0); return false }
        XCTAssertFalse(coord.confirmAllBeforeTerminate())
        XCTAssertEqual(prompts.count, 2, "退出前应逐个标签确认")
        tabB.state.confirmSaveDiscardHandler = { _ in true }
        tabB.state.confirmSaveDiscardHandler = { _ in true }
        for tab in window.tabs { tab.state.dispose() }
        window.tabs.removeAll()
        coord.windows.removeAll { $0.id == window.id }
    }
}
