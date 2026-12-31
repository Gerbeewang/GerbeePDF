// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Controls;
using GerbeePDF.Desktop.Hotkeys;
using GerbeePDF.Desktop.Ui;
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
/// 统一现代双栏「设置 / 关于 GerbeePDF」窗口（与主界面、二级工具菜单共用 WinUiTokens / WinUiControls 设计系统）：
/// - 顶部品牌栏 + 版本胶囊 + 关闭 × 按钮；
/// - 左侧固定导航栏（关于 / 通用设置 / 右键与默认应用 / 检查更新 / 快捷键）+ 底部离线状态卡；
/// - 右侧统一白底圆角卡片区，其中快捷键页采用固定表头 + 独立键帽 + 老板键专属蓝卡 + 独立滚屏，无上下截断；
/// - 底部操作栏提供「取消」（回滚会话修改）与「保存并关闭」。
/// </summary>
internal static class SettingsAndAboutDialogs
{
    public static void ShowAboutWindow(Window owner, AppUserPreferences prefs) =>
        ShowAboutOrSettingsDialog(owner, prefs, unifiedTabIndex: 0);

    public static void ShowSettingsWindow(Window owner, AppUserPreferences prefs, int initialTabIndex = 0) =>
        ShowAboutOrSettingsDialog(owner, prefs, unifiedTabIndex: Math.Clamp(initialTabIndex, 0, 3) + 1);

