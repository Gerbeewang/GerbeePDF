// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

// MARK: - #28 自定义快捷键 + 老板键：纯模型（可单测）

/// 修饰键集合（固定显示顺序：⌃ ⌥ ⇧ ⌘）。
public struct ShortcutModifiers: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option  = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift   = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)

    /// 持久化与展示使用的规范名称（固定顺序 control, option, shift, command）。
    public var names: [String] {
        var out: [String] = []
        if contains(.control) { out.append("control") }
        if contains(.option) { out.append("option") }
        if contains(.shift) { out.append("shift") }
        if contains(.command) { out.append("command") }
        return out
    }

    public init(names: [String]) {
        var m: ShortcutModifiers = []
        for n in names {
            switch n.lowercased() {
            case "control", "ctrl", "⌃": m.insert(.control)
            case "option", "alt", "⌥": m.insert(.option)
            case "shift", "⇧": m.insert(.shift)
            case "command", "cmd", "⌘": m.insert(.command)
            default: break
            }
        }
        self = m
    }

    /// 菜单/录制框显示用符号（⌃⌥⇧⌘）。
    public var displaySymbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }

    /// Carbon `RegisterEventHotKey` 使用的修饰键常量（cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096）。
    public var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if contains(.command) { m |= 256 }
        if contains(.shift) { m |= 512 }
        if contains(.option) { m |= 2048 }
        if contains(.control) { m |= 4096 }
        return m
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let names = (try? container.decode([String].self)) ?? []
        self.init(names: names)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(names)
    }
}

// MARK: - 键位目录（物理虚拟键码 ↔ 规范键名 ↔ 显示文本）

public enum ShortcutKeyCatalog {
    public struct KeyInfo: Hashable, Sendable {
        public let keyCode: UInt16
        public let token: String
        public let display: String
        public let isFunctionKey: Bool
        public let isModifierLike: Bool
        public init(keyCode: UInt16, token: String, display: String, isFunctionKey: Bool = false, isModifierLike: Bool = false) {
            self.keyCode = keyCode
            self.token = token
            self.display = display
            self.isFunctionKey = isFunctionKey
            self.isModifierLike = isModifierLike
        }
    }

    /// 参考 macOS ANSI 虚拟键码（Carbon kVK_*）。
    public static let all: [KeyInfo] = [
        .init(keyCode: 0x00, token: "A", display: "A"),
        .init(keyCode: 0x01, token: "S", display: "S"),
        .init(keyCode: 0x02, token: "D", display: "D"),
        .init(keyCode: 0x03, token: "F", display: "F"),
        .init(keyCode: 0x04, token: "H", display: "H"),
        .init(keyCode: 0x05, token: "G", display: "G"),
        .init(keyCode: 0x06, token: "Z", display: "Z"),
        .init(keyCode: 0x07, token: "X", display: "X"),
        .init(keyCode: 0x08, token: "C", display: "C"),
        .init(keyCode: 0x09, token: "V", display: "V"),
        .init(keyCode: 0x0B, token: "B", display: "B"),
        .init(keyCode: 0x0C, token: "Q", display: "Q"),
        .init(keyCode: 0x0D, token: "W", display: "W"),
        .init(keyCode: 0x0E, token: "E", display: "E"),
        .init(keyCode: 0x0F, token: "R", display: "R"),
        .init(keyCode: 0x10, token: "Y", display: "Y"),
        .init(keyCode: 0x11, token: "T", display: "T"),
        .init(keyCode: 0x12, token: "1", display: "1"),
        .init(keyCode: 0x13, token: "2", display: "2"),
        .init(keyCode: 0x14, token: "3", display: "3"),
        .init(keyCode: 0x15, token: "4", display: "4"),
        .init(keyCode: 0x16, token: "6", display: "6"),
        .init(keyCode: 0x17, token: "5", display: "5"),
        .init(keyCode: 0x18, token: "=", display: "="),
        .init(keyCode: 0x19, token: "9", display: "9"),
        .init(keyCode: 0x1A, token: "7", display: "7"),
        .init(keyCode: 0x1B, token: "-", display: "-"),
        .init(keyCode: 0x1C, token: "8", display: "8"),
        .init(keyCode: 0x1D, token: "0", display: "0"),
        .init(keyCode: 0x1E, token: "]", display: "]"),
        .init(keyCode: 0x1F, token: "O", display: "O"),
        .init(keyCode: 0x20, token: "U", display: "U"),
        .init(keyCode: 0x21, token: "[", display: "["),
        .init(keyCode: 0x22, token: "I", display: "I"),
        .init(keyCode: 0x23, token: "P", display: "P"),
        .init(keyCode: 0x24, token: "Return", display: "↩"),
        .init(keyCode: 0x25, token: "L", display: "L"),
        .init(keyCode: 0x26, token: "J", display: "J"),
        .init(keyCode: 0x27, token: "'", display: "'"),
        .init(keyCode: 0x28, token: "K", display: "K"),
        .init(keyCode: 0x29, token: ";", display: ";"),
        .init(keyCode: 0x2A, token: "\\", display: "\\"),
        .init(keyCode: 0x2B, token: ",", display: ","),
        .init(keyCode: 0x2C, token: "/", display: "/"),
        .init(keyCode: 0x2D, token: "N", display: "N"),
        .init(keyCode: 0x2E, token: "M", display: "M"),
        .init(keyCode: 0x2F, token: ".", display: "."),
        .init(keyCode: 0x30, token: "Tab", display: "⇥"),
        .init(keyCode: 0x31, token: "Space", display: "空格"),
        .init(keyCode: 0x32, token: "`", display: "`"),
        .init(keyCode: 0x33, token: "Delete", display: "⌫"),
        .init(keyCode: 0x35, token: "Escape", display: "⎋"),
        .init(keyCode: 0x73, token: "Home", display: "↖"),
        .init(keyCode: 0x74, token: "PageUp", display: "⇞"),
        .init(keyCode: 0x75, token: "ForwardDelete", display: "⌦"),
        .init(keyCode: 0x77, token: "End", display: "↘"),
        .init(keyCode: 0x79, token: "PageDown", display: "⇟"),
        .init(keyCode: 0x7A, token: "F1", display: "F1", isFunctionKey: true),
        .init(keyCode: 0x78, token: "F2", display: "F2", isFunctionKey: true),
        .init(keyCode: 0x63, token: "F3", display: "F3", isFunctionKey: true),
        .init(keyCode: 0x76, token: "F4", display: "F4", isFunctionKey: true),
        .init(keyCode: 0x60, token: "F5", display: "F5", isFunctionKey: true),
        .init(keyCode: 0x61, token: "F6", display: "F6", isFunctionKey: true),
        .init(keyCode: 0x62, token: "F7", display: "F7", isFunctionKey: true),
        .init(keyCode: 0x64, token: "F8", display: "F8", isFunctionKey: true),
        .init(keyCode: 0x65, token: "F9", display: "F9", isFunctionKey: true),
        .init(keyCode: 0x6D, token: "F10", display: "F10", isFunctionKey: true),
        .init(keyCode: 0x67, token: "F11", display: "F11", isFunctionKey: true),
        .init(keyCode: 0x6F, token: "F12", display: "F12", isFunctionKey: true),
        .init(keyCode: 0x7B, token: "Left", display: "←"),
        .init(keyCode: 0x7C, token: "Right", display: "→"),
        .init(keyCode: 0x7D, token: "Down", display: "↓"),
        .init(keyCode: 0x7E, token: "Up", display: "↑"),
        // 修饰键本身不可作为快捷键主键（录制时过滤）
        .init(keyCode: 0x37, token: "Command", display: "⌘", isModifierLike: true),
        .init(keyCode: 0x36, token: "RightCommand", display: "⌘", isModifierLike: true),
        .init(keyCode: 0x38, token: "Shift", display: "⇧", isModifierLike: true),
        .init(keyCode: 0x3C, token: "RightShift", display: "⇧", isModifierLike: true),
        .init(keyCode: 0x3A, token: "Option", display: "⌥", isModifierLike: true),
        .init(keyCode: 0x3D, token: "RightOption", display: "⌥", isModifierLike: true),
        .init(keyCode: 0x3B, token: "Control", display: "⌃", isModifierLike: true),
        .init(keyCode: 0x3E, token: "RightControl", display: "⌃", isModifierLike: true),
        .init(keyCode: 0x39, token: "CapsLock", display: "⇪", isModifierLike: true),
        .init(keyCode: 0x3F, token: "Fn", display: "fn", isModifierLike: true),
    ]

