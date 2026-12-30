// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Input;
using GerbeePDF.Desktop.Controls;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>全屏富媒体播放窗口（仅当用户主动点击「全屏」按钮或双击视频画面时打开，退出时把精确播放进度与状态还给内联播放器）。</summary>
public partial class FloatingMediaPlayerWindow : Window
{
    public InlineRichMediaPlayerControl.PlaybackSnapshot? FinalState { get; private set; }

    public FloatingMediaPlayerWindow(
        string title,
        string mediaPath,
        bool isAudio,
        InlineRichMediaPlayerControl.PlaybackSnapshot? initialState = null)
    {
        InitializeComponent();
        Icon = AppBrandIcons.GetWindowIcon();
        Title = "全屏播放 — " + title;
        PlayerHost.CloseRequested += RequestCloseWithCapture;
        PlayerHost.FullscreenRequested += RequestCloseWithCapture;
        Loaded += (_, _) => PlayerHost.Load(title, mediaPath, isAudio, isFullscreenMode: true, initialState: initialState);
    }

    private void RequestCloseWithCapture()
    {
        FinalState = PlayerHost.CaptureState();
        Close();
    }

    public void PausePlayback() => PlayerHost.PausePlayback();
    public void ResumePlayback() => PlayerHost.ResumePlayback();

    private void OnWindowKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            RequestCloseWithCapture();
            e.Handled = true;
        }
        else if (e.Key == Key.Space)
        {
            PlayerHost.TogglePlayPause();
            e.Handled = true;
        }
    }

    private void OnWindowClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        // 在窗口销毁和 MediaElement 卸载之前捕获实时播放进度，确保退出全屏后能精确衔接
        FinalState ??= PlayerHost.CaptureState();
    }

    private void OnWindowClosed(object sender, EventArgs e)
    {
        FinalState ??= PlayerHost.CaptureState();
        PlayerHost.DisposePlayer();
    }
}
