// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace GerbeePDF.Core;

// MARK: - #28 自定义快捷键 + 老板键：纯模型（可单测，无 WPF 依赖）

/// <summary>快捷键修饰键（固定显示顺序 Ctrl+Alt+Shift）。</summary>
[Flags]
public enum ShortcutModifiers
{
    None = 0,
    Control = 1,
    Alt = 2,
    Shift = 4,
}

/// <summary>单个快捷键组合：虚拟键码（WPF Key 的整数值，统一跨端序列化）+ 规范键名 + 修饰键。</summary>
public sealed record KeyChord
{
    public int VirtualKey { get; init; }
    public string Key { get; init; } = "";
    public ShortcutModifiers Modifiers { get; init; }

    public KeyChord() { }

    public KeyChord(int virtualKey, string key, ShortcutModifiers modifiers)
    {
        VirtualKey = virtualKey;
        Key = key;
        Modifiers = modifiers;
    }

    [JsonIgnore]
    public string CanonicalId => $"{VirtualKey}:{(int)Modifiers}";

    [JsonIgnore]
    public bool IsFunctionKey => KeyCatalog.IsFunctionKeyToken(Key);

    /// <summary>显示文本：Ctrl+Alt+Shift+Key（固定顺序）。</summary>
    public string DisplayString
    {
        get
        {
            var parts = new List<string>();
            if (Modifiers.HasFlag(ShortcutModifiers.Control)) parts.Add("Ctrl");
            if (Modifiers.HasFlag(ShortcutModifiers.Alt)) parts.Add("Alt");
            if (Modifiers.HasFlag(ShortcutModifiers.Shift)) parts.Add("Shift");
            var display = KeyCatalog.DisplayForToken(Key);
            parts.Add(display);
            return string.Join("+", parts);
        }
    }

    /// <summary>注册表（RegisterHotKey）使用的 MOD_* 值；MOD_NOREPEAT=0x4000 防止长按连发。</summary>
    public uint Win32Modifiers
    {
        get
        {
            uint m = 0;
            if (Modifiers.HasFlag(ShortcutModifiers.Alt)) m |= 0x0001;      // MOD_ALT
            if (Modifiers.HasFlag(ShortcutModifiers.Control)) m |= 0x0002;  // MOD_CONTROL
            if (Modifiers.HasFlag(ShortcutModifiers.Shift)) m |= 0x0004;    // MOD_SHIFT
            return m;
        }
    }

    /// <summary>校验键位；返回 null 表示合法。</summary>
    public string? ValidationError()
    {
        if (VirtualKey <= 0 || string.IsNullOrWhiteSpace(Key)) return "无效的按键组合";
        if (KeyCatalog.IsModifierVirtualKey(VirtualKey) || KeyCatalog.IsModifierToken(Key))
            return "单独的修饰键不能作为快捷键";
        var reserved = ReservedKeys.ReservedReason(VirtualKey, Modifiers);
        if (reserved is not null) return $"{DisplayString} {reserved}，请换一个组合";
        var nonShift = Modifiers & (ShortcutModifiers.Control | ShortcutModifiers.Alt);
        if (nonShift == ShortcutModifiers.None && !IsFunctionKey)
        {
            if (Modifiers.HasFlag(ShortcutModifiers.Shift))
                return "Shift + 普通键不足以构成快捷键，请再加上 Ctrl 或 Alt（功能键 F1–F12 除外）";
            return "请至少使用 Ctrl 或 Alt 中的一种修饰键（功能键 F1–F12 除外）";
        }
        return null;
    }
}

/// <summary>WPF Key 虚拟键码与规范键名映射（参考 WPF System.Windows.Input.Key 整数值）。</summary>
public static class KeyCatalog
{
    public sealed record KeyInfo(int VirtualKey, string Token, string Display, bool IsFunctionKey = false, bool IsModifierLike = false);