    private static void ShowAboutOrSettingsDialog(Window owner, AppUserPreferences prefs, int unifiedTabIndex)
    {
        var win = DialogHelpers.CreateDialog(owner, "设置 / 关于 GerbeePDF", 980, 700, resizable: true);
        win.MinWidth = 760;
        win.MinHeight = 520;
        win.Background = WinUiTokens.SurfaceSubtleBrush;

        // 拍摄快捷键快照，点击「取消」或右上角关闭时回滚未保存的更改
        var shortcutService = CommandShortcutService.Local;
        var origShortcuts = shortcutService.LocalBindings.ToDictionary(kv => kv.Key, kv => kv.Value, StringComparer.Ordinal);
        var origBossKey = shortcutService.BossKey;
        var committed = false;

        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";

        void RestoreShortcutsSnapshot()
        {
            shortcutService.ResetAll();
            foreach (var (idStr, chord) in origShortcuts)
            {
                if (CommandRegistry.Definition(idStr) is { } def)
                    shortcutService.SetBinding(chord, def.Id, replaceConflicts: true);
            }
            if (origBossKey is not null)
                shortcutService.SetBossKey(origBossKey, replaceConflicts: true);
        }

        // === 顶层三行网格：Header / Body(左导航 + 右内容) / Footer ===
        var root = new Grid { Background = WinUiTokens.SurfaceSubtleBrush };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // --- 顶部栏 ---
        var headerBar = new Border
        {
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(20, 12, 20, 12)
        };
        var headerGrid = new Grid();
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var brandRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        brandRow.Children.Add(AppBrandIcons.CreateBrandImage(28));
        brandRow.Children.Add(new TextBlock
        {
            Text = "设置",
            FontSize = 15,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Margin = new Thickness(10, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center
        });
        brandRow.Children.Add(new TextBlock
        {
            Text = "/",
            FontSize = 14,
            Foreground = WinUiTokens.BorderStrongBrush,
            Margin = new Thickness(8, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center
        });
        brandRow.Children.Add(new TextBlock
        {
            Text = "关于 GerbeePDF",
            FontSize = 13.5,
            FontWeight = FontWeights.Medium,
            Foreground = WinUiTokens.TextMutedBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        var verPill = WinUiControls.MakePillBadge($"v{GerbeeAppInfo.Version}", WinUiTokens.BrandBlueSoft, WinUiTokens.BrandBlueHover, WinUiTokens.BrandBlueBorder, 11);
        verPill.Margin = new Thickness(10, 0, 0, 0);
        brandRow.Children.Add(verPill);
        Grid.SetColumn(brandRow, 0);
        headerGrid.Children.Add(brandRow);

        var headerClose = WinUiControls.MakeIconCloseButton("关闭 (Esc)", () => win.Close());
        Grid.SetColumn(headerClose, 1);
        headerGrid.Children.Add(headerClose);

        headerBar.Child = headerGrid;
        Grid.SetRow(headerBar, 0);
        root.Children.Add(headerBar);

        // --- 中部双栏 ---
        var bodyGrid = new Grid();
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(212) });
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // 左侧导航栏（3 行：标题 + 滚动导航项 + 底部固定离线状态卡，绝不截断）
        var sidebarBorder = new Border
        {
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 0, 1, 0)
        };
        var sidebarGrid = new Grid();
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var navSectionLabel = new TextBlock
        {
            Text = "系统与偏好",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPlaceholderBrush,
            Margin = new Thickness(20, 18, 16, 8)
        };
        Grid.SetRow(navSectionLabel, 0);
        sidebarGrid.Children.Add(navSectionLabel);

        var navStack = new StackPanel { Margin = new Thickness(12, 0, 12, 8) };
        var navScroll = new ScrollViewer
        {
            Content = navStack,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        Grid.SetRow(navScroll, 1);
        sidebarGrid.Children.Add(navScroll);

        // 左下角离线状态卡片
        var statusCard = new Border
        {
            Margin = new Thickness(12, 8, 12, 14),
            Padding = new Thickness(14, 11, 14, 11),
            CornerRadius = new CornerRadius(10),
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(1)
        };
        var statusStack = new StackPanel();
        statusStack.Children.Add(new TextBlock
        {
            Text = $"GerbeePDF v{GerbeeAppInfo.Version}",
            FontSize = 12.5,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush
        });
        var offlineRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 5, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        offlineRow.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = WinUiTokens.Freeze(new SolidColorBrush(WinUiTokens.StatusReady)), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
        offlineRow.Children.Add(new TextBlock { Text = "100% 本地离线运行", FontSize = 11.5, Foreground = WinUiTokens.TextMutedBrush, VerticalAlignment = VerticalAlignment.Center });
        statusStack.Children.Add(offlineRow);
        statusCard.Child = statusStack;
        Grid.SetRow(statusCard, 2);
        sidebarGrid.Children.Add(statusCard);

        sidebarBorder.Child = sidebarGrid;
        Grid.SetColumn(sidebarBorder, 0);
        bodyGrid.Children.Add(sidebarBorder);

        // 右侧内容宿主与底部提示文案
        var contentHost = new Grid { ClipToBounds = true };
        Grid.SetColumn(contentHost, 1);
        bodyGrid.Children.Add(contentHost);

        Grid.SetRow(bodyGrid, 1);
        root.Children.Add(bodyGrid);

        // === 5 个页面的通用输入控件（提前声明以便保存时统一读取） ===
        var dpiBox = MakeModernTextBox(prefs.DefaultExportDpi.ToString("0"), 110);
        var zoomBox = MakeModernTextBox(((int)Math.Round(prefs.DefaultZoom * 100)).ToString(), 110);
        var autoOcrCheck = new CheckBox
        {
            Content = new TextBlock
            {
                Text = "打开文档时自动识别扫描页文字（仅叠加透明文字选择层，便于划词复制，绝不修改原 PDF 字体与排版）",
                TextWrapping = TextWrapping.Wrap,
                Foreground = WinUiTokens.TextPrimaryBrush,
                FontSize = 12.5
            },
            IsChecked = prefs.AutoOcrForSelection,
            Margin = new Thickness(0, 8, 0, 0),
            VerticalContentAlignment = VerticalAlignment.Center
        };

        var footerHintText = new TextBlock
        {
            Text = "点击任意键位即可重新录制 · 按 Esc 取消",
            FontSize = 12,
            Foreground = WinUiTokens.TextMutedBrush,
            VerticalAlignment = VerticalAlignment.Center
        };

        Action<int>? selectPage = null;

        // 构建 5 个页面
        var page0About = BuildAboutPage(win, mode, idx => selectPage?.Invoke(idx));
        var page1General = BuildGeneralPage(win, mode, dpiBox, zoomBox, autoOcrCheck);
        var page2Shell = BuildShellPage(win);
        var page3Update = BuildUpdatePage(win);
        var page4Shortcuts = BuildShortcutsTab(win);

        var pages = new UIElement[] { page0About, page1General, page2Shell, page3Update, page4Shortcuts };
        foreach (var p in pages)
        {
            p.Visibility = Visibility.Collapsed;
            contentHost.Children.Add(p);
        }

        // 左侧导航按钮构造
        var navSpecs = new (string Label, string Icon)[]
        {
            ("关于", WinIcons.Info),
            ("通用设置", WinIcons.Sliders),
            ("右键与默认应用", WinIcons.Pointer),
            ("检查更新", WinIcons.Refresh),
            ("快捷键", WinIcons.Keyboard),
        };

        var navButtons = new List<(Button Btn, Border Indicator, Border Bg, TextBlock Label, Viewbox IconHost, string IconPath)>();

        for (var i = 0; i < navSpecs.Length; i++)
        {
            var idx = i;
            var spec = navSpecs[i];

            var rowGrid = new Grid { Height = 38 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var indicator = new Border
            {
                Width = 3,
                Height = 18,
                CornerRadius = new CornerRadius(1.5),
                Background = Brushes.Transparent,
                Margin = new Thickness(0, 0, 10, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(indicator, 0);
            rowGrid.Children.Add(indicator);

            var iconHost = WinIcons.MakeIcon(spec.Icon, WinUiTokens.TextSecondaryBrush, 16, 1.85);
            iconHost.Margin = new Thickness(0, 0, 10, 0);
            iconHost.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(iconHost, 1);
            rowGrid.Children.Add(iconHost);

            var labelTb = new TextBlock
            {
                Text = spec.Label,
                FontSize = 13.5,
                FontWeight = FontWeights.Medium,
                Foreground = WinUiTokens.TextSecondaryBrush,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(labelTb, 2);
            rowGrid.Children.Add(labelTb);

            var bg = new Border
            {
                CornerRadius = new CornerRadius(9),
                Background = Brushes.Transparent,
                BorderBrush = Brushes.Transparent,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(4, 0, 10, 0),
                Child = rowGrid
            };

            var btn = new Button
            {
                Style = null,
                Margin = new Thickness(0, 0, 0, 4),
                Padding = new Thickness(0),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand,
                FocusVisualStyle = null,
                Template = WinUiControls.CreateRoundedButtonTemplate(new CornerRadius(9), HorizontalAlignment.Stretch, VerticalAlignment.Stretch),
                Content = bg
            };
            btn.Click += (_, _) => selectPage?.Invoke(idx);
            navButtons.Add((btn, indicator, bg, labelTb, iconHost, spec.Icon));
            navStack.Children.Add(btn);
        }

        var activeIndex = -1;
        selectPage = idx =>
        {
            idx = Math.Clamp(idx, 0, pages.Length - 1);
            activeIndex = idx;
            for (var i = 0; i < pages.Length; i++)
            {
                pages[i].Visibility = i == idx ? Visibility.Visible : Visibility.Collapsed;
                var item = navButtons[i];
                var active = i == idx;
                item.Bg.Background = active ? WinUiTokens.BrandBlueSoftBrush : Brushes.Transparent;
                item.Bg.BorderBrush = active ? WinUiTokens.BrandBlueBorderBrush : Brushes.Transparent;
                item.Indicator.Background = active ? WinUiTokens.BrandBlueBrush : Brushes.Transparent;
                item.Label.Foreground = active ? WinUiTokens.BrandBlueHoverBrush : WinUiTokens.TextPrimaryBrush;
                item.Label.FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium;

                // 同步图标颜色
                var row = (Grid)item.Bg.Child;
                var newIcon = WinIcons.MakeIcon(item.IconPath, active ? WinUiTokens.BrandBlueBrush : WinUiTokens.TextSecondaryBrush, 16, 1.85);
                newIcon.Margin = new Thickness(0, 0, 10, 0);
                newIcon.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(newIcon, 1);
                row.Children.RemoveAt(1);
                row.Children.Insert(1, newIcon);
            }
            footerHintText.Text = idx == 4
                ? "点击任意键位即可重新录制 · 按 Esc 取消"
                : "所有配置均保存在本地，100% 离线运行";
        };

        // 悬停柔和高亮（非激活项）
        for (var i = 0; i < navButtons.Count; i++)
        {
            var idx = i;
            var item = navButtons[i];
            item.Btn.MouseEnter += (_, _) => { if (activeIndex != idx) item.Bg.Background = WinUiTokens.SurfaceSubtleBrush; };
            item.Btn.MouseLeave += (_, _) => { if (activeIndex != idx) item.Bg.Background = Brushes.Transparent; };
        }

        selectPage(Math.Clamp(unifiedTabIndex, 0, 4));

        // --- 底部操作栏 ---
        var footerBar = new Border
        {
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 1, 0, 0),
            Padding = new Thickness(24, 12, 24, 12)
        };
        var footerGrid = new Grid();
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var hintStack = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var hintIcon = WinIcons.MakeIcon(WinIcons.Info, WinUiTokens.TextMutedBrush, 14, 1.8);
        hintIcon.Margin = new Thickness(0, 0, 6, 0);
        hintIcon.VerticalAlignment = VerticalAlignment.Center;
        hintStack.Children.Add(hintIcon);
        hintStack.Children.Add(footerHintText);
        Grid.SetColumn(hintStack, 0);
        footerGrid.Children.Add(hintStack);

        void ApplyGeneralPrefs()
        {
            if (double.TryParse(dpiBox.Text, out var d)) prefs.DefaultExportDpi = Math.Clamp(d, 72, 600);
            if (double.TryParse(zoomBox.Text, out var z)) prefs.DefaultZoom = Math.Clamp(z / 100.0, 0.25, 4.0);
            prefs.AutoOcrForSelection = autoOcrCheck.IsChecked == true;
        }

        var footerBtns = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var cancelBtn = WinUiControls.MakeSecondaryButton("取消", (_, _) =>
        {
            committed = false;
            win.Close();
        }, radius: 9, padding: new Thickness(18, 8, 18, 8));
        var saveBtn = WinUiControls.MakePrimaryButton("保存并关闭", (_, _) =>
        {
            committed = true;
            ApplyGeneralPrefs();
            win.Close();
        }, radius: 9, padding: new Thickness(22, 8, 22, 8));
        saveBtn.Margin = new Thickness(10, 0, 0, 0);
        footerBtns.Children.Add(cancelBtn);
        footerBtns.Children.Add(saveBtn);
        Grid.SetColumn(footerBtns, 1);
        footerGrid.Children.Add(footerBtns);

        footerBar.Child = footerGrid;
        Grid.SetRow(footerBar, 2);
        root.Children.Add(footerBar);

        win.Closing += (_, _) =>
        {
            if (!committed)
                RestoreShortcutsSnapshot();
        };

        win.Content = root;
        win.ShowDialog();
    }

    private static TextBox MakeModernTextBox(string initial, double width)
    {
        var tb = new TextBox
        {
            Text = initial,
            Width = width,
            Height = 34,
            Padding = new Thickness(10, 4, 10, 4),
            VerticalContentAlignment = VerticalAlignment.Center,
            Background = WinUiTokens.SurfaceBrush,
            Foreground = WinUiTokens.TextPrimaryBrush,
            BorderBrush = WinUiTokens.BorderStrongBrush,
            BorderThickness = new Thickness(1),
            FontSize = 13
        };
        return tb;
    }

    private static Border MakeSectionCard(UIElement child, Thickness? padding = null) =>
        new()
        {
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            Padding = padding ?? new Thickness(20, 16, 20, 16),
            Margin = new Thickness(0, 0, 0, 14),
            Child = child
        };

    private static UIElement MakePageHeader(string title, string subtitle, UIElement? badge = null)
    {
        var stack = new StackPanel { Margin = new Thickness(0, 0, 0, 16) };
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 20,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        if (badge is not null) row.Children.Add(badge);
        stack.Children.Add(row);
        if (!string.IsNullOrWhiteSpace(subtitle))
        {
            stack.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 12.5,
                Foreground = WinUiTokens.TextMutedBrush,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 0)
            });
        }
        return stack;
    }

    private static UIElement BuildAboutPage(Window win, string mode, Action<int> navigateTo)
    {
        var body = new StackPanel { Margin = new Thickness(28, 22, 28, 22) };
        var aboutHeader = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 16)
        };
        aboutHeader.Children.Add(AppBrandIcons.CreateBrandImage(56, new Thickness(0, 0, 14, 0)));
        var aboutTitleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        aboutTitleStack.Children.Add(new TextBlock
        {
            Text = $"GerbeePDF v{GerbeeAppInfo.Version}",
            FontSize = 20,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush
        });
        aboutTitleStack.Children.Add(new TextBlock
        {
            Text = $"Windows x64 · {mode} · MITNC-1.1",
            FontSize = 12.5,
            Foreground = WinUiTokens.TextMutedBrush,
            Margin = new Thickness(0, 4, 0, 0)
        });
        aboutHeader.Children.Add(aboutTitleStack);
        body.Children.Add(aboutHeader);

        var introStack = new StackPanel();
        introStack.Children.Add(new TextBlock
        {
            Text = "本地离线 PDF 桌面工作台——无云端、无账号、无上传、零隐私泄露。",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            TextWrapping = TextWrapping.Wrap
        });
        introStack.Children.Add(new TextBlock
        {
            Text = "引擎栈：PDFiumCore (Apache-2.0) + PDFsharp-WPF 6.2.4 (MIT) + PdfPig (Apache-2.0) + Windows.Media.Ocr。",
            FontSize = 12.5,
            Foreground = WinUiTokens.TextMutedBrush,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0)
        });
        body.Children.Add(MakeSectionCard(introStack));

