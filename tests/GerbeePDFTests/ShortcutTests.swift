// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
@testable import PDFCoreKit

/// #28 自定义快捷键 + 老板键：动作注册表完整性、默认全空、冲突检测、持久化编解码。
final class ShortcutTests: XCTestCase {

    // MARK: - 注册表完整性

    func testAllCommandIDsRegisteredOnce() {
        let rawIDs = CommandID.allCases.map(\.rawValue)
        XCTAssertEqual(Set(rawIDs).count, rawIDs.count, "CommandID rawValue 不能重复")
        let registryIDs = CommandRegistry.all.map(\.id)
        XCTAssertEqual(Set(registryIDs), Set(CommandID.allCases), "每个 CommandID 都必须在 CommandRegistry.all 中登记")
        XCTAssertEqual(registryIDs.count, CommandID.allCases.count, "注册表不能重复登记同一动作")
        for def in CommandRegistry.all {
            XCTAssertFalse(def.title.isEmpty, "\(def.id) 缺少标题")
            XCTAssertFalse(def.detail.isEmpty, "\(def.id) 缺少说明")
            XCTAssertFalse(def.category.isEmpty, "\(def.id) 缺少分类")
        }
    }

    func testAllAppStateSheetFlagsAreCovered() {
        // 与 AppState 的 @Published var showXxxSheet / showXxx 布尔开关一一对应（共 47 个）。
        let expectedFlags: Set<String> = [
            "showMergeSheet", "showSplitSheet", "showExportImagesSheet", "showCompressSheet",
            "showWatermarkSheet", "showHeaderFooterSheet", "showBookmarkSheet", "showEncryptSheet",
            "showRedactSheet", "showFormSheet", "showSignatureSheet", "showVolumeSheet",
            "showMetadataSheet", "showOCRCSheet", "showWordExportSheet", "showAnnotationPanel",
            "showAbout", "showSettings", "showFinderGuide", "showExtractImagesSheet",
            "showCropSheet", "showPageSizeSheet", "showNUpSheet", "showBookletSheet",
            "showPosterSheet", "showHalveSheet", "showRepairSheet", "showFlattenSheet",
            "showColorSheet", "showEditMetadataSheet", "showCompareSheet", "showImportSheet",
            "showWorkflowSheet", "showPrintSheet", "showPrepressChainSheet", "showRenameSheet",
            "showInterleaveSheet", "showMarkdownExportSheet", "showBleedSheet", "showStraddleSealSheet",
            "showBatchStampSheet", "showStructuredDataSheet", "showAIAssistantSheet", "showInvoicePackSheet",
            "showRenameFromListSheet", "showOutlineSheet", "showWorkflowBatchSheet",
        ]
        let registered = Set(CommandRegistry.all.compactMap(\.sheetFlag))
        XCTAssertTrue(expectedFlags.isSubset(of: registered),
                      "缺少面板动作：\(expectedFlags.subtracting(registered).sorted())")
        XCTAssertEqual(expectedFlags.count, 47)
        for flag in expectedFlags {
            let matches = CommandRegistry.all.filter { $0.sheetFlag == flag }
            XCTAssertEqual(matches.count, 1, "面板 \(flag) 应且仅应由一个动作控制，实际 \(matches.count) 个")
        }
    }