    // WPF Key 枚举整数值：None=0, Back=1..Z=42, Tab=43, Space=44, F1..F12=90..101 ...
    // 采用与 WPF Key 完全一致的数值，Desktop 侧直接 (Key)VirtualKey。
    private static readonly KeyInfo[] Keys =
    {
        new(0x22, "PageDown", "PageDown"), new(0x21, "PageUp", "PageUp"), new(0x24, "Home", "Home"), new(0x23, "End", "End"),
        new(0x25, "Left", "Left"), new(0x26, "Up", "Up"), new(0x27, "Right", "Right"), new(0x28, "Down", "Down"),
        new(0x09, "Tab", "Tab"), new(0x0D, "Enter", "Enter"), new(0x1B, "Escape", "Esc"), new(0x20, "Space", "Space"),
        new(0x08, "Back", "Backspace"), new(0x2E, "Delete", "Delete"),
        new(0x30, "D0", "0"), new(0x31, "D1", "1"), new(0x32, "D2", "2"), new(0x33, "D3", "3"),
        new(0x34, "D4", "4"), new(0x35, "D5", "5"), new(0x36, "D6", "6"), new(0x37, "D7", "7"),
        new(0x38, "D8", "8"), new(0x39, "D9", "9"),
        new(0x41, "A", "A"), new(0x42, "B", "B"), new(0x43, "C", "C"), new(0x44, "D", "D"),
        new(0x45, "E", "E"), new(0x46, "F", "F"), new(0x47, "G", "G"), new(0x48, "H", "H"),
        new(0x49, "I", "I"), new(0x4A, "J", "J"), new(0x4B, "K", "K"), new(0x4C, "L", "L"),
        new(0x4D, "M", "M"), new(0x4E, "N", "N"), new(0x4F, "O", "O"), new(0x50, "P", "P"),
        new(0x51, "Q", "Q"), new(0x52, "R", "R"), new(0x53, "S", "S"), new(0x54, "T", "T"),
        new(0x55, "U", "U"), new(0x56, "V", "V"), new(0x57, "W", "W"), new(0x58, "X", "X"),
        new(0x59, "Y", "Y"), new(0x5A, "Z", "Z"),
        new(0x60, "NumPad0", "NumPad0"), new(0x61, "NumPad1", "NumPad1"), new(0x62, "NumPad2", "NumPad2"),
        new(0x63, "NumPad3", "NumPad3"), new(0x64, "NumPad4", "NumPad4"), new(0x65, "NumPad5", "NumPad5"),
        new(0x66, "NumPad6", "NumPad6"), new(0x67, "NumPad7", "NumPad7"), new(0x68, "NumPad8", "NumPad8"),
        new(0x69, "NumPad9", "NumPad9"),
        new(0x6A, "Multiply", "NumPad*"), new(0x6B, "Add", "NumPad+"), new(0x6D, "Subtract", "NumPad-"),
        new(0x6E, "Decimal", "NumPad."), new(0x6F, "Divide", "NumPad/"),
        new(0x70, "F1", "F1", true), new(0x71, "F2", "F2", true), new(0x72, "F3", "F3", true), new(0x73, "F4", "F4", true),
        new(0x74, "F5", "F5", true), new(0x75, "F6", "F6", true), new(0x76, "F7", "F7", true), new(0x77, "F8", "F8", true),
        new(0x78, "F9", "F9", true), new(0x79, "F10", "F10", true), new(0x7A, "F11", "F11", true), new(0x7B, "F12", "F12", true),
        new(0x00C0, "OemTilde", "`"), new(0x00BD, "OemMinus", "-"), new(0x00BB, "OemPlus", "="),
        new(0x00DB, "OemOpenBrackets", "["), new(0x00DD, "OemCloseBrackets", "]"), new(0x00DC, "OemPipe", "\\"),
        new(0x00BA, "OemSemicolon", ";"), new(0x00DE, "OemQuotes", "'"), new(0x00BC, "OemComma", ","),
        new(0x00BE, "OemPeriod", "."), new(0x00BF, "OemQuestion", "/"),
        // 修饰键本身
        new(0x5B, "LWin", "Win", false, true), new(0x5C, "RWin", "Win", false, true),
        new(0xA0, "LeftShift", "Shift", false, true), new(0xA1, "RightShift", "Shift", false, true),
        new(0xA2, "LeftCtrl", "Ctrl", false, true), new(0xA3, "RightCtrl", "Ctrl", false, true),
        new(0xA4, "LeftAlt", "Alt", false, true), new(0xA5, "RightAlt", "Alt", false, true),
    };

    private static readonly Dictionary<int, KeyInfo> ByVk = Keys.GroupBy(k => k.VirtualKey).ToDictionary(g => g.Key, g => g.First());
    private static readonly Dictionary<string, KeyInfo> ByToken = Keys.GroupBy(k => k.Token, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

    public static KeyInfo? InfoForVirtualKey(int vk) => ByVk.TryGetValue(vk, out var info) ? info : null;
    public static KeyInfo? InfoForToken(string token) => ByToken.TryGetValue(token, out var info) ? info : null;
    public static bool IsFunctionKeyToken(string token) => ByToken.TryGetValue(token, out var info) && info.IsFunctionKey;
    public static bool IsModifierVirtualKey(int vk) => ByVk.TryGetValue(vk, out var info) && info.IsModifierLike;
    public static bool IsModifierToken(string token) => ByToken.TryGetValue(token, out var info) && info.IsModifierLike;
    public static string DisplayForToken(string token) => ByToken.TryGetValue(token, out var info) ? info.Display : token;

    public static KeyChord? FromVirtualKey(int vk, ShortcutModifiers mods)
    {
        var info = InfoForVirtualKey(vk);
        return info is null || info.IsModifierLike ? null : new KeyChord(vk, info.Token, mods);
    }

    public static KeyChord? FromToken(string token, ShortcutModifiers mods)
    {
        var info = InfoForToken(token);
        return info is null ? null : new KeyChord(info.VirtualKey, info.Token, mods);
    }
}

/// <summary>系统保留键位（Windows）：Win+L、Alt+F4、Ctrl+Alt+Delete、F12 等。</summary>
public static class ReservedKeys
{
    public sealed record Reserved(int VirtualKey, ShortcutModifiers Modifiers, string Reason);

