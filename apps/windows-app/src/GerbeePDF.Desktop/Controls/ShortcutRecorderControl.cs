// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 现代快捷键录制控件（WPF）：
/// - 已绑定时渲染为精致独立按键键帽（如 [Ctrl] + [Shift] + [M]）；
/// - 未绑定时渲染为虚线圆角按钮（如「点击设置」或老板键蓝色虚线框「点击录制」）；
/// - 点击即进入录制态，按下 Ctrl/Alt/Shift + Key 捕获组合；Esc 取消；Backspace/Delete 清除；
/// - 支持独立隐藏内置「清除」按钮（由表格「操作」列统一放置「清除」按钮）。
/// </summary>
public sealed class ShortcutRecorderControl : Border
{
    private readonly Button _button;
    private readonly Button _clearButton;
    private readonly TextBlock _message;
    private readonly Grid _buttonHost;
    private readonly Border _solidBg;
    private readonly Rectangle _dashedBorder;
    private readonly ContentPresenter _contentHost;

    private KeyChord? _chord;
    private bool _recording;
    private Window? _hookedWindow;
    private bool _showInlineClearButton = true;
    private bool _isBossKeyAccent;
    private string _placeholder = "点击设置";

    /// <summary>回调：传入新快捷键（null 表示清除），返回提交结果（冲突 / 非法时由父级提示）。</summary>
    public Func<KeyChord?, ShortcutMutationResult>? OnCommit { get; set; }

    public KeyChord? Chord
    {
        get => _chord;
        set { _chord = value; RefreshLabel(); }
    }

    public string Placeholder
    {
        get => _placeholder;
        set { _placeholder = value; RefreshLabel(); }
    }

    /// <summary>是否在本控件右侧显示内置「清除」按钮（表格式布局时可设为 false，由独立「操作」列提供清除）。</summary>
    public bool ShowInlineClearButton
    {
        get => _showInlineClearButton;
        set { _showInlineClearButton = value; RefreshLabel(); }
    }

    /// <summary>老板键蓝色虚线强调风格。</summary>
    public bool IsBossKeyAccent
    {
        get => _isBossKeyAccent;
        set { _isBossKeyAccent = value; RefreshLabel(); }
    }

    public ShortcutRecorderControl()
    {
        Background = Brushes.Transparent;
        HorizontalAlignment = HorizontalAlignment.Left;
        VerticalAlignment = VerticalAlignment.Center;

        var panel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };

