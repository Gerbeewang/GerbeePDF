// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>非模态浮动富媒体播放器（支持视频/音频播放、进度条拖动、静音、外部播放器打开）。</summary>
public partial class FloatingMediaPlayerWindow : Window
{
    private readonly string _mediaPath;
    private readonly bool _isAudio;
    private readonly DispatcherTimer _timer;
    private bool _isPlaying = true;
    private bool _isMuted;
    private bool _sliderDragging;

    public FloatingMediaPlayerWindow(string title, string mediaPath, bool isAudio)
    {
        InitializeComponent();
        Icon = AppBrandIcons.GetWindowIcon();
        _mediaPath = mediaPath;
        _isAudio = isAudio;
        Title = "富媒体 — " + title;
        AudioNameText.Text = title;
        if (isAudio) AudioCoverPanel.Visibility = Visibility.Visible;

        _timer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(250) };
        _timer.Tick += (_, _) => UpdateProgressUI();

        MediaPlayer.MouseLeftButtonDown += (_, e) =>
        {
            if (e.ClickCount == 2) TogglePlayPause();
        };

        Loaded += (_, _) =>
        {
            try
            {
                MediaPlayer.Source = new Uri(mediaPath, UriKind.Absolute);
                MediaPlayer.Volume = 0.8;
                MediaPlayer.Play();
                _timer.Start();
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, $"媒体加载失败：{ex.Message}\n可尝试点击「外部播放器打开」。", "播放错误", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        };
    }

    public void PausePlayback()
    {
        try { MediaPlayer.Pause(); _isPlaying = false; BtnPlayPause.Content = "播放"; } catch { }
    }

    public void ResumePlayback()
    {
        try
        {
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
            Activate();
            if (!_isPlaying)
            {
                if (MediaPlayer.NaturalDuration.HasTimeSpan &&
                    MediaPlayer.Position >= MediaPlayer.NaturalDuration.TimeSpan.Subtract(TimeSpan.FromMilliseconds(200)))
                {
                    MediaPlayer.Position = TimeSpan.Zero;
                }
                MediaPlayer.Play();
                _isPlaying = true;
                BtnPlayPause.Content = "暂停";
            }
        }
        catch { }
    }

    private void TogglePlayPause()
    {
        if (_isPlaying)
        {
            MediaPlayer.Pause();
            _isPlaying = false;
            BtnPlayPause.Content = "播放";
        }
        else
        {
            if (MediaPlayer.NaturalDuration.HasTimeSpan &&
                MediaPlayer.Position >= MediaPlayer.NaturalDuration.TimeSpan.Subtract(TimeSpan.FromMilliseconds(200)))
                MediaPlayer.Position = TimeSpan.Zero;
            MediaPlayer.Play();
            _isPlaying = true;
            BtnPlayPause.Content = "暂停";
        }
    }

    private void UpdateProgressUI()
    {
        if (_sliderDragging || !MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
        var pos = MediaPlayer.Position.TotalSeconds;
        PositionSlider.Maximum = Math.Max(1, total);
        PositionSlider.Value = Math.Min(total, Math.Max(0, pos));
        TimeText.Text = $"{FormatTime(pos)} / {FormatTime(total)}";
    }

    private static string FormatTime(double seconds) =>
        TimeSpan.FromSeconds(Math.Max(0, seconds)).ToString(seconds >= 3600 ? @"hh\:mm\:ss" : @"mm\:ss");

    private void OnMediaOpened(object sender, RoutedEventArgs e)
    {
        UpdateProgressUI();
    }

    private void OnMediaEnded(object sender, RoutedEventArgs e)
    {
        MediaPlayer.Stop();
        _isPlaying = false;
        BtnPlayPause.Content = "播放";
        MediaPlayer.Position = TimeSpan.Zero;
        UpdateProgressUI();
    }

    private void OnMediaFailed(object sender, ExceptionRoutedEventArgs e)
    {
        _timer.Stop();
        var msg = e.ErrorException?.Message ?? "未知解码错误";
        MessageBox.Show(this, $"当前系统不支持此媒体格式的解码：\n{msg}\n\n可点击底部「外部播放器打开」调用第三方播放器（如 VLC / PotPlayer）播放。", "富媒体播放", MessageBoxButton.OK, MessageBoxImage.Warning);
    }

    private void OnPlayPauseClick(object sender, RoutedEventArgs e) => TogglePlayPause();

    private void OnStopClick(object sender, RoutedEventArgs e)
    {
        MediaPlayer.Stop();
        _isPlaying = false;
        BtnPlayPause.Content = "播放";
        MediaPlayer.Position = TimeSpan.Zero;
        UpdateProgressUI();
    }

    private void OnSliderDragStart(object sender, MouseButtonEventArgs e) => _sliderDragging = true;

    private void OnSliderDragEnd(object sender, MouseButtonEventArgs e) => CommitSliderSeek();

    private void OnSliderThumbDragStarted(object sender, DragStartedEventArgs e) => _sliderDragging = true;

    private void OnSliderThumbDragCompleted(object sender, DragCompletedEventArgs e) => CommitSliderSeek();

    private void OnSliderLostMouseCapture(object sender, MouseEventArgs e) => CommitSliderSeek();

    private void CommitSliderSeek()
    {
        if (!_sliderDragging) return;
        _sliderDragging = false;
        if (MediaPlayer.NaturalDuration.HasTimeSpan)
            MediaPlayer.Position = TimeSpan.FromSeconds(PositionSlider.Value);
    }

    private void OnMuteClick(object sender, RoutedEventArgs e)
    {
        _isMuted = !_isMuted;
        MediaPlayer.IsMuted = _isMuted;
        BtnMute.Content = _isMuted ? "🔇" : "🔊";
    }

    private void OnOpenExternalClick(object sender, RoutedEventArgs e)
    {
        var ext = Path.GetExtension(_mediaPath);
        if (!PdfRichMediaService.IsSafeMediaExtension(ext))
        {
            MessageBox.Show(this, $"出于安全限制，拒绝用外部程序打开非允许的媒体格式「{ext}」。", "安全拦截", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }
        try
        {
            Process.Start(new ProcessStartInfo(_mediaPath) { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"无法打开外部播放器：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void OnWindowClosed(object sender, EventArgs e)
    {
        _timer.Stop();
        try { MediaPlayer.Stop(); MediaPlayer.Close(); MediaPlayer.Source = null; } catch { }
        PdfRichMediaService.CleanupPlaybackTempFile(_mediaPath);
    }
}