    public static readonly IReadOnlyList<Reserved> WinReserved = new List<Reserved>
    {
        new(0x4C, ShortcutModifiers.Control | ShortcutModifiers.Alt, "是系统保留键位（Ctrl+Alt+L 锁定计算机）"),
        new(0x73, ShortcutModifiers.Alt, "是系统保留键位（Alt+F4 关闭窗口）"),
        new(0x2E, ShortcutModifiers.Control | ShortcutModifiers.Alt, "是系统保留键位（Ctrl+Alt+Delete）"),
        new(0x7B, ShortcutModifiers.None, "是系统保留键位（F12 保留给调试器）"),
        new(0x7A, ShortcutModifiers.None, "是系统保留键位（F11 全屏）"),
        new(0x72, ShortcutModifiers.None, "是应用固定键位（F3 下一个搜索匹配）"),
        new(0x72, ShortcutModifiers.Shift, "是应用固定键位（Shift+F3 上一个搜索匹配）"),
        new(0x1B, ShortcutModifiers.None, "是系统保留键位（Esc）"),
        new(0x09, ShortcutModifiers.Control, "是应用固定键位（Ctrl+Tab 下一个标签页）"),
        new(0x09, ShortcutModifiers.Control | ShortcutModifiers.Shift, "是应用固定键位（Ctrl+Shift+Tab 上一个标签页）"),
        new(0x54, ShortcutModifiers.Control, "是应用固定键位（Ctrl+T 新建标签页）"),
        new(0x57, ShortcutModifiers.Control, "是应用固定键位（Ctrl+W 关闭标签页）"),
        new(0x4B, ShortcutModifiers.Control, "是应用固定键位（Ctrl+K 打开全部 PDF 工具）"),
    };

    public static string? ReservedReason(int vk, ShortcutModifiers mods)
    {
        // Win 组合全部保留
        // （键位表不包含 Win 修饰，这里兜底检测）
        foreach (var r in WinReserved)
        {
            if (r.VirtualKey == vk && r.Modifiers == mods) return r.Reason;
        }
        return null;
    }
}

/// <summary>动作 ID（跨端统一命名；与 macOS CommandID rawValue 一致）。</summary>
public enum CommandId
{
    FileOpen, FileMerge, FileRename, FileSplit, FileExportImages, FileCompress,
    FileSave, FileSaveAs, FilePrint, FileBatchPrint, FileImportDocument, FileRepair,
    EditUndo, EditRedo, EditTextToggle, RichMediaToggle,
    PageOrganizerMode, ViewReaderMode, PageSelectAll, PageClearSelection, PageRotate90,
    PageExtract, PageDelete, PagePrev, PageNext,
    ViewZoomIn, ViewZoomOut, ViewZoomActual, ViewZoomFitPage, ViewZoomFitWidth,
    ViewToggleHandPan, ViewCycleDisplayMode, ViewSearchNext, ViewSearchPrev, ViewSearchClear,
    MoreAnnotation, MoreCrop, MorePageSize, MoreNUp, MoreBooklet, MorePoster, MoreHalve,
    MoreColor, MorePrepressChain, MoreFormsAndStamp, MoreWatermark, MoreHeaderFooter,
    MoreBookmark, MoreFlatten, MoreEncryptDecrypt, MoreRedact, MoreClearMetadata,
    MoreEditMetadata, MoreOcr, MoreExportWord, MoreExtractImages, MoreVolume,
    MoreInterleave, MoreMarkdownExport, MoreBleed, MoreStraddleSeal, MoreBatchStamp,
    MoreStructuredData, MoreInvoicePack, MoreRenameFromList, MoreOutline,
    MoreSignature, MoreWorkflowLegacy,
    AppSettings, AppAbout, AppCheckUpdate, AppExplorerMenu, AppAiAssistant,
    AppBatchWorkflow, AppCompare, AppMoreTools,
    MoreAppearance, MoreRepairV1, AppBatchWorkflowV1,
}

public sealed record CommandDefinition(
    CommandId Id,
    string IdString,
    string Title,
    string Category,
    string Detail,
    bool RequiresDocument,
    string? MorePanelGroup = null,
    string? MorePanelTitle = null,
    int? MorePanelOrder = null);

public static class CommandRegistry
{
    public static readonly IReadOnlyList<string> CategoryOrder = new[]
    {
        "文件", "编辑", "页面与视图",
        "工具 · 批注、表单与印章", "工具 · 页面版面", "工具 · 安全与隐私", "工具 · 转换、提取与批量",
        "应用",
    };

    public static readonly IReadOnlyList<string> MorePanelGroupOrder = new[] { "页面版面", "批注、表单与印章", "安全与隐私", "转换、提取与批量" };

    /// <summary>唯一动作清单：默认绑定全部为空。</summary>
    public static readonly IReadOnlyList<CommandDefinition> All = Build();