        var quickCard = new StackPanel();
        quickCard.Children.Add(new TextBlock
        {
            Text = "快速配置入口",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Margin = new Thickness(0, 0, 0, 12)
        });
        var configActions = new WrapPanel();
        void AddJump(string text, string icon, Action act)
        {
            var b = WinUiControls.MakeSecondaryButton(text, (_, _) => act(), icon);
            b.Margin = new Thickness(0, 0, 10, 8);
            configActions.Children.Add(b);
        }
        AddJump("通用设置", WinIcons.Sliders, () => navigateTo(1));
        AddJump("右键菜单与默认应用", WinIcons.Pointer, () => navigateTo(2));
        AddJump("检查更新", WinIcons.Refresh, () => navigateTo(3));
        AddJump("快捷键与老板键", WinIcons.Keyboard, () => navigateTo(4));
        quickCard.Children.Add(configActions);
        body.Children.Add(MakeSectionCard(quickCard));

        var moreCard = new StackPanel();
        moreCard.Children.Add(new TextBlock
        {
            Text = "更多信息与支持",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Margin = new Thickness(0, 0, 0, 12)
        });
        var aboutActions = new WrapPanel();
        var coffee = WinUiControls.MakeSecondaryButton("请作者喝咖啡 ☕", (_, _) => ShowDonateWindow(win));
        coffee.Margin = new Thickness(0, 0, 10, 8);
        var log = WinUiControls.MakeSecondaryButton("更新日志", (_, _) => ShowChangelogWindow(win));
        log.Margin = new Thickness(0, 0, 10, 8);
        var gh = WinUiControls.MakeSecondaryButton("GitHub 仓库", (_, _) =>
            Process.Start(new ProcessStartInfo(GerbeeAppInfo.GithubUrl) { UseShellExecute = true }));
        gh.Margin = new Thickness(0, 0, 10, 8);
        aboutActions.Children.Add(coffee);
        aboutActions.Children.Add(log);
        aboutActions.Children.Add(gh);
        moreCard.Children.Add(aboutActions);
        body.Children.Add(MakeSectionCard(moreCard));

        return new ScrollViewer
        {
            Content = body,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
    }

    private static UIElement BuildGeneralPage(Window win, string mode, TextBox dpiBox, TextBox zoomBox, CheckBox autoOcrCheck)
    {
        var body = new StackPanel { Margin = new Thickness(28, 22, 28, 22) };
        body.Children.Add(MakePageHeader("通用设置", "阅读、导出默认参数与 AI 助手配置"));

        var paramsStack = new StackPanel();
        paramsStack.Children.Add(DialogHelpers.MakeLabeledRow("默认导出 DPI", dpiBox, 130));
        paramsStack.Children.Add(DialogHelpers.MakeLabeledRow("默认缩放 (%)", zoomBox, 130));
        paramsStack.Children.Add(autoOcrCheck);
        body.Children.Add(MakeSectionCard(paramsStack));

        var aiStack = new StackPanel();
        aiStack.Children.Add(new TextBlock
        {
            Text = "AI 助手配置",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Margin = new Thickness(0, 0, 0, 6)
        });
        aiStack.Children.Add(new TextBlock
        {
            Text = "管理离线本地大模型（GGUF）或在线 API 服务商、API Key 与默认推理参数。",
            FontSize = 12,
            Foreground = WinUiTokens.TextMutedBrush,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 12)
        });
        var aiSettingsBtn = WinUiControls.MakeSecondaryButton("打开 AI 助手设置…", (_, _) => V1FeatureDialogs.ShowAiSettingsDialog(win), WinIcons.Sparkle);
        aiSettingsBtn.HorizontalAlignment = HorizontalAlignment.Left;
        aiStack.Children.Add(aiSettingsBtn);
        body.Children.Add(MakeSectionCard(aiStack));

