// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows.Media;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Desktop.Hotkeys;

namespace GerbeePDF.Desktop.Ui;

internal sealed record ToolCategorySpec(
    string Key,
    string PillLabel,
    string SectionTitle,
    Color AccentColor,
    Color BadgeBg,
    Color BadgeStroke);

internal sealed record MoreToolItem(
    MoreToolAction Action,
    string Title,
    string Description,
    bool RequiresDocument,
    string CategoryKey,
    string IconPath,
    CommandId? CommandId,
    string? StaticShortcutHint);

/// <summary>二级「全部 PDF 工具」面板的数据目录（复用现有 CommandRegistry 与 MoreToolShortcutMap）。</summary>
internal static class MoreToolsCatalog
{
    public static readonly IReadOnlyList<ToolCategorySpec> Categories =
    [
        new("页面版面", "页面版面", "页面版面", Color.FromRgb(0x25, 0x63, 0xEB), Color.FromRgb(0xEF, 0xF6, 0xFF), Color.FromRgb(0x25, 0x63, 0xEB)),
        new("批注、表单与印章", "批注与表单", "批注、表单与印章", Color.FromRgb(0x7C, 0x3A, 0xED), Color.FromRgb(0xF5, 0xF3, 0xFF), Color.FromRgb(0x7C, 0x3A, 0xED)),
        new("安全与隐私", "安全与隐私", "安全与隐私", Color.FromRgb(0x05, 0x96, 0x69), Color.FromRgb(0xEC, 0xFD, 0xF5), Color.FromRgb(0x05, 0x96, 0x69)),
        new("转换、提取与批量", "转换与优化", "转换、提取与批量", Color.FromRgb(0xD9, 0x77, 0x06), Color.FromRgb(0xFF, 0xFB, 0xEB), Color.FromRgb(0xD9, 0x77, 0x06)),
        new("Windows 综合与设置", "更多…", "Windows 综合与设置", Color.FromRgb(0x02, 0x84, 0xC7), Color.FromRgb(0xF0, 0xF9, 0xFF), Color.FromRgb(0x02, 0x84, 0xC7)),
    ];

    public static readonly IReadOnlyDictionary<string, ToolCategorySpec> CategoryByKey =
        Categories.ToDictionary(c => c.Key, StringComparer.Ordinal);