    private static List<CommandDefinition> Build()
    {
        var list = new List<CommandDefinition>
        {
            // 文件
            new(CommandId.FileOpen, "file.open", "打开", "文件", "打开 PDF 或图片文件", false),
            new(CommandId.FileMerge, "file.merge", "合并", "文件", "合并多个 PDF / 图片", false),
            new(CommandId.FileRename, "file.rename", "批量重命名", "文件", "按 AI 或多行业预设批量重命名 PDF", false, "转换、提取与批量", "批量重命名", 27),
            new(CommandId.FileSplit, "file.split", "拆分", "文件", "拆分 PDF 为多个文件", true),
            new(CommandId.FileExportImages, "file.exportImages", "导出图片", "文件", "导出页面为 PNG / JPG", true),
            new(CommandId.FileCompress, "file.compress", "压缩", "文件", "压缩 PDF 体积", true),
            new(CommandId.FileSave, "file.save", "保存", "文件", "保存当前修改到原文件", true),
            new(CommandId.FileSaveAs, "file.saveAs", "另存为", "文件", "将当前文档另存为新 PDF", true),
            new(CommandId.FilePrint, "file.print", "打印", "文件", "打开打印对话框", true, "页面版面", "打印", 7),
            new(CommandId.FileBatchPrint, "file.batchPrint", "批量打印", "文件", "多文件 / 整个文件夹按顺序合并打印（不保存输出文件）", false),
            new(CommandId.FileImportDocument, "file.importDocument", "导入转 PDF", "文件", "导入 Word / TXT / Markdown 等并转为 PDF", false, "转换、提取与批量", "导入转 PDF", 21),
            new(CommandId.FileRepair, "file.repair", "修复 PDF", "文件", "修复损坏 PDF 并重建结构", false, "转换、提取与批量", "修复 PDF", 24),

            // 编辑
            new(CommandId.EditUndo, "edit.undo", "撤销", "编辑", "撤销上一步文档修改", true),
            new(CommandId.EditRedo, "edit.redo", "重做", "编辑", "重做已撤销的文档修改", true),
            new(CommandId.EditTextToggle, "edit.textToggle", "编辑 PDF 文字", "编辑", "进入 / 退出 PDF 文字就地编辑（切换）", true, "批注、表单与印章", "编辑 PDF 文字", 9),
            new(CommandId.RichMediaToggle, "edit.richMediaToggle", "富媒体", "编辑", "进入 / 退出富媒体独立编辑通道（添加 3D、按钮、声音、视频与对象管理）", true),

            // 页面与视图
            new(CommandId.PageOrganizerMode, "page.organizerMode", "组织页面", "页面与视图", "切换到组织视图（缩略图网格）", true),
            new(CommandId.ViewReaderMode, "view.readerMode", "阅读模式", "页面与视图", "返回阅读视图", false),
            new(CommandId.PageSelectAll, "page.selectAll", "全选页面", "页面与视图", "选中全部页面", true),
            new(CommandId.PageClearSelection, "page.clearSelection", "清空页面选择", "页面与视图", "取消所有已选页面", false),
            new(CommandId.PageRotate90, "page.rotate90", "旋转所选页面 90°", "页面与视图", "将选中页（无选中时为当前页）顺时针旋转 90°", true),
            new(CommandId.PageExtract, "page.extract", "提取所选页面", "页面与视图", "把选中页（无选中时为当前页）提取为独立 PDF", true),
            new(CommandId.PageDelete, "page.delete", "删除所选页面", "页面与视图", "删除选中页（无选中时为当前页）", true),
            new(CommandId.PagePrev, "page.prev", "上一页", "页面与视图", "跳转到上一页", true),
            new(CommandId.PageNext, "page.next", "下一页", "页面与视图", "跳转到下一页", true),
            new(CommandId.ViewZoomIn, "view.zoomIn", "放大", "页面与视图", "放大文档视图", true),
            new(CommandId.ViewZoomOut, "view.zoomOut", "缩小", "页面与视图", "缩小文档视图", true),
            new(CommandId.ViewZoomActual, "view.zoomActual", "实际大小（100%）", "页面与视图", "缩放至实际大小", true),
            new(CommandId.ViewZoomFitPage, "view.zoomFitPage", "适合页面", "页面与视图", "缩放至适合整页", true),
            new(CommandId.ViewZoomFitWidth, "view.zoomFitWidth", "适合宽度", "页面与视图", "缩放至适合页面宽度", true),
            new(CommandId.ViewToggleHandPan, "view.toggleHandPan", "抓手工具", "页面与视图", "开启 / 关闭抓手拖动（切换）", true),
            new(CommandId.ViewCycleDisplayMode, "view.cycleDisplayMode", "切换页面显示模式", "页面与视图", "在 原样 / 反色 / 灰度 / 纸张灰 之间循环切换", false),
            new(CommandId.ViewSearchNext, "view.searchNext", "下一个匹配", "页面与视图", "跳转到下一个搜索匹配", true),
            new(CommandId.ViewSearchPrev, "view.searchPrev", "上一个匹配", "页面与视图", "跳转到上一个搜索匹配", true),
            new(CommandId.ViewSearchClear, "view.searchClear", "清空搜索", "页面与视图", "清空搜索关键字与匹配结果", true),

            // 工具 · 批注、表单与印章
            new(CommandId.MoreAnnotation, "more.annotation", "批注", "工具 · 批注、表单与印章", "打开批注工具", true),
            new(CommandId.MoreFormsAndStamp, "more.formsAndStamp", "填表与签章", "工具 · 批注、表单与印章", "填写表单域并盖本地签章", true, "批注、表单与印章", "填表与签章", 10),
            new(CommandId.MoreWatermark, "more.watermark", "水印", "工具 · 批注、表单与印章", "添加文字水印", true, "批注、表单与印章", "水印", 11),
            new(CommandId.MoreHeaderFooter, "more.headerFooter", "页眉页脚", "工具 · 批注、表单与印章", "添加页眉页脚", true, "批注、表单与印章", "页眉页脚", 12),
            new(CommandId.MoreBookmark, "more.bookmark", "书签", "工具 · 批注、表单与印章", "编辑 PDF 书签目录", true, "批注、表单与印章", "书签", 13),
            new(CommandId.MoreFlatten, "more.flatten", "拍平批注表单", "工具 · 批注、表单与印章", "将批注与表单拍平到页面内容", true, "批注、表单与印章", "拍平批注表单", 14),

            // 工具 · 页面版面
            new(CommandId.MoreCrop, "more.crop", "裁剪页面", "工具 · 页面版面", "裁剪页面显示区域", true, "页面版面", "裁剪页面", 0),
            new(CommandId.MorePageSize, "more.pageSize", "修改页面尺寸", "工具 · 页面版面", "修改页面纸张尺寸", true, "页面版面", "修改页面尺寸", 1),
            new(CommandId.MoreNUp, "more.nUp", "N 合 1", "工具 · 页面版面", "多页拼版到一张纸", true, "页面版面", "N 合 1", 2),
            new(CommandId.MoreBooklet, "more.booklet", "小册子", "工具 · 页面版面", "生成骑马钉小册子拼版", true, "页面版面", "小册子", 3),
            new(CommandId.MorePoster, "more.poster", "海报分块", "工具 · 页面版面", "将页面分块放大打印", true, "页面版面", "海报分块", 4),
            new(CommandId.MoreHalve, "more.halve", "一页拆两半", "工具 · 页面版面", "将一页拆分为两页", true, "页面版面", "一页拆两半", 5),
            new(CommandId.MoreColor, "more.color", "颜色与色域", "工具 · 页面版面", "页面色彩转换 / 色域调整", true, "页面版面", "颜色与色域", 6),
            new(CommandId.MorePrepressChain, "more.prepressChain", "印前处理链", "工具 · 页面版面", "组合印前处理步骤", true, "页面版面", "印前处理链", 8),

            // 工具 · 安全与隐私
            new(CommandId.MoreEncryptDecrypt, "more.encryptDecrypt", "加密 / 解密", "工具 · 安全与隐私", "为 PDF 设置或移除密码", true, "安全与隐私", "加密 / 解密", 15),
            new(CommandId.MoreRedact, "more.redact", "真涂黑脱敏", "工具 · 安全与隐私", "对指定区域执行真涂黑脱敏", true, "安全与隐私", "真涂黑脱敏", 16),
            new(CommandId.MoreClearMetadata, "more.clearMetadata", "清理元数据", "工具 · 安全与隐私", "一键清空 PDF 标题 / 作者等元数据", true, "安全与隐私", "清理元数据", 17),
            new(CommandId.MoreEditMetadata, "more.editMetadata", "编辑文档属性", "工具 · 安全与隐私", "修改 PDF 标题 / 作者 / 关键词等属性", true, "安全与隐私", "编辑文档属性", 18),
            new(CommandId.MoreOcr, "more.ocr", "离线 OCR", "工具 · 安全与隐私", "本地离线 OCR 识别 / 生成可搜索 PDF", true, "安全与隐私", "离线 OCR", 19),

            // 工具 · 转换、提取与批量
            new(CommandId.MoreExportWord, "more.exportWord", "导出 Word", "工具 · 转换、提取与批量", "导出为可编辑 Word 文档", true, "转换、提取与批量", "导出 Word", 20),
            new(CommandId.MoreExtractImages, "more.extractImages", "提取内嵌图片", "工具 · 转换、提取与批量", "提取 PDF 内嵌图片", true, "转换、提取与批量", "提取内嵌图片", 22),
            new(CommandId.MoreVolume, "more.volume", "元素体积分析", "工具 · 转换、提取与批量", "分析图片 / 字体 / 内容流体积占比", true, "转换、提取与批量", "元素体积分析", 25),
            new(CommandId.MoreInterleave, "more.interleave", "奇偶交错合并", "工具 · 转换、提取与批量", "奇偶页交错合并（单面打印装订）", false, "转换、提取与批量", "奇偶交错合并", 28),
            new(CommandId.MoreMarkdownExport, "more.markdownExport", "导出 Markdown", "工具 · 转换、提取与批量", "结构化导出为 Markdown", true, "转换、提取与批量", "导出 Markdown", 29),
            new(CommandId.MoreBleed, "more.bleed", "出血与裁切线", "工具 · 转换、提取与批量", "添加出血位与裁切线 / 印前标记", true, "转换、提取与批量", "出血与裁切线", 30),
            new(CommandId.MoreStraddleSeal, "more.straddleSeal", "骑缝章", "工具 · 转换、提取与批量", "跨页盖骑缝章", true, "转换、提取与批量", "骑缝章", 31),
            new(CommandId.MoreBatchStamp, "more.batchStamp", "批量盖章", "工具 · 转换、提取与批量", "多文件批量盖章", false, "转换、提取与批量", "批量盖章", 32),
            new(CommandId.MoreStructuredData, "more.structuredData", "表格/键值导出", "工具 · 转换、提取与批量", "提取表格 / 键值数据并导出", true, "转换、提取与批量", "表格/键值导出", 33),
            new(CommandId.MoreInvoicePack, "more.invoicePack", "发票识别拼版", "工具 · 转换、提取与批量", "识别发票并拼版汇总", false, "转换、提取与批量", "发票识别拼版", 35),
            new(CommandId.MoreRenameFromList, "more.renameFromList", "按清单改名", "工具 · 转换、提取与批量", "按清单批量重命名 PDF", false, "转换、提取与批量", "按清单改名", 36),
            new(CommandId.MoreOutline, "more.outline", "文字转曲", "工具 · 转换、提取与批量", "将文字转为矢量轮廓", true, "转换、提取与批量", "文字转曲", 37),

            // 历史/经典工具入口
            new(CommandId.MoreSignature, "more.signature", "签名面板（经典）", "工具 · 批注、表单与印章", "打开经典签名面板", true),
            new(CommandId.MoreWorkflowLegacy, "more.workflowLegacy", "批量工作流（经典）", "工具 · 转换、提取与批量", "打开经典批量工作流面板", true),

            // 应用
            new(CommandId.AppSettings, "app.settings", "设置", "应用", "打开 GerbeePDF 设置窗口", false),
            new(CommandId.AppAbout, "app.about", "关于", "应用", "打开关于窗口", false),
            new(CommandId.AppCheckUpdate, "app.checkUpdate", "检查更新…", "应用", "检查是否有新版本", false),
            new(CommandId.AppExplorerMenu, "app.finderMenu", "资源管理器右键菜单", "应用", "查看 / 配置 Windows 资源管理器右键菜单", false),
            new(CommandId.AppAiAssistant, "app.aiAssistant", "AI 助手", "应用", "本地模型 / 在线 API 问答与总结", true, "转换、提取与批量", "AI 助手", 34),
            new(CommandId.AppBatchWorkflow, "app.batchWorkflow", "批量工作流", "应用", "多文件批量处理工作流", true, "转换、提取与批量", "批量工作流", 26),
            new(CommandId.AppCompare, "app.compare", "对比 PDF", "应用", "对比两个 PDF 的差异", true, "转换、提取与批量", "对比 PDF", 23),
            new(CommandId.AppMoreTools, "app.moreTools", "更多工具面板", "应用", "打开「更多」文档工具面板", true),
            new(CommandId.MoreAppearance, "more.appearance", "外观与暗黑模式", "应用", "切换浅色/深色主题与夜间反色/纸灰滤镜", false),
            new(CommandId.MoreRepairV1, "more.repairV1", "诊断与修复 PDF", "工具 · 转换、提取与批量", "检测结构问题并支持导出诊断 JSON", false),
            new(CommandId.AppBatchWorkflowV1, "app.batchWorkflowV1", "批量工作流（高级）", "应用", "模板、多文件并发与失败重试的批量工作流", false),
        };
        return list;
    }

