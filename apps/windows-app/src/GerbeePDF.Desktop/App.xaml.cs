// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Windows;
using GerbeePDF.Core;
using Wpf.Ui.Appearance;

namespace GerbeePDF.Desktop;

public partial class App : Application
{
    private const string PipeName = "GerbeePDF_SingleInstance_Pipe_v1";
    private Mutex? _instanceMutex;
    private CancellationTokenSource? _pipeCts;
    private MainWindow? _mainWindow;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        WindowsCjkFontResolver.EnsureRegistered();
        PdfRenderService.EnsureInitialized();
        // #31 批量打印：清理上次异常退出遗留的超过 24 小时的系统临时目录批量打印临时 PDF
        try { BatchPrintPlan.CleanupStaleTemporaryFiles(TimeSpan.FromHours(24)); } catch { }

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

        // 若已有实例正在运行且带命令行参数（例如资源管理器多选右键），转发给现有主窗口处理
        _instanceMutex = new Mutex(true, "Local\\GerbeePDF_SingleInstance_Mutex_v1", out var createdNew);
        if (!createdNew && e.Args.Length > 0)
        {
            if (TryForwardArgsToRunningInstance(e.Args))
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
                    var targetWindow = WorkspaceWindowRegistry.Shared.ActiveWindow ?? _mainWindow;
                    if (forwarded is { Length: > 0 } && targetWindow is not null)
                    {
                        _ = targetWindow.Dispatcher.BeginInvoke(() =>
                        {
                            if (targetWindow.WindowState == WindowState.Minimized)
                                targetWindow.WindowState = WindowState.Normal;
                            targetWindow.Topmost = true;
                            targetWindow.Activate();
                            targetWindow.Topmost = false;
                            targetWindow.HandleExternalArgs(forwarded);
                        });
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
}