        var ocrLangs = WindowsOcrAvailability.GetInstalledLanguages();
        var envText = new TextBlock
        {
            Text = $"运行形态：{mode}\n" +
                   $"程序目录：{AppContext.BaseDirectory}\n" +
                   $"离线 OCR 语言包：{(ocrLangs.Count > 0 ? string.Join(", ", ocrLangs.Select(l => l.LanguageTag)) : "未检测到（可在 Windows 设置中安装）")}",
            Foreground = WinUiTokens.TextMutedBrush,
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 20
        };
        body.Children.Add(MakeSectionCard(envText));

        return new ScrollViewer
        {
            Content = body,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
    }

    private static UIElement BuildShellPage(Window win)
    {
        var body = new StackPanel { Margin = new Thickness(28, 22, 28, 22) };
        body.Children.Add(MakePageHeader("右键与默认应用", "配置 .pdf 默认打开方式、每周自动巡查与资源管理器右键菜单"));

        var statusBadge = new TextBlock { FontWeight = FontWeights.SemiBold, FontSize = 12.5, TextWrapping = TextWrapping.Wrap, LineHeight = 20 };
        var guardStatusText = new TextBlock { Foreground = WinUiTokens.TextMutedBrush, FontSize = 12, TextWrapping = TextWrapping.Wrap, LineHeight = 19, Margin = new Thickness(0, 8, 0, 0) };

        void RefreshShellStatus()
        {
            var ok = ExplorerContextMenuService.IsRegistered();
            var defOk = ExplorerContextMenuService.IsDefaultAppRegistered();
            var exe = Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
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
                : $"当前 .pdf 默认打开方式：{System.IO.Path.GetFileName(current)}（点击下方按钮可改为 GerbeePDF）";
            statusBadge.Text = menuLine + "\n" + defLine + "\n" + pdfLine;
            statusBadge.Foreground = (ok && defOk && isDefaultPdf) ? WinUiTokens.SuccessTextBrush : WinUiTokens.AmberTextBrush;
            guardStatusText.Text = (guard.Enabled
                ? "每周巡查：已开启（每周日 09:00 自动检查 .pdf 默认打开方式，被改掉会改回 GerbeePDF）"
                : "每周巡查：已关闭（不会自动检查/改回默认打开方式）")
                + (guard.Enabled && !taskExists ? "\n提示：计划任务尚未创建，点击「立即设为默认并巡查」可重新创建。" : "")
                + (guard.LastCheckUtc.HasValue ? $"\n上次巡查：{guard.LastCheckUtc.Value.ToLocalTime():yyyy-MM-dd HH:mm}" : "");
        }
        RefreshShellStatus();

        var statusStack = new StackPanel();
        statusStack.Children.Add(statusBadge);
        statusStack.Children.Add(guardStatusText);
        body.Children.Add(MakeSectionCard(statusStack));

        var actionStack = new StackPanel();
        var guardToggle = new CheckBox
        {
            Content = new TextBlock
            {
                Text = "开启每周巡查（每周自动检查 .pdf 默认打开方式，被改掉则改回 GerbeePDF；关闭后不再自动改回）",
                TextWrapping = TextWrapping.Wrap,
                Foreground = WinUiTokens.TextPrimaryBrush,
                FontSize = 12.5
            },
            IsChecked = DefaultAppGuardService.LoadSettings().Enabled,
            VerticalContentAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 12)
        };
        guardToggle.Checked += (_, _) =>
        {
            var exe = Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
            DefaultAppGuardService.SetEnabled(true, exe);
            RefreshShellStatus();
        };
        guardToggle.Unchecked += (_, _) =>
        {
            var exe = Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
            DefaultAppGuardService.SetEnabled(false, exe);
            RefreshShellStatus();
        };