    private static readonly Dictionary<CommandId, CommandDefinition> ById = All.ToDictionary(d => d.Id);
    private static readonly Dictionary<string, CommandDefinition> ByIdString = All.ToDictionary(d => d.IdString, StringComparer.Ordinal);

    public static CommandDefinition? Definition(CommandId id) => ById.TryGetValue(id, out var d) ? d : null;
    public static CommandDefinition? Definition(string idString) => ByIdString.TryGetValue(idString, out var d) ? d : null;
    public static string Title(CommandId id) => ById.TryGetValue(id, out var d) ? d.Title : id.ToString();

    public static IReadOnlyList<CommandDefinition> MorePanelCommands =>
        All.Where(d => d.MorePanelGroup != null && d.MorePanelOrder != null).OrderBy(d => d.MorePanelOrder).ToList();

    public static IReadOnlyList<CommandDefinition> MorePanelCommandsFor(string group) =>
        All.Where(d => d.MorePanelGroup == group && d.MorePanelOrder != null).OrderBy(d => d.MorePanelOrder).ToList();

    public static IEnumerable<(string Category, IReadOnlyList<CommandDefinition> Definitions)> GroupedByCategory()
    {
        var remaining = new HashSet<string>(All.Select(d => d.Category));
        foreach (var cat in CategoryOrder.Where(remaining.Contains))
        {
            yield return (cat, All.Where(d => d.Category == cat).ToList());
            remaining.Remove(cat);
        }
        foreach (var cat in remaining.OrderBy(c => c, StringComparer.Ordinal))
            yield return (cat, All.Where(d => d.Category == cat).ToList());
    }
}

// MARK: - 持久化模型（%LOCALAPPDATA%\GerbeePDF\shortcuts.json）

public sealed class ShortcutConfigFile
{
    public const int CurrentVersion = 1;
    public int Version { get; set; } = CurrentVersion;
    /// <summary>动作 ID 字符串（如 file.save）→ 快捷键；默认空，绝不预填。</summary>
    public Dictionary<string, KeyChord> Local { get; set; } = new();
    /// <summary>老板键（全局隐藏 / 显示窗口）；默认空。</summary>
    public KeyChord? BossKey { get; set; }
}

public interface IShortcutFileStorage
{
    string Path { get; }
    string? ReadAllText();
    void WriteAllText(string content);
}

/// <summary>基于本地文件的存储（原子写：先写 .tmp 再 File.Replace/Move）。</summary>
public sealed class DefaultShortcutFileStorage : IShortcutFileStorage
{
    public string Path { get; }