    func testMorePanelHas38OrderedToolsMatchingMetadataSheet() {
        let items = CommandRegistry.morePanelCommands
        XCTAssertEqual(items.count, 38, "「更多」面板应有 38 个工具按钮")
        XCTAssertEqual(items.compactMap(\.morePanelOrder), Array(0..<38), "排序必须连续唯一")
        let expectedTitles = [
            "裁剪页面", "修改页面尺寸", "N 合 1", "小册子", "海报分块", "一页拆两半", "颜色与色域", "打印", "印前处理链",
            "编辑 PDF 文字", "填表与签章", "水印", "页眉页脚", "书签", "拍平批注表单",
            "加密 / 解密", "真涂黑脱敏", "清理元数据", "编辑文档属性", "离线 OCR",
            "导出 Word", "导入转 PDF", "提取内嵌图片", "对比 PDF", "修复 PDF", "元素体积分析",
            "批量工作流", "批量重命名", "奇偶交错合并", "导出 Markdown", "出血与裁切线", "骑缝章",
            "批量盖章", "表格/键值导出", "AI 助手", "发票识别拼版", "按清单改名", "文字转曲",
        ]
        XCTAssertEqual(items.compactMap(\.morePanelTitle), expectedTitles)
        for group in CommandRegistry.morePanelGroupOrder {
            XCTAssertEqual(CommandRegistry.morePanelCommands(inGroup: group).count,
                           group == "页面版面" ? 9 : group == "批注、表单与印章" ? 6 : group == "安全与隐私" ? 5 : 18,
                           "\(group) 数量不符")
        }
        // 每个动作都有唯一的「更多」面板分组和图标
        for item in items {
            XCTAssertNotNil(item.morePanelGroup)
            XCTAssertNotNil(item.icon)
            XCTAssertNotNil(item.accent)
        }
    }

    func testGroupedByCategoryCoversEveryAction() {
        let groups = CommandRegistry.groupedByCategory
        XCTAssertEqual(groups.map(\.definitions.count).reduce(0, +), CommandRegistry.all.count)
        XCTAssertEqual(Set(groups.map(\.category)), Set(CommandRegistry.all.map(\.category)))
        for (category, defs) in groups {
            XCTAssertTrue(defs.allSatisfy { $0.category == category })
        }
    }

    // MARK: - 默认全空

    // MARK: - 首次自动写入推荐预设（Issue #32）

    func testDefaultStoreSeedsRecommendedPresetsOnFirstLaunch() {
        let store = CommandShortcutStore(applyDefaults: true)
        XCTAssertFalse(store.bindings.isEmpty, "首次启动应自动写入推荐预设（#32）")
        XCTAssertNil(store.bossKey, "老板键不随推荐预设写入")
        XCTAssertEqual(store.displayString(for: .fileOpen), "⌘O")
        XCTAssertEqual(store.displayString(for: .fileSave), "⌘S")
        XCTAssertEqual(store.displayString(for: .filePrint), "⌘P")
        XCTAssertEqual(store.displayString(for: .fileBatchPrint), "⇧⌘P")
        XCTAssertEqual(store.displayString(for: .editUndo), "⌘Z")
        XCTAssertEqual(store.bindings, CommandShortcutStore.recommendedBindings)
    }

    func testEmptyStoreRemainsEmptyWithoutApplyDefaults() {
        let store = CommandShortcutStore()
        XCTAssertTrue(store.bindings.isEmpty, "显式构造空 store 不预填写入（供测试/清空）")
        XCTAssertNil(store.displayString(for: .fileOpen))
    }

    func testLoadingWithoutSavedDataSeedsDefaultsOnFirstLaunch() {
        let suite = "GerbeePDFShortcutTests-empty-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CommandShortcutStore.load(from: defaults, applyDefaults: true)
        XCTAssertFalse(store.bindings.isEmpty, "首次启动加载应写入推荐预设")
        XCTAssertEqual(store.bindings.count, CommandShortcutStore.recommendedBindings.count)
        XCTAssertNil(store.bossKey)
        XCTAssertNotNil(defaults.data(forKey: CommandShortcutStore.defaultsKey), "预设落盘，后续用户清空不会反复覆盖")
    }

    func testSavedEmptyConfigIsNotOverwrittenByDefaults() {
        let suite = "GerbeePDFShortcutTests-cleared-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // 用户主动清空后保存 → 再次加载应保持为空（不再强制写回预设）
        CommandShortcutStore().save(to: defaults)
        let loaded = CommandShortcutStore.load(from: defaults, applyDefaults: true)
        XCTAssertTrue(loaded.bindings.isEmpty, "用户清空全部快捷键后不得被首次预设覆盖")
    }

