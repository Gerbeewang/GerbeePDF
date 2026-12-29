// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Controls;
using GerbeePDF.Desktop.Hotkeys;
using GerbeePDF.Ocr;

namespace GerbeePDF.Desktop.Dialogs;

public sealed class AppUserPreferences
{
    /// <summary>多窗口共享偏好单例，保证任意窗口修改设置后所有窗口同步生效（W-22）。</summary>
    public static AppUserPreferences Shared { get; } = new();

    public double DefaultExportDpi { get; set; } = 150;
    public double DefaultZoom { get; set; } = 1.0;

    /// <summary>Issue #29：打开文档后自动在后台对扫描页 OCR，便于划词复制（只生成透明选择层，不改 PDF）。</summary>
    public bool AutoOcrForSelection { get; set; } = true;
}

/// <summary>
/// 统一「关于 GerbeePDF」窗口（关于 / 通用设置 / 右键与默认应用 / 检查更新 / 快捷键）。
/// </summary>
internal static class SettingsAndAboutDialogs
{
    public static void ShowAboutWindow(Window owner, AppUserPreferences prefs) =>
        ShowAboutOrSettingsDialog(owner, prefs, unifiedTabIndex: 0);

    public static void ShowSettingsWindow(Window owner, AppUserPreferences prefs, int initialTabIndex = 0) =>
        ShowAboutOrSettingsDialog(owner, prefs, unifiedTabIndex: Math.Clamp(initialTabIndex, 0, 3) + 1);

    private static void ShowAboutOrSettingsDialog(Window owner, AppUserPreferences prefs, int unifiedTabIndex)
    {
        var win = DialogHelpers.CreateDialog(owner, "关于 GerbeePDF", 740, 600, resizable: true);
        var tabs = new TabControl { Margin = new Thickness(0, 4, 0, 0) };
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";

        // Tab 0: 关于（总览与快捷入口）
        var aboutBody = new StackPanel { Margin = new Thickness(16) };
        aboutBody.Children.Add(new TextBlock
        {
            Text = $"GerbeePDF v{GerbeeAppInfo.Version}",
            FontSize = 18,
            FontWeight = FontWeights.Bold,
            Foreground = new SolidColorBrush(Color.FromRgb(22, 24, 28)),
            Margin = new Thickness(0, 0, 0, 4)
        });
        aboutBody.Children.Add(new TextBlock
        {
            Text = $"Windows x64 · {mode} · MITNC-1.1",
            Foreground = Brushes.DimGray,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 12)
        });
        aboutBody.Children.Add(new TextBlock
        {
            Text = "本地离线 PDF 桌面工作台——无云端、无账号、无上传、零隐私泄露。\n引擎栈：PDFiumCore (Apache-2.0) + PDFsharp-WPF 6.2.4 (MIT) + PdfPig (Apache-2.0) + Windows.Media.Ocr。",
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 20,
            Margin = new Thickness(0, 0, 0, 16)
        });