    public DefaultShortcutFileStorage(string? path = null)
    {
        Path = path ?? CommandShortcutService.DefaultSettingsPath;
    }

    public string? ReadAllText() => File.Exists(Path) ? File.ReadAllText(Path) : null;

    public void WriteAllText(string content)
    {
        var dir = System.IO.Path.GetDirectoryName(Path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tmp = Path + ".tmp-" + Guid.NewGuid().ToString("N");
        File.WriteAllText(tmp, content);
        if (File.Exists(Path))
        {
            try { File.Replace(tmp, Path, null); }
            catch { File.WriteAllText(Path, content); try { File.Delete(tmp); } catch { } }
        }
        else
        {
            File.Move(tmp, Path);
        }
    }
}

// MARK: - 修改结果

public enum ShortcutMutationStatus { Success, Conflict, Invalid }

public sealed record ShortcutMutationResult(ShortcutMutationStatus Status, string? ConflictingCommandId = null, string? ConflictingTitle = null, string? Reason = null)
{
    public static ShortcutMutationResult Ok() => new(ShortcutMutationStatus.Success);
    public static ShortcutMutationResult Conflict(string? commandId, string title) => new(ShortcutMutationStatus.Conflict, commandId, title);
    public static ShortcutMutationResult Invalid(string reason) => new(ShortcutMutationStatus.Invalid, Reason: reason);
}

/// <summary>快捷键绑定服务（纯逻辑，可单测；首次使用自动写入推荐预设；JSON 持久化带版本、损坏回退空表）。</summary>
public sealed class CommandShortcutService
{
    public static string DefaultSettingsPath => System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "shortcuts.json");

