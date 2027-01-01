// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.ObjectModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GerbeePDF.Core;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// 主工具栏核心弹窗：密码解锁、合并、拆分（自选目录）、导出图片、压缩、批注、打印（含 N 合 1 打印）。
/// </summary>
internal static class CoreToolDialogs
{
    public static string? ShowPasswordDialog(Window owner, string fileName, bool retryWrong = false)
    {
        string? result = null;
        var win = DialogHelpers.CreateDialog(owner, "解锁加密 PDF", 430, 235);
        var pwBox = new PasswordBox { Padding = new Thickness(8, 6, 8, 6), Background = Brushes.White };

        var body = new StackPanel();
        if (retryWrong)
        {
            body.Children.Add(new TextBlock
            {
                Text = "密码不正确，请重新输入。",
                Foreground = Brushes.Crimson,
                Margin = new Thickness(0, 0, 0, 8)
            });
        }
        body.Children.Add(DialogHelpers.MakeLabeledRow("打开密码", pwBox, 84));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var ok = DialogHelpers.MakePrimaryButton("解锁", (_, _) =>
        {
            result = pwBox.Password;
            win.DialogResult = true;
            win.Close();
        });
        ok.IsDefault = true;

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "输入打开密码",
            $"「{fileName}」受密码保护，请输入打开密码以查看与编辑。",
            body,
            [cancel, ok],
            scrollableBody: false);
        win.Loaded += (_, _) => pwBox.Focus();
        win.ShowDialog();
        return result;
    }

    public sealed record MergeDialogResult(List<string> Inputs, string? OutputPath, string DisplayName, string? OutputAnchorPath);

    public static MergeDialogResult? ShowMergeDialog(
        Window owner,
        string? currentDocPath,
        string? currentPassword,
        IEnumerable<string>? initialFiles = null,
        string? currentOutputAnchorPath = null,
        string? currentDisplayName = null)
    {
        MergeDialogResult? result = null;
        var win = DialogHelpers.CreateDialog(owner, "合并 PDF / 图片", 640, 500, resizable: true);
        var items = new ObservableCollection<string>(initialFiles ?? Array.Empty<string>());
        string? chosenOutput = null;

        (string Name, string? Anchor) SuggestedResult()
        {
            var first = items.FirstOrDefault();
            var isCurrent = first is not null && currentDocPath is not null
                && Path.GetFullPath(first).Equals(Path.GetFullPath(currentDocPath), StringComparison.OrdinalIgnoreCase);
            var anchor = isCurrent ? currentOutputAnchorPath ?? first : first;
            var sourceName = isCurrent && !string.IsNullOrWhiteSpace(currentDisplayName)
                ? currentDisplayName
                : Path.GetFileName(anchor);
            var name = string.IsNullOrWhiteSpace(sourceName)
                ? "合并结果.pdf"
                : Path.GetFileNameWithoutExtension(sourceName) + "-合并.pdf";
            return (name, anchor);
        }

        var listBox = new ListBox
        {
            ItemsSource = items,
            Height = 230,
            Background = Brushes.White,
            BorderBrush = new SolidColorBrush(Color.FromRgb(205, 211, 220)),
            AllowDrop = true
        };
        listBox.Drop += (_, e) =>
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files)
            {
                foreach (var f in files)
                {
                    if (OutputNaming.IsPdf(f) || OutputNaming.IsSupportedImage(f)) items.Add(f);
                }
            }
        };

        var outLabel = new TextBlock
        {
            Text = "输出：新标签预览（尚未保存）",
            Foreground = new SolidColorBrush(Color.FromRgb(100, 106, 118)),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis
        };

        var btnBar = new WrapPanel { Margin = new Thickness(0, 10, 0, 8) };
        var addBtn = DialogHelpers.MakeSecondaryButton("添加文件…", (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Title = "选择要合并的 PDF 或图片",
                Filter = "PDF 与图片 (*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif)|*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif|所有文件 (*.*)|*.*",
                Multiselect = true
            };
            if (dlg.ShowDialog(win) == true)
            {
                foreach (var f in dlg.FileNames) items.Add(f);
            }
        });
        addBtn.Margin = new Thickness(0, 0, 8, 4);

        var addCurrentBtn = DialogHelpers.MakeSecondaryButton("添加当前文档", (_, _) =>
        {
            if (!string.IsNullOrEmpty(currentDocPath) && File.Exists(currentDocPath))
            {
                items.Insert(0, currentDocPath);
            }
        });
        addCurrentBtn.IsEnabled = !string.IsNullOrEmpty(currentDocPath);
        addCurrentBtn.Margin = new Thickness(0, 0, 8, 4);

        var upBtn = DialogHelpers.MakeSecondaryButton("上移", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i > 0) { items.Move(i, i - 1); listBox.SelectedIndex = i - 1; }
        });
        upBtn.Margin = new Thickness(0, 0, 8, 4);

        var downBtn = DialogHelpers.MakeSecondaryButton("下移", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i >= 0 && i < items.Count - 1) { items.Move(i, i + 1); listBox.SelectedIndex = i + 1; }
        });
        downBtn.Margin = new Thickness(0, 0, 8, 4);

        var delBtn = DialogHelpers.MakeSecondaryButton("移除", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i >= 0) items.RemoveAt(i);
        });
        delBtn.Margin = new Thickness(0, 0, 8, 4);

        Button? start = null;
        var pickOutBtn = DialogHelpers.MakeSecondaryButton("选择保存位置…", (_, _) =>
        {
            var suggestion = SuggestedResult();
            var p = DialogHelpers.PickSavePdf(win, "选择合并后的保存位置", suggestion.Name,
                Path.GetDirectoryName(suggestion.Anchor));
            if (p is not null)
            {
                chosenOutput = p;
                outLabel.Text = $"保存到：{p}";
                if (start is not null) start.Content = "合并并保存";
            }
        });
        pickOutBtn.Margin = new Thickness(0, 0, 8, 4);

        btnBar.Children.Add(addBtn);
        btnBar.Children.Add(addCurrentBtn);
        btnBar.Children.Add(upBtn);
        btnBar.Children.Add(downBtn);
        btnBar.Children.Add(delBtn);
        btnBar.Children.Add(pickOutBtn);
        btnBar.Children.Add(DialogHelpers.MakeSecondaryButton("仅预览", (_, _) =>
        {
            chosenOutput = null;
            outLabel.Text = "输出：新标签预览（尚未保存）";
            if (start is not null) start.Content = "合并并预览";
        }));

        var body = new StackPanel();
        body.Children.Add(listBox);
        body.Children.Add(btnBar);
        body.Children.Add(outLabel);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        start = DialogHelpers.MakePrimaryButton("合并并预览", (_, _) =>
        {
            if (items.Count < 2)
            {
                MessageBox.Show(win, "请至少添加 2 个 PDF 或图片文件。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var suggestion = SuggestedResult();
            result = new MergeDialogResult(items.ToList(), chosenOutput, suggestion.Name, suggestion.Anchor);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "合并 PDF / 图片",
            "按列表顺序合并 PDF 与图片（含多页 TIFF）；默认只在新标签预览，按 Ctrl+S 再选择保存位置。",
            body,
            [cancel, start]);
        win.ShowDialog();
        return result;
    }

    public static SplitOptions? ShowSplitDialog(Window owner, string anchorPath, int totalPages)
    {
        SplitOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "拆分 PDF", 500, 390);

        var rbEach = new RadioButton { Content = "每页拆成一个文件", IsChecked = true, Margin = new Thickness(0, 4, 0, 8) };
        var rbEveryN = new RadioButton { Content = "每 N 页一个文件", Margin = new Thickness(0, 4, 0, 6) };
        var nBox = DialogHelpers.MakeTextBox("2", 70);
        var nRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(24, 0, 0, 8) };
        nRow.Children.Add(new TextBlock { Text = "每 ", VerticalAlignment = VerticalAlignment.Center });
        nRow.Children.Add(nBox);
        nRow.Children.Add(new TextBlock { Text = " 页拆成一个 PDF", VerticalAlignment = VerticalAlignment.Center });

        var rbRanges = new RadioButton { Content = "按页范围分组（例如：1-3, 5, 7-9）", Margin = new Thickness(0, 4, 0, 6) };
        var rangeBox = DialogHelpers.MakeTextBox($"1-{Math.Min(2, totalPages)}", 280);
        rangeBox.Margin = new Thickness(24, 0, 0, 4);
        var errText = new TextBlock { Foreground = Brushes.Crimson, Margin = new Thickness(24, 0, 0, 6), FontSize = 12 };

        var subFolderCheck = new CheckBox
        {
            Content = $"在所选目录下新建独立子文件夹（{Path.GetFileNameWithoutExtension(anchorPath)}-拆分）",
            IsChecked = true,
            Margin = new Thickness(0, 10, 0, 4)
        };

        var body = new StackPanel();
        body.Children.Add(rbEach);
        body.Children.Add(rbEveryN);
        body.Children.Add(nRow);
        body.Children.Add(rbRanges);
        body.Children.Add(rangeBox);
        body.Children.Add(errText);
        body.Children.Add(subFolderCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("选择输出目录并拆分…", (_, _) =>
        {
            errText.Text = "";
            SplitMode mode = rbEach.IsChecked == true ? SplitMode.EachPage : (rbEveryN.IsChecked == true ? SplitMode.EveryN : SplitMode.Ranges);
            int everyN = 2;
            IReadOnlyList<IReadOnlyList<int>>? groups = null;
            if (mode == SplitMode.EveryN)
            {
                if (!int.TryParse(nBox.Text.Trim(), out everyN) || everyN < 1)
                {
                    errText.Text = "请输入大于 0 的整数页数。";
                    return;
                }
            }
            else if (mode == SplitMode.Ranges)
            {
                try
                {
                    groups = PageRangeParser.ParseRangeGroups(rangeBox.Text, totalPages);
                }
                catch (Exception ex)
                {
                    errText.Text = ex.Message;
                    return;
                }
            }

            var folder = DialogHelpers.PickFolder(win, "选择拆分结果保存目录", Path.GetDirectoryName(anchorPath));
            if (folder is null) return;

            var baseName = Path.GetFileNameWithoutExtension(anchorPath);
            result = new SplitOptions(
                mode,
                folder,
                FileNamePrefix: baseName + "-split",
                EveryN: everyN,
                Ranges: groups,
                CreateSubfolder: subFolderCheck.IsChecked == true,
                SubfolderName: baseName + "-拆分");
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "拆分 PDF",
            $"当前文档共 {totalPages} 页。拆分完成后会自动在文件资源管理器中打开结果目录。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static ExportImageOptions? ShowExportImagesDialog(
        Window owner,
        string anchorPath,
        int currentPageIndex,
        IReadOnlyList<int> selectedPages,
        int totalPages,
        double defaultDpi = 150)
    {
        ExportImageOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "导出为图片", 500, 440);

        var fmtCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        fmtCombo.Items.Add("PNG（无损）");
        fmtCombo.Items.Add("JPG（有损，体积更小）");
        fmtCombo.SelectedIndex = 0;

        var dpiVal = new TextBlock { Text = $"{(int)defaultDpi} DPI", Width = 64, VerticalAlignment = VerticalAlignment.Center };
        var dpiSlider = new Slider { Minimum = 72, Maximum = 600, Value = defaultDpi, TickFrequency = 24, IsSnapToTickEnabled = false };
        dpiSlider.ValueChanged += (_, _) => dpiVal.Text = $"{(int)Math.Round(dpiSlider.Value)} DPI";
        var dpiPanel = new DockPanel();
        DockPanel.SetDock(dpiVal, Dock.Right);
        dpiPanel.Children.Add(dpiVal);
        dpiPanel.Children.Add(dpiSlider);

        var qualVal = new TextBlock { Text = "85%", Width = 64, VerticalAlignment = VerticalAlignment.Center };
        var qualSlider = new Slider { Minimum = 0.2, Maximum = 1.0, Value = 0.85 };
        qualSlider.ValueChanged += (_, _) => qualVal.Text = $"{(int)Math.Round(qualSlider.Value * 100)}%";
        var qualPanel = new DockPanel();
        DockPanel.SetDock(qualVal, Dock.Right);
        qualPanel.Children.Add(qualVal);
        qualPanel.Children.Add(qualSlider);

        var scopeCombo = DialogHelpers.MakeScopeCombo(currentPageIndex, selectedPages.Count, totalPages);
        var grayCheck = new CheckBox { Content = "导出为灰度图片", Margin = new Thickness(0, 6, 0, 6) };
        var transCheck = new CheckBox { Content = "透明背景（仅 PNG 生效）", Margin = new Thickness(0, 0, 0, 6) };

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("图片格式", fmtCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("分辨率 DPI", dpiPanel));
        body.Children.Add(DialogHelpers.MakeLabeledRow("JPEG 质量", qualPanel));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页面范围", scopeCombo));
        body.Children.Add(grayCheck);
        body.Children.Add(transCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("选择输出目录并导出…", (_, _) =>
        {
            var folder = DialogHelpers.PickFolder(win, "选择导出图片保存目录", Path.GetDirectoryName(anchorPath));
            if (folder is null) return;
            var fmt = fmtCombo.SelectedIndex == 1 ? ExportImageFormat.Jpeg : ExportImageFormat.Png;
            result = new ExportImageOptions(
                OutputDirectory: folder,
                Dpi: Math.Round(dpiSlider.Value),
                Format: fmt,
                JpegQuality: qualSlider.Value,
                PageIndices: DialogHelpers.ResolveScope(scopeCombo, currentPageIndex, selectedPages),
                FileNamePrefix: Path.GetFileNameWithoutExtension(anchorPath),
                TransparentBackground: transCheck.IsChecked == true && fmt == ExportImageFormat.Png,
                Grayscale: grayCheck.IsChecked == true);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "导出为图片",
            "将 PDF 页面离线渲染为高清 PNG / JPG 图片。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record CompressChoice(CompressionPreset Preset, long? TargetBytes, bool KeepTextLayer, bool ExactTarget = false);

    public static CompressChoice? ShowCompressDialog(Window owner, long currentFileSize)
    {
        CompressChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "压缩 PDF", 520, 470);

        CompressionPreset[] presets =
        [
            CompressionPreset.Lossless,
            CompressionPreset.Light,
            CompressionPreset.Balanced,
            CompressionPreset.Strong,
            CompressionPreset.Extreme
        ];

        var radios = new List<(RadioButton Radio, CompressionPreset Preset)>();
        var body = new StackPanel();

        foreach (var p in presets)
        {
            var rb = new RadioButton
            {
                Content = $"{p.DisplayName()} — {p.Detail()}",
                IsChecked = p == CompressionPreset.Balanced,
                Margin = new Thickness(0, 3, 0, 6)
            };
            radios.Add((rb, p));
            body.Children.Add(rb);
        }

        var targetCheck = new CheckBox { Content = "按目标体积自动降档调整", Margin = new Thickness(0, 10, 0, 6) };
        var exactCheck = new CheckBox { Content = "精确逼近目标体积（±2% 连续二分求解）", IsChecked = true, Margin = new Thickness(24, 0, 0, 6), IsEnabled = false };
        var targetBox = DialogHelpers.MakeTextBox("2", 80);
        var unitCombo = new ComboBox { Width = 72, Margin = new Thickness(8, 0, 0, 0) };
        unitCombo.Items.Add("MB");
        unitCombo.Items.Add("KB");
        unitCombo.SelectedIndex = 0;
        var targetPanel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(24, 0, 0, 6), IsEnabled = false };
        targetPanel.Children.Add(new TextBlock { Text = "目标大小：", VerticalAlignment = VerticalAlignment.Center });
        targetPanel.Children.Add(targetBox);
        targetPanel.Children.Add(unitCombo);
        targetCheck.Checked += (_, _) => { targetPanel.IsEnabled = true; exactCheck.IsEnabled = true; };
        targetCheck.Unchecked += (_, _) => { targetPanel.IsEnabled = false; exactCheck.IsEnabled = false; };

        var keepTextCheck = new CheckBox
        {
            Content = "保留可搜索隐藏文本层（栅格化压缩后仍支持搜索与复制）",
            IsChecked = true,
            Margin = new Thickness(0, 4, 0, 4)
        };

        body.Children.Add(targetCheck);
        body.Children.Add(targetPanel);
        body.Children.Add(exactCheck);
        body.Children.Add(keepTextCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("开始压缩", (_, _) =>
        {
            var chosen = radios.First(x => x.Radio.IsChecked == true).Preset;
            long? target = null;
            if (targetCheck.IsChecked == true)
            {
                var unit = unitCombo.SelectedIndex == 0 ? "MB" : "KB";
                target = ByteSizeFormatter.ParseBytes(targetBox.Text.Trim() + unit);
                if (target is null)
                {
                    MessageBox.Show(win, "请输入有效的目标体积数值。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
            }
            result = new CompressChoice(chosen, target, keepTextCheck.IsChecked == true, targetCheck.IsChecked == true && exactCheck.IsChecked == true);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "压缩 PDF",
            $"当前文档体积：{ByteSizeFormatter.Format(currentFileSize)}。修改先暂存于编辑会话（可 Ctrl+Z 撤销）；若压缩后不小于原体积会自动保留原文件。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record AnnotationChoice(AnnotationSpec? AddSpec, bool ClearPage);

    public static AnnotationChoice? ShowAnnotationDialog(Window owner, int currentPageIndex, PageDimensionInfo pageDim, IReadOnlyList<AnnotationInfo> existing)
    {
        AnnotationChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "添加批注", 520, 480);

        var kindCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        kindCombo.Items.Add("便签（Sticky Note）");
        kindCombo.Items.Add("高亮矩形（Highlight）");
        kindCombo.Items.Add("自由文本（FreeText）");
        kindCombo.SelectedIndex = 0;

        var colorCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        string[] colorNames = ["黄色", "绿色", "蓝色", "粉色", "紫色", "橙色"];
        foreach (var cn in colorNames) colorCombo.Items.Add(cn);
        colorCombo.SelectedIndex = 0;

        var textBox = DialogHelpers.MakeTextBox("批注内容");
        var xBox = DialogHelpers.MakeTextBox("60", 80);
        var yBox = DialogHelpers.MakeTextBox(((int)Math.Max(60, pageDim.HeightPt - 120)).ToString(), 80);
        var wBox = DialogHelpers.MakeTextBox("200", 80);
        var hBox = DialogHelpers.MakeTextBox("28", 80);

        var rectRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 10) };
        rectRow.Children.Add(new TextBlock { Text = "X:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) });
        rectRow.Children.Add(xBox);
        rectRow.Children.Add(new TextBlock { Text = " Y:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 4, 0) });
        rectRow.Children.Add(yBox);
        rectRow.Children.Add(new TextBlock { Text = " 宽:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 4, 0) });
        rectRow.Children.Add(wBox);
        rectRow.Children.Add(new TextBlock { Text = " 高:", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 4, 0) });
        rectRow.Children.Add(hBox);

        var existingList = new ListBox { Height = 100, Background = Brushes.White };
        foreach (var a in existing)
        {
            existingList.Items.Add($"[{a.Subtype}] {(string.IsNullOrWhiteSpace(a.Contents) ? "(无文字)" : a.Contents)}");
        }
        if (existing.Count == 0) existingList.Items.Add("（当前页暂无批注）");

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("批注类型", kindCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("颜色", colorCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("内容", textBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("位置 (pt)", rectRow));
        body.Children.Add(new TextBlock { Text = $"当前页（第 {currentPageIndex + 1} 页）已有批注：", Margin = new Thickness(0, 8, 0, 4), Foreground = Brushes.DimGray });
        body.Children.Add(existingList);

        var clearBtn = DialogHelpers.MakeSecondaryButton("清空本页批注", (_, _) =>
        {
            result = new AnnotationChoice(null, true);
            win.DialogResult = true;
            win.Close();
        });
        clearBtn.IsEnabled = existing.Count > 0;
        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var add = DialogHelpers.MakePrimaryButton("添加批注", (_, _) =>
        {
            var kind = kindCombo.SelectedIndex switch
            {
                1 => AnnotationKind.Highlight,
                2 => AnnotationKind.FreeText,
                _ => AnnotationKind.StickyNote
            };
            var color = (AnnotationColor)Math.Clamp(colorCombo.SelectedIndex, 0, 5);
            double.TryParse(xBox.Text, out var x);
            double.TryParse(yBox.Text, out var y);
            if (!double.TryParse(wBox.Text, out var w) || w <= 0) w = 180;
            if (!double.TryParse(hBox.Text, out var h) || h <= 0) h = 28;
            result = new AnnotationChoice(new AnnotationSpec(kind, currentPageIndex, new PdfRectPt(x, y, w, h), textBox.Text, color), false);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "添加批注",
            $"作用于当前第 {currentPageIndex + 1} 页（原点左下角，页尺寸 {pageDim.PtText}），暂存于编辑会话可撤销。",
            body,
            [clearBtn, cancel, add]);
        win.ShowDialog();
        return result;
    }

    public sealed record PrintChoice(bool IsNUp, NUpOptions? NUpOptions, PrintConfiguration? SaveAsPdfConfig = null, string? SaveAsPdfPath = null);

    public static PrintChoice? ShowPrintModeDialog(Window owner, string? defaultAnchor = null)
    {
        PrintChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "打印与排版 PDF", 520, 480);

        var rbNormal = new RadioButton { Content = "普通打印（打开 Windows 系统打印对话框）", IsChecked = true, Margin = new Thickness(0, 4, 0, 8) };
        var rbNUp = new RadioButton { Content = "N 合 1 拼版后打印（省纸模式）", Margin = new Thickness(0, 4, 0, 8) };
        var rbSavePdf = new RadioButton { Content = "按排版参数另存为 PDF（页范围 / 缩放 / 纸张 / 边距 / 份数）", Margin = new Thickness(0, 4, 0, 8) };

        var colsBox = DialogHelpers.MakeTextBox("2", 60);
        var rowsBox = DialogHelpers.MakeTextBox("2", 60);
        var landCheck = new CheckBox { Content = "横向纸张", Margin = new Thickness(0, 6, 0, 4) };
        var borderCheck = new CheckBox { Content = "绘制页框", IsChecked = true, Margin = new Thickness(0, 2, 0, 4) };
        var numCheck = new CheckBox { Content = "显示原页码", Margin = new Thickness(0, 2, 0, 4) };

        var nupPanel = new StackPanel { Margin = new Thickness(24, 0, 0, 8), IsEnabled = false };
        var gridRow = new StackPanel { Orientation = Orientation.Horizontal };
        gridRow.Children.Add(new TextBlock { Text = "每行 ", VerticalAlignment = VerticalAlignment.Center });
        gridRow.Children.Add(colsBox);
        gridRow.Children.Add(new TextBlock { Text = " 页 × 每列 ", VerticalAlignment = VerticalAlignment.Center });
        gridRow.Children.Add(rowsBox);
        gridRow.Children.Add(new TextBlock { Text = " 页", VerticalAlignment = VerticalAlignment.Center });
        nupPanel.Children.Add(gridRow);
        nupPanel.Children.Add(landCheck);
        nupPanel.Children.Add(borderCheck);
        nupPanel.Children.Add(numCheck);

        var rangeBox = DialogHelpers.MakeTextBox("all", 140);
        var paperCombo = new ComboBox { Width = 120, Padding = new Thickness(6, 3, 6, 3) };
        paperCombo.Items.Add("a4"); paperCombo.Items.Add("a3"); paperCombo.Items.Add("a5"); paperCombo.Items.Add("letter"); paperCombo.Items.Add("original");
        paperCombo.SelectedIndex = 0;
        var scaleCombo = new ComboBox { Width = 130, Padding = new Thickness(6, 3, 6, 3) };
        scaleCombo.Items.Add("适合页面"); scaleCombo.Items.Add("适合宽度"); scaleCombo.Items.Add("实际大小"); scaleCombo.Items.Add("自定义 %");
        scaleCombo.SelectedIndex = 0;
        var customPctBox = DialogHelpers.MakeTextBox("100", 60);
        var marginBox = DialogHelpers.MakeTextBox("0mm", 70);
        var copiesBox = DialogHelpers.MakeTextBox("1", 60);
        var autoRotCheck = new CheckBox { Content = "自动旋转适配纸张方向", IsChecked = true, Margin = new Thickness(0, 4, 0, 2) };

        var pdfPanel = new StackPanel { Margin = new Thickness(24, 0, 0, 4), IsEnabled = false };
        pdfPanel.Children.Add(DialogHelpers.MakeLabeledRow("页范围", rangeBox, 80));
        pdfPanel.Children.Add(DialogHelpers.MakeLabeledRow("纸张", paperCombo, 80));
        var scaleRow = new StackPanel { Orientation = Orientation.Horizontal };
        scaleRow.Children.Add(scaleCombo);
        scaleRow.Children.Add(new TextBlock { Text = " 比例% ", VerticalAlignment = VerticalAlignment.Center });
        scaleRow.Children.Add(customPctBox);
        pdfPanel.Children.Add(DialogHelpers.MakeLabeledRow("缩放", scaleRow, 80));
        var mcRow = new StackPanel { Orientation = Orientation.Horizontal };
        mcRow.Children.Add(marginBox);
        mcRow.Children.Add(new TextBlock { Text = "  份数 ", VerticalAlignment = VerticalAlignment.Center });
        mcRow.Children.Add(copiesBox);
        pdfPanel.Children.Add(DialogHelpers.MakeLabeledRow("四边距", mcRow, 80));
        pdfPanel.Children.Add(autoRotCheck);

        rbNormal.Checked += (_, _) => { nupPanel.IsEnabled = false; pdfPanel.IsEnabled = false; };
        rbNUp.Checked += (_, _) => { nupPanel.IsEnabled = true; pdfPanel.IsEnabled = false; };
        rbSavePdf.Checked += (_, _) => { nupPanel.IsEnabled = false; pdfPanel.IsEnabled = true; };

        var body = new StackPanel();
        body.Children.Add(rbNormal);
        body.Children.Add(rbNUp);
        body.Children.Add(nupPanel);
        body.Children.Add(rbSavePdf);
        body.Children.Add(pdfPanel);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("继续…", (_, _) =>
        {
            if (rbNUp.IsChecked == true)
            {
                var c = int.TryParse(colsBox.Text, out var cv) ? Math.Clamp(cv, 1, 6) : 2;
                var r = int.TryParse(rowsBox.Text, out var rv) ? Math.Clamp(rv, 1, 6) : 2;
                result = new PrintChoice(true, new NUpOptions(c, r, Landscape: landCheck.IsChecked == true, DrawBorder: borderCheck.IsChecked == true, ShowPageNumbers: numCheck.IsChecked == true));
            }
            else if (rbSavePdf.IsChecked == true)
            {
                var suggested = string.IsNullOrEmpty(defaultAnchor) ? "打印排版.pdf" : Path.GetFileNameWithoutExtension(defaultAnchor) + "-打印.pdf";
                var outPath = DialogHelpers.PickSavePdf(win, "另存为排版 PDF", suggested);
                if (outPath is null) return;
                var sm = scaleCombo.SelectedIndex switch
                {
                    1 => PrintScaleMode.FitWidth,
                    2 => PrintScaleMode.Actual,
                    3 => PrintScaleMode.Custom,
                    _ => PrintScaleMode.Fit
                };
                var pct = double.TryParse(customPctBox.Text, out var pv) ? Math.Clamp(pv, 10, 400) : 100.0;
                var mPt = PdfLengthUnitExtensions.ParseToPoints(marginBox.Text.Trim(), PdfLengthUnit.Mm) ?? 0;
                var copies = int.TryParse(copiesBox.Text, out var cpv) ? Math.Clamp(cpv, 1, 99) : 1;
                var cfg = new PrintConfiguration(
                    PageRangeSpec: rangeBox.Text.Trim(),
                    ScaleMode: sm,
                    CustomScalePercent: pct,
                    PaperSpec: paperCombo.SelectedItem?.ToString() ?? "a4",
                    MarginTopPt: mPt,
                    MarginBottomPt: mPt,
                    MarginLeftPt: mPt,
                    MarginRightPt: mPt,
                    Copies: copies,
                    AutoRotate: autoRotCheck.IsChecked == true);
                result = new PrintChoice(false, null, cfg, outPath);
            }
            else
            {
                result = new PrintChoice(false, null);
            }
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "打印 / 排版另存 PDF",
            "可直接打印、先自动 N 合 1 拼版再打印，或按自定义页范围/缩放/纸张/边距另存为 PDF。",
            body,
            [cancel, go]);
        win.ShowDialog();
        return result;
    }
}
