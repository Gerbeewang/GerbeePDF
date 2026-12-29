// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 窗内动画二级「全部 PDF 工具」面板：
/// - 统一使用 WinUiTokens / WinUiControls 设计系统，显式 Style = null 隔离第三方隐式 Button 样式；
/// - 真正的等宽弹性列网格（Grid 1* 列 + 固定 12px 间隙），同一行卡片严格等宽、等高、垂直基准线对齐；
/// - Header / Footer 采用可收缩 Grid 布局 + ClipToBounds，杜绝右上 × 与右下「关闭」按钮贴边裁切；
/// - 保持高对比度清晰文本与饱和图标，需文档工具通过琥珀色「需打开文档」胶囊明确标识而不再整卡蒙灰。
/// </summary>
internal sealed class MoreToolsOverlayControl : Grid
{
    public event Action<MoreToolAction>? ToolSelected;
    public event Action? Closed;

    private readonly IReadOnlyList<MoreToolItem> _allItems = MoreToolsCatalog.BuildAll();
    private readonly List<Button> _pillButtons = [];
    private readonly List<string> _pillKeys = [];
    private readonly List<Button> _visibleCards = [];

    private readonly Border _backdrop;
    private readonly Grid _panel;
    private readonly ScaleTransform _panelScale = new(1, 1);
    private readonly TranslateTransform _panelTranslate = new(0, 0);
    private readonly Border _searchShell;
    private readonly TextBox _searchBox;
    private readonly TextBlock _searchPlaceholder;
    private readonly Grid _pillsHost;
    private readonly Canvas _pillSliderLayer;
    private readonly Border _pillSlider;
    private readonly TranslateTransform _pillSliderX = new(0, 0);
    private readonly ScrollViewer _contentScroll;
    private readonly StackPanel _sectionsHost;
    private readonly TextBlock _shownCountText;
    private readonly TextBlock _totalBadgeText;

    private string _activeCategoryKey = "__ALL__";
    private bool _hasDocument;
    private bool _isOpen;
    private int _currentCols = 4;

    public bool IsOpen => _isOpen;

