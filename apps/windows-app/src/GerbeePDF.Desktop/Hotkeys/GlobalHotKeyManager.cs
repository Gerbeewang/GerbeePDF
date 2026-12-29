// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop.Hotkeys;

/// <summary>
/// 老板键（隐藏 / 显示窗口）全局热键：Win32 RegisterHotKey + HwndSource.AddHook 处理 WM_HOTKEY。
/// 只注册 1 个系统热键；失败给出明确错误（如 1409 被其他程序占用）。
/// </summary>
public sealed class GlobalHotKeyManager : IDisposable
{
    private const int WM_HOTKEY = 0x0312;
    private const uint MOD_NOREPEAT = 0x4000;
    private const int ERROR_HOTKEY_ALREADY_REGISTERED = 1409;
    private const int HotKeyId = 0x4750; // 'GP'

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private IntPtr _hwnd;
    private HwndSource? _source;
    private bool _hooked;
    private bool _registered;
    public KeyChord? RegisteredChord { get; private set; }
    /// <summary>热键按下回调（主线程）。</summary>
    public Action? Pressed { get; set; }

    public void Attach(Window window)
    {
        var helper = new WindowInteropHelper(window);
        _hwnd = helper.EnsureHandle();
        if (_source is null)
        {
            _source = HwndSource.FromHwnd(_hwnd);
            if (_source is not null && !_hooked)
            {
                _source.AddHook(WndProc);
                _hooked = true;
            }
        }
    }

    /// <summary>附着到独立的消息专用隐藏 HwndSource（多窗口共用唯一全局热键，关窗不失效，W-03）。</summary>
    public void AttachMessageOnly()
    {
        if (_hwnd != IntPtr.Zero) return;
        var parameters = new HwndSourceParameters("GerbeePDF_BossKey_Sink")
        {
            Width = 0,
            Height = 0,
            PositionX = 0,
            PositionY = 0,
            WindowStyle = 0,
            ParentWindow = new IntPtr(-3) // HWND_MESSAGE
        };
        _source = new HwndSource(parameters);
        _hwnd = _source.Handle;
        _source.AddHook(WndProc);
        _hooked = true;
    }

    /// <summary>注册 / 更换老板键；先注销旧热键再注册新热键。失败返回可展示的错误信息。</summary>
    public string? Register(KeyChord chord)
    {
        if (_hwnd == IntPtr.Zero) return "尚未初始化窗口句柄";
        if (_registered && RegisteredChord?.CanonicalId == chord.CanonicalId) return null;
        Unregister();

        if (chord.ValidationError() is { } invalid) return invalid;
        var mods = chord.Win32Modifiers | MOD_NOREPEAT;
        if (!RegisterHotKey(_hwnd, HotKeyId, mods, (uint)chord.VirtualKey))
        {
            var err = Marshal.GetLastWin32Error();
            if (err == ERROR_HOTKEY_ALREADY_REGISTERED)
                return $"「{chord.DisplayString}」已被其他程序占用，请换一个组合（例如 Ctrl+Alt+H）";
            return $"注册老板键失败（错误码 {err}），请换一个组合";
        }
        _registered = true;
        RegisteredChord = chord;
        return null;
    }

    public void Unregister()
    {
        if (_registered && _hwnd != IntPtr.Zero)
        {
            UnregisterHotKey(_hwnd, HotKeyId);
        }
        _registered = false;
        RegisteredChord = null;
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WM_HOTKEY && wParam.ToInt32() == HotKeyId)
        {
            Pressed?.Invoke();
            handled = true;
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        Unregister();
        if (_source is not null && _hooked)
        {
            _source.RemoveHook(WndProc);
            _hooked = false;
        }
        try { _source?.Dispose(); } catch { }
        _source = null;
        _hwnd = IntPtr.Zero;
    }
}