        var regBtn = WinUiControls.MakePrimaryButton("立即设为默认并巡查", (_, _) =>
        {
            try
            {
                var exe = Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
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
        regBtn.Margin = new Thickness(0, 0, 10, 8);

        var openDefaultAppsBtn = WinUiControls.MakeSecondaryButton("打开 Windows 默认应用设置…", (_, _) =>
        {
            try
            {
                var exe = Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "GerbeePDF.exe");
                ExplorerContextMenuService.EnsureDefaultAppRegistered(exe);
                RefreshShellStatus();
                DefaultAppGuardService.OpenDefaultAppsSettings();
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"打开系统设置失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        openDefaultAppsBtn.Margin = new Thickness(0, 0, 10, 8);

        var unregBtn = WinUiControls.MakeSecondaryButton("移除右键菜单", (_, _) =>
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
        unregBtn.Margin = new Thickness(0, 0, 0, 8);

        var shellBtns = new WrapPanel();
        shellBtns.Children.Add(regBtn);
        shellBtns.Children.Add(openDefaultAppsBtn);
        shellBtns.Children.Add(unregBtn);

        actionStack.Children.Add(guardToggle);
        actionStack.Children.Add(shellBtns);
        actionStack.Children.Add(new TextBlock
        {
            Text = "启用后可在资源管理器右键 PDF / 图片直接使用：用 GerbeePDF 打开、快速合并为 PDF、压缩 PDF、导出为图片。",
            TextWrapping = TextWrapping.Wrap,
            Foreground = WinUiTokens.TextMutedBrush,
            FontSize = 12,
            Margin = new Thickness(0, 6, 0, 0)
        });
        body.Children.Add(MakeSectionCard(actionStack));

        return new ScrollViewer
        {
            Content = body,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
    }

    private static UIElement BuildUpdatePage(Window win)
    {
        var body = new StackPanel { Margin = new Thickness(28, 22, 28, 22) };
        body.Children.Add(MakePageHeader("检查更新", "对比 GitHub Releases 最新版本，自动校验 SHA-256 并更新"));

        var updStack = new StackPanel();
        var updStatus = new TextBlock
        {
            Text = $"当前版本：v{GerbeeAppInfo.Version}（Windows x64 · {(GerbeeAppInfo.IsPortableMode() ? "便携版" : "安装版")}）",
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 10)
        };
        var updNotes = new TextBox
        {
            IsReadOnly = true,
            Height = 180,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = WinUiTokens.SurfaceSubtleBrush,
            Foreground = WinUiTokens.TextSecondaryBrush,
            BorderBrush = WinUiTokens.BorderDefaultBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 8, 10, 8),
            Text = "点击「检查更新」对比 GitHub Releases 最新版本（严格匹配 Windows x64 安装包）。"
        };
        var progress = new ProgressBar { Height = 6, Margin = new Thickness(0, 10, 0, 4), Visibility = Visibility.Collapsed };
        UpdateCheckResult? lastCheck = null;

        var downloadBtn = WinUiControls.MakePrimaryButton("下载并自动更新", async (_, _) =>
        {
            if (lastCheck?.RecommendedAsset is null)
            {
                Process.Start(new ProcessStartInfo(lastCheck?.ReleasePageUrl ?? GerbeeAppInfo.ReleasesUrl) { UseShellExecute = true });
                return;
            }
            await RunWindowsUpdateFlowAsync(win, lastCheck, progress, updStatus);
        });
        downloadBtn.IsEnabled = false;
        downloadBtn.Margin = new Thickness(10, 0, 0, 0);

        var checkBtn = WinUiControls.MakeSecondaryButton("检查更新", async (_, _) =>
        {
            updStatus.Text = "正在检查最新版本（优先 GitHub，10 秒超时自动切国内镜像站）…";
            downloadBtn.IsEnabled = false;
            try
            {
                lastCheck = await UpdateCheckerService.CheckForUpdateAsync();
                var sourceTag = lastCheck.Source == UpdateReleaseSource.Mirror ? "（来自国内镜像站）" : "";
                if (lastCheck.HasUpdate)
                {
                    var assetText = lastCheck.RecommendedAsset is not null
                        ? $"{lastCheck.RecommendedAsset.Name} ({ByteSizeFormatter.Format(lastCheck.RecommendedAsset.Size)})"
                        : "请前往 Releases 页面手动下载";
                    updStatus.Text = $"发现新版本 v{lastCheck.LatestVersion}{sourceTag}！（推荐资产：{assetText}）";
                    updNotes.Text = string.IsNullOrWhiteSpace(lastCheck.ReleaseNotes) ? "(无更新说明)" : lastCheck.ReleaseNotes;
                    downloadBtn.IsEnabled = true;
                    MainWindow.SetSharedAvailableUpdate(lastCheck);
                    ShowUpdateNotesDialog(win, lastCheck, onSkipped: () => MainWindow.SetSharedAvailableUpdate(null));
                }
                else
                {
                    updStatus.Text = $"当前已是最新版本 v{lastCheck.CurrentVersion}（线上最新 v{lastCheck.LatestVersion}{sourceTag}）。";
                    updNotes.Text = string.IsNullOrWhiteSpace(lastCheck.ReleaseNotes) ? "(无更新说明)" : lastCheck.ReleaseNotes;
                }
            }
            catch (Exception ex)
            {
                updStatus.Text = $"检查失败：{ex.Message}";
            }
        }, WinIcons.Refresh);

        var autoCheckBox = new CheckBox
        {
            Content = "启动时自动检查新版本并弹窗提醒",
            IsChecked = UpdatePreferencesStore.Load().AutoCheckOnLaunch,
            Foreground = WinUiTokens.TextPrimaryBrush,
            FontSize = 12.5,
            Margin = new Thickness(0, 0, 0, 6)
        };
        autoCheckBox.Checked += (_, _) =>
        {
            var p = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(p with { AutoCheckOnLaunch = true });
        };
        autoCheckBox.Unchecked += (_, _) =>
        {
            var p = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(p with { AutoCheckOnLaunch = false });
        };

        var autoDownloadBox = new CheckBox
        {
            Content = "以后自动下载并安装更新",
            IsChecked = UpdatePreferencesStore.Load().AutoDownloadAndInstall,
            Foreground = WinUiTokens.TextPrimaryBrush,
            FontSize = 12.5,
            Margin = new Thickness(0, 0, 0, 12)
        };
        autoDownloadBox.Checked += (_, _) =>
        {
            var p = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(p with { AutoDownloadAndInstall = true });
        };
        autoDownloadBox.Unchecked += (_, _) =>
        {
            var p = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(p with { AutoDownloadAndInstall = false });
        };

        var updBtnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 14, 0, 0) };
        updBtnRow.Children.Add(checkBtn);
        updBtnRow.Children.Add(downloadBtn);

        updStack.Children.Add(autoCheckBox);
        updStack.Children.Add(autoDownloadBox);
        updStack.Children.Add(updStatus);
        updStack.Children.Add(updNotes);
        updStack.Children.Add(progress);
        updStack.Children.Add(updBtnRow);
        body.Children.Add(MakeSectionCard(updStack));

        return new ScrollViewer
        {
            Content = body,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
    }

    // MARK: - #28 自定义快捷键 + 老板键页（严格对齐设计稿）

    private static Action? _activeShortcutsRefresh;

    /// <summary>快捷键配置变更时（含老板键注册结果）刷新当前打开的设置窗口快捷键页。</summary>
    public static void NotifyShortcutsChanged()
    {
        _activeShortcutsRefresh?.Invoke();
    }

    private static UIElement BuildShortcutsTab(Window owner)
    {
        var root = new Grid { Margin = new Thickness(28, 22, 28, 16) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Header
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Search + Actions
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Boss key card
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Table card

        var countText = new TextBlock
        {
            Text = $"共 {CommandRegistry.All.Count} 项",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextSecondaryBrush
        };
        var countBadge = new Border
        {
            Margin = new Thickness(10, 0, 0, 0),
            Padding = new Thickness(9, 2, 9, 2),
            CornerRadius = new CornerRadius(10),
            Background = WinUiTokens.SurfaceMutedBrush,
            BorderBrush = WinUiTokens.BorderDefaultBrush,
            BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = countText
        };
        var header = MakePageHeader("快捷键", "点击键位即可重新录制 · 所有修改在点击「保存并关闭」后生效", countBadge);
        Grid.SetRow(header, 0);
        root.Children.Add(header);

        // 搜索栏 + 恢复推荐键位 + 清空全部
        var toolbarGrid = new Grid { Margin = new Thickness(0, 0, 0, 14) };
        toolbarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        toolbarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        toolbarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var searchShell = WinUiControls.MakeSearchBox("搜索功能或快捷键…", out var searchBox, out _, height: 38);
        searchShell.Background = WinUiTokens.SurfaceBrush;
        searchShell.Margin = new Thickness(0, 0, 10, 0);
        Grid.SetColumn(searchShell, 0);
        toolbarGrid.Children.Add(searchShell);

        var resetRecBtn = WinUiControls.MakeSecondaryButton("恢复推荐键位", (_, _) =>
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
        }, WinIcons.RotateCcw, radius: 9, padding: new Thickness(14, 8, 14, 8));
        resetRecBtn.Margin = new Thickness(0, 0, 8, 0);
        Grid.SetColumn(resetRecBtn, 1);
        toolbarGrid.Children.Add(resetRecBtn);

        var resetAllBtn = WinUiControls.MakeSecondaryButton("清空全部", (_, _) =>
        {
            CommandShortcutService.Local.ResetAll();
        }, WinIcons.Trash, radius: 9, padding: new Thickness(14, 8, 14, 8));
        Grid.SetColumn(resetAllBtn, 2);
        toolbarGrid.Children.Add(resetAllBtn);

        Grid.SetRow(toolbarGrid, 1);
        root.Children.Add(toolbarGrid);

        // 老板键专属蓝框卡片
        var bossCard = new Border
        {
            Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xF0, 0xF6, 0xFF))),
            BorderBrush = WinUiTokens.BrandBlueBorderBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(18, 14, 18, 14),
            Margin = new Thickness(0, 0, 0, 14)
        };
        var bossGrid = new Grid();
        bossGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bossGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bossGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var bossBadge = WinIcons.MakeIconBadge(WinIcons.EyeOff, WinUiTokens.BrandBlue, Colors.White, 42, 20, 11);
        bossBadge.Margin = new Thickness(0, 0, 14, 0);
        Grid.SetColumn(bossBadge, 0);
        bossGrid.Children.Add(bossBadge);

        var bossInfo = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 16, 0) };
        var bossTitleRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        bossTitleRow.Children.Add(new TextBlock
        {
            Text = "隐藏 / 显示窗口（老板键）",
            FontSize = 14,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        var globalPill = WinUiControls.MakePillBadge("全局热键", Color.FromRgb(0xDB, 0xEA, 0xFE), WinUiTokens.BrandBlueHover, fontSize: 10.5);
        globalPill.Margin = new Thickness(8, 0, 0, 0);
        bossTitleRow.Children.Add(globalPill);
        bossInfo.Children.Add(bossTitleRow);
        bossInfo.Children.Add(new TextBlock
        {
            Text = "任意应用中按一下隐藏窗口，再按一下恢复；也可通过系统托盘恢复。",
            FontSize = 12,
            Foreground = WinUiTokens.TextSecondaryBrush,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 4, 0, 0)
        });
        var bossStatus = new TextBlock
        {
            Foreground = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xDC, 0x26, 0x26))),
            FontSize = 11.5,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 3, 0, 0),
            Visibility = Visibility.Collapsed
        };
        bossInfo.Children.Add(bossStatus);
        Grid.SetColumn(bossInfo, 1);
        bossGrid.Children.Add(bossInfo);

        var bossRight = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };
        var bossRecommend = new TextBlock
        {
            Text = "推荐 Ctrl+Alt+H",
            FontSize = 11,
            Foreground = WinUiTokens.TextMutedBrush,
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 5, 0, 0)
        };
        ShortcutRecorderControl? bossRecorder = null;
        bossRecorder = new ShortcutRecorderControl
        {
            Placeholder = "点击录制",
            IsBossKeyAccent = true,
            ShowInlineClearButton = true,
            HorizontalAlignment = HorizontalAlignment.Right,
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
            bossRecommend.Visibility = CommandShortcutService.Local.BossKey is null ? Visibility.Visible : Visibility.Collapsed;
            var msg = BossKeyCoordinator.Shared.StatusMessage ?? "";
            bossStatus.Text = msg;
            bossStatus.Visibility = string.IsNullOrWhiteSpace(msg) ? Visibility.Collapsed : Visibility.Visible;
        }
        RefreshBossStatus();
        bossRight.Children.Add(bossRecorder);
        bossRight.Children.Add(bossRecommend);
        Grid.SetColumn(bossRight, 2);
        bossGrid.Children.Add(bossRight);

        bossCard.Child = bossGrid;
        Grid.SetRow(bossCard, 2);
        root.Children.Add(bossCard);

        // === 快捷键表格白色圆角卡片（固定表头 + 独立可滚动列表，绝不上下截断） ===
        var tableCard = new Border
        {
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderDefaultBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            ClipToBounds = true
        };
        var tableGrid = new Grid();
        tableGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Header
        tableGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Scrollable rows

        var tableHeaderBorder = new Border
        {
            Background = WinUiTokens.SurfaceSubtleBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(20, 10, 32, 10)
        };
        var tableHeaderGrid = new Grid();
        tableHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        tableHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
        tableHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(76) });

        var hCol0 = new TextBlock { Text = "功能与说明", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = WinUiTokens.TextMutedBrush, VerticalAlignment = VerticalAlignment.Center };
        var hCol1 = new TextBlock { Text = "当前快捷键", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = WinUiTokens.TextMutedBrush, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
        var hCol2 = new TextBlock { Text = "操作", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = WinUiTokens.TextMutedBrush, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(hCol0, 0);
        Grid.SetColumn(hCol1, 1);
        Grid.SetColumn(hCol2, 2);
        tableHeaderGrid.Children.Add(hCol0);
        tableHeaderGrid.Children.Add(hCol1);
        tableHeaderGrid.Children.Add(hCol2);
        tableHeaderBorder.Child = tableHeaderGrid;
        Grid.SetRow(tableHeaderBorder, 0);
        tableGrid.Children.Add(tableHeaderBorder);

        var listPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        var listScroll = new ScrollViewer
        {
            Content = listPanel,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        Grid.SetRow(listScroll, 1);
        tableGrid.Children.Add(listScroll);
        tableCard.Child = tableGrid;
        Grid.SetRow(tableCard, 3);
        root.Children.Add(tableCard);

        void RebuildActions()
        {
            listPanel.Children.Clear();
            var query = searchBox.Text.Trim().ToLowerInvariant();
            var matchedCount = 0;

            foreach (var (category, defs) in CommandRegistry.GroupedByCategory())
            {
                var filtered = defs.Where(d =>
                    query.Length == 0
                    || d.Title.ToLowerInvariant().Contains(query)
                    || d.Detail.ToLowerInvariant().Contains(query)
                    || d.IdString.ToLowerInvariant().Contains(query)
                    || (CommandShortcutService.Local.DisplayString(d.Id)?.ToLowerInvariant().Contains(query) ?? false)).ToList();
                if (filtered.Count == 0) continue;
                matchedCount += filtered.Count;

                // 分组小标题行（紧凑且有层次，不喧宾夺主）
                var catHeader = new Border
                {
                    Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xFA, 0xFB, 0xFD))),
                    BorderBrush = WinUiTokens.DividerLineBrush,
                    BorderThickness = new Thickness(0, 0, 0, 1),
                    Padding = new Thickness(20, 6, 20, 6),
                    Child = new TextBlock
                    {
                        Text = $"{category}（{filtered.Count}）",
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = WinUiTokens.TextMutedBrush
                    }
                };
                listPanel.Children.Add(catHeader);

                foreach (var def in filtered)
                {
                    var currentChord = CommandShortcutService.Local.Binding(def.Id);
                    var rowBorder = new Border
                    {
                        Background = WinUiTokens.SurfaceBrush,
                        BorderBrush = WinUiTokens.DividerLineBrush,
                        BorderThickness = new Thickness(0, 0, 0, 1),
                        Padding = new Thickness(20, 12, 16, 12)
                    };
                    var row = new Grid();
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(76) });

                    var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
                    var titleLine = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    titleLine.Children.Add(new TextBlock
                    {
                        Text = def.Title,
                        FontSize = 13.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = WinUiTokens.TextPrimaryBrush,
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    if (def.RequiresDocument)
                    {
                        var needDoc = WinUiControls.MakeDocRequiredBadge();
                        needDoc.Margin = new Thickness(8, 0, 0, 0);
                        titleLine.Children.Add(needDoc);
                    }
                    info.Children.Add(titleLine);
                    info.Children.Add(new TextBlock
                    {
                        Text = def.Detail,
                        FontSize = 11.5,
                        Foreground = WinUiTokens.TextMutedBrush,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        Margin = new Thickness(0, 3, 0, 0)
                    });

                    ShortcutRecorderControl? recorder = null;
                    recorder = new ShortcutRecorderControl
                    {
                        Placeholder = "点击设置",
                        ShowInlineClearButton = false,
                        Chord = currentChord,
                        HorizontalAlignment = HorizontalAlignment.Right,
                        VerticalAlignment = VerticalAlignment.Center,
                        Margin = new Thickness(0, 0, 12, 0),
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

                    UIElement actionCell;
                    if (currentChord is not null)
                    {
                        var clearBtn = WinUiControls.MakeSecondaryButton("清除", (_, _) => recorder?.ClearShortcut(), radius: 7, padding: new Thickness(12, 5, 12, 5));
                        clearBtn.FontSize = 12;
                        clearBtn.HorizontalAlignment = HorizontalAlignment.Center;
                        clearBtn.VerticalAlignment = VerticalAlignment.Center;
                        actionCell = clearBtn;
                    }
                    else
                    {
                        actionCell = new TextBlock
                        {
                            Text = "—",
                            FontSize = 13,
                            Foreground = WinUiTokens.BorderStrongBrush,
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center
                        };
                    }

                    Grid.SetColumn(info, 0);
                    Grid.SetColumn(recorder, 1);
                    Grid.SetColumn(actionCell, 2);
                    row.Children.Add(info);
                    row.Children.Add(recorder);
                    row.Children.Add(actionCell);
                    rowBorder.Child = row;
                    listPanel.Children.Add(rowBorder);
                }
            }

            countText.Text = query.Length == 0 ? $"共 {CommandRegistry.All.Count} 项" : $"匹配 {matchedCount} / {CommandRegistry.All.Count} 项";

            if (listPanel.Children.Count == 0)
            {
                listPanel.Children.Add(new TextBlock
                {
                    Text = "没有匹配的功能或快捷键",
                    FontSize = 13,
                    Foreground = WinUiTokens.TextMutedBrush,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 36, 0, 36)
                });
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
                    Background = WinUiTokens.SurfaceMutedBrush,
                    CornerRadius = new CornerRadius(10),
                    Child = new TextBlock { Text = "未找到收款码资源", HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                });
            }
            panel.Children.Add(new TextBlock { Text = label, HorizontalAlignment = HorizontalAlignment.Center, FontWeight = FontWeights.SemiBold, Foreground = WinUiTokens.TextPrimaryBrush, Margin = new Thickness(0, 8, 0, 0) });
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
v1.4.1 (2026-12-29) [双端]
• 彻底移除 AI 助手静默本地抽取式兜底，在线 API 默认直传 PDF 原件（免本地 OCR），修复引擎状态与上传确认同步
• Windows 端统一视觉设计系统返工：全部 PDF 工具改为真正 4 列 1* 等宽等高网格、修复右侧裁切溢出与高对比度文本、按设计稿重构双栏设置与快捷键窗口

