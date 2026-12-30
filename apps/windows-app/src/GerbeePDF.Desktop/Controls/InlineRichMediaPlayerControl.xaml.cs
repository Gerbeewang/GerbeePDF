// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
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
    private bool _sliderPointerCaptured;
    private bool _suppressVolumeEvent;
    private bool _isFullscreenMode;
    private TimeSpan? _pendingInitialPosition;
    private bool _startPaused;
    private bool _disposed;
    private TimeSpan _lastKnownPosition = TimeSpan.Zero;
    private DateTime _seekHoldUntilUtc = DateTime.MinValue;
    private DateTime _lastScrubSeekUtc = DateTime.MinValue;
    private int _seekVerifySeq;
    private DispatcherTimer? _seekVerifyTimer;
    private bool _hadSingleClickToggle;
    private bool _wasPlayingBeforeSingleClick;
    private DateTime _lastSingleClickUtc = DateTime.MinValue;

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
            _lastKnownPosition = initialState.Position >= TimeSpan.Zero ? initialState.Position : TimeSpan.Zero;
            _startPaused = !initialState.IsPlaying;
            _rate = initialState.Rate > 0 ? initialState.Rate : 1.0;
            _volume = Math.Clamp(initialState.Volume, 0, 1);
            _isMuted = initialState.IsMuted;
        }
        else
        {
            _pendingInitialPosition = null;
            _lastKnownPosition = TimeSpan.Zero;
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
        TimeSpan pos = _lastKnownPosition;
        try
        {
            var live = MediaPlayer.Position;
            // 若窗口进入关闭/卸载阶段 MediaPlayer.Position 归零，则回退到最后一次有效播放位置，避免丢失进度
            if (live > TimeSpan.Zero || _lastKnownPosition == TimeSpan.Zero)
            {
                pos = live;
            }
        }
        catch { }
        return new PlaybackSnapshot(pos, _isPlaying && !_isEnded, _rate, _volume, _isMuted);
    }

    public void ApplyState(PlaybackSnapshot state)
    {
        if (_disposed) return;
        _rate = state.Rate > 0 ? state.Rate : 1.0;
        _volume = Math.Clamp(state.Volume, 0, 1);
        _isMuted = state.IsMuted;

        var targetPos = state.Position >= TimeSpan.Zero ? state.Position : TimeSpan.Zero;
        if (MediaPlayer.NaturalDuration.HasTimeSpan)
        {
            var dur = MediaPlayer.NaturalDuration.TimeSpan;
            if (targetPos > dur) targetPos = dur;
            _isEnded = targetPos >= dur.Subtract(TimeSpan.FromMilliseconds(150));
        }
        else
        {
            _isEnded = false;
        }

        _lastKnownPosition = targetPos;
        _seekHoldUntilUtc = DateTime.UtcNow.AddMilliseconds(360);

        _suppressVolumeEvent = true;
        VolumeSlider.Value = _isMuted ? 0 : _volume;
        _suppressVolumeEvent = false;
        BtnMute.Content = _isMuted || _volume <= 0.01 ? "🔇" : "🔊";
        BtnSpeed.Content = FormatRate(_rate);

        if (MediaPlayer.NaturalDuration.HasTimeSpan)
        {
            var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
            PositionSlider.Maximum = Math.Max(0.1, total);
            PositionSlider.Value = Math.Clamp(targetPos.TotalSeconds, 0, Math.Max(0.1, total));
            CurrentTimeText.Text = FormatTime(targetPos.TotalSeconds);
            TotalTimeText.Text = FormatTime(total);
        }

        var expectPlaying = state.IsPlaying && !_isEnded;
        try
        {
            MediaPlayer.Volume = _volume;
            MediaPlayer.IsMuted = _isMuted;
            if (expectPlaying)
            {
                // WPF MediaElement 从暂停态切回播放时，先 Play() 进入运行图再设置 Position，
                // 防止 WMP/DirectShow 在 Play() 时丢弃暂停态排队的 Seek 而倒回进入全屏前的旧位置。
                MediaPlayer.Play();
                MediaPlayer.SpeedRatio = _rate;
                MediaPlayer.Position = targetPos;
                _isPlaying = true;
                AudioStateText.Text = "正在播放音频";
            }
            else
            {
                MediaPlayer.Pause();
                MediaPlayer.SpeedRatio = _rate;
                MediaPlayer.Position = targetPos;
                _isPlaying = false;
                AudioStateText.Text = _isEnded ? "播放结束" : "已暂停";
            }
        }
        catch { }

        UpdatePlayButtonVisual();
        ScheduleSeekVerification(targetPos, expectPlaying);
    }

    private void ScheduleSeekVerification(TimeSpan targetPos, bool expectPlaying)
    {
        var seq = ++_seekVerifySeq;
        _seekVerifyTimer?.Stop();
        var t = new DispatcherTimer(DispatcherPriority.Normal) { Interval = TimeSpan.FromMilliseconds(130) };
        t.Tick += (_, _) =>
        {
            t.Stop();
            if (_disposed || _seekVerifySeq != seq || _sliderDragging) return;
            try
            {
                var cur = MediaPlayer.Position;
                if (expectPlaying)
                {
                    // 正常已前进约 0.13s；若倒退回更早位置（如进入全屏前的时间点）或偏差 > 1.2s，强制补一次定位
                    if (cur < targetPos - TimeSpan.FromMilliseconds(350) ||
                        Math.Abs((cur - targetPos).TotalSeconds) > 1.25)
                    {
                        MediaPlayer.Position = targetPos;
                        MediaPlayer.SpeedRatio = _rate;
                        MediaPlayer.Play();
                    }
                }
                else
                {
                    if (Math.Abs((cur - targetPos).TotalSeconds) > 0.35)
                    {
                        MediaPlayer.Position = targetPos;
                        MediaPlayer.Pause();
                    }
                }
            }
            catch { }
        };
        _seekVerifyTimer = t;
        t.Start();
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
        _seekVerifySeq++;
        _seekVerifyTimer?.Stop();
        _seekVerifyTimer = null;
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
        if (DateTime.UtcNow < _seekHoldUntilUtc) return;
        if (!MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
        var posTs = MediaPlayer.Position;
        _lastKnownPosition = posTs;
        var pos = posTs.TotalSeconds;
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
        TimeSpan? appliedInitial = null;
        if (_pendingInitialPosition is { } initPos && initPos >= TimeSpan.Zero)
        {
            appliedInitial = initPos;
            _lastKnownPosition = initPos;
            _seekHoldUntilUtc = DateTime.UtcNow.AddMilliseconds(300);
            try { MediaPlayer.Position = initPos; } catch { }
            _pendingInitialPosition = null;
        }
        if (_startPaused)
        {
            _startPaused = false;
            PausePlayback();
            if (appliedInitial is { } p0) ScheduleSeekVerification(p0, expectPlaying: false);
        }
        else
        {
            try { MediaPlayer.SpeedRatio = _rate; } catch { }
            _isPlaying = true;
            UpdatePlayButtonVisual();
            if (appliedInitial is { } p0) ScheduleSeekVerification(p0, expectPlaying: true);
        }
        if (MediaPlayer.NaturalDuration.HasTimeSpan)
        {
            var total = MediaPlayer.NaturalDuration.TimeSpan.TotalSeconds;
            var shown = (appliedInitial ?? MediaPlayer.Position).TotalSeconds;
            PositionSlider.Maximum = Math.Max(0.1, total);
            PositionSlider.Value = Math.Clamp(shown, 0, Math.Max(0.1, total));
            CurrentTimeText.Text = FormatTime(shown);
            TotalTimeText.Text = FormatTime(total);
        }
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
            _lastKnownPosition = MediaPlayer.NaturalDuration.TimeSpan;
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
            // 双击的第 1 下已经触发了 TogglePlayPause，切全屏前还原回双击前的播放/暂停状态
            if (_hadSingleClickToggle && (DateTime.UtcNow - _lastSingleClickUtc).TotalMilliseconds < 650)
            {
                _hadSingleClickToggle = false;
                if (_wasPlayingBeforeSingleClick && !_isPlaying) ResumePlayback();
                else if (!_wasPlayingBeforeSingleClick && _isPlaying) PausePlayback();
            }
            FullscreenRequested?.Invoke();
        }
        else if (e.ClickCount == 1)
        {
            _wasPlayingBeforeSingleClick = _isPlaying;
            _hadSingleClickToggle = true;
            _lastSingleClickUtc = DateTime.UtcNow;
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
        SeekToSeconds(next.TotalSeconds);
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

    private void OnVolumeSliderPreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (IsInsideThumb(e.OriginalSource as DependencyObject, VolumeHitArea)) return;
        var val = ComputeSliderValueAtPoint(VolumeSlider, e.GetPosition(VolumeSlider));
        VolumeSlider.Value = val;
        e.Handled = true;
    }

    private void OnSliderPreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _seekVerifySeq++;
        _seekVerifyTimer?.Stop();

        // 若直接点在滑块圆点（Thumb）上，交给 Thumb 正常拖动；点在时间线轨道任意位置则立即精准跳转并支持顺势拖拽
        if (IsInsideThumb(e.OriginalSource as DependencyObject, TimelineHitArea))
        {
            _sliderDragging = true;
            return;
        }

        _sliderDragging = true;
        _sliderPointerCaptured = true;
        var targetSec = ComputeSliderValueAtPoint(PositionSlider, e.GetPosition(PositionSlider));
        PositionSlider.Value = targetSec;
        SeekToSeconds(targetSec);
        TimelineHitArea.CaptureMouse();
        e.Handled = true;
    }

    private void OnSliderPreviewMouseMove(object sender, MouseEventArgs e)
    {
        if (!_sliderPointerCaptured || e.LeftButton != MouseButtonState.Pressed) return;
        var targetSec = ComputeSliderValueAtPoint(PositionSlider, e.GetPosition(PositionSlider));
        PositionSlider.Value = targetSec;
        CurrentTimeText.Text = FormatTime(targetSec);
        if ((DateTime.UtcNow - _lastScrubSeekUtc).TotalMilliseconds >= 60)
        {
            _lastScrubSeekUtc = DateTime.UtcNow;
            SeekToSeconds(targetSec);
        }
        e.Handled = true;
    }

    private void OnSliderPreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (_sliderPointerCaptured)
        {
            var targetSec = ComputeSliderValueAtPoint(PositionSlider, e.GetPosition(PositionSlider));
            PositionSlider.Value = targetSec;
            _sliderPointerCaptured = false;
            _sliderDragging = false;
            if (TimelineHitArea.IsMouseCaptured) TimelineHitArea.ReleaseMouseCapture();
            SeekToSeconds(targetSec);
            e.Handled = true;
            return;
        }
        CommitSliderSeek();
    }

    private void OnSliderThumbDragStarted(object sender, DragStartedEventArgs e)
    {
        _seekVerifySeq++;
        _seekVerifyTimer?.Stop();
        _sliderDragging = true;
    }

    private void OnSliderThumbDragDelta(object sender, DragDeltaEventArgs e)
    {
        if (!_sliderDragging) return;
        CurrentTimeText.Text = FormatTime(PositionSlider.Value);
    }

    private void OnSliderThumbDragCompleted(object sender, DragCompletedEventArgs e) => CommitSliderSeek();

    private void OnSliderLostMouseCapture(object sender, MouseEventArgs e)
    {
        if (_sliderPointerCaptured)
        {
            _sliderPointerCaptured = false;
            _sliderDragging = false;
            SeekToSeconds(PositionSlider.Value);
            return;
        }
        CommitSliderSeek();
    }

    private void CommitSliderSeek()
    {
        if (!_sliderDragging) return;
        _sliderDragging = false;
        SeekToSeconds(PositionSlider.Value);
    }

    private void SeekToSeconds(double seconds)
    {
        if (_disposed || !MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var total = MediaPlayer.NaturalDuration.TimeSpan;
        var clamped = Math.Clamp(seconds, 0, Math.Max(0, total.TotalSeconds));
        var target = TimeSpan.FromSeconds(clamped);
        _lastKnownPosition = target;
        _seekHoldUntilUtc = DateTime.UtcNow.AddMilliseconds(220);
        try { MediaPlayer.Position = target; } catch { }
        _isEnded = target >= total.Subtract(TimeSpan.FromMilliseconds(100));
        PositionSlider.Maximum = Math.Max(0.1, total.TotalSeconds);
        PositionSlider.Value = clamped;
        CurrentTimeText.Text = FormatTime(clamped);
        TotalTimeText.Text = FormatTime(total.TotalSeconds);
        UpdatePlayButtonVisual();
    }

    private static bool IsInsideThumb(DependencyObject? source, DependencyObject stopAt)
    {
        var cur = source;
        while (cur != null && !ReferenceEquals(cur, stopAt))
        {
            if (cur is Thumb) return true;
            cur = VisualTreeHelper.GetParent(cur);
        }
        return false;
    }

    private static double ComputeSliderValueAtPoint(Slider slider, Point ptInSlider)
    {
        var min = slider.Minimum;
        var max = slider.Maximum;
        if (max <= min) return min;
        if (slider.Template?.FindName("PART_Track", slider) is Track track && track.ActualWidth > 1)
        {
            var ptInTrack = slider.TranslatePoint(ptInSlider, track);
            var raw = track.ValueFromPoint(ptInTrack);
            if (!double.IsNaN(raw) && !double.IsInfinity(raw))
                return Math.Clamp(raw, min, max);
        }
        var ratio = Math.Clamp(ptInSlider.X / Math.Max(1.0, slider.ActualWidth), 0.0, 1.0);
        return min + ratio * (max - min);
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