    public MoreToolsOverlayControl()
    {
        Visibility = Visibility.Collapsed;
        Background = Brushes.Transparent;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;
        ClipToBounds = true;

        // 半透明遮罩
        _backdrop = new Border
        {
            Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromArgb(0x52, 0x0F, 0x17, 0x2A))),
            Opacity = 0
        };
        _backdrop.MouseLeftButtonDown += (_, _) => CloseAnimated();
        Children.Add(_backdrop);

        // 居中圆角面板（独立兄弟阴影层 + 内容层，避免 DropShadowEffect 离屏缓存模糊文字）
        var transformGroup = new TransformGroup();
        transformGroup.Children.Add(_panelScale);
        transformGroup.Children.Add(_panelTranslate);

        _panel = new Grid
        {
            MaxWidth = 1080,
            MaxHeight = 760,
            Margin = new Thickness(24, 20, 24, 20),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = transformGroup,
            Opacity = 0
        };
        _panel.SizeChanged += (_, _) => OnPanelSizeChanged();

        var panelShadowLayer = new Border
        {
            CornerRadius = new CornerRadius(16),
            Background = Brushes.White,
            IsHitTestVisible = false,
            Effect = WinUiTokens.Freeze(new DropShadowEffect
            {
                BlurRadius = 32,
                ShadowDepth = 8,
                Opacity = 0.16,
                Color = Color.FromRgb(0x0F, 0x17, 0x2A)
            })
        };
        var panelSurface = new Border
        {
            CornerRadius = new CornerRadius(16),
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderDefaultBrush,
            BorderThickness = new Thickness(1),
            ClipToBounds = true
        };
        _panel.Children.Add(panelShadowLayer);
        _panel.Children.Add(panelSurface);

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Header
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Category Pills
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Body
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Footer

        // === Header（左侧 Grid 允许标题/副标题自适应收缩，绝不把右侧搜索框和关闭 × 挤出边界） ===
        var headerBorder = new Border
        {
            Padding = new Thickness(24, 18, 24, 14),
            Background = WinUiTokens.SurfaceBrush,
            CornerRadius = new CornerRadius(16, 16, 0, 0)
        };
        var headerGrid = new Grid();
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var leftHeader = new Grid { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 16, 0) };
        leftHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        leftHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var headerIcon = WinIcons.MakeIconBadge(WinIcons.Grid4, WinUiTokens.BrandBlueSoft, WinUiTokens.BrandBlue, 42, 20, 11);
        headerIcon.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(headerIcon, 0);
        leftHeader.Children.Add(headerIcon);

        var titleStack = new StackPanel { Margin = new Thickness(14, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        var titleRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        titleRow.Children.Add(new TextBlock
        {
            Text = "全部 PDF 工具",
            FontSize = 20,
            FontWeight = FontWeights.Bold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        _totalBadgeText = new TextBlock
        {
            Text = $"{_allItems.Count} 项",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.BrandBlueHoverBrush,
            VerticalAlignment = VerticalAlignment.Center
        };
        titleRow.Children.Add(new Border
        {
            Margin = new Thickness(10, 0, 0, 0),
            Padding = new Thickness(9, 2, 9, 2),
            CornerRadius = new CornerRadius(10),
            Background = WinUiTokens.BrandBlueSoftBrush,
            BorderBrush = WinUiTokens.BrandBlueBorderBrush,
            BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = _totalBadgeText
        });
        titleStack.Children.Add(titleRow);
        titleStack.Children.Add(new TextBlock
        {
            Text = "所有功能 100% 本地离线执行；编辑类操作均先暂存于会话并支持 Ctrl+Z 撤销。",
            FontSize = 12,
            Foreground = WinUiTokens.TextMutedBrush,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(0, 3, 0, 0)
        });
        Grid.SetColumn(titleStack, 1);
        leftHeader.Children.Add(titleStack);

        Grid.SetColumn(leftHeader, 0);
        headerGrid.Children.Add(leftHeader);

        // 右侧搜索框 + 关闭 × 按钮
        var rightHeader = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        _searchShell = WinUiControls.MakeSearchBox("搜索工具或快捷键…", out _searchBox, out _searchPlaceholder, rightBadgeText: "Ctrl+K", height: 36);
        _searchShell.Width = 236;
        _searchShell.Background = WinUiTokens.SurfaceSubtleBrush;
        _searchShell.Margin = new Thickness(0, 0, 10, 0);
        _searchBox.TextChanged += (_, _) => RebuildContent(animate: false, scrollToTop: true);
        rightHeader.Children.Add(_searchShell);

        var closeIconBtn = WinUiControls.MakeIconCloseButton("关闭 (Esc)", () => CloseAnimated());
        rightHeader.Children.Add(closeIconBtn);

        Grid.SetColumn(rightHeader, 1);
        headerGrid.Children.Add(rightHeader);
        headerBorder.Child = headerGrid;
        Grid.SetRow(headerBorder, 0);
        root.Children.Add(headerBorder);

        // === Category Pills (with animated sliding blue pill) ===
        var pillsBar = new Border
        {
            Padding = new Thickness(24, 0, 24, 14),
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Background = WinUiTokens.SurfaceBrush
        };
        var pillsScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        pillsScroll.PreviewMouseWheel += (_, e) =>
        {
            if (pillsScroll.ScrollableWidth <= 0) return;
            pillsScroll.ScrollToHorizontalOffset(pillsScroll.HorizontalOffset - e.Delta * 0.5);
            e.Handled = true;
        };

        _pillsHost = new Grid();
        _pillsHost.SizeChanged += (_, _) => { if (_isOpen) UpdatePillVisuals(animate: false); };
        _pillSliderLayer = new Canvas { IsHitTestVisible = false };
        _pillSlider = new Border
        {
            Height = 31,
            CornerRadius = new CornerRadius(15.5),
            Background = WinUiTokens.BrandBlueBrush,
            RenderTransform = _pillSliderX
        };
        _pillSliderLayer.Children.Add(_pillSlider);
        _pillsHost.Children.Add(_pillSliderLayer);

        var pillsRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        void AddPill(string key, string label)
        {
            var btn = new Button
            {
                Style = null,
                Content = label,
                FontSize = 12.5,
                FontWeight = FontWeights.Medium,
                Padding = new Thickness(14, 6, 14, 6),
                Margin = new Thickness(0, 0, 8, 0),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(1),
                BorderBrush = WinUiTokens.BorderDefaultBrush,
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = Cursors.Hand,
                FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(16)),
                Template = WinUiControls.CreateRoundedButtonTemplate(new CornerRadius(15.5))
            };
            btn.Click += (_, _) => SelectCategory(key, animate: true);
            WinMotion.AttachPressScale(btn, 0.97);
            _pillButtons.Add(btn);
            _pillKeys.Add(key);
            pillsRow.Children.Add(btn);
        }

        AddPill("__ALL__", $"全部 ({_allItems.Count})");
        foreach (var cat in MoreToolsCatalog.Categories)
        {
            AddPill(cat.Key, cat.PillLabel);
        }
        _pillsHost.Children.Add(pillsRow);
        pillsScroll.Content = _pillsHost;
        pillsBar.Child = pillsScroll;
        Grid.SetRow(pillsBar, 1);
        root.Children.Add(pillsBar);

        // === Scrollable Tool Sections（左右对称 24px 留白，内容区水平 Stretch 撑满） ===
        _sectionsHost = new StackPanel
        {
            Margin = new Thickness(24, 18, 24, 24),
            HorizontalAlignment = HorizontalAlignment.Stretch
        };
        _contentScroll = new ScrollViewer
        {
            Content = _sectionsHost,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Background = WinUiTokens.SurfaceSubtleBrush
        };
        Grid.SetRow(_contentScroll, 2);
        root.Children.Add(_contentScroll);

        // === Footer（左侧自适应收缩，右侧蓝色关闭按钮完整呼吸绝不截断） ===
        var footer = new Border
        {
            Padding = new Thickness(24, 12, 24, 12),
            Background = WinUiTokens.SurfaceBrush,
            BorderBrush = WinUiTokens.BorderSubtleBrush,
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 16, 16)
        };
        var footerGrid = new Grid();
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var hintGrid = new Grid { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 16, 0) };
        hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var infoIcon = WinIcons.MakeIcon(WinIcons.Info, WinUiTokens.TextMutedBrush, 14, 1.8);
        infoIcon.Margin = new Thickness(0, 0, 6, 0);
        infoIcon.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(infoIcon, 0);
        hintGrid.Children.Add(infoIcon);

        var hintTb = new TextBlock
        {
            Text = "提示：悬停可预览快捷键，点击即刻在当前会话运行",
            FontSize = 12,
            Foreground = WinUiTokens.TextMutedBrush,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(hintTb, 1);
        hintGrid.Children.Add(hintTb);

        _shownCountText = new TextBlock
        {
            Text = $"已显示 {_allItems.Count} / {_allItems.Count} 项",
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            Foreground = WinUiTokens.TextSecondaryBrush
        };
        var shownBadge = new Border
        {
            Margin = new Thickness(10, 0, 0, 0),
            Padding = new Thickness(8, 2, 8, 2),
            CornerRadius = new CornerRadius(8),
            Background = WinUiTokens.SurfaceMutedBrush,
            VerticalAlignment = VerticalAlignment.Center,
            Child = _shownCountText
        };
        Grid.SetColumn(shownBadge, 2);
        hintGrid.Children.Add(shownBadge);

        Grid.SetColumn(hintGrid, 0);
        footerGrid.Children.Add(hintGrid);

        var footerClose = WinUiControls.MakePrimaryButton("关闭", (_, _) => CloseAnimated(), radius: 9, padding: new Thickness(24, 8, 24, 8));
        Grid.SetColumn(footerClose, 1);
        footerGrid.Children.Add(footerClose);

        footer.Child = footerGrid;
        Grid.SetRow(footer, 3);
        root.Children.Add(footer);

        panelSurface.Child = root;
        Children.Add(_panel);

        // 键盘支持：Esc 清空筛选或关闭，方向键在卡片网格内移动
        PreviewKeyDown += OnOverlayPreviewKeyDown;
    }

    public void Open(bool hasDocument)
    {
        _hasDocument = hasDocument;
        _isOpen = true;
        Visibility = Visibility.Visible;
        _searchBox.Text = "";
        _searchPlaceholder.Visibility = Visibility.Visible;
        UpdateResponsiveLayout();
        RebuildContent(animate: false, scrollToTop: true);
        UpdatePillVisuals(animate: false);

        if (WinUiTokens.ReduceMotion)
        {
            _backdrop.Opacity = 1;
            _panel.Opacity = 1;
            _panelScale.ScaleX = 1;
            _panelScale.ScaleY = 1;
            _panelTranslate.Y = 0;
        }
        else
        {
            _backdrop.Opacity = 0;
            _panel.Opacity = 0;
            _panelScale.ScaleX = 0.96;
            _panelScale.ScaleY = 0.96;
            _panelTranslate.Y = 8;

            WinMotion.AnimateDouble(_backdrop, OpacityProperty, 1.0, WinUiTokens.OverlayInMs);
            WinMotion.AnimateDouble(_panel, OpacityProperty, 1.0, WinUiTokens.OverlayInMs);
            WinMotion.AnimateDouble(_panelScale, ScaleTransform.ScaleXProperty, 1.0, WinUiTokens.OverlayInMs);
            WinMotion.AnimateDouble(_panelScale, ScaleTransform.ScaleYProperty, 1.0, WinUiTokens.OverlayInMs);
            WinMotion.AnimateDouble(_panelTranslate, TranslateTransform.YProperty, 0.0, WinUiTokens.OverlayInMs);
        }

        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, new Action(() =>
        {
            if (!_isOpen) return;
            UpdateResponsiveLayout();
            _searchBox.Focus();
            Keyboard.Focus(_searchBox);
            UpdatePillVisuals(animate: false);
        }));
    }

    public void CloseAnimated(Action? afterClose = null)
    {
        if (!_isOpen) { afterClose?.Invoke(); return; }
        _isOpen = false;

        void Finish()
        {
            if (_isOpen) return;
            Visibility = Visibility.Collapsed;
            Closed?.Invoke();
            afterClose?.Invoke();
        }

        if (WinUiTokens.ReduceMotion)
        {
            Finish();
            return;
        }

        WinMotion.AnimateDouble(_backdrop, OpacityProperty, 0.0, WinUiTokens.OverlayOutMs);
        WinMotion.AnimateDouble(_panel, OpacityProperty, 0.0, WinUiTokens.OverlayOutMs, onCompleted: Finish);
        WinMotion.AnimateDouble(_panelScale, ScaleTransform.ScaleXProperty, 0.97, WinUiTokens.OverlayOutMs);
        WinMotion.AnimateDouble(_panelScale, ScaleTransform.ScaleYProperty, 0.97, WinUiTokens.OverlayOutMs);
        WinMotion.AnimateDouble(_panelTranslate, TranslateTransform.YProperty, 6.0, WinUiTokens.OverlayOutMs);
    }

    private void OnPanelSizeChanged()
    {
        UpdateResponsiveLayout();
        UpdatePillVisuals(animate: false);
    }

    private void UpdateResponsiveLayout()
    {
        var hostW = ActualWidth > 0 ? ActualWidth : _panel.ActualWidth;
        _panel.Margin = (hostW > 0 && hostW < 760)
            ? new Thickness(12, 12, 12, 12)
            : new Thickness(24, 20, 24, 20);

        var panelW = _panel.ActualWidth > 0 ? _panel.ActualWidth : (hostW > 0 ? Math.Min(1080, hostW - 48) : 1040);
        _searchShell.Width = panelW switch
        {
            < 680 => 156,
            < 860 => 196,
            _ => 236
        };

        var nextCols = panelW switch
        {
            <= 0 => 4,
            < 480 => 1,
            < 680 => 2,
            < 880 => 3,
            _ => 4
        };
        if (nextCols != _currentCols)
        {
            _currentCols = nextCols;
            if (_isOpen) RebuildContent(animate: false, scrollToTop: false);
        }
    }

    private void SelectCategory(string key, bool animate)
    {
        if (_activeCategoryKey == key) return;
        _activeCategoryKey = key;
        UpdatePillVisuals(animate);
        RebuildContent(animate, scrollToTop: true);
    }

    private void UpdatePillVisuals(bool animate)
    {
        var idx = _pillKeys.IndexOf(_activeCategoryKey);
        if (idx < 0) idx = 0;

        for (var i = 0; i < _pillButtons.Count; i++)
        {
            var btn = _pillButtons[i];
            var active = i == idx;
            btn.Foreground = active ? Brushes.White : WinUiTokens.TextSecondaryBrush;
            btn.Background = active ? Brushes.Transparent : WinUiTokens.SurfaceMutedBrush;
            btn.BorderBrush = active ? Brushes.Transparent : WinUiTokens.BorderDefaultBrush;
            btn.FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium;
        }

        if (idx >= 0 && idx < _pillButtons.Count)
        {
            var target = _pillButtons[idx];
            if (target.ActualWidth > 0 && _pillsHost.IsAncestorOf(target))
            {
                var pt = target.TransformToAncestor(_pillsHost).Transform(new Point(0, 0));
                _pillSlider.Height = Math.Max(28, target.ActualHeight);
                if (animate && !WinUiTokens.ReduceMotion)
                {
                    WinMotion.AnimateDouble(_pillSlider, WidthProperty, target.ActualWidth, WinUiTokens.SegmentMs);
                    WinMotion.AnimateDouble(_pillSliderX, TranslateTransform.XProperty, pt.X, WinUiTokens.SegmentMs);
                }
                else
                {
                    _pillSlider.BeginAnimation(WidthProperty, null);
                    _pillSliderX.BeginAnimation(TranslateTransform.XProperty, null);
                    _pillSlider.Width = target.ActualWidth;
                    _pillSliderX.X = pt.X;
                }
            }
        }
    }

    private void RebuildContent(bool animate, bool scrollToTop)
    {
        _sectionsHost.Children.Clear();
        _visibleCards.Clear();

        var q = _searchBox.Text.Trim().ToLowerInvariant();
        var filtered = _allItems.Where(item =>
        {
            if (_activeCategoryKey != "__ALL__" && item.CategoryKey != _activeCategoryKey)
                return false;
            if (q.Length == 0) return true;
            var sc = (MoreToolsCatalog.ResolveShortcut(item) ?? "").ToLowerInvariant();
            return item.Title.ToLowerInvariant().Contains(q)
                || item.Description.ToLowerInvariant().Contains(q)
                || item.CategoryKey.ToLowerInvariant().Contains(q)
                || sc.Contains(q);
        }).ToList();

        _shownCountText.Text = $"已显示 {filtered.Count} / {_allItems.Count} 项";

        if (filtered.Count == 0)
        {
            var empty = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 64, 0, 64)
            };
            empty.Children.Add(WinIcons.MakeIconBadge(WinIcons.Search, WinUiTokens.SurfaceMuted, WinUiTokens.TextMuted, 52, 24, 14));
            empty.Children.Add(new TextBlock
            {
                Text = "未找到匹配的工具",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = WinUiTokens.TextPrimaryBrush,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 14, 0, 6)
            });
            empty.Children.Add(new TextBlock
            {
                Text = $"没有与「{_searchBox.Text.Trim()}」相关的工具或快捷键",
                FontSize = 12.5,
                Foreground = WinUiTokens.TextMutedBrush,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 0, 0, 16)
            });
            var clearBtn = WinUiControls.MakeSecondaryButton("清空筛选", (_, _) =>
            {
                _activeCategoryKey = "__ALL__";
                _searchBox.Text = "";
                UpdatePillVisuals(animate: true);
                RebuildContent(animate: true, scrollToTop: true);
                _searchBox.Focus();
            });
            clearBtn.Foreground = WinUiTokens.BrandBlueBrush;
            clearBtn.Background = WinUiTokens.BrandBlueSoftBrush;
            clearBtn.BorderBrush = WinUiTokens.BrandBlueBorderBrush;
            empty.Children.Add(clearBtn);
            _sectionsHost.Children.Add(empty);
            return;
        }

        const double gap = 12;
        var cols = Math.Max(1, _currentCols);

        foreach (var cat in MoreToolsCatalog.Categories)
        {
            var groupItems = filtered.Where(i => i.CategoryKey == cat.Key).ToList();
            if (groupItems.Count == 0) continue;

            // 分组标题（彩色竖条 + 标题 + 数量胶囊）
            var secHeader = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Margin = new Thickness(0, _sectionsHost.Children.Count == 0 ? 0 : 20, 0, 12),
                VerticalAlignment = VerticalAlignment.Center
            };
            secHeader.Children.Add(new Border
            {
                Width = 3.5,
                Height = 14,
                CornerRadius = new CornerRadius(2),
                Background = WinUiTokens.Freeze(new SolidColorBrush(cat.AccentColor)),
                Margin = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            secHeader.Children.Add(new TextBlock
            {
                Text = cat.SectionTitle,
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = WinUiTokens.TextPrimaryBrush,
                VerticalAlignment = VerticalAlignment.Center
            });
            secHeader.Children.Add(new Border
            {
                Margin = new Thickness(8, 0, 0, 0),
                Padding = new Thickness(7, 1, 7, 1),
                CornerRadius = new CornerRadius(9),
                Background = WinUiTokens.Freeze(new SolidColorBrush(cat.BadgeBg)),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = groupItems.Count.ToString(),
                    FontSize = 10.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = WinUiTokens.Freeze(new SolidColorBrush(cat.AccentColor))
                }
            });
            _sectionsHost.Children.Add(secHeader);

            // 真正的 1* 等宽弹性网格（内容列 Width=1* + 固定 12px 间隙列，无负 Margin 偏移）
            var grid = new Grid { HorizontalAlignment = HorizontalAlignment.Stretch };
            for (var c = 0; c < cols; c++)
            {
                if (c > 0) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(gap) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            }

            var rowCount = (groupItems.Count + cols - 1) / cols;
            for (var r = 0; r < rowCount; r++)
            {
                if (r > 0) grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(gap) });
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }

            for (var idx = 0; idx < groupItems.Count; idx++)
            {
                var r = idx / cols;
                var c = idx % cols;
                var card = BuildToolCard(groupItems[idx], cat);
                Grid.SetRow(card, r * 2);
                Grid.SetColumn(card, c * 2);
                grid.Children.Add(card);
                _visibleCards.Add(card);
            }

            _sectionsHost.Children.Add(grid);
        }

        if (scrollToTop) _contentScroll.ScrollToTop();
        if (animate && !WinUiTokens.ReduceMotion)
        {
            _sectionsHost.Opacity = 0;
            WinMotion.AnimateDouble(_sectionsHost, OpacityProperty, 1.0, WinUiTokens.StateMs);
        }
        else
        {
            _sectionsHost.Opacity = 1;
        }
    }

    private Button BuildToolCard(MoreToolItem item, ToolCategorySpec cat)
    {
        var enabled = !item.RequiresDocument || _hasDocument;
        var shortcut = MoreToolsCatalog.ResolveShortcut(item);

        var normalBorder = WinUiTokens.BorderSubtle;
        var normalBg = enabled ? WinUiTokens.Surface : Color.FromRgb(0xFB, 0xFC, 0xFE);
        var borderBrush = new SolidColorBrush(normalBorder);
        var bgBrush = new SolidColorBrush(normalBg);
        var badgeBg = new SolidColorBrush(cat.BadgeBg);
        var shortcutBg = new SolidColorBrush(WinUiTokens.SurfaceMuted);
        var shortcutFg = new SolidColorBrush(WinUiTokens.TextSecondary);

        var cardInner = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch
        };
        cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        cardInner.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var topRow = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // 图标徽章保持清晰饱满的饱和度（即使需打开文档也不蒙灰）
        var badge = new Border
        {
            Width = 32,
            Height = 32,
            CornerRadius = new CornerRadius(9),
            Background = badgeBg,
            Child = WinIcons.MakeIcon(item.IconPath, WinUiTokens.Freeze(new SolidColorBrush(cat.BadgeStroke)), 16, 1.9)
        };
        Grid.SetColumn(badge, 0);
        topRow.Children.Add(badge);

        // 右上标签：不可用时以精致克制的琥珀胶囊标注「需打开文档」，可用且有快捷键时显示清晰快捷键胶囊
        if (!enabled)
        {
            var needDocBadge = WinUiControls.MakePillBadge("需打开文档", Color.FromRgb(0xFE, 0xF9, 0xE7), WinUiTokens.AmberText, WinUiTokens.AmberBorder, 10);
            needDocBadge.Padding = new Thickness(6, 1.5, 6, 1.5);
            needDocBadge.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetColumn(needDocBadge, 2);
            topRow.Children.Add(needDocBadge);
        }
        else if (!string.IsNullOrEmpty(shortcut))
        {
            var scBadge = new Border
            {
                Background = shortcutBg,
                BorderBrush = WinUiTokens.BorderDefaultBrush,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(7, 2, 7, 2),
                VerticalAlignment = VerticalAlignment.Top,
                Child = new TextBlock
                {
                    Text = shortcut,
                    FontFamily = new FontFamily("Consolas, Segoe UI, Microsoft YaHei UI"),
                    FontSize = 10.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = shortcutFg
                }
            };
            Grid.SetColumn(scBadge, 2);
            topRow.Children.Add(scBadge);
        }
        Grid.SetRow(topRow, 0);
        cardInner.Children.Add(topRow);

        // 主标题采用清晰深色 #0F172A，需打开文档时仍保持高可读 #334155（绝不再蒙灰雾）
        var titleTb = new TextBlock
        {
            Text = item.Title,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = enabled
                ? WinUiTokens.TextPrimaryBrush
                : WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0x33, 0x41, 0x55))),
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        Grid.SetRow(titleTb, 1);
        cardInner.Children.Add(titleTb);

        // 描述采用清晰的次级灰 #64748B
        var descTb = new TextBlock
        {
            Text = item.Description,
            FontSize = 11.5,
            Foreground = WinUiTokens.TextMutedBrush,
            TextWrapping = TextWrapping.Wrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxHeight = 34,
            Margin = new Thickness(0, 4, 0, 0)
        };
        Grid.SetRow(descTb, 2);
        cardInner.Children.Add(descTb);

        var btn = new Button
        {
            Style = null,
            Margin = new Thickness(0),
            Padding = new Thickness(14, 13, 14, 13),
            MinHeight = 104,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Background = bgBrush,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(1),
            Opacity = 1.0,
            IsEnabled = enabled,
            Cursor = enabled ? Cursors.Hand : Cursors.Arrow,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(12)),
            Template = WinUiControls.CreateRoundedButtonTemplate(
                new CornerRadius(12),
                HorizontalAlignment.Stretch,
                VerticalAlignment.Stretch),
            Content = cardInner,
            ToolTip = enabled
                ? (string.IsNullOrEmpty(shortcut) ? $"{item.Title} — {item.Description}" : $"{item.Title}（{shortcut}）— {item.Description}")
                : (string.IsNullOrEmpty(shortcut) ? "打开 PDF 文档后可用" : $"打开 PDF 文档后可用（快捷键 {shortcut}）")
        };
        ToolTipService.SetShowOnDisabled(btn, true);
        ToolTipService.SetInitialShowDelay(btn, WinUiTokens.DisabledTooltipDelayMs);

        if (enabled)
        {
            var hoverBg = Color.FromRgb(0xF8, 0xFB, 0xFF);
            var lift = new TranslateTransform(0, 0);
            btn.RenderTransform = lift;
            btn.MouseEnter += (_, _) =>
            {
                WinMotion.AnimateColor(borderBrush, WinUiTokens.BorderHover, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(bgBrush, hoverBg, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutBg, WinUiTokens.BrandBlueSoft, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutFg, WinUiTokens.BrandBlue, WinUiTokens.MicroMs);
                WinMotion.AnimateDouble(lift, TranslateTransform.YProperty, -1.5, WinUiTokens.MicroMs);
            };
            btn.MouseLeave += (_, _) =>
            {
                WinMotion.AnimateColor(borderBrush, normalBorder, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(bgBrush, normalBg, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutBg, WinUiTokens.SurfaceMuted, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutFg, WinUiTokens.TextSecondary, WinUiTokens.MicroMs);
                WinMotion.AnimateDouble(lift, TranslateTransform.YProperty, 0.0, WinUiTokens.MicroMs);
            };
            btn.Click += (_, _) =>
            {
                var action = item.Action;
                CloseAnimated(() => ToolSelected?.Invoke(action));
            };
        }

        return btn;
    }

    private void OnOverlayPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (!_isOpen) return;

        if (e.Key == Key.Escape)
        {
            if (!string.IsNullOrEmpty(_searchBox.Text))
            {
                _searchBox.Text = "";
                _searchBox.Focus();
            }
            else
            {
                CloseAnimated();
            }
            e.Handled = true;
            return;
        }

        if (e.Key is Key.Right or Key.Left or Key.Down or Key.Up)
        {
            var focused = Keyboard.FocusedElement as Button;
            var curIdx = focused is not null ? _visibleCards.IndexOf(focused) : -1;

            if (curIdx < 0)
            {
                if (e.Key == Key.Down && _visibleCards.Count > 0)
                {
                    var firstEnabled = _visibleCards.FirstOrDefault(c => c.IsEnabled);
                    firstEnabled?.Focus();
                    e.Handled = true;
                }
                return;
            }

            var step = e.Key switch
            {
                Key.Right => 1,
                Key.Left => -1,
                Key.Down => _currentCols,
                Key.Up => -_currentCols,
                _ => 0
            };
            var next = curIdx + step;
            while (next >= 0 && next < _visibleCards.Count && !_visibleCards[next].IsEnabled)
                next += Math.Sign(step);

            if (next >= 0 && next < _visibleCards.Count)
            {
                _visibleCards[next].Focus();
                _visibleCards[next].BringIntoView();
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                _searchBox.Focus();
                e.Handled = true;
            }
        }
    }
}