    func testRecommendedBindingsOnlyWrittenOnExplicitAction() {
        // 推荐模板存在，且首次启动/恢复时写出
        XCTAssertGreaterThanOrEqual(CommandShortcutStore.recommendedBindings.count, 30)
        XCTAssertEqual(CommandShortcutStore.recommendedBindings[.fileOpen]?.displayString, "⌘O")
        XCTAssertEqual(CommandShortcutStore.recommendedBindings[.fileSaveAs]?.displayString, "⇧⌘S")
        XCTAssertEqual(CommandShortcutStore.recommendedBindings[.fileBatchPrint]?.displayString, "⇧⌘P")
        let store = CommandShortcutStore()
        XCTAssertNil(store.binding(for: .fileOpen))
        store.applyRecommendedBindings()
        XCTAssertEqual(store.bindings.count, CommandShortcutStore.recommendedBindings.count)
        XCTAssertEqual(store.binding(for: .fileOpen)?.displayString, "⌘O")
        // 所有预设键位均无重复，且均通过系统保留校验
        let canonical = Set(CommandShortcutStore.recommendedBindings.values.map(\.canonicalID))
        XCTAssertEqual(canonical.count, CommandShortcutStore.recommendedBindings.count, "预设键位不能互相冲突")
        for (id, chord) in CommandShortcutStore.recommendedBindings {
            XCTAssertNil(chord.validationError(), "\(id) 的预设键位 \(chord.displayString) 必须合法")
        }
    }

    // MARK: - 键位校验与冲突

    func testChordValidationRejectsModifierOnlyAndPlainKeys() {
        // 单独修饰键：构造阶段即被拒绝（无法成为快捷键）
        XCTAssertNil(CommandShortcut(keyCode: 0x37, modifiers: [.command]))
        XCTAssertNil(CommandShortcut(keyCode: 0x3B, modifiers: [.control]))
        for code in CommandShortcut.modifierKeyCodes {
            XCTAssertNil(CommandShortcut(keyCode: code, modifiers: [.command]), "修饰键键码 \(code) 不能作为快捷键")
        }
        // 普通字母无修饰 / 仅 Shift 无修饰
        XCTAssertNotNil(CommandShortcut(keyCode: 0x00, modifiers: [])?.validationError())
        XCTAssertNotNil(CommandShortcut(keyCode: 0x00, modifiers: [.shift])?.validationError())
        // 合法组合
        XCTAssertNil(CommandShortcut(keyCode: 0x04, modifiers: [.control, .option])?.validationError())
        XCTAssertNil(CommandShortcut(keyCode: 0x00, modifiers: [.command])?.validationError())
        XCTAssertNil(CommandShortcut(keyCode: 0x7A, modifiers: [])?.validationError(), "F1 可单独使用")
        XCTAssertNil(CommandShortcut(keyCode: 0x63, modifiers: [.shift])?.validationError(), "Shift+F3 可单独使用")
    }

    func testReservedSystemShortcutsRejected() {
        let reserved: [(String, ShortcutModifiers)] = [
            ("Q", [.command]), ("H", [.command]), ("H", [.command, .option]),
            ("M", [.command]), ("W", [.command]), ("F", [.command, .control]),
            ("Tab", [.command]), ("Space", [.command]), ("Escape", [.command, .option]),
        ]
        for (token, mods) in reserved {
            let chord = CommandShortcut(token: token, modifiers: mods)!
            let err = chord.validationError()
            XCTAssertNotNil(err, "\(chord.displayString) 应被拒绝")
            XCTAssertTrue(err?.contains("系统保留") == true, "\(chord.displayString) 应说明是系统保留键位")
        }
        // 同键不同修饰（不在保留清单）允许
        XCTAssertNil(CommandShortcut(token: "H", modifiers: [.control, .option])?.validationError())
    }