    private readonly IShortcutFileStorage _storage;
    private readonly Dictionary<string, KeyChord> _local = new(StringComparer.Ordinal);
    private KeyChord? _bossKey;

    /// <summary>UI 输入/输出用的“是否允许替换冲突”由调用方决定。`applyDefaults=true` 且尚无配置文件时写入推荐预设。</summary>
    public CommandShortcutService(IShortcutFileStorage? storage = null, bool applyDefaults = false)
    {
        _storage = storage ?? new DefaultShortcutFileStorage();
        var missingOrEmpty = Load();
        if (applyDefaults && missingOrEmpty)
        {
            // Issue #32：首次使用（尚无任何配置文件）自动写入推荐快捷键预设并落盘。
            _ = SeedIfFirstRun();
        }
    }


    private bool SeedIfFirstRun()
    {
        if (_local.Count > 0 || _bossKey is not null) return false;
        foreach (var (id, chord) in RecommendedBindings)
        {
            _local[CommandRegistry.Definition(id)!.IdString] = chord;
        }
        Save();
        return true;
    }

    public IReadOnlyDictionary<string, KeyChord> LocalBindings => _local;
    public KeyChord? BossKey => _bossKey;

    /// <summary>绑定变更事件（Desktop 侧据此刷新菜单提示 / 重新注册老板键）。</summary>
    public event Action? Changed;

    public KeyChord? Binding(CommandId id) => _local.TryGetValue(CommandRegistry.Definition(id)!.IdString, out var c) ? c : null;
    public KeyChord? Binding(string idString) => CommandIDExists(idString) ? (_local.TryGetValue(idString, out var c) ? c : null) : null;

    public string? DisplayString(CommandId id) => Binding(id)?.DisplayString;

    private static bool CommandIDExists(string idString) => CommandRegistry.Definition(idString) is not null;

    /// <summary>按快捷键查绑定动作（本地快捷键调度用，精确匹配虚拟键码 + 修饰键）。</summary>
    public CommandId? ActionFor(KeyChord chord)
    {
        foreach (var (idStr, binding) in _local)
        {
            if (binding.CanonicalId == chord.CanonicalId && CommandRegistry.Definition(idStr) is { } def)
                return def.Id;
        }
        return null;
    }

    public ShortcutMutationResult SetBinding(KeyChord chord, CommandId id, bool replaceConflicts = false)
    {
        var def = CommandRegistry.Definition(id)!;
        var err = chord.ValidationError();
        if (err is not null) return ShortcutMutationResult.Invalid(err);

        if (_bossKey is not null && _bossKey.CanonicalId == chord.CanonicalId)
        {
            if (!replaceConflicts) return ShortcutMutationResult.Conflict(null, "隐藏/显示窗口（老板键）");
            _bossKey = null;
        }
        if (ActionFor(chord) is { } existing && existing != id)
        {
            if (!replaceConflicts)
                return ShortcutMutationResult.Conflict(CommandRegistry.Definition(existing)!.IdString, CommandRegistry.Title(existing));
            _local.Remove(CommandRegistry.Definition(existing)!.IdString);
        }
        _local[def.IdString] = chord;
        SaveAndNotify();
        return ShortcutMutationResult.Ok();
    }

    public void ClearBinding(CommandId id)
    {
        var def = CommandRegistry.Definition(id)!;
        if (_local.Remove(def.IdString)) SaveAndNotify();
    }

    public ShortcutMutationResult SetBossKey(KeyChord? chord, bool replaceConflicts = false)
    {
        if (chord is null)
        {
            _bossKey = null;
            SaveAndNotify();
            return ShortcutMutationResult.Ok();
        }
        var err = chord.ValidationError();
        if (err is not null) return ShortcutMutationResult.Invalid(err);
        if (ActionFor(chord) is { } existing)
        {
            if (!replaceConflicts) return ShortcutMutationResult.Conflict(CommandRegistry.Definition(existing)!.IdString, CommandRegistry.Title(existing));
            _local.Remove(CommandRegistry.Definition(existing)!.IdString);
        }
        _bossKey = chord;
        SaveAndNotify();
        return ShortcutMutationResult.Ok();
    }

    public void ClearBossKey() => SetBossKey(null);

    public void ResetAll()
    {
        _local.Clear();
        _bossKey = null;
        SaveAndNotify();
    }

    // MARK: 推荐键位（Issue #32：首次使用自动写入；「恢复推荐键位」亦可写回）

    public static readonly IReadOnlyDictionary<CommandId, KeyChord> RecommendedBindings = BuildRecommended();

    /// <summary>单例（Desktop 侧共享，首次使用自动写入推荐预设；测试用独立实例默认不预填）。</summary>
    public static CommandShortcutService Local => _localInstance;
    private static readonly CommandShortcutService _localInstance = CreateDefaultService();

    private static CommandShortcutService CreateDefaultService()
    {
        return new CommandShortcutService(applyDefaults: true);
    }

