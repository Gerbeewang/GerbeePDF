// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Hotkeys;
using Wpf.Ui.Appearance;

namespace GerbeePDF.Desktop;

public partial class App : Application
{
    private const string PipeName = "GerbeePDF_SingleInstance_Pipe_v1";
    private Mutex? _instanceMutex;
    private CancellationTokenSource? _pipeCts;
    private MainWindow? _mainWindow;
    /// <summary>聚合资源管理器多选右键并发发来的 --action merge / batchprint 参数，避免弹出 N 个叠层对话框（W-17）。</summary>
    private readonly Dictionary<string, List<string>> _coalescedActionFiles = new(StringComparer.OrdinalIgnoreCase);
    private DispatcherTimer? _coalesceTimer;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        WindowsCjkFontResolver.EnsureRegistered();
        PdfRenderService.EnsureInitialized();
        var isGuardMode = e.Args.Any(a => a.Equals(DefaultAppGuardService.GuardArgument, StringComparison.OrdinalIgnoreCase));
        // 自动向当前用户注册 Windows「默认应用 / 打开方式」能力（仅 HKCU），并按 Issue #33 自动设为默认 PDF 打开方式
        try
        {
            var exe = Environment.ProcessPath;
            if (!string.IsNullOrWhiteSpace(exe) && exe.EndsWith("GerbeePDF.exe", StringComparison.OrdinalIgnoreCase))
            {
                ExplorerContextMenuService.EnsureDefaultAppRegistered(exe);
                // Issue #33：每周巡查模式（默认开启）；巡查模式参数本身会在下方同步执行一次后退出，避免并发双跑
                if (!isGuardMode)
                {
                    var guardSettings = DefaultAppGuardService.LoadSettings();
                    if (guardSettings.Enabled)
                    {
                        _ = Task.Run(() => DefaultAppGuardService.RunGuard(exe));
                    }
                }
            }
        }
        catch { }
        // #31 批量打印：清理上次异常退出遗留的超过 24 小时的系统临时目录批量打印临时 PDF
        try { BatchPrintPlan.CleanupStaleTemporaryFiles(TimeSpan.FromHours(24)); } catch { }

        // Issue #33：每周定时巡查入口（由 Windows 计划任务以 --guard-default-app 参数拉起）：
        // 检查并改回默认打开方式，完成后直接退出，不显示主窗口。
        if (isGuardMode)
        {
            try
            {
                var exe = Environment.ProcessPath;
                if (!string.IsNullOrWhiteSpace(exe) && exe.EndsWith("GerbeePDF.exe", StringComparison.OrdinalIgnoreCase))
                {
                    DefaultAppGuardService.RunGuard(exe);
                }
            }
            catch { }
            Shutdown(0);
            return;
        }

        // 全局异常兜底：AI 助手等面板大量使用 async void 事件处理器，异常不会回到调用方；
        // 未注册时任何一次 IO 失败（导出到只读目录、磁盘满）都会直接杀掉整个应用。
        DispatcherUnhandledException += (_, args) =>
        {
            try { AiPaths.Log("未处理异常: " + args.Exception); } catch { }
            MessageBox.Show("发生未预期错误：" + args.Exception.Message, "GerbeePDF",
                MessageBoxButton.OK, MessageBoxImage.Error);
            args.Handled = true; // 不让整个应用退出
        };
        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
        {
            try { AiPaths.Log("后台线程未处理异常: " + args.ExceptionObject); } catch { }
        };
        TaskScheduler.UnobservedTaskException += (_, args) =>
        {
            try { AiPaths.Log("未观察任务异常: " + args.Exception); } catch { }
            args.SetObserved();
        };

        // 若已有实例正在运行：无参数时唤醒（找回老板键隐藏窗口，W-03），带参数时转发给现有主窗口处理
        _instanceMutex = new Mutex(true, "Local\\GerbeePDF_SingleInstance_Mutex_v1", out var createdNew);
        if (!createdNew)
        {
            var payloadArgs = e.Args.Length > 0 ? e.Args : ["--wake"];
            if (TryForwardArgsToRunningInstance(payloadArgs))
            {
                Shutdown(0);
                return;
            }
        }

        _mainWindow = new MainWindow();
        MainWindow = _mainWindow;
        var savedTheme = PdfAppearanceService.Load().Theme;
        ApplicationThemeManager.Apply(savedTheme == AppAppearanceMode.Dark
            ? ApplicationTheme.Dark
            : (savedTheme == AppAppearanceMode.Light
                ? ApplicationTheme.Light
                : (ApplicationThemeManager.GetSystemTheme() == SystemTheme.Dark ? ApplicationTheme.Dark : ApplicationTheme.Light)));
        _mainWindow.Show();