/// <summary>
/// 应用级多窗口老板键协调器（W-03）：
/// - 单一消息专用 HwndSource 持有唯一 Win32 全局热键（多窗口零 1409 冲突，关闭任意窗口热键不丢）；
/// - 隐藏/恢复 WorkspaceWindowRegistry 中的全部存活窗口（保留各窗口全屏/最大化/位置状态）；
/// - 恢复或退出时清理托盘图标与 GDI Icon 句柄，无句柄泄漏；
/// - 录制快捷键期间临时暂停全局热键，防止原老板键劫持录制。
/// </summary>
public sealed class BossKeyCoordinator : IDisposable
{
    public static BossKeyCoordinator Shared { get; } = new();

    private readonly GlobalHotKeyManager _hotKey = new();
    private readonly Dictionary<MainWindow, SavedWindowState> _hiddenStates = new();
    private System.Windows.Forms.NotifyIcon? _trayIcon;
    private System.Drawing.Icon? _ownedTrayIcon;
    private bool _initialized;
    private bool _hiddenByBossKey;
    private int _pauseDepth;

    private sealed record SavedWindowState(WindowState State, bool WasFullScreen, Rect Bounds);

    public bool IsHiddenByBossKey => _hiddenByBossKey;
    public string? StatusMessage { get; private set; }

    private BossKeyCoordinator()
    {
        _hotKey.Pressed = () =>
        {
            if (_pauseDepth > 0) return;
            ToggleAll();
        };
    }

    public void EnsureInitialized()
    {
        if (_initialized) return;
        _initialized = true;
        _hotKey.AttachMessageOnly();
        CommandShortcutService.Local.Changed += OnShortcutConfigChanged;
        ReapplyBossKey();
    }

    public void PauseForRecording()
    {
        _pauseDepth++;
        if (_pauseDepth == 1) _hotKey.Unregister();
    }

    public void ResumeAfterRecording()
    {
        if (_pauseDepth > 0) _pauseDepth--;
        if (_pauseDepth == 0) ReapplyBossKey();
    }

    private void OnShortcutConfigChanged()
    {
        var dispatcher = Application.Current?.Dispatcher;
        if (dispatcher is null) return;
        dispatcher.BeginInvoke(() =>
        {
            if (_pauseDepth == 0) ReapplyBossKey();
            Dialogs.SettingsAndAboutDialogs.NotifyShortcutsChanged();
        });
    }

    public void ReapplyBossKey()
    {
        EnsureInitialized();
        var chord = CommandShortcutService.Local.BossKey;
        if (chord is null)
        {
            _hotKey.Unregister();
            StatusMessage = null;
            return;
        }
        StatusMessage = _hotKey.Register(chord);
    }

    public void ToggleAll()
    {
        var windows = WorkspaceWindowRegistry.Shared.Windows.ToList();
        if (_hiddenByBossKey || (windows.Count > 0 && windows.All(w => !w.IsVisible)))
        {
            ShowAll();
        }
        else
        {
            HideAll();
        }
    }

    public void HideAll()
    {
        if (_hiddenByBossKey) return;
        var windows = WorkspaceWindowRegistry.Shared.Windows.Where(w => w.IsLoaded).ToList();
        if (windows.Count == 0) return;
        _hiddenStates.Clear();
        foreach (var w in windows)
        {
            if (!w.IsVisible) continue;
            var wasFull = w.IsFullScreenMode;
            var saved = new SavedWindowState(w.WindowState, wasFull, new Rect(w.Left, w.Top, w.Width, w.Height));
            _hiddenStates[w] = saved;
            if (wasFull) w.ExitFullScreenForBossKey();
            w.ShowInTaskbar = false;
            w.Hide();
        }
        if (_hiddenStates.Count == 0) return;
        _hiddenByBossKey = true;
        EnsureTrayIcon();
    }