    private static readonly Dictionary<MoreToolAction, string> DescByAction = new()
    {
        [MoreToolAction.EditText] = "识别字体、就地改字加字",
        [MoreToolAction.Watermark] = "居中斜向 / 平铺 / 四角",
        [MoreToolAction.HeaderFooter] = "支持 {page}/{pages}/{title}",
        [MoreToolAction.Bookmarks] = "读取与编辑 PDF 大纲",
        [MoreToolAction.FormsAndStamp] = "填写表单域 + 盖本地签章",
        [MoreToolAction.Flatten] = "烘焙外观并保留可搜索",
        [MoreToolAction.Crop] = "自定义显示区裁剪，保留矢量",
        [MoreToolAction.PageSize] = "A4 / A3 / A5 / Letter / 自定义",
        [MoreToolAction.NUp] = "每张纸排多页，省纸打印",
        [MoreToolAction.Booklet] = "骑马钉双面对折装订顺序",
        [MoreToolAction.Poster] = "放大并切分多张拼接打印",
        [MoreToolAction.Halve] = "左右竖切或上下横切",
        [MoreToolAction.EncryptDecrypt] = "设置打开/权限密码或移除密码",
        [MoreToolAction.Redact] = "栅格覆盖黑块，底层不可提取",
        [MoreToolAction.ClearMetadata] = "一键清空标题/作者/属性",
        [MoreToolAction.EditMetadata] = "修改标题/作者/关键词/生成器",
        [MoreToolAction.Ocr] = "Windows 原生识别 / 双层可搜索",
        [MoreToolAction.ExtractEmbeddedImages] = "解码导出 PDF 内原始插图",
        [MoreToolAction.ExportWord] = "可编辑 RTF / 可选 LibreOffice",
        [MoreToolAction.ImportDocument] = "Office/PPT/Excel/CSV/SVG/MD/HTML",
        [MoreToolAction.Compare] = "逐页像素 + 文本差异报告",
        [MoreToolAction.Repair] = "重写结构 / 重建 xref 表",
        [MoreToolAction.ColorConvert] = "灰度 / 反色 / 调色 / CMYK",
        [MoreToolAction.AnalyzeElements] = "定位最大图片/字体/内容流",
        [MoreToolAction.Workflow] = "串行组合压缩/水印/OCR 等步骤",
        [MoreToolAction.BatchWorkflowV1] = "模板、多文件并发与失败重试",
        [MoreToolAction.Interleave] = "单面打印奇偶正面背面合并",
        [MoreToolAction.Bleed] = "扩出血、TrimBox/BleedBox 与印前标记",
        [MoreToolAction.Outline] = "转为矢量轮廓，避免印刷缺字",
        [MoreToolAction.StraddleSeal] = "跨页切分透明章图盖装订边",
        [MoreToolAction.BatchStamp] = "多文件九宫格/关键词批量盖章",
        [MoreToolAction.InvoicePack] = "识别号码/金额，裁白边拼版汇总",
        [MoreToolAction.MarkdownExport] = "标题/段落/列表/表格结构化导出",
        [MoreToolAction.StructuredData] = "导出 CSV / Excel XML / JSON",
        [MoreToolAction.RenameByContent] = "提取发票号/日期/标题批量改名",
        [MoreToolAction.RenameFromList] = "导入 CSV/TSV 或粘贴表格改名",
        [MoreToolAction.AiAssistant] = "本地大模型/在线 API · 问答/总结/目录",
        [MoreToolAction.Appearance] = "浅色/深色主题与夜间反色/纸灰滤镜",
        [MoreToolAction.RepairV1] = "检测结构问题并支持导出诊断 JSON",
        [MoreToolAction.ExplorerMenu] = "一键启用 Windows 资源管理器菜单",
        [MoreToolAction.BatchPrint] = "多文件/整个文件夹按顺序合并打印",
    };

    private static readonly Dictionary<MoreToolAction, string> IconByAction = new()
    {
        [MoreToolAction.Crop] = WinIcons.Crop,
        [MoreToolAction.PageSize] = WinIcons.Resize,
        [MoreToolAction.NUp] = WinIcons.NUp,
        [MoreToolAction.Booklet] = WinIcons.Book,
        [MoreToolAction.Poster] = WinIcons.Grid4,
        [MoreToolAction.Halve] = WinIcons.Halve,
        [MoreToolAction.ColorConvert] = WinIcons.Color,
        [MoreToolAction.EditText] = WinIcons.TypeT,
        [MoreToolAction.FormsAndStamp] = WinIcons.Stamp,
        [MoreToolAction.Watermark] = WinIcons.Drop,
        [MoreToolAction.HeaderFooter] = WinIcons.HeaderFooter,
        [MoreToolAction.Bookmarks] = WinIcons.Bookmark,
        [MoreToolAction.Flatten] = WinIcons.Layers,
        [MoreToolAction.EncryptDecrypt] = WinIcons.Lock,
        [MoreToolAction.Redact] = WinIcons.Redact,
        [MoreToolAction.ClearMetadata] = WinIcons.Trash,
        [MoreToolAction.EditMetadata] = WinIcons.EditPen,
        [MoreToolAction.Ocr] = WinIcons.Scan,
        [MoreToolAction.ExportWord] = WinIcons.Doc,
        [MoreToolAction.ImportDocument] = WinIcons.ImportDoc,
        [MoreToolAction.ExtractEmbeddedImages] = WinIcons.Image,
        [MoreToolAction.Compare] = WinIcons.Compare,
        [MoreToolAction.Repair] = WinIcons.Wrench,
        [MoreToolAction.AnalyzeElements] = WinIcons.Chart,
        [MoreToolAction.Workflow] = WinIcons.Layers,
        [MoreToolAction.BatchWorkflowV1] = WinIcons.Layers,
        [MoreToolAction.Interleave] = WinIcons.Book,
        [MoreToolAction.Bleed] = WinIcons.Crop,
        [MoreToolAction.Outline] = WinIcons.TypeT,
        [MoreToolAction.StraddleSeal] = WinIcons.Stamp,
        [MoreToolAction.BatchStamp] = WinIcons.Stamp,
        [MoreToolAction.InvoicePack] = WinIcons.Table,
        [MoreToolAction.MarkdownExport] = WinIcons.Doc,
        [MoreToolAction.StructuredData] = WinIcons.Table,
        [MoreToolAction.RenameByContent] = WinIcons.EditPen,
        [MoreToolAction.RenameFromList] = WinIcons.Table,
        [MoreToolAction.AiAssistant] = WinIcons.Sparkle,
        [MoreToolAction.Appearance] = WinIcons.Moon,
        [MoreToolAction.RepairV1] = WinIcons.Wrench,
        [MoreToolAction.ExplorerMenu] = WinIcons.Menu,
        [MoreToolAction.BatchPrint] = WinIcons.Printer,
    };

