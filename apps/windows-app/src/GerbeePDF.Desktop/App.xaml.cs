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
                    if (forwarded is { Length: > 0 } && _mainWindow is not null)
                    {
                        _ = _mainWindow.Dispatcher.BeginInvoke(() =>
                        {
                            if (_mainWindow.WindowState == WindowState.Minimized)
                                _mainWindow.WindowState = WindowState.Normal;
                            _mainWindow.Topmost = true;
                            _mainWindow.Activate();
                            _mainWindow.Topmost = false;
                            _mainWindow.HandleExternalArgs(forwarded);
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
