// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 快捷键录制控件（WPF）：
/// - 点击进入录制态，按下 Ctrl/Alt/Shift + Key 捕获组合；Esc 取消；Backspace/Delete 清除；
/// - 过滤单独修饰键；非法组合 / 系统保留键原地提示；显示格式 Ctrl+Alt+Shift+Key。
/// </summary>
public sealed class ShortcutRecorderControl : Border
{
    private readonly Button _button;
    private readonly Button _clearButton;
    private readonly TextBlock _message;
    private KeyChord? _chord;
    private bool _recording;
    private Window? _hookedWindow;

    /// <summary>回调：传入新快捷键（null 表示清除），返回提交结果（冲突 / 非法时由父级提示）。</summary>
    public Func<KeyChord?, ShortcutMutationResult>? OnCommit { get; set; }

    public KeyChord? Chord
    {
        get => _chord;
        set { _chord = value; RefreshLabel(); }
    }

    public string Placeholder { get; set; } = "未设置";

    public ShortcutRecorderControl()
    {
        Background = Brushes.Transparent;
        Child = BuildLayout(out _button, out _clearButton, out _message);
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

    private UIElement BuildLayout(out Button button, out Button clearButton, out TextBlock message)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal };
        button = new Button
        {
            MinWidth = 112,
            Padding = new Thickness(8, 3, 8, 3),
            FontFamily = new FontFamily("Consolas, Microsoft YaHei UI"),
            FontSize = 12.5,
            Focusable = true,
            Content = Placeholder,
            ToolTip = "点击后按下新的快捷键组合；Esc 取消，Backspace/Delete 清除",
        };
        clearButton = new Button
        {
            Content = "清除",
            Margin = new Thickness(6, 0, 0, 0),
            Padding = new Thickness(7, 3, 7, 3),
            Visibility = Visibility.Collapsed,
            ToolTip = "清除该快捷键",
        };
        message = new TextBlock
        {
            Margin = new Thickness(8, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
            FontSize = 11.5,
            Foreground = new SolidColorBrush(Color.FromRgb(200, 40, 40)),
            TextWrapping = TextWrapping.Wrap,
            MaxWidth = 220,
        };
        panel.Children.Add(button);
        panel.Children.Add(clearButton);
        panel.Children.Add(message);
        return panel;
    }

    private void RefreshLabel()
    {
        if (_recording)
        {
            _button.Content = "请按下快捷键…";
            _button.Foreground = new SolidColorBrush(Color.FromRgb(0, 103, 192));
        }
        else
        {
            _button.Content = _chord?.DisplayString ?? Placeholder;
            _button.Foreground = _chord is not null ? Brushes.Black : Brushes.Gray;
        }
        _clearButton.Visibility = _chord is not null && !_recording ? Visibility.Visible : Visibility.Collapsed;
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
        _button.Content = "请按下快捷键…";
        _button.Foreground = new SolidColorBrush(Color.FromRgb(0, 103, 192));
        _clearButton.Visibility = Visibility.Collapsed;
        Hotkeys.BossKeyCoordinator.Shared.PauseForRecording();
        // 捕获后续按键（不依赖焦点落在按钮上）：在窗口级别挂临时 PreviewKeyDown，并保存句柄确保 Unloaded 时摘钩（W-13）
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
        // 点击录制控件之外区域取消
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
        // 修饰键本身：继续等待主键
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift
            or Key.LWin or Key.RWin or Key.CapsLock or Key.None)
        {
            e.Handled = true;
            return;
        }
        // Esc 取消
        if (key == Key.Escape && (Keyboard.Modifiers & ~ModifierKeys.Shift) == 0)
        {
            e.Handled = true;
            StopRecording();
            return;
        }
        // Backspace / Delete 清除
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
        // 忽略 Win 修饰（Win+L 等为系统保留）
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Windows))
        {
            e.Handled = true;
            _message.Text = "包含 Win 键的组合为系统保留，请换 Ctrl / Alt 组合";
            return;
        }
        var chord = KeyCatalog.FromVirtualKey((int)KeyInterop.VirtualKeyFromKey(key), mods);
        if (chord is null)
        {
            e.Handled = true;
            _message.Text = "暂不支持该按键，请换一个组合";
            return;
        }
        if (chord.ValidationError() is { } invalid)
        {
            e.Handled = true;
            _message.Text = invalid;
            return;
        }
        e.Handled = true;
        Submit(chord);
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
                _message.Text = result.Reason ?? "无效的快捷键";
                return; // 保持录制态，允许重按
            }
            _message.Text = "";
            _chord = result.Status == ShortcutMutationStatus.Success ? chord : _chord;
            StopRecording();
            RefreshLabel();
            return;
        }
        var clearResult = OnCommit(null);
        if (clearResult.Status == ShortcutMutationStatus.Success) _chord = null;
        _message.Text = clearResult.Reason ?? "";
        RefreshLabel();
    }
}