    public void ShowAll()
    {
        var liveWindows = WorkspaceWindowRegistry.Shared.Windows.Where(w => w.IsLoaded).ToList();
        _hiddenByBossKey = false;
        CleanupTray();

        MainWindow? toFocus = WorkspaceWindowRegistry.Shared.LastActive;
        var targets = _hiddenStates.Count > 0
            ? _hiddenStates.Keys.Where(w => liveWindows.Contains(w)).ToList()
            : liveWindows;

        foreach (var w in targets)
        {
            w.ShowInTaskbar = true;
            w.Show();
            if (_hiddenStates.TryGetValue(w, out var saved))
            {
                if (saved.State == WindowState.Maximized)
                {
                    w.WindowState = WindowState.Maximized;
                }
                else
                {
                    w.WindowState = WindowState.Normal;
                    w.Left = saved.Bounds.Left;
                    w.Top = saved.Bounds.Top;
                    w.Width = saved.Bounds.Width;
                    w.Height = saved.Bounds.Height;
                }
                if (saved.WasFullScreen) w.EnterFullScreenForBossKey();
            }
            else if (w.WindowState == WindowState.Minimized)
            {
                w.WindowState = WindowState.Normal;
            }
        }
        _hiddenStates.Clear();

        toFocus = (toFocus is not null && liveWindows.Contains(toFocus)) ? toFocus : targets.LastOrDefault();
        if (toFocus is not null)
        {
            toFocus.Activate();
            ForceForeground(toFocus);
        }
    }

    public void NoteExternallyShown()
    {
        if (!_hiddenByBossKey) return;
        if (WorkspaceWindowRegistry.Shared.Windows.Any(w => w.IsVisible))
        {
            _hiddenByBossKey = false;
            foreach (var w in _hiddenStates.Keys)
            {
                try { w.ShowInTaskbar = true; } catch { }
            }
            _hiddenStates.Clear();
            CleanupTray();
        }
    }

    private void EnsureTrayIcon()
    {
        if (_trayIcon is not null) return;
        try
        {
            System.Drawing.Icon? extracted = null;
            var exePath = System.Diagnostics.Process.GetCurrentProcess().MainModule?.FileName;
            if (!string.IsNullOrWhiteSpace(exePath))
                extracted = System.Drawing.Icon.ExtractAssociatedIcon(exePath);
            _ownedTrayIcon = extracted;
            _trayIcon = new System.Windows.Forms.NotifyIcon
            {
                Icon = extracted ?? System.Drawing.SystemIcons.Application,
                Text = "GerbeePDF（老板键已隐藏，双击显示）",
                Visible = true,
            };
            var menu = new System.Windows.Forms.ContextMenuStrip();
            menu.Items.Add("显示窗口", null, (_, _) => Application.Current?.Dispatcher.BeginInvoke(ShowAll));
            menu.Items.Add("退出 GerbeePDF", null, (_, _) => Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                ShowAll();
                foreach (var w in WorkspaceWindowRegistry.Shared.Windows.ToList())
                {
                    w.Close();
                }
            }));
            _trayIcon.ContextMenuStrip = menu;
            _trayIcon.DoubleClick += (_, _) => Application.Current?.Dispatcher.BeginInvoke(ShowAll);
        }
        catch
        {
            CleanupTray();
        }
    }

    private void CleanupTray()
    {
        if (_trayIcon is not null)
        {
            try
            {
                _trayIcon.Visible = false;
                _trayIcon.ContextMenuStrip?.Dispose();
                _trayIcon.Dispose();
            }
            catch { }
            _trayIcon = null;
        }
        if (_ownedTrayIcon is not null)
        {
            try { _ownedTrayIcon.Dispose(); } catch { }
            _ownedTrayIcon = null;
        }
    }

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    private static void ForceForeground(Window window)
    {
        try
        {
            var hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd != IntPtr.Zero) SetForegroundWindow(hwnd);
        }
        catch { }
    }

    public void Dispose()
    {
        if (_initialized)
        {
            CommandShortcutService.Local.Changed -= OnShortcutConfigChanged;
            _initialized = false;
        }
        CleanupTray();
        _hiddenStates.Clear();
        _hotKey.Dispose();
    }
}

/// <summary>
/// 兼容保留单窗显隐类（主流程已由 <see cref="BossKeyCoordinator"/> 统一接管）。
/// </summary>
public sealed class WindowVisibilityController : IDisposable
{
    private readonly Window _window;
    private System.Windows.Forms.NotifyIcon? _trayIcon;
    private bool _hiddenByBossKey;
    private WindowState _savedState = WindowState.Normal;
    private bool _savedFullScreen;
    private Rect _savedBounds;

