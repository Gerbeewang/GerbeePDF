// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GerbeePDF.Core;
using GerbeePDF.Ocr;
using Microsoft.Win32;
using Wpf.Ui.Appearance;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// v1.0 路线图全部新增 Windows WPF 对话框（#1/#2/#3/#4/#5/#7/#8/#10/#11/#12/#13/#14/#15/#16/#18/#20）。
/// 复用 DialogHelpers 统一视觉规范，保持零额外第三方依赖。
/// </summary>
internal static partial class V1FeatureDialogs
{
    private static string? PickOpenPdf(Window owner, string title = "选择 PDF 文件")
    {
        var d = new OpenFileDialog { Title = title, Filter = "PDF 文件 (*.pdf)|*.pdf|所有文件 (*.*)|*.*" };
        return d.ShowDialog(owner) == true ? d.FileName : null;
    }

    private static string[] PickOpenPdfs(Window owner, string title = "选择多个 PDF 文件")
    {
        var d = new OpenFileDialog { Title = title, Multiselect = true, Filter = "PDF 文件 (*.pdf)|*.pdf|所有文件 (*.*)|*.*" };
        return d.ShowDialog(owner) == true ? d.FileNames : [];
    }

    private static string? PickOpenImage(Window owner, string title = "选择章图 / 图片")
    {
        var d = new OpenFileDialog { Title = title, Filter = "图片 (*.png;*.jpg;*.jpeg;*.bmp;*.tif;*.tiff)|*.png;*.jpg;*.jpeg;*.bmp;*.tif;*.tiff|所有文件 (*.*)|*.*" };
        return d.ShowDialog(owner) == true ? d.FileName : null;
    }

    // MARK: - #4 奇偶页交错合并
    public static void ShowInterleaveDialog(Window owner, string? currentPdfPath = null, string? currentPassword = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "奇偶页交错合并（单面打印）", 560, 480, resizable: true);
        var singleMode = new CheckBox { Content = "单文件先拆奇偶再交错", Margin = new Thickness(0, 0, 0, 10) };
        var oddBox = DialogHelpers.MakeTextBox(currentPdfPath ?? "");
        var evenBox = DialogHelpers.MakeTextBox();
        var oddPwd = new PasswordBox { Padding = new Thickness(6, 4, 6, 4) };
        var evenPwd = new PasswordBox { Padding = new Thickness(6, 4, 6, 4) };
        if (!string.IsNullOrEmpty(currentPassword)) oddPwd.Password = currentPassword;

        var flipCheck = new CheckBox { Content = "偶数页（背面）翻转 180°", Margin = new Thickness(0, 6, 0, 4) };
        var unevenCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        unevenCombo.Items.Add("补空白页（推荐）");
        unevenCombo.Items.Add("截断多余页");
        unevenCombo.Items.Add("页数不等时报错");
        unevenCombo.SelectedIndex = 0;

        var oddRow = new Grid();
        oddRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        oddRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        oddRow.Children.Add(oddBox);
        var pickOdd = DialogHelpers.MakeSecondaryButton("浏览…", (_, _) => { if (PickOpenPdf(win, "选择奇数页 PDF") is { } f) oddBox.Text = f; });
        pickOdd.Margin = new Thickness(6, 0, 0, 0);
        Grid.SetColumn(pickOdd, 1); oddRow.Children.Add(pickOdd);

        var evenRow = new Grid();
        evenRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        evenRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        evenRow.Children.Add(evenBox);
        var pickEven = DialogHelpers.MakeSecondaryButton("浏览…", (_, _) => { if (PickOpenPdf(win, "选择偶数页 PDF") is { } f) evenBox.Text = f; });
        pickEven.Margin = new Thickness(6, 0, 0, 0);
        Grid.SetColumn(pickEven, 1); evenRow.Children.Add(pickEven);

        var evenPanel = new StackPanel();
        evenPanel.Children.Add(DialogHelpers.MakeLabeledRow("偶数页（背面）", evenRow));
        evenPanel.Children.Add(DialogHelpers.MakeLabeledRow("偶数页密码", evenPwd));
        singleMode.Checked += (_, _) => evenPanel.Visibility = Visibility.Collapsed;
        singleMode.Unchecked += (_, _) => evenPanel.Visibility = Visibility.Visible;