        var quickLabel = new TextBlock
        {
            Text = "配置与管理",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(65, 72, 84)),
            Margin = new Thickness(0, 0, 0, 8)
        };
        aboutBody.Children.Add(quickLabel);

        var configActions = new WrapPanel { Margin = new Thickness(0, 0, 0, 12) };
        var goGen = DialogHelpers.MakeSecondaryButton("通用设置", (_, _) => tabs.SelectedIndex = 1);
        goGen.Margin = new Thickness(0, 0, 8, 8);
        var goShell = DialogHelpers.MakeSecondaryButton("右键菜单与默认应用", (_, _) => tabs.SelectedIndex = 2);
        goShell.Margin = new Thickness(0, 0, 8, 8);
        var goKeys = DialogHelpers.MakeSecondaryButton("快捷键与老板键", (_, _) => tabs.SelectedIndex = 4);
        goKeys.Margin = new Thickness(0, 0, 8, 8);
        var goUpd = DialogHelpers.MakeSecondaryButton("检查更新", (_, _) => tabs.SelectedIndex = 3);
        goUpd.Margin = new Thickness(0, 0, 8, 8);
        configActions.Children.Add(goGen);
        configActions.Children.Add(goShell);
        configActions.Children.Add(goKeys);
        configActions.Children.Add(goUpd);
        aboutBody.Children.Add(configActions);

        var moreLabel = new TextBlock
        {
            Text = "更多信息",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(65, 72, 84)),
            Margin = new Thickness(0, 4, 0, 8)
        };
        aboutBody.Children.Add(moreLabel);

        var aboutActions = new WrapPanel();
        var coffee = DialogHelpers.MakeSecondaryButton("请作者喝咖啡 ☕", (_, _) => ShowDonateWindow(win));
        coffee.Margin = new Thickness(0, 0, 8, 8);
        var log = DialogHelpers.MakeSecondaryButton("更新日志", (_, _) => ShowChangelogWindow(win));
        log.Margin = new Thickness(0, 0, 8, 8);
        var gh = DialogHelpers.MakeSecondaryButton("GitHub 仓库", (_, _) =>
            Process.Start(new ProcessStartInfo(GerbeeAppInfo.GithubUrl) { UseShellExecute = true }));
        gh.Margin = new Thickness(0, 0, 8, 8);
        aboutActions.Children.Add(coffee);
        aboutActions.Children.Add(log);
        aboutActions.Children.Add(gh);
        aboutBody.Children.Add(aboutActions);
        tabs.Items.Add(new TabItem
        {
            Header = "关于",
            Content = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = aboutBody }
        });

        // Tab 1: 通用设置
        var dpiBox = DialogHelpers.MakeTextBox(prefs.DefaultExportDpi.ToString("0"), 90);
        var zoomBox = DialogHelpers.MakeTextBox(((int)Math.Round(prefs.DefaultZoom * 100)).ToString(), 90);
        var ocrLangs = WindowsOcrAvailability.GetInstalledLanguages();
        var genPanel = new StackPanel { Margin = new Thickness(16) };
        genPanel.Children.Add(DialogHelpers.MakeLabeledRow("默认导出 DPI", dpiBox, 130));
        genPanel.Children.Add(DialogHelpers.MakeLabeledRow("默认缩放 (%)", zoomBox, 130));
        var autoOcrCheck = new CheckBox
        {
            Content = new TextBlock
            {
                Text = "打开文档时自动识别扫描页文字（仅叠加透明文字选择层，便于划词复制，绝不修改原 PDF 字体与排版）",
                TextWrapping = TextWrapping.Wrap
            },
            IsChecked = prefs.AutoOcrForSelection,
            Margin = new Thickness(0, 10, 0, 0),
            VerticalContentAlignment = VerticalAlignment.Center
        };
        genPanel.Children.Add(autoOcrCheck);
        genPanel.Children.Add(new TextBlock
        {
            Text = $"运行形态：{mode}\n" +
                   $"程序目录：{AppContext.BaseDirectory}\n" +
                   $"离线 OCR 语言包：{(ocrLangs.Count > 0 ? string.Join(", ", ocrLangs.Select(l => l.LanguageTag)) : "未检测到（可在 Windows 设置中安装）")}",
            Foreground = Brushes.DimGray,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 12, 0, 0),
            LineHeight = 20
        });
        var aiSettingsBtn = DialogHelpers.MakeSecondaryButton("AI 助手设置（本地模型 / 在线 API）…", (_, _) => V1FeatureDialogs.ShowAiSettingsDialog(win));
        aiSettingsBtn.Margin = new Thickness(0, 12, 0, 0);
        aiSettingsBtn.HorizontalAlignment = HorizontalAlignment.Left;
        genPanel.Children.Add(aiSettingsBtn);
        tabs.Items.Add(new TabItem
        {
            Header = "通用设置",
            Content = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = genPanel }
        });

        // Tab 2: 资源管理器右键菜单与默认打开方式
        var shellPanel = new StackPanel { Margin = new Thickness(16) };
        var statusBadge = new TextBlock { FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 8), TextWrapping = TextWrapping.Wrap };
        var guardStatusText = new TextBlock { Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 4) };
        void RefreshShellStatus()
        {
            var ok = ExplorerContextMenuService.IsRegistered();
            var defOk = ExplorerContextMenuService.IsDefaultAppRegistered();
            var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
            var isDefaultPdf = DefaultAppGuardService.IsGerbeeDefault(exe);
            var guard = DefaultAppGuardService.LoadSettings();
            var taskExists = DefaultAppGuardService.IsWeeklyTaskInstalled();
            var current = DefaultAppGuardService.GetCurrentDefaultPdfExe() ?? "（未检测到）";
            var menuLine = ok
                ? $"右键菜单：已启用（HKCU 免管理员）\n命令：{ExplorerContextMenuService.GetRegisteredExePath()}"
                : "右键菜单：未启用（点击下方按钮可一键注册 4 项右键菜单）";
            var defLine = defOk
                ? "默认打开方式：已向 Windows 注册（可在「设置 → 默认应用」与「打开方式」中找到 GerbeePDF）"
                : "默认打开方式：未注册（点击下方按钮注册，即可在 Windows「默认应用」中找到 GerbeePDF）";
            var pdfLine = isDefaultPdf
                ? "当前 .pdf 默认打开方式：GerbeePDF ✓"
                : $"当前 .pdf 默认打开方式：{Path.GetFileName(current)}（点击上方按钮可改为 GerbeePDF）";
            statusBadge.Text = menuLine + "\n" + defLine + "\n" + pdfLine;
            statusBadge.Foreground = (ok && defOk && isDefaultPdf) ? new SolidColorBrush(Color.FromRgb(20, 120, 50)) : Brushes.DarkOrange;
            guardStatusText.Text = (guard.Enabled
                ? "每周巡查：已开启（每周日 09:00 自动检查 .pdf 默认打开方式，被改掉会改回 GerbeePDF）"
                : "每周巡查：已关闭（不会自动检查/改回默认打开方式）")
                + (guard.Enabled && !taskExists ? "\n提示：计划任务尚未创建，点击「立即设为默认并巡查」可重新创建。" : "")
                + (guard.LastCheckUtc.HasValue ? $"\n上次巡查：{guard.LastCheckUtc.Value.ToLocalTime():yyyy-MM-dd HH:mm}" : "");
        }
        RefreshShellStatus();

        var regBtn = DialogHelpers.MakePrimaryButton("立即设为默认并巡查", (_, _) =>
        {
            try
            {
                var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
                ExplorerContextMenuService.Register(exe);
                var result = DefaultAppGuardService.RunGuard(exe);
                RefreshShellStatus();
                var detail = result.IsDefault || result.SetSucceeded
                    ? "GerbeePDF 已设为 .pdf 默认打开方式，并已创建每周巡查计划任务。"
                    : "未能直接改写系统默认关联（Windows 系统保护）。已打开「默认应用」设置页，请手动选择 GerbeePDF。";
                MessageBox.Show(win, detail + "\n\n" + result.Message, "默认打开方式", MessageBoxButton.OK, MessageBoxImage.Information);
                if (!result.IsDefault && !result.SetSucceeded)
                    DefaultAppGuardService.OpenDefaultAppsSettings();
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"设置失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        regBtn.Margin = new Thickness(0, 8, 8, 8);

        var guardToggle = new CheckBox
        {
            Content = new TextBlock
            {
                Text = "开启每周巡查（每周自动检查 .pdf 默认打开方式，被改掉则改回 GerbeePDF；关闭后不再自动改回）",
                TextWrapping = TextWrapping.Wrap
            },
            IsChecked = DefaultAppGuardService.LoadSettings().Enabled,
            VerticalContentAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 8, 0, 2)
        };
        guardToggle.Checked += (_, _) =>
        {
            var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
            DefaultAppGuardService.SetEnabled(true, exe);
            RefreshShellStatus();
        };
        guardToggle.Unchecked += (_, _) =>
        {
            var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
            DefaultAppGuardService.SetEnabled(false, exe);
            RefreshShellStatus();
        };

        var openDefaultAppsBtn = DialogHelpers.MakeSecondaryButton("打开 Windows 默认应用设置…", (_, _) =>
        {
            try
            {
                var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
                ExplorerContextMenuService.EnsureDefaultAppRegistered(exe);
                RefreshShellStatus();
                DefaultAppGuardService.OpenDefaultAppsSettings();
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"打开系统设置失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        openDefaultAppsBtn.Margin = new Thickness(0, 8, 8, 8);

        var unregBtn = DialogHelpers.MakeSecondaryButton("移除右键菜单", (_, _) =>
        {
            try
            {
                ExplorerContextMenuService.Unregister();
                RefreshShellStatus();
                MessageBox.Show(win, "已清理全部 GerbeePDF 右键菜单项。", "已移除", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"移除失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        unregBtn.Margin = new Thickness(0, 8, 0, 8);

        var shellBtns = new WrapPanel();
        shellBtns.Children.Add(regBtn);
        shellBtns.Children.Add(openDefaultAppsBtn);
        shellBtns.Children.Add(unregBtn);

        shellPanel.Children.Add(statusBadge);
        shellPanel.Children.Add(guardToggle);
        shellPanel.Children.Add(guardStatusText);
        shellPanel.Children.Add(new TextBlock
        {
            Text = "启用后：\n• 自动把 GerbeePDF 设为 .pdf 默认打开方式（若被系统或其它软件改掉，每周巡查会自动改回，可在上方关闭巡查）\n• 可在 Windows「设置 → 默认应用 → .pdf」或右键「打开方式」中手动选择 GerbeePDF 为默认 PDF 阅读器\n• 文件资源管理器右键 PDF / 图片可直接使用：用 GerbeePDF 打开、快速合并为 PDF、压缩 PDF、导出为图片",
            TextWrapping = TextWrapping.Wrap,
            Foreground = Brushes.DimGray,
            LineHeight = 20,
            Margin = new Thickness(0, 4, 0, 6)
        });
        shellPanel.Children.Add(shellBtns);
        tabs.Items.Add(new TabItem
        {
            Header = "右键与默认应用",
            Content = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = shellPanel }
        });

        // Tab 3: 检查更新
        var updPanel = new StackPanel { Margin = new Thickness(16) };
        var updStatus = new TextBlock
        {
            Text = $"当前版本：v{GerbeeAppInfo.Version}（Windows x64 · {(GerbeeAppInfo.IsPortableMode() ? "便携版" : "安装版")}）",
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 8)
        };
        var updNotes = new TextBox
        {
            IsReadOnly = true,
            Height = 145,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = Brushes.White,
            Text = "点击「检查更新」对比 GitHub Releases 最新版本（严格匹配对应 Windows x64 安装包/便携包）。"
        };
        var progress = new ProgressBar { Height = 6, Margin = new Thickness(0, 8, 0, 8), Visibility = Visibility.Collapsed };
        UpdateCheckResult? lastCheck = null;

        var downloadBtn = DialogHelpers.MakePrimaryButton("下载并自动更新", async (_, _) =>
        {
            if (lastCheck?.RecommendedAsset is null)
            {
                Process.Start(new ProcessStartInfo(lastCheck?.ReleasePageUrl ?? GerbeeAppInfo.ReleasesUrl) { UseShellExecute = true });
                return;
            }
            await RunWindowsUpdateFlowAsync(win, lastCheck, progress, updStatus);
        });
        downloadBtn.IsEnabled = false;
        downloadBtn.Margin = new Thickness(8, 0, 0, 0);

        var checkBtn = DialogHelpers.MakeSecondaryButton("检查更新", async (_, _) =>
        {
            updStatus.Text = "正在连接 GitHub Releases 检查最新版本…";
            downloadBtn.IsEnabled = false;
            try
            {
                lastCheck = await UpdateCheckerService.CheckForUpdateAsync();
                if (lastCheck.HasUpdate)
                {
                    var assetText = lastCheck.RecommendedAsset is not null
                        ? $"{lastCheck.RecommendedAsset.Name} ({ByteSizeFormatter.Format(lastCheck.RecommendedAsset.Size)})"
                        : "请前往 Releases 页面手动下载";
                    updStatus.Text = $"发现新版本 v{lastCheck.LatestVersion}！（推荐资产：{assetText}）";
                    updNotes.Text = string.IsNullOrWhiteSpace(lastCheck.ReleaseNotes) ? "(无更新说明)" : lastCheck.ReleaseNotes;
                    downloadBtn.IsEnabled = true;
                    // Issue #27：检查到新版本后先弹出更新说明弹窗，由用户决定是否立即下载并自动覆盖更新
                    ShowUpdateNotesDialog(win, lastCheck);
                }
                else
                {
                    updStatus.Text = $"当前已是最新版本 v{lastCheck.CurrentVersion}（线上最新 v{lastCheck.LatestVersion}）。";
                    updNotes.Text = string.IsNullOrWhiteSpace(lastCheck.ReleaseNotes) ? "(无更新说明)" : lastCheck.ReleaseNotes;
                }
            }
            catch (Exception ex)
            {
                updStatus.Text = $"检查失败：{ex.Message}";
            }
        });
        checkBtn.Margin = new Thickness(0);

        var updBtnRow = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
        checkBtn.Margin = new Thickness(0, 0, 8, 8);
        downloadBtn.Margin = new Thickness(0, 0, 0, 8);
        updBtnRow.Children.Add(checkBtn);
        updBtnRow.Children.Add(downloadBtn);

        updPanel.Children.Add(updStatus);
        updPanel.Children.Add(updNotes);
        updPanel.Children.Add(progress);
        updPanel.Children.Add(updBtnRow);
        tabs.Items.Add(new TabItem
        {
            Header = "检查更新",
            Content = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = updPanel }
        });

        // Tab 4: 快捷键（老板键 + 全功能自定义快捷键，首次使用自动写入推荐预设）
        var shortcutsTab = BuildShortcutsTab(win);

        tabs.Items.Add(new TabItem { Header = "快捷键", Content = shortcutsTab });

        tabs.SelectedIndex = Math.Clamp(unifiedTabIndex, 0, 4);

        void ApplyGeneralPrefs()
        {
            if (double.TryParse(dpiBox.Text, out var d)) prefs.DefaultExportDpi = Math.Clamp(d, 72, 600);
            if (double.TryParse(zoomBox.Text, out var z)) prefs.DefaultZoom = Math.Clamp(z / 100.0, 0.25, 4.0);
            prefs.AutoOcrForSelection = autoOcrCheck.IsChecked == true;
        }
        win.Closing += (_, _) => ApplyGeneralPrefs();

        var close = DialogHelpers.MakePrimaryButton("保存并关闭", (_, _) =>
        {
            ApplyGeneralPrefs();
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "关于 GerbeePDF",
            "关于、通用设置、右键菜单与默认应用、快捷键及离线更新。",
            tabs,
            [close],
            scrollableBody: false);
        win.ShowDialog();
    }

    // MARK: - #28 自定义快捷键 + 老板键 Tab

    private static Action? _activeShortcutsRefresh;

    /// <summary>快捷键配置变更时（含老板键注册结果）刷新当前打开的设置窗口快捷键页。</summary>
    public static void NotifyShortcutsChanged()
    {
        _activeShortcutsRefresh?.Invoke();
    }

    private static UIElement BuildShortcutsTab(Window owner)
    {
        var root = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };

        // 顶部：老板键区（单独区域）
        var top = new StackPanel();
        var bossHeader = new TextBlock
        {
            Text = "隐藏/显示窗口（老板键）",
            FontWeight = FontWeights.Bold,
            FontSize = 14,
            Margin = new Thickness(0, 0, 0, 4)
        };
        var bossHint = new TextBlock
        {
            Text = "全局热键 · 任意应用中按一下隐藏窗口，再按一下恢复显示；也可点击系统托盘图标恢复。默认不预设，由你自行录制。",
            Foreground = Brushes.DimGray,
            TextWrapping = TextWrapping.Wrap,
            FontSize = 11.5,
            Margin = new Thickness(0, 0, 0, 6)
        };
        var bossStatus = new TextBlock
        {
            Foreground = new SolidColorBrush(Color.FromRgb(200, 40, 40)),
            FontSize = 11.5,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 2, 0, 0)
        };
        ShortcutRecorderControl? bossRecorder = null;
        bossRecorder = new ShortcutRecorderControl
        {
            Placeholder = "未设置（推荐 Ctrl+Alt+H）",
            Chord = CommandShortcutService.Local.BossKey,
            OnCommit = chord =>
            {
                var result = CommandShortcutService.Local.SetBossKey(chord);
                if (result.Status == ShortcutMutationStatus.Conflict)
                {
                    var answer = MessageBox.Show(owner,
                        $"「{chord!.DisplayString}」已分配给『{result.ConflictingTitle}』。\n是否取消对方的绑定并替换为老板键？",
                        "快捷键冲突", MessageBoxButton.YesNo, MessageBoxImage.Question);
                    if (answer == MessageBoxResult.Yes)
                        result = CommandShortcutService.Local.SetBossKey(chord, replaceConflicts: true);
                    else
                        return result;
                }
                if (result.Status == ShortcutMutationStatus.Success)
                {
                    if (bossRecorder is not null) bossRecorder.Chord = CommandShortcutService.Local.BossKey;
                    RefreshBossStatus();
                }
                return result;
            }
        };
        void RefreshBossStatus()
        {
            if (bossRecorder is not null) bossRecorder.Chord = CommandShortcutService.Local.BossKey;
            bossStatus.Text = BossKeyCoordinator.Shared.StatusMessage ?? "";
        }
        RefreshBossStatus();
        top.Children.Add(bossHeader);
        top.Children.Add(bossHint);
        top.Children.Add(bossRecorder);
        top.Children.Add(bossStatus);

        var bottomBar = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
        var searchBox = DialogHelpers.MakeTextBox("", 160);
        searchBox.Margin = new Thickness(0, 0, 12, 6);
        searchBox.ToolTip = "搜索功能名称 / 动作 ID / 当前快捷键";
        var resetRecBtn = DialogHelpers.MakeSecondaryButton("恢复推荐键位…", (_, _) =>
        {
            var choice = MessageBox.Show(owner,
                "恢复推荐键位写入常规通用快捷键（如 Ctrl+O / Ctrl+S / Ctrl+Z / Ctrl+P / Ctrl+Shift+P 等），不会预设老板键。\n\n是：覆盖当前全部动作绑定；否：仅补充尚未设置的项。",
                "恢复推荐键位", MessageBoxButton.YesNoCancel, MessageBoxImage.Question);
            if (choice == MessageBoxResult.Cancel) return;
            if (choice == MessageBoxResult.Yes)
            {
                CommandShortcutService.Local.ApplyRecommendedBindings();
            }
            else
            {
                var bossCanon = CommandShortcutService.Local.BossKey?.CanonicalId;
                foreach (var (id, chord) in CommandShortcutService.Local.RecommendedFillOnly())
                {
                    if (chord.CanonicalId == bossCanon) continue;
                    CommandShortcutService.Local.SetBinding(chord, id);
                }
            }
        });
        resetRecBtn.Margin = new Thickness(0, 0, 8, 6);
        var resetAllBtn = DialogHelpers.MakeSecondaryButton("清空全部", (_, _) =>
        {
            CommandShortcutService.Local.ResetAll();
        });
        resetAllBtn.Margin = new Thickness(0, 0, 0, 6);
        var searchLabel = new TextBlock { Text = "搜索", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 6) };
        bottomBar.Children.Add(searchLabel);
        bottomBar.Children.Add(searchBox);
        bottomBar.Children.Add(resetRecBtn);
        bottomBar.Children.Add(resetAllBtn);

        // 列表区：按分类展示全部动作（滚屏）
        var listPanel = new StackPanel();
        var listScroll = new ScrollViewer
        {
            Content = listPanel,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(0, 6, 6, 0)
        };
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(bottomBar, Dock.Bottom);
        root.Children.Add(top);
        root.Children.Add(bottomBar);
        root.Children.Add(listScroll);

        void RebuildActions()
        {
            listPanel.Children.Clear();
            var query = searchBox.Text.Trim().ToLowerInvariant();
            foreach (var (category, defs) in CommandRegistry.GroupedByCategory())
            {
                var filtered = defs.Where(d =>
                    query.Length == 0
                    || d.Title.ToLowerInvariant().Contains(query)
                    || d.Detail.ToLowerInvariant().Contains(query)
                    || d.IdString.ToLowerInvariant().Contains(query)
                    || (CommandShortcutService.Local.DisplayString(d.Id)?.ToLowerInvariant().Contains(query) ?? false)).ToList();
                if (filtered.Count == 0) continue;
                listPanel.Children.Add(new TextBlock
                {
                    Text = $"{category}（{filtered.Count} 项）",
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(Color.FromRgb(90, 96, 108)),
                    Margin = new Thickness(0, 10, 0, 4)
                });
                foreach (var def in filtered)
                {
                    var row = new Grid { Margin = new Thickness(0, 0, 0, 4) };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                    info.Children.Add(new TextBlock
                    {
                        Text = def.Title + (def.RequiresDocument ? "  （需打开文档）" : ""),
                        FontSize = 12.5,
                        FontWeight = FontWeights.Medium
                    });
                    info.Children.Add(new TextBlock { Text = def.Detail, FontSize = 11, Foreground = Brushes.Gray, TextTrimming = TextTrimming.CharacterEllipsis });
                    ShortcutRecorderControl? recorder = null;
                    recorder = new ShortcutRecorderControl
                    {
                        Chord = CommandShortcutService.Local.Binding(def.Id),
                        VerticalAlignment = VerticalAlignment.Center,
                        OnCommit = chord =>
                        {
                            var result = chord is null
                                ? CommitClear(def.Id)
                                : CommandShortcutService.Local.SetBinding(chord, def.Id);
                            if (result.Status == ShortcutMutationStatus.Conflict)
                            {
                                var answer = MessageBox.Show(owner,
                                    $"「{chord!.DisplayString}」已分配给『{result.ConflictingTitle}』。\n是否取消对方的绑定并替换为当前动作？",
                                    "快捷键冲突", MessageBoxButton.YesNo, MessageBoxImage.Question);
                                if (answer == MessageBoxResult.Yes)
                                    result = CommandShortcutService.Local.SetBinding(chord, def.Id, replaceConflicts: true);
                                else
                                    return result;
                            }
                            if (result.Status == ShortcutMutationStatus.Success && recorder is not null)
                                recorder.Chord = CommandShortcutService.Local.Binding(def.Id);
                            return result;
                        }
                    };
                    Grid.SetColumn(info, 0);
                    Grid.SetColumn(recorder, 1);
                    row.Children.Add(info);
                    row.Children.Add(recorder);
                    listPanel.Children.Add(row);
                }
            }
            if (listPanel.Children.Count == 0)
            {
                listPanel.Children.Add(new TextBlock { Text = "没有匹配的功能", Foreground = Brushes.Gray, Margin = new Thickness(0, 20, 0, 0) });
            }
        }
        static ShortcutMutationResult CommitClear(CommandId id)
        {
            CommandShortcutService.Local.ClearBinding(id);
            return ShortcutMutationResult.Ok();
        }

        searchBox.TextChanged += (_, _) => RebuildActions();
        CommandShortcutService.Local.Changed += OnServiceChanged;
        void OnServiceChanged()
        {
            // 等录制控件结束当前按键处理后再重建列表，避免在事件回调中销毁正在使用的控件
            owner.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, new Action(() =>
            {
                RebuildActions();
                RefreshBossStatus();
            }));
        }
        owner.Closed += (_, _) =>
        {
            CommandShortcutService.Local.Changed -= OnServiceChanged;
            _activeShortcutsRefresh = null;
        };
        _activeShortcutsRefresh = () =>
        {
            RebuildActions();
            RefreshBossStatus();
        };
        RebuildActions();
        return root;
    }

    public static void ShowDonateWindow(Window owner)
    {
        var win = DialogHelpers.CreateDialog(owner, "请作者喝咖啡 ☕", 540, 420);
        var grid = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };

        void AddQr(string label, string fileName)
        {
            var path = GerbeeAppInfo.ResolveDonateAssetFile(fileName);
            var panel = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(10) };
            if (path is not null && File.Exists(path))
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.UriSource = new Uri(path, UriKind.Absolute);
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.EndInit();
                bmp.Freeze();
                panel.Children.Add(new Image { Source = bmp, Width = 190, Height = 190, Stretch = Stretch.Uniform });
            }
            else
            {
                panel.Children.Add(new Border
                {
                    Width = 190,
                    Height = 190,
                    Background = new SolidColorBrush(Color.FromRgb(235, 238, 242)),
                    Child = new TextBlock { Text = "未找到收款码资源", HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                });
            }
            panel.Children.Add(new TextBlock { Text = label, HorizontalAlignment = HorizontalAlignment.Center, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
            grid.Children.Add(panel);
        }

        AddQr("微信赞赏", "donate-wechat.png");
        AddQr("支付宝赞赏", "donate-alipay.jpg");

        var close = DialogHelpers.MakePrimaryButton("谢谢支持", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "请作者喝咖啡 ☕",
            "GerbeePDF 完全免费且本地离线运行，如果它帮到了你，欢迎请作者喝杯咖啡！",
            grid, [close]);
        win.ShowDialog();
    }

    public static void ShowChangelogWindow(Window owner)
    {
        var text = """
v0.4.0 (2026-12-26) [双端功能齐平]
• Windows 客户端与 macOS 全面功能齐平，补齐全部基础与高级交互能力
• 左侧缩略图栏页间常驻仿 Adobe Acrobat 横线，支持把外部 PDF / 图片拖入缩略图栏或「组织」网格任意位置直接插页（Ctrl+Z 撤销 / Ctrl+S 保存）
• 支持从缩略图栏或「组织」网格直接把单页或多选页面拖出到桌面、资源管理器、微信或浏览器快捷提取为独立 PDF，不改动原文档
• 支持 Ctrl+单击加减选与 Shift+单击连续选中多页，侧栏多选保持阅读视图同步，右键与拖拽支持批量操作
• 解除缩放上限并新增抓手平移：支持 5%–6400% 无级缩放（预设菜单 / Ctrl++ / Ctrl+- / Ctrl+0 / Ctrl+9 适合页面 / Ctrl 或 Alt + 滚轮指针居中缩放），支持抓手工具 / 空格键+拖动 / 鼠标中键拖动画布
• 新增交互式「编辑 PDF 文字」（Ctrl+Shift+E）：自动提取页内文本与原字体，智能精确/近似匹配已安装 Windows 系统字体（完美匹配 / 近似匹配徽标），支持原地改字、添加文字框、字体/字号/B/I/颜色色板/背景遮盖与「清除旧字底稿」模式

v0.3.5 (2026-12-26) [双端功能齐平]
• Windows 客户端全面对齐 macOS v0.3.5 全部 12 类核心与扩展能力
• 支持侧边栏缩略图与「组织」多列网格视图直接拖拽调序、多选批量旋转/提取/删除
• 全面引入「会话暂存编辑 + 25 步 Ctrl+Z 撤销 / Ctrl+Shift+Z 重做」，Ctrl+S 保存 / Ctrl+Shift+S 另存为
• 新增阅读区左下角仿 Adobe 高对比度尺寸浮层（mm / 纸型方向 / pt / in / 页码 / 缩放）
• 支持 F11 无边框原生全屏、4 列可滚动「更多」工具面板、拆分自选输出目录并自动打开资源管理器
• 支持离线 OCR（Windows.Media.Ocr）、批注、水印、页眉页脚、书签、填表签章、加密解密、真涂黑、拍平、页面版面、导入/导出 Word、对比、修复、色彩、批量工作流与完整 gerbeepdf-cli.exe 命令行工具
• 支持 HKCU 免管理员权限一键注册 4 项资源管理器右键菜单与 GitHub 自动更新下载

v0.3.4 — v0.1.0
• macOS 双架构客户端、Finder 扩展、25 项 PDF 离线工具与自动化流水线演进历史
""";
        MoreAndEnhancementDialogs.ShowTextOutputDialog(owner, "更新日志", $"当前版本 v{GerbeeAppInfo.Version}", text);
    }

    /// <summary>Issue #27：发现新版本时弹出更新说明窗，由用户决定是否立即下载并自动覆盖更新。</summary>
    public static void ShowUpdateNotesDialog(Window owner, UpdateCheckResult check)
    {
        var win = DialogHelpers.CreateDialog(owner, $"发现新版本 v{check.LatestVersion}", 560, 440, resizable: true);
        var assetText = check.RecommendedAsset is not null
            ? $"{check.RecommendedAsset.Name}（{ByteSizeFormatter.Format(check.RecommendedAsset.Size)}）"
            : "无匹配安装包，请前往 Releases 页面下载";
        var status = new TextBlock
        {
            Text = $"当前版本 v{check.CurrentVersion} → 最新版本 v{check.LatestVersion} · {assetText}",
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 8)
        };
        var notes = new TextBox
        {
            IsReadOnly = true,
            Height = 200,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = Brushes.White,
            Text = string.IsNullOrWhiteSpace(check.ReleaseNotes) ? "(无更新说明)" : check.ReleaseNotes
        };
        var progress = new ProgressBar { Height = 6, Margin = new Thickness(0, 10, 0, 0), Visibility = Visibility.Collapsed };
        var body = new StackPanel();
        body.Children.Add(status);
        body.Children.Add(notes);
        body.Children.Add(progress);

        var openPage = DialogHelpers.MakeSecondaryButton("查看 Release 页面", (_, _) =>
            Process.Start(new ProcessStartInfo(check.ReleasePageUrl) { UseShellExecute = true }));
        var later = DialogHelpers.MakeSecondaryButton("稍后再说", (_, _) => win.Close());
        Button? updateBtn = null;
        updateBtn = DialogHelpers.MakePrimaryButton("立即下载并自动更新", async (_, _) =>
        {
            if (check.RecommendedAsset is null)
            {
                Process.Start(new ProcessStartInfo(check.ReleasePageUrl) { UseShellExecute = true });
                return;
            }
            if (updateBtn is not null) updateBtn.IsEnabled = false;
            later.IsEnabled = false;
            var ok = await RunWindowsUpdateFlowAsync(win, check, progress, status);
            if (!ok)
            {
                if (updateBtn is not null) updateBtn.IsEnabled = true;
                later.IsEnabled = true;
            }
        });
        updateBtn.IsEnabled = check.RecommendedAsset is not null;

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            $"发现新版本 v{check.LatestVersion}",
            check.IsPortableMode ? "下载校验完成后将自动解压覆盖当前便携版并重启（保留 .portable 与配置）。" : "下载校验完成后将静默运行安装程序自动覆盖并重启。",
            body,
            [openPage, later, updateBtn]);
        win.ShowDialog();
    }

    private static async Task<bool> RunWindowsUpdateFlowAsync(Window win, UpdateCheckResult check, ProgressBar progress, TextBlock statusText)
    {
        if (check.RecommendedAsset is null) return false;
        var asset = check.RecommendedAsset;
        progress.Visibility = Visibility.Visible;
        progress.Value = 0;
        statusText.Text = $"正在下载 {asset.Name}…";
        try
        {
            var dlDir = Path.Combine(Path.GetTempPath(), "GerbeePDF-Updates");
            var saved = await UpdateCheckerService.DownloadAssetAsync(asset, dlDir, p =>
                win.Dispatcher.BeginInvoke(() =>
                {
                    progress.Value = p * 100;
                    statusText.Text = $"正在下载 {asset.Name}… {(int)Math.Round(p * 100)}%";
                }));
            statusText.Text = "正在校验安装包完整性（SHA-256）…";
            await UpdateCheckerService.VerifySha256IfAvailableAsync(check, asset, saved);
            statusText.Text = "校验通过，即将重启并自动覆盖更新…";
            UpdateCheckerService.LaunchAutoInstall(saved, check.IsPortableMode);
            await Task.Delay(300);
            Application.Current.Shutdown();
            return true;
        }
        catch (Exception ex)
        {
            statusText.Text = $"更新失败：{ex.Message}";
            MessageBox.Show(win, $"自动更新失败：{ex.Message}", "更新错误", MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
        finally
        {
            progress.Visibility = Visibility.Collapsed;
        }
    }
}