    public static IReadOnlyList<MoreToolItem> BuildAll()
    {
        var items = new List<MoreToolItem>();

        foreach (var group in CommandRegistry.MorePanelGroupOrder)
        {
            foreach (var def in CommandRegistry.MorePanelCommandsFor(group))
            {
                if (!MoreToolShortcutMap.TryMap(def.Id, out var act)) continue;
                items.Add(new MoreToolItem(
                    Action: act,
                    Title: def.MorePanelTitle ?? def.Title,
                    Description: DescByAction.TryGetValue(act, out var d) ? d : def.Detail,
                    RequiresDocument: def.RequiresDocument,
                    CategoryKey: group,
                    IconPath: IconByAction.TryGetValue(act, out var icon) ? icon : WinIcons.Doc,
                    CommandId: def.Id,
                    StaticShortcutHint: null));
            }
        }

        const string extraKey = "Windows 综合与设置";
        items.Add(new MoreToolItem(MoreToolAction.BatchPrint, "批量打印", DescByAction[MoreToolAction.BatchPrint], false, extraKey, WinIcons.Printer, CommandId.FileBatchPrint, null));
        items.Add(new MoreToolItem(MoreToolAction.Appearance, "外观与暗黑模式", DescByAction[MoreToolAction.Appearance], false, extraKey, WinIcons.Moon, CommandId.MoreAppearance, null));
        items.Add(new MoreToolItem(MoreToolAction.BatchWorkflowV1, "批量工作流（高级）", DescByAction[MoreToolAction.BatchWorkflowV1], false, extraKey, WinIcons.Layers, CommandId.AppBatchWorkflowV1, null));
        items.Add(new MoreToolItem(MoreToolAction.RepairV1, "诊断与修复 PDF", DescByAction[MoreToolAction.RepairV1], false, extraKey, WinIcons.Wrench, CommandId.MoreRepairV1, null));
        items.Add(new MoreToolItem(MoreToolAction.ExplorerMenu, "右键菜单管理", DescByAction[MoreToolAction.ExplorerMenu], false, extraKey, WinIcons.Menu, CommandId.AppExplorerMenu, null));

        return items;
    }

    public static string? ResolveShortcut(MoreToolItem item)
    {
        if (item.CommandId.HasValue)
        {
            var s = CommandShortcutService.Local.DisplayString(item.CommandId.Value);
            if (!string.IsNullOrWhiteSpace(s)) return s;
        }
        return item.StaticShortcutHint;
    }
}
