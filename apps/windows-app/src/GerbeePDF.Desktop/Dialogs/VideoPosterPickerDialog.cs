// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// 设置视频封面引导弹窗（Windows，与 macOS RichMediaPosterPickerSheet 1:1 对齐）：
/// 1. 展开视频让用户拖动进度条挑选任意静帧；
/// 2. 上传自定义图片（JPG/PNG/BMP/WebP/TIFF 等）；
/// 也可一键使用自动提取的默认非黑画面封面。
/// </summary>
public static class VideoPosterPickerDialog
{
    public static bool Show(
        Window? owner,
        string videoPath,
        byte[]? defaultPosterJpeg,
        bool isNewVideo,
        out byte[]? selectedPosterJpeg)
    {
        selectedPosterJpeg = defaultPosterJpeg;
        byte[]? chosenResult = defaultPosterJpeg;
        bool confirmed = false;

        var win = new Window
        {
            Owner = owner,
            Title = "设置视频封面",
            Width = 680,
            Height = 560,
            MinWidth = 560,
            MinHeight = 460,
            WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
            Background = new SolidColorBrush(Color.FromRgb(0xFA, 0xFB, 0xFD))
        };

        var root = new Grid { Margin = new Thickness(18, 14, 18, 14) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // 顶部标题与模式切换
        var header = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        var titleStack = new StackPanel();
        titleStack.Children.Add(new TextBlock { Text = "设置视频封面", FontSize = 16, FontWeight = FontWeights.Bold, Foreground = new SolidColorBrush(Color.FromRgb(0x0F, 0x17, 0x2A)) });
        var metaText = new TextBlock { Text = Path.GetFileName(videoPath), FontSize = 11.5, Foreground = new SolidColorBrush(Color.FromRgb(0x64, 0x74, 0x8B)), TextTrimming = TextTrimming.CharacterEllipsis };
        titleStack.Children.Add(metaText);

        var modePanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var btnModeFrame = new Button { Content = "从视频选帧", Padding = new Thickness(12, 5, 12, 5), Cursor = Cursors.Hand };
        var btnModeUpload = new Button { Content = "上传封面图片", Padding = new Thickness(12, 5, 12, 5), Margin = new Thickness(6, 0, 0, 0), Cursor = Cursors.Hand };
        modePanel.Children.Add(btnModeFrame);
        modePanel.Children.Add(btnModeUpload);
        DockPanel.SetDock(modePanel, Dock.Right);
        header.Children.Add(modePanel);
        header.Children.Add(titleStack);
        Grid.SetRow(header, 0);
        root.Children.Add(header);

        // 模式 1：展开视频 + 进度条选静帧
        var framePanel = new Grid();
        framePanel.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        framePanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var previewHost = new Border { Background = Brushes.Black, CornerRadius = new CornerRadius(10), ClipToBounds = true };
        var previewMedia = new MediaElement
        {
            LoadedBehavior = MediaState.Manual,
            UnloadedBehavior = MediaState.Manual,
            ScrubbingEnabled = true,
            Stretch = Stretch.Uniform
        };
        previewHost.Child = previewMedia;
        Grid.SetRow(previewHost, 0);
        framePanel.Children.Add(previewHost);

        var scrubberBox = new Border
        {
            Background = Brushes.White,
            BorderBrush = new SolidColorBrush(Color.FromRgb(0xE5, 0xEA, 0xF2)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(10, 8, 10, 8),
            Margin = new Thickness(0, 10, 0, 0)
        };
        var scrollerStack = new StackPanel();
        var sliderRow = new Grid();
        sliderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sliderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sliderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sliderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var btnPlayPause = new Button { Content = "▶", Width = 30, Height = 26, Cursor = Cursors.Hand };
        var curText = new TextBlock { Text = "00:00.0", FontFamily = new FontFamily("Consolas"), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0) };
        var slider = new Slider { Minimum = 0, Maximum = 1, VerticalAlignment = VerticalAlignment.Center, IsMoveToPointEnabled = true };
        var sliderHitArea = new Border { Background = Brushes.Transparent, MinHeight = 24, Cursor = Cursors.Hand, VerticalAlignment = VerticalAlignment.Center, Child = slider };
        var totText = new TextBlock { Text = "00:00.0", FontFamily = new FontFamily("Consolas"), FontSize = 11.5, Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
        Grid.SetColumn(btnPlayPause, 0);
        Grid.SetColumn(curText, 1);
        Grid.SetColumn(sliderHitArea, 2);
        Grid.SetColumn(totText, 3);
        sliderRow.Children.Add(btnPlayPause);
        sliderRow.Children.Add(curText);
        sliderRow.Children.Add(sliderHitArea);
        sliderRow.Children.Add(totText);
        scrollerStack.Children.Add(sliderRow);

        var nudgeRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0) };
        nudgeRow.Children.Add(new TextBlock { Text = "微调：", FontSize = 11.5, Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center });
        Button MakeNudge(string label, double delta)
        {
            var b = new Button { Content = label, Padding = new Thickness(7, 2, 7, 2), Margin = new Thickness(4, 0, 0, 0), FontSize = 11, Cursor = Cursors.Hand };
            b.Tag = delta;
            return b;
        }
        var nM1 = MakeNudge("−1s", -1.0);
        var nM01 = MakeNudge("−0.1s", -0.1);
        var nP01 = MakeNudge("+0.1s", 0.1);
        var nP1 = MakeNudge("+1s", 1.0);
        nudgeRow.Children.Add(nM1); nudgeRow.Children.Add(nM01); nudgeRow.Children.Add(nP01); nudgeRow.Children.Add(nP1);
        nudgeRow.Children.Add(new TextBlock { Text = "拖动进度条停留在任意画面即可设为封面", FontSize = 11, Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) });
        scrollerStack.Children.Add(nudgeRow);
        scrubberBox.Child = scrollerStack;
        Grid.SetRow(scrubberBox, 1);
        framePanel.Children.Add(scrubberBox);

