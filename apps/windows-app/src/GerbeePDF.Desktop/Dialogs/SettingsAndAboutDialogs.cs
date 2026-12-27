// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using GerbeePDF.Ocr;

namespace GerbeePDF.Desktop.Dialogs;

public sealed class AppUserPreferences
{
    public double DefaultExportDpi { get; set; } = 150;
    public double DefaultZoom { get; set; } = 1.0;
}

/// <summary>
/// 设置窗口（通用 / 资源管理器右键菜单 / 更新）与关于窗口（打赏二维码 / 更新日志 / 检查更新）。
/// </summary>
internal static class SettingsAndAboutDialogs
{
    public static void ShowSettingsWindow(Window owner, AppUserPreferences prefs, int initialTabIndex = 0)
    {
        var win = DialogHelpers.CreateDialog(owner, "GerbeePDF 设置", 580, 470);
        var tabs = new TabControl { Margin = new Thickness(0, 4, 0, 0) };

        // Tab 1: 通用
        var dpiBox = DialogHelpers.MakeTextBox(prefs.DefaultExportDpi.ToString("0"), 90);
        var zoomBox = DialogHelpers.MakeTextBox(((int)Math.Round(prefs.DefaultZoom * 100)).ToString(), 90);
        var ocrLangs = WindowsOcrAvailability.GetInstalledLanguages();
        var genPanel = new StackPanel { Margin = new Thickness(16) };
        genPanel.Children.Add(DialogHelpers.MakeLabeledRow("默认导出 DPI", dpiBox, 130));
        genPanel.Children.Add(DialogHelpers.MakeLabeledRow("默认缩放 (%)", zoomBox, 130));
        genPanel.Children.Add(new TextBlock
        {
            Text = $"运行形态：{(GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)")}\n" +
                   $"程序目录：{AppContext.BaseDirectory}\n" +
                   $"离线 OCR 语言包：{(ocrLangs.Count > 0 ? string.Join(", ", ocrLangs.Select(l => l.LanguageTag)) : "未检测到（可在 Windows 设置中安装）")}",
            Foreground = Brushes.DimGray,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 12, 0, 0),
            LineHeight = 20
        });
        var aiSettingsBtn = DialogHelpers.MakeSecondaryButton("AI 助手设置（本地模型 / 在线 API）…", (_, _) => V1FeatureDialogs.ShowAiSettingsDialog(win));
        aiSettingsBtn.Margin = new Thickness(0, 12, 0, 0);
        genPanel.Children.Add(aiSettingsBtn);
        tabs.Items.Add(new TabItem { Header = "通用", Content = genPanel });

        // Tab 2: 资源管理器右键菜单
        var shellPanel = new StackPanel { Margin = new Thickness(16) };
        var statusBadge = new TextBlock { FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 8), TextWrapping = TextWrapping.Wrap };
        void RefreshShellStatus()
        {
            var ok = ExplorerContextMenuService.IsRegistered();
            statusBadge.Text = ok
                ? $"状态：已启用（HKCU 当前用户作用域，无需管理员权限）\n命令：{ExplorerContextMenuService.GetRegisteredExePath()}"
                : "状态：未启用（点击下方按钮可一键注册 4 项右键菜单）";
            statusBadge.Foreground = ok ? new SolidColorBrush(Color.FromRgb(20, 120, 50)) : Brushes.DarkOrange;
        }
        RefreshShellStatus();

        var regBtn = DialogHelpers.MakePrimaryButton("一键启用 / 更新右键菜单", (_, _) =>
        {
            try
            {
                var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
                ExplorerContextMenuService.Register(exe);
                RefreshShellStatus();
                MessageBox.Show(win, "已注册 4 项资源管理器右键菜单（用 GerbeePDF 打开、快速合并、压缩 PDF、导出图片）。", "成功", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"注册失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        regBtn.Margin = new Thickness(0, 8, 8, 8);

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

        var shellBtns = new StackPanel { Orientation = Orientation.Horizontal };
        shellBtns.Children.Add(regBtn);
        shellBtns.Children.Add(unregBtn);

        shellPanel.Children.Add(statusBadge);
        shellPanel.Children.Add(new TextBlock
        {
            Text = "启用后，在文件资源管理器右键 PDF 或图片文件可直接使用：\n• 用 GerbeePDF 打开\n• GerbeePDF：快速合并为 PDF\n• GerbeePDF：压缩 PDF\n• GerbeePDF：导出为图片",
            TextWrapping = TextWrapping.Wrap,
            Foreground = Brushes.DimGray,
            LineHeight = 20,
            Margin = new Thickness(0, 4, 0, 6)
        });
        shellPanel.Children.Add(shellBtns);
        tabs.Items.Add(new TabItem { Header = "资源管理器右键菜单", Content = shellPanel });

        // Tab 3: 更新
        var updPanel = new StackPanel { Margin = new Thickness(16) };
        var updStatus = new TextBlock
        {
            Text = $"当前版本：v{GerbeeAppInfo.Version}（Windows x64 · {(GerbeeAppInfo.IsPortableMode() ? "便携版" : "安装版")}）",
            FontWeight = FontWeights.SemiBold,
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

        var downloadBtn = DialogHelpers.MakePrimaryButton("下载并更新", async (_, _) =>
        {
            if (lastCheck?.RecommendedAsset is null)
            {
                Process.Start(new ProcessStartInfo(lastCheck?.ReleasePageUrl ?? GerbeeAppInfo.ReleasesUrl) { UseShellExecute = true });
                return;
            }
            var asset = lastCheck.RecommendedAsset;
            progress.Visibility = Visibility.Visible;
            progress.Value = 0;
            try
            {
                var dlDir = Path.Combine(Path.GetTempPath(), "GerbeePDF-Updates");
                var saved = await UpdateCheckerService.DownloadAssetAsync(asset, dlDir, p =>
                    win.Dispatcher.Invoke(() => progress.Value = p * 100));
                if (saved.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                {
                    if (MessageBox.Show(win, $"安装包已下载完成：\n{saved}\n\n是否立即运行安装程序？", "下载完成", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes)
                    {
                        Process.Start(new ProcessStartInfo(saved) { UseShellExecute = true });
                    }
                }
                else
                {
                    MessageBox.Show(win, $"便携版压缩包已下载至：\n{saved}\n将在资源管理器中为你打开。", "下载完成", MessageBoxButton.OK, MessageBoxImage.Information);
                    DialogHelpers.RevealInExplorer(saved);
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"下载失败：{ex.Message}", "更新错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                progress.Visibility = Visibility.Collapsed;
            }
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
                    downloadBtn.IsEnabled = true;
                }
                else
                {
                    updStatus.Text = $"当前已是最新版本 v{lastCheck.CurrentVersion}（线上最新 v{lastCheck.LatestVersion}）。";
                }
                updNotes.Text = string.IsNullOrWhiteSpace(lastCheck.ReleaseNotes) ? "(无更新说明)" : lastCheck.ReleaseNotes;
            }
            catch (Exception ex)
            {
                updStatus.Text = $"检查失败：{ex.Message}";
            }
        });
        checkBtn.Margin = new Thickness(0);

        var updBtnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        updBtnRow.Children.Add(checkBtn);
        updBtnRow.Children.Add(downloadBtn);

        updPanel.Children.Add(updStatus);
        updPanel.Children.Add(updNotes);
        updPanel.Children.Add(progress);
        updPanel.Children.Add(updBtnRow);
        tabs.Items.Add(new TabItem { Header = "检查更新", Content = updPanel });

        tabs.SelectedIndex = Math.Clamp(initialTabIndex, 0, 2);

        var close = DialogHelpers.MakePrimaryButton("保存并关闭", (_, _) =>
        {
            if (double.TryParse(dpiBox.Text, out var d)) prefs.DefaultExportDpi = Math.Clamp(d, 72, 600);
            if (double.TryParse(zoomBox.Text, out var z)) prefs.DefaultZoom = Math.Clamp(z / 100.0, 0.25, 4.0);
            win.Close();
        });

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "设置",
            "GerbeePDF for Windows 偏好、右键菜单与离线更新设置。",
            tabs,
            [close],
            scrollableBody: false);
        win.ShowDialog();
    }

    public static void ShowAboutWindow(Window owner, AppUserPreferences prefs)
    {
        var win = DialogHelpers.CreateDialog(owner, "关于 GerbeePDF", 500, 380);
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";

        var body = new StackPanel();
        body.Children.Add(new TextBlock
        {
            Text = $"Windows x64 · {mode} · MITNC-1.1",
            Foreground = Brushes.DimGray,
            Margin = new Thickness(0, 0, 0, 12)
        });
        body.Children.Add(new TextBlock
        {
            Text = "本地离线 PDF 桌面工作台——无云端、无账号、无上传、零隐私泄露。\n引擎栈：PDFiumCore (Apache-2.0) + PDFsharp-WPF 6.2.4 (MIT) + PdfPig (Apache-2.0) + Windows.Media.Ocr。",
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 20,
            Margin = new Thickness(0, 0, 0, 14)
        });

        var actions = new WrapPanel();
        var coffee = DialogHelpers.MakeSecondaryButton("请作者喝咖啡 ☕", (_, _) => ShowDonateWindow(win));
        coffee.Margin = new Thickness(0, 0, 8, 8);
        var log = DialogHelpers.MakeSecondaryButton("更新日志", (_, _) => ShowChangelogWindow(win));
        log.Margin = new Thickness(0, 0, 8, 8);
        var upd = DialogHelpers.MakeSecondaryButton("检查更新", (_, _) => ShowSettingsWindow(win, prefs, initialTabIndex: 2));
        upd.Margin = new Thickness(0, 0, 8, 8);
        var gh = DialogHelpers.MakeSecondaryButton("GitHub 仓库", (_, _) =>
            Process.Start(new ProcessStartInfo(GerbeeAppInfo.GithubUrl) { UseShellExecute = true }));
        gh.Margin = new Thickness(0, 0, 8, 8);

        actions.Children.Add(coffee);
        actions.Children.Add(log);
        actions.Children.Add(upd);
        actions.Children.Add(gh);
        body.Children.Add(actions);

        var close = DialogHelpers.MakePrimaryButton("关闭", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout($"GerbeePDF v{GerbeeAppInfo.Version}", "本地离线 PDF 桌面工作台", body, [close]);
        win.ShowDialog();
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
}