    private static Dictionary<CommandId, KeyChord> BuildRecommended()
    {
        var map = new Dictionary<CommandId, KeyChord>();
        void Put(CommandId id, string token, ShortcutModifiers mods)
        {
            var c = KeyCatalog.FromToken(token, mods);
            if (c is not null) map[id] = c;
        }
        // 文件
        Put(CommandId.FileOpen, "O", ShortcutModifiers.Control);
        Put(CommandId.FileSave, "S", ShortcutModifiers.Control);
        Put(CommandId.FileSaveAs, "S", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.FilePrint, "P", ShortcutModifiers.Control);
        Put(CommandId.FileBatchPrint, "P", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.FileMerge, "M", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.FileSplit, "K", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.FileExportImages, "I", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.FileCompress, "C", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.FileImportDocument, "D", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        // 编辑
        Put(CommandId.EditUndo, "Z", ShortcutModifiers.Control);
        Put(CommandId.EditRedo, "Z", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.EditTextToggle, "E", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        // 页面与视图
        Put(CommandId.PagePrev, "PageUp", ShortcutModifiers.Control);
        Put(CommandId.PageNext, "PageDown", ShortcutModifiers.Control);
        Put(CommandId.PageOrganizerMode, "D2", ShortcutModifiers.Control);
        Put(CommandId.ViewReaderMode, "D1", ShortcutModifiers.Control);
        Put(CommandId.PageRotate90, "R", ShortcutModifiers.Control);
        Put(CommandId.PageExtract, "X", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.ViewZoomIn, "OemPlus", ShortcutModifiers.Control);
        Put(CommandId.ViewZoomOut, "OemMinus", ShortcutModifiers.Control);
        Put(CommandId.ViewZoomActual, "D0", ShortcutModifiers.Control);
        Put(CommandId.ViewZoomFitPage, "D9", ShortcutModifiers.Control);
        Put(CommandId.ViewZoomFitWidth, "D9", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.ViewSearchNext, "G", ShortcutModifiers.Control);
        Put(CommandId.ViewSearchPrev, "G", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        // 常用工具
        Put(CommandId.MoreWatermark, "W", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreHeaderFooter, "H", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreBookmark, "B", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreOcr, "O", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreExportWord, "E", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.MoreEncryptDecrypt, "L", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreRedact, "R", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreClearMetadata, "U", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.MoreEditMetadata, "I", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        // 应用
        Put(CommandId.AppSettings, "OemComma", ShortcutModifiers.Control);
        Put(CommandId.AppAbout, "A", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.AppCheckUpdate, "U", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.AppAiAssistant, "A", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        Put(CommandId.AppCompare, "D", ShortcutModifiers.Control | ShortcutModifiers.Alt);
        Put(CommandId.AppExplorerMenu, "F", ShortcutModifiers.Control | ShortcutModifiers.Shift);
        return map;
    }

    /// <summary>仅返回尚未绑定且不与老板键冲突的推荐项（供「恢复推荐键位（仅补充未设置）」使用）。</summary>
    public IReadOnlyList<(CommandId Id, KeyChord Chord)> RecommendedFillOnly()
    {
        var bossCanon = _bossKey?.CanonicalId;
        return RecommendedBindings
            .Where(kv => !_local.ContainsKey(CommandRegistry.Definition(kv.Key)!.IdString) && kv.Value.CanonicalId != bossCanon)
            .Select(kv => (kv.Key, kv.Value))
            .ToList();
    }

    public void ApplyRecommendedBindings()
    {
        _local.Clear();
        var boss = _bossKey?.CanonicalId;
        foreach (var (id, chord) in RecommendedBindings)
        {
            if (boss == chord.CanonicalId) continue;
            _local[CommandRegistry.Definition(id)!.IdString] = chord;
        }
        SaveAndNotify();
    }

    // MARK: 持久化

    public void Reload()
    {
        _local.Clear();
        _bossKey = null;
        Load();
    }

    private bool Load()
    {
        var text = _storage.ReadAllText();
        if (string.IsNullOrWhiteSpace(text)) return true;
        try
        {
            var file = JsonSerializer.Deserialize<ShortcutConfigFile>(text);
            if (file is null || file.Version != ShortcutConfigFile.CurrentVersion) return false;
            var seen = new HashSet<string>(StringComparer.Ordinal);
            // 按注册表顺序遍历，保证重复键位解析确定
            foreach (var def in CommandRegistry.All)
            {
                if (!file.Local.TryGetValue(def.IdString, out var chord) || chord is null) continue;
                if (chord.ValidationError() is not null) continue;
                var canon = chord.CanonicalId;
                if (seen.Contains(canon)) continue;
                // 规范化 Key 文本（防止手工改文件写错 token）
                var info = KeyCatalog.InfoForVirtualKey(chord.VirtualKey);
                if (info is null) continue;
                _local[def.IdString] = chord with { Key = info.Token };
                seen.Add(canon);
            }
            if (file.BossKey is { } boss && boss.ValidationError() is null && !seen.Contains(boss.CanonicalId)
                && KeyCatalog.InfoForVirtualKey(boss.VirtualKey) is { } bossInfo)
            {
                _bossKey = boss with { Key = bossInfo.Token };
            }
            return false;
        }
        catch
        {
            // 损坏文件：回退空表
            _local.Clear();
            _bossKey = null;
            return false;
        }
    }

    public void SaveAndNotify()
    {
        Save();
        Changed?.Invoke();
    }

    public void Save()
    {
        var file = new ShortcutConfigFile
        {
            Version = ShortcutConfigFile.CurrentVersion,
            Local = new Dictionary<string, KeyChord>(_local, StringComparer.Ordinal),
            BossKey = _bossKey,
        };
        var json = JsonSerializer.Serialize(file, new JsonSerializerOptions { WriteIndented = true });
        try { _storage.WriteAllText(json); } catch { /* 磁盘异常不崩溃 */ }
    }
}
