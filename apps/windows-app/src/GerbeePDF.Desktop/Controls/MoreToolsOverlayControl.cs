// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 窗内动画二级「全部 PDF 工具」面板：
/// - 遮罩淡入 + 面板 scale(0.96 -> 1) / translateY(8 -> 0) 180ms 入场，120ms 退场；
/// - 顶部自动聚焦搜索框（支持关键词与快捷键实时过滤、清空筛选空态）；
/// - 分类胶囊切换带滑动激活背景滑块；
/// - 等宽等高响应式卡片网格（4/3/2/1 列），完整支持键盘 Tab 焦点环与方向键导航。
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
    private readonly TextBox _searchBox;
    private readonly TextBlock _searchPlaceholder;
    private readonly SolidColorBrush _searchBorderBrush = new(Color.FromRgb(0xE2, 0xE8, 0xF0));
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
            MaxWidth = 1040,
            MaxHeight = 760,
            Margin = new Thickness(28, 22, 28, 22),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = transformGroup,
            Opacity = 0
        };
        _panel.SizeChanged += (_, _) => OnPanelSizeChanged();

        var panelShadowLayer = new Border
        {
            CornerRadius = new CornerRadius(18),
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
            CornerRadius = new CornerRadius(18),
            Background = Brushes.White,
            BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0))),
            BorderThickness = new Thickness(1)
        };
        _panel.Children.Add(panelShadowLayer);
        _panel.Children.Add(panelSurface);

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Header
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Category Pills
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Body
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Footer

        // === Header ===
        var headerBorder = new Border
        {
            Padding = new Thickness(24, 20, 20, 14),
            Background = Brushes.White,
            CornerRadius = new CornerRadius(18, 18, 0, 0)
        };
        var headerGrid = new Grid();
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var leftHeader = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        leftHeader.Children.Add(WinIcons.MakeIconBadge(WinIcons.Grid4, WinUiTokens.BrandBlueSoft, WinUiTokens.BrandBlue, 42, 20, 11));

        var titleStack = new StackPanel { Margin = new Thickness(14, 0, 16, 0), VerticalAlignment = VerticalAlignment.Center };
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
            Foreground = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0x1D, 0x4E, 0xD8))),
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
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 3, 0, 0)
        });
        leftHeader.Children.Add(titleStack);
        Grid.SetColumn(leftHeader, 0);
        headerGrid.Children.Add(leftHeader);

        // 右侧搜索框 + 关闭按钮
        var rightHeader = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var searchShell = new Border
        {
            Width = 250,
            Height = 36,
            CornerRadius = new CornerRadius(10),
            Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xF8, 0xFA, 0xFC))),
            BorderBrush = _searchBorderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 0, 6, 0),
            Margin = new Thickness(0, 0, 10, 0)
        };
        var searchGrid = new Grid();
        searchGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        searchGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var searchIcon = WinIcons.MakeIcon(WinIcons.Search, WinUiTokens.TextMutedBrush, 15, 1.9);
        searchIcon.VerticalAlignment = VerticalAlignment.Center;
        searchIcon.Margin = new Thickness(0, 0, 7, 0);
        Grid.SetColumn(searchIcon, 0);
        searchGrid.Children.Add(searchIcon);

        var inputHost = new Grid { VerticalAlignment = VerticalAlignment.Center };
        _searchPlaceholder = new TextBlock
        {
            Text = "搜索工具或快捷键…",
            FontSize = 12.5,
            Foreground = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0x94, 0xA3, 0xB8))),
            IsHitTestVisible = false,
            VerticalAlignment = VerticalAlignment.Center
        };
        _searchBox = new TextBox
        {
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            FontSize = 12.5,
            Foreground = WinUiTokens.TextPrimaryBrush,
            VerticalContentAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0),
            FocusVisualStyle = null,
            Template = CreateBareTextBoxTemplate()
        };
        _searchBox.TextChanged += (_, _) =>
        {
            _searchPlaceholder.Visibility = string.IsNullOrEmpty(_searchBox.Text) ? Visibility.Visible : Visibility.Collapsed;
            RebuildContent(animate: false, scrollToTop: true);
        };
        _searchBox.GotFocus += (_, _) => WinMotion.AnimateColor(_searchBorderBrush, WinUiTokens.BrandBlueFocus, WinUiTokens.MicroMs);
        _searchBox.LostFocus += (_, _) => WinMotion.AnimateColor(_searchBorderBrush, Color.FromRgb(0xE2, 0xE8, 0xF0), WinUiTokens.MicroMs);
        inputHost.Children.Add(_searchPlaceholder);
        inputHost.Children.Add(_searchBox);
        Grid.SetColumn(inputHost, 1);
        searchGrid.Children.Add(inputHost);

        var kbdBadge = new Border
        {
            Background = Brushes.White,
            BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0))),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(5, 2, 5, 2),
            Margin = new Thickness(4, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = "Ctrl+K",
                FontSize = 10,
                FontWeight = FontWeights.SemiBold,
                Foreground = WinUiTokens.TextMutedBrush
            }
        };
        Grid.SetColumn(kbdBadge, 2);
        searchGrid.Children.Add(kbdBadge);
        searchShell.Child = searchGrid;
        rightHeader.Children.Add(searchShell);

        var closeIconBtn = MakePillIconButton(WinIcons.Close, "关闭 (Esc)", () => CloseAnimated());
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
            BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xED, 0xF2, 0xF7))),
            BorderThickness = new Thickness(0, 0, 0, 1),
            Background = Brushes.White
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
                Content = label,
                FontSize = 12.5,
                FontWeight = FontWeights.Medium,
                Padding = new Thickness(14, 6, 14, 6),
                Margin = new Thickness(0, 0, 8, 0),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(1),
                BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0))),
                Cursor = Cursors.Hand,
                FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(16)),
                Template = CreateSimpleRoundedButtonTemplate(new CornerRadius(15.5))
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

        // === Scrollable Tool Sections ===
        _sectionsHost = new StackPanel { Margin = new Thickness(24, 16, 20, 20) };
        _contentScroll = new ScrollViewer
        {
            Content = _sectionsHost,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xF8, 0xFA, 0xFC)))
        };
        Grid.SetRow(_contentScroll, 2);
        root.Children.Add(_contentScroll);

        // === Footer ===
        var footer = new Border
        {
            Padding = new Thickness(24, 12, 24, 12),
            Background = Brushes.White,
            BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE5, 0xEA, 0xF2))),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 18, 18)
        };
        var footerGrid = new Grid();
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var hintRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var infoIcon = WinIcons.MakeIcon(WinIcons.Info, WinUiTokens.TextMutedBrush, 14, 1.8);
        infoIcon.Margin = new Thickness(0, 0, 6, 0);
        infoIcon.VerticalAlignment = VerticalAlignment.Center;
        hintRow.Children.Add(infoIcon);
        hintRow.Children.Add(new TextBlock
        {
            Text = "提示：悬停可预览快捷键，点击即刻在当前会话运行",
            FontSize = 12,
            Foreground = WinUiTokens.TextMutedBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        _shownCountText = new TextBlock
        {
            Text = $"已显示 {_allItems.Count} / {_allItems.Count} 项",
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            Foreground = WinUiTokens.TextSecondaryBrush
        };
        hintRow.Children.Add(new Border
        {
            Margin = new Thickness(10, 0, 0, 0),
            Padding = new Thickness(8, 2, 8, 2),
            CornerRadius = new CornerRadius(8),
            Background = WinUiTokens.SurfaceMutedBrush,
            VerticalAlignment = VerticalAlignment.Center,
            Child = _shownCountText
        });
        Grid.SetColumn(hintRow, 0);
        footerGrid.Children.Add(hintRow);

        var footerClose = new Button
        {
            Content = "关闭",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = Brushes.White,
            Background = WinUiTokens.BrandBlueBrush,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(26, 8, 26, 8),
            Cursor = Cursors.Hand,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(9)),
            Template = CreateSimpleRoundedButtonTemplate(new CornerRadius(9))
        };
        footerClose.MouseEnter += (_, _) => footerClose.Background = WinUiTokens.Freeze(new SolidColorBrush(WinUiTokens.BrandBlueHover));
        footerClose.MouseLeave += (_, _) => footerClose.Background = WinUiTokens.BrandBlueBrush;
        footerClose.Click += (_, _) => CloseAnimated();
        WinMotion.AttachPressScale(footerClose, 0.98);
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
        UpdateResponsiveColumns();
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
        UpdateResponsiveColumns();
        UpdatePillVisuals(animate: false);
    }

    private void UpdateResponsiveColumns()
    {
        var w = _panel.ActualWidth;
        var nextCols = w switch
        {
            <= 0 => 4,
            < 500 => 1,
            < 700 => 2,
            < 920 => 3,
            _ => 4
        };
        if (nextCols != _currentCols)
        {
            _currentCols = nextCols;
            if (_isOpen) RebuildContent(animate: false, scrollToTop: false);
        }
        // 窄屏时缩小外边距和搜索框宽度
        _panel.Margin = (ActualWidth > 0 && ActualWidth < 680)
            ? new Thickness(10, 10, 10, 10)
            : new Thickness(28, 22, 28, 22);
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
            btn.BorderBrush = active
                ? Brushes.Transparent
                : WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0)));
            btn.FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium;
        }

        // 滑动蓝色胶囊到当前选中项（TransformToAncestor 必须指向共同父级 _pillsHost，而非兄弟 Canvas）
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
            var clearBtn = new Button
            {
                Content = "清空筛选",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = WinUiTokens.BrandBlueBrush,
                Background = WinUiTokens.BrandBlueSoftBrush,
                BorderBrush = WinUiTokens.BrandBlueBorderBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(18, 7, 18, 7),
                HorizontalAlignment = HorizontalAlignment.Center,
                Cursor = Cursors.Hand,
                FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(8)),
                Template = CreateSimpleRoundedButtonTemplate(new CornerRadius(8))
            };
            clearBtn.Click += (_, _) =>
            {
                _activeCategoryKey = "__ALL__";
                _searchBox.Text = "";
                UpdatePillVisuals(animate: true);
                RebuildContent(animate: true, scrollToTop: true);
                _searchBox.Focus();
            };
            empty.Children.Add(clearBtn);
            _sectionsHost.Children.Add(empty);
            return;
        }

        foreach (var cat in MoreToolsCatalog.Categories)
        {
            var groupItems = filtered.Where(i => i.CategoryKey == cat.Key).ToList();
            if (groupItems.Count == 0) continue;

            // 分组标题（彩色竖条 + 标题 + 数量胶囊）
            var secHeader = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Margin = new Thickness(0, _sectionsHost.Children.Count == 0 ? 0 : 18, 0, 10),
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

            var grid = new UniformGrid { Columns = _currentCols, Margin = new Thickness(0, 0, -10, 0) };
            foreach (var item in groupItems)
            {
                var card = BuildToolCard(item, cat);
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

        var borderBrush = new SolidColorBrush(Color.FromRgb(0xE5, 0xEA, 0xF2));
        var bgBrush = new SolidColorBrush(enabled ? Colors.White : Color.FromRgb(0xF8, 0xFA, 0xFC));
        var badgeBg = new SolidColorBrush(cat.BadgeBg);
        var shortcutBg = new SolidColorBrush(Color.FromRgb(0xF1, 0xF5, 0xF9));
        var shortcutFg = new SolidColorBrush(Color.FromRgb(0x47, 0x55, 0x69));

        var cardInner = new Grid();
        cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        cardInner.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var topRow = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var badge = new Border
        {
            Width = 30,
            Height = 30,
            CornerRadius = new CornerRadius(8),
            Background = badgeBg,
            Child = WinIcons.MakeIcon(item.IconPath, WinUiTokens.Freeze(new SolidColorBrush(cat.BadgeStroke)), 16, 1.85)
        };
        Grid.SetColumn(badge, 0);
        topRow.Children.Add(badge);

        if (!string.IsNullOrEmpty(shortcut))
        {
            var scBadge = new Border
            {
                Background = shortcutBg,
                BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0))),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(6, 2, 6, 2),
                VerticalAlignment = VerticalAlignment.Top,
                Child = new TextBlock
                {
                    Text = shortcut,
                    FontSize = 10,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = shortcutFg
                }
            };
            Grid.SetColumn(scBadge, 2);
            topRow.Children.Add(scBadge);
        }
        Grid.SetRow(topRow, 0);
        cardInner.Children.Add(topRow);

        var titleTb = new TextBlock
        {
            Text = item.Title,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = WinUiTokens.TextPrimaryBrush,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        Grid.SetRow(titleTb, 1);
        cardInner.Children.Add(titleTb);

        var descTb = new TextBlock
        {
            Text = item.Description,
            FontSize = 11.5,
            Foreground = WinUiTokens.TextMutedBrush,
            TextWrapping = TextWrapping.Wrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxHeight = 34,
            Margin = new Thickness(0, 3, 0, 0)
        };
        Grid.SetRow(descTb, 2);
        cardInner.Children.Add(descTb);

        var btn = new Button
        {
            Margin = new Thickness(0, 0, 10, 10),
            Padding = new Thickness(13, 12, 13, 12),
            MinHeight = 100,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Background = bgBrush,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(1),
            Opacity = enabled ? 1.0 : 0.56,
            IsEnabled = enabled,
            Cursor = enabled ? Cursors.Hand : Cursors.Arrow,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(12)),
            Template = CreateCardButtonTemplate(new CornerRadius(12)),
            Content = cardInner,
            ToolTip = enabled
                ? (string.IsNullOrEmpty(shortcut) ? $"{item.Title} — {item.Description}" : $"{item.Title}（{shortcut}）— {item.Description}")
                : "打开 PDF 后可用"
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
                WinMotion.AnimateColor(borderBrush, Color.FromRgb(0xE5, 0xEA, 0xF2), WinUiTokens.MicroMs);
                WinMotion.AnimateColor(bgBrush, Colors.White, WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutBg, Color.FromRgb(0xF1, 0xF5, 0xF9), WinUiTokens.MicroMs);
                WinMotion.AnimateColor(shortcutFg, Color.FromRgb(0x47, 0x55, 0x69), WinUiTokens.MicroMs);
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

        // 方向键在卡片网格内移动（搜索框为空或按下键时切到卡片）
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

    private static Button MakePillIconButton(string pathData, string tooltip, Action onClick)
    {
        var btn = new Button
        {
            Width = 34,
            Height = 34,
            Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xF8, 0xFA, 0xFC))),
            BorderBrush = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xE2, 0xE8, 0xF0))),
            BorderThickness = new Thickness(1),
            Cursor = Cursors.Hand,
            ToolTip = tooltip,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(10)),
            Template = CreateSimpleRoundedButtonTemplate(new CornerRadius(10)),
            Content = WinIcons.MakeIcon(pathData, WinUiTokens.TextSecondaryBrush, 15, 2.0)
        };
        btn.MouseEnter += (_, _) => btn.Background = WinUiTokens.SurfaceMutedBrush;
        btn.MouseLeave += (_, _) => btn.Background = WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xF8, 0xFA, 0xFC)));
        btn.Click += (_, _) => onClick();
        WinMotion.AttachPressScale(btn, 0.94);
        return btn;
    }

    private static ControlTemplate CreateSimpleRoundedButtonTemplate(CornerRadius radius)
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, radius);
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderThicknessProperty, new System.Windows.Data.Binding("BorderThickness") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });

        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(HorizontalAlignmentProperty, HorizontalAlignment.Center);
        cp.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(cp);

        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    private static ControlTemplate CreateCardButtonTemplate(CornerRadius radius)
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, radius);
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderThicknessProperty, new System.Windows.Data.Binding("BorderThickness") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });

        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(HorizontalAlignmentProperty, HorizontalAlignment.Stretch);
        cp.SetValue(VerticalAlignmentProperty, VerticalAlignment.Stretch);
        border.AppendChild(cp);

        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    private static ControlTemplate CreateBareTextBoxTemplate()
    {
        var host = new FrameworkElementFactory(typeof(ScrollViewer));
        host.Name = "PART_ContentHost";
        host.SetValue(FrameworkElement.MarginProperty, new Thickness(0));
        host.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        return new ControlTemplate(typeof(TextBox)) { VisualTree = host };
    }
}