v1.4.0 (2026-12-29) [双端]
• 扩展支持 JPG / PNG / HEIC / HEIF / WebP / 多页 TIFF / BMP / GIF / ICO / AVIF / SVG 及 Office 文档拖入自动转 PDF
• Windows 端界面视觉与克制动效系统重构

v1.3.2 — v0.1.0
• 默认快捷键预设、Windows 默认打开方式自动设置与每周巡查、实时预览打印面板、双端全功能齐平与离线工具体系
""";
        MoreAndEnhancementDialogs.ShowTextOutputDialog(owner, "更新日志", $"当前版本 v{GerbeeAppInfo.Version}", text);
    }

    /// <summary>现代简洁卡片式更新提醒窗（对齐 macOS 体验）：展示版本号、发布日期、可展开更新日志、
    /// 「以后自动下载并安装更新」勾选框，以及「跳过此版本 / 稍后 / 下载更新」三态按钮。</summary>
    public static void ShowUpdateNotesDialog(
        Window owner,
        UpdateCheckResult check,
        bool autoStartDownload = false,
        Action? onSkipped = null)
    {
        var win = DialogHelpers.CreateDialog(owner, $"发现新版本 v{check.LatestVersion}", 490, 410, resizable: false);
        win.SizeToContent = SizeToContent.Height;
        win.MinHeight = 320;
        win.MaxHeight = 620;
        win.Background = WinUiTokens.SurfaceBrush;

        var prefs = UpdatePreferencesStore.Load();
        var (summaryHeading, summaryItems) = UpdateCheckerService.ParseChangelogSummary(check.ReleaseNotes);
        var dateText = UpdateCheckerService.FormatReleaseDate(check.PublishedAt);
        var sizeText = check.RecommendedAsset is { Size: > 0 } a ? ByteSizeFormatter.Format(a.Size) : null;

        var root = new StackPanel { Margin = new Thickness(24, 22, 24, 20) };

        // 顶部：品牌图标 + 发现新版本 vX.Y.Z + 镜像标签 + 发布日期
        var headerRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 16) };
        var iconImg = new Image
        {
            Source = AppBrandIcons.GetBrandPng(),
            Width = 44,
            Height = 44,
            Margin = new Thickness(0, 0, 14, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        RenderOptions.SetBitmapScalingMode(iconImg, BitmapScalingMode.HighQuality);
        headerRow.Children.Add(iconImg);

        var titleCol = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var titleLine = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        titleLine.Children.Add(new TextBlock
        {
            Text = $"发现新版本 v{check.LatestVersion}",
            FontSize = 17,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush
        });
        if (check.Source == UpdateReleaseSource.Mirror)
        {
            titleLine.Children.Add(new Border
            {
                Background = new SolidColorBrush(Color.FromRgb(0xDC, 0xFC, 0xE7)),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(7, 1, 7, 1),
                Margin = new Thickness(8, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = "国内镜像站",
                    FontSize = 10.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(Color.FromRgb(0x15, 0x80, 0x3D))
                }
            });
        }
        titleCol.Children.Add(titleLine);

        var metaParts = new List<string>();
        if (!string.IsNullOrEmpty(dateText)) metaParts.Add($"📅 {dateText}");
        metaParts.Add($"当前 v{check.CurrentVersion}");
        if (!string.IsNullOrEmpty(sizeText)) metaParts.Add(sizeText);
        titleCol.Children.Add(new TextBlock
        {
            Text = string.Join("  ·  ", metaParts),
            FontSize = 12,
            Foreground = WinUiTokens.TextSecondaryBrush,
            Margin = new Thickness(0, 4, 0, 0)
        });
        headerRow.Children.Add(titleCol);
        root.Children.Add(headerRow);

        // 精简可展开更新日志卡片
        var showingFull = false;
        var notesHeaderGrid = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        notesHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        notesHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        notesHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        notesHeaderGrid.Children.Add(new TextBlock
        {
            Text = summaryHeading,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextSecondaryBrush,
            VerticalAlignment = VerticalAlignment.Center
        });

        var toggleNotesBtn = new Button
        {
            Content = "查看详情",
            FontSize = 11.5,
            Foreground = WinUiTokens.BrandBlueBrush,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
            Padding = new Thickness(4, 1, 4, 1)
        };
        Grid.SetColumn(toggleNotesBtn, 1);
        notesHeaderGrid.Children.Add(toggleNotesBtn);

        var openReleaseBtn = new Button
        {
            Content = "Release 页面",
            FontSize = 11.5,
            Foreground = WinUiTokens.TextSecondaryBrush,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
            Padding = new Thickness(8, 1, 0, 1)
        };
        openReleaseBtn.Click += (_, _) =>
            Process.Start(new ProcessStartInfo(check.ReleasePageUrl) { UseShellExecute = true });
        Grid.SetColumn(openReleaseBtn, 2);
        notesHeaderGrid.Children.Add(openReleaseBtn);

        var bulletPanel = new StackPanel();
        foreach (var item in summaryItems.Take(4))
        {
            var row = new Grid { Margin = new Thickness(0, 0, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var dot = new TextBlock { Text = "• ", Foreground = WinUiTokens.TextSecondaryBrush, FontSize = 12.5 };
            var txt = new TextBlock
            {
                Text = item,
                Foreground = WinUiTokens.TextPrimaryBrush,
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap
            };
            Grid.SetColumn(txt, 1);
            row.Children.Add(dot);
            row.Children.Add(txt);
            bulletPanel.Children.Add(row);
        }

        var fullNotesBox = new TextBox
        {
            IsReadOnly = true,
            Height = 160,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = WinUiTokens.SurfaceBrush,
            Foreground = WinUiTokens.TextPrimaryBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 6, 8, 6),
            FontSize = 12,
            Text = string.IsNullOrWhiteSpace(check.ReleaseNotes) ? "(无更新说明)" : check.ReleaseNotes,
            Visibility = Visibility.Collapsed
        };

        var bulletScroll = new ScrollViewer
        {
            MaxHeight = 110,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = bulletPanel
        };

        toggleNotesBtn.Click += (_, _) =>
        {
            showingFull = !showingFull;
            toggleNotesBtn.Content = showingFull ? "收起详情" : "查看详情";
            bulletScroll.Visibility = showingFull ? Visibility.Collapsed : Visibility.Visible;
            fullNotesBox.Visibility = showingFull ? Visibility.Visible : Visibility.Collapsed;
        };

        var notesCardContent = new StackPanel();
        notesCardContent.Children.Add(notesHeaderGrid);
        notesCardContent.Children.Add(bulletScroll);
        notesCardContent.Children.Add(fullNotesBox);

        root.Children.Add(new Border
        {
            Background = WinUiTokens.SurfaceSubtleBrush,
            BorderBrush = WinUiTokens.BorderDefaultBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(12, 10, 12, 10),
            Margin = new Thickness(0, 0, 0, 14),
            Child = notesCardContent
        });

        // 勾选框：以后自动下载并安装更新
        var autoDlCheck = new CheckBox
        {
            Content = "以后自动下载并安装更新",
            IsChecked = prefs.AutoDownloadAndInstall,
            FontSize = 12.5,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Margin = new Thickness(0, 0, 0, 14)
        };
        autoDlCheck.Checked += (_, _) =>
        {
            var cur = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(cur with { AutoDownloadAndInstall = true });
        };
        autoDlCheck.Unchecked += (_, _) =>
        {
            var cur = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(cur with { AutoDownloadAndInstall = false });
        };
        root.Children.Add(autoDlCheck);

        // 下载进度区域（点击下载更新后显示）
        var status = new TextBlock
        {
            Text = "",
            FontSize = 12,
            Foreground = WinUiTokens.TextSecondaryBrush,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 6),
            Visibility = Visibility.Collapsed
        };
        var progress = new ProgressBar
        {
            Height = 6,
            Margin = new Thickness(0, 0, 0, 12),
            Visibility = Visibility.Collapsed
        };
        root.Children.Add(status);
        root.Children.Add(progress);

        // 底部操作行：左「跳过此版本」，右「稍后」+「下载更新」
        var btnBar = new Grid();
        btnBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        btnBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        btnBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        btnBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var skipBtn = DialogHelpers.MakeSecondaryButton("跳过此版本", (_, _) =>
        {
            var cur = UpdatePreferencesStore.Load();
            UpdatePreferencesStore.Save(cur with { SkippedVersion = UpdateAssetSelector.NormalizeVersion(check.LatestVersion) });
            onSkipped?.Invoke();
            win.Close();
        });
        var laterBtn = DialogHelpers.MakeSecondaryButton("稍后", (_, _) => win.Close());
        laterBtn.Margin = new Thickness(0, 0, 8, 0);

        Button? updateBtn = null;
        async Task StartDownloadAsync()
        {
            if (check.RecommendedAsset is null)
            {
                Process.Start(new ProcessStartInfo(check.ReleasePageUrl) { UseShellExecute = true });
                return;
            }
            if (updateBtn is not null) updateBtn.IsEnabled = false;
            skipBtn.IsEnabled = false;
            laterBtn.IsEnabled = false;
            status.Visibility = Visibility.Visible;
            var ok = await RunWindowsUpdateFlowAsync(win, check, progress, status);
            if (!ok)
            {
                if (updateBtn is not null) updateBtn.IsEnabled = true;
                skipBtn.IsEnabled = true;
                laterBtn.IsEnabled = true;
            }
        }

        updateBtn = DialogHelpers.MakePrimaryButton("下载更新", async (_, _) => await StartDownloadAsync());
        updateBtn.IsEnabled = check.RecommendedAsset is not null;

        Grid.SetColumn(skipBtn, 0);
        Grid.SetColumn(laterBtn, 2);
        Grid.SetColumn(updateBtn, 3);
        btnBar.Children.Add(skipBtn);
        btnBar.Children.Add(laterBtn);
        btnBar.Children.Add(updateBtn);
        root.Children.Add(btnBar);

        win.Content = root;
        if (autoStartDownload && check.RecommendedAsset is not null)
        {
            win.Loaded += async (_, _) => await StartDownloadAsync();
        }
        win.ShowDialog();
    }

    private static async Task<bool> RunWindowsUpdateFlowAsync(Window win, UpdateCheckResult check, ProgressBar progress, TextBlock statusText)
    {
        if (check.RecommendedAsset is null) return false;
        var asset = check.RecommendedAsset;
        progress.Visibility = Visibility.Visible;
        progress.Value = 0;
        var sourceLabel = check.Source == UpdateReleaseSource.Mirror ? "国内镜像站" : "GitHub";
        statusText.Text = $"正在从 {sourceLabel} 下载 {asset.Name}…";
        try
        {
            var dlDir = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "GerbeePDF-Updates");
            var activePrefix = $"正在从 {sourceLabel} 下载 {asset.Name}";
            var downloaded = await UpdateCheckerService.DownloadAssetWithFallbackAsync(
                check,
                asset,
                dlDir,
                progress: p => win.Dispatcher.BeginInvoke(() =>
                {
                    progress.Value = p * 100;
                    statusText.Text = $"{activePrefix}… {(int)Math.Round(p * 100)}%";
                }),
                statusCallback: msg => win.Dispatcher.BeginInvoke(() =>
                {
                    activePrefix = msg.Contains("国内镜像站", StringComparison.Ordinal)
                        ? $"正在通过国内镜像站下载 {asset.Name}"
                        : activePrefix;
                    statusText.Text = msg;
                }));
            statusText.Text = "正在校验安装包完整性（SHA-256）…";
            await UpdateCheckerService.VerifySha256IfAvailableAsync(check, asset, downloaded.FilePath, downloaded.Source);
            statusText.Text = "校验通过，即将重启并自动覆盖更新…";
            UpdateCheckerService.LaunchAutoInstall(downloaded.FilePath, check.IsPortableMode);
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
