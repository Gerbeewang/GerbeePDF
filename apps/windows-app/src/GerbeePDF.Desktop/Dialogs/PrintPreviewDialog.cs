// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Printing;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using GerbeePDF.Core;
using Wpf.Ui.Appearance;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// 打印预览对话框返回结果。
/// </summary>
internal sealed record PrintPreviewResult(
    PrintSheetOptions Options,
    IReadOnlySet<int> ExcludedSheetIndices,
    string? PrinterName,
    bool UseSystemDialog,
    bool SavedAsPdf,
    string? SavedPdfPath);

/// <summary>
/// Windows 实时预览与布局打印对话框（1:1 对齐 macOS 原生打印面板）：
/// - 左侧：实时多页预览画布（每张纸显示真实比例、N 合 1 排版、布局方向、边框、颠倒方向、水平翻转），
///   底部悬浮「✓ 页码：k/M」勾选胶囊，点击可跳过任意单张；
/// - 右侧：打印机、份数、页数（所有 / 范围 / 所选页）、纸张与缩放、可折叠「布局」（每张页数 / 4 种布局方向图标 / 边框 / 颠倒页面方向 / 水平翻转）、可折叠「纸张处理」；
/// - 底部：左侧「PDF ▾」（另存为排版 PDF / 使用系统打印对话框），右侧「取消」「打印」。
/// </summary>
internal static class PrintPreviewDialog
{
    private sealed class ThemePalette
    {
        public bool IsDark { get; init; }
        public Brush WindowBg { get; init; } = null!;
        public Brush PreviewCanvasBg { get; init; } = null!;
        public Brush CardBg { get; init; } = null!;
        public Brush CardBorder { get; init; } = null!;
        public Brush Divider { get; init; } = null!;
        public Brush TextPrimary { get; init; } = null!;
        public Brush TextSecondary { get; init; } = null!;
        public Brush ControlBg { get; init; } = null!;
        public Brush ControlHoverBg { get; init; } = null!;
        public Brush ControlBorder { get; init; } = null!;
        public Brush Accent { get; init; } = null!;
        public Brush AccentSoft { get; init; } = null!;
        public Brush PillBg { get; init; } = null!;
        public Brush PillBorder { get; init; } = null!;
        public Brush PillText { get; init; } = null!;
        public Brush SwitchOffTrack { get; init; } = null!;
        public Brush IconStroke { get; init; } = null!;

        public static ThemePalette Current()
        {
            var dark = ApplicationThemeManager.GetAppTheme() == ApplicationTheme.Dark;
            static SolidColorBrush B(byte r, byte g, byte b, byte a = 255)
            {
                var brush = new SolidColorBrush(Color.FromArgb(a, r, g, b));
                brush.Freeze();
                return brush;
            }

            if (dark)
            {
                return new ThemePalette
                {
                    IsDark = true,
                    WindowBg = B(38, 40, 44),
                    PreviewCanvasBg = B(29, 31, 35),
                    CardBg = B(49, 52, 57),
                    CardBorder = B(66, 70, 78),
                    Divider = B(62, 66, 74),
                    TextPrimary = B(242, 244, 248),
                    TextSecondary = B(165, 171, 182),
                    ControlBg = B(62, 66, 73),
                    ControlHoverBg = B(76, 81, 90),
                    ControlBorder = B(84, 89, 98),
                    Accent = B(10, 132, 255),
                    AccentSoft = B(10, 132, 255, 58),
                    PillBg = B(234, 246, 238, 240),
                    PillBorder = B(198, 224, 206),
                    PillText = B(28, 34, 30),
                    SwitchOffTrack = B(88, 92, 100),
                    IconStroke = B(226, 230, 236)
                };
            }

            return new ThemePalette
            {
                IsDark = false,
                WindowBg = B(244, 245, 248),
                PreviewCanvasBg = B(226, 229, 235),
                CardBg = B(255, 255, 255),
                CardBorder = B(218, 223, 230),
                Divider = B(232, 235, 240),
                TextPrimary = B(24, 26, 30),
                TextSecondary = B(102, 108, 118),
                ControlBg = B(245, 246, 249),
                ControlHoverBg = B(233, 236, 242),
                ControlBorder = B(204, 210, 219),
                Accent = B(10, 132, 255),
                AccentSoft = B(10, 132, 255, 36),
                PillBg = B(240, 249, 242, 245),
                PillBorder = B(195, 222, 202),
                PillText = B(24, 34, 28),
                SwitchOffTrack = B(196, 201, 210),
                IconStroke = B(46, 52, 62)
            };
        }
    }

    private sealed class SheetPreviewItem : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;

        private PrintSheetSpec _spec;
        private bool _isIncluded = true;
        private int _displayNumber;
        private int _totalPreviewCount;
        private double _displayWidth;
        private double _displayHeight;
        private PrintSheetOptions _options;
        private int _renderVersion;

        public PrintSheetSpec Spec
        {
            get => _spec;
            set { _spec = value; OnPropertyChanged(); }
        }

        public bool IsIncluded
        {
            get => _isIncluded;
            set { if (_isIncluded != value) { _isIncluded = value; OnPropertyChanged(); OnPropertyChanged(nameof(BadgeText)); } }
        }

        public int DisplayNumber
        {
            get => _displayNumber;
            set { if (_displayNumber != value) { _displayNumber = value; OnPropertyChanged(); OnPropertyChanged(nameof(BadgeText)); } }
        }

        public int TotalPreviewCount
        {
            get => _totalPreviewCount;
            set { if (_totalPreviewCount != value) { _totalPreviewCount = value; OnPropertyChanged(); OnPropertyChanged(nameof(BadgeText)); } }
        }

        public double DisplayWidth
        {
            get => _displayWidth;
            set { if (Math.Abs(_displayWidth - value) > 0.5) { _displayWidth = value; OnPropertyChanged(); } }
        }

        public double DisplayHeight
        {
            get => _displayHeight;
            set { if (Math.Abs(_displayHeight - value) > 0.5) { _displayHeight = value; OnPropertyChanged(); } }
        }

        public PrintSheetOptions Options
        {
            get => _options;
            set { _options = value; OnPropertyChanged(); }
        }

        public int RenderVersion
        {
            get => _renderVersion;
            set { _renderVersion = value; OnPropertyChanged(); }
        }

        public string BadgeText => IsIncluded
            ? $"页码：{DisplayNumber}/{TotalPreviewCount}"
            : $"已跳过：{DisplayNumber}/{TotalPreviewCount}";

        public SheetPreviewItem(PrintSheetSpec spec, PrintSheetOptions options, int displayNumber, int totalCount, bool isIncluded, double width, double height)
        {
            _spec = spec;
            _options = options;
            _displayNumber = displayNumber;
            _totalPreviewCount = totalCount;
            _isIncluded = isIncluded;
            _displayWidth = width;
            _displayHeight = height;
        }

        public void BumpRender()
        {
            RenderVersion = unchecked(_renderVersion + 1);
        }

