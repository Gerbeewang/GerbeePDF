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

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 统一内联 / 全屏富媒体播放器控件（与 macOS RichMediaInlinePlayerView 1:1 对齐）：
/// - 顶部标题栏 + 居中画面 + 底部进度条、播放/暂停、快退/快进 10s、倍速、音量、全屏按钮；
/// - 暂停与播放结束严格停留在当前帧，绝不跳回封面；
/// - 仅用户主动点击全屏或双击画面时触发 FullscreenRequested。
/// </summary>
public partial class InlineRichMediaPlayerControl : UserControl
{
    public sealed record PlaybackSnapshot(TimeSpan Position, bool IsPlaying, double Rate, double Volume, bool IsMuted);

    private static readonly double[] SpeedOptions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

    private readonly DispatcherTimer _timer;
    private string _mediaPath = string.Empty;
    private bool _isAudioOnly;
    private bool _isPlaying;
    private bool _isEnded;
    private bool _isMuted;
    private double _volume = 0.85;
    private double _rate = 1.0;
    private bool _sliderDragging;
    private bool _suppressVolumeEvent;
    private bool _isFullscreenMode;
    private TimeSpan? _pendingInitialPosition;
    private bool _startPaused;
    private bool _disposed;

    public string MediaPath => _mediaPath;
    public bool IsPlaying => _isPlaying;
    public bool IsFullscreenMode => _isFullscreenMode;

    public event Action? CloseRequested;
    public event Action? FullscreenRequested;

