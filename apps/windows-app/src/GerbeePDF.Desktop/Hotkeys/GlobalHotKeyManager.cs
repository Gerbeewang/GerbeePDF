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
        _source = null;
        _hwnd = IntPtr.Zero;
    }
}

/// <summary>
/// 老板键窗口显隐状态机：
/// - 隐藏：记住窗口状态（最大化 / 全屏）→ Hide() + ShowInTaskbar=false；托盘图标兜底（NotifyIcon）双击显示、右键显示/退出；
/// - 显示：ShowInTaskbar=true → Show() → 恢复状态 / 全屏 → Activate + SetForegroundWindow。
/// 隐藏后可通过：再按老板键 / 托盘图标双击或右键 / 再次启动程序（单实例转发）找回。
/// </summary>
public sealed class WindowVisibilityController : IDisposable
{
    private readonly Window _window;
    private System.Windows.Forms.NotifyIcon? _trayIcon;
    private bool _hiddenByBossKey;
    private WindowState _savedState = WindowState.Normal;
    private bool _savedFullScreen;
    private Rect _savedBounds;
    private Action? _beforeHideFullScreenRestore;
    private Action? _afterShowFullScreenRestore;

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