        private void OnPropertyChanged([CallerMemberName] string? name = null)
            => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    private sealed class PreviewPageCache : IDisposable
    {
        private readonly byte[] _pdfBytes;
        private readonly string? _password;
        private readonly Dictionary<int, BitmapSource> _bitmaps = [];
        private readonly Dictionary<int, string> _errors = [];
        private readonly Dictionary<int, List<Action>> _inFlight = [];
        private readonly LinkedList<int> _lru = new();
        private readonly object _sync = new();
        private const int MaxCachedPages = 64;
        private bool _disposed;

        public PreviewPageCache(byte[] pdfBytes, string? password)
        {
            _pdfBytes = pdfBytes;
            _password = password;
        }

        public string? GetStatusText(int pageIndex)
        {
            lock (_sync)
            {
                if (_errors.ContainsKey(pageIndex))
                    return $"第 {pageIndex + 1} 页预览渲染失败";
                return $"正在渲染第 {pageIndex + 1} 页…";
            }
        }

        public BitmapSource? TryGetOrRequest(int pageIndex, Action onReady)
        {
            lock (_sync)
            {
                if (_disposed) return null;
                if (_bitmaps.TryGetValue(pageIndex, out var cached))
                {
                    _lru.Remove(pageIndex);
                    _lru.AddFirst(pageIndex);
                    return cached;
                }
                if (_errors.ContainsKey(pageIndex))
                {
                    return null;
                }
                if (_inFlight.TryGetValue(pageIndex, out var waiters))
                {
                    // 关键修复：若 RebuildPreview 或 ListBox 虚拟化重建了可视元素，
                    // 必须把新元素回调一并挂到等待列表，避免回调丢失导致页面永久空白。
                    if (!waiters.Contains(onReady))
                        waiters.Add(onReady);
                    return null;
                }
                _inFlight[pageIndex] = [onReady];
            }

            _ = Task.Run(() =>
            {
                BitmapSource? rendered = null;
                string? errorMessage = null;
                try
                {
                    var data = PdfRenderService.RenderPageToBgra(
                        _pdfBytes, pageIndex, dpi: 110,
                        transparentBackground: false, grayscale: false,
                        maxPixelDimension: 1200, password: _password, renderAnnotations: true);
                    rendered = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                }
                catch (Exception ex)
                {
                    // 若批注渲染触发异常，回退不含批注模式重试一次，仍失败则记录日志并提示
                    try
                    {
                        var fallback = PdfRenderService.RenderPageToBgra(
                            _pdfBytes, pageIndex, dpi: 110,
                            transparentBackground: false, grayscale: false,
                            maxPixelDimension: 1200, password: _password, renderAnnotations: false);
                        rendered = PdfRenderService.ToFrozenBitmapSource(fallback, 96.0);
                        AiPaths.Log($"打印预览第 {pageIndex + 1} 页批注渲染失败，已回退无批注模式: {ex.Message}");
                    }
                    catch (Exception ex2)
                    {
                        rendered = null;
                        errorMessage = ex2.Message;
                        AiPaths.Log($"打印预览第 {pageIndex + 1} 页渲染失败: {ex2}");
                    }
                }

                List<Action>? callbacks = null;
                lock (_sync)
                {
                    if (_inFlight.Remove(pageIndex, out var list))
                        callbacks = list;
                    if (!_disposed)
                    {
                        if (rendered is not null)
                        {
                            _errors.Remove(pageIndex);
                            _bitmaps[pageIndex] = rendered;
                            _lru.AddFirst(pageIndex);
                            while (_lru.Count > MaxCachedPages && _lru.Last is { } last)
                            {
                                _lru.RemoveLast();
                                _bitmaps.Remove(last.Value);
                            }
                        }
                        else if (errorMessage is not null)
                        {
                            _errors[pageIndex] = errorMessage;
                        }
                    }
                    else
                    {
                        callbacks = null;
                    }
                }

                if (callbacks is not null)
                {
                    foreach (var cb in callbacks)
                    {
                        try { cb(); } catch { }
                    }
                }
            });

            return null;
        }

        public void Dispose()
        {
            lock (_sync)
            {
                _disposed = true;
                _bitmaps.Clear();
                _errors.Clear();
                _lru.Clear();
                _inFlight.Clear();
            }
        }
    }

    private sealed class SheetPreviewSurface : FrameworkElement
    {
        public static readonly DependencyProperty SpecProperty =
            DependencyProperty.Register(nameof(Spec), typeof(PrintSheetSpec), typeof(SheetPreviewSurface),
                new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

        public static readonly DependencyProperty OptionsProperty =
            DependencyProperty.Register(nameof(Options), typeof(PrintSheetOptions), typeof(SheetPreviewSurface),
                new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

        public static readonly DependencyProperty RenderVersionProperty =
            DependencyProperty.Register(nameof(RenderVersion), typeof(int), typeof(SheetPreviewSurface),
                new FrameworkPropertyMetadata(0, FrameworkPropertyMetadataOptions.AffectsRender));

        public static readonly DependencyProperty PageCacheProperty =
            DependencyProperty.Register(nameof(PageCache), typeof(PreviewPageCache), typeof(SheetPreviewSurface),
                new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

        public static readonly DependencyProperty PageDimensionsProperty =
            DependencyProperty.Register(nameof(PageDimensions), typeof(IReadOnlyList<PageDimensionInfo>), typeof(SheetPreviewSurface),
                new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

        public PreviewPageCache? PageCache
        {
            get => (PreviewPageCache?)GetValue(PageCacheProperty);
            set => SetValue(PageCacheProperty, value);
        }

        public IReadOnlyList<PageDimensionInfo>? PageDimensions
        {
            get => (IReadOnlyList<PageDimensionInfo>?)GetValue(PageDimensionsProperty);
            set => SetValue(PageDimensionsProperty, value);
        }

        public PrintSheetSpec? Spec
        {
            get => (PrintSheetSpec?)GetValue(SpecProperty);
            set => SetValue(SpecProperty, value);
        }

        public PrintSheetOptions? Options
        {
            get => (PrintSheetOptions?)GetValue(OptionsProperty);
            set => SetValue(OptionsProperty, value);
        }

        public int RenderVersion
        {
            get => (int)GetValue(RenderVersionProperty);
            set => SetValue(RenderVersionProperty, value);
        }

        private readonly Action _invalidateCallback;

        public SheetPreviewSurface()
        {
            _invalidateCallback = () =>
            {
                if (!Dispatcher.HasShutdownStarted)
                    Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Render, InvalidateVisual);
            };
            Loaded += (_, _) => InvalidateVisual();
            IsVisibleChanged += (_, e) =>
            {
                if (e.NewValue is true) InvalidateVisual();
            };
        }

        protected override void OnRender(DrawingContext dc)
        {
            base.OnRender(dc);
            var spec = Spec;
            var opts = Options;
            var cache = PageCache;
            var dims = PageDimensions;
            if (spec is null || opts is null || dims is null || ActualWidth < 2 || ActualHeight < 2)
                return;

            var targetSize = new Size(ActualWidth, ActualHeight);
            dc.DrawRectangle(Brushes.White, null, new Rect(targetSize));

            PrintService.RenderSheetToDrawingContext(
                dc,
                spec,
                opts,
                targetSize,
                dims,
                pageIndex => cache?.TryGetOrRequest(pageIndex, _invalidateCallback),
                pageIndex => cache?.GetStatusText(pageIndex));
        }
    }

    public static PrintPreviewResult? Show(
        Window? owner,
        byte[] pdfBytes,
        string jobTitle,
        string? password = null,
        IReadOnlyList<int>? selectedPages = null,
        string? defaultAnchor = null,
        IReadOnlyList<PageDimensionInfo>? preloadedDimensions = null)
    {
        var dims = preloadedDimensions is { Count: > 0 }
            ? preloadedDimensions
            : PdfRenderService.GetAllPageDimensions(pdfBytes, password);
        var totalPages = dims.Count;
        if (totalPages <= 0) return null;

        var palette = ThemePalette.Current();
        var cache = new PreviewPageCache(pdfBytes, password);
        var excludedSheets = new HashSet<int>();
        var items = new ObservableCollection<SheetPreviewItem>();
        PrintPreviewResult? dialogResult = null;
        var currentOptions = new PrintSheetOptions(
            SelectionMode: PrintPageSelectionMode.All,
            RangeFrom: 1,
            RangeTo: totalPages,
            PaperSpec: "a4",
            Orientation: PrintOrientationMode.Auto,
            ScaleMode: PrintScaleMode.Fit,
            CustomScalePercent: 100.0,
            PagesPerSheet: 1,
            LayoutDirection: PrintLayoutDirection.LeftToRightTopToBottom,
            BorderStyle: PrintBorderStyle.None,
            ReverseOrientation: false,
            FlipHorizontally: false,
            Copies: 1,
            Collate: true,
            PageOrder: PrintPageOrder.Normal,
            ParityFilter: PrintParityFilter.All);

        var workArea = SystemParameters.WorkArea;
        var winWidth = Math.Min(1080.0, Math.Max(780.0, workArea.Width - 24.0));
        var winHeight = Math.Min(820.0, Math.Max(480.0, workArea.Height - 24.0));
        var titleSuffix = string.IsNullOrWhiteSpace(jobTitle) ? "文档" : jobTitle;
        var win = new Window
        {
            Owner = owner,
            Title = $"打印 — {titleSuffix}",
            Icon = GerbeePDF.Desktop.Ui.AppBrandIcons.GetWindowIcon(),
            Width = winWidth,
            Height = winHeight,
            MinWidth = 760,
            MinHeight = 460,
            WindowStartupLocation = owner is not null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
            ResizeMode = ResizeMode.CanResize,
            Background = palette.WindowBg,
            Foreground = palette.TextPrimary,
            FontFamily = new FontFamily("Microsoft YaHei UI, Segoe UI"),
            FontSize = 13,
            ShowInTaskbar = false
        };

        var root = new Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 360 });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(404) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // -------------------- 左侧实时预览区 --------------------
        var previewHost = new Grid { Background = palette.PreviewCanvasBg };
        previewHost.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        previewHost.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var previewSummaryText = new TextBlock
        {
            FontSize = 12,
            Foreground = palette.TextSecondary,
            VerticalAlignment = VerticalAlignment.Center
        };
        var previewTipText = new TextBlock
        {
            Text = "点击页码胶囊可跳过单张",
            FontSize = 11.5,
            Foreground = palette.TextSecondary,
            Opacity = 0.85,
            VerticalAlignment = VerticalAlignment.Center
        };
        var previewBar = new Border
        {
            Padding = new Thickness(16, 9, 16, 9),
            BorderBrush = palette.Divider,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Background = palette.PreviewCanvasBg
        };
        var previewBarGrid = new Grid();
        previewBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        previewBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(previewSummaryText, 0);
        Grid.SetColumn(previewTipText, 1);
        previewBarGrid.Children.Add(previewSummaryText);
        previewBarGrid.Children.Add(previewTipText);
        previewBar.Child = previewBarGrid;
        Grid.SetRow(previewBar, 0);
        previewHost.Children.Add(previewBar);

        var listBox = new ListBox
        {
            ItemsSource = items,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0, 14, 0, 18)
        };
        listBox.SetValue(VirtualizingPanel.IsVirtualizingProperty, true);
        listBox.SetValue(VirtualizingPanel.VirtualizationModeProperty, VirtualizationMode.Standard);
        listBox.SetValue(ScrollViewer.CanContentScrollProperty, true);
        listBox.SetValue(ScrollViewer.HorizontalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled);
        listBox.SetValue(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Auto);

