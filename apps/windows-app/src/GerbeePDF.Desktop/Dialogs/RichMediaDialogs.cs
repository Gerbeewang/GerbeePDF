// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>利用 Windows 原生资源管理器缩略图服务（IShellItemImageFactory）获取视频封面 JPEG，零第三方依赖。</summary>
public static class ShellThumbnailHelper
{
    [ComImport]
    [Guid("bcc18fb5-a11c-4383-a325-57b1a15930b6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemImageFactory
    {
        void GetImage(SIZE size, SIIGBF flags, out IntPtr phbm);
    }

    [ComImport]
    [Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem { }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName([MarshalAs(UnmanagedType.LPWStr)] string pszPath,
        IntPtr pbc, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IShellItemImageFactory ppv);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    [StructLayout(LayoutKind.Sequential)]
    private struct SIZE { public int cx; public int cy; }

    private enum SIIGBF { SIIGBF_RESIZETOFIT = 0x00, SIIGBF_THUMBNAILONLY = 0x08 }

    public static byte[]? TryGetThumbnailJpeg(string path, int maxSide)
    {
        IShellItemImageFactory? factory = null;
        IntPtr hBitmap = IntPtr.Zero;
        try
        {
            var guid = new Guid("bcc18fb5-a11c-4383-a325-57b1a15930b6");
            SHCreateItemFromParsingName(path, IntPtr.Zero, guid, out factory);
            if (factory == null) return null;
            factory.GetImage(new SIZE { cx = maxSide, cy = maxSide }, SIIGBF.SIIGBF_THUMBNAILONLY, out hBitmap);
            if (hBitmap == IntPtr.Zero) return null;
            var src = System.Windows.Interop.Imaging.CreateBitmapSourceFromHBitmap(hBitmap, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            var encoder = new JpegBitmapEncoder { QualityLevel = 85 };
            encoder.Frames.Add(BitmapFrame.Create(src));
            using var ms = new MemoryStream();
            encoder.Save(ms);
            return ms.ToArray();
        }
        catch
        {
            return null;
        }
        finally
        {
            if (hBitmap != IntPtr.Zero) DeleteObject(hBitmap);
            if (factory != null) Marshal.ReleaseComObject(factory);
        }
    }
}

public static class RichMediaDialogs
{
    public static (string? Path, string? Error) PickMediaFile(Window? owner, RichMediaKind kind)
    {
        var dlg = new OpenFileDialog { Multiselect = false };
        switch (kind)
        {
            case RichMediaKind.Video:
                dlg.Title = "选择要嵌入 PDF 的视频文件（MP4 兼容性最佳）";
                dlg.Filter = "视频文件 (*.mp4;*.m4v;*.mov;*.avi;*.mkv;*.webm;*.mpg)|*.mp4;*.m4v;*.mov;*.avi;*.mkv;*.webm;*.mpg|所有文件 (*.*)|*.*";
                break;
            case RichMediaKind.Sound:
                dlg.Title = "选择要嵌入 PDF 的声音/音频文件";
                dlg.Filter = "音频文件 (*.mp3;*.wav;*.m4a;*.aac;*.ogg;*.flac;*.aiff)|*.mp3;*.wav;*.m4a;*.aac;*.ogg;*.flac;*.aiff|所有文件 (*.*)|*.*";
                break;
            case RichMediaKind.ThreeD:
                dlg.Title = "选择 U3D 或 PRC 三维模型文件";
                dlg.Filter = "3D 模型 (*.u3d;*.prc)|*.u3d;*.prc|U3D (*.u3d)|*.u3d|PRC (*.prc)|*.prc|所有文件 (*.*)|*.*";
                break;
            default:
                return (null, null);
        }
        if (dlg.ShowDialog(owner) == true)
        {
            return (dlg.FileName, null);
        }
        return (null, null);
    }

    public static bool ShowButtonEditor(Window? owner, RichMediaObjectInfo source, IReadOnlyList<RichMediaObjectInfo> allObjects, int pageCount, out RichMediaObjectInfo result)
    {
        result = source.Clone();
        var res = source.Clone();
        var win = MakeDialogWindow(owner, "添加 / 编辑富媒体按钮", 500);
        var panel = new StackPanel { Margin = new Thickness(20, 16, 20, 16) };

        var titleBox = MakeTextBox(source.Title);
        var actionLabel = MakeLabel("点击按钮执行动作");
        var actionCombo = new ComboBox { Margin = new Thickness(0, 3, 0, 10), Height = 28 };
        foreach (var a in Enum.GetValues<RichMediaButtonAction>())
            actionCombo.Items.Add(new ActionOption(a));
        actionCombo.SelectedItem = actionCombo.Items.Cast<ActionOption>().FirstOrDefault(o => o.Action == source.ButtonAction) ?? actionCombo.Items[0];

        var targetLabel = MakeLabel("目标媒体 / 附件");
        var targetCombo = new ComboBox { Margin = new Thickness(0, 3, 0, 10), Height = 28 };
        targetCombo.Items.Add(new MediaTargetOption(null, "自动选择（同页优先）"));
        foreach (var m in allObjects.Where(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound or RichMediaKind.FileAttachment))
            targetCombo.Items.Add(new MediaTargetOption(m.Id, $"第 {m.PageIndex + 1} 页 · {m.Kind.DisplayName()} · {m.Title}"));
        targetCombo.SelectedItem = targetCombo.Items.Cast<MediaTargetOption>().FirstOrDefault(o => o.Id == source.TargetMediaId) ?? targetCombo.Items[0];

        var urlBox = MakeTextBox(source.TargetUrl);
        var urlPair = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        urlPair.Children.Add(MakeLabel("网页链接（仅支持 http://、https:// 或 mailto:）"));
        urlPair.Children.Add(urlBox);

        var colorBox = MakeTextBox(source.FillColorHex);
        var colorPair = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        colorPair.Children.Add(MakeLabel("按钮颜色（Hex，如 #2563EB）"));
        colorPair.Children.Add(colorBox);

        var pageCombo = new ComboBox { Margin = new Thickness(0, 3, 0, 10), Height = 28 };
        for (int i = 0; i < Math.Max(1, pageCount); i++) pageCombo.Items.Add(new PageOption(i));
        pageCombo.SelectedIndex = Math.Clamp(source.TargetPageIndex, 0, Math.Max(1, pageCount) - 1);
        var pagePair = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        pagePair.Children.Add(MakeLabel("跳转目标页（选择「跳转到指定页」时生效）"));
        pagePair.Children.Add(pageCombo);

        panel.Children.Add(MakeLabel("按钮文字"));
        panel.Children.Add(titleBox);
        panel.Children.Add(actionLabel);
        panel.Children.Add(actionCombo);
        panel.Children.Add(targetLabel);
        panel.Children.Add(targetCombo);
        panel.Children.Add(urlPair);
        panel.Children.Add(colorPair);
        panel.Children.Add(pagePair);

        void RefreshActionFields()
        {
            if (actionCombo.SelectedItem is not ActionOption sel) return;
            var isTarget = sel.Action is RichMediaButtonAction.PlayMedia or RichMediaButtonAction.PauseMedia or RichMediaButtonAction.StopMedia or RichMediaButtonAction.OpenFile;
            targetLabel.Text = sel.Action == RichMediaButtonAction.OpenFile
                ? "目标附件 / 媒体（打开绑定附件时）"
                : "目标媒体（播放/暂停/停止时）";
            targetLabel.Visibility = isTarget ? Visibility.Visible : Visibility.Collapsed;
            targetCombo.Visibility = isTarget ? Visibility.Visible : Visibility.Collapsed;
            urlPair.Visibility = sel.Action == RichMediaButtonAction.OpenUrl ? Visibility.Visible : Visibility.Collapsed;
            pagePair.Visibility = sel.Action == RichMediaButtonAction.GoToPage ? Visibility.Visible : Visibility.Collapsed;
        }
        actionCombo.SelectionChanged += (_, _) => RefreshActionFields();
        RefreshActionFields();

        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
        var ok = new Button { Content = "确定", Width = 84, Height = 30, Background = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)), Foreground = Brushes.White, BorderThickness = new Thickness(0), IsDefault = true };
        var cancel = new Button { Content = "取消", Width = 84, Height = 30, Margin = new Thickness(8, 0, 0, 0), IsCancel = true };
        ok.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(titleBox.Text))
            {
                MessageBox.Show(win, "请填写按钮文字。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var action = (actionCombo.SelectedItem as ActionOption)?.Action ?? RichMediaButtonAction.None;
            var rawUrl = urlBox.Text.Trim();
            if (action == RichMediaButtonAction.OpenUrl)
            {
                var candidate = !rawUrl.Contains(':') && rawUrl.Length > 0 ? "https://" + rawUrl : rawUrl;
                if (!PdfRichMediaService.IsSafeExternalUrl(candidate, out var safeUrl))
                {
                    MessageBox.Show(win, "请输入有效的网页链接（仅允许 http://、https:// 或 mailto: 协议）。", "无效链接", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                res.TargetUrl = safeUrl;
            }
            else
            {
                res.TargetUrl = rawUrl;
            }

            res.Title = titleBox.Text.Trim();
            res.ButtonAction = action;
            res.TargetMediaId = (targetCombo.SelectedItem as MediaTargetOption)?.Id;
            res.TargetPageIndex = (pageCombo.SelectedItem as PageOption)?.Index ?? 0;
            res.FillColorHex = NormalizeColorHex(colorBox.Text.Trim());
            win.DialogResult = true;
            win.Close();
        };
        btnRow.Children.Add(ok);
        btnRow.Children.Add(cancel);
        panel.Children.Add(btnRow);

        win.Content = new System.Windows.Controls.ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var r = win.ShowDialog();
        if (r == true) result = res;
        return r == true;
    }

    private static string NormalizeColorHex(string input)
    {
        if (string.IsNullOrWhiteSpace(input)) return "#2563EB";
        var candidate = input;
        if (!candidate.StartsWith('#') && candidate.Length == 6 && candidate.All(Uri.IsHexDigit))
            candidate = "#" + candidate;
        try
        {
            if (ColorConverter.ConvertFromString(candidate) is Color c)
                return $"#{c.R:X2}{c.G:X2}{c.B:X2}";
        }
        catch { }
        return "#2563EB";
    }

    public static void EditMediaObject(Window? owner, RichMediaObjectInfo source, int pageCount, Action<RichMediaObjectInfo> onSave)
    {
        var updated = source.Clone();
        var win = MakeDialogWindow(owner, "富媒体对象属性", 460);
        var panel = new StackPanel { Margin = new Thickness(20, 16, 20, 16) };

        var titleBox = MakeLabeledTextBox(panel, "显示名称 / 标签", updated.Title);
        var fileBox = MakeLabeledTextBox(panel, "文件名（保存在 PDF 内）", updated.FileName);

        var chkAuto = new CheckBox { Content = "翻到所在页时自动播放 / 激活（仅部分阅读器支持）", IsChecked = updated.AutoActivate, Margin = new Thickness(0, 6, 0, 12), FontSize = 12 };
        panel.Children.Add(chkAuto);

        var pathLabel = new TextBlock { Text = updated.SourceFilePath != null ? $"待替换文件：{updated.SourceFilePath}" : "未更换内嵌文件（将复用 PDF 内原媒体流）", FontSize = 11, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) };
        panel.Children.Add(pathLabel);

        string? pickedPath = updated.SourceFilePath;
        var btnPick = new Button { Content = "选择其他媒体文件替换…", HorizontalAlignment = HorizontalAlignment.Left, Padding = new Thickness(10, 5, 10, 5), Margin = new Thickness(0, 0, 0, 8) };
        btnPick.Click += (_, _) =>
        {
            var (path, _) = PickMediaFile(win, updated.Kind);
            if (!string.IsNullOrEmpty(path))
            {
                pickedPath = path;
                fileBox.Text = Path.GetFileName(path);
                if (string.IsNullOrWhiteSpace(titleBox.Text)) titleBox.Text = Path.GetFileNameWithoutExtension(path);
                pathLabel.Text = $"已选新文件：{path}";
            }
        };
        panel.Children.Add(btnPick);

        byte[]? editedPoster = updated.PosterJpeg;
        if (updated.Kind == RichMediaKind.Video)
        {
            var btnPoster = new Button { Content = "更换封面 / 从视频选静帧…", HorizontalAlignment = HorizontalAlignment.Left, Padding = new Thickness(10, 5, 10, 5), Margin = new Thickness(0, 0, 0, 12) };
            btnPoster.Click += (_, _) =>
            {
                var vidPath = (!string.IsNullOrEmpty(pickedPath) && File.Exists(pickedPath)) ? pickedPath : null;
                if (vidPath == null)
                {
                    MessageBox.Show(win, "请先在画布属性栏中点「更换封面…」从已保存文档中选取静帧，或先选择本地视频文件。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                if (VideoPosterPickerDialog.Show(win, vidPath, editedPoster, isNewVideo: false, out var chosen))
                {
                    editedPoster = chosen;
                }
            };
            panel.Children.Add(btnPoster);
        }

        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var ok = new Button { Content = "确定", Width = 84, Height = 30, Background = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)), Foreground = Brushes.White, BorderThickness = new Thickness(0), IsDefault = true };
        var cancel = new Button { Content = "取消", Width = 84, Height = 30, Margin = new Thickness(8, 0, 0, 0), IsCancel = true };
        ok.Click += (_, _) =>
        {
            updated.Title = titleBox.Text.Trim();
            updated.FileName = string.IsNullOrWhiteSpace(fileBox.Text) ? Path.GetFileName(pickedPath ?? updated.FileName) : fileBox.Text.Trim();
            updated.AutoActivate = chkAuto.IsChecked == true;
            updated.PosterJpeg = editedPoster;
            if (!string.IsNullOrEmpty(pickedPath) && pickedPath != source.SourceFilePath)
            {
                var fi = new FileInfo(pickedPath);
                updated.SourceFilePath = pickedPath;
                updated.FileSize = fi.Length;
                updated.MimeType = PdfRichMediaService.MimeTypeFor(pickedPath, updated.Kind);
                updated.ModelFormat = updated.Kind == RichMediaKind.ThreeD ? Path.GetExtension(pickedPath).TrimStart('.').ToLowerInvariant() : updated.ModelFormat;
                if (updated.Kind == RichMediaKind.Video && editedPoster == source.PosterJpeg)
                {
                    updated.PosterJpeg = VideoPosterHelper.TryExtractDefaultPosterJpeg(pickedPath, 960);
                }
            }
            win.DialogResult = true;
            win.Close();
        };
        cancel.Click += (_, _) => { win.DialogResult = false; win.Close(); };
        btnRow.Children.Add(ok); btnRow.Children.Add(cancel);
        panel.Children.Add(btnRow);

        win.Content = panel;
        if (win.ShowDialog() == true)
        {
            _ = pageCount;
            onSave(updated);
        }
    }

    public static void ShowModelPreview(Window? owner, RichMediaObjectInfo obj, string? extractedPath)
    {
        var win = MakeDialogWindow(owner, $"3D 模型 — {obj.Title}", 520);
        var panel = new StackPanel { Margin = new Thickness(22, 18, 22, 18) };
        panel.Children.Add(new TextBlock { Text = "🧊  U3D / PRC 三维模型", FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = new SolidColorBrush(Color.FromRgb(0x16, 0xA3, 0x4A)), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 14) });
        panel.Children.Add(new TextBlock { Text = $"模型文件：{obj.FileName}\n文件体积：{FormatBytes(obj.FileSize)}\n所在页码：第 {obj.PageIndex + 1} 页\n格式：{obj.ModelFormat?.ToUpperInvariant() ?? "U3D/PRC"}", FontSize = 12.5, Foreground = new SolidColorBrush(Color.FromRgb(0x33, 0x41, 0x55)), TextWrapping = TextWrapping.Wrap, LineHeight = 22, Margin = new Thickness(0, 0, 0, 12) });
        panel.Children.Add(new TextBlock
        {
            Text = "说明：PDF 中已嵌入标准 ISO 32000 /3D 批注（Adobe Acrobat / Foxit 打开此 PDF 可直接 3D 旋转查看）。\nWindows 原生组件不支持直接渲染 U3D/PRC 专有流，您可以将模型提取到本地后用支持该格式的 3D 查看器打开。",
            FontSize = 11.5, Foreground = new SolidColorBrush(Color.FromRgb(0x64, 0x74, 0x8B)), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 18)
        });

        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var extractBtn = new Button { Content = "提取模型到本地…", Padding = new Thickness(12, 6, 12, 6), Margin = new Thickness(0, 0, 8, 0), Background = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)), Foreground = Brushes.White, BorderThickness = new Thickness(0) };
        extractBtn.Click += (_, _) =>
        {
            if (string.IsNullOrEmpty(extractedPath) || !File.Exists(extractedPath))
            {
                MessageBox.Show(win, "当前模型尚未应用写入 PDF。请先关闭本窗口并点击「应用修改」，再查看/提取 3D 模型。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var safeName = Path.GetFileName(string.IsNullOrWhiteSpace(obj.FileName) ? "model.u3d" : obj.FileName);
            foreach (var ch in Path.GetInvalidFileNameChars()) safeName = safeName.Replace(ch, '_');
            if (string.IsNullOrWhiteSpace(safeName)) safeName = "model.u3d";
            var sfd = new SaveFileDialog { FileName = safeName, Filter = "U3D 模型 (*.u3d)|*.u3d|PRC 模型 (*.prc)|*.prc|所有文件 (*.*)|*.*" };
            if (sfd.ShowDialog(win) == true)
            {
                try
                {
                    File.Copy(extractedPath, sfd.FileName, overwrite: true);
                    MessageBox.Show(win, $"已导出到：\n{sfd.FileName}", "导出成功", MessageBoxButton.OK, MessageBoxImage.Information);
                }
                catch (Exception ex)
                {
                    MessageBox.Show(win, $"导出模型失败：{ex.Message}", "导出失败", MessageBoxButton.OK, MessageBoxImage.Error);
                }
            }
        };
        var closeBtn = new Button { Content = "关闭", Padding = new Thickness(12, 6, 12, 6), IsCancel = true };
        row.Children.Add(extractBtn); row.Children.Add(closeBtn);
        panel.Children.Add(row);
        win.Content = panel;
        win.ShowDialog();
        PdfRichMediaService.CleanupPlaybackTempFile(extractedPath);
    }

    private static string FormatBytes(long b) => b >= 1048576 ? $"{b / 1048576.0:F2} MB" : $"{b / 1024.0:F1} KB";

    private sealed record ActionOption(RichMediaButtonAction Action) { public override string ToString() => Action.ActionDisplayName(); }
    private sealed record MediaTargetOption(string? Id, string Text) { public override string ToString() => Text; }
    private sealed record PageOption(int Index) { public override string ToString() => $"第 {Index + 1} 页"; }

    private static Window MakeDialogWindow(Window? owner, string title, double width) => new()
    {
        Owner = owner,
        Title = title,
        Width = width,
        SizeToContent = SizeToContent.Height,
        WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
        ResizeMode = ResizeMode.NoResize,
        Background = new SolidColorBrush(Color.FromRgb(0xFA, 0xFB, 0xFD))
    };

    private static TextBlock MakeLabel(string text) => new() { Text = text, FontSize = 12, Foreground = new SolidColorBrush(Color.FromRgb(0x47, 0x55, 0x69)), Margin = new Thickness(0, 0, 0, 3) };

    private static TextBox MakeTextBox(string value) => new()
    {
        Text = value,
        Height = 28,
        Padding = new Thickness(6, 2, 6, 2),
        Margin = new Thickness(0, 0, 0, 10),
        FontSize = 12,
        VerticalContentAlignment = VerticalAlignment.Center
    };

    private static TextBox MakeLabeledTextBox(StackPanel parent, string label, string value)
    {
        parent.Children.Add(MakeLabel(label));
        var tb = MakeTextBox(value);
        parent.Children.Add(tb);
        return tb;
    }
}
