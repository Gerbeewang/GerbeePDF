// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import AppKit
import SwiftUI
import PDFKit
import PDFCoreKit
import PDFConvertKit

/// 仅供自动化冒烟测试使用：仅当显式设置环境变量 `GERBEE_SMOKE_SCENARIO=issue35_36_37` 时启动并执行。
/// 普通用户启动 App 不会触发任何行为。驱动器在真实 App 进程里跑通：指定发票打开 -> 扫描文字编辑 -> 撤销/重做 -> 保存
/// -> 自定义工具栏草稿/取消/完成/恢复默认 -> 液体玻璃外观切换，并输出结果 JSON 与实机窗口截图。
@MainActor
enum SmokeScenarioDriver {
    private static var hasStarted = false

    static func startIfRequested() {
        guard !hasStarted else { return }
        let env = ProcessInfo.processInfo.environment
        let args = CommandLine.arguments
        func argVal(_ flag: String) -> String? {
            guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
            return args[idx + 1]
        }
        let scenario = env["GERBEE_SMOKE_SCENARIO"] ?? argVal("--smoke-scenario")
        guard scenario == "issue35_36_37" || scenario == "probe_toolbar" || scenario == "probe_persistence" || scenario == "probe_drag" || scenario == "probe_top_layout" else { return }
        hasStarted = true
        let inputPath = env["GERBEE_SMOKE_PDF"] ?? argVal("--smoke-pdf") ?? "/Users/gerbee/Desktop/PROFORMA INVOICE -Shanghai Texfuture Exhibition Co.,Ltd.( 2026 October) .pdf"
        let outDir = env["GERBEE_SMOKE_OUT_DIR"] ?? argVal("--smoke-out") ?? "/tmp/gerbee_app_smoke"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        Task { @MainActor in
            FileHandle.standardError.write("[SMOKE] task started\n".data(using: .utf8)!)
            if scenario == "probe_top_layout" {
                await runTopLayoutProbe(inputPath: env["GERBEE_SMOKE_PDF"] ?? argVal("--smoke-pdf"), outDir: outDir)
                for w in WorkspaceCoordinator.shared.windows {
                    for t in w.tabs { t.state.hasUnsavedChanges = false }
                }
                NSApp.terminate(nil)
                return
            }
            // 等待主窗口与初始视图就绪
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if scenario == "probe_drag" {
                await runRealDragProbe(outDir: outDir)
                NSApp.terminate(nil)
                return
            }
            if scenario == "probe_persistence" {
                await runPersistenceProbe(outDir: outDir)
                NSApp.terminate(nil)
                return
            }
            if scenario == "probe_toolbar" {
                await runToolbarProbe(outDir: outDir)
                for w in WorkspaceCoordinator.shared.windows {
                    for t in w.tabs { t.state.hasUnsavedChanges = false }
                }
                NSApp.terminate(nil)
                return
            }
            var report: [String: Any] = ["scenario": "issue35_36_37", "input": inputPath]
            var steps: [String] = []

            func record(_ key: String, _ value: Any) {
                report[key] = value
                let line = "SMOKE_STEP \(key)=\(value)\n"
                FileHandle.standardError.write(line.data(using: .utf8)!)
                try? summarySnapshot(report).write(toFile: "\(outDir)/smoke_progress.txt", atomically: true, encoding: .utf8)
            }

            func snap(_ name: String, window targetWindow: NSWindow? = nil) {
                FileHandle.standardError.write("[SMOKE-SNAP] \(name)\n".data(using: .utf8)!)
                guard let win = targetWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) else { return }
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
                let task = Process()
                task.launchPath = "/usr/sbin/screencapture"
                task.arguments = ["-x", "-o", "-l", "\(win.windowNumber)", "\(outDir)/\(name).png"]
                try? task.run()
                task.waitUntilExit()
            }

            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            WorkspaceCoordinator.shared.restoreMainWindowIfNeeded()
            // 1. 打开指定 PDF
            FileHandle.standardError.write("[SMOKE] step 1 openFile\n".data(using: .utf8)!)
            let url = URL(fileURLWithPath: inputPath)
            WorkspaceCoordinator.shared.openFile(url, in: WorkspaceCoordinator.shared.mainWindow, activate: true)
            try? await Task.sleep(nanoseconds: 2_500_000_000)

            guard let tab = WorkspaceCoordinator.shared.mainWindow.activeTab else {
                record("fatal", "no active tab after openFile")
                writeReport(report, outDir: outDir)
                exit(2)
            }
            let state = tab.state
            record("document_opened", state.document != nil)
            let freshDoc = PDFDocument(url: url)
            record("native_char_count_before", (freshDoc?.string ?? "").count)
            record("pdfview_livetext_char_count", (state.document?.string ?? "").count)
            state.currentPageIndex = 0
            state.zoomFitWidth()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            snap("01_reader_loaded")
            steps.append("opened_invoice_and_rendered_reader")

            FileHandle.standardError.write("[SMOKE] step 2 editTextToggle\n".data(using: .utf8)!)
            // 2. 通过真实命令入口进入「编辑文字」
            let toggleOK = ShortcutCenter.shared.perform(.editTextToggle)
            record("edit_text_toggle_command", toggleOK && state.isTextEditMode)
            state.textEditEditorZoom = 0.75

            // 预热 OCR（首次 Vision 初始化需要加载模型）
            if let u = state.documentURL {
                _ = await Task.detached { try? PDFTextEditService.extractEditableBlocksWithScanInfo(url: u, pageIndex: 0) }.value
            }

            // 触发 TextEditorWorkspaceView 内部加载（.task 自动触发），同时此处同步确认数据
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if state.textEditBlocksByPage[0]?.isEmpty != false, let u = state.documentURL {
                let (blocks, info) = await Task.detached { (try? PDFTextEditService.extractEditableBlocksWithScanInfo(url: u, pageIndex: 0)) ?? ([], .none) }.value
                state.textEditBlocksByPage[0] = blocks
                record("scan_is_scanned_page", info.isScannedPage)
            }
            let loadedBlocks = state.textEditBlocksByPage[0] ?? []
            record("ocr_block_count", loadedBlocks.count)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            snap("02_text_edit_scanned_boxes")

            FileHandle.standardError.write("[SMOKE] step 3 modify\n".data(using: .utf8)!)
            // 3. 修改文字 + 测试草稿撤销与重做 + 移动位置与字色
            state.recordTextEditDraftSnapshot()
            var edited = loadedBlocks
            var modifiedN = 0
            for i in edited.indices {
                if edited[i].originalText == "INVOICE" {
                    edited[i].editedText = "PROFORMA INVOICE"
                    modifiedN += 1
                } else if edited[i].originalText.contains("USD838") {
                    edited[i].editedText = edited[i].originalText.replacingOccurrences(of: "USD838", with: "USD888")
                    modifiedN += 1
                } else if edited[i].originalText == "USD 838.-" {
                    edited[i].editedText = "USD 888.-"
                    modifiedN += 1
                } else if edited[i].originalText.replacingOccurrences(of: " ", with: "").hasPrefix("DATE:") {
                    edited[i].editedText = "DATE : 31 DEC 2026"
                    modifiedN += 1
                }
            }
            state.textEditBlocksByPage[0] = edited
            record("modified_blocks_count", modifiedN)

            // 测一次草稿撤销与重做
            state.recordTextEditDraftSnapshot()
            var tempMut = state.textEditBlocksByPage[0] ?? []
            if !tempMut.isEmpty { tempMut[0].fontSize += 4 }
            state.textEditBlocksByPage[0] = tempMut
            let undoDraftOK = state.undoTextEditDraft()
            let redoDraftOK = state.redoTextEditDraft()
            record("draft_undo_redo_ok", undoDraftOK && redoDraftOK && state.textEditBlocksByPage[0]?.first?.fontSize == tempMut.first?.fontSize)

            try? await Task.sleep(nanoseconds: 1_200_000_000)
            snap("03_text_edit_after_modification")

            FileHandle.standardError.write("[SMOKE] step 4 apply\n".data(using: .utf8)!)
            // 4. 应用修改（调用与「应用修改」按钮相同的 PDFTextEditService.applyEdits + AppState.openEditedResult 管线）
            if let srcURL = state.documentURL {
                let cleanOld = state.textEditRemoveUnderlyingText
                let snapshotEdits = state.textEditBlocksByPage
                let outSnap = state.makeWorkingSnapshotURL(prefix: "smoke-textedit")
                do {
                    try PDFTextEditService.applyEdits(url: srcURL, editsByPage: snapshotEdits, removeUnderlyingText: cleanOld, outputURL: outSnap, password: state.currentPassword)
                    state.textEditBlocksByPage.removeAll()
                    state.clearTextEditDraftHistory()
                    state.isTextEditMode = false
                    state.openEditedResult(url: outSnap, password: state.currentPassword, actionName: "扫描文字编辑烟测",
                                           keepingPage: 0, selectedPages: [], keepSaveTarget: true, markUnsaved: true)
                    record("applied_has_unsaved", state.hasUnsavedChanges)
                    record("applied_can_undo", state.canUndo)
                } catch {
                    record("apply_error", error.localizedDescription)
                }
            }

            try? await Task.sleep(nanoseconds: 2_000_000_000)
            state.currentPageIndex = 0
            state.zoomFitWidth()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            snap("04_after_apply_reader")

            // 验证内存中编辑后文档的文本层：新文本可搜、旧标题不残留
            let editedText = state.document?.string ?? ""
            record("edited_text_contains_proforma", editedText.contains("PROFORMA INVOICE"))
            record("edited_text_contains_new_amount", editedText.contains("USD888") || editedText.contains("USD 888.-"))
            record("edited_text_contains_new_date", editedText.contains("31 DEC 2026"))
            state.searchQuery = "31 DEC 2026"
            state.performSearch()
            try? await Task.sleep(nanoseconds: 600_000_000)
            record("search_new_date_hits", state.searchHits.count)
            record("search_old_amount_hits", (PDFDocument(url: state.documentURL!)?.findString("USD838.-", withOptions: []) ?? []).count)

            // 文档级撤销测试（⌘Z 等价）
            let hasUndoBefore = state.canUndo
            state.undo()
            try? await Task.sleep(nanoseconds: 800_000_000)
            let revertedText = state.document?.string ?? ""
            record("doc_undo_reverted", hasUndoBefore && !revertedText.contains("PROFORMA INVOICE"))
            state.redo()
            try? await Task.sleep(nanoseconds: 800_000_000)
            record("doc_redo_restored", (state.document?.string ?? "").contains("PROFORMA INVOICE"))

            // 保存到非原文件目标（复制到桌面的验收输出 PDF），绝不覆盖用户桌面原件！
            let desktopSavedURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop/GerbeePDF-烟测输出-PI已编辑.pdf")
            try? FileManager.default.removeItem(at: desktopSavedURL)
            if let snapURL = state.documentURL {
                try? FileManager.default.copyItem(at: snapURL, to: desktopSavedURL)
            }
            // 也导出一张渲染后的 PNG 方便外部查看
            if let page = state.document?.page(at: 0) {
                let dpi: CGFloat = 110
                let size = CGSize(width: page.bounds(for: .mediaBox).width * dpi / 72, height: page.bounds(for: .mediaBox).height * dpi / 72)
                if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                   let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    NSColor.white.setFill()
                    NSRect(origin: .zero, size: size).fill()
                    ctx.cgContext.scaleBy(x: dpi / 72, y: dpi / 72)
                    page.draw(with: .mediaBox, to: ctx.cgContext)
                    NSGraphicsContext.restoreGraphicsState()
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: URL(fileURLWithPath: "\(outDir)/edited_page_1.png"))
                    }
                }
            }
            record("saved_desktop_copy_path", desktopSavedURL.path)
            record("saved_desktop_exists", FileManager.default.fileExists(atPath: desktopSavedURL.path))

            FileHandle.standardError.write("[SMOKE] step 5 toolbar\n".data(using: .utf8)!)
            // 5. 自定义工具栏：原生面板展示、取消不保存、完成持久化、恢复默认、窄窗口溢出
            let store = ToolbarLayoutStore.shared
            let originalLayout = store.load()
            defer { store.save(originalLayout) }

            // 取消测试：打开草稿 -> 改布局 -> 取消 -> 持久化未变
            let cancelDraft = ToolbarCustomizationModel(initialItems: originalLayout, displayMode: .iconOnly)
            cancelDraft.appendOrInsert(.command(.moreOcr))
            cancelDraft.cancel()
            record("toolbar_cancel_preserves", store.load() == originalLayout)

            // 完成测试：加入 OCR 与固定/弹性间距并保存
            var committed = ToolbarCatalog.defaultLayout
            ToolbarCatalog.insert(.command(.moreOcr), into: &committed, at: 1)
            ToolbarCatalog.insert(.space, into: &committed, at: 2)
            store.save(committed)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            record("toolbar_saved_and_reloaded", store.load().contains(.command(.moreOcr)))
            snap("05_custom_toolbar_modified")

            // 展示定制面板截图
            FileHandle.standardError.write("[SMOKE] step 5b open palette\n".data(using: .utf8)!)
            ToolbarCustomizationPanelPresenter.shared.open(initialItems: store.load(), window: NSApp.mainWindow)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let panel = NSApp.windows.last(where: { $0.title == "自定义工具栏" }) {
                snap("06_toolbar_customization_palette", window: panel)
                panel.close()
            }
            steps.append("toolbar_palette_screenshot_attempted")

            // 中文右键菜单验证：模拟触发 NSMenu.didBeginTracking 拦截，确认生成中文菜单项
            let fakeMenu = NSMenu()
            let sysItem = NSMenuItem(title: "Customize Toolbar...", action: NSSelectorFromString("runToolbarCustomizationPalette:"), keyEquivalent: "")
            fakeMenu.addItem(sysItem)
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: fakeMenu)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let ctxTitles = fakeMenu.items.map { $0.title }.filter { !$0.isEmpty }
            record("context_menu_chinese_titles", ctxTitles.joined(separator: "|"))
            record("context_menu_all_chinese", ctxTitles.allSatisfy { $0.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF } })
            let locs = Bundle.main.localizations
            record("bundle_localizations", locs.joined(separator: ","))
            record("has_zh_CN_lproj", FileManager.default.fileExists(atPath: Bundle.main.path(forResource: "zh_CN", ofType: "lproj") ?? ""))

            // 恢复默认 + 窄窗口溢出验证
            store.resetToDefault()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            record("toolbar_reset_default_ok", store.load() == ToolbarCatalog.defaultLayout)

            if let win = WorkspaceCoordinator.shared.mainWindow.nsWindow ?? NSApp.mainWindow {
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                let origFrame = win.frame
                win.contentMinSize = NSSize(width: 480, height: 500)
                win.setFrame(NSRect(x: origFrame.minX, y: origFrame.minY, width: 560, height: origFrame.height), display: true)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                // Check native overflow indicator exists in view hierarchy
                var hasOverflowBtn = false
                func findClipped(_ v: NSView) {
                    if v.className.contains("ClippedItemsIndicator") { hasOverflowBtn = true }
                    for s in v.subviews { findClipped(s) }
                }
                if let fv = win.contentView?.superview { findClipped(fv) }
                record("narrow_window_has_native_overflow_indicator", hasOverflowBtn)
                snap("07_narrow_window_toolbar_overflow", window: win)
                win.contentMinSize = NSSize(width: 640, height: 520)
                win.setFrame(origFrame, display: true)
            }

            // Leave a specific persisted layout + liquidGlass for cross-restart verification in probe_persistence
            var persistLayout = ToolbarCatalog.defaultLayout
            ToolbarCatalog.insert(.command(.fileSaveAs), into: &persistLayout, at: 2)
            ToolbarCatalog.insert(.space, into: &persistLayout, at: 3)
            store.save(persistLayout)
            AppEnvironment.shared.appearance = .liquidGlass
            try? await Task.sleep(nanoseconds: 500_000_000)

            FileHandle.standardError.write("[SMOKE] step 6 liquid glass\n".data(using: .utf8)!)
            // 6. 液体玻璃外观验证：切换为 liquidGlass -> 保存持久化 -> 截图 -> 恢复浅色
            let env = AppEnvironment.shared
            let oldApp = env.appearance
            let savedAppearance = NSApp.appearance
            env.appearance = .liquidGlass
            NSApp.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            record("liquid_glass_persisted", AppAppearance.load() == .liquidGlass)
            record("liquid_glass_native_supported", AppAppearance.isLiquidGlassSupported())
            record("liquid_glass_active_in_light", LiquidGlassEnvironmentState.shared.isActive(for: .liquidGlass))
            snap("08_liquid_glass_light")

            // 深色系统外观下的液体玻璃（显式切到 darkAqua 验证玻璃随深/浅色适配）
            NSApp.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            snap("09_liquid_glass_dark")
            NSApp.appearance = savedAppearance

            _ = oldApp // 保持 liquidGlass 持久化供重启后 probe_persistence 核验，核验脚本完成后恢复原外观
            record("steps", steps)
            record("completed", true)
            writeReport(report, outDir: outDir)
            try? await Task.sleep(nanoseconds: 500_000_000)
            for w in WorkspaceCoordinator.shared.windows {
                for t in w.tabs { t.state.hasUnsavedChanges = false }
            }
            NSApp.terminate(nil)
        }
    }

    /// 只读顶部布局、裁剪边界与液体玻璃视觉验收场景：不修改用户原 PDF，结束时恢复原有外观与工具栏偏好。
    @MainActor
    private static func runTopLayoutProbe(inputPath: String?, outDir: String) async {
        func log(_ s: String) {
            FileHandle.standardError.write("[LAYOUT-PROBE] \(s)\n".data(using: .utf8)!)
        }
        @discardableResult
        func waitFor(_ label: String, timeout: TimeInterval = 5.0, condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            log("WAIT_TIMEOUT: \(label)")
            return condition()
        }
        func pumpLayout(_ window: NSWindow, rounds: Int = 6) async {
            for _ in 0..<rounds {
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
        }
        func snap(_ name: String, window: NSWindow, includeBehindWindowRegion: Bool = false) async {
            await pumpLayout(window, rounds: 5)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(nanoseconds: 120_000_000)
            let task = Process()
            task.launchPath = "/usr/sbin/screencapture"
            if includeBehindWindowRegion, let screen = window.screen ?? NSScreen.main {
                let f = window.frame
                let topY = Int(round(screen.frame.maxY - f.maxY))
                let region = "\(Int(round(f.minX))),\(topY),\(Int(round(f.width))),\(Int(round(f.height)))"
                task.arguments = ["-x", "-o", "-R", region, "\(outDir)/\(name).png"]
            } else {
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(outDir)/\(name).png"]
            }
            try? task.run()
            task.waitUntilExit()
            log("SNAP \(name) exit=\(task.terminationStatus) winNum=\(window.windowNumber) behind=\(includeBehindWindowRegion)")
        }
        func findViewport(in root: NSView?) -> PDFViewportContainerView? {
            guard let root else { return nil }
            if let v = root as? PDFViewportContainerView { return v }
            for sub in root.subviews {
                if let found = findViewport(in: sub) { return found }
            }
            return nil
        }
        func findScrollView(in root: NSView?) -> NSScrollView? {
            guard let root else { return nil }
            if let sv = root as? NSScrollView { return sv }
            for sub in root.subviews {
                if let found = findScrollView(in: sub) { return found }
            }
            return nil
        }
        func makeSyntheticSamplePDF(at url: URL) throws {
            var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
                throw NSError(domain: "TopLayoutProbe", code: 1)
            }
            for pageNum in 1...6 {
                ctx.beginPDFPage(nil)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(mediaBox)
                // 彩色顶带与黄色高亮块，便于实机截图检查是否越过标签行
                let headerColor = pageNum % 2 == 0
                    ? NSColor(srgbRed: 0.14, green: 0.38, blue: 0.78, alpha: 1)
                    : NSColor(srgbRed: 0.85, green: 0.25, blue: 0.22, alpha: 1)
                ctx.setFillColor(headerColor.cgColor)
                ctx.fill(CGRect(x: 36, y: 740, width: 523, height: 64))
                let title = "第 \(pageNum) 页 · 顶部隔离与玻璃反射验收样本" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: 22),
                    .foregroundColor: NSColor.white
                ]
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                title.draw(at: NSPoint(x: 52, y: 760), withAttributes: attrs)
                for row in 0..<18 {
                    let y = CGFloat(690 - row * 36)
                    if row % 2 == 0 {
                        NSColor(srgbRed: 1.0, green: 0.94, blue: 0.25, alpha: 1).setFill()
                        NSRect(x: 42, y: y - 4, width: 510, height: 24).fill()
                    }
                    let line = "行 \(row + 1)：滚动后正文与黄色高亮必须停留在标签行下方，绝不能进入顶栏。GerbeePDF SearchToken" as NSString
                    line.draw(at: NSPoint(x: 48, y: y), withAttributes: [
                        .font: NSFont.systemFont(ofSize: 13),
                        .foregroundColor: NSColor.black
                    ])
                }
                NSGraphicsContext.restoreGraphicsState()
                ctx.endPDFPage()
            }
            ctx.closePDF()
        }
        func checkGeometry(_ label: String, window: NSWindow, model: WorkspaceWindowModel) async -> [String: Any] {
            await pumpLayout(window, rounds: 5)
            await waitFor("\(label) strip ready", timeout: 1.5) {
                model.tabBarGeometry.stripFrameInWindow(window) != nil
            }
            let contentLayout = window.contentLayoutRect
            let strip = model.tabBarGeometry.stripFrameInWindow(window)
            let viewport = findViewport(in: window.contentView)
            let vpFrame = viewport.map { $0.convert($0.bounds, to: nil) }
            let scrollTop = viewport.flatMap { findScrollView(in: $0.pdfView)?.contentInsets.top }
            let vpBelowStrip: Bool = {
                guard let strip, let vpFrame else { return false }
                return vpFrame.maxY <= strip.minY + 1.5
            }()
            let stripBelowToolbar: Bool = {
                guard let strip else { return false }
                return strip.maxY <= contentLayout.maxY + 1.5
            }()
            let entry: [String: Any] = [
                "label": label,
                "window_size": "\(Int(window.frame.width))x\(Int(window.frame.height))",
                "content_layout_max_y": Double(contentLayout.maxY),
                "strip_min_y": strip.map { Double($0.minY) } ?? -1,
                "strip_max_y": strip.map { Double($0.maxY) } ?? -1,
                "strip_width": strip.map { Double($0.width) } ?? -1,
                "viewport_max_y": vpFrame.map { Double($0.maxY) } ?? -1,
                "scroll_top_inset": scrollTop.map { Double($0) } ?? -1,
                "viewport_clips_to_bounds": viewport?.clipsToBounds ?? false,
                "viewport_below_strip": vpBelowStrip,
                "strip_below_toolbar": stripBelowToolbar,
                "full_size_content_view": window.styleMask.contains(.fullSizeContentView),
                "window_bg_alpha": Double(window.backgroundColor.alphaComponent)
            ]
            log("GEOM \(label) strip=(\(entry["strip_width"]!), y=[\(entry["strip_min_y"]!)..\(entry["strip_max_y"]!)]) vpMaxY=\(entry["viewport_max_y"]!) clMaxY=\(entry["content_layout_max_y"]!) ok=\(vpBelowStrip && stripBelowToolbar) inset=\(entry["scroll_top_inset"]!)")
            return entry
        }

        let env = AppEnvironment.shared
        let savedAppearance = env.appearance
        let savedOpacity = env.liquidGlassOpacity
        let savedTint = env.liquidGlassTintHex
        let savedNSAppearance = NSApp.appearance
        let savedSidebar = UserDefaults.standard.object(forKey: "GerbeePDFSidebarVisible")
        defer {
            env.appearance = savedAppearance
            env.liquidGlassOpacity = savedOpacity
            env.liquidGlassTintHex = savedTint
            NSApp.appearance = savedNSAppearance
            if let savedSidebar {
                UserDefaults.standard.set(savedSidebar, forKey: "GerbeePDFSidebarVisible")
            } else {
                UserDefaults.standard.removeObject(forKey: "GerbeePDFSidebarVisible")
            }
        }

        var report: [String: Any] = ["scenario": "probe_top_layout", "macos": ProcessInfo.processInfo.operatingSystemVersionString]
        var checks: [[String: Any]] = []

        NSApp.setActivationPolicy(.regular)
        let mainWin = MainWindowController.shared.ensureMainWindow()
        _ = await waitFor("main window visible") { mainWin.isVisible && mainWin.toolbar != nil }
        mainWin.setFrame(NSRect(x: 80, y: 120, width: 1280, height: 840), display: true)
        NSApp.activate(ignoringOtherApps: true)
        mainWin.makeKeyAndOrderFront(nil)

        // 生成彩色背景窗口放在后方，便于视觉确认顶部低透明度时透出软件背后内容而非 PDF
        let bgWin = NSWindow(
            contentRect: NSRect(x: 40, y: 80, width: 1360, height: 920),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        bgWin.title = "后方背景验证窗口"
        let bgView = NSView(frame: NSRect(x: 0, y: 0, width: 1360, height: 920))
        bgView.wantsLayer = true
        let grad = CAGradientLayer()
        grad.frame = bgView.bounds
        grad.colors = [
            NSColor(srgbRed: 0.12, green: 0.65, blue: 0.58, alpha: 1).cgColor,
            NSColor(srgbRed: 0.92, green: 0.42, blue: 0.18, alpha: 1).cgColor,
            NSColor(srgbRed: 0.28, green: 0.24, blue: 0.82, alpha: 1).cgColor
        ]
        grad.startPoint = CGPoint(x: 0, y: 1)
        grad.endPoint = CGPoint(x: 1, y: 0)
        bgView.layer?.addSublayer(grad)
        bgWin.contentView = bgView
        bgWin.order(.below, relativeTo: mainWin.windowNumber)
        defer { bgWin.orderOut(nil); bgWin.close() }

        let pdfURL: URL
        if let inputPath, FileManager.default.fileExists(atPath: inputPath) {
            pdfURL = URL(fileURLWithPath: inputPath)
        } else {
            let synthetic = URL(fileURLWithPath: "\(outDir)/样本甲-主文档.pdf")
            try? makeSyntheticSamplePDF(at: synthetic)
            pdfURL = synthetic
        }
        let pdfURL2 = URL(fileURLWithPath: "\(outDir)/样本乙-长文件名文档.pdf")
        try? makeSyntheticSamplePDF(at: pdfURL2)
        let pdfURL3 = URL(fileURLWithPath: "\(outDir)/样本丙-横向滚动验证.pdf")
        try? makeSyntheticSamplePDF(at: pdfURL3)
        report["pdf_path"] = pdfURL.path

        env.appearance = .liquidGlass
        env.liquidGlassOpacity = 0.0
        env.liquidGlassTintHex = nil
        NSApp.appearance = NSAppearance(named: .darkAqua)

        let model = WorkspaceCoordinator.shared.mainWindow
        guard let tab1 = WorkspaceCoordinator.shared.openFile(pdfURL, in: model, activate: true) else {
            report["fatal"] = "failed to open pdf"
            writeReport(report, outDir: outDir)
            return
        }
        _ = WorkspaceCoordinator.shared.openFile(pdfURL2, in: model, activate: false)
        _ = WorkspaceCoordinator.shared.openFile(pdfURL3, in: model, activate: false)
        _ = await waitFor("viewport ready") { findViewport(in: mainWin.contentView) != nil }
        tab1.state.zoomFitWidth()

        // 1. 初始打开（0% 极透 + 深色，含屏幕区域实拍验证背后彩色窗透出）
        checks.append(await checkGeometry("01_glass0_dark_initial", window: mainWin, model: model))
        await snap("01_glass0_dark_initial", window: mainWin, includeBehindWindowRegion: true)

        // 2. 滚动到中段（第 3 页顶部附近），验证黄色高亮与标题绝不进入顶栏
        if let vp = findViewport(in: mainWin.contentView), let p3 = tab1.state.document?.page(at: 2) {
            vp.pdfView.go(to: p3)
            if let sv = findScrollView(in: vp.pdfView), let dv = sv.documentView {
                var origin = sv.contentView.bounds.origin
                origin.y = min(max(0, origin.y + 180), max(0, dv.bounds.height - sv.contentView.bounds.height))
                sv.contentView.scroll(to: origin)
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
        checks.append(await checkGeometry("02_glass0_dark_scrolled_mid", window: mainWin, model: model))
        await snap("02_glass0_dark_scrolled_mid", window: mainWin, includeBehindWindowRegion: true)

        // 3. 默认 25% 玻璃强度 + 深色 / 浅色对比（实拍屏幕合成效果）
        env.liquidGlassOpacity = 0.25
        checks.append(await checkGeometry("03_glass25_dark_scrolled", window: mainWin, model: model))
        await snap("03_glass25_dark_scrolled", window: mainWin, includeBehindWindowRegion: true)

        NSApp.appearance = NSAppearance(named: .aqua)
        checks.append(await checkGeometry("04_glass25_light_scrolled", window: mainWin, model: model))
        await snap("04_glass25_light_scrolled", window: mainWin, includeBehindWindowRegion: true)

        // 4. 0% 浅色（验证后方彩色窗口透出顶部）
        env.liquidGlassOpacity = 0.0
        checks.append(await checkGeometry("05_glass0_light_scrolled", window: mainWin, model: model))
        await snap("05_glass0_light_scrolled", window: mainWin, includeBehindWindowRegion: true)

        // 5. 65% 与 100% 实底验证
        env.liquidGlassOpacity = 0.65
        checks.append(await checkGeometry("06_glass65_light", window: mainWin, model: model))
        await snap("06_glass65_light", window: mainWin, includeBehindWindowRegion: true)

        env.liquidGlassOpacity = 1.0
        checks.append(await checkGeometry("07_glass100_light", window: mainWin, model: model))
        await snap("07_glass100_light", window: mainWin, includeBehindWindowRegion: true)

        // 6. 搜索活跃（验证匹配计数与上下箭头位于同一合并行）
        env.liquidGlassOpacity = 0.25
        NSApp.appearance = NSAppearance(named: .darkAqua)
        tab1.state.searchQuery = "SearchToken"
        tab1.state.performSearch()
        _ = await waitFor("search hits or done", timeout: 4.0) { !tab1.state.searchInProgress && !tab1.state.searchHits.isEmpty }
        checks.append(await checkGeometry("08_search_active_1280", window: mainWin, model: model))
        await snap("08_search_active_1280", window: mainWin, includeBehindWindowRegion: true)

        // 7. 窄窗口 760 与 640（含 3 个标签，验证横向滚动裁剪不盖住右侧控件）
        mainWin.setFrame(NSRect(x: 80, y: 120, width: 760, height: 760), display: true)
        checks.append(await checkGeometry("09_width_760_search", window: mainWin, model: model))
        await snap("09_width_760_search", window: mainWin, includeBehindWindowRegion: true)

        mainWin.setFrame(NSRect(x: 80, y: 120, width: 640, height: 760), display: true)
        checks.append(await checkGeometry("10_width_640_search", window: mainWin, model: model))
        await snap("10_width_640_search", window: mainWin, includeBehindWindowRegion: true)

        // 清空搜索并回到 1280
        tab1.state.searchQuery = ""
        mainWin.setFrame(NSRect(x: 80, y: 120, width: 1280, height: 840), display: true)

        // 8. 组织模式与工具栏定制前后
        tab1.state.isSelectionMode = true
        await pumpLayout(mainWin, rounds: 5)
        await snap("11_organizer_mode", window: mainWin)
        tab1.state.isSelectionMode = false

        // 工具栏定制打开与取消
        if let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: mainWin) {
            ctrl.openCustomizationPanel()
            _ = await waitFor("palette running", timeout: 3.0) { mainWin.toolbar?.customizationPaletteIsRunning == true }
            checks.append(await checkGeometry("12_palette_open", window: mainWin, model: model))
            ctrl.cancelCustomizationPalette()
            _ = await waitFor("palette closed", timeout: 3.0) { mainWin.toolbar?.customizationPaletteIsRunning == false }
            checks.append(await checkGeometry("13_after_palette_cancel", window: mainWin, model: model))
        }

        // 9. 独立窗口（NSHostingView）
        if let detached = WorkspaceCoordinator.shared.openInNewWindow(tab: model.tabs.last!, from: model),
           let detachedModel = WorkspaceCoordinator.shared.windowModel(for: detached) {
            _ = await waitFor("detached viewport ready") { findViewport(in: detached.contentView) != nil }
            checks.append(await checkGeometry("14_detached_window", window: detached, model: detachedModel))
            await snap("14_detached_window", window: detached, includeBehindWindowRegion: true)
            detached.delegate = nil
            detached.close()
        }

        // 10. 切回普通外观（非液体玻璃）对照
        env.appearance = .system
        NSApp.appearance = NSAppearance(named: .aqua)
        checks.append(await checkGeometry("15_system_light_1280", window: mainWin, model: model))
        await snap("15_system_light_1280", window: mainWin)

        let allOK = checks.allSatisfy { ($0["viewport_below_strip"] as? Bool == true) && ($0["strip_below_toolbar"] as? Bool == true) }
        report["checks"] = checks
        report["all_geometry_checks_passed"] = allOK
        report["completed"] = true
        writeReport(report, outDir: outDir)
        log("COMPLETED all_geometry_checks_passed=\(allOK)")
    }

    private static func writeReport(_ report: [String: Any], outDir: String) {
        let url = URL(fileURLWithPath: "\(outDir)/smoke_report.json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
        let summary = report.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
        try? summary.write(toFile: "\(outDir)/smoke_summary.txt", atomically: true, encoding: .utf8)
    }

    @MainActor
    private static func runToolbarProbe(outDir: String) async {
        func log(_ s: String) {
            FileHandle.standardError.write("[PROBE] \(s)\n".data(using: .utf8)!)
        }
        func realCap(_ name: String, window: NSWindow? = nil) {
            let target = window ?? NSApp.windows.first(where: { $0.title == "GerbeePDF" || ($0.isVisible && $0.frame.width > 400) })
            guard let w = target, w.isVisible else { log("no window for \(name)"); return }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            let wid = w.windowNumber
            let task = Process()
            task.launchPath = "/usr/sbin/screencapture"
            task.arguments = ["-x", "-o", "-l", "\(wid)", "\(outDir)/\(name).png"]
            try? task.run()
            task.waitUntilExit()
        }
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) ?? NSApp.mainWindow else {
            log("fatal no window")
            return
        }
        win.setFrame(NSRect(x: 100, y: 120, width: 1360, height: 860), display: true)
        log("initial toolbar=\(String(describing: win.toolbar)) id=\(win.toolbar?.identifier ?? "")")
        for it in win.toolbar?.items ?? [] {
            if let v = it.view {
                log("  item \(it.itemIdentifier.rawValue) frameInWin=\(v.convert(v.bounds, to: nil))")
            } else {
                log("  item \(it.itemIdentifier.rawValue) noView label=\(it.label)")
            }
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        realCap("p01_initial", window: win)

        // Narrow window test
        log("contentMinSize=\(win.contentMinSize)")
        win.contentMinSize = NSSize(width: 480, height: 500)
        win.setFrame(NSRect(x: 100, y: 120, width: 480, height: 860), display: true)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        log("narrow 760 items=\(win.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [])")
        realCap("p02_narrow760", window: win)
        win.setFrame(NSRect(x: 100, y: 120, width: 1360, height: 860), display: true)

        // Custom layout + reset
        let store = ToolbarLayoutStore.shared
        var custom = ToolbarCatalog.defaultLayout
        ToolbarCatalog.insert(.command(.moreOcr), into: &custom, at: 2)
        store.save(custom)
        try? await Task.sleep(nanoseconds: 800_000_000)
        log("after custom save items=\(win.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [])")
        realCap("p03_custom", window: win)

        store.resetToDefault()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        log("after reset default loadEqual=\(store.load() == ToolbarCatalog.defaultLayout) items=\(win.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [])")

        // Liquid glass light & dark real screenshots with document open
        let tbBeforeOpen = win.toolbar
        log("before openFile toolbar=\(ObjectIdentifier(tbBeforeOpen!)) delegate=\(String(describing: tbBeforeOpen?.delegate)) items=\(tbBeforeOpen?.items.map { $0.itemIdentifier.rawValue } ?? [])")
        WorkspaceCoordinator.shared.openFile(URL(fileURLWithPath: "/Users/gerbee/Desktop/PROFORMA INVOICE -Shanghai Texfuture Exhibition Co.,Ltd.( 2026 October) .pdf"), in: WorkspaceCoordinator.shared.mainWindow, activate: true)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        log("after openFile toolbarSame=\(win.toolbar === tbBeforeOpen) toolbar=\(String(describing: win.toolbar.map { ObjectIdentifier($0) })) items=\(win.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [])")
        log("window.titleVisibility=\(win.titleVisibility.rawValue) title=\(win.title) frameView subviews=\((win.contentView?.superview?.subviews.map { "\($0.className):\($0.frame)" }) ?? [])")
        try? await Task.sleep(nanoseconds: 800_000_000)
        log("after openFile +0.8s toolbarSame=\(win.toolbar === tbBeforeOpen) items=\(win.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [])")
        realCap("p04b_reader_after_reattach", window: win)
        log("after openFile charCount=\((WorkspaceCoordinator.shared.activeState?.document?.string ?? "").count)")
        realCap("p04_normal_light", window: win)

        let env = AppEnvironment.shared
        env.appearance = .liquidGlass
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        realCap("p05_glass_light", window: win)

        // Diagnose clickability and flicker on open document
        if let curTb = win.toolbar {
            var transitions = 0
            var timerObs: [NSObjectProtocol] = []
            for it in curTb.items where it.itemIdentifier.rawValue.hasPrefix("gerbee.cmd.") {
                var last = it.isEnabled
                let obs = it.observe(\.isEnabled, options: [.new]) { obj, _ in
                    _ = obj
                    last.toggle()
                    transitions += 1
                }
                _ = obs
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            log("3s flicker check transitions=\(transitions)")
            _ = timerObs
            let act = WorkspaceCoordinator.shared.activeState
            log("activeState nil? \(act == nil), hasDoc=\(act?.document != nil), needsPw=\(act?.needsPassword ?? false), keyWin==win? \(NSApp.keyWindow === win), mainWindow model state hasDoc=\(WorkspaceCoordinator.shared.mainWindow.activeState?.document != nil)")
            for it in curTb.items {
                let en = it.isEnabled
                let tgt = it.target.map { String(describing: type(of: $0)) } ?? "nil"
                let actSel = it.action.map { String(describing: $0) } ?? "nil"
                log("  it \(it.itemIdentifier.rawValue) enabled=\(en) target=\(tgt) action=\(actSel) view=\(String(describing: it.view))")
            }
            // Test programmatic perform of a toolbar item action via NSApp.sendAction
            if let saveBtn = curTb.items.first(where: { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .fileSaveAs) }) ?? curTb.items.first(where: { $0.itemIdentifier.rawValue.hasPrefix("gerbee.cmd.") && $0.isEnabled }) {
                log("click test sending action on \(saveBtn.itemIdentifier.rawValue) via NSApp.sendAction")
                let ok = NSApp.sendAction(saveBtn.action!, to: saveBtn.target, from: saveBtn)
                log("sendAction returned \(ok)")
            }
        }
        log("glass isActive=\(LiquidGlassEnvironmentState.shared.isActive(for: .liquidGlass))")
        NSApp.appearance = NSAppearance(named: .aqua)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        realCap("p05b_glass_light_aqua", window: win)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        realCap("p06_glass_dark", window: win)
        NSApp.appearance = nil
        env.appearance = .system
        try? await Task.sleep(nanoseconds: 800_000_000)
        log("probe finished")
    }

    /// 跨重启持久化验证（第二次启动 App 时执行）：读取磁盘上真实加载的 AppAppearance 与 ToolbarLayoutStore，
    /// 并与运行中的 NSToolbar.items 对照，写 persistence_report.json 后恢复用户原外观并退出。
    /// 实机拖拽验证：在真实定制面板草稿与真实主窗口原生工具栏上执行拖入、排序、拖出、外部拖放与持久化闭环。
    @MainActor
    private static func runRealDragProbe(outDir: String) async {
        func log(_ s: String) { FileHandle.standardError.write("[DRAG-PROBE] \(s)\n".data(using: .utf8)!) }
        var result: [String: Any] = [:]
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        ToolbarLayoutStore.shared.resetToDefault()
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let mainWin = WorkspaceCoordinator.shared.mainWindow.nsWindow ?? NSApp.mainWindow else {
            result["error"] = "no main window"
            writeDragReport(result, outDir: outDir)
            return
        }

        // Part A: Live toolbar external drop (palette -> real NSToolbar) via attachment insertSlotFromDrop
        let beforeItems = ToolbarLayoutStore.shared.load()
        let dropTargetSlot: ToolbarSlotItem = beforeItems.contains(.command(.fileSaveAs)) ? .command(.appSettings) : .command(.fileSaveAs)
        let hadIt = beforeItems.contains(dropTargetSlot)
        if let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: mainWin), let tid = dropTargetSlot.commandID {
            let inserted = ctrl.insertSlotFromDrop(dropTargetSlot, at: 2)
            try? await Task.sleep(nanoseconds: 600_000_000)
            let liveIds = mainWin.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? []
            result["live_drop_insert_ok"] = inserted && !hadIt
                && liveIds.contains(ToolbarItemMapping.identifier(for: tid).rawValue)
                && ToolbarLayoutStore.shared.load().contains(dropTargetSlot)
        } else {
            result["live_drop_insert_ok"] = false
        }

        // Part B: Duplicate drop rejected (non-space items unique)
        if let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: mainWin) {
            let dup = ctrl.insertSlotFromDrop(.command(.moreOcr), at: 5)
            // insertSlotFromDrop moves existing when non-space; verify no duplicates
            let countOcr = mainWin.toolbar?.items.filter { $0.itemIdentifier == ToolbarItemMapping.identifier(for: .moreOcr) }.count ?? 0
            result["no_duplicate_after_repeat_drop"] = (countOcr == 1)
            _ = dup
        }

        // Isolate Part C from Part A/B persisted items
        ToolbarLayoutStore.shared.resetToDefault()
        try? await Task.sleep(nanoseconds: 800_000_000)

        // Part C: Native reorder notification -> persistence sync (simulates AppKit reorder callback path)
        if let tb = mainWin.toolbar, let ctrl = GerbeeToolbarAttachmentRegistry.controller(for: mainWin) {
            // Wait out the post-programmatic-apply native sync suppression window (user drags happen after UI settles)
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            // Simulate user moving a toolbar item in native toolbar: move item at index 1 to end of managed items
            let moving = tb.items[1]
            // Find last managed index
            var lastManaged = tb.items.count - 1
            while lastManaged > 0 {
                let id = tb.items[lastManaged].itemIdentifier
                if id == .space || id == .flexibleSpace || id.rawValue.hasPrefix(ToolbarItemMapping.commandPrefix) || id == GerbeeToolbarAttachment.searchItemIdentifier { break }
                lastManaged -= 1
            }
            // Use native removeItem/insertItem API (AppKit public APIs used during drag reorder)
            tb.removeItem(at: 1)
            tb.insertItem(withItemIdentifier: moving.itemIdentifier, at: max(1, lastManaged - 1))
            ctrl.syncFromNativeOrderNow()
            let persistedOrder = ToolbarLayoutStore.shared.load()
            let liveCmdIds = tb.items.compactMap { ToolbarItemMapping.commandID(from: $0.itemIdentifier) }
            let persistedCmdIds = persistedOrder.compactMap { $0.commandID }
            result["native_reorder_synced_to_store"] = (liveCmdIds == persistedCmdIds)
            result["native_reorder_order_sample"] = persistedOrder.map { $0.title }.joined(separator: ",")
        }

        // Part D: Customization palette draft drag-to-add, drag-to-reorder, drag-out-remove + Cancel vs Done
        let m = ToolbarCustomizationModel(initialItems: ToolbarCatalog.defaultLayout, displayMode: .iconOnly)
        _ = m.handleDrop(payloadJSON: ToolbarDragPayload(palette: .command(.fileSaveAs)).jsonString, before: m.draftSlots[1].id)
        let afterAdd = m.draftItems
        // Move last item (search) to front via handleDrop existing
        if let searchDraft = m.draftSlots.first(where: { $0.item == .search }) {
            _ = m.handleDrop(payloadJSON: ToolbarDragPayload(existing: searchDraft).jsonString, before: m.draftSlots.first?.id)
        }
        let afterMove = m.draftItems
        // Drag out remove fileSaveAs
        if let saveAsDraft = m.draftSlots.first(where: { $0.item == .command(.fileSaveAs) }) {
            _ = m.handleDropOutsideToolbarStrip(payloadJSON: ToolbarDragPayload(existing: saveAsDraft).jsonString)
        }
        let afterRemove = m.draftItems
        result["draft_drag_add_remove_reorder_ok"] = afterAdd.contains(.command(.fileSaveAs))
            && afterMove.first == .search
            && !afterRemove.contains(.command(.fileSaveAs))

        // Isolate store before Cancel test
        ToolbarLayoutStore.shared.save(ToolbarCatalog.defaultLayout)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let storeBeforeCancel = ToolbarLayoutStore.shared.load()
        m.cancel()
        try? await Task.sleep(nanoseconds: 300_000_000)
        result["cancel_discards_palette_drag"] = (ToolbarLayoutStore.shared.load() == storeBeforeCancel)
            && !ToolbarLayoutStore.shared.load().contains(.command(.fileSaveAs))

        // Done commits changes
        ToolbarLayoutStore.shared.resetToDefault()
        try? await Task.sleep(nanoseconds: 400_000_000)
        let m2 = ToolbarCustomizationModel(initialItems: ToolbarLayoutStore.shared.load(), displayMode: .iconOnly)
        // Move an existing item (filePrint) to first position via drag-to-reorder
        if let printDraft = m2.draftSlots.first(where: { $0.item == .command(.filePrint) }) {
            _ = m2.handleDrop(payloadJSON: ToolbarDragPayload(existing: printDraft).jsonString, before: m2.draftSlots[0].id)
        }
        m2.commit()
        try? await Task.sleep(nanoseconds: 800_000_000)
        let liveAfterDone = mainWin.toolbar?.items.compactMap { ToolbarItemMapping.commandID(from: $0.itemIdentifier) } ?? []
        result["done_applies_live_immediately"] = liveAfterDone.first == .filePrint
            && ToolbarLayoutStore.shared.load().first?.commandID == .filePrint

        // Restore default after test
        ToolbarLayoutStore.shared.resetToDefault()
        try? await Task.sleep(nanoseconds: 500_000_000)
        result["restored_default_toolbar"] = (ToolbarLayoutStore.shared.load() == ToolbarCatalog.defaultLayout)

        writeDragReport(result, outDir: outDir)
        log("report=\(result)")
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private static func writeDragReport(_ result: [String: Any], outDir: String) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "\(outDir)/drag_report.json"))
        }
    }

    @MainActor
    private static func runPersistenceProbe(outDir: String) async {
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        var report: [String: Any] = [:]
        report["persisted_appearance_loaded"] = AppAppearance.load().rawValue
        report["env_appearance_is_liquid_glass"] = AppEnvironment.shared.appearance == .liquidGlass
        report["stored_layout_contains_saveAs_and_space"] = {
            let loaded = ToolbarLayoutStore.shared.load()
            return loaded.contains(.command(.fileSaveAs)) && loaded.contains(.space)
        }()
        if let win = WorkspaceCoordinator.shared.mainWindow.nsWindow ?? NSApp.mainWindow, let tb = win.toolbar {
            let ids = tb.items.map { $0.itemIdentifier.rawValue }
            report["live_toolbar_contains_saveAs"] = ids.contains(ToolbarItemMapping.identifier(for: .fileSaveAs).rawValue)
            report["live_toolbar_item_ids"] = ids.joined(separator: ",")
        }
        report["glass_native_active"] = LiquidGlassEnvironmentState.shared.isActive(for: AppEnvironment.shared.appearance)
        // Restore user's default appearance and default toolbar after persistence verification
        AppEnvironment.shared.appearance = .system
        ToolbarLayoutStore.shared.resetToDefault()
        report["cleaned_up_after_verify"] = (AppAppearance.load() == .system && ToolbarLayoutStore.shared.load() == ToolbarCatalog.defaultLayout)
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "\(outDir)/persistence_report.json"))
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        NSApp.terminate(nil)
    }

}

private func summarySnapshot(_ report: [String: Any]) -> String {
    report.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
}