    private static let byCode: [UInt16: KeyInfo] = Dictionary(uniqueKeysWithValues: all.map { ($0.keyCode, $0) })
    private static let byToken: [String: KeyInfo] = Dictionary(uniqueKeysWithValues: all.map { ($0.token.uppercased(), $0) })

    public static func info(forKeyCode keyCode: UInt16) -> KeyInfo? { byCode[keyCode] }
    public static func info(forToken token: String) -> KeyInfo? { byToken[token.uppercased()] }
    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool { byCode[keyCode]?.isModifierLike ?? false }
    public static func isFunctionKeyToken(_ token: String) -> Bool { byToken[token.uppercased()]?.isFunctionKey ?? false }
}

// MARK: - 单个快捷键组合

public struct CommandShortcut: Codable, Hashable, Sendable {
    /// macOS 虚拟键码（NSEvent.keyCode / Carbon）。
    public var keyCode: UInt16
    /// 规范键名：字母/数字/标点，或 Return/Tab/Space/Escape/Delete/F1.../Left...。
    public var key: String
    public var modifiers: ShortcutModifiers

    public init(keyCode: UInt16, key: String, modifiers: ShortcutModifiers) {
        self.keyCode = keyCode
        self.key = key
        self.modifiers = modifiers
    }

    /// 用键码构造；未知键码返回 nil。
    public init?(keyCode: UInt16, modifiers: ShortcutModifiers) {
        guard let info = ShortcutKeyCatalog.info(forKeyCode: keyCode), !info.isModifierLike else { return nil }
        self.keyCode = keyCode
        self.key = info.token
        self.modifiers = modifiers
    }

    /// 用规范键名构造（推荐键位 / 测试用）。
    public init?(token: String, modifiers: ShortcutModifiers) {
        guard let info = ShortcutKeyCatalog.info(forToken: token) else { return nil }
        self.keyCode = info.keyCode
        self.key = info.token
        self.modifiers = modifiers
    }

    public var displayString: String {
        let info = ShortcutKeyCatalog.info(forKeyCode: keyCode)
        let keyDisplay = info?.display ?? key
        return modifiers.displaySymbols + keyDisplay
    }

    public var isFunctionKey: Bool {
        ShortcutKeyCatalog.info(forKeyCode: keyCode)?.isFunctionKey ?? ShortcutKeyCatalog.isFunctionKeyToken(key)
    }

    /// macOS 修饰键虚拟键码（⌘⇧⌥⌃ CapsLock Fn 左右两侧），永远不能单独作为快捷键主键。
    public static let modifierKeyCodes: Set<UInt16> = [0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F]

    /// 冲突比较规范串：物理键码 + 修饰键（保证显示/录制/调度一致）。
    public var canonicalID: String {
        "\(keyCode):\(modifiers.rawValue)"
    }

    /// 结构化校验（格式 + 系统保留键）。返回 nil 表示合法。
    public func validationError() -> String? {
        // 先按键码过滤修饰键本身（不以目录是否收录为前提，避免未知键码绕过）
        if Self.modifierKeyCodes.contains(keyCode) || ShortcutKeyCatalog.isModifierKeyCode(keyCode) {
            return "单独的修饰键不能作为快捷键"
        }
        if let info = ShortcutKeyCatalog.info(forKeyCode: keyCode), info.isModifierLike {
            return "单独的修饰键不能作为快捷键"
        }
        if let reason = ShortcutReservedKeys.macReservedReason(keyCode: keyCode, modifiers: modifiers) {
            return "\(displayString) \(reason)，请换一个组合"
        }
        let nonShift = modifiers.intersection([.command, .control, .option])
        if nonShift.isEmpty && !isFunctionKey {
            if modifiers.contains(.shift) {
                return "Shift + 普通键不足以构成快捷键，请再加上 ⌘、⌃ 或 ⌥（功能键 F1–F12 除外）"
            }
            return "请至少使用 ⌘、⌃ 或 ⌥ 中的一种修饰键（功能键 F1–F12 除外）"
        }
        return nil
    }
}

// MARK: - 系统保留键位

public enum ShortcutReservedKeys {
    public struct Reserved: Hashable, Sendable {
        public let keyCode: UInt16
        public let modifiers: ShortcutModifiers
        public let reason: String
    }

