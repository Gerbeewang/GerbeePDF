// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import PDFKit
import PDFCoreKit
import PDFExtrasKit
import ImageIO
import UniformTypeIdentifiers
@testable import GerbeePDFApp

/// #30 多文档标签页：纯模型/状态隔离测试。
@MainActor
final class MultiTabTests: XCTestCase {
    private var workDir: URL!
    private var registeredTestWindows: [WorkspaceWindowModel] = []

    override func setUp() async throws {
        try await super.setUp()
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-multitab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        let coordinator = WorkspaceCoordinator.shared
        for window in registeredTestWindows {
            window.fallbackState?.dispose()
            window.tabs.forEach { $0.state.dispose() }
            window.tabs.removeAll()
            coordinator.windows.removeAll { $0 === window }
        }
        registeredTestWindows.removeAll()
        _ = coordinator.consumeTerminateConfirmed()
        try? FileManager.default.removeItem(at: workDir)
        try await super.tearDown()
    }

    private func register(_ window: WorkspaceWindowModel) {
        guard !WorkspaceCoordinator.shared.windows.contains(where: { $0 === window }) else { return }
        WorkspaceCoordinator.shared.windows.append(window)
        registeredTestWindows.append(window)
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

    // MARK: 合并结果未保存生命周期

    private func makeImage(name: String, frames: Int = 1) throws -> URL {
        let url = workDir.appendingPathComponent(name)
        let type = frames > 1 ? UTType.tiff.identifier : UTType.png.identifier
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, frames, nil))
        for frame in 0..<frames {
            let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 100, bitsPerComponent: 8,
                                                bytesPerRow: 80 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: CGFloat(frame + 1) / CGFloat(frames + 1), green: 0.4, blue: 0.7, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func sourceFiles() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: workDir.path))
    }

    private func merge(_ inputs: [URL], host: AppState, window: WorkspaceWindowModel,
                       outputURL: URL? = nil) async throws -> DocumentTab {
        let finished = expectation(description: "合并生成新标签")
        register(window)
        host.windowModel = window
        if !window.tabs.contains(where: { $0.state === host }) { window.fallbackState = host }
        let before = window.tabs.map(\.id)
        host.mergeDocuments(inputs: inputs, outputURL: outputURL, sourceURL: inputs.first) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 15)
        XCTAssertNil(host.errorMessage)
        return try XCTUnwrap(window.tabs.first { !before.contains($0.id) })
    }

    func testMergePdfImageAndMultipageTiffOnlyCreatesUnsavedTemporaryResults() async throws {
        let first = try makePDF(name: "来源.pdf", pages: 2)
        let second = try makePDF(name: "另一个.pdf", pages: 3)
        let image = try makeImage(name: "图片.png")
        let tiff = try makeImage(name: "多页.tiff", frames: 3)
        let initialFiles = try sourceFiles()
        let originalBytes = try [first, second, image, tiff].map { try Data(contentsOf: $0) }
        let window = WorkspaceWindowModel(isMain: true)
        let host = AppState()
        defer { host.dispose(); window.tabs.forEach { $0.state.dispose() } }

        for (inputs, pageCount) in [([first, second], 5), ([first, image], 3), ([first, tiff], 5)] {
            let result = try await merge(inputs, host: host, window: window)
            XCTAssertTrue(result.isDirty)
            XCTAssertNil(result.state.saveTargetURL)
            XCTAssertEqual(result.state.document?.pageCount, pageCount)
            XCTAssertEqual(result.title, "来源-合并.pdf")
            XCTAssertEqual(result.state.outputAnchorURL, first)
            XCTAssertNotEqual(result.state.documentURL?.deletingLastPathComponent(), workDir)
            XCTAssertEqual(try sourceFiles(), initialFiles, "默认预览不得在来源目录创建结果 PDF")
        }
        XCTAssertEqual(try [first, second, image, tiff].map { try Data(contentsOf: $0) }, originalBytes)
        XCTAssertEqual(Set(window.tabs.compactMap { $0.state.documentURL?.deletingLastPathComponent() }).count, 3)
    }

    func testFinderSingleImageAndMultipageTiffCreateUnsavedResultsAndCleanTemporaryHosts() async throws {
        for (name, frames) in [("Finder单图.png", 1), ("Finder多页.tiff", 3)] {
            let input = try makeImage(name: name, frames: frames)
            let originalBytes = try Data(contentsOf: input)
            let initialFiles = try sourceFiles()
            let window = WorkspaceWindowModel(isMain: true)
            register(window)
            let host = window.append(DocumentTab())
            defer { host.state.dispose() }
            let completed = expectation(description: "Finder 单输入合并完成并清理占位：\(name)")
            var completionCount = 0
            host.state.mergeDocuments(inputs: [input], sourceURL: input) {
                completionCount += 1
                XCTAssertFalse(host.state.hasPendingTasks)
                // 与 FinderRequestBridge 的冷启动占位清理保持一致。
                if host.state.document == nil && !host.state.needsPassword { window.remove(host) }
                completed.fulfill()
            }
            await fulfillment(of: [completed], timeout: 15)
            XCTAssertEqual(completionCount, 1)
            XCTAssertNil(host.state.errorMessage)
            XCTAssertNil(host.windowModel, "单输入成功后不能遗留空占位标签")
            XCTAssertEqual(window.tabs.count, 1)
            guard let result = window.tabs.first(where: { $0 !== host }) else {
                XCTFail("Finder 单输入没有生成结果：\(name)")
                continue
            }
            XCTAssertTrue(result.isDirty)
            XCTAssertNil(result.state.saveTargetURL)
            XCTAssertEqual(result.state.document?.pageCount, frames)
            XCTAssertEqual(result.title, input.deletingPathExtension().lastPathComponent + "-合并.pdf")
            XCTAssertEqual(result.state.outputAnchorURL, input)
            XCTAssertNotEqual(result.state.documentURL?.deletingLastPathComponent(), workDir)
            XCTAssertEqual(try sourceFiles(), initialFiles, "Finder 单输入默认预览不得写入来源目录")
            XCTAssertEqual(try Data(contentsOf: input), originalBytes)
        }
    }

    func testFinderEmptyMergeCompletesAndCleansTemporaryHostWithoutStartingTask() {
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let host = window.append(DocumentTab())
        defer { host.state.dispose() }
        var completionCount = 0
        host.state.mergeDocuments(inputs: []) {
            completionCount += 1
            if host.state.document == nil && !host.state.needsPassword { window.remove(host) }
        }
        XCTAssertEqual(completionCount, 1, "拒绝空输入时也必须释放调用方占位")
        XCTAssertFalse(host.state.hasPendingTasks)
        XCTAssertNil(host.windowModel)
        XCTAssertTrue(window.tabs.isEmpty)
    }

    func testMergeUsesCurrentWorkingSnapshotFirstAndResultOutlivesParentAndSibling() async throws {
        let source = try makePDF(name: "原稿.pdf", pages: 2)
        let second = try makePDF(name: "追加.pdf", pages: 1)
        let sourceBytes = try Data(contentsOf: source)
        let window = WorkspaceWindowModel(isMain: true)
        let coordinator = WorkspaceCoordinator.shared
        let parent = try XCTUnwrap(coordinator.openFile(source, in: window))
        let current = parent.state.makeWorkingSnapshotURL(prefix: "current")
        try PDFDocumentService.merge(inputs: [source, second], outputURL: current)
        parent.state.openEditedResult(url: current, actionName: "测试编辑", keepSaveTarget: true, markUnsaved: true)
        let initialFiles = try sourceFiles()
        let result = try await merge([current, second], host: parent.state, window: window)
        let sibling = try await merge([current, second], host: parent.state, window: window)
        defer { window.tabs.forEach { $0.state.dispose() } }
        let resultURL = try XCTUnwrap(result.state.documentURL)
        let siblingURL = try XCTUnwrap(sibling.state.documentURL)
        XCTAssertEqual(result.title, "原稿-合并.pdf", "不得显示 current/随机快照名")
        XCTAssertEqual(result.state.outputAnchorURL, source)
        XCTAssertEqual(result.state.document?.pageCount, 4)
        XCTAssertEqual(try sourceFiles(), initialFiles)

        parent.state.confirmSaveDiscardHandler = { _ in true }
        XCTAssertTrue(coordinator.closeTab(parent, in: window))
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: resultURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingURL.path))
        result.state.confirmSaveDiscardHandler = { _ in false }
        XCTAssertFalse(coordinator.closeTab(result, in: window))
        XCTAssertTrue(result.isDirty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resultURL.path))
        result.state.confirmSaveDiscardHandler = { _ in true }
        XCTAssertTrue(coordinator.closeTab(result, in: window))
        XCTAssertFalse(FileManager.default.fileExists(atPath: resultURL.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingURL.path))
        sibling.state.confirmSaveDiscardHandler = { _ in true }
        XCTAssertTrue(coordinator.closeTab(sibling, in: window))
        XCTAssertFalse(FileManager.default.fileExists(atPath: siblingURL.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
    }

    func testGeneratedMergeSaveAndSaveAsCancelKeepDirtyAndCloseSaveCancelKeepsTab() async throws {
        let first = try makePDF(name: "保存来源.pdf", pages: 1)
        let second = try makePDF(name: "保存追加.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        let host = AppState()
        let result = try await merge([first, second], host: host, window: window)
        defer { host.dispose(); window.tabs.forEach { $0.state.dispose() } }
        let temporary = try XCTUnwrap(result.state.documentURL)
        let beforeFiles = try sourceFiles()
        var pickerCount = 0
        result.state.savePanelHandler = { name, directory in
            pickerCount += 1
            XCTAssertEqual(name, "保存来源-合并.pdf")
            XCTAssertEqual(directory, self.workDir)
            return nil
        }
        result.state.saveDocument()
        result.state.saveDocumentAs()
        XCTAssertEqual(pickerCount, 2)
        XCTAssertTrue(result.isDirty)
        XCTAssertNil(result.state.saveTargetURL)
        XCTAssertEqual(result.state.documentURL, temporary)
        XCTAssertEqual(try sourceFiles(), beforeFiles)
        result.state.confirmSaveDiscardHandler = { _ in
            result.state.saveDocument()
            return !result.state.hasUnsavedChanges
        }
        XCTAssertFalse(WorkspaceCoordinator.shared.closeTab(result, in: window))
        XCTAssertEqual(pickerCount, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))

        let destination = workDir.appendingPathComponent("用户保存.pdf")
        result.state.savePanelHandler = { _, _ in destination }
        result.state.confirmSaveDiscardHandler = { _ in
            result.state.saveDocument()
            return !result.state.hasUnsavedChanges
        }
        XCTAssertTrue(WorkspaceCoordinator.shared.closeTab(result, in: window))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(PDFDocument(url: destination)?.pageCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.deletingLastPathComponent().path))
    }

    func testExplicitMergeSaveUsesSameResultAndFailedMergePreservesExistingFile() async throws {
        let first = try makePDF(name: "明确保存来源.pdf", pages: 1)
        let second = try makePDF(name: "明确保存追加.pdf", pages: 2)
        let destination = workDir.appendingPathComponent("明确选择.pdf")
        let window = WorkspaceWindowModel(isMain: true)
        let host = AppState()
        defer { host.dispose(); window.tabs.forEach { $0.state.dispose() } }
        let result = try await merge([first, second], host: host, window: window, outputURL: destination)
        XCTAssertFalse(result.isDirty)
        XCTAssertEqual(result.state.saveTargetURL, destination)
        XCTAssertEqual(result.state.documentURL, destination)
        XCTAssertEqual(PDFDocument(url: destination)?.pageCount, 3)
        let savedBytes = try Data(contentsOf: destination)
        let finished = expectation(description: "失败合并清理暂存")
        host.mergeDocuments(inputs: [first, workDir.appendingPathComponent("缺失.pdf")], outputURL: destination) {
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 15)
        XCTAssertEqual(try Data(contentsOf: destination), savedBytes, "失败不得删除或覆盖已有正式文件")
        XCTAssertEqual(window.tabs.count, 1)
    }

    func testGeneratedOpenFailureCleansOnlyOwnedTemporaryDirectory() throws {
        let source = try makePDF(name: "保留来源.pdf", pages: 1)
        let sourceBytes = try Data(contentsOf: source)
        let output = try GeneratedDocumentOutput(displayName: "坏结果.pdf")
        try Data("not a PDF".utf8).write(to: output.fileURL)
        let window = WorkspaceWindowModel(isMain: true)
        _ = WorkspaceCoordinator.shared.openFile(source, in: window)
        defer { window.tabs.forEach { $0.state.dispose() } }
        XCTAssertNil(WorkspaceCoordinator.shared.openGeneratedDocument(output, in: window,
                                                                       displayName: "坏结果.pdf", outputAnchorURL: source))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.directoryURL.path))
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        XCTAssertEqual(window.tabs.count, 1)
    }

    // MARK: 合并任务、关闭确认重入与标签迁移

    func testBusyAndQueuedTasksBlockTabWindowAndTerminationBeforePrompting() throws {
        let source = try makePDF(name: "忙碌来源.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let coordinator = WorkspaceCoordinator.shared
        let tab = try XCTUnwrap(coordinator.openFile(source, in: window))
        tab.state.hasUnsavedChanges = true
        var prompts = 0
        tab.state.confirmSaveDiscardHandler = { _ in prompts += 1; return true }
        tab.state.isBusy = true
        tab.state.runTask("排队任务", onFailure: { _ in }) { _ in
            XCTFail("测试排队任务不应启动")
            return "不应运行"
        }
        XCTAssertFalse(coordinator.closeTab(tab, in: window))
        XCTAssertFalse(coordinator.closeAllTabs(in: window))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        XCTAssertEqual(prompts, 0)
        XCTAssertNotNil(tab.state.toast)
        // 即便没有运行标记，排队任务也必须阻止关闭。
        tab.state.isBusy = false
        XCTAssertTrue(tab.state.hasPendingTasks)
        XCTAssertFalse(coordinator.closeAllTabs(in: window))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(prompts, 0)
    }

    func testEmptyWindowFallbackAndImportsBlockClosingAndTermination() throws {
        let coordinator = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: true)
        let fallback = AppState()
        register(window)
        fallback.windowModel = window
        window.fallbackState = fallback
        fallback.isBusy = true
        XCTAssertFalse(coordinator.closeAllTabs(in: window))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        XCTAssertNotNil(fallback.toast)
        fallback.isBusy = false
        window.activeImportCount = 1
        XCTAssertFalse(coordinator.closeAllTabs(in: window))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        window.activeImportCount = 0
        XCTAssertTrue(coordinator.closeAllTabs(in: window))
    }

    func testCloseConfirmationRejectsReentryAndNewDirtyResultAddedDuringPrompt() throws {
        let source = try makePDF(name: "确认来源.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let coordinator = WorkspaceCoordinator.shared
        let parent = try XCTUnwrap(coordinator.openFile(source, in: window))
        parent.state.hasUnsavedChanges = true
        let output = try GeneratedDocumentOutput(displayName: "确认期间结果.pdf")
        try FileManager.default.copyItem(at: source, to: output.fileURL)
        var result: DocumentTab?
        parent.state.confirmSaveDiscardHandler = { _ in
            XCTAssertFalse(coordinator.closeTab(parent, in: window))
            XCTAssertFalse(coordinator.closeAllTabs(in: window))
            XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
            result = coordinator.openGeneratedDocument(output, in: window,
                                                        displayName: "确认期间结果.pdf", outputAnchorURL: source)
            return true
        }
        XCTAssertFalse(coordinator.closeAllTabs(in: window), "确认后标签集合变化，必须中止而非关闭旧快照")
        XCTAssertEqual(window.tabs.count, 2)
        XCTAssertTrue(try XCTUnwrap(result).isDirty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.fileURL.path))
        parent.state.confirmSaveDiscardHandler = { _ in true }
        result?.state.confirmSaveDiscardHandler = { _ in false }
        XCTAssertFalse(coordinator.closeAllTabs(in: window))
        XCTAssertEqual(window.tabs.count, 2)
    }

    func testTerminationConfirmationRejectsNewDirtyResultAndStaleApproval() throws {
        let source = try makePDF(name: "退出来源.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let coordinator = WorkspaceCoordinator.shared
        let parent = try XCTUnwrap(coordinator.openFile(source, in: window))
        parent.state.hasUnsavedChanges = true
        var result: DocumentTab?
        parent.state.confirmSaveDiscardHandler = { _ in
            XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
            let state = AppState()
            state.open(url: source)
            state.hasUnsavedChanges = true
            let tab = DocumentTab(state: state)
            window.append(tab)
            result = tab
            return true
        }
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        XCTAssertEqual(window.tabs.count, 2)
        parent.state.confirmSaveDiscardHandler = { _ in true }
        result?.state.confirmSaveDiscardHandler = { _ in false }
        coordinator.markTerminateConfirmed()
        // mark 之后再次出现标签，旧批准不能绕过这份文档的确认。
        let added = try XCTUnwrap(coordinator.openFile(source, in: window))
        added.state.hasUnsavedChanges = true
        added.state.confirmSaveDiscardHandler = { _ in false }
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        XCTAssertEqual(window.tabs.count, 3)
    }

    func testTaskCompletionCallbackStillBlocksWindowClosing() async throws {
        let source = try makePDF(name: "回调来源.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let coordinator = WorkspaceCoordinator.shared
        let tab = try XCTUnwrap(coordinator.openFile(source, in: window))
        let completed = expectation(description: "回调执行")
        tab.state.runTask("短任务", onSuccess: { _ in
            XCTAssertTrue(tab.state.hasPendingTasks, "成功回调中的保存框仍可能重入关闭")
            XCTAssertFalse(coordinator.closeAllTabs(in: window))
            XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
            completed.fulfill()
        }) { _ in "完成" }
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertFalse(tab.state.hasPendingTasks)
        XCTAssertEqual(window.tabs.count, 1)
    }

    func testMergeResultFollowsMovedTabAfterEmptySourceWindowCloses() async throws {
        let first = try makePDF(name: "迁移来源.pdf", pages: 1)
        let second = try makePDF(name: "迁移追加.pdf", pages: 1)
        let sourceWindow = WorkspaceWindowModel(isMain: false)
        let targetWindow = WorkspaceWindowModel(isMain: true)
        register(sourceWindow)
        register(targetWindow)
        let coordinator = WorkspaceCoordinator.shared
        let parent = try XCTUnwrap(coordinator.openFile(first, in: sourceWindow))
        let mergeDone = expectation(description: "迁移后合并结束")
        parent.state.mergeDocuments(inputs: [first, second], sourceURL: first) { mergeDone.fulfill() }
        XCTAssertTrue(parent.state.isBusy)
        // 不让出主线程，在合并成功回调之前迁移标签并关闭空源窗。
        XCTAssertTrue(coordinator.attach(tab: parent, to: targetWindow))
        XCTAssertFalse(coordinator.windows.contains(where: { $0 === sourceWindow }))
        XCTAssertTrue(sourceWindow.tabs.isEmpty)
        await fulfillment(of: [mergeDone], timeout: 15)
        XCTAssertEqual(targetWindow.tabs.count, 2)
        let result = try XCTUnwrap(targetWindow.tabs.first { $0 !== parent })
        XCTAssertTrue(result.isDirty)
        XCTAssertNil(result.state.saveTargetURL)
        XCTAssertTrue(result.windowModel === targetWindow)
        XCTAssertTrue(sourceWindow.tabs.isEmpty, "不得往已注销旧窗口追加隐藏结果")
    }

    func testMergeFromUnregisteredFallbackCancelsWithoutHiddenResult() async throws {
        let first = try makePDF(name: "失去窗口来源.pdf", pages: 1)
        let second = try makePDF(name: "失去窗口追加.pdf", pages: 1)
        let window = WorkspaceWindowModel(isMain: true)
        let fallback = AppState()
        register(window)
        fallback.windowModel = window
        window.fallbackState = fallback
        let completed = expectation(description: "失去窗口合并安全结束")
        fallback.mergeDocuments(inputs: [first, second], sourceURL: first) { completed.fulfill() }
        WorkspaceCoordinator.shared.windows.removeAll { $0 === window }
        await fulfillment(of: [completed], timeout: 15)
        XCTAssertTrue(window.tabs.isEmpty)
        XCTAssertTrue(fallback.toast?.contains("来源窗口已关闭") == true)
    }

    func testDisposeDrainsQueuedFailureCleanupAndNeverStartsDisposedTasks() async throws {
        let state = AppState()
        let output = try GeneratedDocumentOutput(displayName: "排队结果.pdf")
        try Data("pending".utf8).write(to: output.fileURL)
        let started = expectation(description: "运行任务已启动")
        let ended = expectation(description: "释放后运行任务失败清理")
        let gate = DispatchSemaphore(value: 0)
        state.runTask("运行任务", onSuccess: { _ in XCTFail("释放后不能调用成功回调") }, onFailure: { _ in ended.fulfill() }) { _ in
            started.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw CancellationError() }
            return "完成"
        }
        await fulfillment(of: [started], timeout: 10)
        var queuedFailures = 0
        state.runTask("排队结果", onFailure: { _ in
            queuedFailures += 1
            output.cleanup()
        }) { _ in
            XCTFail("释放后不得启动队列任务")
            return "不应运行"
        }
        state.dispose()
        XCTAssertEqual(queuedFailures, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.directoryURL.path))
        var rejected = false
        state.runTask("释放后提交", onFailure: { _ in rejected = true }) { _ in
            XCTFail("释放后不得重置 token 启动任务")
            return "不应运行"
        }
        XCTAssertTrue(rejected)
        gate.signal()
        await fulfillment(of: [ended], timeout: 10)
        XCTAssertFalse(state.hasPendingTasks)
        XCTAssertTrue(state.activeTaskToken.isCancelled)
        XCTAssertEqual(queuedFailures, 1)
    }

    func testQueuedMergesKeepTemporaryHostUntilEveryResultIsAdopted() async throws {
        let first = try makePDF(name: "排队合并来源.pdf", pages: 1)
        let second = try makePDF(name: "排队合并追加.pdf", pages: 2)
        let initialFiles = try sourceFiles()
        let window = WorkspaceWindowModel(isMain: true)
        register(window)
        let host = window.append(DocumentTab())
        defer { host.state.dispose() }
        let completed = expectation(description: "两次排队合并都接管结果后清理临时来源")
        completed.expectedFulfillmentCount = 2
        let cleanupHost: @MainActor () -> Void = {
            // 与 Finder 快速合并的空白临时来源使用相同清理方式。
            if host.state.document == nil && !host.state.needsPassword { window.remove(host) }
            completed.fulfill()
        }
        host.state.mergeDocuments(inputs: [first, second], sourceURL: first, onCompletion: cleanupHost)
        host.state.mergeDocuments(inputs: [first, second], sourceURL: first, onCompletion: cleanupHost)
        XCTAssertTrue(host.state.hasPendingTasks)
        XCTAssertFalse(WorkspaceCoordinator.shared.closeAllTabs(in: window))
        XCTAssertFalse(WorkspaceCoordinator.shared.confirmAllBeforeTerminate())
        await fulfillment(of: [completed], timeout: 15)
        XCTAssertFalse(host.state.hasPendingTasks)
        XCTAssertNil(host.windowModel)
        XCTAssertEqual(window.tabs.count, 2, "首个完成回调不能移除仍承载第二个合并的临时来源")
        XCTAssertTrue(window.tabs.allSatisfy { $0.isDirty && $0.state.saveTargetURL == nil && $0.state.document?.pageCount == 3 })
        XCTAssertEqual(Set(window.tabs.compactMap { $0.state.documentURL?.deletingLastPathComponent() }).count, 2)
        XCTAssertEqual(try sourceFiles(), initialFiles)
    }

    func testMovingLastTabKeepsBusyFallbackWindowAndMergeResult() async throws {
        let first = try makePDF(name: "空态合并来源.pdf", pages: 1)
        let second = try makePDF(name: "空态合并追加.pdf", pages: 1)
        let sourceWindow = WorkspaceWindowModel(isMain: false)
        let targetWindow = WorkspaceWindowModel(isMain: true)
        register(sourceWindow)
        register(targetWindow)
        let fallback = AppState()
        fallback.windowModel = sourceWindow
        sourceWindow.fallbackState = fallback
        defer { fallback.dispose() }
        let coordinator = WorkspaceCoordinator.shared
        let parent = try XCTUnwrap(coordinator.openFile(first, in: sourceWindow))
        let completed = expectation(description: "迁走最后一个标签后空态合并仍可接管结果")
        fallback.mergeDocuments(inputs: [first, second], sourceURL: first) { completed.fulfill() }
        XCTAssertTrue(coordinator.attach(tab: parent, to: targetWindow))
        XCTAssertTrue(coordinator.windows.contains { $0 === sourceWindow }, "不能自动关闭仍有空态任务的来源窗口")
        XCTAssertTrue(sourceWindow.hasPendingTasks)
        XCTAssertFalse(coordinator.handleDetachedWindowShouldClose(sourceWindow))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        await fulfillment(of: [completed], timeout: 15)
        XCTAssertEqual(targetWindow.tabs.map(\.id), [parent.id])
        XCTAssertEqual(sourceWindow.tabs.count, 1)
        let result = try XCTUnwrap(sourceWindow.tabs.first)
        XCTAssertTrue(result.isDirty)
        XCTAssertNil(result.state.saveTargetURL)
        XCTAssertEqual(result.state.document?.pageCount, 2)
        XCTAssertTrue(result.windowModel === sourceWindow)
    }

    func testClosingWindowDuringMergePreservesResultAndDiscardDoesNotWriteFormalFile() async throws {
        let first = try makePDF(name: "关闭窗口来源.pdf", pages: 1)
        let second = try makePDF(name: "关闭窗口追加.pdf", pages: 1)
        let initialFiles = try sourceFiles()
        let originalBytes = try [first, second].map { try Data(contentsOf: $0) }
        let coordinator = WorkspaceCoordinator.shared
        let window = WorkspaceWindowModel(isMain: false)
        register(window)
        let parent = try XCTUnwrap(coordinator.openFile(first, in: window))
        let completed = expectation(description: "关闭请求未中断实际合并")
        parent.state.mergeDocuments(inputs: [first, second], sourceURL: first) { completed.fulfill() }
        XCTAssertFalse(coordinator.closeTab(parent, in: window))
        XCTAssertFalse(coordinator.handleDetachedWindowShouldClose(window))
        XCTAssertFalse(coordinator.requestCloseDetachedWindow(window))
        XCTAssertFalse(coordinator.confirmAllBeforeTerminate())
        await fulfillment(of: [completed], timeout: 15)
        XCTAssertEqual(window.tabs.count, 2)
        let result = try XCTUnwrap(window.tabs.first { $0 !== parent })
        let temporaryURL = try XCTUnwrap(result.state.documentURL)
        XCTAssertTrue(result.isDirty)
        XCTAssertTrue(coordinator.closeTab(parent, in: window))
        result.state.confirmSaveDiscardHandler = { _ in false }
        XCTAssertFalse(coordinator.handleDetachedWindowShouldClose(window))
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporaryURL.path))
        result.state.confirmSaveDiscardHandler = { _ in true }
        XCTAssertTrue(coordinator.handleDetachedWindowShouldClose(window))
        XCTAssertFalse(coordinator.windows.contains { $0 === window })
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.deletingLastPathComponent().path))
        XCTAssertEqual(try sourceFiles(), initialFiles, "取消关闭与最终丢弃都不得生成正式合并文件")
        XCTAssertEqual(try [first, second].map { try Data(contentsOf: $0) }, originalBytes)
    }

    func testCancelledMergeNeverPublishesResultOrWritesExplicitDestination() async throws {
        let first = try makePDF(name: "取消合并来源.pdf", pages: 1)
        let second = try makePDF(name: "取消合并追加.pdf", pages: 1)
        for existingDestination in [false, true] {
            let destination = workDir.appendingPathComponent(existingDestination ? "已存在目标.pdf" : "新目标.pdf")
            if existingDestination { try FileManager.default.copyItem(at: first, to: destination) }
            let savedBytes = try existingDestination ? Data(contentsOf: destination) : nil
            let initialFiles = try sourceFiles()
            let window = WorkspaceWindowModel(isMain: true)
            register(window)
            let host = try XCTUnwrap(WorkspaceCoordinator.shared.openFile(first, in: window))
            let completed = expectation(description: "取消实际合并，已有目标：\(existingDestination)")
            host.state.mergeDocuments(inputs: [first, second], outputURL: destination, sourceURL: first) { completed.fulfill() }
            // 不让出主线程，确保成功回调接管结果或保存正式文件前收到取消。
            host.state.cancelActiveTask()
            await fulfillment(of: [completed], timeout: 15)
            XCTAssertFalse(host.state.hasPendingTasks)
            XCTAssertEqual(window.tabs.map(\.id), [host.id])
            XCTAssertEqual(try sourceFiles(), initialFiles)
            if let savedBytes {
                XCTAssertEqual(try Data(contentsOf: destination), savedBytes, "取消合并不得覆盖用户已有目标")
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            }
        }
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