    func testShortcutFormattingAndCanonicalIdentity() {
        let chord = CommandShortcut(token: "H", modifiers: [.control, .option])!
        XCTAssertEqual(chord.displayString, "⌃⌥H")
        let full = CommandShortcut(token: "S", modifiers: [.command, .option, .shift, .control])!
        XCTAssertEqual(full.displayString, "⌃⌥⇧⌘S")
        // Carbon 修饰键换算
        XCTAssertEqual(ShortcutModifiers.command.carbonModifiers, 256)
        XCTAssertEqual(ShortcutModifiers.shift.carbonModifiers, 512)
        XCTAssertEqual(ShortcutModifiers.option.carbonModifiers, 2048)
        XCTAssertEqual(ShortcutModifiers.control.carbonModifiers, 4096)
        XCTAssertEqual(ShortcutModifiers([.command, .shift]).carbonModifiers, 256 | 512)
        // 规范 ID 用物理键码 + 修饰键
        XCTAssertEqual(chord.canonicalID, "\(chord.keyCode):\(ShortcutModifiers([.control, .option]).rawValue)")
    }

    func testConflictDetectionBetweenActionsAndBossKey() {
        let store = CommandShortcutStore()
        let chord = CommandShortcut(token: "H", modifiers: [.control, .option])!
        XCTAssertEqual(store.setBinding(chord, for: .moreWatermark), .success)
        // 同一键位被另一动作占用 → 冲突并给出占用动作名
        XCTAssertEqual(store.setBinding(chord, for: .moreHeaderFooter),
                       .conflict(existingID: .moreWatermark, existingTitle: "水印"))
        XCTAssertNil(store.binding(for: .moreHeaderFooter))
        XCTAssertEqual(store.binding(for: .moreWatermark), chord)

        // 显式替换：旧动作被清空
        XCTAssertEqual(store.setBinding(chord, for: .moreHeaderFooter, replaceConflicts: true), .success)
        XCTAssertNil(store.binding(for: .moreWatermark))
        XCTAssertEqual(store.binding(for: .moreHeaderFooter), chord)

        // 老板键与本地动作冲突
        XCTAssertEqual(store.setBossKey(chord), .conflict(existingID: .moreHeaderFooter, existingTitle: "页眉页脚"))
        XCTAssertNil(store.bossKey)

        // 老板键先占用，动作绑定同键位冲突
        let bossChord = CommandShortcut(token: "B", modifiers: [.control, .option])!
        XCTAssertEqual(store.setBossKey(bossChord), .success)
        XCTAssertEqual(store.setBinding(bossChord, for: .moreWatermark),
                       .conflict(existingID: nil, existingTitle: "隐藏/显示窗口（老板键）"))
        // 清除老板键后可绑定
        store.clearBossKey()
        XCTAssertNil(store.bossKey)
        XCTAssertEqual(store.setBinding(bossChord, for: .moreWatermark), .success)
    }

    func testInvalidChordReturnsInvalidReason() {
        let store = CommandShortcutStore()
        let reserved = CommandShortcut(token: "Q", modifiers: [.command])!
        let result = store.setBinding(reserved, for: .fileSave)
        guard case .invalid(let reason) = result else {
            return XCTFail("保留键应返回 invalid")
        }
        XCTAssertTrue(reason.contains("系统保留"))
        XCTAssertNil(store.binding(for: .fileSave))

        // 单独修饰键在 CommandShortcut 构造阶段就被过滤，无法进入存储
        XCTAssertNil(CommandShortcut(keyCode: 0x37, modifiers: [.command]))
        XCTAssertNil(CommandShortcut(keyCode: 0x3F, modifiers: []), "Fn 单独也不可作为快捷键")
    }

    // MARK: - 持久化