    /// macOS 系统/应用固定保留组合（不可注册为用户快捷键）。
    public static let macReserved: [Reserved] = [
        .init(keyCode: 0x0C, modifiers: [.command], reason: "是系统保留键位（退出应用 ⌘Q）"),
        .init(keyCode: 0x04, modifiers: [.command], reason: "是系统保留键位（隐藏应用 ⌘H）"),
        .init(keyCode: 0x04, modifiers: [.command, .option], reason: "是系统保留键位（隐藏其他应用 ⌥⌘H）"),
        .init(keyCode: 0x2E, modifiers: [.command], reason: "是系统保留键位（最小化窗口 ⌘M）"),
        .init(keyCode: 0x0D, modifiers: [.command], reason: "是系统保留键位（关闭窗口 ⌘W）"),
        .init(keyCode: 0x0C, modifiers: [.command, .control], reason: "是系统保留键位（锁定屏幕 ⌃⌘Q）"),
        .init(keyCode: 0x03, modifiers: [.command, .control], reason: "是系统保留键位（切换全屏 ⌃⌘F）"),
        .init(keyCode: 0x30, modifiers: [.command], reason: "是系统保留键位（切换应用 ⌘Tab）"),
        .init(keyCode: 0x31, modifiers: [.command], reason: "是系统保留键位（聚焦搜索 ⌘Space）"),
        .init(keyCode: 0x35, modifiers: [.command, .option], reason: "是系统保留键位（强制退出 ⌥⌘Esc）"),
        .init(keyCode: 0x32, modifiers: [.command], reason: "是系统保留键位（切换窗口 ⌘`）"),
        .init(keyCode: 0x11, modifiers: [.command], reason: "是应用固定键位（新建标签页 ⌘T）"),
        .init(keyCode: 0x30, modifiers: [.control], reason: "是应用固定键位（下一个标签页 ⌃Tab）"),
        .init(keyCode: 0x30, modifiers: [.control, .shift], reason: "是应用固定键位（上一个标签页 ⌃⇧Tab）"),
    ]

    public static func macReservedReason(keyCode: UInt16, modifiers: ShortcutModifiers) -> String? {
        macReserved.first { $0.keyCode == keyCode && $0.modifiers == modifiers }?.reason
    }
}

// MARK: - 动作注册表（集中唯一清单）

public enum CommandID: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    // 文件
    case fileOpen = "file.open"
    case fileMerge = "file.merge"
    case fileRename = "file.rename"
    case fileSplit = "file.split"
    case fileExportImages = "file.exportImages"
    case fileCompress = "file.compress"
    case fileSave = "file.save"
    case fileSaveAs = "file.saveAs"
    case filePrint = "file.print"
    case fileBatchPrint = "file.batchPrint"
    case fileImportDocument = "file.importDocument"
    case fileRepair = "file.repair"
    // 编辑
    case editUndo = "edit.undo"
    case editRedo = "edit.redo"
    case editTextToggle = "edit.textToggle"
    case richMediaToggle = "edit.richMediaToggle"
    // 页面与视图
    case pageOrganizerMode = "page.organizerMode"
    case viewReaderMode = "view.readerMode"
    case pageSelectAll = "page.selectAll"
    case pageClearSelection = "page.clearSelection"
    case pageRotate90 = "page.rotate90"
    case pageExtract = "page.extract"
    case pageDelete = "page.delete"
    case pagePrev = "page.prev"
    case pageNext = "page.next"
    case viewZoomIn = "view.zoomIn"
    case viewZoomOut = "view.zoomOut"
    case viewZoomActual = "view.zoomActual"
    case viewZoomFitPage = "view.zoomFitPage"
    case viewZoomFitWidth = "view.zoomFitWidth"
    case viewToggleHandPan = "view.toggleHandPan"
    case viewCycleDisplayMode = "view.cycleDisplayMode"
    case viewSearchNext = "view.searchNext"
    case viewSearchPrev = "view.searchPrev"
    case viewSearchClear = "view.searchClear"
    // 工具 · 批注 / 页面 / 安全 / 转换
    case moreAnnotation = "more.annotation"
    case moreCrop = "more.crop"
    case morePageSize = "more.pageSize"
    case moreNUp = "more.nUp"
    case moreBooklet = "more.booklet"
    case morePoster = "more.poster"
    case moreHalve = "more.halve"
    case moreColor = "more.color"
    case morePrepressChain = "more.prepressChain"
    case moreFormsAndStamp = "more.formsAndStamp"
    case moreWatermark = "more.watermark"
    case moreHeaderFooter = "more.headerFooter"
    case moreBookmark = "more.bookmark"
    case moreFlatten = "more.flatten"
    case moreEncryptDecrypt = "more.encryptDecrypt"
    case moreRedact = "more.redact"
    case moreClearMetadata = "more.clearMetadata"
    case moreEditMetadata = "more.editMetadata"
    case moreOcr = "more.ocr"
    case moreExportWord = "more.exportWord"
    case moreExtractImages = "more.extractImages"
    case moreVolume = "more.volume"
    case moreInterleave = "more.interleave"
    case moreMarkdownExport = "more.markdownExport"
    case moreBleed = "more.bleed"
    case moreStraddleSeal = "more.straddleSeal"
    case moreBatchStamp = "more.batchStamp"
    case moreStructuredData = "more.structuredData"
    case moreInvoicePack = "more.invoicePack"
    case moreRenameFromList = "more.renameFromList"
    case moreOutline = "more.outline"
    case moreSignature = "more.signature"
    case moreWorkflowLegacy = "more.workflowLegacy"
    // 应用
    case appSettings = "app.settings"
    case appAbout = "app.about"
    case appCheckUpdate = "app.checkUpdate"
    case appFinderMenu = "app.finderMenu"
    case appAiAssistant = "app.aiAssistant"
    case appBatchWorkflow = "app.batchWorkflow"
    case appCompare = "app.compare"
    case appMoreTools = "app.moreTools"

    public var id: String { rawValue }
}

public struct CommandDefinition: Identifiable, Hashable, Sendable {
    public var id: CommandID
    public var title: String
    public var category: String
    public var detail: String
    public var requiresDocument: Bool
    /// 对应 AppState 的 `@Published var showXxx` 布尔开关名（若该动作打开 sheet）；完整性测试据此校验。
    public var sheetFlag: String?
    /// 「更多」工具面板分组（nil 表示不在更多面板展示）。
    public var morePanelGroup: String?
    /// 「更多」工具面板内显示名（可区别于设置页标题）。
    public var morePanelTitle: String?
    /// 「更多」工具面板排序（0..37）。
    public var morePanelOrder: Int?
    public var icon: String?
    public var accent: String?