        var body = new StackPanel();
        body.Children.Add(singleMode);
        body.Children.Add(DialogHelpers.MakeLabeledRow("奇数页 / 单文件", oddRow));
        body.Children.Add(DialogHelpers.MakeLabeledRow("打开密码", oddPwd));
        body.Children.Add(evenPanel);
        body.Children.Add(flipCheck);
        body.Children.Add(DialogHelpers.MakeLabeledRow("页数不等策略", unevenCombo));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("开始交错合并", (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(oddBox.Text) || !File.Exists(oddBox.Text))
            {
                MessageBox.Show(win, "请选择有效的奇数页/单文件 PDF。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var outPath = DialogHelpers.PickSavePdf(win, "保存交错合并结果", Path.GetFileNameWithoutExtension(oddBox.Text) + "-交错合并.pdf", Path.GetDirectoryName(oddBox.Text));
            if (outPath is null) return;
            var policy = unevenCombo.SelectedIndex == 1 ? UnevenPagePolicy.Truncate : (unevenCombo.SelectedIndex == 2 ? UnevenPagePolicy.Error : UnevenPagePolicy.PadBlank);
            var opt = new InterleaveOptions(flipCheck.IsChecked == true, policy);
            try
            {
                var res = singleMode.IsChecked == true
                    ? PdfInterleaveService.InterleaveSingle(oddBox.Text, outPath, opt, null, null, oddPwd.Password)
                    : PdfInterleaveService.Interleave(oddBox.Text, evenBox.Text, outPath, opt, oddPwd.Password, evenPwd.Password);
                var warn = res.SizeWarnings.Count > 0 ? "\n\n注意：\n" + string.Join("\n", res.SizeWarnings.Take(5)) : "";
                MessageBox.Show(win, $"交错合并完成：共 {res.TotalPages} 页（补白 {res.BlankPagesAdded} 页）。{warn}", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
                DialogHelpers.RevealInExplorer(outPath);
                win.Close();
            }
            catch (Exception ex) { MessageBox.Show(win, ex.Message, "交错合并失败", MessageBoxButton.OK, MessageBoxImage.Error); }
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout("奇偶页交错合并", "适配单面打印机手动翻面：奇1→偶1→奇2→偶2…，支持背面 180° 翻转与页数不等处理。", body, [cancel, go]);
        win.ShowDialog();
    }

    // MARK: - #7 出血位与裁切线
    public static BleedOptions? ShowBleedDialog(Window owner)
    {
        BleedOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "出血位与裁切线", 520, 480);
        var bleedBox = DialogHelpers.MakeTextBox("3", 80);
        var markAreaBox = DialogHelpers.MakeTextBox("5", 80);
        var modeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        modeCombo.Items.Add("扩出血 + 标记"); modeCombo.Items.Add("仅加标记（不扩出血）"); modeCombo.SelectedIndex = 0;
        var fillCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        fillCombo.Items.Add("边缘延展"); fillCombo.Items.Add("放大裁切"); fillCombo.Items.Add("留白"); fillCombo.SelectedIndex = 0;

        var cropCk = new CheckBox { Content = "裁切线", IsChecked = true, Margin = new Thickness(0, 0, 12, 0) };
        var foldCk = new CheckBox { Content = "折线", Margin = new Thickness(0, 0, 12, 0) };
        var regCk = new CheckBox { Content = "套准十字", IsChecked = true, Margin = new Thickness(0, 0, 12, 0) };
        var colorCk = new CheckBox { Content = "色标条", Margin = new Thickness(0, 0, 12, 0) };
        var infoCk = new CheckBox { Content = "页面信息" };
        var marksRow = new WrapPanel { Margin = new Thickness(0, 6, 0, 6) };
        marksRow.Children.Add(cropCk); marksRow.Children.Add(foldCk); marksRow.Children.Add(regCk); marksRow.Children.Add(colorCk); marksRow.Children.Add(infoCk);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("出血宽度 (mm)", bleedBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("标记区留白 (mm)", markAreaBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("处理模式", modeCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("出血填充方式", fillCombo));
        body.Children.Add(new TextBlock { Text = "印前标记：", Margin = new Thickness(0, 6, 0, 2), FontWeight = FontWeights.SemiBold });
        body.Children.Add(marksRow);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("生成出血 PDF", (_, _) =>
        {
            double.TryParse(bleedBox.Text, out var bMm);
            double.TryParse(markAreaBox.Text, out var mMm);
            var marks = PrepressMarkFlags.None;
            if (cropCk.IsChecked == true) marks |= PrepressMarkFlags.Crop;
            if (foldCk.IsChecked == true) marks |= PrepressMarkFlags.Fold;
            if (regCk.IsChecked == true) marks |= PrepressMarkFlags.Register;
            if (colorCk.IsChecked == true) marks |= PrepressMarkFlags.ColorBar;
            if (infoCk.IsChecked == true) marks |= PrepressMarkFlags.Info;
            var fill = fillCombo.SelectedIndex == 1 ? BleedFillMode.ScaleOverflow : (fillCombo.SelectedIndex == 2 ? BleedFillMode.White : BleedFillMode.EdgeExtend);
            result = new BleedOptions(bMm * PdfLengthUnitExtensions.PointsPerMm,
                modeCombo.SelectedIndex == 1 ? BleedMode.MarksOnly : BleedMode.Extend,
                fill, marks, mMm * PdfLengthUnitExtensions.PointsPerMm);
            win.DialogResult = true; win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("出血位与裁切线", "输出自动写入 TrimBox / BleedBox，成品区内容保持矢量不变。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    // MARK: - #5 文字转曲
    public static OutlineOptions? ShowOutlineDialog(Window owner, int curPage, IReadOnlyList<int> selected, int total)
    {
        OutlineOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "文字转曲（Create Outlines）", 520, 440);
        var ack = new CheckBox { Content = "我已了解转曲后文字变为矢量轮廓，默认不可选中/搜索", Margin = new Thickness(0, 0, 0, 10) };
        var scopeCombo = DialogHelpers.MakeScopeCombo(curPage, selected.Count, total);
        var policyCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        policyCombo.Items.Add("近似系统字体（推荐）");
        policyCombo.Items.Add("缺失字体画占位灰框");
        policyCombo.Items.Add("缺失字体页栅格化回退");
        policyCombo.Items.Add("检测到缺失字体立即中止");
        policyCombo.SelectedIndex = 0;
        var verifyCk = new CheckBox { Content = "转曲后执行像素差校验", IsChecked = true, Margin = new Thickness(0, 8, 0, 4) };
        var keepTextCk = new CheckBox { Content = "叠加不可见隐藏文本层（可继续搜索/复制）" };

        var body = new StackPanel();
        body.Children.Add(ack);
        body.Children.Add(DialogHelpers.MakeLabeledRow("作用范围", scopeCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("缺失字体策略", policyCombo));
        body.Children.Add(verifyCk);
        body.Children.Add(keepTextCk);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("开始转曲", (_, _) =>
        {
            if (ack.IsChecked != true)
            {
                MessageBox.Show(win, "请先勾选确认提示。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var pol = policyCombo.SelectedIndex switch
            {
                1 => OutlineMissingFontPolicy.Box,
                2 => OutlineMissingFontPolicy.Rasterize,
                3 => OutlineMissingFontPolicy.Abort,
                _ => OutlineMissingFontPolicy.Approx
            };
            result = new OutlineOptions(DialogHelpers.ResolveScope(scopeCombo, curPage, selected), pol, verifyCk.IsChecked == true, 0.05, keepTextCk.IsChecked == true);
            win.DialogResult = true; win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("文字转曲（Create Outlines）", "将文字转为矢量轮廓路径，避免印刷厂缺字乱码。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    // MARK: - #8 骑缝章
    public static StraddleSealOptions? ShowStraddleSealDialog(Window owner, int total)
    {
        StraddleSealOptions? result = null;
        var win = DialogHelpers.CreateDialog(owner, "骑缝章（跨页印章）", 520, 460);
        var sealBox = DialogHelpers.MakeTextBox();
        var sealRow = new Grid();
        sealRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sealRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sealRow.Children.Add(sealBox);
        var pickBtn = DialogHelpers.MakeSecondaryButton("选择章图…", (_, _) => { if (PickOpenImage(win) is { } f) sealBox.Text = f; });
        pickBtn.Margin = new Thickness(6, 0, 0, 0); Grid.SetColumn(pickBtn, 1); sealRow.Children.Add(pickBtn);

        var edgeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        edgeCombo.Items.Add("右边（默认）"); edgeCombo.Items.Add("左边"); edgeCombo.Items.Add("顶部"); edgeCombo.SelectedIndex = 0;
        var wBox = DialogHelpers.MakeTextBox("40", 80);
        var hBox = DialogHelpers.MakeTextBox("40", 80);
        var offBox = DialogHelpers.MakeTextBox("5", 80);
        var pagesBox = DialogHelpers.MakeTextBox("all");

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("章图 (PNG)", sealRow));
        body.Children.Add(DialogHelpers.MakeLabeledRow("装订边", edgeCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("章总宽 (mm)", wBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("章总高 (mm)", hBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("距边偏移 (mm)", offBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("参与页", pagesBox));

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("盖骑缝章", (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(sealBox.Text) || !File.Exists(sealBox.Text))
            {
                MessageBox.Show(win, "请选择有效的透明 PNG 章图。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var edge = edgeCombo.SelectedIndex == 1 ? StraddleEdge.Left : (edgeCombo.SelectedIndex == 2 ? StraddleEdge.Top : StraddleEdge.Right);
            double.TryParse(wBox.Text, out var wMm);
            double.TryParse(hBox.Text, out var hMm);
            double.TryParse(offBox.Text, out var oMm);
            var pages = PdfSealAndStampService.ResolvePageSelector(pagesBox.Text, total);
            result = new StraddleSealOptions(sealBox.Text, edge,
                wMm * PdfLengthUnitExtensions.PointsPerMm, hMm * PdfLengthUnitExtensions.PointsPerMm,
                oMm * PdfLengthUnitExtensions.PointsPerMm, pages);
            win.DialogResult = true; win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("骑缝章（跨页印章）", "将印章平均切成 N 段贴在每页装订边，保留透明背景与原矢量内容。", body, [cancel, go]);
        win.ShowDialog();
        return result;
    }

    // MARK: - #15 批量盖章
    public static void ShowBatchStampDialog(Window owner, string? defaultPdf = null, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "批量盖章", 600, 520, resizable: true);
        var filesBox = new ListBox { Height = 120, Margin = new Thickness(0, 0, 0, 8) };
        if (!string.IsNullOrEmpty(defaultPdf)) filesBox.Items.Add(defaultPdf);
        var addFilesBtn = DialogHelpers.MakeSecondaryButton("添加 PDF…", (_, _) => { foreach (var f in PickOpenPdfs(win)) if (!filesBox.Items.Contains(f)) filesBox.Items.Add(f); });
        var sealBox = DialogHelpers.MakeTextBox();
        var sealRow = new Grid();
        sealRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sealRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sealRow.Children.Add(sealBox);
        var pickSeal = DialogHelpers.MakeSecondaryButton("选章图…", (_, _) => { if (PickOpenImage(win) is { } f) sealBox.Text = f; });
        pickSeal.Margin = new Thickness(6, 0, 0, 0); Grid.SetColumn(pickSeal, 1); sealRow.Children.Add(pickSeal);

        var posCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        foreach (var p in new[] { "bottom-right", "bottom-center", "bottom-left", "middle-right", "center", "middle-left", "top-right", "top-center", "top-left" })
            posCombo.Items.Add(p);
        posCombo.SelectedIndex = 0;

        var marginBox = DialogHelpers.MakeTextBox("15", 80);
        var sizeBox = DialogHelpers.MakeTextBox("40", 80);
        var pageBox = DialogHelpers.MakeTextBox("last", 120);
        var keywordBox = DialogHelpers.MakeTextBox("");
        var overwriteCk = new CheckBox { Content = "覆盖已有同名文件（将弹出二次确认）", Margin = new Thickness(0, 6, 0, 0) };

        var body = new StackPanel();
        body.Children.Add(addFilesBtn);
        body.Children.Add(filesBox);
        body.Children.Add(DialogHelpers.MakeLabeledRow("章图路径", sealRow));
        body.Children.Add(DialogHelpers.MakeLabeledRow("九宫格位置", posCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("距边/尺寸(mm)", new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Children = { marginBox, new TextBlock { Text = " / ", VerticalAlignment = VerticalAlignment.Center }, sizeBox }
        }));
        body.Children.Add(DialogHelpers.MakeLabeledRow("盖章页", pageBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("关键词定位(可选)", keywordBox));
        body.Children.Add(overwriteCk);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("开始批量盖章", (_, _) =>
        {
            var inputs = filesBox.Items.Cast<string>().ToList();
            if (inputs.Count == 0 || !File.Exists(sealBox.Text))
            {
                MessageBox.Show(win, "请先添加至少 1 个 PDF 并选择有效章图。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            if (overwriteCk.IsChecked == true &&
                MessageBox.Show(win, "确定要直接覆盖同名文件吗？建议先备份原文件。", "确认覆盖", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
                return;
            var outDir = DialogHelpers.PickFolder(win, "选择盖章输出目录");
            if (outDir is null) return;
            double.TryParse(marginBox.Text, out var mMm);
            double.TryParse(sizeBox.Text, out var sMm);
            var pl = new StampPlacement(sealBox.Text, PdfSealAndStampService.ParsePosition(posCombo.SelectedItem?.ToString()),
                mMm * PdfLengthUnitExtensions.PointsPerMm, sMm * PdfLengthUnitExtensions.PointsPerMm,
                Keyword: string.IsNullOrWhiteSpace(keywordBox.Text) ? null : keywordBox.Text.Trim());
            var results = PdfSealAndStampService.ApplyBatch(inputs, outDir, [pl], pageBox.Text, overwriteCk.IsChecked == true, password);
            MessageBox.Show(win, $"批量盖章完成：成功 {results.Count(r => r.Error is null)} / 失败 {results.Count(r => r.Error is not null)}", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
            DialogHelpers.RevealInExplorer(outDir);
            win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("批量盖章", "支持九宫格定位、关键词定位（右/下/左/覆盖），单文件失败不影响其余文件。", body, [cancel, go]);
        win.ShowDialog();
    }

    // MARK: - #16 发票识别拼版
    public static void ShowInvoicePackDialog(Window owner, string? defaultPdf = null, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "发票智能识别与拼版", 680, 540, resizable: true);
        var files = new List<string>();
        if (!string.IsNullOrEmpty(defaultPdf)) files.Add(defaultPdf);
        var listBox = new ListBox { Height = 160, Margin = new Thickness(0, 6, 0, 6) };
        var perCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        foreach (var n in new[] { "2", "4", "6", "8" }) perCombo.Items.Add($"{n} 张/页");
        perCombo.SelectedIndex = 1;
        var sortCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        sortCombo.Items.Add("原顺序"); sortCombo.Items.Add("按金额降序"); sortCombo.Items.Add("按日期升序"); sortCombo.SelectedIndex = 0;
        var trimCk = new CheckBox { Content = "自动裁白边", IsChecked = true, Margin = new Thickness(0, 0, 12, 0) };
        var sumCk = new CheckBox { Content = "页脚显示合计", IsChecked = true, Margin = new Thickness(0, 0, 12, 0) };
        var lblCk = new CheckBox { Content = "显示发票标签", IsChecked = true };
        var optRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0) };
        optRow.Children.Add(trimCk); optRow.Children.Add(sumCk); optRow.Children.Add(lblCk);

        var recognized = new List<RecognizedInvoice>();
        void RefreshRecognize()
        {
            recognized = files.Select(f => PdfInvoiceService.Recognize(f, password)).ToList();
            listBox.Items.Clear();
            foreach (var r in recognized)
                listBox.Items.Add($"[{r.Kind}] {r.InvoiceNumber}  {r.Date}  {(r.Amount.HasValue ? $"¥{r.Amount:F2}" : "-")}  — {Path.GetFileName(r.FilePath)}");
        }

        var addBtn = DialogHelpers.MakeSecondaryButton("添加发票 PDF…", (_, _) => { files.AddRange(PickOpenPdfs(win, "选择发票 PDF").Where(f => !files.Contains(f))); RefreshRecognize(); });
        if (files.Count > 0) RefreshRecognize();

        var body = new StackPanel();
        body.Children.Add(addBtn);
        body.Children.Add(listBox);
        body.Children.Add(DialogHelpers.MakeLabeledRow("每张纸数量", perCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("排序方式", sortCombo));
        body.Children.Add(optRow);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("生成拼版 PDF…", (_, _) =>
        {
            if (files.Count == 0) { MessageBox.Show(win, "请先添加至少 1 张发票 PDF。", "提示"); return; }
            var outPath = DialogHelpers.PickSavePdf(win, "保存发票拼版 PDF", "发票拼版.pdf");
            if (outPath is null) return;
            var per = int.Parse(perCombo.SelectedItem?.ToString()?.Split(' ')[0] ?? "4");
            var sort = sortCombo.SelectedIndex == 1 ? InvoiceSortOrder.Amount : (sortCombo.SelectedIndex == 2 ? InvoiceSortOrder.Date : InvoiceSortOrder.Original);
            var res = PdfInvoiceService.Pack(files, outPath, new InvoicePackOptions(per, Sort: sort, TrimWhitespace: trimCk.IsChecked == true, ShowSummary: sumCk.IsChecked == true, ShowLabel: lblCk.IsChecked == true), password, recognized);
            MessageBox.Show(win, $"拼版完成：{res.InvoiceCount} 张 -> {res.SheetCount} 张纸，总金额 ¥{res.TotalAmount:F2}", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
            DialogHelpers.RevealInExplorer(outPath);
            win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("发票智能识别与拼版", "自动识别发票类型/号码/日期/金额，裁白边拼版并汇总合计。", body, [cancel, go]);
        win.ShowDialog();
    }

    // MARK: - #11 导出 Markdown
    public static void ShowMarkdownExportDialog(Window owner, string pdfPath, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "导出为 Markdown", 680, 560, resizable: true);
        var tableCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        tableCombo.Items.Add("Markdown 表格"); tableCombo.Items.Add("HTML 表格"); tableCombo.Items.Add("纯文本制表符"); tableCombo.SelectedIndex = 0;
        var commentCk = new CheckBox { Content = "添加页码注释 <!-- page N -->", IsChecked = true, Margin = new Thickness(0, 4, 0, 6) };
        var previewBox = new TextBox { Height = 280, AcceptsReturn = true, IsReadOnly = true, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = new FontFamily("Consolas"), TextWrapping = TextWrapping.Wrap };

        MarkdownExportResult? last = null;
        var genBtn = DialogHelpers.MakeSecondaryButton("生成预览", (_, _) =>
        {
            var mode = tableCombo.SelectedIndex == 1 ? MarkdownTableMode.Html : (tableCombo.SelectedIndex == 2 ? MarkdownTableMode.Plain : MarkdownTableMode.Markdown);
            last = PdfMarkdownWriter.Export(pdfPath, new MarkdownExportOptions(null, mode, commentCk.IsChecked == true), password);
            previewBox.Text = last.Markdown;
        });
        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("表格格式", tableCombo));
        body.Children.Add(commentCk);
        body.Children.Add(genBtn);
        body.Children.Add(previewBox);

        var cancel = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var save = DialogHelpers.MakePrimaryButton("导出 .md…", (_, _) =>
        {
            if (last is null)
            {
                var mode = tableCombo.SelectedIndex == 1 ? MarkdownTableMode.Html : (tableCombo.SelectedIndex == 2 ? MarkdownTableMode.Plain : MarkdownTableMode.Markdown);
                last = PdfMarkdownWriter.Export(pdfPath, new MarkdownExportOptions(null, mode, commentCk.IsChecked == true), password);
            }
            var sfd = new SaveFileDialog { Title = "导出 Markdown", Filter = "Markdown (*.md)|*.md", FileName = Path.GetFileNameWithoutExtension(pdfPath) + ".md" };
            if (sfd.ShowDialog(win) != true) return;
            File.WriteAllText(sfd.FileName, last.Markdown, Encoding.UTF8);
            DialogHelpers.RevealInExplorer(sfd.FileName);
            win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("导出为 Markdown（结构化提取）", "自动识别标题层级、段落、列表、代码块与表格。", body, [cancel, save]);
        win.ShowDialog();
    }

    // MARK: - #12 表格与键值导出
    public static void ShowStructuredDataDialog(Window owner, string pdfPath, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "表格 / 键值结构化导出", 620, 500, resizable: true);
        var modeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        modeCombo.Items.Add("表格导出"); modeCombo.Items.Add("键值对导出"); modeCombo.SelectedIndex = 0;
        var fmtCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        fmtCombo.Items.Add("CSV (UTF-8 BOM)"); fmtCombo.Items.Add("Excel XML (.xls)"); fmtCombo.Items.Add("JSON"); fmtCombo.SelectedIndex = 0;
        var ruleCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        foreach (var r in new[] { "invoice", "contract", "waybill", "title" }) ruleCombo.Items.Add(r);
        ruleCombo.SelectedIndex = 0;
        var sheetPerCk = new CheckBox { Content = "CSV 多表分文件导出", Margin = new Thickness(0, 6, 0, 6) };
        var previewBox = new TextBox { Height = 190, IsReadOnly = true, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = new FontFamily("Consolas"), TextWrapping = TextWrapping.Wrap };

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("导出类型", modeCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("文件格式", fmtCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("键值规则", ruleCombo));
        body.Children.Add(sheetPerCk);
        body.Children.Add(previewBox);

        var cancel = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("识别并导出…", (_, _) =>
        {
            var fmt = fmtCombo.SelectedIndex == 1 ? TabularExportFormat.Xls : (fmtCombo.SelectedIndex == 2 ? TabularExportFormat.Json : TabularExportFormat.Csv);
            var ext = fmt == TabularExportFormat.Xls ? "xls" : (fmt == TabularExportFormat.Json ? "json" : "csv");
            var sfd = new SaveFileDialog { Filter = $"导出文件 (*.{ext})|*.{ext}", FileName = Path.GetFileNameWithoutExtension(pdfPath) + $".{ext}" };
            if (sfd.ShowDialog(win) != true) return;
            try
            {
                if (modeCombo.SelectedIndex == 0)
                {
                    var tables = PdfTabularExportService.ExtractTables(pdfPath, null, true, password);
                    var outs = PdfTabularExportService.ExportTables(tables, sfd.FileName, fmt, sheetPerCk.IsChecked == true);
                    previewBox.Text = $"已导出 {tables.Count} 张表 ->\n" + string.Join("\n", outs);
                }
                else
                {
                    var kvs = PdfTabularExportService.ExtractKeyValues(pdfPath, ruleCombo.SelectedItem?.ToString() ?? "invoice", null, password);
                    PdfTabularExportService.ExportKeyValues(kvs, sfd.FileName, fmt);
                    previewBox.Text = $"已导出 {kvs.Count} 项键值：\n" + string.Join("\n", kvs.Select(k => $"{k.Key}: {k.Value}"));
                }
                DialogHelpers.RevealInExplorer(sfd.FileName);
            }
            catch (Exception ex) { MessageBox.Show(win, ex.Message, "导出失败", MessageBoxButton.OK, MessageBoxImage.Error); }
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("表格 / 键值结构化导出", "支持跨页表格合并与发票/合同/运单规则字段提取。", body, [cancel, go]);
        win.ShowDialog();
    }

    // MARK: - #2 & Issue #26 按内文规则/AI 批量重命名（多行业预设 + 默认新建「已重命名」子目录 + 入口前置）
    public static void ShowRenameByContentDialog(Window owner, string? defaultPdf = null, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "批量重命名（AI / 多行业预设）", 820, 660, resizable: true);
        var files = new List<string>();
        string? outputDir = null;
        if (!string.IsNullOrEmpty(defaultPdf) && File.Exists(defaultPdf))
        {
            files.Add(defaultPdf);
            var parent = Path.GetDirectoryName(defaultPdf);
            if (!string.IsNullOrEmpty(parent)) outputDir = Path.Combine(parent, "已重命名");
        }

        var ruleCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4), Width = 220 };
        foreach (var p in PdfContentFieldExtractor.Presets) ruleCombo.Items.Add($"{p.Id}｜{p.DisplayName}");
        ruleCombo.SelectedIndex = 0;

        var modeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4), Width = 190 };
        modeCombo.Items.Add("auto｜优先 AI（失败回退规则）");
        modeCombo.Items.Add("ai｜仅 AI 识别");
        modeCombo.Items.Add("rule｜仅规则提取（离线快）");
        modeCombo.SelectedIndex = 0;

        var aiEngineCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4), Width = 110 };
        aiEngineCombo.Items.Add("本地模型");
        aiEngineCombo.Items.Add("在线 API");
        aiEngineCombo.SelectedIndex = AiProviderStore.Shared.EnginePreference == "api" ? 1 : 0;

        var tplBox = DialogHelpers.MakeTextBox(PdfContentFieldExtractor.Presets[0].DefaultTemplate);
        ruleCombo.SelectionChanged += (_, _) =>
        {
            var idx = Math.Clamp(ruleCombo.SelectedIndex, 0, PdfContentFieldExtractor.Presets.Count - 1);
            tplBox.Text = PdfContentFieldExtractor.Presets[idx].DefaultTemplate;
        };

        var copyCk = new CheckBox { Content = "保存到指定文件夹（保留原文件）", IsChecked = true, Margin = new Thickness(0, 4, 0, 2) };
        var outDirText = new TextBlock
        {
            Text = outputDir ?? "选择文件夹或文件后默认新建「已重命名」子目录",
            Foreground = Brushes.DimGray,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        var pickOutBtn = DialogHelpers.MakeSecondaryButton("更改…", (_, _) =>
        {
            var dlg = new OpenFolderDialog { Title = "选择重命名后文件保存目录" };
            if (dlg.ShowDialog(win) == true)
            {
                outputDir = dlg.FolderName;
                outDirText.Text = outputDir;
            }
        });
        var outRow = new DockPanel { Margin = new Thickness(0, 2, 0, 4) };
        DockPanel.SetDock(pickOutBtn, Dock.Right);
        outRow.Children.Add(pickOutBtn);
        outRow.Children.Add(outDirText);
        copyCk.Checked += (_, _) => outRow.Visibility = Visibility.Visible;
        copyCk.Unchecked += (_, _) => outRow.Visibility = Visibility.Collapsed;

        var listBox = new ListBox { Height = 230, Margin = new Thickness(0, 6, 0, 6) };
        var skipCk = new CheckBox { Content = "重名时跳过（不勾选则自动追加 -2/-3）", Margin = new Thickness(0, 2, 0, 4) };
        var statusText = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 2, 0, 2) };
        List<RenamePreviewItem> preview = [];

        string SelectedRuleId()
        {
            var idx = Math.Clamp(ruleCombo.SelectedIndex, 0, PdfContentFieldExtractor.Presets.Count - 1);
            return PdfContentFieldExtractor.Presets[idx].Id;
        }
        string SelectedMode() => modeCombo.SelectedIndex switch { 1 => "ai", 2 => "rule", _ => "auto" };

        void SetDefaultOutDirFromFolder(string? folder)
        {
            if (string.IsNullOrWhiteSpace(folder)) return;
            outputDir = Path.Combine(folder, "已重命名");
            outDirText.Text = outputDir;
        }

        async Task RefreshPreviewAsync()
        {
            if (files.Count == 0) { listBox.Items.Clear(); statusText.Text = "请先添加文件夹或 PDF 文件。"; return; }
            var mode = SelectedMode();
            var ruleId = SelectedRuleId();
            var tpl = tplBox.Text;
            var pref = aiEngineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            var skip = skipCk.IsChecked == true;
            var targetDir = copyCk.IsChecked == true ? (outputDir ?? Path.Combine(Path.GetDirectoryName(files[0]) ?? ".", "已重命名")) : null;
            if (copyCk.IsChecked == true && outputDir is null) { outputDir = targetDir; outDirText.Text = outputDir; }
            statusText.Text = mode == "rule" ? "正在用规则提取预览…" : "正在调用 AI/规则识别并生成预览…";
            listBox.Items.Clear();
            try
            {
                var snapshot = files.ToList();
                preview = await PdfRenameEngine.BuildPreviewWithAiAsync(
                    snapshot, ruleId, tpl, mode, pref, null, null, skip, password,
                    ocrProvider: path =>
                    {
                        try { return string.Join("\n", WindowsOcrService.Recognize(path, null, new OcrOptions(Dpi: 180), password).Select(r => r.Text)); }
                        catch { return null; }
                    },
                    outputDirectory: targetDir,
                    progress: p => win.Dispatcher.BeginInvoke(() => statusText.Text = $"正在识别 {(int)Math.Round(p * 100)}%…"));
                foreach (var it in preview)
                    listBox.Items.Add($"{(it.NeedsReview ? "[待确认]" : "[就绪]")} {it.CurrentName} → {it.ProposedName}  ({it.SourceSummary})");
                statusText.Text = $"共 {preview.Count} 个文件，就绪 {preview.Count(x => !x.NeedsReview)} 个。";
            }
            catch (Exception ex)
            {
                statusText.Text = "预览失败：" + ex.Message;
            }
        }

        var row = new WrapPanel { Margin = new Thickness(0, 4, 0, 4) };
        var addFolderBtn = DialogHelpers.MakePrimaryButton("选择文件夹…", (_, _) =>
        {
            var dlg = new OpenFolderDialog { Title = "选择包含 PDF 的文件夹" };
            if (dlg.ShowDialog(win) != true) return;
            var found = Directory.GetFiles(dlg.FolderName, "*.pdf", SearchOption.TopDirectoryOnly)
                .OrderBy(Path.GetFileName, StringComparer.OrdinalIgnoreCase).ToList();
            files = found;
            SetDefaultOutDirFromFolder(dlg.FolderName);
            _ = RefreshPreviewAsync();
        });
        var addFilesBtn = DialogHelpers.MakeSecondaryButton("添加文件…", (_, _) =>
        {
            var picked = PickOpenPdfs(win).ToList();
            if (picked.Count == 0) return;
            files.AddRange(picked.Where(f => !files.Contains(f, StringComparer.OrdinalIgnoreCase)));
            if (outputDir is null) SetDefaultOutDirFromFolder(Path.GetDirectoryName(picked[0]));
            _ = RefreshPreviewAsync();
        });
        addFilesBtn.Margin = new Thickness(8, 0, 0, 0);
        var prevBtn = DialogHelpers.MakeSecondaryButton("生成 / 刷新预览", (_, _) => _ = RefreshPreviewAsync());
        prevBtn.Margin = new Thickness(8, 0, 0, 0);
        var undoBtn = DialogHelpers.MakeSecondaryButton("撤销上次原地重命名", (_, _) =>
        {
            try { MessageBox.Show(win, $"已恢复 {PdfRenameEngine.Undo()} 个文件名。", "已撤销"); }
            catch (Exception ex) { MessageBox.Show(win, ex.Message, "提示"); }
        });
        undoBtn.Margin = new Thickness(8, 0, 0, 0);
        row.Children.Add(addFolderBtn); row.Children.Add(addFilesBtn); row.Children.Add(prevBtn); row.Children.Add(undoBtn);

        var optsRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
        optsRow.Children.Add(new TextBlock { Text = "预设：", VerticalAlignment = VerticalAlignment.Center });
        optsRow.Children.Add(ruleCombo);
        optsRow.Children.Add(new TextBlock { Text = "  识别：", VerticalAlignment = VerticalAlignment.Center });
        optsRow.Children.Add(modeCombo);
        optsRow.Children.Add(new TextBlock { Text = "  AI：", VerticalAlignment = VerticalAlignment.Center });
        optsRow.Children.Add(aiEngineCombo);

        var body = new StackPanel();
        body.Children.Add(row);
        body.Children.Add(optsRow);
        body.Children.Add(DialogHelpers.MakeLabeledRow("命名模板", tplBox));
        body.Children.Add(skipCk);
        body.Children.Add(copyCk);
        body.Children.Add(outRow);
        body.Children.Add(statusText);
        body.Children.Add(listBox);

        var cancel = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var apply = DialogHelpers.MakePrimaryButton("导出重命名副本 / 执行", async (_, _) =>
        {
            if (preview.Count == 0) await RefreshPreviewAsync();
            if (preview.Count == 0) return;
            var isCopy = copyCk.IsChecked == true;
            var targetDir = isCopy ? (outputDir ?? Path.Combine(Path.GetDirectoryName(files[0]) ?? ".", "已重命名")) : null;
            var res = PdfRenameEngine.Apply(preview, skipCk.IsChecked == true, copyMode: isCopy, outputDirectory: targetDir);
            var msg = isCopy
                ? $"已保存 {res.RenamedCount} 个重命名副本到：\n{targetDir}\n跳过 {res.SkippedCount} 个（原文件未改动）。"
                : $"已重命名 {res.RenamedCount} 个，跳过 {res.SkippedCount} 个（可撤销）。";
            if (res.Errors.Count > 0) msg += $"\n失败 {res.Errors.Count} 个：\n" + string.Join("\n", res.Errors.Take(5));
            MessageBox.Show(win, msg, "完成", MessageBoxButton.OK, MessageBoxImage.Information);
            if (isCopy && targetDir is not null && res.RenamedCount > 0)
                DialogHelpers.RevealInExplorer(targetDir);
            win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "批量重命名（AI / 多行业预设）",
            "默认发票格式：{发票类型}-{发票号码}-{销售方}-{价税合计}元；支持 9 套行业预设与 AI 识别（API 模式扫描件直传图片免 OCR）。",
            body, [cancel, apply], scrollableBody: false);
        win.ShowDialog();
    }

    // MARK: - #18 按外部清单批量改名
    public static void ShowRenameFromListDialog(Window owner, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "按外部清单批量改名", 700, 560, resizable: true);
        var files = new List<string>();
        var rows = new List<Dictionary<string, string>>();
        var csvBox = DialogHelpers.MakeTextBox();
        var matchCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        matchCombo.Items.Add("order（按顺序）"); matchCombo.Items.Add("key（按文件名关键字）"); matchCombo.Items.Add("field（按提取字段）"); matchCombo.SelectedIndex = 0;
        var keyColBox = DialogHelpers.MakeTextBox("");
        var tplBox = DialogHelpers.MakeTextBox("{序号:3}_{原文件名}");
        var listBox = new ListBox { Height = 190, Margin = new Thickness(0, 6, 0, 6) };
        List<RenamePreviewItem> preview = [];

        void Refresh()
        {
            var mode = matchCombo.SelectedIndex == 1 ? "key" : (matchCombo.SelectedIndex == 2 ? "field" : "order");
            preview = PdfRenameFromListService.BuildPreviewFromList(rows, files, mode, keyColBox.Text, null, "invoice", tplBox.Text, password: password);
            listBox.Items.Clear();
            foreach (var it in preview) listBox.Items.Add($"{(it.NeedsReview ? "[待确认]" : "[匹配]")} {it.CurrentName} → {it.ProposedName}");
        }

        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
        btnRow.Children.Add(DialogHelpers.MakeSecondaryButton("导入 CSV/TSV…", (_, _) =>
        {
            var d = new OpenFileDialog { Filter = "清单 (*.csv;*.tsv;*.txt)|*.csv;*.tsv;*.txt" };
            if (d.ShowDialog(win) != true) return;
            csvBox.Text = d.FileName;
            rows = PdfRenameFromListService.ParseCsvOrTsv(PdfRenameFromListService.ReadTextAutoEncoding(d.FileName)).Rows;
            Refresh();
        }));
        var pasteBtn = DialogHelpers.MakeSecondaryButton("从剪贴板粘贴表格", (_, _) =>
        {
            var clip = Clipboard.GetText();
            if (string.IsNullOrWhiteSpace(clip)) return;
            rows = PdfRenameFromListService.ParseCsvOrTsv(clip).Rows;
            csvBox.Text = $"（已粘贴 {rows.Count} 行）";
            Refresh();
        }); pasteBtn.Margin = new Thickness(8, 0, 0, 0);
        var addPdf = DialogHelpers.MakeSecondaryButton("添加 PDF…", (_, _) => { files.AddRange(PickOpenPdfs(win).Where(f => !files.Contains(f))); Refresh(); }); addPdf.Margin = new Thickness(8, 0, 0, 0);
        btnRow.Children.Add(pasteBtn); btnRow.Children.Add(addPdf);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("清单来源", csvBox));
        body.Children.Add(btnRow);
        body.Children.Add(DialogHelpers.MakeLabeledRow("匹配方式", matchCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("关键字/列名", keyColBox));
        body.Children.Add(DialogHelpers.MakeLabeledRow("命名模板", tplBox));
        body.Children.Add(listBox);

        var cancel = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var go = DialogHelpers.MakePrimaryButton("执行改名", (_, _) =>
        {
            if (preview.Count == 0) Refresh();
            var res = PdfRenameEngine.Apply(preview);
            MessageBox.Show(win, $"已改名 {res.RenamedCount} 个，跳过 {res.SkippedCount} 个。", "完成");
            win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("按外部清单批量改名", "支持 GBK/UTF-8 自动识别与直接粘贴 Excel/TSV 表格内容，复用撤销日志。", body, [cancel, go]);
        win.ShowDialog();
    }

    // MARK: - #13 AI 助手（本地大模型 / 在线 API）
    // 完整实现见 AiAssistantDialog.cs（partial 类），与 macOS 版对齐。

    // MARK: - #10 批量工作流升级版
    public static void ShowBatchWorkflowV1Dialog(Window owner, string? defaultPdf = null, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "批量工作流（可保存流水线）", 720, 580, resizable: true);
        var files = new List<string>();
        if (!string.IsNullOrEmpty(defaultPdf)) files.Add(defaultPdf);
        var steps = new List<BatchWorkflowStep>();

        var tplCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        foreach (var t in PdfWorkflowBatchService.BuiltInTemplates) tplCombo.Items.Add(t.Name);
        tplCombo.SelectedIndex = 0;
        var stepsBox = new ListBox { Height = 150, Margin = new Thickness(0, 4, 0, 6) };
        var filesBox = new ListBox { Height = 100, Margin = new Thickness(0, 4, 0, 6) };
        if (files.Count > 0) filesBox.Items.Add(files[0]);

        var dryCk = new CheckBox { Content = "试运行预览（不写入文件）", Margin = new Thickness(0, 4, 12, 0) };
        var contCk = new CheckBox { Content = "单文件失败继续处理", IsChecked = true, Margin = new Thickness(0, 4, 12, 0) };
        var retryCk = new CheckBox { Content = "失败自动重试 1 次", Margin = new Thickness(0, 4, 0, 0) };
        var optRow = new StackPanel { Orientation = Orientation.Horizontal };
        optRow.Children.Add(dryCk); optRow.Children.Add(contCk); optRow.Children.Add(retryCk);

        void RefreshSteps()
        {
            stepsBox.Items.Clear();
            for (var i = 0; i < steps.Count; i++) stepsBox.Items.Add($"{i + 1}. {steps[i].Kind}  {steps[i].Argument} {steps[i].Argument2}".Trim());
        }

        var loadTpl = DialogHelpers.MakeSecondaryButton("载入模板", (_, _) =>
        {
            var t = PdfWorkflowBatchService.FindTemplate(tplCombo.SelectedItem?.ToString());
            if (t is not null) { steps = t.Steps.Select(s => new BatchWorkflowStep { Kind = s.Kind, Argument = s.Argument, Argument2 = s.Argument2, Argument3 = s.Argument3 }).ToList(); RefreshSteps(); }
        });
        var addFile = DialogHelpers.MakeSecondaryButton("添加 PDF…", (_, _) => { foreach (var f in PickOpenPdfs(win)) if (!files.Contains(f)) { files.Add(f); filesBox.Items.Add(f); } });
        var stepKindCombo = new ComboBox { Width = 140, Padding = new Thickness(4, 3, 4, 3) };
        foreach (BatchStepKind k in Enum.GetValues<BatchStepKind>()) stepKindCombo.Items.Add(k);
        stepKindCombo.SelectedIndex = 0;
        var argBox = DialogHelpers.MakeTextBox("", 140);
        var addStepBtn = DialogHelpers.MakeSecondaryButton("+ 添加步骤", (_, _) =>
        {
            steps.Add(new BatchWorkflowStep { Kind = (BatchStepKind)stepKindCombo.SelectedItem!, Argument = argBox.Text });
            RefreshSteps();
        });
        var stepAddRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
        stepAddRow.Children.Add(stepKindCombo); argBox.Margin = new Thickness(6, 0, 6, 0); stepAddRow.Children.Add(argBox); stepAddRow.Children.Add(addStepBtn);

        var tplRow = new StackPanel { Orientation = Orientation.Horizontal };
        tplCombo.Width = 180; tplRow.Children.Add(tplCombo); loadTpl.Margin = new Thickness(8, 0, 8, 0); tplRow.Children.Add(loadTpl); tplRow.Children.Add(addFile);

        var body = new StackPanel();
        body.Children.Add(tplRow);
        body.Children.Add(new TextBlock { Text = "输入文件：", Margin = new Thickness(0, 6, 0, 0), FontWeight = FontWeights.SemiBold });
        body.Children.Add(filesBox);
        body.Children.Add(new TextBlock { Text = "步骤流水线：", FontWeight = FontWeights.SemiBold });
        body.Children.Add(stepAddRow);
        body.Children.Add(stepsBox);
        body.Children.Add(optRow);

        var cancel = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var runBtn = DialogHelpers.MakePrimaryButton("运行工作流", (_, _) =>
        {
            if (files.Count == 0 || steps.Count == 0) { MessageBox.Show(win, "请先添加文件与至少一个步骤。", "提示"); return; }
            var outDir = DialogHelpers.PickFolder(win, "选择工作流输出目录");
            if (outDir is null) return;
            var res = PdfWorkflowBatchService.RunBatch(files, steps, outDir, BatchOutputNaming.WithSuffix, 2,
                contCk.IsChecked == true, retryCk.IsChecked == true, dryCk.IsChecked == true, password,
                (s, d) => { WindowsOcrService.MakeSearchablePdf(s, d, null, new OcrOptions(), null); return d; });
            MessageBox.Show(win, $"批量工作流完成：成功 {res.SucceededCount} / 失败 {res.FailedCount} / 共 {res.TotalFiles}", "完成");
            if (dryCk.IsChecked != true) DialogHelpers.RevealInExplorer(outDir);
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("批量工作流（可保存流水线）", "支持内置模板、多文件并发与失败重试，采用临时文件原子替换保护源文件。", body, [cancel, runBtn]);
        win.ShowDialog();
    }

    // MARK: - #14 外观与页面显示滤镜
    public static AppearanceSettings? ShowAppearanceDialog(Window owner)
    {
        var cur = PdfAppearanceService.Load();
        AppearanceSettings? result = null;
        var win = DialogHelpers.CreateDialog(owner, "外观与暗黑模式", 460, 320);
        var themeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        themeCombo.Items.Add("跟随系统"); themeCombo.Items.Add("浅色"); themeCombo.Items.Add("深色");
        themeCombo.SelectedIndex = cur.Theme == AppAppearanceMode.Light ? 1 : (cur.Theme == AppAppearanceMode.Dark ? 2 : 0);

        var modeCombo = new ComboBox { Padding = new Thickness(6, 4, 6, 4) };
        modeCombo.Items.Add("原样显示"); modeCombo.Items.Add("反色（夜间阅读）"); modeCombo.Items.Add("灰度显示"); modeCombo.Items.Add("纸张灰（护眼）");
        modeCombo.SelectedIndex = (int)cur.PdfMode;

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("界面外观", themeCombo));
        body.Children.Add(DialogHelpers.MakeLabeledRow("PDF 页面显示", modeCombo));
        body.Children.Add(new TextBlock { Text = "说明：页面滤镜仅作用于阅读区显示层，缩略图、导出图片与打印保持原文档颜色。", TextWrapping = TextWrapping.Wrap, Foreground = Brushes.Gray, Margin = new Thickness(0, 10, 0, 0) });

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) => win.Close());
        var save = DialogHelpers.MakePrimaryButton("应用并保存", (_, _) =>
        {
            var next = new AppearanceSettings
            {
                Theme = themeCombo.SelectedIndex == 1 ? AppAppearanceMode.Light : (themeCombo.SelectedIndex == 2 ? AppAppearanceMode.Dark : AppAppearanceMode.System),
                PdfMode = (PdfDisplayFilterMode)modeCombo.SelectedIndex
            };
            PdfAppearanceService.Save(next);
            ApplicationThemeManager.Apply(next.Theme == AppAppearanceMode.Dark ? ApplicationTheme.Dark : (next.Theme == AppAppearanceMode.Light ? ApplicationTheme.Light : ApplicationThemeManager.GetSystemTheme() == SystemTheme.Dark ? ApplicationTheme.Dark : ApplicationTheme.Light));
            result = next;
            win.DialogResult = true; win.Close();
        });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("外观与暗黑模式", "即时切换浅色/深色主题与非破坏性夜间阅读滤镜。", body, [cancel, save]);
        win.ShowDialog();
        return result;
    }

    // MARK: - #20 修复与仅诊断模式
    public static void ShowRepairV1Dialog(Window owner, string? currentPdfPath = null, string? password = null)
    {
        var win = DialogHelpers.CreateDialog(owner, "诊断与修复 PDF", 580, 480, resizable: true);
        var srcBox = DialogHelpers.MakeTextBox(currentPdfPath ?? "");
        var diagOnlyCk = new CheckBox { Content = "仅诊断（不修改/不输出修复文件，可导出 JSON 报告）", Margin = new Thickness(0, 6, 0, 6) };
        var reportBox = new TextBox { Height = 220, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = new FontFamily("Consolas") };
        DiagnosticReport? lastDiag = null;

        var diagBtn = DialogHelpers.MakeSecondaryButton("诊断当前文档", (_, _) =>
        {
            if (!File.Exists(srcBox.Text)) { MessageBox.Show(win, "请选择有效文件。", "提示"); return; }
            lastDiag = PdfDiagnosticsService.Diagnose(srcBox.Text, password);
            reportBox.Text = lastDiag.ToText();
        });
        var expJsonBtn = DialogHelpers.MakeSecondaryButton("导出诊断 JSON…", (_, _) =>
        {
            if (lastDiag is null && File.Exists(srcBox.Text)) lastDiag = PdfDiagnosticsService.Diagnose(srcBox.Text, password);
            if (lastDiag is null) return;
            var sfd = new SaveFileDialog { Filter = "JSON 报告 (*.json)|*.json", FileName = Path.GetFileNameWithoutExtension(srcBox.Text) + "-诊断.json" };
            if (sfd.ShowDialog(win) != true) return;
            File.WriteAllText(sfd.FileName, lastDiag.ToJson(), Encoding.UTF8);
            DialogHelpers.RevealInExplorer(sfd.FileName);
        });
        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 6) };
        btnRow.Children.Add(diagBtn); expJsonBtn.Margin = new Thickness(8, 0, 0, 0); btnRow.Children.Add(expJsonBtn);

        var body = new StackPanel();
        body.Children.Add(DialogHelpers.MakeLabeledRow("目标 PDF", srcBox));
        body.Children.Add(diagOnlyCk);
        body.Children.Add(btnRow);
        body.Children.Add(reportBox);

        var close = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        var fix = DialogHelpers.MakePrimaryButton("修复并另存为…", (_, _) =>
        {
            if (!File.Exists(srcBox.Text)) return;
            var outPath = DialogHelpers.PickSavePdf(win, "保存修复后的 PDF", Path.GetFileNameWithoutExtension(srcBox.Text) + "-修复.pdf");
            if (outPath is null) return;
            var r = PdfExtrasService.Repair(srcBox.Text, outPath, password);
            reportBox.Text = $"修复完成（{r.Method}，{r.PageCount} 页）：\n{r.Note}";
            DialogHelpers.RevealInExplorer(outPath);
        });
        diagOnlyCk.Checked += (_, _) => fix.IsEnabled = false;
        diagOnlyCk.Unchecked += (_, _) => fix.IsEnabled = true;

        win.Content = DialogHelpers.CreatePinnedDialogLayout("诊断与修复 PDF", "检测 xref 损坏/对象流/加密/异常页面，支持仅诊断导出 JSON。", body, [close, fix]);
        win.ShowDialog();
    }
}