    public bool IsHiddenByBossKey => _hiddenByBossKey;

    public WindowVisibilityController(Window window)
    {
        _window = window;
    }

    /// <summary>可选：注入全屏状态读写（由 MainWindow 提供，避免 Desktop 循环依赖）。</summary>
    public void BindFullScreen(Func<bool> isFullScreen, Action exitFullScreen, Action enterFullScreen)
    {
        _isFullScreen = isFullScreen;
        _exitFullScreen = exitFullScreen;
        _enterFullScreen = enterFullScreen;
    }

    private Func<bool>? _isFullScreen;
    private Action? _exitFullScreen;
    private Action? _enterFullScreen;

    public void Toggle()
    {
        if (_hiddenByBossKey || !_window.IsVisible)
        {
            Show();
        }
        else
        {
            Hide();
        }
    }

    public void Hide()
    {
        if (_hiddenByBossKey) return;
        _savedFullScreen = _isFullScreen?.Invoke() ?? false;
        _savedState = _window.WindowState;
        _savedBounds = new Rect(_window.Left, _window.Top, _window.Width, _window.Height);
        if (_savedFullScreen) _exitFullScreen?.Invoke();
        _hiddenByBossKey = true;
        _window.ShowInTaskbar = false;
        _window.Hide();
        EnsureTrayIcon();
    }

    public void Show()
    {
        if (!_hiddenByBossKey && _window.IsVisible)
        {
            _window.Activate();
            ForceForeground();
            return;
        }
        _hiddenByBossKey = false;
        _window.ShowInTaskbar = true;
        _window.Show();
        if (_savedState == WindowState.Maximized)
        {
            _window.WindowState = WindowState.Maximized;
        }
        else
        {
            _window.WindowState = WindowState.Normal;
            _window.Left = _savedBounds.Left;
            _window.Top = _savedBounds.Top;
            _window.Width = _savedBounds.Width;
            _window.Height = _savedBounds.Height;
        }
        if (_savedFullScreen) _enterFullScreen?.Invoke();
        _window.Activate();
        ForceForeground();
    }

    /// <summary>系统外部恢复（任务栏 / 托盘 / 再次激活）时清理隐藏标记。</summary>
    public void NoteExternallyShown()
    {
        if (_hiddenByBossKey && _window.IsVisible)
        {
            _hiddenByBossKey = false;
            _window.ShowInTaskbar = true;
        }
    }

    private void EnsureTrayIcon()
    {
        if (_trayIcon is not null) return;
        try
        {
            var icon = _window.Icon is not null ? System.Drawing.Icon.ExtractAssociatedIcon(System.Diagnostics.Process.GetCurrentProcess().MainModule?.FileName ?? "") ?? System.Drawing.SystemIcons.Application : System.Drawing.SystemIcons.Application;
            _trayIcon = new System.Windows.Forms.NotifyIcon
            {
                Icon = icon,
                Text = "GerbeePDF（老板键已隐藏，双击显示）",
                Visible = true,
            };
            var menu = new System.Windows.Forms.ContextMenuStrip();
            menu.Items.Add("显示主窗口", null, (_, _) => _window.Dispatcher.Invoke(Show));
            menu.Items.Add("退出 GerbeePDF", null, (_, _) => _window.Dispatcher.Invoke(() =>
            {
                CleanupTray();
                _window.Close();
            }));
            _trayIcon.ContextMenuStrip = menu;
            _trayIcon.DoubleClick += (_, _) => _window.Dispatcher.Invoke(Show);
        }
        catch
        {
            _trayIcon = null;
        }
    }

    private void CleanupTray()
    {
        if (_trayIcon is null) return;
        try
        {
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }
        catch { }
        _trayIcon = null;
    }

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    private void ForceForeground()
    {
        try
        {
            var hwnd = new WindowInteropHelper(_window).Handle;
            if (hwnd != IntPtr.Zero) SetForegroundWindow(hwnd);
        }
        catch { }
    }

    public void Dispose()
    {
        CleanupTray();
    }
}