        // 移除 ListBox 选中蓝框
        var itemContainerStyle = new Style(typeof(ListBoxItem));
        var containerTemplate = new ControlTemplate(typeof(ListBoxItem));
        containerTemplate.VisualTree = new FrameworkElementFactory(typeof(ContentPresenter));
        itemContainerStyle.Setters.Add(new Setter(Control.TemplateProperty, containerTemplate));
        itemContainerStyle.Setters.Add(new Setter(Control.BackgroundProperty, Brushes.Transparent));
        itemContainerStyle.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(0)));
        itemContainerStyle.Setters.Add(new Setter(Control.MarginProperty, new Thickness(0, 0, 0, 16)));
        itemContainerStyle.Setters.Add(new Setter(Control.FocusableProperty, false));
        listBox.ItemContainerStyle = itemContainerStyle;

        var emptyPreviewHint = new TextBlock
        {
            Text = "当前筛选条件下没有可打印的页面",
            FontSize = 13.5,
            Foreground = palette.TextSecondary,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed
        };

        var isUpdatingUi = false;
        Action refreshSummaries = () => { };
        Action<bool> rebuildPreview = _ => { };

        // 为每张纸生成带阴影 + 页码勾选胶囊的 DataTemplate
        listBox.ItemTemplate = BuildSheetItemTemplate(palette, cache, dims, item =>
        {
            if (excludedSheets.Contains(item.Spec.SheetIndex))
            {
                excludedSheets.Remove(item.Spec.SheetIndex);
                item.IsIncluded = true;
            }
            else
            {
                excludedSheets.Add(item.Spec.SheetIndex);
                item.IsIncluded = false;
            }
            refreshSummaries();
        });

        var previewContentGrid = new Grid();
        previewContentGrid.Children.Add(listBox);
        previewContentGrid.Children.Add(emptyPreviewHint);
        Grid.SetRow(previewContentGrid, 1);
        previewHost.Children.Add(previewContentGrid);

        Grid.SetColumn(previewHost, 0);
        Grid.SetRow(previewHost, 0);
        root.Children.Add(previewHost);

        // -------------------- 右侧设置区 --------------------
        var rightScroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(16, 14, 16, 14),
            Background = palette.WindowBg
        };
        var rightBorder = new Border
        {
            BorderBrush = palette.Divider,
            BorderThickness = new Thickness(1, 0, 0, 0),
            Child = rightScroll
        };
        var rightStack = new StackPanel();
        rightScroll.Content = rightStack;

        // 读取系统打印机列表
        var printers = new List<string>();
        string? defaultPrinter = null;
        try
        {
            using var server = new LocalPrintServer();
            try { defaultPrinter = server.DefaultPrintQueue?.FullName; } catch { }
            foreach (var q in server.GetPrintQueues([EnumeratedPrintQueueTypes.Local, EnumeratedPrintQueueTypes.Connections]))
            {
                try
                {
                    if (!string.IsNullOrWhiteSpace(q.FullName) && !printers.Contains(q.FullName, StringComparer.OrdinalIgnoreCase))
                        printers.Add(q.FullName);
                }
                finally
                {
                    q.Dispose();
                }
            }
        }
        catch
        {
            // 若打印后台服务未启用，保留空列表但仍允许「另存为排版 PDF」
        }
        if (!string.IsNullOrWhiteSpace(defaultPrinter) && !printers.Contains(defaultPrinter, StringComparer.OrdinalIgnoreCase))
            printers.Insert(0, defaultPrinter);

        // --- Card 1: 打印机 ---
        var printerCombo = new ComboBox { MinWidth = 200, MaxWidth = 250, VerticalAlignment = VerticalAlignment.Center };
        if (printers.Count > 0)
        {
            foreach (var p in printers) printerCombo.Items.Add(p);
            var defIdx = defaultPrinter is not null
                ? printers.FindIndex(p => string.Equals(p, defaultPrinter, StringComparison.OrdinalIgnoreCase))
                : 0;
            printerCombo.SelectedIndex = Math.Max(0, defIdx);
        }
        else
        {
            printerCombo.Items.Add("未检测到打印机");
            printerCombo.SelectedIndex = 0;
            printerCombo.IsEnabled = false;
        }
        var printerCardBody = new StackPanel();
        printerCardBody.Children.Add(MakeSettingRow("打印机", printerCombo, palette));
        rightStack.Children.Add(MakeCard(printerCardBody, palette));

        // --- Card 2: 份数与页数 ---
        var copiesBox = MakeCompactTextBox("1", 50, palette);
        var btnCopyMinus = MakeStepperButton("−", palette);
        var btnCopyPlus = MakeStepperButton("+", palette);
        var copiesControl = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        copiesControl.Children.Add(btnCopyMinus);
        copiesBox.Margin = new Thickness(4, 0, 4, 0);
        copiesControl.Children.Add(copiesBox);
        copiesControl.Children.Add(btnCopyPlus);

        var rbAll = new RadioButton { Content = $"所有 {totalPages} 页", IsChecked = true, Foreground = palette.TextPrimary, Margin = new Thickness(0, 6, 0, 4) };
        var rbRange = new RadioButton { Content = "范围从", Foreground = palette.TextPrimary, VerticalAlignment = VerticalAlignment.Center };
        var rangeFromBox = MakeCompactTextBox("1", 50, palette);
        var rangeToBox = MakeCompactTextBox(totalPages.ToString(), 50, palette);
        var rangeRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4), VerticalAlignment = VerticalAlignment.Center };
        rangeRow.Children.Add(rbRange);
        rangeFromBox.Margin = new Thickness(8, 0, 6, 0);
        rangeRow.Children.Add(rangeFromBox);
        rangeRow.Children.Add(new TextBlock { Text = "至", Foreground = palette.TextPrimary, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) });
        rangeToBox.Margin = new Thickness(0, 0, 0, 0);
        rangeRow.Children.Add(rangeToBox);

        var hasSelection = selectedPages is { Count: > 0 };
        var rbSelected = new RadioButton
        {
            Content = hasSelection ? $"所选页（{selectedPages!.Count} 页）" : "所选页",
            IsEnabled = hasSelection,
            Foreground = hasSelection ? palette.TextPrimary : palette.TextSecondary,
            Margin = new Thickness(0, 4, 0, 0)
        };
        var selectedHint = new TextBlock
        {
            Text = hasSelection ? "打印主界面中选中的页面" : "从主界面缩略图或组织视图选择页面",
            FontSize = 11.5,
            Foreground = palette.TextSecondary,
            Margin = new Thickness(22, 1, 0, 2)
        };

        var pagesCardBody = new StackPanel();
        pagesCardBody.Children.Add(MakeSettingRow("份数", copiesControl, palette));
        pagesCardBody.Children.Add(MakeDivider(palette));
        pagesCardBody.Children.Add(new TextBlock { Text = "页数", FontWeight = FontWeights.Medium, Foreground = palette.TextPrimary, Margin = new Thickness(0, 2, 0, 2) });
        pagesCardBody.Children.Add(rbAll);
        pagesCardBody.Children.Add(rangeRow);
        pagesCardBody.Children.Add(rbSelected);
        pagesCardBody.Children.Add(selectedHint);
        rightStack.Children.Add(MakeCard(pagesCardBody, palette));

        // --- Card 3: 纸张与缩放 ---
        var paperCombo = new ComboBox { Width = 216, VerticalAlignment = VerticalAlignment.Center };
        foreach (var (_, label) in PrintSheetLayout.PaperOptions) paperCombo.Items.Add(label);
        paperCombo.SelectedIndex = 0;

        var orientButtons = new RadioButton[3];
        var orientModes = new[] { PrintOrientationMode.Auto, PrintOrientationMode.Portrait, PrintOrientationMode.Landscape };
        var orientGroup = $"gerbee_orient_{Guid.NewGuid():N}";
        var orientPanel = new Border
        {
            Background = palette.ControlBg,
            BorderBrush = palette.ControlBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(2)
        };
        var orientGrid = new UniformGrid { Columns = 3 };
        for (var i = 0; i < 3; i++)
        {
            var idx = i;
            var rb = new RadioButton
            {
                GroupName = orientGroup,
                Content = PrintSheetLayout.DisplayName(orientModes[i]),
                IsChecked = i == 0,
                Padding = new Thickness(10, 4, 10, 4),
                FontSize = 12,
                Cursor = Cursors.Hand
            };
            rb.Style = BuildSegmentButtonStyle(palette);
            rb.Checked += (_, _) =>
            {
                if (isUpdatingUi) return;
                currentOptions = currentOptions with { Orientation = orientModes[idx] };
                rebuildPreview(false);
            };
            orientButtons[i] = rb;
            orientGrid.Children.Add(rb);
        }
        orientPanel.Child = orientGrid;

        var scaleCombo = new ComboBox { Width = 186, VerticalAlignment = VerticalAlignment.Center };
        var scaleModes = new[] { PrintScaleMode.Fit, PrintScaleMode.FitWidth, PrintScaleMode.Actual, PrintScaleMode.Custom };
        foreach (var m in scaleModes) scaleCombo.Items.Add(PrintSheetLayout.DisplayName(m));
        scaleCombo.SelectedIndex = 0;
        var customScaleBox = MakeCompactTextBox("100", 52, palette);
        var customScaleRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        customScaleRow.Children.Add(customScaleBox);
        customScaleRow.Children.Add(new TextBlock { Text = " %", Foreground = palette.TextSecondary, VerticalAlignment = VerticalAlignment.Center });

        var paperCardBody = new StackPanel();
        paperCardBody.Children.Add(MakeSettingRow("纸张", paperCombo, palette));
        paperCardBody.Children.Add(MakeDivider(palette));
        paperCardBody.Children.Add(MakeSettingRow("方向", orientPanel, palette));
        paperCardBody.Children.Add(MakeDivider(palette));
        var scaleWrap = new StackPanel { HorizontalAlignment = HorizontalAlignment.Right };
        scaleWrap.Children.Add(scaleCombo);
        customScaleRow.Margin = new Thickness(0, 6, 0, 0);
        customScaleRow.HorizontalAlignment = HorizontalAlignment.Right;
        scaleWrap.Children.Add(customScaleRow);
        paperCardBody.Children.Add(MakeSettingRow("缩放", scaleWrap, palette));
        rightStack.Children.Add(MakeCard(paperCardBody, palette));

        // --- Card 4: 布局（可折叠，默认展开以直接对齐图三） ---
        var perSheetCombo = new ComboBox { Width = 96, VerticalAlignment = VerticalAlignment.Center };
        foreach (var n in PrintSheetLayout.AllowedPagesPerSheet) perSheetCombo.Items.Add(n.ToString());
        perSheetCombo.SelectedIndex = 0;

        var dirButtons = new RadioButton[4];
        var dirs = new[]
        {
            PrintLayoutDirection.LeftToRightTopToBottom,
            PrintLayoutDirection.RightToLeftTopToBottom,
            PrintLayoutDirection.TopToBottomLeftToRight,
            PrintLayoutDirection.TopToBottomRightToLeft
        };
        var dirGroup = $"gerbee_dir_{Guid.NewGuid():N}";
        var dirBar = new Border
        {
            Background = palette.ControlBg,
            BorderBrush = palette.ControlBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(2)
        };
        var dirGrid = new UniformGrid { Columns = 4 };
        for (var i = 0; i < 4; i++)
        {
            var idx = i;
            var rb = new RadioButton
            {
                GroupName = dirGroup,
                Content = BuildDirectionGlyph(dirs[i], palette),
                IsChecked = i == 0,
                Width = 38,
                Height = 28,
                ToolTip = PrintSheetLayout.DisplayName(dirs[i]),
                Cursor = Cursors.Hand
            };
            rb.Style = BuildSegmentButtonStyle(palette);
            rb.Checked += (_, _) =>
            {
                if (isUpdatingUi) return;
                currentOptions = currentOptions with { LayoutDirection = dirs[idx] };
                rebuildPreview(false);
            };
            dirButtons[i] = rb;
            dirGrid.Children.Add(rb);
        }
        dirBar.Child = dirGrid;

        var borderCombo = new ComboBox { Width = 136, VerticalAlignment = VerticalAlignment.Center };
        var borderStyles = new[]
        {
            PrintBorderStyle.None,
            PrintBorderStyle.SingleHairline,
            PrintBorderStyle.SingleThick,
            PrintBorderStyle.DoubleHairline,
            PrintBorderStyle.DoubleThick
        };
        foreach (var bs in borderStyles) borderCombo.Items.Add(PrintSheetLayout.DisplayName(bs));
        borderCombo.SelectedIndex = 0;

        var reverseOrientToggle = MakeMacSwitch(palette);
        var flipHorizToggle = MakeMacSwitch(palette);

        var layoutCardBody = new StackPanel();
        layoutCardBody.Children.Add(MakeSettingRow("每张页数", perSheetCombo, palette));
        layoutCardBody.Children.Add(MakeDivider(palette));
        layoutCardBody.Children.Add(MakeSettingRow("布局方向", dirBar, palette));
        layoutCardBody.Children.Add(MakeDivider(palette));
        layoutCardBody.Children.Add(MakeSettingRow("边框", borderCombo, palette));
        layoutCardBody.Children.Add(MakeDivider(palette));
        layoutCardBody.Children.Add(MakeSettingRow("颠倒页面方向", reverseOrientToggle, palette));
        layoutCardBody.Children.Add(MakeDivider(palette));
        layoutCardBody.Children.Add(MakeSettingRow("水平翻转", flipHorizToggle, palette));

        var (layoutSection, layoutSummaryLabel) = MakeCollapsibleSection(
            "布局", PrintSheetLayout.BuildLayoutSummary(currentOptions), layoutCardBody, expandedByDefault: true, palette);
        rightStack.Children.Add(layoutSection);

        // --- Card 5: 纸张处理（可折叠，默认收起） ---
        var collateToggle = MakeMacSwitch(palette, initialChecked: true);
        var parityCombo = new ComboBox { Width = 146, VerticalAlignment = VerticalAlignment.Center };
        var parities = new[] { PrintParityFilter.All, PrintParityFilter.OddOnly, PrintParityFilter.EvenOnly };
        foreach (var p in parities) parityCombo.Items.Add(PrintSheetLayout.DisplayName(p));
        parityCombo.SelectedIndex = 0;

        var orderCombo = new ComboBox { Width = 112, VerticalAlignment = VerticalAlignment.Center };
        var orders = new[] { PrintPageOrder.Normal, PrintPageOrder.Reverse };
        foreach (var o in orders) orderCombo.Items.Add(PrintSheetLayout.DisplayName(o));
        orderCombo.SelectedIndex = 0;

        var handlingBody = new StackPanel();
        handlingBody.Children.Add(MakeSettingRow("逐份打印", collateToggle, palette));
        handlingBody.Children.Add(MakeDivider(palette));
        handlingBody.Children.Add(MakeSettingRow("要打印的张数", parityCombo, palette));
        handlingBody.Children.Add(MakeDivider(palette));
        handlingBody.Children.Add(MakeSettingRow("张数顺序", orderCombo, palette));

        var (handlingSection, handlingSummaryLabel) = MakeCollapsibleSection(
            "纸张处理", PrintSheetLayout.BuildPaperHandlingSummary(currentOptions), handlingBody, expandedByDefault: false, palette);
        rightStack.Children.Add(handlingSection);

        Grid.SetColumn(rightBorder, 1);
        Grid.SetRow(rightBorder, 0);
        root.Children.Add(rightBorder);

        // -------------------- 底部操作栏（对齐图二：左 PDF ▾，右 取消 / 打印） --------------------
        var bottomBar = new Border
        {
            Padding = new Thickness(16, 12, 16, 12),
            BorderBrush = palette.Divider,
            BorderThickness = new Thickness(0, 1, 0, 0),
            Background = palette.WindowBg
        };
        var bottomGrid = new Grid();
        bottomGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bottomGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bottomGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bottomGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var pdfMenuButton = new Button
        {
            Content = "PDF ▾",
            Padding = new Thickness(14, 6, 12, 6),
            MinWidth = 74,
            Cursor = Cursors.Hand,
            Background = palette.ControlBg,
            Foreground = palette.TextPrimary,
            BorderBrush = palette.ControlBorder,
            BorderThickness = new Thickness(1)
        };
        var pdfMenu = new ContextMenu();
        var miSavePdf = new MenuItem { Header = "另存为排版 PDF…" };
        var miSystemDialog = new MenuItem { Header = "使用系统打印对话框…" };
        pdfMenu.Items.Add(miSavePdf);
        pdfMenu.Items.Add(new Separator());
        pdfMenu.Items.Add(miSystemDialog);
        pdfMenuButton.Click += (_, _) =>
        {
            pdfMenu.PlacementTarget = pdfMenuButton;
            pdfMenu.Placement = PlacementMode.Top;
            pdfMenu.IsOpen = true;
        };

        var cancelBtn = new Button
        {
            Content = "取消",
            IsCancel = true,
            MinWidth = 88,
            Padding = new Thickness(16, 6, 16, 6),
            Margin = new Thickness(0, 0, 10, 0),
            Cursor = Cursors.Hand,
            Background = palette.ControlBg,
            Foreground = palette.TextPrimary,
            BorderBrush = palette.ControlBorder,
            BorderThickness = new Thickness(1)
        };
        var printBtn = new Button
        {
            Content = "打印",
            IsDefault = true,
            MinWidth = 96,
            Padding = new Thickness(18, 6, 18, 6),
            Cursor = Cursors.Hand,
            Background = palette.Accent,
            Foreground = Brushes.White,
            BorderThickness = new Thickness(0),
            FontWeight = FontWeights.SemiBold
        };

        Grid.SetColumn(pdfMenuButton, 0);
        Grid.SetColumn(cancelBtn, 2);
        Grid.SetColumn(printBtn, 3);
        bottomGrid.Children.Add(pdfMenuButton);
        bottomGrid.Children.Add(cancelBtn);
        bottomGrid.Children.Add(printBtn);
        bottomBar.Child = bottomGrid;
        Grid.SetColumn(bottomBar, 0);
        Grid.SetColumnSpan(bottomBar, 2);
        Grid.SetRow(bottomBar, 1);
        root.Children.Add(bottomBar);

        win.Content = root;

        // -------------------- 实时联动与状态刷新 --------------------

        (double Width, double Height) ComputeSheetDisplaySize(PrintSheetSpec spec)
        {
            var availW = Math.Max(260.0, listBox.ActualWidth > 40 ? listBox.ActualWidth - 52.0 : 540.0);
            var maxH = Math.Max(300.0, listBox.ActualHeight > 110 ? listBox.ActualHeight - 104.0 : 520.0);
            var ratio = spec.SheetHeightPt / Math.Max(1.0, spec.SheetWidthPt);
            var w = availW;
            var h = w * ratio;
            if (h > maxH)
            {
                h = maxH;
                w = h / Math.Max(0.1, ratio);
            }
            return (Math.Max(120.0, w), Math.Max(100.0, h));
        }

        void RefreshSummariesAndButtons()
        {
            layoutSummaryLabel.Text = PrintSheetLayout.BuildLayoutSummary(currentOptions);
            handlingSummaryLabel.Text = PrintSheetLayout.BuildPaperHandlingSummary(currentOptions);

            var activeCount = items.Count(it => it.IsIncluded);
            var copyTotal = activeCount * Math.Clamp(currentOptions.Copies, 1, 999);
            var paperText = currentOptions.PaperSpec == "original"
                ? "原尺寸"
                : currentOptions.PaperSpec.ToUpperInvariant();
            var orientText = items.Count > 0 ? (items[0].Spec.IsLandscape ? "横向" : "纵向") : PrintSheetLayout.DisplayName(currentOptions.Orientation);

            previewSummaryText.Text = items.Count == 0
                ? "无预览页面"
                : $"共 {items.Count} 张纸（将打印 {activeCount} 张 · {copyTotal} 面）· {paperText} {orientText} · 每张 {currentOptions.PagesPerSheet} 页";

            emptyPreviewHint.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            var hasPrinter = printers.Count > 0 && printerCombo.IsEnabled;
            printBtn.IsEnabled = activeCount > 0 && hasPrinter;
            miSavePdf.IsEnabled = activeCount > 0;
            miSystemDialog.IsEnabled = activeCount > 0;
            printBtn.Content = activeCount > 0 && activeCount < items.Count
                ? $"打印（{activeCount} 张）"
                : "打印";
        }
        refreshSummaries = RefreshSummariesAndButtons;

        void RebuildPreview(bool resetExcluded)
        {
            if (resetExcluded) excludedSheets.Clear();
            var sheets = PrintSheetLayout.BuildSheets(dims, currentOptions, selectedPages, excludedSheets, includeExcluded: true);
            var total = sheets.Count;

            if (items.Count == total)
            {
                for (var i = 0; i < total; i++)
                {
                    var spec = sheets[i];
                    var (dw, dh) = ComputeSheetDisplaySize(spec);
                    var item = items[i];
                    item.Spec = spec;
                    item.Options = currentOptions;
                    item.DisplayNumber = i + 1;
                    item.TotalPreviewCount = total;
                    item.IsIncluded = !excludedSheets.Contains(spec.SheetIndex);
                    item.DisplayWidth = dw;
                    item.DisplayHeight = dh;
                    item.BumpRender();
                }
            }
            else
            {
                items.Clear();
                for (var i = 0; i < total; i++)
                {
                    var spec = sheets[i];
                    var (dw, dh) = ComputeSheetDisplaySize(spec);
                    items.Add(new SheetPreviewItem(spec, currentOptions, i + 1, total, !excludedSheets.Contains(spec.SheetIndex), dw, dh));
                }
            }
            RefreshSummariesAndButtons();
        }
        rebuildPreview = RebuildPreview;

        void ResizePreviewItems()
        {
            foreach (var item in items)
            {
                var (dw, dh) = ComputeSheetDisplaySize(item.Spec);
                item.DisplayWidth = dw;
                item.DisplayHeight = dh;
            }
        }

        void SyncRangeAndOptionsFromControls(bool resetExcluded)
        {
            if (isUpdatingUi) return;
            var selMode = rbRange.IsChecked == true
                ? PrintPageSelectionMode.Range
                : (rbSelected.IsChecked == true ? PrintPageSelectionMode.Selected : PrintPageSelectionMode.All);
            var fromVal = int.TryParse(rangeFromBox.Text.Trim(), out var f) ? Math.Clamp(f, 1, totalPages) : 1;
            var toVal = int.TryParse(rangeToBox.Text.Trim(), out var t) ? Math.Clamp(t, 1, totalPages) : totalPages;
            var copiesVal = int.TryParse(copiesBox.Text.Trim(), out var c) ? Math.Clamp(c, 1, 999) : 1;
            var pctVal = double.TryParse(customScaleBox.Text.Trim(), out var p) ? Math.Clamp(p, 5, 500) : 100.0;

            currentOptions = currentOptions with
            {
                SelectionMode = selMode,
                RangeFrom = fromVal,
                RangeTo = toVal,
                Copies = copiesVal,
                CustomScalePercent = pctVal
            };
            RebuildPreview(resetExcluded);
        }

        // 事件绑定
        btnCopyMinus.Click += (_, _) =>
        {
            var cur = int.TryParse(copiesBox.Text.Trim(), out var v) ? v : 1;
            copiesBox.Text = Math.Max(1, cur - 1).ToString();
        };
        btnCopyPlus.Click += (_, _) =>
        {
            var cur = int.TryParse(copiesBox.Text.Trim(), out var v) ? v : 1;
            copiesBox.Text = Math.Min(999, cur + 1).ToString();
        };
        copiesBox.TextChanged += (_, _) => SyncRangeAndOptionsFromControls(resetExcluded: false);

        rbAll.Checked += (_, _) => SyncRangeAndOptionsFromControls(resetExcluded: true);
        rbRange.Checked += (_, _) => SyncRangeAndOptionsFromControls(resetExcluded: true);
        rbSelected.Checked += (_, _) => SyncRangeAndOptionsFromControls(resetExcluded: true);
        rangeFromBox.TextChanged += (_, _) =>
        {
            if (isUpdatingUi) return;
            isUpdatingUi = true; rbRange.IsChecked = true; isUpdatingUi = false;
            SyncRangeAndOptionsFromControls(resetExcluded: true);
        };
        rangeToBox.TextChanged += (_, _) =>
        {
            if (isUpdatingUi) return;
            isUpdatingUi = true; rbRange.IsChecked = true; isUpdatingUi = false;
            SyncRangeAndOptionsFromControls(resetExcluded: true);
        };

        paperCombo.SelectionChanged += (_, _) =>
        {
            if (paperCombo.SelectedIndex < 0) return;
            currentOptions = currentOptions with { PaperSpec = PrintSheetLayout.PaperOptions[paperCombo.SelectedIndex].Spec };
            RebuildPreview(resetExcluded: false);
        };
        scaleCombo.SelectionChanged += (_, _) =>
        {
            if (scaleCombo.SelectedIndex < 0) return;
            var mode = scaleModes[scaleCombo.SelectedIndex];
            customScaleRow.Visibility = mode == PrintScaleMode.Custom ? Visibility.Visible : Visibility.Collapsed;
            currentOptions = currentOptions with { ScaleMode = mode };
            RebuildPreview(resetExcluded: false);
        };
        customScaleBox.TextChanged += (_, _) => SyncRangeAndOptionsFromControls(resetExcluded: false);

        perSheetCombo.SelectionChanged += (_, _) =>
        {
            if (perSheetCombo.SelectedIndex < 0) return;
            var n = PrintSheetLayout.AllowedPagesPerSheet[perSheetCombo.SelectedIndex];
            currentOptions = currentOptions with { PagesPerSheet = n };
            RebuildPreview(resetExcluded: true);
        };
        borderCombo.SelectionChanged += (_, _) =>
        {
            if (borderCombo.SelectedIndex < 0) return;
            currentOptions = currentOptions with { BorderStyle = borderStyles[borderCombo.SelectedIndex] };
            RebuildPreview(resetExcluded: false);
        };
        reverseOrientToggle.Checked += (_, _) =>
        {
            currentOptions = currentOptions with { ReverseOrientation = true };
            RebuildPreview(resetExcluded: false);
        };
        reverseOrientToggle.Unchecked += (_, _) =>
        {
            currentOptions = currentOptions with { ReverseOrientation = false };
            RebuildPreview(resetExcluded: false);
        };
        flipHorizToggle.Checked += (_, _) =>
        {
            currentOptions = currentOptions with { FlipHorizontally = true };
            RebuildPreview(resetExcluded: false);
        };
        flipHorizToggle.Unchecked += (_, _) =>
        {
            currentOptions = currentOptions with { FlipHorizontally = false };
            RebuildPreview(resetExcluded: false);
        };
        collateToggle.Checked += (_, _) =>
        {
            currentOptions = currentOptions with { Collate = true };
            RefreshSummariesAndButtons();
        };
        collateToggle.Unchecked += (_, _) =>
        {
            currentOptions = currentOptions with { Collate = false };
            RefreshSummariesAndButtons();
        };
        parityCombo.SelectionChanged += (_, _) =>
        {
            if (parityCombo.SelectedIndex < 0) return;
            currentOptions = currentOptions with { ParityFilter = parities[parityCombo.SelectedIndex] };
            RebuildPreview(resetExcluded: false);
        };
        orderCombo.SelectionChanged += (_, _) =>
        {
            if (orderCombo.SelectedIndex < 0) return;
            currentOptions = currentOptions with { PageOrder = orders[orderCombo.SelectedIndex] };
            RebuildPreview(resetExcluded: false);
        };

        miSavePdf.Click += (_, _) =>
        {
            var anchor = string.IsNullOrWhiteSpace(defaultAnchor) ? titleSuffix : defaultAnchor;
            var baseName = System.IO.Path.GetFileNameWithoutExtension(anchor);
            if (string.IsNullOrWhiteSpace(baseName)) baseName = "打印输出";
            var outPath = DialogHelpers.PickSavePdf(win, "另存为排版 PDF", baseName + "-打印.pdf");
            if (string.IsNullOrEmpty(outPath)) return;
            try
            {
                PrintSheetLayout.ExportToPdf(pdfBytes, outPath, currentOptions, password, selectedPages, excludedSheets);
                dialogResult = new PrintPreviewResult(currentOptions, new HashSet<int>(excludedSheets), null, false, true, outPath);
                win.DialogResult = true;
                win.Close();
            }
            catch (Exception ex)
            {
                MessageBox.Show(win, $"另存为 PDF 失败：{ex.Message}", "导出错误", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        };

        miSystemDialog.Click += (_, _) =>
        {
            var selectedPrinter = (printers.Count > 0 && printerCombo.SelectedItem is string s) ? s : null;
            dialogResult = new PrintPreviewResult(currentOptions, new HashSet<int>(excludedSheets), selectedPrinter, UseSystemDialog: true, SavedAsPdf: false, SavedPdfPath: null);
            win.DialogResult = true;
            win.Close();
        };

        printBtn.Click += (_, _) =>
        {
            var selectedPrinter = (printers.Count > 0 && printerCombo.SelectedItem is string s) ? s : null;
            dialogResult = new PrintPreviewResult(currentOptions, new HashSet<int>(excludedSheets), selectedPrinter, UseSystemDialog: false, SavedAsPdf: false, SavedPdfPath: null);
            win.DialogResult = true;
            win.Close();
        };

        cancelBtn.Click += (_, _) => win.Close();

        listBox.SizeChanged += (_, _) => ResizePreviewItems();
        win.Loaded += (_, _) => ResizePreviewItems();
        win.Closed += (_, _) => cache.Dispose();

        // 首帧即构建数据（Loaded 后会根据实际尺寸再次适配宽高）
        RebuildPreview(resetExcluded: true);

        win.ShowDialog();
        return dialogResult;
    }

    private static DataTemplate BuildSheetItemTemplate(
        ThemePalette palette,
        PreviewPageCache cache,
        IReadOnlyList<PageDimensionInfo> dims,
        Action<SheetPreviewItem> onToggleInclude)
    {
        var template = new DataTemplate(typeof(SheetPreviewItem));

        var outerStack = new FrameworkElementFactory(typeof(StackPanel));
        outerStack.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);

        // 将阴影放在独立的背景兄弟层，避免 DropShadowEffect 离屏缓存包裹 SheetPreviewSurface
        // （部分 Windows 显卡驱动/缩放比例下包裹 Effect 的子元素异步 InvalidateVisual 会出现空白预览）
        var paperHost = new FrameworkElementFactory(typeof(Grid));
        paperHost.SetBinding(FrameworkElement.WidthProperty, new Binding(nameof(SheetPreviewItem.DisplayWidth)));
        paperHost.SetBinding(FrameworkElement.HeightProperty, new Binding(nameof(SheetPreviewItem.DisplayHeight)));
        var opacityBinding = new Binding(nameof(SheetPreviewItem.IsIncluded))
        {
            Converter = IncludedOpacityConverter.Instance
        };
        paperHost.SetBinding(UIElement.OpacityProperty, opacityBinding);

        var shadowEffect = new DropShadowEffect
        {
            BlurRadius = 14,
            ShadowDepth = 3,
            Opacity = palette.IsDark ? 0.45 : 0.18,
            Color = Colors.Black
        };
        shadowEffect.Freeze();
        var shadowLayer = new FrameworkElementFactory(typeof(Border));
        shadowLayer.SetValue(Border.BackgroundProperty, Brushes.White);
        shadowLayer.SetValue(UIElement.IsHitTestVisibleProperty, false);
        shadowLayer.SetValue(FrameworkElement.EffectProperty, shadowEffect);

        var paperBorderBrush = new SolidColorBrush(Color.FromArgb(40, 0, 0, 0));
        paperBorderBrush.Freeze();
        var paperBorder = new FrameworkElementFactory(typeof(Border));
        paperBorder.SetValue(Border.BackgroundProperty, Brushes.White);
        paperBorder.SetValue(Border.BorderBrushProperty, paperBorderBrush);
        paperBorder.SetValue(Border.BorderThicknessProperty, new Thickness(1));

        var surface = new FrameworkElementFactory(typeof(SheetPreviewSurface));
        surface.SetValue(SheetPreviewSurface.PageCacheProperty, cache);
        surface.SetValue(SheetPreviewSurface.PageDimensionsProperty, dims);
        surface.SetBinding(SheetPreviewSurface.SpecProperty, new Binding(nameof(SheetPreviewItem.Spec)));
        surface.SetBinding(SheetPreviewSurface.OptionsProperty, new Binding(nameof(SheetPreviewItem.Options)));
        surface.SetBinding(SheetPreviewSurface.RenderVersionProperty, new Binding(nameof(SheetPreviewItem.RenderVersion)));
        paperBorder.AppendChild(surface);
        paperHost.AppendChild(shadowLayer);
        paperHost.AppendChild(paperBorder);

        // 页码勾选胶囊放在纸张正下方居中，避免遮挡 N 合 1 底部单元格文字
        var pillBtn = new FrameworkElementFactory(typeof(Button));
        pillBtn.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        pillBtn.SetValue(FrameworkElement.MarginProperty, new Thickness(0, 8, 0, 0));
        pillBtn.SetValue(FrameworkElement.CursorProperty, Cursors.Hand);
        pillBtn.SetValue(Control.TemplateProperty, BuildPillButtonTemplate(palette));
        pillBtn.AddHandler(ButtonBase.ClickEvent, new RoutedEventHandler((sender, _) =>
        {
            if (sender is FrameworkElement fe && fe.DataContext is SheetPreviewItem item)
                onToggleInclude(item);
        }));

        outerStack.AppendChild(paperHost);
        outerStack.AppendChild(pillBtn);
        template.VisualTree = outerStack;
        return template;
    }

    private static ControlTemplate BuildPillButtonTemplate(ThemePalette palette)
    {
        var template = new ControlTemplate(typeof(Button));
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(14));
        border.SetValue(Border.BackgroundProperty, palette.PillBg);
        border.SetValue(Border.BorderBrushProperty, palette.PillBorder);
        border.SetValue(Border.BorderThicknessProperty, new Thickness(1));
        border.SetValue(Border.PaddingProperty, new Thickness(6, 4, 12, 4));
        var pillShadow = new DropShadowEffect
        {
            BlurRadius = 10,
            ShadowDepth = 2,
            Opacity = 0.22,
            Color = Colors.Black
        };
        pillShadow.Freeze();
        border.SetValue(UIElement.EffectProperty, pillShadow);

        var stack = new FrameworkElementFactory(typeof(StackPanel));
        stack.SetValue(StackPanel.OrientationProperty, Orientation.Horizontal);

        var circle = new FrameworkElementFactory(typeof(Border));
        circle.SetValue(FrameworkElement.WidthProperty, 18.0);
        circle.SetValue(FrameworkElement.HeightProperty, 18.0);
        circle.SetValue(Border.CornerRadiusProperty, new CornerRadius(9));
        circle.SetValue(FrameworkElement.MarginProperty, new Thickness(0, 0, 7, 0));
        circle.SetBinding(Border.BackgroundProperty, new Binding(nameof(SheetPreviewItem.IsIncluded))
        {
            Converter = IncludedBadgeBrushConverter.Instance
        });

        var checkText = new FrameworkElementFactory(typeof(TextBlock));
        checkText.SetValue(TextBlock.TextProperty, "✓");
        checkText.SetValue(TextBlock.FontSizeProperty, 11.0);
        checkText.SetValue(TextBlock.FontWeightProperty, FontWeights.Bold);
        checkText.SetValue(TextBlock.ForegroundProperty, Brushes.White);
        checkText.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        checkText.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        checkText.SetBinding(UIElement.VisibilityProperty, new Binding(nameof(SheetPreviewItem.IsIncluded))
        {
            Converter = new BooleanToVisibilityConverter()
        });
        circle.AppendChild(checkText);

        var label = new FrameworkElementFactory(typeof(TextBlock));
        label.SetBinding(TextBlock.TextProperty, new Binding(nameof(SheetPreviewItem.BadgeText)));
        label.SetValue(TextBlock.FontSizeProperty, 12.0);
        label.SetValue(TextBlock.FontWeightProperty, FontWeights.Medium);
        label.SetValue(TextBlock.ForegroundProperty, palette.PillText);
        label.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);

        stack.AppendChild(circle);
        stack.AppendChild(label);
        border.AppendChild(stack);
        template.VisualTree = border;
        return template;
    }

    private sealed class IncludedOpacityConverter : IValueConverter
    {
        public static readonly IncludedOpacityConverter Instance = new();
        public object Convert(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture)
            => value is true ? 1.0 : 0.36;
        public object ConvertBack(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture)
            => throw new NotSupportedException();
    }

    private sealed class IncludedBadgeBrushConverter : IValueConverter
    {
        public static readonly IncludedBadgeBrushConverter Instance = new();
        private static readonly Brush CheckedBrush = Freeze(new SolidColorBrush(Color.FromRgb(10, 132, 255)));
        private static readonly Brush UncheckedBrush = Freeze(new SolidColorBrush(Color.FromRgb(158, 164, 174)));
        private static Brush Freeze(SolidColorBrush b) { b.Freeze(); return b; }
        public object Convert(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture)
            => value is true ? CheckedBrush : UncheckedBrush;
        public object ConvertBack(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture)
            => throw new NotSupportedException();
    }

    private static Border MakeCard(UIElement child, ThemePalette palette)
    {
        return new Border
        {
            Background = palette.CardBg,
            BorderBrush = palette.CardBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(13, 9, 13, 9),
            Margin = new Thickness(0, 0, 0, 9),
            Child = child
        };
    }

    private static (StackPanel Container, TextBlock SummaryLabel) MakeCollapsibleSection(
        string title,
        string initialSummary,
        UIElement content,
        bool expandedByDefault,
        ThemePalette palette)
    {
        var container = new StackPanel { Margin = new Thickness(0, 2, 0, 10) };
        var chevron = new TextBlock
        {
            Text = expandedByDefault ? "⌄" : "›",
            FontSize = 14,
            FontWeight = FontWeights.Bold,
            Foreground = palette.TextPrimary,
            Width = 14,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, -2, 4, 0)
        };
        var titleBlock = new TextBlock
        {
            Text = title,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = palette.TextPrimary,
            VerticalAlignment = VerticalAlignment.Center
        };
        var headerRow = new StackPanel { Orientation = Orientation.Horizontal };
        headerRow.Children.Add(chevron);
        headerRow.Children.Add(titleBlock);

        var summaryLabel = new TextBlock
        {
            Text = initialSummary,
            FontSize = 12,
            Foreground = palette.TextSecondary,
            Margin = new Thickness(18, 2, 0, 0),
            Visibility = expandedByDefault ? Visibility.Collapsed : Visibility.Visible
        };

        var headerStack = new StackPanel();
        headerStack.Children.Add(headerRow);
        headerStack.Children.Add(summaryLabel);

        var headerBtn = new Button
        {
            Content = headerStack,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(2, 4, 2, 6),
            Cursor = Cursors.Hand
        };
        var headerTemplate = new ControlTemplate(typeof(Button));
        headerTemplate.VisualTree = new FrameworkElementFactory(typeof(ContentPresenter));
        headerBtn.Template = headerTemplate;

        var card = MakeCard(content, palette);
        card.Visibility = expandedByDefault ? Visibility.Visible : Visibility.Collapsed;
        card.Margin = new Thickness(0, 2, 0, 2);

        headerBtn.Click += (_, _) =>
        {
            var expand = card.Visibility != Visibility.Visible;
            card.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            chevron.Text = expand ? "⌄" : "›";
            summaryLabel.Visibility = expand ? Visibility.Collapsed : Visibility.Visible;
        };

        container.Children.Add(headerBtn);
        container.Children.Add(card);
        return (container, summaryLabel);
    }

    private static Grid MakeSettingRow(string label, UIElement control, ThemePalette palette)
    {
        var g = new Grid { Margin = new Thickness(0, 3, 0, 3) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var tb = new TextBlock
        {
            Text = label,
            Foreground = palette.TextPrimary,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 12, 0)
        };
        Grid.SetColumn(tb, 0);
        Grid.SetColumn(control, 1);
        if (control is FrameworkElement fe)
        {
            fe.HorizontalAlignment = HorizontalAlignment.Right;
            fe.VerticalAlignment = VerticalAlignment.Center;
        }
        g.Children.Add(tb);
        g.Children.Add(control);
        return g;
    }

    private static Border MakeDivider(ThemePalette palette) => new()
    {
        Height = 1,
        Background = palette.Divider,
        Margin = new Thickness(0, 5, 0, 5)
    };

    private static TextBox MakeCompactTextBox(string initial, double width, ThemePalette palette) => new()
    {
        Text = initial,
        Width = width,
        Height = 26,
        Padding = new Thickness(6, 2, 6, 2),
        VerticalContentAlignment = VerticalAlignment.Center,
        HorizontalContentAlignment = HorizontalAlignment.Center,
        Background = palette.ControlBg,
        Foreground = palette.TextPrimary,
        BorderBrush = palette.ControlBorder,
        BorderThickness = new Thickness(1)
    };

    private static Button MakeStepperButton(string glyph, ThemePalette palette) => new()
    {
        Content = glyph,
        Width = 24,
        Height = 26,
        Padding = new Thickness(0),
        Background = palette.ControlBg,
        Foreground = palette.TextPrimary,
        BorderBrush = palette.ControlBorder,
        BorderThickness = new Thickness(1),
        Cursor = Cursors.Hand
    };

    private static Style BuildSegmentButtonStyle(ThemePalette palette)
    {
        var style = new Style(typeof(RadioButton));
        var template = new ControlTemplate(typeof(RadioButton));
        var bd = new FrameworkElementFactory(typeof(Border), "bd");
        bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(5));
        bd.SetValue(Border.BackgroundProperty, Brushes.Transparent);
        bd.SetValue(Border.BorderBrushProperty, Brushes.Transparent);
        bd.SetValue(Border.BorderThicknessProperty, new Thickness(1));
        bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        cp.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        bd.AppendChild(cp);
        template.VisualTree = bd;

        var checkedTrigger = new Trigger { Property = ToggleButton.IsCheckedProperty, Value = true };
        checkedTrigger.Setters.Add(new Setter(Border.BackgroundProperty, palette.AccentSoft, "bd"));
        checkedTrigger.Setters.Add(new Setter(Border.BorderBrushProperty, palette.Accent, "bd"));
        checkedTrigger.Setters.Add(new Setter(Control.FontWeightProperty, FontWeights.SemiBold));
        template.Triggers.Add(checkedTrigger);

        var hoverTrigger = new MultiTrigger();
        hoverTrigger.Conditions.Add(new Condition(UIElement.IsMouseOverProperty, true));
        hoverTrigger.Conditions.Add(new Condition(ToggleButton.IsCheckedProperty, false));
        hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, palette.ControlHoverBg, "bd"));
        template.Triggers.Add(hoverTrigger);

        style.Setters.Add(new Setter(Control.TemplateProperty, template));
        style.Setters.Add(new Setter(Control.ForegroundProperty, palette.TextPrimary));
        return style;
    }

    private static ToggleButton MakeMacSwitch(ThemePalette palette, bool initialChecked = false)
    {
        var tb = new ToggleButton
        {
            IsChecked = initialChecked,
            Width = 38,
            Height = 22,
            Cursor = Cursors.Hand
        };

        var template = new ControlTemplate(typeof(ToggleButton));
        var track = new FrameworkElementFactory(typeof(Border), "track");
        track.SetValue(Border.CornerRadiusProperty, new CornerRadius(11));
        track.SetValue(Border.BackgroundProperty, palette.SwitchOffTrack);
        track.SetValue(Border.WidthProperty, 38.0);
        track.SetValue(Border.HeightProperty, 22.0);

        var thumb = new FrameworkElementFactory(typeof(Ellipse), "thumb");
        thumb.SetValue(FrameworkElement.WidthProperty, 18.0);
        thumb.SetValue(FrameworkElement.HeightProperty, 18.0);
        thumb.SetValue(Shape.FillProperty, Brushes.White);
        thumb.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left);
        thumb.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        thumb.SetValue(FrameworkElement.MarginProperty, new Thickness(2, 0, 2, 0));
        var thumbShadow = new DropShadowEffect { BlurRadius = 3, ShadowDepth = 1, Opacity = 0.25, Color = Colors.Black };
        thumbShadow.Freeze();
        thumb.SetValue(UIElement.EffectProperty, thumbShadow);

        track.AppendChild(thumb);
        template.VisualTree = track;

        var onTrigger = new Trigger { Property = ToggleButton.IsCheckedProperty, Value = true };
        onTrigger.Setters.Add(new Setter(Border.BackgroundProperty, palette.Accent, "track"));
        onTrigger.Setters.Add(new Setter(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Right, "thumb"));
        template.Triggers.Add(onTrigger);

        tb.Template = template;
        return tb;
    }

    /// <summary>绘制与图三一致的 4 种拼版路径图标（Z / 镜像 Z / N / 镜像 N）。</summary>
    private static UIElement BuildDirectionGlyph(PrintLayoutDirection dir, ThemePalette palette)
    {
        var canvas = new Canvas { Width = 26, Height = 18 };
        var boxBrush = new SolidColorBrush(palette.IsDark ? Color.FromArgb(45, 255, 255, 255) : Color.FromArgb(30, 0, 0, 0));
        var boxBorder = new SolidColorBrush(palette.IsDark ? Color.FromArgb(120, 225, 230, 238) : Color.FromArgb(120, 60, 66, 78));
        boxBrush.Freeze();
        boxBorder.Freeze();

        // 2x2 小页框
        double[] xs = [1, 15];
        double[] ys = [1, 10];
        foreach (var x in xs)
        {
            foreach (var y in ys)
            {
                var r = new Rectangle { Width = 10, Height = 7, RadiusX = 1, RadiusY = 1, Fill = boxBrush, Stroke = boxBorder, StrokeThickness = 0.9 };
                Canvas.SetLeft(r, x);
                Canvas.SetTop(r, y);
                canvas.Children.Add(r);
            }
        }

        // 路径箭头（4 种方向）
        string pathData = dir switch
        {
            PrintLayoutDirection.RightToLeftTopToBottom => "M21,4 L5,4 L21,13 L5,13 M8,10.5 L5,13 L8,15.5",
            PrintLayoutDirection.TopToBottomLeftToRight => "M6,3 L6,15 L20,3 L20,15 M17.5,12.2 L20,15 L22.5,12.2",
            PrintLayoutDirection.TopToBottomRightToLeft => "M20,3 L20,15 L6,3 L6,15 M3.5,12.2 L6,15 L8.5,12.2",
            _ => "M5,4 L21,4 L5,13 L21,13 M18,10.5 L21,13 L18,15.5"
        };
        var arrow = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(pathData),
            Stroke = palette.IconStroke,
            StrokeThickness = 1.45,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round
        };
        canvas.Children.Add(arrow);
        return canvas;
    }
}