        _solidBg = new Border
        {
            CornerRadius = new CornerRadius(8),
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(1),
            BorderBrush = Brushes.Transparent
        };
        _dashedBorder = new Rectangle
        {
            RadiusX = 8,
            RadiusY = 8,
            StrokeThickness = 1.2,
            StrokeDashArray = new DoubleCollection { 4, 3 },
            IsHitTestVisible = false,
            Visibility = Visibility.Collapsed
        };
        _contentHost = new ContentPresenter
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(12, 5, 12, 5)
        };
        _buttonHost = new Grid { MinHeight = 32 };
        _buttonHost.Children.Add(_solidBg);
        _buttonHost.Children.Add(_dashedBorder);
        _buttonHost.Children.Add(_contentHost);

        _button = new Button
        {
            Style = null,
            Focusable = true,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Cursor = Cursors.Hand,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(8)),
            Template = WinUiControls.CreateRoundedButtonTemplate(new CornerRadius(8)),
            Content = _buttonHost,
            ToolTip = "点击后按下新的快捷键组合；Esc 取消，Backspace/Delete 清除"
        };

        _clearButton = WinUiControls.MakeSecondaryButton("清除", null, radius: 7, padding: new Thickness(10, 4, 10, 4));
        _clearButton.Margin = new Thickness(8, 0, 0, 0);
        _clearButton.FontSize = 12;
        _clearButton.Visibility = Visibility.Collapsed;
        _clearButton.ToolTip = "清除该快捷键";

        _message = new TextBlock
        {
            Margin = new Thickness(8, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
            FontSize = 11.5,
            Foreground = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xDC, 0x26, 0x26))),
            TextWrapping = TextWrapping.Wrap,
            MaxWidth = 220,
            Visibility = Visibility.Collapsed
        };

        panel.Children.Add(_button);
        panel.Children.Add(_clearButton);
        panel.Children.Add(_message);
        Child = panel;

        _button.Click += (_, _) => ToggleRecording();
        _clearButton.Click += (_, _) =>
        {
            Submit(null);
            StopRecording();
        };
        _button.PreviewKeyDown += OnPreviewKeyDown;
        _button.LostKeyboardFocus += (_, _) => { if (_recording) StopRecording(); };
        Unloaded += (_, _) => StopRecording();
        RefreshLabel();
    }

    /// <summary>外部「操作」列触发清除该快捷键。</summary>
    public void ClearShortcut()
    {
        Submit(null);
        StopRecording();
    }

    private void RefreshLabel()
    {
        if (_recording)
        {
            _solidBg.Background = WinUiTokens.BrandBlueSoftBrush;
            _solidBg.BorderBrush = WinUiTokens.BrandBlueFocusBrush;
            _solidBg.BorderThickness = new Thickness(1.5);
            _dashedBorder.Visibility = Visibility.Collapsed;
            _buttonHost.MinWidth = _isBossKeyAccent ? 136 : 116;
            _contentHost.Margin = new Thickness(12, 5, 12, 5);
            _contentHost.Content = new TextBlock
            {
                Text = "请按下快捷键…",
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = WinUiTokens.BrandBlueBrush
            };
        }
        else if (_chord is not null)
        {
            _solidBg.Background = Brushes.Transparent;
            _solidBg.BorderBrush = Brushes.Transparent;
            _solidBg.BorderThickness = new Thickness(0);
            _dashedBorder.Visibility = Visibility.Collapsed;
            _buttonHost.MinWidth = 0;
            _contentHost.Margin = new Thickness(0);
            _contentHost.Content = WinUiControls.MakeKeyCapRow(_chord.DisplayString);
        }
        else
        {
            _solidBg.Background = _isBossKeyAccent ? WinUiTokens.SurfaceBrush : WinUiTokens.SurfaceSubtleBrush;
            _solidBg.BorderBrush = Brushes.Transparent;
            _solidBg.BorderThickness = new Thickness(0);
            _dashedBorder.Stroke = _isBossKeyAccent ? WinUiTokens.BrandBlueFocusBrush : WinUiTokens.BorderStrongBrush;
            _dashedBorder.Visibility = Visibility.Visible;
            _buttonHost.MinWidth = _isBossKeyAccent ? 136 : 112;
            _contentHost.Margin = new Thickness(14, 5, 14, 5);
            _contentHost.Content = new TextBlock
            {
                Text = _placeholder,
                FontSize = 12,
                FontWeight = _isBossKeyAccent ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = _isBossKeyAccent ? WinUiTokens.BrandBlueBrush : WinUiTokens.TextMutedBrush
            };
        }

        _clearButton.Visibility = _showInlineClearButton && _chord is not null && !_recording
            ? Visibility.Visible
            : Visibility.Collapsed;
    }

    private void ToggleRecording()
    {
        if (_recording) StopRecording();
        else StartRecording();
    }

    private void StartRecording()
    {
        if (_recording) return;
        _recording = true;
        _message.Text = "";
        _message.Visibility = Visibility.Collapsed;
        RefreshLabel();
        Hotkeys.BossKeyCoordinator.Shared.PauseForRecording();
        _hookedWindow = Window.GetWindow(this);
        if (_hookedWindow is not null)
        {
            _hookedWindow.PreviewKeyDown += OnWindowPreviewKeyDown;
            _hookedWindow.PreviewMouseDown += OnWindowPreviewMouseDown;
        }
    }

    private void StopRecording()
    {
        if (!_recording) return;
        _recording = false;
        if (_hookedWindow is not null)
        {
            _hookedWindow.PreviewKeyDown -= OnWindowPreviewKeyDown;
            _hookedWindow.PreviewMouseDown -= OnWindowPreviewMouseDown;
            _hookedWindow = null;
        }
        Hotkeys.BossKeyCoordinator.Shared.ResumeAfterRecording();
        RefreshLabel();
    }

    private void OnWindowPreviewMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (!_recording) return;
        if (!IsAncestorOf(e.OriginalSource as DependencyObject))
        {
            StopRecording();
        }
    }

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (!_recording) return;
        e.Handled = true;
    }

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (!_recording) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift
            or Key.LWin or Key.RWin or Key.CapsLock or Key.None)
        {
            e.Handled = true;
            return;
        }
        if (key == Key.Escape && (Keyboard.Modifiers & ~ModifierKeys.Shift) == 0)
        {
            e.Handled = true;
            StopRecording();
            return;
        }
        if ((key == Key.Back || key == Key.Delete) && Keyboard.Modifiers == 0)
        {
            e.Handled = true;
            Submit(null);
            StopRecording();
            return;
        }
        var mods = ShortcutModifiers.None;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) mods |= ShortcutModifiers.Control;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) mods |= ShortcutModifiers.Alt;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) mods |= ShortcutModifiers.Shift;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Windows))
        {
            e.Handled = true;
            ShowInlineError("包含 Win 键的组合为系统保留，请换 Ctrl / Alt 组合");
            return;
        }
        var chord = KeyCatalog.FromVirtualKey((int)KeyInterop.VirtualKeyFromKey(key), mods);
        if (chord is null)
        {
            e.Handled = true;
            ShowInlineError("暂不支持该按键，请换一个组合");
            return;
        }
        if (chord.ValidationError() is { } invalid)
        {
            e.Handled = true;
            ShowInlineError(invalid);
            return;
        }
        e.Handled = true;
        Submit(chord);
    }

    private void ShowInlineError(string text)
    {
        _message.Text = text;
        _message.Visibility = string.IsNullOrWhiteSpace(text) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Submit(KeyChord? chord)
    {
        if (OnCommit is null)
        {
            _chord = chord;
            RefreshLabel();
            return;
        }
        if (chord is not null)
        {
            var result = OnCommit(chord);
            if (result.Status == ShortcutMutationStatus.Invalid)
            {
                ShowInlineError(result.Reason ?? "无效的快捷键");
                return;
            }
            ShowInlineError("");
            _chord = result.Status == ShortcutMutationStatus.Success ? chord : _chord;
            StopRecording();
            RefreshLabel();
            return;
        }
        var clearResult = OnCommit(null);
        if (clearResult.Status == ShortcutMutationStatus.Success) _chord = null;
        ShowInlineError(clearResult.Reason ?? "");
        RefreshLabel();
    }
}