    public init(id: CommandID, title: String, category: String, detail: String,
                requiresDocument: Bool = true, sheetFlag: String? = nil,
                morePanelGroup: String? = nil, morePanelTitle: String? = nil, morePanelOrder: Int? = nil,
                icon: String? = nil, accent: String? = nil) {
        self.id = id
        self.title = title
        self.category = category
        self.detail = detail
        self.requiresDocument = requiresDocument
        self.sheetFlag = sheetFlag
        self.morePanelGroup = morePanelGroup
        self.morePanelTitle = morePanelTitle
        self.morePanelOrder = morePanelOrder
        self.icon = icon
        self.accent = accent
    }
}

public enum CommandRegistry {
    public static let categoryOrder: [String] = [
        "文件", "编辑", "页面与视图",
        "工具 · 批注、表单与印章", "工具 · 页面版面", "工具 · 安全与隐私", "工具 · 转换、提取与批量",
        "应用",
    ]

    public static let morePanelGroupOrder: [String] = ["页面版面", "批注、表单与印章", "安全与隐私", "转换、提取与批量"]

    /// 唯一动作清单：所有功能（主工具栏 / 菜单 / 「更多」38 项 / 面板）集中登记于此，默认绑定全部为空。
    public static let all: [CommandDefinition] = [
        // MARK: 文件
        .init(id: .fileOpen, title: "打开", category: "文件", detail: "打开 PDF 或图片文件", requiresDocument: false),
        .init(id: .fileMerge, title: "合并", category: "文件", detail: "合并多个 PDF / 图片", requiresDocument: false, sheetFlag: "showMergeSheet"),
        .init(id: .fileRename, title: "批量重命名", category: "文件", detail: "按 AI 或多行业预设批量重命名 PDF", requiresDocument: false,
              sheetFlag: "showRenameSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "批量重命名", morePanelOrder: 27, icon: "pencil.and.outline", accent: "mint"),
        .init(id: .fileSplit, title: "拆分", category: "文件", detail: "拆分 PDF 为多个文件", sheetFlag: "showSplitSheet"),
        .init(id: .fileExportImages, title: "导出图片", category: "文件", detail: "导出页面为 PNG / JPG", sheetFlag: "showExportImagesSheet"),
        .init(id: .fileCompress, title: "压缩", category: "文件", detail: "压缩 PDF 体积", sheetFlag: "showCompressSheet"),
        .init(id: .fileSave, title: "保存", category: "文件", detail: "保存当前修改到原文件", sheetFlag: nil),
        .init(id: .fileSaveAs, title: "另存为", category: "文件", detail: "将当前文档另存为新 PDF", sheetFlag: nil),
        .init(id: .filePrint, title: "打印", category: "文件", detail: "打开打印面板", sheetFlag: "showPrintSheet",
              morePanelGroup: "页面版面", morePanelTitle: "打印", morePanelOrder: 7, icon: "printer", accent: "gray"),
        .init(id: .fileBatchPrint, title: "批量打印", category: "文件", detail: "多文件 / 整个文件夹按顺序合并打印（不保存输出文件）", requiresDocument: false),
        .init(id: .fileImportDocument, title: "导入转 PDF", category: "文件", detail: "导入 Word / TXT / Markdown 等并转为 PDF", requiresDocument: false,
              sheetFlag: "showImportSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "导入转 PDF", morePanelOrder: 21, icon: "square.and.arrow.down", accent: "pink"),
        .init(id: .fileRepair, title: "修复 PDF", category: "文件", detail: "修复损坏 PDF 并重建结构", requiresDocument: false,
              sheetFlag: "showRepairSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "修复 PDF", morePanelOrder: 24, icon: "wrench.and.screwdriver", accent: "yellow"),

        // MARK: 编辑
        .init(id: .editUndo, title: "撤销", category: "编辑", detail: "撤销上一步文档修改", sheetFlag: nil),
        .init(id: .editRedo, title: "重做", category: "编辑", detail: "重做已撤销的文档修改", sheetFlag: nil),
        .init(id: .editTextToggle, title: "编辑 PDF 文字", category: "编辑", detail: "进入 / 退出 PDF 文字就地编辑（切换）", sheetFlag: nil,
              morePanelGroup: "批注、表单与印章", morePanelTitle: "编辑 PDF 文字", morePanelOrder: 9, icon: "character.textbox", accent: "blue"),
        .init(id: .richMediaToggle, title: "富媒体", category: "编辑", detail: "进入 / 退出富媒体独立编辑通道（添加 3D、按钮、声音、视频与对象管理）", sheetFlag: nil),

        // MARK: 页面与视图
        .init(id: .pageOrganizerMode, title: "组织页面", category: "页面与视图", detail: "切换到组织视图（缩略图网格）", sheetFlag: nil),
        .init(id: .viewReaderMode, title: "阅读模式", category: "页面与视图", detail: "返回阅读视图", sheetFlag: nil),
        .init(id: .pageSelectAll, title: "全选页面", category: "页面与视图", detail: "选中全部页面", sheetFlag: nil),
        .init(id: .pageClearSelection, title: "清空页面选择", category: "页面与视图", detail: "取消所有已选页面", sheetFlag: nil),
        .init(id: .pageRotate90, title: "旋转所选页面 90°", category: "页面与视图", detail: "将选中页（无选中时为当前页）顺时针旋转 90°", sheetFlag: nil),
        .init(id: .pageExtract, title: "提取所选页面", category: "页面与视图", detail: "把选中页（无选中时为当前页）提取为独立 PDF", sheetFlag: nil),
        .init(id: .pageDelete, title: "删除所选页面", category: "页面与视图", detail: "删除选中页（无选中时为当前页）", sheetFlag: nil),
        .init(id: .pagePrev, title: "上一页", category: "页面与视图", detail: "跳转到上一页", sheetFlag: nil),
        .init(id: .pageNext, title: "下一页", category: "页面与视图", detail: "跳转到下一页", sheetFlag: nil),
        .init(id: .viewZoomIn, title: "放大", category: "页面与视图", detail: "放大文档视图", sheetFlag: nil),
        .init(id: .viewZoomOut, title: "缩小", category: "页面与视图", detail: "缩小文档视图", sheetFlag: nil),
        .init(id: .viewZoomActual, title: "实际大小（100%）", category: "页面与视图", detail: "缩放至实际大小", sheetFlag: nil),
        .init(id: .viewZoomFitPage, title: "适合页面", category: "页面与视图", detail: "缩放至适合整页", sheetFlag: nil),
        .init(id: .viewZoomFitWidth, title: "适合宽度", category: "页面与视图", detail: "缩放至适合页面宽度", sheetFlag: nil),
        .init(id: .viewToggleHandPan, title: "抓手工具", category: "页面与视图", detail: "开启 / 关闭抓手拖动（切换）", sheetFlag: nil),
        .init(id: .viewCycleDisplayMode, title: "切换页面显示模式", category: "页面与视图", detail: "在 原样 / 反色 / 灰度 / 纸张灰 之间循环切换", sheetFlag: nil),
        .init(id: .viewSearchNext, title: "下一个匹配", category: "页面与视图", detail: "跳转到下一个搜索匹配", sheetFlag: nil),
        .init(id: .viewSearchPrev, title: "上一个匹配", category: "页面与视图", detail: "跳转到上一个搜索匹配", sheetFlag: nil),
        .init(id: .viewSearchClear, title: "清空搜索", category: "页面与视图", detail: "清空搜索关键字与匹配结果", sheetFlag: nil),

        // MARK: 工具 · 批注、表单与印章
        .init(id: .moreAnnotation, title: "批注", category: "工具 · 批注、表单与印章", detail: "打开轻量批注面板（高亮 / 便签 / 自由文本）",
              sheetFlag: "showAnnotationPanel", icon: "highlighter"),
        .init(id: .moreFormsAndStamp, title: "填表与签章", category: "工具 · 批注、表单与印章", detail: "填写表单域并盖本地签章",
              sheetFlag: "showFormSheet", morePanelGroup: "批注、表单与印章", morePanelTitle: "填表与签章", morePanelOrder: 10, icon: "signature", accent: "purple"),
        .init(id: .moreWatermark, title: "水印", category: "工具 · 批注、表单与印章", detail: "添加文字水印",
              sheetFlag: "showWatermarkSheet", morePanelGroup: "批注、表单与印章", morePanelTitle: "水印", morePanelOrder: 11, icon: "drop", accent: "cyan"),
        .init(id: .moreHeaderFooter, title: "页眉页脚", category: "工具 · 批注、表单与印章", detail: "添加页眉页脚",
              sheetFlag: "showHeaderFooterSheet", morePanelGroup: "批注、表单与印章", morePanelTitle: "页眉页脚", morePanelOrder: 12, icon: "textformat.size", accent: "gray"),
        .init(id: .moreBookmark, title: "书签", category: "工具 · 批注、表单与印章", detail: "编辑 PDF 书签目录",
              sheetFlag: "showBookmarkSheet", morePanelGroup: "批注、表单与印章", morePanelTitle: "书签", morePanelOrder: 13, icon: "bookmark", accent: "indigo"),
        .init(id: .moreFlatten, title: "拍平批注表单", category: "工具 · 批注、表单与印章", detail: "将批注与表单拍平到页面内容",
              sheetFlag: "showFlattenSheet", morePanelGroup: "批注、表单与印章", morePanelTitle: "拍平批注表单", morePanelOrder: 14, icon: "square.on.square", accent: "gray"),

        // MARK: 工具 · 页面版面
        .init(id: .moreCrop, title: "裁剪页面", category: "工具 · 页面版面", detail: "裁剪页面显示区域",
              sheetFlag: "showCropSheet", morePanelGroup: "页面版面", morePanelTitle: "裁剪页面", morePanelOrder: 0, icon: "crop", accent: "brown"),
        .init(id: .morePageSize, title: "修改页面尺寸", category: "工具 · 页面版面", detail: "修改页面纸张尺寸",
              sheetFlag: "showPageSizeSheet", morePanelGroup: "页面版面", morePanelTitle: "修改页面尺寸", morePanelOrder: 1, icon: "rectangle.portrait.and.arrow.right", accent: "mint"),
        .init(id: .moreNUp, title: "N 合 1", category: "工具 · 页面版面", detail: "多页拼版到一张纸",
              sheetFlag: "showNUpSheet", morePanelGroup: "页面版面", morePanelTitle: "N 合 1", morePanelOrder: 2, icon: "square.grid.2x2.fill", accent: "indigo"),
        .init(id: .moreBooklet, title: "小册子", category: "工具 · 页面版面", detail: "生成骑马钉小册子拼版",
              sheetFlag: "showBookletSheet", morePanelGroup: "页面版面", morePanelTitle: "小册子", morePanelOrder: 3, icon: "book.fill", accent: "orange"),
        .init(id: .morePoster, title: "海报分块", category: "工具 · 页面版面", detail: "将页面分块放大打印",
              sheetFlag: "showPosterSheet", morePanelGroup: "页面版面", morePanelTitle: "海报分块", morePanelOrder: 4, icon: "square.grid.3x3", accent: "red"),
        .init(id: .moreHalve, title: "一页拆两半", category: "工具 · 页面版面", detail: "将一页拆分为两页",
              sheetFlag: "showHalveSheet", morePanelGroup: "页面版面", morePanelTitle: "一页拆两半", morePanelOrder: 5, icon: "rectangle.split.2x1", accent: "green"),
        .init(id: .moreColor, title: "颜色与色域", category: "工具 · 页面版面", detail: "页面色彩转换 / 色域调整",
              sheetFlag: "showColorSheet", morePanelGroup: "页面版面", morePanelTitle: "颜色与色域", morePanelOrder: 6, icon: "paintpalette", accent: "purple"),
        .init(id: .morePrepressChain, title: "印前处理链", category: "工具 · 页面版面", detail: "组合印前处理步骤",
              sheetFlag: "showPrepressChainSheet", morePanelGroup: "页面版面", morePanelTitle: "印前处理链", morePanelOrder: 8, icon: "wand.and.stars", accent: "cyan"),

        // MARK: 工具 · 安全与隐私
        .init(id: .moreEncryptDecrypt, title: "加密 / 解密", category: "工具 · 安全与隐私", detail: "为 PDF 设置或移除密码",
              sheetFlag: "showEncryptSheet", morePanelGroup: "安全与隐私", morePanelTitle: "加密 / 解密", morePanelOrder: 15, icon: "lock", accent: "blue"),
        .init(id: .moreRedact, title: "真涂黑脱敏", category: "工具 · 安全与隐私", detail: "对指定区域执行真涂黑脱敏",
              sheetFlag: "showRedactSheet", morePanelGroup: "安全与隐私", morePanelTitle: "真涂黑脱敏", morePanelOrder: 16, icon: "rectangle.fill", accent: "primary"),
        .init(id: .moreClearMetadata, title: "清理元数据", category: "工具 · 安全与隐私", detail: "一键清空 PDF 标题 / 作者等元数据",
              sheetFlag: nil, morePanelGroup: "安全与隐私", morePanelTitle: "清理元数据", morePanelOrder: 17, icon: "eraser", accent: "orange"),
        .init(id: .moreEditMetadata, title: "编辑文档属性", category: "工具 · 安全与隐私", detail: "修改 PDF 标题 / 作者 / 关键词等属性",
              sheetFlag: "showEditMetadataSheet", morePanelGroup: "安全与隐私", morePanelTitle: "编辑文档属性", morePanelOrder: 18, icon: "tag", accent: "cyan"),
        .init(id: .moreOcr, title: "离线 OCR", category: "工具 · 安全与隐私", detail: "本地离线 OCR 识别 / 生成可搜索 PDF",
              sheetFlag: "showOCRCSheet", morePanelGroup: "安全与隐私", morePanelTitle: "离线 OCR", morePanelOrder: 19, icon: "text.viewfinder", accent: "green"),

        // MARK: 工具 · 转换、提取与批量
        .init(id: .moreExportWord, title: "导出 Word", category: "工具 · 转换、提取与批量", detail: "导出为可编辑 Word 文档",
              sheetFlag: "showWordExportSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "导出 Word", morePanelOrder: 20, icon: "doc.text", accent: "blue"),
        .init(id: .moreExtractImages, title: "提取内嵌图片", category: "工具 · 转换、提取与批量", detail: "提取 PDF 内嵌图片",
              sheetFlag: "showExtractImagesSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "提取内嵌图片", morePanelOrder: 22, icon: "photo.on.rectangle.angled", accent: "teal"),
        .init(id: .moreVolume, title: "元素体积分析", category: "工具 · 转换、提取与批量", detail: "分析图片 / 字体 / 内容流体积占比",
              sheetFlag: "showVolumeSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "元素体积分析", morePanelOrder: 25, icon: "chart.pie", accent: "pink"),
        .init(id: .moreInterleave, title: "奇偶交错合并", category: "工具 · 转换、提取与批量", detail: "奇偶页交错合并（单面打印装订）",
              sheetFlag: "showInterleaveSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "奇偶交错合并", morePanelOrder: 28, icon: "arrow.left.arrow.right.square", accent: "indigo"),
        .init(id: .moreMarkdownExport, title: "导出 Markdown", category: "工具 · 转换、提取与批量", detail: "结构化导出为 Markdown",
              sheetFlag: "showMarkdownExportSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "导出 Markdown", morePanelOrder: 29, icon: "doc.richtext", accent: "teal"),
        .init(id: .moreBleed, title: "出血与裁切线", category: "工具 · 转换、提取与批量", detail: "添加出血位与裁切线 / 印前标记",
              sheetFlag: "showBleedSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "出血与裁切线", morePanelOrder: 30, icon: "square.dashed", accent: "orange"),
        .init(id: .moreStraddleSeal, title: "骑缝章", category: "工具 · 转换、提取与批量", detail: "跨页盖骑缝章",
              sheetFlag: "showStraddleSealSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "骑缝章", morePanelOrder: 31, icon: "seal", accent: "red"),
        .init(id: .moreBatchStamp, title: "批量盖章", category: "工具 · 转换、提取与批量", detail: "多文件批量盖章",
              sheetFlag: "showBatchStampSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "批量盖章", morePanelOrder: 32, icon: "seal.fill", accent: "pink"),
        .init(id: .moreStructuredData, title: "表格/键值导出", category: "工具 · 转换、提取与批量", detail: "提取表格 / 键值数据并导出",
              sheetFlag: "showStructuredDataSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "表格/键值导出", morePanelOrder: 33, icon: "tablecells", accent: "teal"),
        .init(id: .moreInvoicePack, title: "发票识别拼版", category: "工具 · 转换、提取与批量", detail: "识别发票并拼版汇总",
              sheetFlag: "showInvoicePackSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "发票识别拼版", morePanelOrder: 35, icon: "doc.text.image", accent: "green"),
        .init(id: .moreRenameFromList, title: "按清单改名", category: "工具 · 转换、提取与批量", detail: "按清单批量重命名 PDF",
              sheetFlag: "showRenameFromListSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "按清单改名", morePanelOrder: 36, icon: "list.bullet.rectangle", accent: "brown"),
        .init(id: .moreOutline, title: "文字转曲", category: "工具 · 转换、提取与批量", detail: "将文字转为矢量轮廓",
              sheetFlag: "showOutlineSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "文字转曲", morePanelOrder: 37, icon: "a.square", accent: "indigo"),

        // MARK: 历史/经典工具入口（保留 sheet 挂载，同样可绑定快捷键）
        .init(id: .moreSignature, title: "签名面板（经典）", category: "工具 · 批注、表单与印章", detail: "打开经典签名面板",
              sheetFlag: "showSignatureSheet", icon: "signature"),
        .init(id: .moreWorkflowLegacy, title: "批量工作流（经典）", category: "工具 · 转换、提取与批量", detail: "打开经典批量工作流面板",
              sheetFlag: "showWorkflowSheet", icon: "gearshape.2"),

        // MARK: 应用
        .init(id: .appSettings, title: "设置", category: "应用", detail: "打开 GerbeePDF 设置窗口", requiresDocument: false, sheetFlag: "showSettings"),
        .init(id: .appAbout, title: "关于", category: "应用", detail: "打开关于窗口", requiresDocument: false, sheetFlag: "showAbout"),
        .init(id: .appCheckUpdate, title: "检查更新…", category: "应用", detail: "检查是否有新版本", requiresDocument: false),
        .init(id: .appFinderMenu, title: "Finder 右键菜单", category: "应用", detail: "查看 / 配置访达扩展与右键菜单", requiresDocument: false, sheetFlag: "showFinderGuide"),
        .init(id: .appAiAssistant, title: "AI 助手", category: "应用", detail: "本地模型 / 在线 API 问答与总结",
              sheetFlag: "showAIAssistantSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "AI 助手", morePanelOrder: 34, icon: "sparkles", accent: "purple"),
        .init(id: .appBatchWorkflow, title: "批量工作流", category: "应用", detail: "多文件批量处理工作流", requiresDocument: false,
              sheetFlag: "showWorkflowBatchSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "批量工作流", morePanelOrder: 26, icon: "gearshape.2", accent: "indigo"),
        .init(id: .appCompare, title: "对比 PDF", category: "应用", detail: "对比两个 PDF 的差异",
              sheetFlag: "showCompareSheet", morePanelGroup: "转换、提取与批量", morePanelTitle: "对比 PDF", morePanelOrder: 23, icon: "arrow.left.arrow.right", accent: "blue"),
        .init(id: .appMoreTools, title: "更多工具面板", category: "应用", detail: "打开「更多」文档工具面板", sheetFlag: "showMetadataSheet"),
    ]

    private static let byID: [CommandID: CommandDefinition] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static func definition(for id: CommandID) -> CommandDefinition? { byID[id] }

    public static func title(for id: CommandID) -> String { byID[id]?.title ?? id.rawValue }

    public static func definitions(inCategory category: String) -> [CommandDefinition] {
        all.filter { $0.category == category }
    }

    public static var morePanelCommands: [CommandDefinition] {
        all.filter { $0.morePanelGroup != nil && $0.morePanelOrder != nil }
            .sorted { ($0.morePanelOrder ?? 0) < ($1.morePanelOrder ?? 0) }
    }

    public static func morePanelCommands(inGroup group: String) -> [CommandDefinition] {
        all.filter { $0.morePanelGroup == group && $0.morePanelOrder != nil }
            .sorted { ($0.morePanelOrder ?? 0) < ($1.morePanelOrder ?? 0) }
    }

    public static func definition(forSheetFlag flag: String) -> CommandDefinition? {
        all.first { $0.sheetFlag == flag }
    }

    /// 设置页按分类展示（固定顺序优先；未来新增的分类自动追加到末尾，保证新增动作自动可见）。
    public static var groupedByCategory: [(category: String, definitions: [CommandDefinition])] {
        var remaining = Set(all.map(\.category))
        var groups: [(String, [CommandDefinition])] = []
        for category in categoryOrder where remaining.contains(category) {
            groups.append((category, all.filter { $0.category == category }))
            remaining.remove(category)
        }
        for category in remaining.sorted() {
            groups.append((category, all.filter { $0.category == category }))
        }
        return groups
    }
}

// MARK: - 持久化模型

public struct ShortcutConfigSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    /// 动作 ID（rawValue）→ 快捷键；默认空，绝不预填。
    public var bindings: [String: CommandShortcut]
    /// 老板键（全局隐藏 / 显示窗口）；默认空。
    public var bossKey: CommandShortcut?

    public init(version: Int = ShortcutConfigSnapshot.currentVersion,
                bindings: [String: CommandShortcut] = [:],
                bossKey: CommandShortcut? = nil) {
        self.version = version
        self.bindings = bindings
        self.bossKey = bossKey
    }

    public static let currentVersion = 1
    public static let empty = ShortcutConfigSnapshot()
}

// MARK: - 修改结果

public enum ShortcutMutationResult: Equatable, Sendable {
    case success
    /// 与已有动作冲突；`existingID == nil` 表示与老板键冲突。
    case conflict(existingID: CommandID?, existingTitle: String)
    case invalid(reason: String)
}

// MARK: - 绑定存储（纯逻辑，首次使用自动写入推荐预设）

public final class CommandShortcutStore {
    public static let defaultsKey = "GerbeePDFShortcutConfigV1"

    public private(set) var snapshot: ShortcutConfigSnapshot

    /// `applyDefaults == true` 且没有任何已保存配置时，自动写入一次推荐预设（Issue #32）；
    /// 之后用户清空或自定义的内容原样尊重，不再覆盖。
    public init(snapshot: ShortcutConfigSnapshot = .empty, applyDefaults: Bool = false) {
        if applyDefaults && snapshot.bindings.isEmpty && snapshot.bossKey == nil {
            var seeded = ShortcutConfigSnapshot.empty
            seeded.bindings = Dictionary(uniqueKeysWithValues: Self.recommendedBindings.map { ($0.key.rawValue, $0.value) })
            self.snapshot = Self.sanitize(seeded)
        } else {
            self.snapshot = Self.sanitize(snapshot)
        }
    }

    // MARK: 只读访问

    public var bindings: [CommandID: CommandShortcut] {
        var out: [CommandID: CommandShortcut] = [:]
        for (raw, chord) in snapshot.bindings {
            if let id = CommandID(rawValue: raw) { out[id] = chord }
        }
        return out
    }

    public var bossKey: CommandShortcut? { snapshot.bossKey }

    public func binding(for id: CommandID) -> CommandShortcut? { snapshot.bindings[id.rawValue] }

    public func displayString(for id: CommandID) -> String? { binding(for: id)?.displayString }

    /// 按快捷键查绑定动作（本地快捷键调度用；与 keyCode + 修饰键精确匹配）。
    public func action(for chord: CommandShortcut) -> CommandID? {
        bindings.first { $0.value.canonicalID == chord.canonicalID }?.key
    }

    // MARK: 录制 / 清除

    @discardableResult
    public func setBinding(_ chord: CommandShortcut, for id: CommandID, replaceConflicts: Bool = false) -> ShortcutMutationResult {
        if let err = chord.validationError() {
            return .invalid(reason: err)
        }
        if let boss = snapshot.bossKey, boss.canonicalID == chord.canonicalID {
            if !replaceConflicts {
                return .conflict(existingID: nil, existingTitle: "隐藏/显示窗口（老板键）")
            }
            // 替换老板键由调用方额外处理；这里先清掉避免同一组合重复占用
            snapshot.bossKey = nil
        }
        if let existing = action(for: chord), existing != id {
            if !replaceConflicts {
                return .conflict(existingID: existing, existingTitle: CommandRegistry.title(for: existing))
            }
            snapshot.bindings.removeValue(forKey: existing.rawValue)
        }
        snapshot.bindings[id.rawValue] = chord
        return .success
    }

    public func clearBinding(for id: CommandID) {
        snapshot.bindings.removeValue(forKey: id.rawValue)
    }

    /// 设置老板键；`nil` 表示清除。与本地动作冲突时返回冲突信息。
    @discardableResult
    public func setBossKey(_ chord: CommandShortcut?, replaceConflicts: Bool = false) -> ShortcutMutationResult {
        guard let chord else {
            snapshot.bossKey = nil
            return .success
        }
        if let err = chord.validationError() {
            return .invalid(reason: err)
        }
        if let existing = action(for: chord) {
            if !replaceConflicts {
                return .conflict(existingID: existing, existingTitle: CommandRegistry.title(for: existing))
            }
            snapshot.bindings.removeValue(forKey: existing.rawValue)
        }
        snapshot.bossKey = chord
        return .success
    }

    public func clearBossKey() {
        snapshot.bossKey = nil
    }

    public func resetAll() {
        snapshot = .empty
    }

    /// 「恢复默认快捷键」：写回整套推荐预设（含老板键保持清空；与既有恢复推荐键位一致）。

    /// 事务回滚用（例如系统级老板键注册被占用时恢复旧配置，M-07）。
    public func restoreSnapshot(_ oldSnapshot: ShortcutConfigSnapshot) {
        snapshot = Self.sanitize(oldSnapshot)
    }

    // MARK: 推荐键位（Issue #32：首次使用自动写入；「恢复推荐键位」亦可写回）

    public static let recommendedBindings: [CommandID: CommandShortcut] = {
        var map: [CommandID: CommandShortcut] = [:]
        func put(_ id: CommandID, _ token: String, _ mods: ShortcutModifiers) {
            if let c = CommandShortcut(token: token, modifiers: mods) { map[id] = c }
        }
        // 文件
        put(.fileOpen, "O", [.command])
        put(.fileSave, "S", [.command])
        put(.fileSaveAs, "S", [.command, .shift])
        put(.filePrint, "P", [.command])
        put(.fileBatchPrint, "P", [.command, .shift])
        put(.fileMerge, "M", [.command, .shift])
        put(.fileSplit, "K", [.command, .shift])
        put(.fileExportImages, "I", [.command, .shift])
        put(.fileCompress, "C", [.command, .option])
        put(.fileImportDocument, "D", [.command, .shift])
        // 编辑
        put(.editUndo, "Z", [.command])
        put(.editRedo, "Z", [.command, .shift])
        put(.editTextToggle, "E", [.command, .shift])
        // 页面与视图
        put(.pagePrev, "PageUp", [.command])
        put(.pageNext, "PageDown", [.command])
        put(.pageOrganizerMode, "2", [.command])
        put(.viewReaderMode, "1", [.command])
        put(.pageRotate90, "R", [.command])
        put(.pageExtract, "X", [.command, .shift])
        put(.viewZoomIn, "=", [.command])
        put(.viewZoomOut, "-", [.command])
        put(.viewZoomActual, "0", [.command])
        put(.viewZoomFitPage, "9", [.command])
        put(.viewZoomFitWidth, "9", [.command, .option])
        put(.viewSearchNext, "G", [.command])
        put(.viewSearchPrev, "G", [.command, .shift])
        // 常用工具
        put(.moreWatermark, "W", [.command, .shift])
        put(.moreHeaderFooter, "H", [.command, .shift])
        put(.moreBookmark, "B", [.command, .shift])
        put(.moreOcr, "O", [.command, .shift])
        put(.moreExportWord, "E", [.command, .option])
        put(.moreEncryptDecrypt, "L", [.command, .shift])
        put(.moreRedact, "R", [.command, .shift])
        put(.moreClearMetadata, "U", [.command, .shift])
        put(.moreEditMetadata, "I", [.command, .option])
        // 应用
        put(.appSettings, ",", [.command])
        put(.appAbout, "A", [.command, .option])
        put(.appCheckUpdate, "U", [.command, .option])
        put(.appAiAssistant, "A", [.command, .shift])
        put(.appCompare, "D", [.command, .option])
        put(.appFinderMenu, "F", [.command, .shift])
        return map
    }()

    /// 写入推荐键位（保留老板键；若推荐键位与老板键冲突则跳过该项）。
    public func applyRecommendedBindings() {
        var next: [String: CommandShortcut] = [:]
        let bossCanonical = snapshot.bossKey?.canonicalID
        for (id, chord) in Self.recommendedBindings where chord.canonicalID != bossCanonical {
            next[id.rawValue] = chord
        }
        snapshot.bindings = next
    }

    // MARK: 用户偏好读写（UserDefaults JSON Data）

    /// 加载配置；`applyDefaults == true` 时首次启动自动写入推荐预设并落盘（Issue #32）。
    public static func load(from defaults: UserDefaults = .standard, key: String = defaultsKey, applyDefaults: Bool = false) -> CommandShortcutStore {
        guard let data = defaults.data(forKey: key) else {
            let store = CommandShortcutStore(snapshot: .empty, applyDefaults: applyDefaults)
            if applyDefaults { store.save(to: defaults, key: key) }
            return store
        }
        return CommandShortcutStore(snapshot: decodeSnapshot(data) ?? .empty)
    }

    public func save(to defaults: UserDefaults = .standard, key: String = CommandShortcutStore.defaultsKey) {
        if let data = encodeSnapshot() {
            defaults.set(data, forKey: key)
        }
    }

    public func encodeSnapshot() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(snapshot)
    }

    public static func decodeSnapshot(_ data: Data) -> ShortcutConfigSnapshot? {
        guard let snap = try? JSONDecoder().decode(ShortcutConfigSnapshot.self, from: data) else { return nil }
        guard snap.version == ShortcutConfigSnapshot.currentVersion else { return nil }
        return sanitize(snap)
    }

    /// 仅保留合法动作 ID 与合法键位；版本不符 / 损坏由调用方回退空表。
    public static func sanitize(_ snapshot: ShortcutConfigSnapshot) -> ShortcutConfigSnapshot {
        guard snapshot.version == ShortcutConfigSnapshot.currentVersion else { return .empty }
        var clean: [String: CommandShortcut] = [:]
        var seen: Set<String> = []
        // 按 CommandID 注册顺序遍历，保证重复键位时解析结果确定（注册表靠前的动作优先）
        for id in CommandID.allCases {
            guard let chord = snapshot.bindings[id.rawValue], chord.validationError() == nil else { continue }
            if seen.contains(chord.canonicalID) { continue }
            clean[id.rawValue] = chord
            seen.insert(chord.canonicalID)
        }
        var boss = snapshot.bossKey
        if let b = boss {
            if b.validationError() != nil || seen.contains(b.canonicalID) {
                boss = nil
            }
        }
        return ShortcutConfigSnapshot(version: ShortcutConfigSnapshot.currentVersion, bindings: clean, bossKey: boss)
    }
}