        // 模式 2：上传自定义封面图片
        var uploadPanel = new Grid { Visibility = Visibility.Collapsed };
        uploadPanel.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        uploadPanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var imgBox = new Border
        {
            Background = new SolidColorBrush(Color.FromRgb(0xF1, 0xF5, 0xF9)),
            BorderBrush = new SolidColorBrush(Color.FromRgb(0xCB, 0xD5, 0xE1)),
            BorderThickness = new Thickness(1.5),
            CornerRadius = new CornerRadius(10),
            Child = new TextBlock { Text = "尚未选择封面图片\n支持 JPG / PNG / BMP / WebP / TIFF", TextAlignment = TextAlignment.Center, Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, FontSize = 13 }
        };
        Grid.SetRow(imgBox, 0);
        uploadPanel.Children.Add(imgBox);

        byte[]? uploadedJpeg = null;
        var uploadBar = new DockPanel { Margin = new Thickness(0, 10, 0, 0) };
        var uploadFileLabel = new TextBlock { Text = "", VerticalAlignment = VerticalAlignment.Center, Foreground = new SolidColorBrush(Color.FromRgb(0x16, 0xA3, 0x4A)), FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
        var btnPickImage = new Button { Content = "选择封面图片…", Padding = new Thickness(14, 6, 14, 6), Background = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)), Foreground = Brushes.White, BorderThickness = new Thickness(0), Cursor = Cursors.Hand };
        DockPanel.SetDock(btnPickImage, Dock.Right);
        uploadBar.Children.Add(btnPickImage);
        uploadBar.Children.Add(uploadFileLabel);
        Grid.SetRow(uploadBar, 1);
        uploadPanel.Children.Add(uploadBar);

        var bodyGrid = new Grid();
        bodyGrid.Children.Add(framePanel);
        bodyGrid.Children.Add(uploadPanel);
        Grid.SetRow(bodyGrid, 1);
        root.Children.Add(bodyGrid);

        var errText = new TextBlock { Foreground = new SolidColorBrush(Color.FromRgb(0xDC, 0x26, 0x26)), FontSize = 11.5, Margin = new Thickness(0, 6, 0, 0), Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };
        Grid.SetRow(errText, 2);
        root.Children.Add(errText);

        // 底部按钮
        var btnBar = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
        var btnCancel = new Button { Content = isNewVideo ? "取消添加" : "取消", Padding = new Thickness(14, 6, 14, 6), IsCancel = true, Cursor = Cursors.Hand };
        DockPanel.SetDock(btnCancel, Dock.Left);
        btnBar.Children.Add(btnCancel);

        var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var btnDefault = new Button { Content = "使用默认封面", Padding = new Thickness(12, 6, 12, 6), Margin = new Thickness(0, 0, 8, 0), Visibility = defaultPosterJpeg != null ? Visibility.Visible : Visibility.Collapsed, Cursor = Cursors.Hand };
        var btnOk = new Button { Content = "确认使用此封面", Padding = new Thickness(16, 6, 16, 6), Background = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)), Foreground = Brushes.White, BorderThickness = new Thickness(0), FontWeight = FontWeights.SemiBold, IsDefault = true, Cursor = Cursors.Hand };
        rightBtns.Children.Add(btnDefault);
        rightBtns.Children.Add(btnOk);
        btnBar.Children.Add(rightBtns);
        Grid.SetRow(btnBar, 3);
        root.Children.Add(btnBar);

        bool isUploadMode = false;
        bool isPlaying = false;
        bool isScrubbing = false;
        bool initPausedDone = false;
        double durationSec = 0;

        static string Fmt(double s) => TimeSpan.FromSeconds(Math.Max(0, s)).ToString(@"mm\:ss\.f");

        void RefreshModeButtons()
        {
            btnModeFrame.Background = !isUploadMode ? new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)) : Brushes.White;
            btnModeFrame.Foreground = !isUploadMode ? Brushes.White : Brushes.Black;
            btnModeUpload.Background = isUploadMode ? new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)) : Brushes.White;
            btnModeUpload.Foreground = isUploadMode ? Brushes.White : Brushes.Black;
            framePanel.Visibility = isUploadMode ? Visibility.Collapsed : Visibility.Visible;
            uploadPanel.Visibility = isUploadMode ? Visibility.Visible : Visibility.Collapsed;
            errText.Visibility = Visibility.Collapsed;
        }
        RefreshModeButtons();

        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
        timer.Tick += (_, _) =>
        {
            if (isScrubbing || !previewMedia.NaturalDuration.HasTimeSpan) return;
            var pos = previewMedia.Position.TotalSeconds;
            slider.Value = Math.Clamp(pos, 0, Math.Max(0.1, durationSec));
            curText.Text = Fmt(pos);
        };

        void SeekTo(double sec)
        {
            var clamped = durationSec > 0 ? Math.Clamp(sec, 0, Math.Max(0, durationSec - 0.03)) : Math.Max(0, sec);
            previewMedia.Position = TimeSpan.FromSeconds(clamped);
            slider.Value = clamped;
            curText.Text = Fmt(clamped);
        }

        void PausePreview()
        {
            try { previewMedia.Pause(); } catch { }
            isPlaying = false;
            btnPlayPause.Content = "▶";
        }

        btnPlayPause.Click += (_, _) =>
        {
            if (isPlaying)
            {
                PausePreview();
            }
            else
            {
                if (durationSec > 0 && previewMedia.Position.TotalSeconds >= durationSec - 0.1) SeekTo(0);
                previewMedia.Play();
                isPlaying = true;
                btnPlayPause.Content = "❚❚";
            }
        };

        foreach (var nb in new[] { nM1, nM01, nP01, nP1 })
        {
            nb.Click += (_, _) =>
            {
                PausePreview();
                SeekTo(previewMedia.Position.TotalSeconds + (double)nb.Tag);
            };
        }

        double SliderValueAt(Point pt)
        {
            if (slider.Maximum <= slider.Minimum) return slider.Minimum;
            if (slider.Template?.FindName("PART_Track", slider) is Track track && track.ActualWidth > 1)
            {
                var raw = track.ValueFromPoint(slider.TranslatePoint(pt, track));
                if (!double.IsNaN(raw) && !double.IsInfinity(raw))
                    return Math.Clamp(raw, slider.Minimum, slider.Maximum);
            }
            var ratio = Math.Clamp(pt.X / Math.Max(1.0, slider.ActualWidth), 0.0, 1.0);
            return slider.Minimum + ratio * (slider.Maximum - slider.Minimum);
        }
        bool IsThumb(DependencyObject? src)
        {
            while (src != null && !ReferenceEquals(src, sliderHitArea))
            {
                if (src is Thumb) return true;
                src = VisualTreeHelper.GetParent(src);
            }
            return false;
        }
        bool pointerCaptured = false;
        sliderHitArea.PreviewMouseLeftButtonDown += (_, e) =>
        {
            PausePreview();
            if (IsThumb(e.OriginalSource as DependencyObject))
            {
                isScrubbing = true;
                return;
            }
            isScrubbing = true;
            pointerCaptured = true;
            var target = SliderValueAt(e.GetPosition(slider));
            slider.Value = target;
            SeekTo(target);
            sliderHitArea.CaptureMouse();
            e.Handled = true;
        };
        sliderHitArea.PreviewMouseMove += (_, e) =>
        {
            if (!pointerCaptured || e.LeftButton != MouseButtonState.Pressed) return;
            var target = SliderValueAt(e.GetPosition(slider));
            slider.Value = target;
            SeekTo(target);
            e.Handled = true;
        };
        sliderHitArea.PreviewMouseLeftButtonUp += (_, e) =>
        {
            if (pointerCaptured)
            {
                var target = SliderValueAt(e.GetPosition(slider));
                pointerCaptured = false;
                isScrubbing = false;
                if (sliderHitArea.IsMouseCaptured) sliderHitArea.ReleaseMouseCapture();
                slider.Value = target;
                SeekTo(target);
                e.Handled = true;
                return;
            }
            isScrubbing = false;
            SeekTo(slider.Value);
        };
        sliderHitArea.LostMouseCapture += (_, _) =>
        {
            if (pointerCaptured)
            {
                pointerCaptured = false;
                isScrubbing = false;
                SeekTo(slider.Value);
            }
        };
        slider.AddHandler(Thumb.DragStartedEvent, new DragStartedEventHandler((_, _) => { isScrubbing = true; PausePreview(); }));
        slider.AddHandler(Thumb.DragCompletedEvent, new DragCompletedEventHandler((_, _) => { isScrubbing = false; SeekTo(slider.Value); }));
        slider.ValueChanged += (_, e) => { if (isScrubbing && !pointerCaptured) SeekTo(e.NewValue); };

        previewMedia.MediaOpened += (_, _) =>
        {
            if (previewMedia.NaturalDuration.HasTimeSpan)
            {
                durationSec = previewMedia.NaturalDuration.TimeSpan.TotalSeconds;
                slider.Maximum = Math.Max(0.1, durationSec);
                totText.Text = Fmt(durationSec);
            }
            if (!initPausedDone)
            {
                initPausedDone = true;
                var initSec = durationSec > 0 ? Math.Min(0.1, durationSec * 0.02) : 0;
                SeekTo(initSec);
                PausePreview();
            }
        };
        previewMedia.MediaEnded += (_, _) => PausePreview();

        btnModeFrame.Click += (_, _) => { isUploadMode = false; RefreshModeButtons(); };
        btnModeUpload.Click += (_, _) => { isUploadMode = true; PausePreview(); RefreshModeButtons(); };

        btnPickImage.Click += (_, _) =>
        {
            errText.Visibility = Visibility.Collapsed;
            var ofd = new OpenFileDialog
            {
                Title = "选择视频封面图片",
                Filter = "图片文件 (*.jpg;*.jpeg;*.png;*.bmp;*.webp;*.tif;*.tiff)|*.jpg;*.jpeg;*.png;*.bmp;*.webp;*.tif;*.tiff|所有文件 (*.*)|*.*"
            };
            if (ofd.ShowDialog(win) != true) return;
            var jpg = VideoPosterHelper.EncodeImageFileToJpeg(ofd.FileName, 1280);
            if (jpg == null)
            {
                errText.Text = "无法读取所选图片，请换用 JPG 或 PNG 格式。";
                errText.Visibility = Visibility.Visible;
                return;
            }
            uploadedJpeg = jpg;
            var bmp = VideoPosterHelper.LoadBitmapFromBytes(jpg);
            if (bmp != null)
            {
                imgBox.Child = new Image { Source = bmp, Stretch = Stretch.Uniform, Margin = new Thickness(6) };
            }
            uploadFileLabel.Text = "✓ " + Path.GetFileName(ofd.FileName);
        };

        btnDefault.Click += (_, _) =>
        {
            chosenResult = defaultPosterJpeg;
            confirmed = true;
            win.DialogResult = true;
            win.Close();
        };

        btnOk.Click += async (_, _) =>
        {
            errText.Visibility = Visibility.Collapsed;
            if (isUploadMode)
            {
                if (uploadedJpeg == null)
                {
                    errText.Text = "请先选择一张封面图片，或切换到「从视频选帧」/ 点击「使用默认封面」。";
                    errText.Visibility = Visibility.Visible;
                    return;
                }
                chosenResult = uploadedJpeg;
                confirmed = true;
                win.DialogResult = true;
                win.Close();
                return;
            }

            btnOk.IsEnabled = false;
            var targetPos = previewMedia.Position;
            PausePreview();
            var captured = await VideoPosterHelper.TryExtractFrameJpegAsync(videoPath, targetPos, 960);
            if (captured == null)
            {
                // 兜底：若 MediaComposition 不支持该容器，直接截取当前 MediaElement 画面！
                try
                {
                    var w = Math.Max(64, (int)Math.Round(previewMedia.ActualWidth));
                    var h = Math.Max(64, (int)Math.Round(previewMedia.ActualHeight));
                    var rtb = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
                    rtb.Render(previewMedia);
                    captured = VideoPosterHelper.EncodeBitmapSourceToJpeg(rtb, 86);
                }
                catch { }
            }
            btnOk.IsEnabled = true;
            if (captured == null && defaultPosterJpeg == null)
            {
                errText.Text = "无法提取当前静帧，请尝试拖动进度条到其他位置或上传自定义封面图片。";
                errText.Visibility = Visibility.Visible;
                return;
            }
            chosenResult = captured ?? defaultPosterJpeg;
            confirmed = true;
            win.DialogResult = true;
            win.Close();
        };

        win.Loaded += async (_, _) =>
        {
            try
            {
                previewMedia.Source = new Uri(videoPath, UriKind.Absolute);
                previewMedia.Play(); // 触发解码首帧，OnMediaOpened 会自动暂停在首帧
                timer.Start();
            }
            catch { }
            var info = await VideoPosterHelper.TryGetVideoInfoAsync(videoPath);
            if (info != null)
            {
                metaText.Text = $"{Path.GetFileName(videoPath)}  ·  {info.Width}×{info.Height}  ·  {info.Duration:mm\\:ss}";
            }
        };

        win.Closed += (_, _) =>
        {
            timer.Stop();
            try { previewMedia.Stop(); previewMedia.Close(); previewMedia.Source = null; } catch { }
        };

        win.Content = root;
        win.ShowDialog();
        selectedPosterJpeg = chosenResult;
        return confirmed;
    }
}