        if (createdNew)
        {
            StartPipeServer();
        }

        if (e.Args.Length > 0)
        {
            _mainWindow.Dispatcher.BeginInvoke(() => _mainWindow.HandleExternalArgs(e.Args));
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _pipeCts?.Cancel();
        _pipeCts?.Dispose();
        try { BossKeyCoordinator.Shared.Dispose(); } catch { }
        // 主动终止本地大模型推理进程，避免退出后留下占用数 GB 内存的 llama-server / LLMHelper。
        try { AiLocalLlmService.Shared.Dispose(); } catch { }
        try { _instanceMutex?.ReleaseMutex(); } catch { }
        _instanceMutex?.Dispose();
        base.OnExit(e);
    }

    private static bool TryForwardArgsToRunningInstance(string[] args)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            client.Connect(1200);
            var json = JsonSerializer.Serialize(args);
            var bytes = Encoding.UTF8.GetBytes(json);
            client.Write(bytes, 0, bytes.Length);
            client.Flush();
            return true;
        }
        catch
        {
            return false;
        }
    }

    private void StartPipeServer()
    {
        _pipeCts = new CancellationTokenSource();
        var token = _pipeCts.Token;
        Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                try
                {
                    await using var server = new NamedPipeServerStream(PipeName, PipeDirection.In, 4, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                    await server.WaitForConnectionAsync(token);
                    using var reader = new StreamReader(server, Encoding.UTF8);
                    var payload = await reader.ReadToEndAsync(token);
                    var forwarded = JsonSerializer.Deserialize<string[]>(payload);
                    if (forwarded is { Length: > 0 })
                    {
                        // 必须先切回 UI 线程再读取 WorkspaceWindowRegistry 与窗口状态（W-17）
                        _ = Dispatcher.BeginInvoke(() => HandleForwardedArgsOnUiThread(forwarded));
                    }
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                catch
                {
                    await Task.Delay(250, token);
                }
            }
        }, token);
    }

    private void HandleForwardedArgsOnUiThread(string[] forwarded)
    {
        // W-03：若此前通过老板键隐藏了窗口，先统一恢复显示
        if (BossKeyCoordinator.Shared.IsHiddenByBossKey)
        {
            BossKeyCoordinator.Shared.ShowAll();
        }
        var targetWindow = WorkspaceWindowRegistry.Shared.ActiveWindow ?? _mainWindow;
        if (targetWindow is null) return;

        if (targetWindow.WindowState == WindowState.Minimized)
            targetWindow.WindowState = WindowState.Normal;
        targetWindow.Topmost = true;
        targetWindow.Activate();
        targetWindow.Topmost = false;

        if (forwarded.Length == 1 && forwarded[0].Equals("--wake", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        // W-17：资源管理器多选右键触发 merge / batchprint 时会并发拉起多个子进程，合并 250ms 内到达的文件再弹出单个对话框
        string? action = null;
        var files = new List<string>();
        for (var i = 0; i < forwarded.Length; i++)
        {
            if (forwarded[i].Equals("--action", StringComparison.OrdinalIgnoreCase) && i + 1 < forwarded.Length)
                action = forwarded[++i].ToLowerInvariant();
            else if (File.Exists(forwarded[i]) || Directory.Exists(forwarded[i]))
                files.Add(forwarded[i]);
        }

        if (action is "merge" or "batchprint" && files.Count > 0)
        {
            if (!_coalescedActionFiles.TryGetValue(action, out var bucket))
            {
                bucket = new List<string>();
                _coalescedActionFiles[action] = bucket;
            }
            foreach (var f in files)
            {
                if (!bucket.Contains(f, StringComparer.OrdinalIgnoreCase)) bucket.Add(f);
            }
            if (_coalesceTimer is null)
            {
                _coalesceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(260) };
                _coalesceTimer.Tick += (_, _) => FlushCoalescedActions();
            }
            _coalesceTimer.Stop();
            _coalesceTimer.Start();
            return;
        }

        targetWindow.HandleExternalArgs(forwarded);
    }

    private void FlushCoalescedActions()
    {
        _coalesceTimer?.Stop();
        var pending = _coalescedActionFiles.ToList();
        _coalescedActionFiles.Clear();
        var targetWindow = WorkspaceWindowRegistry.Shared.ActiveWindow ?? _mainWindow;
        if (targetWindow is null) return;
        foreach (var (action, files) in pending)
        {
            if (files.Count == 0) continue;
            var args = new List<string> { "--action", action };
            args.AddRange(files);
            targetWindow.HandleExternalArgs(args.ToArray());
        }
    }
}
