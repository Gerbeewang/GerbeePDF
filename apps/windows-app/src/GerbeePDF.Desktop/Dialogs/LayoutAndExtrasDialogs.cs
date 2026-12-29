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
/// 页面版面（裁剪/改尺寸/N合1/小册子/海报/拆半）与扩展转换工具弹窗（提图/导出Word/导入转PDF/对比/修复/颜色/体积分析/工作流）。
/// </summary>
internal static class LayoutAndExtrasDialogs
{
    public static CropOptions? ShowCropDialog(Window owner, PageDimensionInfo curDim, int curPage, IReadOnlyList<int> selected, int total)
    {
        CropOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "裁剪页面", 500, 420);

        var xBox = DialogHelpers.MakeTextBox("20");
        var yBox = DialogHelpers.MakeTextBox("20");
        var wBox = DialogHelpers.MakeTextBox(((int)Math.Max(100, curDim.WidthPt - 40)).ToString());
        var hBox = DialogHelpers.MakeTextBox(((int)Math.Max(100, curDim.HeightPt - 40)).ToString());
        var scopeCombo = DialogHelpers.MakeScopeCombo(curPage, selected.Count, total);

        var fillFullBtn = DialogHelpers.MakeSecondaryButton("使用当前页整页尺寸", (_, _) =>
        {
            xBox.Text = "0";
            yBox.Text = "0";
            wBox.Text = Math.Round(curDim.WidthPt).ToString("0");
            hBox.Text = Math.Round(curDim.HeightPt).ToString("0");
        });
        fillFullBtn.Margin = new Thickness(0, 0, 0, 10);
        fillFullBtn.HorizontalAlignment = HorizontalAlignment.Left;

