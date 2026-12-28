// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.ObjectModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Hotkeys;
using GerbeePDF.Ocr;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

public enum MoreToolAction
{
    EditText,
    Watermark,
    HeaderFooter,
    Bookmarks,
    FormsAndStamp,
    Flatten,
    EncryptDecrypt,
    Redact,
    ClearMetadata,
    EditMetadata,
    Ocr,
    Crop,
    PageSize,
    NUp,
    Booklet,
    Poster,
    Halve,
    ExtractEmbeddedImages,
    ExportWord,
    ImportDocument,
    Compare,
    Repair,
    ColorConvert,
    AnalyzeElements,
    Workflow,
    ExplorerMenu,
    Interleave,
    Bleed,
    Outline,
    StraddleSeal,
    BatchStamp,
    InvoicePack,
    MarkdownExport,
    StructuredData,
    RenameByContent,
    RenameFromList,
    AiAssistant,
    Appearance,
    BatchWorkflowV1,
    RepairV1,
    BatchPrint
}

/// <summary>
/// 「更多」分类可滚动面板（41 项）+ 文档增强与安全隐私工具弹窗（水印、页眉页脚、书签、表单签章、加密解密、真涂黑、元数据、离线 OCR）。
/// </summary>
internal static class MoreAndEnhancementDialogs
{
    /// <summary>「更多」面板卡片（统一外观：标题 + 说明 + 可用性）。</summary>
    private static Button MakeToolCard(string label, string desc, MoreToolAction action, bool needsDoc, bool hasDocument, Action<MoreToolAction> onClick)
    {
        var enabled = !needsDoc || hasDocument;
        var card = new Button
        {
            Margin = new Thickness(0, 0, 8, 7),
            Padding = new Thickness(9, 7, 9, 7),
            HorizontalContentAlignment = HorizontalAlignment.Left,
            VerticalContentAlignment = VerticalAlignment.Top,
            Background = enabled ? Brushes.White : new SolidColorBrush(Color.FromRgb(242, 244, 247)),
            BorderBrush = new SolidColorBrush(Color.FromRgb(215, 220, 228)),
            BorderThickness = new Thickness(1),
            IsEnabled = enabled,
            Cursor = System.Windows.Input.Cursors.Hand,
            Content = new StackPanel
            {
                Children =
                {
                    new TextBlock { Text = label, FontWeight = FontWeights.SemiBold, FontSize = 13, TextWrapping = TextWrapping.Wrap },
                    new TextBlock { Text = desc, FontSize = 11, Foreground = new SolidColorBrush(Color.FromRgb(110, 116, 128)), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 0, 0) }
                }
            }
        };
        card.Click += (_, _) => onClick(action);
        return card;
    }

    public static MoreToolAction? ShowMoreToolsDialog(Window owner, bool hasDocument)
    {
        MoreToolAction? picked = null;
        var win = DialogHelpers.CreateDialog(owner, "更多 PDF 工具", 760, 640, resizable: true);

        var body = new StackPanel();

        // #28：从集中注册表渲染「更多」面板（38 项）；Windows 独有入口（外观/诊断修复/批量工作流高级/按内文重命名/右键菜单管理）补充在综合分类。
        var descByAction = new Dictionary<MoreToolAction, string>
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
            [MoreToolAction.ImportDocument] = "HTML/Word/RTF/TXT/Markdown",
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
            [MoreToolAction.AiAssistant] = "本地大模型/在线 API · 问答/总结/智能目录",
            [MoreToolAction.Appearance] = "浅色/深色主题与夜间反色/纸灰滤镜",
            [MoreToolAction.RepairV1] = "检测结构问题并支持导出诊断 JSON",
            [MoreToolAction.ExplorerMenu] = "一键启用 Windows 资源管理器菜单",
            [MoreToolAction.BatchPrint] = "多文件/整个文件夹按顺序合并打印，不保存输出文件",
        };

        var windowsOnly = new[]
        {
            (Label: "批量重命名", Action: MoreToolAction.RenameByContent, NeedsDoc: false),
            (Label: "外观与暗黑模式", Action: MoreToolAction.Appearance, NeedsDoc: false),
            (Label: "批量工作流（高级）", Action: MoreToolAction.BatchWorkflowV1, NeedsDoc: false),
            (Label: "诊断与修复 PDF", Action: MoreToolAction.RepairV1, NeedsDoc: false),
            (Label: "右键菜单管理", Action: MoreToolAction.ExplorerMenu, NeedsDoc: false),
        };

        void AddRegistryCategory(string title, IReadOnlyList<CommandDefinition> items)
        {
            body.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = new SolidColorBrush(Color.FromRgb(0, 103, 192)),
                Margin = new Thickness(0, 10, 0, 8)
            });
            var grid = new System.Windows.Controls.Primitives.UniformGrid { Columns = 4 };
            foreach (var def in items)
            {
                if (!MoreToolShortcutMap.TryMap(def.Id, out var act)) continue;
                var label = def.MorePanelTitle ?? def.Title;
                var desc = descByAction.TryGetValue(act, out var d) ? d : def.Detail;
                var hint = CommandShortcutService.Local.DisplayString(def.Id);
                if (!string.IsNullOrEmpty(hint)) desc = $"{desc} ({hint})";
                grid.Children.Add(MakeToolCard(label, desc, act, def.RequiresDocument, hasDocument, a =>
                {
                    picked = a;
                    win.DialogResult = true;
                    win.Close();
                }));
            }
            body.Children.Add(grid);
        }

        foreach (var group in CommandRegistry.MorePanelGroupOrder)
        {
            var items = CommandRegistry.MorePanelCommandsFor(group);
            if (items.Count > 0) AddRegistryCategory(group, items);
        }

        // #31 批量打印：独立新通道（无文档也可用），不在 macOS/Windows 通用动作注册表中，这里作为 Windows 独有入口补充。
        body.Children.Add(new TextBlock
        {
            Text = "Windows 综合与设置",
            FontSize = 13.5,
            FontWeight = FontWeights.Bold,
            Foreground = new SolidColorBrush(Color.FromRgb(0, 103, 192)),
            Margin = new Thickness(0, 10, 0, 8)
        });
        var extraGrid = new System.Windows.Controls.Primitives.UniformGrid { Columns = 4 };
        extraGrid.Children.Add(MakeToolCard("批量打印", descByAction[MoreToolAction.BatchPrint] + " (Ctrl+Shift+P)", MoreToolAction.BatchPrint, false, hasDocument, a =>
        {
            picked = a;
            win.DialogResult = true;
            win.Close();
        }));
        foreach (var item in windowsOnly)
        {
            var hint = MoreToolShortcutMap.ShortcutHint(item.Action);
            var desc = descByAction[item.Action] + (string.IsNullOrEmpty(hint) ? "" : $" ({hint})");
            extraGrid.Children.Add(MakeToolCard(item.Label, desc, item.Action, item.NeedsDoc, hasDocument, a =>
            {
                picked = a;
                win.DialogResult = true;
                win.Close();
            }));
        }
        body.Children.Add(extraGrid);

        var closeBtn = DialogHelpers.MakePrimaryButton("关闭", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "全部 PDF 工具（42 项）",
            "所有功能 100% 本地离线执行；编辑类操作均先暂存于会话并支持 Ctrl+Z 撤销。",
            body,
            [closeBtn],
            scrollableBody: true);
        win.ShowDialog();
        return picked;
    }

    public sealed record WatermarkDialogResult(WatermarkOptions Options, IReadOnlyList<int>? PageIndices);

    public static WatermarkDialogResult? ShowWatermarkDialog(Window owner, int currentPageIndex, IReadOnlyList<int> selectedPages, int totalPages)
    {
        WatermarkDialogResult? result = null;
        var win = DialogHelpers.CreateDialog(owner, "添加水印", 500, 440);

        var textBox = DialogHelpers.MakeTextBox("内部资料 CONFIDENTIAL");
        var sizeBox = DialogHelpers.MakeTextBox("48", 80);
        var angleBox = DialogHelpers.MakeTextBox("-35", 80);

        var opacityLabel = new TextBlock { Text = "25%", Width = 48, VerticalAlignment = VerticalAlignment.Center };
        var opacitySlider = new Slider { Minimum = 0.05, Maximum = 0.95, Value = 0.25 };
        opacitySlider.ValueChanged += (_, _) => opacityLabel.Text = $"{(int)Math.Round(opacitySlider.Value * 100)}%";
        var opPanel = new DockPanel();
        DockPanel.SetDock(opacityLabel, Dock.Right);
        opPanel.Children.Add(opacityLabel);
        opPanel.Children.Add(opacitySlider);

        var layoutCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        layoutCombo.Items.Add("居中斜向");
        layoutCombo.Items.Add("全页平铺");
        layoutCombo.Items.Add("左上角");
        layoutCombo.Items.Add("右上角");
        layoutCombo.Items.Add("左下角");
        layoutCombo.Items.Add("右下角");
        layoutCombo.SelectedIndex = 0;

        var colorCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        (string Name, byte R, byte G, byte B)[] colors =
        [
            ("红色（默认）", 220, 45, 45),
            ("深灰", 90, 90, 90),
            ("蓝色", 30, 110, 210),
            ("黑色", 20, 20, 20),
            ("绿色", 35, 145, 75),
        ];
        foreach (var c in colors) colorCombo.Items.Add(c.Name);
        colorCombo.SelectedIndex = 0;

        var scopeCombo = DialogHelpers.MakeScopeCombo(currentPageIndex, selectedPages.Count, totalPages);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("水印文字", textBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("字号 (pt)", sizeBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("透明度", opPanel));
        body.Children.Add(DialogHelpers.MakeLabeledRow("旋转角度", angleBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("布局方式", layoutCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("颜色", colorCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("作用范围", scopeCombo));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("添加水印", (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(textBox.Text))
            {
                MessageBox.Show(win, "请输入水印文字。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var sz = double.TryParse(sizeBox.Text, out var sv) ? Math.Clamp(sv, 8, 200) : 48;
            var ang = double.TryParse(angleBox.Text, out var av) ? av : -35;
            var col = colors[Math.Clamp(colorCombo.SelectedIndex, 0, colors.Length - 1)];
            var layout = (WatermarkLayout)Math.Clamp(layoutCombo.SelectedIndex, 0, 5);
            result = new WatermarkDialogResult(
                new WatermarkOptions(textBox.Text.Trim(), sz, col.R, col.G, col.B, opacitySlider.Value, ang, layout),
                DialogHelpers.ResolveScope(scopeCombo, currentPageIndex, selectedPages));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "添加水印",
            "以矢量文字写入页面内容流，支持中文；暂存于编辑会话，可按 Ctrl+Z 撤销。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record HeaderFooterDialogResult(HeaderFooterOptions Options, IReadOnlyList<int>? PageIndices);

    public static HeaderFooterDialogResult? ShowHeaderFooterDialog(Window owner, int currentPageIndex, IReadOnlyList<int> selectedPages, int totalPages)
    {
        HeaderFooterDialogResult? result = null;
        var win = DialogHelpers.CreateDialog(owner, "页眉页脚", 540, 450);

        var hl = DialogHelpers.MakeTextBox("");
        var hc = DialogHelpers.MakeTextBox("{title}");
        var hr = DialogHelpers.MakeTextBox("{date}");
        var fl = DialogHelpers.MakeTextBox("");
        var fc = DialogHelpers.MakeTextBox("第 {page} / {pages} 页");
        var fr = DialogHelpers.MakeTextBox("");
        var sizeBox = DialogHelpers.MakeTextBox("10", 80);
        var scopeCombo = DialogHelpers.MakeScopeCombo(currentPageIndex, selectedPages.Count, totalPages);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("页眉（左）", hl));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页眉（中）", hc));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页眉（右）", hr));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页脚（左）", fl));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页脚（中）", fc));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页脚（右）", fr));
        body.Children.Add(DialogHelpers.MakeLabeledRow("字号 (pt)", sizeBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("作用范围", scopeCombo));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("应用页眉页脚", (_, _) =>
        {
            var fs = double.TryParse(sizeBox.Text, out var f) ? Math.Clamp(f, 6, 36) : 10;
            result = new HeaderFooterDialogResult(
                new HeaderFooterOptions(hl.Text, hc.Text, hr.Text, fl.Text, fc.Text, fr.Text, fs),
                DialogHelpers.ResolveScope(scopeCombo, currentPageIndex, selectedPages));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "添加页眉页脚",
            "可用占位符：{page} 当前页、{pages} 总页数、{title} 文档标题、{date} 今天日期。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static List<BookmarkItem>? ShowBookmarksDialog(Window owner, List<BookmarkItem> initial, int currentPageIndex, int totalPages)
    {
        List<BookmarkItem>? result = null;
        var win = DialogHelpers.CreateDialog(owner, "书签管理", 540, 480);
        var items = new ObservableCollection<BookmarkItem>(initial.Select(b => new BookmarkItem { Title = b.Title, PageIndex = b.PageIndex, Children = b.Children }));

        var listBox = new ListBox { Height = 210, Background = Brushes.White };
        void RefreshList()
        {
            listBox.Items.Clear();
            foreach (var b in items) listBox.Items.Add($"第 {b.PageIndex + 1} 页  —  {b.Title}");
        }
        RefreshList();

        var titleBox = DialogHelpers.MakeTextBox("");
        var pageBox = DialogHelpers.MakeTextBox((currentPageIndex + 1).ToString(), 70);

        var addRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 8) };
        var addBtn = DialogHelpers.MakeSecondaryButton($"添加到第 N 页", (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(titleBox.Text)) return;
            var p = int.TryParse(pageBox.Text, out var pv) ? Math.Clamp(pv - 1, 0, Math.Max(0, totalPages - 1)) : currentPageIndex;
            items.Add(new BookmarkItem { Title = titleBox.Text.Trim(), PageIndex = p });
            titleBox.Text = "";
            RefreshList();
        });
        addBtn.Margin = new Thickness(0, 0, 8, 0);
        var delBtn = DialogHelpers.MakeSecondaryButton("删除选中", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i >= 0 && i < items.Count) { items.RemoveAt(i); RefreshList(); }
        });
        delBtn.Margin = new Thickness(0, 0, 8, 0);
        addRow.Children.Add(addBtn);
        addRow.Children.Add(delBtn);

        var body = new StackPanel();
        body.Children.Add(listBox);
        body.Children.Add(new Border { Height = 10 });
        body.Children.Add(DialogHelpers.MakeLabeledRow("新书签标题", titleBox, 95));
        body.Children.Add(DialogHelpers.MakeLabeledRow("目标页码", pageBox, 95));
        body.Children.Add(addRow);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var save = DialogHelpers.MakePrimaryButton("保存书签", (_, _) =>
        {
            result = items.ToList();
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "编辑文档书签（大纲）",
            $"当前文档共 {totalPages} 页，正在查看第 {currentPageIndex + 1} 页。",
            body,
            [cancel, save]);
        win.ShowDialog();
        return result;
    }

    public sealed record FormsAndStampResult(
        Dictionary<string, string>? FormValuesToSave,
        string? StampImagePath,
        int StampPageIndex,
        PdfRectPt StampRect);

    public static FormsAndStampResult? ShowFormsAndStampDialog(Window owner, List<FormFieldInfo> fields, int currentPageIndex, int totalPages)
    {
        FormsAndStampResult? result = null;
        var win = DialogHelpers.CreateDialog(owner, "填表与本地签章", 560, 520, resizable: true);

        var body = new StackPanel();
        body.Children.Add(new TextBlock { Text = "一、表单字段填写", FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 8) });

        var editors = new Dictionary<string, TextBox>();
        if (fields.Count == 0)
        {
            body.Children.Add(new TextBlock
            {
                Text = "当前 PDF 未检测到交互式 AcroForm 表单字段（仍可在下方添加本地图片签章）。",
                Foreground = Brushes.DimGray,
                Margin = new Thickness(0, 0, 0, 12)
            });
        }
        else
        {
            foreach (var f in fields)
            {
                var tb = DialogHelpers.MakeTextBox(f.Value);
                editors[f.Name] = tb;
                body.Children.Add(DialogHelpers.MakeLabeledRow($"{f.Name} ({f.FieldType})", tb, 160));
            }
        }

        body.Children.Add(new Separator { Margin = new Thickness(0, 10, 0, 12) });
        body.Children.Add(new TextBlock { Text = "二、本地图片签章 / 手写签名", FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 8) });

        var pageBox = DialogHelpers.MakeTextBox((currentPageIndex + 1).ToString(), 70);
        var xBox = DialogHelpers.MakeTextBox("380", 75);
        var yBox = DialogHelpers.MakeTextBox("80", 75);
        var wBox = DialogHelpers.MakeTextBox("130", 75);
        var hBox = DialogHelpers.MakeTextBox("130", 75);

        var rectRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 8) };
        rectRow.Children.Add(new TextBlock { Text = "X:", VerticalAlignment = VerticalAlignment.Center });
        rectRow.Children.Add(xBox);
        rectRow.Children.Add(new TextBlock { Text = " Y:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) });
        rectRow.Children.Add(yBox);
        rectRow.Children.Add(new TextBlock { Text = " 宽:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) });
        rectRow.Children.Add(wBox);
        rectRow.Children.Add(new TextBlock { Text = " 高:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) });
        rectRow.Children.Add(hBox);

        body.Children.Add(DialogHelpers.MakeLabeledRow("签章所在页", pageBox, 110));
        body.Children.Add(DialogHelpers.MakeLabeledRow("位置与尺寸(pt)", rectRow, 110));

        var stampBtn = DialogHelpers.MakeSecondaryButton("选择签章图片并盖章…", (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Title = "选择 PNG / JPG 签章或签名图片",
                Filter = "图片文件 (*.png;*.jpg;*.jpeg;*.webp)|*.png;*.jpg;*.jpeg;*.webp"
            };
            if (dlg.ShowDialog(win) != true) return;
            var p = int.TryParse(pageBox.Text, out var pv) ? Math.Clamp(pv - 1, 0, Math.Max(0, totalPages - 1)) : currentPageIndex;
            double.TryParse(xBox.Text, out var x);
            double.TryParse(yBox.Text, out var y);
            if (!double.TryParse(wBox.Text, out var w) || w <= 0) w = 130;
            if (!double.TryParse(hBox.Text, out var h) || h <= 0) h = 130;
            result = new FormsAndStampResult(null, dlg.FileName, p, new PdfRectPt(x, y, w, h));
            win.DialogResult = true;
            win.Close();
        });
        stampBtn.Margin = new Thickness(0, 6, 0, 4);
        body.Children.Add(stampBtn);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var saveForm = DialogHelpers.MakePrimaryButton("保存表单值", (_, _) =>
        {
            result = new FormsAndStampResult(
                editors.ToDictionary(kv => kv.Key, kv => kv.Value.Text),
                null, 0, new PdfRectPt(0, 0, 0, 0));
            win.DialogResult = true;
            win.Close();
        });
        saveForm.IsEnabled = fields.Count > 0;

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "填表与本地签章",
            "签章图片保留透明通道直接合成进页面内容，所有阅读器 100% 一致展示。",
            body,
            [cancel, saveForm]);
        win.ShowDialog();
        return result;
    }

    public sealed record EncryptDecryptChoice(bool IsEncrypt, string UserPassword, string? OwnerPassword, string OutputPath);

    public static EncryptDecryptChoice? ShowEncryptDecryptDialog(Window owner, string anchorPath, bool currentlyEncrypted)
    {
        EncryptDecryptChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "加密 / 解密 PDF", 480, 380);

        var rbEnc = new RadioButton { Content = "加密（设置打开密码保护）", IsChecked = !currentlyEncrypted, Margin = new Thickness(0, 4, 0, 6) };
        var rbDec = new RadioButton { Content = "解密（移除密码保护，输出无密码副本）", IsChecked = currentlyEncrypted, Margin = new Thickness(0, 0, 0, 12) };
        var pwBox = new PasswordBox { Padding = new Thickness(8, 5, 8, 5), Background = Brushes.White };
        var ownerPwBox = new PasswordBox { Padding = new Thickness(8, 5, 8, 5), Background = Brushes.White };
        var ownerRow = DialogHelpers.MakeLabeledRow("权限密码(可选)", ownerPwBox, 115);

        rbEnc.Checked += (_, _) => ownerRow.Visibility = Visibility.Visible;
        rbDec.Checked += (_, _) => ownerRow.Visibility = Visibility.Collapsed;
        ownerRow.Visibility = rbEnc.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;

        var body = new StackPanel();
        body.Children.Add(rbEnc);
        body.Children.Add(rbDec);
        body.Children.Add(DialogHelpers.MakeLabeledRow("打开密码", pwBox, 115));
        body.Children.Add(ownerRow);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("选择保存位置并执行…", (_, _) =>
        {
            if (string.IsNullOrEmpty(pwBox.Password))
            {
                MessageBox.Show(win, "请输入密码。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var isEnc = rbEnc.IsChecked == true;
            var defName = Path.GetFileNameWithoutExtension(anchorPath) + (isEnc ? "-加密.pdf" : "-解密.pdf");
            var outPath = DialogHelpers.PickSavePdf(win, isEnc ? "保存加密后的 PDF" : "保存解密后的 PDF", defName, Path.GetDirectoryName(anchorPath));
            if (outPath is null) return;
            result = new EncryptDecryptChoice(isEnc, pwBox.Password, ownerPwBox.Password, outPath);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "加密 / 解密 PDF",
            "加密使用 128-bit PDF 加密；解密会重建全新无加密文档副本。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static PdfRectPt? ShowRedactDialog(Window owner, int currentPageIndex, PageDimensionInfo pageDim)
    {
        PdfRectPt? result = null;
        var win = DialogHelpers.CreateDialog(owner, "真涂黑脱敏", 480, 350);

        var xBox = DialogHelpers.MakeTextBox("40");
        var yBox = DialogHelpers.MakeTextBox(((int)Math.Max(40, pageDim.HeightPt - 120)).ToString());
        var wBox = DialogHelpers.MakeTextBox("220");
        var hBox = DialogHelpers.MakeTextBox("40");

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("左边距 X (pt)", xBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("下边距 Y (pt)", yBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("宽度 W (pt)", wBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("高度 H (pt)", hBox));
        body.Children.Add(new TextBlock
        {
            Text = $"提示：原点位于页面左下角，当前第 {currentPageIndex + 1} 页尺寸为 {pageDim.PtText}。真涂黑会将本页栅格化并覆盖实心黑块，底层敏感文字永久不可提取。",
            Foreground = Brushes.DimGray,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0),
            FontSize = 12
        });

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("执行真涂黑", (_, _) =>
        {
            if (!double.TryParse(xBox.Text, out var x) || !double.TryParse(yBox.Text, out var y)
                || !double.TryParse(wBox.Text, out var w) || !double.TryParse(hBox.Text, out var h)
                || w <= 0 || h <= 0)
            {
                MessageBox.Show(win, "请输入有效的坐标与正宽高。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            result = new PdfRectPt(x, y, w, h);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "真涂黑脱敏（Redaction）",
            $"作用于当前第 {currentPageIndex + 1} 页；未涂黑页保持矢量，支持 Ctrl+Z 撤销。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static DocumentMetadata? ShowEditMetadataDialog(Window owner, DocumentMetadata current)
    {
        DocumentMetadata? result = null;
        var win = DialogHelpers.CreateDialog(owner, "编辑文档属性", 500, 440);

        var titleBox = DialogHelpers.MakeTextBox(current.Title);
        var authorBox = DialogHelpers.MakeTextBox(current.Author);
        var subjectBox = DialogHelpers.MakeTextBox(current.Subject);
        var kwBox = DialogHelpers.MakeTextBox(current.Keywords is not null ? string.Join(", ", current.Keywords) : "");
        var creatorBox = DialogHelpers.MakeTextBox(current.Creator);
        var producerBox = DialogHelpers.MakeTextBox(current.Producer);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("标题 Title", titleBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("作者 Author", authorBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("主题 Subject", subjectBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("关键词(逗号隔)", kwBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("创建器 Creator", creatorBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("生成器 Producer", producerBox));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var save = DialogHelpers.MakePrimaryButton("保存属性", (_, _) =>
        {
            var kw = kwBox.Text.Split([',', ';', '，', '；'], StringSplitOptions.RemoveEmptyEntries)
                .Select(s => s.Trim()).Where(s => s.Length > 0).ToList();
            result = new DocumentMetadata(titleBox.Text, authorBox.Text, subjectBox.Text, kw, creatorBox.Text, producerBox.Text);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "编辑文档属性（元数据）",
            "留空字段将在保存时清除；暂存于编辑会话，支持 Ctrl+Z 撤销。",
            body,
            [cancel, save]);
        win.ShowDialog();
        return result;
    }

    public sealed record OcrDialogChoice(OcrOptions Options, IReadOnlyList<int>? PageIndices, bool MakeSearchablePdf);

    public static OcrDialogChoice? ShowOcrDialog(Window owner, int currentPageIndex, IReadOnlyList<int> selectedPages, int totalPages)
    {
        OcrDialogChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "离线 OCR（Windows 原生识别）", 520, 430);

        var installed = WindowsOcrAvailability.GetInstalledLanguages();
        var langStatus = installed.Count > 0
            ? $"系统已就绪语言包：{string.Join(", ", installed.Select(l => l.LanguageTag))}"
            : "未检测到系统 OCR 语言包（请到 Windows 设置 → 时间和语言 → 语言 安装中文/英文语言包）";

        var langsBox = DialogHelpers.MakeTextBox("zh-Hans,en-US");
        var dpiBox = DialogHelpers.MakeTextBox("200", 80);
        var scopeCombo = DialogHelpers.MakeScopeCombo(currentPageIndex, selectedPages.Count, totalPages);
        var orientCheck = new CheckBox { Content = "自动纠偏（检测 90°/180°/270° 倒置页面）", IsChecked = true, Margin = new Thickness(0, 6, 0, 4) };
        var bgCheck = new CheckBox { Content = "去背景增强（适合灰底/阴影扫描件）", Margin = new Thickness(0, 2, 0, 6) };

        var body = new StackPanel();
        body.Children.Add(new Border
        {
            Background = new SolidColorBrush(installed.Count > 0 ? Color.FromRgb(234, 245, 238) : Color.FromRgb(253, 239, 239)),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(10, 8, 10, 8),
            Margin = new Thickness(0, 0, 0, 12),
            Child = new TextBlock { Text = langStatus, TextWrapping = TextWrapping.Wrap, FontSize = 12 }
        });
        body.Children.Add(DialogHelpers.MakeLabeledRow("识别语言", langsBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("渲染 DPI", dpiBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页面范围", scopeCombo));
        body.Children.Add(orientCheck);
        body.Children.Add(bgCheck);

        OcrOptions BuildOpt()
        {
            var langs = langsBox.Text.Split([',', ';', '，'], StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trim()).ToList();
            var dpi = double.TryParse(dpiBox.Text, out var d) ? Math.Clamp(d, 72, 400) : 200;
            return new OcrOptions(langs, dpi, orientCheck.IsChecked == true, bgCheck.IsChecked == true);
        }

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var extractBtn = DialogHelpers.MakeSecondaryButton("提取识别文本", (_, _) =>
        {
            result = new OcrDialogChoice(BuildOpt(), DialogHelpers.ResolveScope(scopeCombo, currentPageIndex, selectedPages), false);
            win.DialogResult = true;
            win.Close();
        });
        var makePdfBtn = DialogHelpers.MakePrimaryButton("生成可搜索 PDF", (_, _) =>
        {
            result = new OcrDialogChoice(BuildOpt(), DialogHelpers.ResolveScope(scopeCombo, currentPageIndex, selectedPages), true);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "离线 OCR 识别",
            "基于 Windows.Media.Ocr 系统原生引擎，100% 本地离线，无云端上传。",
            body,
            [cancel, extractBtn, makePdfBtn]);
        win.ShowDialog();
        return result;
    }

    public static void ShowTextOutputDialog(Window owner, string title, string subtitle, string content)
    {
        var win = DialogHelpers.CreateDialog(owner, title, 640, 520, resizable: true);
        var tb = new TextBox
        {
            Text = content,
            IsReadOnly = true,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            FontFamily = new FontFamily("Consolas, Microsoft YaHei UI"),
            Padding = new Thickness(10),
            Background = Brushes.White
        };

        var copy = DialogHelpers.MakeSecondaryButton("复制全部", (_, _) =>
        {
            Clipboard.SetText(content);
            MessageBox.Show(win, "已复制到剪贴板。", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
        });
        var close = DialogHelpers.MakePrimaryButton("关闭", (_, _) => win.Close());

        win.Content = DialogHelpers.CreatePinnedDialogLayout(title, subtitle, tb, [copy, close], scrollableBody: false);
        win.ShowDialog();
    }
}