    func testPersistenceRoundTripThroughUserDefaults() {
        let suite = "GerbeePDFShortcutTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CommandShortcutStore()
        let chord = CommandShortcut(token: "W", modifiers: [.control, .option])!
        let boss = CommandShortcut(token: "H", modifiers: [.control, .option])!
        XCTAssertEqual(store.setBinding(chord, for: .moreWatermark), .success)
        XCTAssertEqual(store.setBossKey(boss), .success)
        store.save(to: defaults)
        XCTAssertNotNil(defaults.data(forKey: CommandShortcutStore.defaultsKey))

        let loaded = CommandShortcutStore.load(from: defaults)
        XCTAssertEqual(loaded.binding(for: .moreWatermark), chord)
        XCTAssertEqual(loaded.bossKey, boss)
        XCTAssertEqual(loaded.bindings.count, 1)
    }

    func testCorruptedOrWrongVersionDataFallsBackToEmpty() {
        // 损坏 JSON
        XCTAssertNil(CommandShortcutStore.decodeSnapshot(Data("not-json".utf8)))
        // 错误版本
        let wrongVersion = #"{"version":999,"bindings":{"file.save":{"keyCode":1,"key":"S","modifiers":["command"]}}}"#
        XCTAssertNil(CommandShortcutStore.decodeSnapshot(Data(wrongVersion.utf8)))
        // 未知动作 / 非法键位 / 重复键位在 sanitize 阶段被剔除
        let payload = """
        {"version":1,"bindings":{"file.save":{"keyCode":1,"key":"S","modifiers":["command"]},"unknown.action":{"keyCode":0,"key":"A","modifiers":["command"]},"edit.undo":{"keyCode":1,"key":"S","modifiers":["command"]},"file.open":{"keyCode":0,"key":"A","modifiers":[]}},"bossKey":{"keyCode":1,"key":"S","modifiers":["command"]}}
        """
        let snap = CommandShortcutStore.decodeSnapshot(Data(payload.utf8))
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.bindings.count, 1, "未知动作/非法键位/重复键位应被剔除")
        XCTAssertNotNil(snap?.bindings["file.save"])
        XCTAssertNil(snap?.bindings["unknown.action"])
        XCTAssertNil(snap?.bindings["file.open"])
        XCTAssertNil(snap?.bossKey, "老板键与本地键位冲突时应清空")
    }

    func testResetAllClearsEverything() {
        let store = CommandShortcutStore()
        store.setBinding(CommandShortcut(token: "S", modifiers: [.command])!, for: .fileSave)
        store.setBossKey(CommandShortcut(token: "H", modifiers: [.control, .option])!)
        store.resetAll()
        XCTAssertTrue(store.bindings.isEmpty)
        XCTAssertNil(store.bossKey)
    }

    func testTabFixedShortcutsAreReservedOnMac() {
        let store = CommandShortcutStore()
        for chord in [
            CommandShortcut(token: "T", modifiers: [.command])!,
            CommandShortcut(token: "Tab", modifiers: [.control])!,
            CommandShortcut(token: "Tab", modifiers: [.control, .shift])!
        ] {
            if case .invalid(let reason) = store.setBinding(chord, for: .fileMerge) {
                XCTAssertTrue(reason.contains("固定键位"), "应提示固定键位：\(reason)")
            } else {
                XCTFail("\(chord.displayString) 应被拒绝为应用固定键位")
            }
        }
    }

    func testRestoreSnapshotRollsBackFailedBossKeyChange() {
        let store = CommandShortcutStore()
        let oldBoss = CommandShortcut(token: "H", modifiers: [.control, .option])!
        let oldSave = CommandShortcut(token: "S", modifiers: [.command])!
        XCTAssertEqual(store.setBossKey(oldBoss), .success)
        XCTAssertEqual(store.setBinding(oldSave, for: .fileSave), .success)

        let snap = store.snapshot
        let candidate = CommandShortcut(token: "K", modifiers: [.control, .option])!
        XCTAssertEqual(store.setBossKey(candidate), .success)
        XCTAssertEqual(store.bossKey, candidate)

        store.restoreSnapshot(snap)
        XCTAssertEqual(store.bossKey, oldBoss)
        XCTAssertEqual(store.binding(for: .fileSave), oldSave)
    }
}