    public InlineRichMediaPlayerControl()
    {
        InitializeComponent();
        _timer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(180) };
        _timer.Tick += (_, _) => UpdateProgressUI();
    }

    public void Load(string title, string mediaPath, bool isAudioOnly, bool isFullscreenMode = false, PlaybackSnapshot? initialState = null)
    {
        _disposed = false;
        _mediaPath = mediaPath;
        _isAudioOnly = isAudioOnly;
        _isFullscreenMode = isFullscreenMode;
        TitleText.Text = string.IsNullOrWhiteSpace(title) ? (isAudioOnly ? "音频" : "视频") : title;
        AudioCoverPanel.Visibility = isAudioOnly ? Visibility.Visible : Visibility.Collapsed;
        ErrorPanel.Visibility = Visibility.Collapsed;
        BtnClose.ToolTip = isFullscreenMode ? "退出全屏播放" : "关闭播放器";
        BtnFullscreen.ToolTip = isFullscreenMode ? "退出全屏" : "全屏播放";
        BtnFullscreen.Content = isFullscreenMode ? "⤡" : "⛶";

        if (initialState != null)
        {
            _pendingInitialPosition = initialState.Position;
            _startPaused = !initialState.IsPlaying;
            _rate = initialState.Rate > 0 ? initialState.Rate : 1.0;
            _volume = Math.Clamp(initialState.Volume, 0, 1);
            _isMuted = initialState.IsMuted;
        }
        else
        {
            _pendingInitialPosition = null;
            _startPaused = false;
            _rate = 1.0;
            _volume = 0.85;
            _isMuted = false;
        }

        _suppressVolumeEvent = true;
        VolumeSlider.Value = _isMuted ? 0 : _volume;
        _suppressVolumeEvent = false;
        BtnMute.Content = _isMuted || _volume <= 0.01 ? "🔇" : "🔊";
        BtnSpeed.Content = FormatRate(_rate);

        try
        {
            MediaPlayer.Volume = _volume;
            MediaPlayer.IsMuted = _isMuted;
            MediaPlayer.SpeedRatio = _rate;
            MediaPlayer.Source = new Uri(mediaPath, UriKind.Absolute);
            if (_startPaused)
            {
                // 启动后先 Play 一下以触发首帧解码，再在 OnMediaOpened 里定位并 Pause，确保画面稳稳停在该帧
                MediaPlayer.Play();
            }
            else
            {
                MediaPlayer.Play();
                _isPlaying = true;
                UpdatePlayButtonVisual();
            }
            _timer.Start();
        }
        catch (Exception ex)
        {
            ShowError($"媒体加载失败：{ex.Message}");
        }
    }

    public PlaybackSnapshot CaptureState()
    {
        TimeSpan pos = TimeSpan.Zero;
        try { pos = MediaPlayer.Position; } catch { }
        return new PlaybackSnapshot(pos, _isPlaying && !_isEnded, _rate, _volume, _isMuted);
    }

    public void ApplyState(PlaybackSnapshot state)
    {
        _rate = state.Rate > 0 ? state.Rate : 1.0;
        _volume = Math.Clamp(state.Volume, 0, 1);
        _isMuted = state.IsMuted;
        try
        {
            MediaPlayer.SpeedRatio = _rate;
            MediaPlayer.Volume = _volume;
            MediaPlayer.IsMuted = _isMuted;
            if (state.Position >= TimeSpan.Zero) MediaPlayer.Position = state.Position;
        }
        catch { }
        _suppressVolumeEvent = true;
        VolumeSlider.Value = _isMuted ? 0 : _volume;
        _suppressVolumeEvent = false;
        BtnMute.Content = _isMuted || _volume <= 0.01 ? "🔇" : "🔊";
        BtnSpeed.Content = FormatRate(_rate);

        if (state.IsPlaying)
        {
            ResumePlayback();
        }
        else
        {
            PausePlayback();
        }
        UpdateProgressUI();
    }

    public void PausePlayback()
    {
        if (_disposed) return;
        try { MediaPlayer.Pause(); } catch { }
        _isPlaying = false;
        UpdatePlayButtonVisual();
        AudioStateText.Text = "已暂停";
    }

    public void ResumePlayback()
    {
        if (_disposed) return;
        try
        {
            if (_isEnded || (MediaPlayer.NaturalDuration.HasTimeSpan &&
                MediaPlayer.Position >= MediaPlayer.NaturalDuration.TimeSpan.Subtract(TimeSpan.FromMilliseconds(150))))
            {
                _isEnded = false;
                MediaPlayer.Position = TimeSpan.Zero;
            }
            MediaPlayer.SpeedRatio = _rate;
            MediaPlayer.Play();
            _isPlaying = true;
            UpdatePlayButtonVisual();
            AudioStateText.Text = "正在播放音频";
        }
        catch { }
    }

    public void TogglePlayPause()
    {
        if (_isPlaying) PausePlayback();
        else ResumePlayback();
    }

    public void DisposePlayer()
    {
        if (_disposed) return;
        _disposed = true;
        _timer.Stop();
        try
        {
            MediaPlayer.Stop();
            MediaPlayer.Close();
            MediaPlayer.Source = null;
        }
        catch { }
        _isPlaying = false;
    }

    private void UpdatePlayButtonVisual()
    {
        if (_isPlaying)
        {
            BtnPlayPause.Content = "❚❚";
            BtnPlayPause.ToolTip = "暂停";
        }
        else if (_isEnded)
        {
            BtnPlayPause.Content = "↺";
            BtnPlayPause.ToolTip = "重新播放";
        }
        else
        {
            BtnPlayPause.Content = "▶";
            BtnPlayPause.ToolTip = "播放";
        }
    }

    private void UpdateProgressUI()
    {
        if (_sliderDragging || _disposed) return;
        if (!MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
        var pos = MediaPlayer.Position.TotalSeconds;
        PositionSlider.Maximum = Math.Max(0.1, total);
        PositionSlider.Value = Math.Clamp(pos, 0, Math.Max(0.1, total));
        CurrentTimeText.Text = FormatTime(pos);
        TotalTimeText.Text = FormatTime(total);
    }

    private static string FormatTime(double seconds) =>
        TimeSpan.FromSeconds(Math.Max(0, seconds)).ToString(seconds >= 3600 ? @"hh\:mm\:ss" : @"mm\:ss");

    private static string FormatRate(double r) =>
        Math.Abs(r - Math.Round(r)) < 0.01 ? $"{(int)Math.Round(r)}.0×" : $"{r:0.##}×";

    private void ShowError(string msg)
    {
        ErrorText.Text = msg;
        ErrorPanel.Visibility = Visibility.Visible;
        _isPlaying = false;
        UpdatePlayButtonVisual();
    }

    private void OnMediaOpened(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        if (_pendingInitialPosition is { } initPos && initPos >= TimeSpan.Zero)
        {
            try { MediaPlayer.Position = initPos; } catch { }
            _pendingInitialPosition = null;
        }
        if (_startPaused)
        {
            _startPaused = false;
            PausePlayback();
        }
        else
        {
            _isPlaying = true;
            UpdatePlayButtonVisual();
        }
        UpdateProgressUI();
    }

    private void OnMediaEnded(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        // 严格只暂停留在最后一帧（不要 Stop() 或重置为 0，避免闪回黑屏/封面）
        try { MediaPlayer.Pause(); } catch { }
        _isPlaying = false;
        _isEnded = true;
        UpdatePlayButtonVisual();
        AudioStateText.Text = "播放结束";
        if (MediaPlayer.NaturalDuration.HasTimeSpan)
        {
            var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
            PositionSlider.Value = total;
            CurrentTimeText.Text = FormatTime(total);
        }
    }

    private void OnMediaFailed(object sender, ExceptionRoutedEventArgs e)
    {
        _timer.Stop();
        var msg = e.ErrorException?.Message ?? "当前系统不支持此媒体格式的解码";
        PdfRichMediaService.LogDiagnostic($"MediaFailed for {_mediaPath}: {msg}");
        ShowError($"解码失败：{msg}");
    }

    private void OnSurfaceMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        e.Handled = true;
        if (e.ClickCount >= 2)
        {
            FullscreenRequested?.Invoke();
        }
        else if (e.ClickCount == 1)
        {
            TogglePlayPause();
        }
    }

    private void OnPlayPauseClick(object sender, RoutedEventArgs e) => TogglePlayPause();

    private void OnRewindClick(object sender, RoutedEventArgs e) => StepBy(-10);

    private void OnForwardClick(object sender, RoutedEventArgs e) => StepBy(10);

    private void StepBy(double deltaSeconds)
    {
        if (!MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var total = MediaPlayer.NaturalDuration.TimeSpan;
        var next = MediaPlayer.Position + TimeSpan.FromSeconds(deltaSeconds);
        if (next < TimeSpan.Zero) next = TimeSpan.Zero;
        if (next > total) next = total;
        MediaPlayer.Position = next;
        _isEnded = next >= total.Subtract(TimeSpan.FromMilliseconds(100));
        UpdatePlayButtonVisual();
        UpdateProgressUI();
    }

    private void OnSpeedClick(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu();
        foreach (var sp in SpeedOptions)
        {
            var captured = sp;
            var item = new MenuItem
            {
                Header = FormatRate(captured),
                IsCheckable = true,
                IsChecked = Math.Abs(_rate - captured) < 0.01
            };
            item.Click += (_, _) =>
            {
                _rate = captured;
                try { MediaPlayer.SpeedRatio = _rate; } catch { }
                BtnSpeed.Content = FormatRate(_rate);
            };
            menu.Items.Add(item);
        }
        menu.PlacementTarget = BtnSpeed;
        menu.IsOpen = true;
    }

    private void OnMuteClick(object sender, RoutedEventArgs e)
    {
        _isMuted = !_isMuted;
        MediaPlayer.IsMuted = _isMuted;
        _suppressVolumeEvent = true;
        VolumeSlider.Value = _isMuted ? 0 : _volume;
        _suppressVolumeEvent = false;
        BtnMute.Content = _isMuted || _volume <= 0.01 ? "🔇" : "🔊";
    }

    private void OnVolumeSliderChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_suppressVolumeEvent || MediaPlayer is null) return;
        _volume = Math.Clamp(e.NewValue, 0, 1);
        if (_volume > 0.01 && _isMuted) _isMuted = false;
        MediaPlayer.Volume = _volume;
        MediaPlayer.IsMuted = _isMuted;
        BtnMute.Content = _isMuted || _volume <= 0.01 ? "🔇" : "🔊";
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
        {
            var target = TimeSpan.FromSeconds(PositionSlider.Value);
            MediaPlayer.Position = target;
            _isEnded = target >= MediaPlayer.NaturalDuration.TimeSpan.Subtract(TimeSpan.FromMilliseconds(100));
            CurrentTimeText.Text = FormatTime(target.TotalSeconds);
            UpdatePlayButtonVisual();
        }
    }

    private void OnFullscreenClick(object sender, RoutedEventArgs e) => FullscreenRequested?.Invoke();

    private void OnCloseClick(object sender, RoutedEventArgs e) => CloseRequested?.Invoke();

    private void OnOpenExternalClick(object sender, RoutedEventArgs e)
    {
        var ext = Path.GetExtension(_mediaPath);
        if (!PdfRichMediaService.IsSafeMediaExtension(ext))
        {
            MessageBox.Show(Window.GetWindow(this), $"出于安全限制，拒绝打开非允许的媒体格式「{ext}」。", "安全拦截", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }
        try
        {
            Process.Start(new ProcessStartInfo(_mediaPath) { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show(Window.GetWindow(this), $"无法打开外部播放器：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }
}