        var body = new StackPanel();
        body.Children.Add(fillFullBtn);
        body.Children.Add(DialogHelpers.MakeLabeledRow("左边距 X (pt)", xBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("下边距 Y (pt)", yBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("裁剪宽 W (pt)", wBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("裁剪高 H (pt)", hBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("作用范围", scopeCombo));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("执行裁剪", (_, _) =>
        {
            if (!double.TryParse(xBox.Text, out var x) || !double.TryParse(yBox.Text, out var y)
                || !double.TryParse(wBox.Text, out var w) || !double.TryParse(hBox.Text, out var h)
                || w <= 1 || h <= 1)
            {
                MessageBox.Show(win, "请输入有效的裁剪坐标与尺寸。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            result = new CropOptions(new PdfRectPt(x, y, w, h), DialogHelpers.ResolveScope(scopeCombo, curPage, selected));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "裁剪页面",
            $"当前页尺寸：{curDim.PtText}（{curDim.MmText}）。左下角为原点，矢量文字保持可搜索。",
            body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static ResizeOptions? ShowPageSizeDialog(Window owner)
    {
        ResizeOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "修改页面尺寸", 500, 440);

        var presetCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        (string Label, PageSizePreset Preset)[] presets =
        [
            ("A4（210 × 297 mm）", PageSizePreset.A4),
            ("A3（297 × 420 mm）", PageSizePreset.A3),
            ("A5（148 × 210 mm）", PageSizePreset.A5),
            ("Letter（8.5 × 11 in）", PageSizePreset.Letter),
            ("Legal（8.5 × 14 in）", PageSizePreset.Legal),
            ("自定义尺寸 (pt)", PageSizePreset.Custom),
        ];
        foreach (var p in presets) presetCombo.Items.Add(p.Label);
        presetCombo.SelectedIndex = 0;

        var customW = DialogHelpers.MakeTextBox("595", 80);
        var customH = DialogHelpers.MakeTextBox("842", 80);
        var customRow = new StackPanel { Orientation = Orientation.Horizontal };
        customRow.Children.Add(customW);
        customRow.Children.Add(new TextBlock { Text = " × ", VerticalAlignment = VerticalAlignment.Center });
        customRow.Children.Add(customH);
        customRow.Children.Add(new TextBlock { Text = " pt", VerticalAlignment = VerticalAlignment.Center });
        var customLabeled = DialogHelpers.MakeLabeledRow("自定义宽高", customRow);
        customLabeled.Visibility = Visibility.Collapsed;
        presetCombo.SelectionChanged += (_, _) =>
            customLabeled.Visibility = presetCombo.SelectedIndex == 5 ? Visibility.Visible : Visibility.Collapsed;

        var orientCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        orientCombo.Items.Add("保持每页原本横竖方向");
        orientCombo.Items.Add("强制纵向");
        orientCombo.Items.Add("强制横向");
        orientCombo.SelectedIndex = 0;

        var scaleCheck = new CheckBox { Content = "内容等比缩放并居中", IsChecked = true, Margin = new Thickness(0, 6, 0, 8) };
        var marginBox = DialogHelpers.MakeTextBox("0", 80);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("目标纸张", presetCombo));
        body.Children.Add(customLabeled);
        body.Children.Add(DialogHelpers.MakeLabeledRow("页面方向", orientCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页边距 (pt)", marginBox));
        body.Children.Add(scaleCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("应用尺寸", (_, _) =>
        {
            var preset = presets[Math.Clamp(presetCombo.SelectedIndex, 0, presets.Length - 1)].Preset;
            double? cw = null, ch = null;
            if (preset == PageSizePreset.Custom)
            {
                if (!double.TryParse(customW.Text, out var w) || !double.TryParse(customH.Text, out var h) || w <= 1 || h <= 1)
                {
                    MessageBox.Show(win, "请输入有效的自定义宽高。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                cw = w; ch = h;
            }
            PageOrientationOverride? ov = orientCombo.SelectedIndex switch
            {
                1 => PageOrientationOverride.Portrait,
                2 => PageOrientationOverride.Landscape,
                _ => null
            };
            var margin = double.TryParse(marginBox.Text, out var mv) ? Math.Max(0, mv) : 0;
            result = new ResizeOptions(preset, cw, ch, scaleCheck.IsChecked == true, margin, orientCombo.SelectedIndex == 0, ov);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("修改页面尺寸", "统一调整纸型尺寸，矢量内容保持清晰可搜索。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static NUpOptions? ShowNUpDialog(Window owner)
    {
        NUpOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "N 合 1 拼版", 480, 420);

        var colsBox = DialogHelpers.MakeTextBox("2", 80);
        var rowsBox = DialogHelpers.MakeTextBox("2", 80);
        var gapBox = DialogHelpers.MakeTextBox("8", 80);
        var marginBox = DialogHelpers.MakeTextBox("24", 80);
        var landCheck = new CheckBox { Content = "横向纸张（A4 横向）", Margin = new Thickness(0, 6, 0, 4) };
        var borderCheck = new CheckBox { Content = "绘制每页外框线", IsChecked = true, Margin = new Thickness(0, 2, 0, 4) };
        var numCheck = new CheckBox { Content = "在每页下方显示原页码", Margin = new Thickness(0, 2, 0, 4) };

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("每行页数", colsBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("每列页数", rowsBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("页间距 (pt)", gapBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("外边距 (pt)", marginBox));
        body.Children.Add(landCheck);
        body.Children.Add(borderCheck);
        body.Children.Add(numCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("生成 N 合 1 PDF", (_, _) =>
        {
            var c = int.TryParse(colsBox.Text, out var cv) ? Math.Clamp(cv, 1, 8) : 2;
            var r = int.TryParse(rowsBox.Text, out var rv) ? Math.Clamp(rv, 1, 8) : 2;
            var g = double.TryParse(gapBox.Text, out var gv) ? Math.Max(0, gv) : 8;
            var m = double.TryParse(marginBox.Text, out var mv) ? Math.Max(0, mv) : 24;
            result = new NUpOptions(c, r, Landscape: landCheck.IsChecked == true, Gap: g, Margin: m,
                DrawBorder: borderCheck.IsChecked == true, ShowPageNumbers: numCheck.IsChecked == true);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("N 合 1（每张纸多页）", "将多页等比缩排在一张纸上（如 2×2 = 4 页/张）。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static BookletOptions? ShowBookletDialog(Window owner, int totalPages)
    {
        BookletOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "生成小册子", 460, 340);

        var landCheck = new CheckBox { Content = "A4 横向（对折成 A5 小册子，推荐）", IsChecked = true, Margin = new Thickness(0, 4, 0, 8) };
        var gapBox = DialogHelpers.MakeTextBox("0", 80);
        var marginBox = DialogHelpers.MakeTextBox("0", 80);
        var borderCheck = new CheckBox { Content = "绘制页框线", Margin = new Thickness(0, 6, 0, 4) };

        var body = new StackPanel();
        body.Children.Add(landCheck);
        body.Children.Add(DialogHelpers.MakeLabeledRow("中缝间距 (pt)", gapBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("外边距 (pt)", marginBox));
        body.Children.Add(borderCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("生成小册子", (_, _) =>
        {
            var g = double.TryParse(gapBox.Text, out var gv) ? Math.Max(0, gv) : 0;
            var m = double.TryParse(marginBox.Text, out var mv) ? Math.Max(0, mv) : 0;
            result = new BookletOptions(Landscape: landCheck.IsChecked == true, Gap: g, Margin: m, DrawBorder: borderCheck.IsChecked == true);
            win.DialogResult = true;
            win.Close();
        });

        var padded = ((totalPages + 3) / 4) * 4;
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "小册子（骑马钉对折装订）",
            $"当前 {totalPages} 页将自动补足到 {padded} 页（{padded / 4} 张纸双面打印后对折）。",
            body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record PosterDialogResult(PosterOptions Options, IReadOnlyList<int>? PageIndices);

    public static PosterDialogResult? ShowPosterDialog(Window owner, int curPage, IReadOnlyList<int> selected, int total)
    {
        PosterDialogResult? result = null;
        var win = DialogHelpers.CreateDialog(owner, "海报分块", 500, 430);

        var scaleLabel = new TextBlock { Text = "2.0×", Width = 48, VerticalAlignment = VerticalAlignment.Center };
        var scaleSlider = new Slider { Minimum = 1.2, Maximum = 4.0, Value = 2.0 };
        scaleSlider.ValueChanged += (_, _) => scaleLabel.Text = $"{scaleSlider.Value:F1}×";
        var scalePanel = new DockPanel();
        DockPanel.SetDock(scaleLabel, Dock.Right);
        scalePanel.Children.Add(scaleLabel);
        scalePanel.Children.Add(scaleSlider);

        var manualCheck = new CheckBox { Content = "手动指定列数 × 行数", Margin = new Thickness(0, 6, 0, 6) };
        var colsBox = DialogHelpers.MakeTextBox("2", 65);
        var rowsBox = DialogHelpers.MakeTextBox("2", 65);
        var manualRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(24, 0, 0, 8), IsEnabled = false };
        manualRow.Children.Add(new TextBlock { Text = "列 ", VerticalAlignment = VerticalAlignment.Center });
        manualRow.Children.Add(colsBox);
        manualRow.Children.Add(new TextBlock { Text = " × 行 ", VerticalAlignment = VerticalAlignment.Center });
        manualRow.Children.Add(rowsBox);
        manualCheck.Checked += (_, _) => manualRow.IsEnabled = true;
        manualCheck.Unchecked += (_, _) => manualRow.IsEnabled = false;

        var overlapBox = DialogHelpers.MakeTextBox("0", 80);
        var borderCheck = new CheckBox { Content = "绘制裁剪拼接边框", IsChecked = true, Margin = new Thickness(0, 4, 0, 8) };
        var scopeCombo = DialogHelpers.MakeScopeCombo(curPage, selected.Count, total);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("放大倍数", scalePanel));
        body.Children.Add(manualCheck);
        body.Children.Add(manualRow);
        body.Children.Add(DialogHelpers.MakeLabeledRow("重叠区 (pt)", overlapBox));
        body.Children.Add(borderCheck);
        body.Children.Add(DialogHelpers.MakeLabeledRow("作用范围", scopeCombo));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("生成海报分块", (_, _) =>
        {
            int? cols = null, rows = null;
            if (manualCheck.IsChecked == true)
            {
                cols = int.TryParse(colsBox.Text, out var cv) ? Math.Clamp(cv, 1, 10) : 2;
                rows = int.TryParse(rowsBox.Text, out var rv) ? Math.Clamp(rv, 1, 10) : 2;
            }
            var ov = double.TryParse(overlapBox.Text, out var o) ? Math.Max(0, o) : 0;
            result = new PosterDialogResult(
                new PosterOptions(Math.Round(scaleSlider.Value, 1), cols, rows, null, null, ov, borderCheck.IsChecked == true),
                DialogHelpers.ResolveScope(scopeCombo, curPage, selected));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("海报分块", "将大页面放大并切分为可拼接打印的多张纸。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static bool? ShowHalveDialog(Window owner)
    {
        bool? vertical = null;
        var win = DialogHelpers.CreateDialog(owner, "一页拆两半", 440, 280);

        var rbVert = new RadioButton { Content = "左右对半切（竖切，适合双页扫描对开图）", IsChecked = true, Margin = new Thickness(0, 6, 0, 10) };
        var rbHoriz = new RadioButton { Content = "上下对半切（横切，先上半页后下半页）", Margin = new Thickness(0, 0, 0, 6) };
        var body = new StackPanel();
        body.Children.Add(rbVert);
        body.Children.Add(rbHoriz);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("拆分为两页/原页", (_, _) =>
        {
            vertical = rbVert.IsChecked == true;
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("一页拆两半", "每页拆成两页输出，矢量文字保留可搜索。", body, [cancel, go]);
        win.ShowDialog();
        return vertical;
    }

    public sealed record ExtractEmbeddedChoice(EmbeddedImageExtractOptions Options, string OutputDirectory);

    public static ExtractEmbeddedChoice? ShowExtractEmbeddedImagesDialog(Window owner, string anchorPath)
    {
        ExtractEmbeddedChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "提取内嵌图片", 500, 410);

        var fmtCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        fmtCombo.Items.Add("原样导出（保留 JPEG 等原始流）");
        fmtCombo.Items.Add("PNG（无损）");
        fmtCombo.Items.Add("JPG（体积更小）");
        fmtCombo.Items.Add("TIFF（印刷无损）");
        fmtCombo.SelectedIndex = 0;
        var minBox = DialogHelpers.MakeTextBox("16", 80);
        var dedupCheck = new CheckBox { Content = "自动去除重复图片（按内容哈希，记录全部页码）", IsChecked = true, Margin = new Thickness(0, 8, 0, 4) };
        var alphaCheck = new CheckBox { Content = "保留透明通道（PNG / TIFF）", IsChecked = true, Margin = new Thickness(0, 2, 0, 4) };
        var skipUnusedCheck = new CheckBox { Content = "跳过未被页面 /Do 引用的冗余图片对象", IsChecked = false, Margin = new Thickness(0, 2, 0, 4) };

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("输出格式", fmtCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("最小像素边长", minBox));
        body.Children.Add(dedupCheck);
        body.Children.Add(alphaCheck);
        body.Children.Add(skipUnusedCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("选择输出目录并提取…", (_, _) =>
        {
            var folder = DialogHelpers.PickFolder(win, "选择提取图片保存目录", Path.GetDirectoryName(anchorPath));
            if (folder is null) return;
            var fmt = fmtCombo.SelectedIndex switch
            {
                1 => EmbeddedImageOutputFormat.Png,
                2 => EmbeddedImageOutputFormat.Jpeg,
                3 => EmbeddedImageOutputFormat.Tiff,
                _ => EmbeddedImageOutputFormat.Original
            };
            var minPx = int.TryParse(minBox.Text, out var m) ? Math.Max(1, m) : 16;
            result = new ExtractEmbeddedChoice(
                new EmbeddedImageExtractOptions(
                    Format: fmt,
                    JpegQuality: 0.9,
                    MinPixelSize: minPx,
                    Deduplicate: dedupCheck.IsChecked == true,
                    SkipUnreferenced: skipUnusedCheck.IsChecked == true,
                    PreserveAlpha: alphaCheck.IsChecked == true),
                folder);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "提取内嵌图片",
            "支持原样导出 JPEG、PNG/JPG/TIFF 重编码、透明通道保留、去重并跳过未引用对象。",
            body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record WordExportChoice(WordExportStrategy Strategy, string OutputPath);

    public static WordExportChoice? ShowExportWordDialog(Window owner, string anchorPath)
    {
        WordExportChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "导出 Word", 500, 340);

        var lo = PdfExtrasService.FindLibreOfficeExecutable();
        var rbEditable = new RadioButton { Content = "可编辑 RTF（内置离线，Word / WPS 直接编辑）", IsChecked = true, Margin = new Thickness(0, 6, 0, 10) };
        var rbLayout = new RadioButton
        {
            Content = lo is not null
                ? "保版面 DOCX（已检测到本机 LibreOffice）"
                : "保版面 DOCX（需本机安装免费可选扩展 LibreOffice）",
            Margin = new Thickness(0, 0, 0, 8)
        };

        var body = new StackPanel();
        body.Children.Add(rbEditable);
        body.Children.Add(rbLayout);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("选择输出并导出…", (_, _) =>
        {
            var isLayout = rbLayout.IsChecked == true;
            var ext = isLayout ? "docx" : "rtf";
            var dlg = new SaveFileDialog
            {
                Title = "导出为 Word 文档",
                Filter = isLayout ? "Word 文档 (*.docx)|*.docx" : "富文本文档 (*.rtf)|*.rtf",
                DefaultExt = "." + ext,
                FileName = Path.GetFileNameWithoutExtension(anchorPath) + "." + ext,
                InitialDirectory = Path.GetDirectoryName(anchorPath) ?? ""
            };
            if (dlg.ShowDialog(win) != true) return;
            result = new WordExportChoice(isLayout ? WordExportStrategy.LayoutPreserving : WordExportStrategy.Editable, dlg.FileName);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("导出为 Word", "提取文档文字与段落导出为 Word 可编辑格式。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public sealed record ImportChoice(string InputPath, ImportDocumentOptions Options);

    public static ImportChoice? ShowImportDocumentDialog(Window owner)
    {
        ImportChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "导入文档并转为 PDF", 520, 400);

        string? pickedFile = null;
        var fileLabel = new TextBlock { Text = "尚未选择文件", Foreground = Brushes.DimGray, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        var pickBtn = DialogHelpers.MakeSecondaryButton("选择文件…", (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Title = "选择要转为 PDF 的文档",
                Filter = "支持导入的文档 (*.doc;*.docx;*.odt;*.rtf;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.svg;*.md;*.markdown;*.txt;*.html;*.htm)|*.doc;*.docx;*.odt;*.rtf;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.svg;*.md;*.markdown;*.txt;*.html;*.htm|所有文件 (*.*)|*.*"
            };
            if (dlg.ShowDialog(win) == true)
            {
                pickedFile = dlg.FileName;
                fileLabel.Text = Path.GetFileName(pickedFile);
            }
        });
        pickBtn.Margin = new Thickness(0, 0, 10, 0);
        var fileRow = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        DockPanel.SetDock(pickBtn, Dock.Left);
        fileRow.Children.Add(pickBtn);
        fileRow.Children.Add(fileLabel);

        var landCheck = new CheckBox { Content = "横向纸张", Margin = new Thickness(0, 4, 0, 6) };
        var marginBox = DialogHelpers.MakeTextBox("56", 80);
        var fontBox = DialogHelpers.MakeTextBox("14", 80);
        var pageNumCheck = new CheckBox { Content = "在页脚显示页码", IsChecked = true, Margin = new Thickness(0, 6, 0, 4) };

        var body = new StackPanel();
        body.Children.Add(fileRow);
        body.Children.Add(DialogHelpers.MakeLabeledRow("页边距 (pt)", marginBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("正文字号 (pt)", fontBox));
        body.Children.Add(landCheck);
        body.Children.Add(pageNumCheck);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("转换并打开", (_, _) =>
        {
            if (string.IsNullOrEmpty(pickedFile))
            {
                MessageBox.Show(win, "请先选择要导入的文档。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var m = double.TryParse(marginBox.Text, out var mv) ? Math.Max(12, mv) : 56;
            var f = double.TryParse(fontBox.Text, out var fv) ? Math.Max(6, fv) : 14;
            result = new ImportChoice(pickedFile, new ImportDocumentOptions(Landscape: landCheck.IsChecked == true, Margin: m, FontSize: f, ShowPageNumbers: pageNumCheck.IsChecked == true));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "导入文档并转为 PDF",
            "支持 Word (.doc/.docx/.odt)、PPT (.ppt/.pptx)、Excel (.xls/.xlsx/.csv)、SVG、Markdown、HTML、RTF 与纯文本（复杂 Office 文档自动检测本机 LibreOffice）。",
            body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static void ShowCompareDialog(Window owner, string leftPath, string? leftPassword)
    {
        var win = DialogHelpers.CreateDialog(owner, "对比两个 PDF", 620, 500, resizable: true);
        string? rightPath = null;

        var rightLabel = new TextBlock { Text = "尚未选择对比文件", Foreground = Brushes.DimGray, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        var pickBtn = DialogHelpers.MakeSecondaryButton("选择对比文件…", (_, _) =>
        {
            var dlg = new OpenFileDialog { Title = "选择另一份 PDF 进行对比", Filter = "PDF 文件 (*.pdf)|*.pdf" };
            if (dlg.ShowDialog(win) == true)
            {
                rightPath = dlg.FileName;
                rightLabel.Text = Path.GetFileName(rightPath);
            }
        });
        pickBtn.Margin = new Thickness(0, 0, 10, 0);
        var topRow = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
        DockPanel.SetDock(pickBtn, Dock.Left);
        topRow.Children.Add(pickBtn);
        topRow.Children.Add(rightLabel);

        var thLabel = new TextBlock { Text = "1.0%", Width = 52, VerticalAlignment = VerticalAlignment.Center };
        var thSlider = new Slider { Minimum = 0.001, Maximum = 0.10, Value = 0.01 };
        thSlider.ValueChanged += (_, _) => thLabel.Text = $"{thSlider.Value * 100:F1}%";
        var thPanel = new DockPanel();
        DockPanel.SetDock(thLabel, Dock.Right);
        thPanel.Children.Add(thLabel);
        thPanel.Children.Add(thSlider);

        var summaryText = new TextBlock { FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 10, 0, 6) };
        var resultList = new ListBox { Height = 210, Background = Brushes.White };

        var body = new StackPanel();
        body.Children.Add(topRow);
        body.Children.Add(DialogHelpers.MakeLabeledRow("像素差异阈值", thPanel));
        body.Children.Add(summaryText);
        body.Children.Add(resultList);

        var closeBtn = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var runBtn = DialogHelpers.MakePrimaryButton("开始对比", async (_, _) =>
        {
            if (string.IsNullOrEmpty(rightPath))
            {
                MessageBox.Show(win, "请先选择对比文件。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            summaryText.Text = "正在逐页渲染与对比…";
            resultList.Items.Clear();
            var th = thSlider.Value;
            try
            {
                var r = await Task.Run(() => PdfExtrasService.Compare(leftPath, rightPath, 72, th, leftPassword, null));
                summaryText.Text = $"共 {r.TotalPages} 页（左 {r.LeftPageCount} 页 / 右 {r.RightPageCount} 页）：一致 {r.IdenticalPages} 页，有差异 {r.ChangedPages} 页";
                if (r.Differences.Count == 0)
                {
                    resultList.Items.Add("所有页面图像与文本完全一致。");
                }
                else
                {
                    foreach (var d in r.Differences)
                    {
                        resultList.Items.Add($"第 {d.PageIndex + 1} 页  |  {d.Status}（像素差 {d.PercentText}）  |  {d.TextSummary}");
                    }
                }
            }
            catch (Exception ex)
            {
                summaryText.Text = $"对比失败：{ex.Message}";
            }
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "对比两个 PDF",
            $"基准文档：{Path.GetFileName(leftPath)}",
            body, [closeBtn, runBtn]);
        win.ShowDialog();
    }

    public sealed record RepairChoice(string InputPath, string OutputPath, bool OpenAfterRepair);

    public static RepairChoice? ShowRepairDialog(Window owner, string? currentPath)
    {
        RepairChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "修复 PDF", 480, 300);

        var body = new StackPanel();
        body.Children.Add(new TextBlock
        {
            Text = "修复策略：优先重写文档结构；若文件无法常规打开，自动扫描对象并重建经典 xref 交叉引用表或走 PDFium 容错恢复。",
            TextWrapping = TextWrapping.Wrap,
            Foreground = Brushes.DimGray
        });

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var pickBroken = DialogHelpers.MakeSecondaryButton("选择损坏文件…", (_, _) =>
        {
            var dlg = new OpenFileDialog { Title = "选择需要修复的 PDF 文件", Filter = "PDF 文件 (*.pdf)|*.pdf|所有文件 (*.*)|*.*" };
            if (dlg.ShowDialog(win) != true) return;
            var outPath = DialogHelpers.PickSavePdf(win, "保存修复后的 PDF", Path.GetFileNameWithoutExtension(dlg.FileName) + "-修复.pdf", Path.GetDirectoryName(dlg.FileName));
            if (outPath is null) return;
            result = new RepairChoice(dlg.FileName, outPath, true);
            win.DialogResult = true;
            win.Close();
        });
        var fixCurrent = DialogHelpers.MakePrimaryButton("修复当前文档", (_, _) =>
        {
            if (string.IsNullOrEmpty(currentPath)) return;
            var outPath = DialogHelpers.PickSavePdf(win, "保存修复后的 PDF", Path.GetFileNameWithoutExtension(currentPath) + "-修复.pdf", Path.GetDirectoryName(currentPath));
            if (outPath is null) return;
            result = new RepairChoice(currentPath, outPath, true);
            win.DialogResult = true;
            win.Close();
        });
        fixCurrent.IsEnabled = !string.IsNullOrEmpty(currentPath);

        win.Content = DialogHelpers.CreatePinnedDialogLayout("修复 PDF", "尝试抢救损坏或结构异常的 PDF 文档。", body, [cancel, pickBroken, fixCurrent]);
        win.ShowDialog();
        return result;
    }

    public static ColorConvertOptions? ShowColorDialog(Window owner)
    {
        ColorConvertOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "颜色与色域转换", 500, 440);

        var modeCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        modeCombo.Items.Add("转为灰度");
        modeCombo.Items.Add("反色（负片）");
        modeCombo.Items.Add("调整色彩（亮度/对比度/饱和度）");
        modeCombo.Items.Add("转换为 CMYK 印刷色域");
        modeCombo.SelectedIndex = 0;

        var brightBox = DialogHelpers.MakeTextBox("0", 80);
        var contrastBox = DialogHelpers.MakeTextBox("1.0", 80);
        var satBox = DialogHelpers.MakeTextBox("1.0", 80);
        var dpiBox = DialogHelpers.MakeTextBox("150", 80);

        var adjustPanel = new StackPanel { Visibility = Visibility.Collapsed };
        adjustPanel.Children.Add(DialogHelpers.MakeLabeledRow("亮度 (-1~1)", brightBox));
        adjustPanel.Children.Add(DialogHelpers.MakeLabeledRow("对比度 (0.25~4)", contrastBox));
        adjustPanel.Children.Add(DialogHelpers.MakeLabeledRow("饱和度 (0~4)", satBox));

        modeCombo.SelectionChanged += (_, _) =>
            adjustPanel.Visibility = modeCombo.SelectedIndex == 2 ? Visibility.Visible : Visibility.Collapsed;

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("转换模式", modeCombo));
        body.Children.Add(adjustPanel);
        body.Children.Add(DialogHelpers.MakeLabeledRow("输出 DPI", dpiBox));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("开始转换", (_, _) =>
        {
            var mode = (ColorConvertMode)Math.Clamp(modeCombo.SelectedIndex, 0, 3);
            double.TryParse(brightBox.Text, out var b);
            if (!double.TryParse(contrastBox.Text, out var c)) c = 1.0;
            if (!double.TryParse(satBox.Text, out var s)) s = 1.0;
            if (!double.TryParse(dpiBox.Text, out var dpi)) dpi = 150;
            result = new ColorConvertOptions(mode, b, c, s, Math.Clamp(dpi, 36, 600));
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "颜色与色域转换",
            "色彩转换会逐页栅格化；暂存于会话支持撤销，如需可搜索文字可随后运行离线 OCR。",
            body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    public static void ShowAnalyzeElementsDialog(Window owner, string pdfPath)
    {
        var items = PdfEnhancementService.AnalyzeElements(pdfPath);
        var total = new FileInfo(pdfPath).Length;
        var lines = items.Select(x => $"{x.Kind,-6}  {ByteSizeFormatter.Format(x.Bytes),10}   {x.Name}");
        var content = items.Count == 0
            ? "未解析到常规 PDF 对象。"
            : $"文件总大小：{ByteSizeFormatter.Format(total)}（以下展示体积最大的前 {items.Count} 个对象）\n"
              + new string('─', 64) + "\n"
              + string.Join("\n", lines);
        MoreAndEnhancementDialogs.ShowTextOutputDialog(owner, "元素体积分析", Path.GetFileName(pdfPath), content);
    }

    public sealed record WorkflowDialogChoice(List<WorkflowStep> Steps, string? ExportDirectoryIfNeeded);

    public static WorkflowDialogChoice? ShowWorkflowDialog(Window owner, string anchorPath)
    {
        WorkflowDialogChoice? result = null;
        var win = DialogHelpers.CreateDialog(owner, "批量工作流", 640, 520, resizable: true);
        var steps = new ObservableCollection<WorkflowStep>();

        var listBox = new ListBox { Height = 200, Background = Brushes.White };
        void Refresh()
        {
            listBox.Items.Clear();
            for (var i = 0; i < steps.Count; i++) listBox.Items.Add($"{i + 1}. {steps[i].DisplayTitle}");
        }

        var wmBox = DialogHelpers.MakeTextBox("内部资料", 140);
        var addWrap = new WrapPanel { Margin = new Thickness(0, 10, 0, 8) };
        void AddQuick(string label, Func<WorkflowStep> factory)
        {
            var b = DialogHelpers.MakeSecondaryButton("+ " + label, (_, _) => { steps.Add(factory()); Refresh(); });
            b.Margin = new Thickness(0, 0, 6, 6);
            b.Padding = new Thickness(10, 5, 10, 5);
            addWrap.Children.Add(b);
        }

        AddQuick("压缩(均衡)", () => new WorkflowStep(WorkflowStepKind.Compress, CompressPreset: CompressionPreset.Balanced));
        AddQuick("水印", () => new WorkflowStep(WorkflowStepKind.Watermark, WatermarkText: string.IsNullOrWhiteSpace(wmBox.Text) ? "机密" : wmBox.Text.Trim()));
        AddQuick("页眉页脚", () => new WorkflowStep(WorkflowStepKind.HeaderFooter));
        AddQuick("设置属性", () => new WorkflowStep(WorkflowStepKind.SetMetadata, MetaTitle: Path.GetFileNameWithoutExtension(anchorPath)));
        AddQuick("转为灰度", () => new WorkflowStep(WorkflowStepKind.Grayscale));
        AddQuick("反色", () => new WorkflowStep(WorkflowStepKind.Invert));
        AddQuick("拍平", () => new WorkflowStep(WorkflowStepKind.Flatten));
        AddQuick("离线 OCR", () => new WorkflowStep(WorkflowStepKind.Ocr));
        AddQuick("导出图片", () => new WorkflowStep(WorkflowStepKind.ExportImages));
        AddQuick("导出 Word", () => new WorkflowStep(WorkflowStepKind.ExportWordEditable));

        var orderBar = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 8) };
        var up = DialogHelpers.MakeSecondaryButton("上移", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i > 0) { steps.Move(i, i - 1); Refresh(); listBox.SelectedIndex = i - 1; }
        });
        up.Margin = new Thickness(0, 0, 8, 0);
        var down = DialogHelpers.MakeSecondaryButton("下移", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i >= 0 && i < steps.Count - 1) { steps.Move(i, i + 1); Refresh(); listBox.SelectedIndex = i + 1; }
        });
        down.Margin = new Thickness(0, 0, 8, 0);
        var del = DialogHelpers.MakeSecondaryButton("删除步骤", (_, _) =>
        {
            var i = listBox.SelectedIndex;
            if (i >= 0 && i < steps.Count) { steps.RemoveAt(i); Refresh(); }
        });
        del.Margin = new Thickness(0, 0, 14, 0);
        orderBar.Children.Add(up);
        orderBar.Children.Add(down);
        orderBar.Children.Add(del);
        orderBar.Children.Add(new TextBlock { Text = "水印预设字：", VerticalAlignment = VerticalAlignment.Center });
        orderBar.Children.Add(wmBox);

        var body = new StackPanel();
        body.Children.Add(listBox);
        body.Children.Add(orderBar);
        body.Children.Add(new TextBlock { Text = "点击添加处理步骤：", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 4, 0, 4) });
        body.Children.Add(addWrap);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var run = DialogHelpers.MakePrimaryButton("运行工作流", (_, _) =>
        {
            if (steps.Count == 0)
            {
                MessageBox.Show(win, "请至少添加一个工作流步骤。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var hasSideExport = steps.Any(s => s.Kind is WorkflowStepKind.ExportImages or WorkflowStepKind.ExportWordEditable);
            string? dir = null;
            if (hasSideExport)
            {
                dir = DialogHelpers.PickFolder(win, "工作流含图片/Word 导出步骤，请选择输出目录", Path.GetDirectoryName(anchorPath));
                if (dir is null) return;
            }
            result = new WorkflowDialogChoice(steps.ToList(), dir);
            win.DialogResult = true;
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "批量工作流",
            "纯 PDF 步骤将暂存于当前编辑会话（支持 Ctrl+Z 撤销）；含导出图片/Word 步骤时可自选输出目录。",
            body, [cancel, run]);
        win.ShowDialog();
        return result;
    }
}
