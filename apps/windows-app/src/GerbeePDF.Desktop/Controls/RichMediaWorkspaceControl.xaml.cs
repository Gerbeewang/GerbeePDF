// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Desktop.Ui;

namespace GerbeePDF.Desktop.Controls;

public partial class RichMediaWorkspaceControl : UserControl
{
    private string _activePath = string.Empty;
    private string? _password;
    private IReadOnlyList<PageDimensionInfo> _pageDims = Array.Empty<PageDimensionInfo>();
    private int _pageCount;
    private int _currentPageIndex;
    private double _editorZoom = 0.9;

    private readonly Dictionary<int, List<RichMediaObjectInfo>> _objectsByPage = new();
    private readonly HashSet<int> _modifiedPages = new();
    private readonly Dictionary<int, Grid> _pageCanvases = new();
    private readonly Dictionary<int, FrameworkElement> _pageContainers = new();
    private readonly Dictionary<int, BitmapSource> _pageBackgrounds = new();
    private RichMediaObjectInfo? _selected;
    private RichMediaKind _activeTool = RichMediaKind.Select;
    private CancellationTokenSource? _loadCts;

    private bool _suppressEvents;
    private MediaElement? _inlinePlayer;
    private Grid? _inlinePlayerHost;
    private string? _inlinePlayerObjectId;
    private string? _inlineTempPath;

    // 拖动/缩放状态
    private bool _isDragging;
    private Point _dragStartMouse;
    private double _dragOrigX, _dragOrigY;
    private bool _isResizing;
    private string _resizeHandleKey = "se";
    private double _resizeStartX, _resizeStartY, _resizeStartW, _resizeStartH;

    public event Action<RichMediaPageDraft, bool>? ApplyRequested;
    public event Action? ExitRequested;
    public event Action<bool>? DirtyStateChanged;

    public bool HasUnappliedChanges => _modifiedPages.Count > 0;
    public double EditorZoom => _editorZoom;

    public RichMediaWorkspaceControl()
    {
        InitializeComponent();
        foreach (var a in Enum.GetValues<RichMediaButtonAction>())
        {
            ActionCombo.Items.Add(new ActionItem(a));
        }
        Unloaded += (_, _) => StopInlinePlayer();

    }

    private sealed record ActionItem(RichMediaButtonAction Action)
    {
        public override string ToString() => Action.ActionDisplayName();
    }

    public void LoadDocument(
        string activePath,
        string? password,
        int pageCount,
        IReadOnlyList<PageDimensionInfo> pageDims,
        int currentPageIndex,
        Dictionary<int, List<RichMediaObjectInfo>>? existingDraft,
        HashSet<int>? existingModifiedPages,
        double editorZoom = 0.9)
    {
        _loadCts?.Cancel();
        _loadCts?.Dispose();
        _loadCts = new CancellationTokenSource();
        var ct = _loadCts.Token;

        StopInlinePlayer();
        _activePath = activePath;
        _password = password;
        _pageCount = Math.Max(1, pageCount);
        _pageDims = pageDims.Count > 0 ? pageDims : Enumerable.Range(0, _pageCount).Select(_ => new PageDimensionInfo(595, 842)).ToList();
        _currentPageIndex = Math.Clamp(currentPageIndex, 0, _pageCount - 1);
        _editorZoom = Math.Clamp(editorZoom, 0.5, 4.0);
        _selected = null;
        _activeTool = RichMediaKind.Select;
        _pageBackgrounds.Clear();

        _objectsByPage.Clear();
        _modifiedPages.Clear();
        if (existingDraft != null)
        {
            foreach (var kv in existingDraft) _objectsByPage[kv.Key] = kv.Value.Select(o => o.Clone()).ToList();
        }
        if (existingModifiedPages != null) foreach (var m in existingModifiedPages) _modifiedPages.Add(m);

        BuildPagePlaceholders();
        UpdateToolbarVisuals();
        RefreshInspector();
        UpdateStatusBar();
        Dispatcher.BeginInvoke(() => Focus());

        _ = LoadObjectsAndPagesAsync(ct, existingDraft == null);
    }

    private async Task LoadObjectsAndPagesAsync(CancellationToken ct, bool loadFromDisk)
    {
        var dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
        try
        {
            var path = _activePath;
            var pw = _password;
            var extracted = await Task.Run(() =>
            {
                if (!loadFromDisk) return null;
                try { return PdfRichMediaService.ListObjects(path, pw); }
                catch { return new List<RichMediaObjectInfo>(); }
            }, ct);

            await dispatcher.InvokeAsync(() =>
            {
                if (ct.IsCancellationRequested) return;
                if (extracted != null)
                {
                    _objectsByPage.Clear();
                    foreach (var o in extracted)
                    {
                        if (!_objectsByPage.TryGetValue(o.PageIndex, out var list))
                        {
                            list = new List<RichMediaObjectInfo>();
                            _objectsByPage[o.PageIndex] = list;
                        }
                        list.Add(o);
                    }
                    RebuildAllObjectLayers();
                    UpdateStatusBar();
                }
            });

            // 仅读取一次 PDF 字节并复用单一 PDFium 句柄顺序渲染纯页面底图（renderAnnotations=false），消除 O(N²) 加载
            var totalPages = _pageCount;
            try
            {
                await Task.Run(() =>
                {
                    if (ct.IsCancellationRequested || !File.Exists(path)) return;
                    var pdfBytes = File.ReadAllBytes(path);
                    if (ct.IsCancellationRequested) return;
                    PdfRenderService.RenderPagesSequentially(
                        pdfBytes,
                        totalPages,
                        dpi: 110,
                        maxPixelDimension: 2600,
                        password: pw,
                        renderAnnotations: false,
                        onPageRendered: (pageIdx, bmp) =>
                        {
                            if (ct.IsCancellationRequested) return;
                            _ = dispatcher.InvokeAsync(() =>
                            {
                                if (ct.IsCancellationRequested) return;
                                _pageBackgrounds[pageIdx] = bmp;
                                UpdatePageBackgroundVisual(pageIdx);
                            });
                        },
                        ct: ct);
                }, ct);
            }
            catch (OperationCanceledException) { }
            catch { }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine("RichMedia load error: " + ex);
        }
    }

    public void SnapshotDraftTo(Dictionary<int, List<RichMediaObjectInfo>> target, HashSet<int> modifiedPages, out double zoom)
    {
        target.Clear();
        foreach (var kv in _objectsByPage)
        {
            target[kv.Key] = kv.Value.Select(o => o.Clone()).ToList();
        }
        modifiedPages.Clear();
        foreach (var m in _modifiedPages) modifiedPages.Add(m);
        zoom = _editorZoom;
    }

    public void ApplyCommittedRefresh(string newActivePath, string? password)
    {
        _loadCts?.Cancel();
        _loadCts?.Dispose();
        _loadCts = new CancellationTokenSource();
        var ct = _loadCts.Token;

        StopInlinePlayer();
        _activePath = newActivePath;
        _password = password;
        _modifiedPages.Clear();
        _pageBackgrounds.Clear();
        UpdateStatusBar();
        DirtyStateChanged?.Invoke(false);
        if (IsLoaded && IsVisible) _ = LoadObjectsAndPagesAsync(ct, true);
    }

    public void ResetDraftState()
    {
        StopInlinePlayer();
        _objectsByPage.Clear();
        _modifiedPages.Clear();
        _selected = null;
        _activeTool = RichMediaKind.Select;
        DirtyStateChanged?.Invoke(false);
    }

    public void StopPlayerAndCleanup()
    {
        StopInlinePlayer();
        _loadCts?.Cancel();
    }

    public void StepZoom(double factor)
    {
        _editorZoom = Math.Clamp(_editorZoom * factor, 0.5, 4.0);
        RebuildPageCanvasesVisuals();
        UpdateStatusBar();
    }

    public void ZoomIn() => StepZoom(1.25);

    public void ZoomOut() => StepZoom(1.0 / 1.25);

    public void ResetZoom()
    {
        _editorZoom = 1.0;
        RebuildPageCanvasesVisuals();
        UpdateStatusBar();
    }

    public void ScrollToPage(int pageIndex)
    {
        if (_pageContainers.TryGetValue(pageIndex, out var container))
        {
            _currentPageIndex = pageIndex;
            container.BringIntoView();
        }
    }

    // MARK: - 工具栏切换

    private void OnToolThreeDClick(object sender, RoutedEventArgs e) => SetTool(RichMediaKind.ThreeD);
    private void OnToolButtonClick(object sender, RoutedEventArgs e) => SetTool(RichMediaKind.Button);
    private void OnToolSoundClick(object sender, RoutedEventArgs e) => SetTool(RichMediaKind.Sound);
    private void OnToolVideoClick(object sender, RoutedEventArgs e) => SetTool(RichMediaKind.Video);
    private void OnToolSelectClick(object sender, RoutedEventArgs e) => SetTool(RichMediaKind.Select);

    private void SetTool(RichMediaKind kind)
    {
        _activeTool = kind;
        if (kind != RichMediaKind.Select)
        {
            _selected = null;
            RefreshSelectionVisuals();
            RefreshInspector();
        }
        UpdateToolbarVisuals();
        Focus();
    }

    private void UpdateToolbarVisuals()
    {
        SetToolStyle(BtnToolThreeD, _activeTool == RichMediaKind.ThreeD);
        SetToolStyle(BtnToolButton, _activeTool == RichMediaKind.Button);
        SetToolStyle(BtnToolSound, _activeTool == RichMediaKind.Sound);
        SetToolStyle(BtnToolVideo, _activeTool == RichMediaKind.Video);
        SetToolStyle(BtnToolSelect, _activeTool == RichMediaKind.Select);
        BtnApply.IsEnabled = HasUnappliedChanges;
    }

    private static void SetToolStyle(Button b, bool active)
    {
        b.Background = active ? new SolidColorBrush(Color.FromRgb(0xEF, 0xF6, 0xFF)) : Brushes.Transparent;
        b.BorderBrush = active ? new SolidColorBrush(Color.FromRgb(0xBF, 0xDB, 0xFE)) : Brushes.Transparent;
        b.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
        b.Foreground = active ? new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)) : new SolidColorBrush(Color.FromRgb(0x0F, 0x17, 0x2A));
    }

    private void UpdateStatusBar()
    {
        var dirty = HasUnappliedChanges;
        DirtyDot.Fill = new SolidColorBrush(dirty ? Color.FromRgb(0xEA, 0x58, 0x0C) : Color.FromRgb(0x16, 0xA3, 0x4A));
        StatusText.Text = dirty ? $"{_modifiedPages.Count} 页有未应用的富媒体修改" : "富媒体草稿已与文档同步";
        var total = _objectsByPage.Values.Sum(l => l.Count);
        CountText.Text = $"共 {total} 个富媒体对象";
        ZoomText.Text = $"{(int)Math.Round(_editorZoom * 100)}%";
        BtnApply.IsEnabled = dirty;
    }

    private void MarkPageDirty(int pageIndex)
    {
        _modifiedPages.Add(pageIndex);
        UpdateStatusBar();
        DirtyStateChanged?.Invoke(true);
    }

    // MARK: - 页面画布构建

    private void BuildPagePlaceholders()
    {
        PagesStack.Children.Clear();
        _pageCanvases.Clear();
        _pageContainers.Clear();
        for (int i = 0; i < _pageCount; i++)
        {
            var pageIdx = i;
            var label = new TextBlock
            {
                Text = $"第 {pageIdx + 1} 页",
                FontSize = 11,
                Foreground = new SolidColorBrush(Color.FromRgb(0x64, 0x74, 0x8B)),
                Margin = new Thickness(2, 0, 0, 4)
            };
            var pageCanvas = new Grid();
            pageCanvas.MouseLeftButtonDown += (s, e) => OnPageCanvasBackgroundClick(e, pageIdx);
            var card = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0xC8, 0xCF, 0xD9)),
                BorderThickness = new Thickness(1),
                Child = pageCanvas
            };
            var container = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 18) };
            container.Children.Add(label);
            container.Children.Add(card);
            PagesStack.Children.Add(container);
            _pageCanvases[pageIdx] = pageCanvas;
            _pageContainers[pageIdx] = container;
        }
        RebuildPageCanvasesVisuals();
    }

    private void RebuildPageCanvasesVisuals()
    {
        foreach (var (pIdx, canvas) in _pageCanvases)
        {
            var (w, h) = DisplaySizeOf(pIdx);
            canvas.Width = w * _editorZoom;
            canvas.Height = h * _editorZoom;
            UpdatePageBackgroundVisual(pIdx);
        }
        RebuildAllObjectLayers();
        UpdateStatusBar();
    }

    private void UpdatePageBackgroundVisual(int pageIndex)
    {
        if (!_pageCanvases.TryGetValue(pageIndex, out var canvas)) return;
        if (_pageBackgrounds.TryGetValue(pageIndex, out var bmp))
        {
            // 底图大小与来源同步更新为当前画布大小
            foreach (var child in canvas.Children)
            {
                if (child is Image existingImg && Equals(existingImg.Tag, "RMBackground"))
                {
                    existingImg.Source = bmp;
                    existingImg.Width = canvas.Width; existingImg.Height = canvas.Height;
                    return;
                }
            }
            var img = new Image { Source = bmp, Stretch = Stretch.Fill, Width = canvas.Width, Height = canvas.Height, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Tag = "RMBackground", IsHitTestVisible = false };
            canvas.Children.Insert(0, img);
        }
    }

    private (double W, double H) DisplaySizeOf(int pageIndex)
    {
        if (pageIndex >= 0 && pageIndex < _pageDims.Count)
            return (_pageDims[pageIndex].WidthPt, _pageDims[pageIndex].HeightPt);
        return (595, 842);
    }

    private Canvas BuildOverlayCanvas(int pageIndex)
    {
        StopInlinePlayer();
        var overlay = new Canvas { Width = _pageCanvases[pageIndex].Width, Height = _pageCanvases[pageIndex].Height, Background = Brushes.Transparent, Tag = "RMOverlay" };
        var canvas = _pageCanvases[pageIndex];
        for (int i = canvas.Children.Count - 1; i >= 0; i--)
        {
            if (canvas.Children[i] is Canvas c && Equals(c.Tag, "RMOverlay"))
                canvas.Children.RemoveAt(i);
        }
        canvas.Children.Add(overlay);
        return overlay;
    }

    private void RebuildAllObjectLayers()
    {
        foreach (var (pIdx, _) in _pageCanvases)
        {
            var overlay = BuildOverlayCanvas(pIdx);
            if (_objectsByPage.TryGetValue(pIdx, out var list))
            {
                foreach (var obj in list) AddObjectVisual(overlay, obj, pIdx);
            }
        }
    }

    private Rect FrameInCanvas(Rect ptRect, int pageIndex)
    {
        var (pw, ph) = DisplaySizeOf(pageIndex);
        // ptRect 左下原点 -> Canvas 左上原点
        return new Rect(ptRect.X * _editorZoom, (ph - ptRect.Y - ptRect.Height) * _editorZoom, ptRect.Width * _editorZoom, ptRect.Height * _editorZoom);
    }

    private void AddObjectVisual(Canvas overlay, RichMediaObjectInfo obj, int pageIndex)
    {
        var r = FrameInCanvas(new Rect(obj.X, obj.Y, obj.Width, obj.Height), pageIndex);
        var isSel = ReferenceEquals(_selected, obj) || (_selected != null && _selected.Id == obj.Id);
        if (isSel && _selected != obj) _selected = obj;

        var wrapper = new Grid
        {
            Width = r.Width,
            Height = r.Height,
            Tag = obj.Id
        };
        Canvas.SetLeft(wrapper, r.X);
        Canvas.SetTop(wrapper, r.Y);

        var card = BuildObjectCard(obj);
        wrapper.Children.Add(card);

        if (isSel)
        {
            Panel.SetZIndex(wrapper, 50);
            AddResizeHandles(wrapper, obj, pageIndex, overlay);
        }
        else
        {
            Panel.SetZIndex(wrapper, 10);
        }

        wrapper.MouseLeftButtonDown += (s, e) => OnObjectMouseLeftDown(e, obj, pageIndex, wrapper);
        wrapper.PreviewMouseLeftButtonUp += OnDragRelease;
        wrapper.MouseMove += OnDragMove;
        wrapper.LostMouseCapture += (_, _) => { _isDragging = false; };
        wrapper.MouseRightButtonUp += (s, e) => OnObjectContextMenu(obj, e);
        wrapper.ContextMenu = BuildObjectContextMenu(obj);

        overlay.Children.Add(wrapper);
    }

    private static UIElement BuildObjectCard(RichMediaObjectInfo obj)
    {
        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            {
                var grid = new Grid { ClipToBounds = true };
                grid.Children.Add(new Border
                {
                    Background = new LinearGradientBrush(Color.FromRgb(0x1A, 0x23, 0x3D), Color.FromRgb(0x2E, 0x3C, 0x61), 45),
                    CornerRadius = new CornerRadius(10)
                });
                if (obj.PosterJpeg != null)
                {
                    var bmp = LoadBitmapFromBytes(obj.PosterJpeg);
                    if (bmp != null)
                    {
                        grid.Children.Add(new Image { Source = bmp, Stretch = Stretch.UniformToFill, Opacity = 0.85 });
                    }
                }
                // 居中播放圆钮
                var playRing = new Border
                {
                    Width = 44, Height = 44,
                    CornerRadius = new CornerRadius(22),
                    Background = new SolidColorBrush(Color.FromArgb(230, 0x25, 0x63, 0xEB)),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = "▶", Foreground = Brushes.White, FontSize = 18, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(3, 0, 0, 0) }
                };
                grid.Children.Add(playRing);

                var bottomBar = new Border
                {
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Background = new SolidColorBrush(Color.FromArgb(150, 0, 0, 0)),
                    Padding = new Thickness(8, 4, 8, 4),
                    Child = new TextBlock
                    {
                        Text = string.IsNullOrEmpty(obj.Title) ? Path.GetFileName(obj.FileName) : obj.Title,
                        Foreground = Brushes.White, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis
                    }
                };
                grid.Children.Add(bottomBar);
                return new Border { CornerRadius = new CornerRadius(10), BorderBrush = new SolidColorBrush(Color.FromArgb(90, 255, 255, 255)), BorderThickness = new Thickness(1), Child = grid };
            }

            case RichMediaKind.Sound:
            {
                var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                sp.Children.Add(new Border
                {
                    Width = 36, Height = 36, CornerRadius = new CornerRadius(18),
                    Background = new SolidColorBrush(Color.FromRgb(0xE8, 0xEC, 0xFC)),
                    Margin = new Thickness(8, 0, 8, 0),
                    Child = new TextBlock { Text = "🔊", FontSize = 16, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                });
                sp.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrEmpty(obj.Title) ? (string.IsNullOrEmpty(obj.FileName) ? "音频" : obj.FileName) : obj.Title,
                    Foreground = new SolidColorBrush(Color.FromRgb(0x33, 0x3D, 0x80)), FontWeight = FontWeights.SemiBold, FontSize = 12,
                    TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 140
                });
                return new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = new SolidColorBrush(Color.FromRgb(0xF2, 0xF5, 0xFF)),
                    BorderBrush = new SolidColorBrush(Color.FromRgb(0x8C, 0x9E, 0xFA)),
                    BorderThickness = new Thickness(1),
                    Child = sp
                };
            }

            case RichMediaKind.ThreeD:
            {
                var sp = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
                sp.Children.Add(new TextBlock { Text = "🧊", FontSize = 32, HorizontalAlignment = HorizontalAlignment.Center });
                sp.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrEmpty(obj.Title) ? obj.FileName : obj.Title,
                    FontWeight = FontWeights.SemiBold, FontSize = 11, Foreground = new SolidColorBrush(Color.FromRgb(0x1F, 0x61, 0x38)),
                    TextAlignment = TextAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(4, 6, 4, 0)
                });
                sp.Children.Add(new TextBlock { Text = (obj.ModelFormat ?? "U3D").ToUpperInvariant() + " · 3D 模型", FontSize = 9, Foreground = Brushes.Gray, TextAlignment = TextAlignment.Center });
                return new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = new SolidColorBrush(Color.FromRgb(0xF2, 0xFA, 0xF5)),
                    BorderBrush = new SolidColorBrush(Color.FromRgb(0x33, 0xBF, 0x73)),
                    BorderThickness = new Thickness(1),
                    Child = sp
                };
            }

            case RichMediaKind.Button:
            {
                Color color;
                try
                {
                    color = ColorConverter.ConvertFromString(obj.FillColorHex) is Color c ? c : Color.FromRgb(0x25, 0x63, 0xEB);
                }
                catch
                {
                    color = Color.FromRgb(0x25, 0x63, 0xEB);
                }
                return new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = new SolidColorBrush(color),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(70, 0, 0, 0)),
                    BorderThickness = new Thickness(1),
                    Child = new TextBlock
                    {
                        Text = string.IsNullOrEmpty(obj.Title) ? "按钮" : obj.Title,
                        Foreground = Brushes.White,
                        FontWeight = FontWeights.Bold,
                        FontSize = Math.Clamp(obj.Height * 0.36, 10, 16),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        Margin = new Thickness(6, 0, 6, 0)
                    }
                };
            }

            default:
                return new Border { Background = Brushes.LightGray, Child = new TextBlock { Text = "附件" } };
        }
    }

    private static BitmapImage? LoadBitmapFromBytes(byte[] bytes)
    {
        try
        {
            var bmp = new BitmapImage();
            using var ms = new MemoryStream(bytes);
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = ms;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch { return null; }
    }

    // MARK: - 选中与缩放手柄

    private void AddResizeHandles(Grid wrapper, RichMediaObjectInfo obj, int pageIndex, Canvas overlay)
    {
        var handles = new[] { "nw", "n", "ne", "e", "se", "s", "sw", "w" };
        foreach (var key in handles)
        {
            var h = new Border
            {
                Width = 10, Height = 10,
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)),
                BorderThickness = new Thickness(1.5),
                CornerRadius = new CornerRadius(5),
                Cursor = key switch { "n" or "s" => Cursors.SizeNS, "e" or "w" => Cursors.SizeWE, "nw" or "se" => Cursors.SizeNWSE, _ => Cursors.SizeNESW },
                Tag = key
            };
            var pos = HandleAnchor(key, wrapper.Width, wrapper.Height);
            h.HorizontalAlignment = HorizontalAlignment.Left;
            h.VerticalAlignment = VerticalAlignment.Top;
            h.Margin = new Thickness(pos.X - 5, pos.Y - 5, 0, 0);
            h.MouseLeftButtonDown += (s, e) => OnHandleMouseDown(e, key, obj, pageIndex, h);
            h.MouseMove += (s, e) => OnResizeMove(e, obj, pageIndex, overlay);
            h.PreviewMouseLeftButtonUp += (s, e) => OnResizeUp(e);
            h.LostMouseCapture += (_, _) => { _isResizing = false; };
            wrapper.Children.Add(h);
        }
    }

    private static Point HandleAnchor(string key, double w, double h)
    {
        var x = key.Contains('w') ? 0 : (key.Contains('e') ? w : w / 2);
        var y = key == "n" || key == "nw" || key == "ne" ? 0 : (key == "s" || key == "sw" || key == "se" ? h : h / 2);
        return new Point(x, y);
    }

    private void OnObjectMouseLeftDown(MouseButtonEventArgs e, RichMediaObjectInfo obj, int pageIndex, UIElement wrapper)
    {
        e.Handled = true;
        if (_activeTool != RichMediaKind.Select)
        {
            _activeTool = RichMediaKind.Select;
            UpdateToolbarVisuals();
        }

        var isDouble = e.ClickCount >= 2;
        var wasSelected = _selected != null && _selected.Id == obj.Id;
        _selected = obj;

        if (!wasSelected)
        {
            RefreshSelectionVisuals();
        }
        RefreshInspector();

        if (isDouble && wasSelected)
        {
            _isDragging = false;
            ReleaseMouseCaptureIfAny(e);
            HandleDoubleClick(obj, pageIndex);
            return;
        }

        Focus();

        // 在选区刷新完成后再对当前 live wrapper 捕获鼠标，确保拖动事件不断开
        var canvas = FindOverlayCanvas(pageIndex);
        if (canvas != null)
        {
            var liveWrapper = FindObjectWrapper(canvas, obj.Id) ?? wrapper;
            _dragStartMouse = e.GetPosition(canvas);
            _dragOrigX = obj.X;
            _dragOrigY = obj.Y;
            _isDragging = true;
            liveWrapper.CaptureMouse();
        }
    }


    private static void ReleaseMouseCaptureIfAny(MouseEventArgs e)
    {
        if (Mouse.Captured is UIElement u) u.ReleaseMouseCapture();
    }

    private void OnDragMove(object sender, MouseEventArgs e)
    {
        if (!_isDragging || _selected == null || Mouse.LeftButton != MouseButtonState.Pressed) return;
        var overlay = FindOverlayCanvas(_selected.PageIndex);
        if (overlay == null) return;
        var cur = e.GetPosition(overlay);
        var dxPt = (cur.X - _dragStartMouse.X) / _editorZoom;
        var dyPt = (cur.Y - _dragStartMouse.Y) / _editorZoom;
        var (pw, ph) = DisplaySizeOf(_selected.PageIndex);

        _selected.X = Math.Clamp(_dragOrigX + dxPt, 0, Math.Max(0, pw - _selected.Width));
        _selected.Y = Math.Clamp(_dragOrigY - dyPt, 0, Math.Max(0, ph - _selected.Height));
        PositionObjectWrapper(overlay, _selected);
    }

    private void OnDragRelease(object sender, MouseEventArgs e)
    {
        if (_isDragging)
        {
            _isDragging = false;
            ReleaseMouseCaptureIfAny(e);
            if (_selected != null)
            {
                // 只有位置真正变化才标脏，纯点选不改变 PDF
                var changed = Math.Abs(_selected.X - _dragOrigX) > 0.5 || Math.Abs(_selected.Y - _dragOrigY) > 0.5;
                if (changed) MarkPageDirty(_selected.PageIndex);
            }
        }
    }

    private void OnHandleMouseDown(MouseButtonEventArgs e, string key, RichMediaObjectInfo obj, int pageIndex, UIElement handleEl)
    {
        e.Handled = true;
        _isResizing = true;
        _resizeHandleKey = key;
        _selected = obj;
        _resizeStartX = obj.X; _resizeStartY = obj.Y; _resizeStartW = obj.Width; _resizeStartH = obj.Height;
        if (FindOverlayCanvas(pageIndex) is { } canvas)
        {
            _dragStartMouse = e.GetPosition(canvas);
            handleEl.CaptureMouse();
        }
    }

    private void OnResizeMove(MouseEventArgs e, RichMediaObjectInfo obj, int pageIndex, Canvas overlay)
    {
        if (!_isResizing || !ReferenceEquals(obj, _selected) || Mouse.LeftButton != MouseButtonState.Pressed) return;
        var cur = e.GetPosition(overlay);
        var dxPt = (cur.X - _dragStartMouse.X) / _editorZoom;
        var dyPt = (cur.Y - _dragStartMouse.Y) / _editorZoom; // 画布向下为正
        var (pw, ph) = DisplaySizeOf(pageIndex);

        var minX = _resizeStartX; var maxX = _resizeStartX + _resizeStartW;
        var minY = _resizeStartY; var maxY = _resizeStartY + _resizeStartH;

        if (_resizeHandleKey.Contains('w')) minX = Math.Clamp(_resizeStartX + dxPt, 0, maxX - 20);
        if (_resizeHandleKey.Contains('e')) maxX = Math.Clamp(_resizeStartX + _resizeStartW + dxPt, minX + 20, pw);
        // 上边手柄 (n) 增加 maxY（PDF Y 向上）
        if (_resizeHandleKey == "n" || _resizeHandleKey == "nw" || _resizeHandleKey == "ne")
            maxY = Math.Clamp(_resizeStartY + _resizeStartH - dyPt, minY + 16, ph);
        if (_resizeHandleKey == "s" || _resizeHandleKey == "sw" || _resizeHandleKey == "se")
            minY = Math.Clamp(_resizeStartY - dyPt, 0, maxY - 16);

        obj.X = minX; obj.Y = minY; obj.Width = maxX - minX; obj.Height = maxY - minY;
        PositionObjectWrapper(overlay, obj);
        UpdateInspectorInputsOnly();
    }

    private void OnResizeUp(MouseEventArgs e)
    {
        if (_isResizing)
        {
            _isResizing = false;
            ReleaseMouseCaptureIfAny(e);
            if (_selected != null)
            {
                MarkPageDirty(_selected.PageIndex);
                RefreshSelectionVisuals();
                RefreshInspector();
            }
        }
    }

    private static Grid? FindObjectWrapper(Canvas overlay, string objectId)
    {
        foreach (UIElement el in overlay.Children)
        {
            if (el is Grid g && g.Tag is string id && id == objectId)
                return g;
        }
        return null;
    }

    private void PositionObjectWrapper(Canvas overlay, RichMediaObjectInfo obj)
    {
        var g = FindObjectWrapper(overlay, obj.Id);
        if (g == null) return;
        var r = FrameInCanvas(new Rect(obj.X, obj.Y, obj.Width, obj.Height), obj.PageIndex);
        g.Width = r.Width;
        g.Height = r.Height;
        Canvas.SetLeft(g, r.X);
        Canvas.SetTop(g, r.Y);
        foreach (UIElement child in g.Children)
        {
            if (child is Border h && h.Tag is string handleKey)
            {
                var pos = HandleAnchor(handleKey, g.Width, g.Height);
                h.Margin = new Thickness(pos.X - 5, pos.Y - 5, 0, 0);
            }
        }
    }

    private void RefreshSelectionVisuals()
    {
        foreach (var (pIdx, canvas) in _pageCanvases)
        {
            var list = _objectsByPage.TryGetValue(pIdx, out var l) ? l : new List<RichMediaObjectInfo>();
            var overlay = BuildOverlayCanvas(pIdx);
            foreach (var obj in list) AddObjectVisual(overlay, obj, pIdx);
        }
    }

    private Canvas? FindOverlayCanvas(int pageIndex)
    {
        if (!_pageCanvases.TryGetValue(pageIndex, out var canvas)) return null;
        for (int i = 0; i < canvas.Children.Count; i++)
        {
            if (canvas.Children[i] is Canvas c && Equals(c.Tag, "RMOverlay")) return c;
        }
        return null;
    }

    // MARK: - 点击画布空白放置新对象

    private void OnPageCanvasBackgroundClick(MouseButtonEventArgs e, int pageIndex)
    {
        Focus();
        var overlay = FindOverlayCanvas(pageIndex);
        if (overlay == null) return;
        var pos = e.GetPosition(overlay);
        var (pw, ph) = DisplaySizeOf(pageIndex);
        var pdfX = pos.X / _editorZoom;
        var pdfY = ph - (pos.Y / _editorZoom);

        if (_activeTool == RichMediaKind.Select)
        {
            _selected = null;
            RefreshSelectionVisuals();
            RefreshInspector();
            return;
        }

        var tool = _activeTool;
        _activeTool = RichMediaKind.Select;
        UpdateToolbarVisuals();

        switch (tool)
        {
            case RichMediaKind.Button:
            {
                var hasMedia = _objectsByPage.Values.Any(list => list.Any(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound));
                var firstMedia = _objectsByPage.Values.SelectMany(x => x).FirstOrDefault(o => (o.Kind is RichMediaKind.Video or RichMediaKind.Sound) && o.PageIndex == pageIndex)
                    ?? _objectsByPage.Values.SelectMany(x => x).FirstOrDefault(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound);
                var newBtn = new RichMediaObjectInfo
                {
                    Id = "btn-" + Guid.NewGuid().ToString("N")[..8],
                    Kind = RichMediaKind.Button,
                    PageIndex = pageIndex,
                    X = Math.Clamp(pdfX - 70, 0, Math.Max(0, pw - 140)),
                    Y = Math.Clamp(pdfY - 20, 0, Math.Max(0, ph - 40)),
                    Width = 140, Height = 40,
                    Title = hasMedia ? "播放媒体" : "按钮",
                    ButtonAction = hasMedia ? RichMediaButtonAction.PlayMedia : RichMediaButtonAction.OpenUrl,
                    TargetMediaId = firstMedia?.Id,
                    TargetUrl = "https://example.com"
                };
                if (!_objectsByPage.TryGetValue(pageIndex, out var pageList))
                {
                    pageList = new List<RichMediaObjectInfo>();
                    _objectsByPage[pageIndex] = pageList;
                }
                pageList.Add(newBtn);
                _selected = newBtn;
                MarkPageDirty(pageIndex);
                RefreshSelectionVisuals();
                RefreshInspector();

                if (RichMediaDialogs.ShowButtonEditor(Window.GetWindow(this), newBtn, _objectsByPage.Values.SelectMany(x => x).ToList(), _pageCount, out var edited))
                {
                    pageList.RemoveAll(x => x.Id == edited.Id);
                    pageList.Add(edited);
                    _selected = edited;
                    MarkPageDirty(pageIndex);
                    RefreshSelectionVisuals();
                    RefreshInspector();
                }
                break;
            }

            case RichMediaKind.Video:
            case RichMediaKind.Sound:
            case RichMediaKind.ThreeD:
            {
                AddMediaFromDialog(tool, pageIndex, pdfX, pdfY);
                break;
            }
        }
    }

    private void AddMediaFromDialog(RichMediaKind kind, int pageIndex, double pdfX, double pdfY)
    {
        var owner = Window.GetWindow(this);
        var (path, error) = RichMediaDialogs.PickMediaFile(owner, kind);
        if (error != null) { BannerText.Text = error; return; }
        if (string.IsNullOrEmpty(path)) { return; }

        var fi = new FileInfo(path);
        if (fi.Length > PdfRichMediaService.MaxEmbeddedFileBytes)
        {
            BannerText.Text = $"文件过大（{fi.Length / 1024.0 / 1024.0:F1} MB），单文件上限 512 MB。";
            return;
        }

        var (pw, ph) = DisplaySizeOf(pageIndex);
        double w = kind switch { RichMediaKind.ThreeD => 220, RichMediaKind.Sound => 200, _ => 300 };
        double h = kind switch { RichMediaKind.ThreeD => 200, RichMediaKind.Sound => 60, _ => 190 };
        byte[]? poster = null;
        if (kind == RichMediaKind.Video)
        {
            poster = TryCaptureVideoPoster(path);
            // 若提取到宽高比可用，微调高度
            if (poster != null)
            {
                var bmp = LoadBitmapFromBytes(poster);
                if (bmp != null && bmp.PixelWidth > 0)
                {
                    var ratio = bmp.PixelHeight / (double)bmp.PixelWidth;
                    h = Math.Clamp(w * ratio, 90, 260);
                }
            }
        }

        var obj = new RichMediaObjectInfo
        {
            Id = kind.ToString().ToLowerInvariant() + "-" + Guid.NewGuid().ToString("N")[..8],
            Kind = kind,
            PageIndex = pageIndex,
            X = Math.Clamp(pdfX - w / 2, 0, Math.Max(0, pw - w)),
            Y = Math.Clamp(pdfY - h / 2, 0, Math.Max(0, ph - h)),
            Width = Math.Min(w, pw),
            Height = Math.Min(h, ph),
            Title = Path.GetFileNameWithoutExtension(path),
            FileName = Path.GetFileName(path),
            MimeType = PdfRichMediaService.MimeTypeFor(path, kind),
            FileSize = fi.Length,
            ModelFormat = kind == RichMediaKind.ThreeD ? Path.GetExtension(path).TrimStart('.').ToLowerInvariant() : null,
            SourceFilePath = path,
            PosterJpeg = poster
        };

        if (!_objectsByPage.ContainsKey(pageIndex)) _objectsByPage[pageIndex] = new List<RichMediaObjectInfo>();
        _objectsByPage[pageIndex].Add(obj);
        _selected = obj;
        MarkPageDirty(pageIndex);
        RefreshSelectionVisuals();
        RefreshInspector();
        BannerText.Text = $"已添加{kind.DisplayName()}到第 {pageIndex + 1} 页草稿，点「应用修改」或 Ctrl+S 写入 PDF";
    }

    private static byte[]? TryCaptureVideoPoster(string path)
    {
        try
        {
            // Windows 原生 Shell 缩略图提取（避免额外第三方包），失败返回 null（使用蓝色播放外观）
            var shellThumb = ShellThumbnailHelper.TryGetThumbnailJpeg(path, 640);
            return shellThumb;
        }
        catch { return null; }
    }

    // MARK: - 双击与右键菜单

    private void HandleDoubleClick(RichMediaObjectInfo obj, int pageIndex)
    {
        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            case RichMediaKind.Sound:
                PlayInline(obj);
                break;
            case RichMediaKind.Button:
                EditButtonDialog(obj);
                break;
            case RichMediaKind.ThreeD:
                RichMediaDialogs.ShowModelPreview(Window.GetWindow(this), obj, ResolvePlayableFile(obj));
                break;
        }
    }

    private string? ResolvePlayableFile(RichMediaObjectInfo obj)
    {
        try { return PdfRichMediaService.MaterializePlayableFile(obj, _activePath, _password); }
        catch (Exception ex)
        {
            MessageBox.Show(Window.GetWindow(this), ex.Message, "富媒体", MessageBoxButton.OK, MessageBoxImage.Information);
            return null;
        }
    }

    private void EditButtonDialog(RichMediaObjectInfo obj)
    {
        if (RichMediaDialogs.ShowButtonEditor(Window.GetWindow(this), obj, _objectsByPage.Values.SelectMany(x => x).ToList(), _pageCount, out var edited))
        {
            ReplaceDraftObject(edited);
            if (!string.IsNullOrEmpty(edited.SourceFilePath)) { }
            MarkPageDirty(edited.PageIndex);
            RefreshSelectionVisuals();
            RefreshInspector();
        }
    }

    private void ReplaceDraftObject(RichMediaObjectInfo updated)
    {
        foreach (var kv in _objectsByPage)
        {
            var idx = kv.Value.FindIndex(o => o.Id == updated.Id);
            if (idx >= 0)
            {
                var clone = updated.Clone();
                if (kv.Key != updated.PageIndex)
                {
                    kv.Value.RemoveAt(idx);
                    if (!_objectsByPage.TryGetValue(updated.PageIndex, out var destList))
                    {
                        destList = new List<RichMediaObjectInfo>();
                        _objectsByPage[updated.PageIndex] = destList;
                    }
                    destList.Add(clone);
                    MarkPageDirty(updated.PageIndex);
                }
                else
                {
                    kv.Value[idx] = clone;
                }
                _selected = clone;
                MarkPageDirty(kv.Key);
                return;
            }
        }
    }

    private ContextMenu BuildObjectContextMenu(RichMediaObjectInfo obj)
    {
        var menu = new ContextMenu();
        if (obj.Kind is RichMediaKind.Video or RichMediaKind.Sound)
        {
            var playItem = new MenuItem { Header = "原地播放预览" };
            playItem.Click += (_, _) => PlayInline(obj);
            menu.Items.Add(playItem);
        }
        if (obj.Kind == RichMediaKind.ThreeD)
        {
            var viewItem = new MenuItem { Header = "查看 / 提取 3D 模型" };
            viewItem.Click += (_, _) => RichMediaDialogs.ShowModelPreview(Window.GetWindow(this), obj, ResolvePlayableFile(obj));
            menu.Items.Add(viewItem);
        }
        var editItem = new MenuItem { Header = "编辑属性…" };
        editItem.Click += (_, _) =>
        {
            if (obj.Kind == RichMediaKind.Button) EditButtonDialog(obj);
            else RichMediaDialogs.EditMediaObject(Window.GetWindow(this), obj, _pageCount, updated =>
            {
                ReplaceDraftObject(updated);
                RefreshSelectionVisuals();
                RefreshInspector();
            });
        };
        menu.Items.Add(editItem);

        var centerItem = new MenuItem { Header = "移至本页中央" };
        centerItem.Click += (_, _) =>
        {
            var (pw, ph) = DisplaySizeOf(obj.PageIndex);
            obj.X = Math.Max(0, (pw - obj.Width) / 2);
            obj.Y = Math.Max(0, (ph - obj.Height) / 2);
            MarkPageDirty(obj.PageIndex);
            RefreshSelectionVisuals();
        };
        menu.Items.Add(centerItem);

        menu.Items.Add(new Separator());
        var delItem = new MenuItem { Header = "删除此富媒体对象" };
        delItem.Click += (_, _) => DeleteObject(obj);
        menu.Items.Add(delItem);
        return menu;
    }

    private void OnObjectContextMenu(RichMediaObjectInfo obj, MouseButtonEventArgs e)
    {
        _selected = obj;
        RefreshSelectionVisuals();
        RefreshInspector();
    }

    private void DeleteObject(RichMediaObjectInfo obj)
    {
        if (!_objectsByPage.TryGetValue(obj.PageIndex, out var list)) return;
        if (_inlinePlayerObjectId == obj.Id) StopInlinePlayer();
        list.RemoveAll(o => o.Id == obj.Id);
        if (_selected?.Id == obj.Id) _selected = null;
        MarkPageDirty(obj.PageIndex);
        RefreshSelectionVisuals();
        RefreshInspector();
        BannerText.Text = "已移除对象（点「应用修改」或 Ctrl+S 生效）";
    }

    // MARK: - 原位 MediaElement 播放

    private void PlayInline(RichMediaObjectInfo obj)
    {
        var mediaPath = ResolvePlayableFile(obj);
        if (mediaPath == null) return;
        StopInlinePlayer();

        var overlay = FindOverlayCanvas(obj.PageIndex);
        if (overlay == null)
        {
            PdfRichMediaService.CleanupPlaybackTempFile(mediaPath);
            return;
        }
        var r = FrameInCanvas(new Rect(obj.X, obj.Y, obj.Width, obj.Height), obj.PageIndex);

        if (obj.Kind == RichMediaKind.Sound)
        {
            r.Width = Math.Max(r.Width, 220);
            r.Height = Math.Max(r.Height, 70);
        }
        else
        {
            r.Width = Math.Max(r.Width, 280);
            r.Height = Math.Max(r.Height, 180);
        }

        var playerW = Math.Min(r.Width, Math.Max(80, overlay.Width));
        var playerH = Math.Min(r.Height, Math.Max(60, overlay.Height));
        var left = Math.Clamp(r.X, 0, Math.Max(0, overlay.Width - playerW));
        var top = Math.Clamp(r.Y, 0, Math.Max(0, overlay.Height - playerH));

        var host = new Grid
        {
            Width = playerW,
            Height = playerH,
            Background = Brushes.Black
        };
        host.MouseLeftButtonDown += (_, e) => e.Handled = true;
        Panel.SetZIndex(host, 90);
        Canvas.SetLeft(host, left);
        Canvas.SetTop(host, top);

        var media = new MediaElement
        {
            LoadedBehavior = MediaState.Manual,
            UnloadedBehavior = MediaState.Close,
            Stretch = Stretch.Uniform
        };
        media.MediaFailed += (_, e) =>
        {
            var msg = e.ErrorException?.Message ?? "当前系统不支持此媒体格式的解码";
            BannerText.Text = $"内嵌预览失败：{msg}";
            StopInlinePlayer();
            MessageBox.Show(Window.GetWindow(this), $"内嵌预览播放失败：\n{msg}\n\n退出富媒体模式后，可在阅读视图点击播放并使用「外部播放器打开」。", "富媒体预览", MessageBoxButton.OK, MessageBoxImage.Warning);
        };
        media.Source = new Uri(mediaPath, UriKind.Absolute);
        host.Children.Add(media);

        var closeBtn = new Button
        {
            Content = "✕",
            Width = 24, Height = 24,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 4, 4, 0),
            Background = new SolidColorBrush(Color.FromArgb(160, 0, 0, 0)),
            Foreground = Brushes.White,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand
        };
        closeBtn.Click += (_, _) => StopInlinePlayer();
        host.Children.Add(closeBtn);

        overlay.Children.Add(host);
        _inlinePlayer = media;
        _inlinePlayerHost = host;
        _inlinePlayerObjectId = obj.Id;
        _inlineTempPath = mediaPath;
        media.Play();
    }

    private void StopInlinePlayer()
    {
        if (_inlinePlayer != null)
        {
            try { _inlinePlayer.Stop(); _inlinePlayer.Close(); _inlinePlayer.Source = null; } catch { }
            _inlinePlayer = null;
        }
        if (_inlinePlayerHost != null && _inlinePlayerHost.Parent is Panel p)
        {
            p.Children.Remove(_inlinePlayerHost);
        }
        _inlinePlayerHost = null;
        _inlinePlayerObjectId = null;
        var tmp = _inlineTempPath;
        _inlineTempPath = null;
        PdfRichMediaService.CleanupPlaybackTempFile(tmp);
    }

    // MARK: - Inspector 与键盘快捷键

    private void RefreshInspector()
    {
        if (_selected == null)
        {
            InspectorPanel.Visibility = Visibility.Collapsed;
            EmptyHintPanel.Visibility = Visibility.Visible;
            HintText.Text = _activeTool == RichMediaKind.Select
                ? "提示：点击页面上的视频/音频/3D/按钮选中对象后可拖动或缩放；双击按钮可配置动作，双击媒体可原地播放。"
                : $"已选择「{_activeTool.ToolbarTitle()}」：在下方页面空白处点击即可放置（按 Esc 切回「选择对象」）。";
            return;
        }

        EmptyHintPanel.Visibility = Visibility.Collapsed;
        InspectorPanel.Visibility = Visibility.Visible;
        _suppressEvents = true;
        SelectedKindBadge.Text = _selected.Kind.DisplayName();
        TitleInput.Text = _selected.Title;
        ActionLabel.Visibility = _selected.Kind == RichMediaKind.Button ? Visibility.Visible : Visibility.Collapsed;
        ActionCombo.Visibility = _selected.Kind == RichMediaKind.Button ? Visibility.Visible : Visibility.Collapsed;
        foreach (var item in ActionCombo.Items)
        {
            if (item is ActionItem ai && ai.Action == _selected.ButtonAction) ActionCombo.SelectedItem = item;
        }
        WidthInput.Text = ((int)Math.Round(_selected.Width)).ToString(CultureInfo.InvariantCulture);
        HeightInput.Text = ((int)Math.Round(_selected.Height)).ToString(CultureInfo.InvariantCulture);
        BtnPlayPreview.Visibility = _selected.Kind is RichMediaKind.Video or RichMediaKind.Sound ? Visibility.Visible : Visibility.Collapsed;
        BtnViewModel.Visibility = _selected.Kind == RichMediaKind.ThreeD ? Visibility.Visible : Visibility.Collapsed;
        _suppressEvents = false;
    }

    private void UpdateInspectorInputsOnly()
    {
        if (_selected == null) return;
        _suppressEvents = true;
        WidthInput.Text = ((int)Math.Round(_selected.Width)).ToString(CultureInfo.InvariantCulture);
        HeightInput.Text = ((int)Math.Round(_selected.Height)).ToString(CultureInfo.InvariantCulture);
        _suppressEvents = false;
    }

    private void OnTitleInputChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        _selected.Title = TitleInput.Text;
        MarkPageDirty(_selected.PageIndex);
        RefreshSelectionVisuals();
    }

    private void OnTitleInputKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) { OnTitleInputChanged(sender, e); e.Handled = true; }
    }

    private void OnActionComboChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        if (ActionCombo.SelectedItem is ActionItem ai)
        {
            _selected.ButtonAction = ai.Action;
            if (ai.Action == RichMediaButtonAction.PlayMedia && string.IsNullOrEmpty(_selected.TargetMediaId))
            {
                _selected.TargetMediaId = _objectsByPage.Values.SelectMany(x => x).FirstOrDefault(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound)?.Id;
            }
            MarkPageDirty(_selected.PageIndex);
            if (ai.Action is RichMediaButtonAction.OpenUrl or RichMediaButtonAction.GoToPage)
            {
                EditButtonDialog(_selected);
            }
        }
    }

    private void OnSizeInputChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        if (double.TryParse(WidthInput.Text, out var w) && w >= 20) _selected.Width = Math.Min(2000, w);
        if (double.TryParse(HeightInput.Text, out var h) && h >= 16) _selected.Height = Math.Min(2000, h);
        var overlay = FindOverlayCanvas(_selected.PageIndex);
        if (overlay != null) PositionObjectWrapper(overlay, _selected);
        MarkPageDirty(_selected.PageIndex);
        RefreshSelectionVisuals();
    }

    private void OnEditSelectedClick(object sender, RoutedEventArgs e)
    {
        if (_selected == null) return;
        if (_selected.Kind == RichMediaKind.Button) EditButtonDialog(_selected);
        else RichMediaDialogs.EditMediaObject(Window.GetWindow(this), _selected, _pageCount, updated =>
        {
            ReplaceDraftObject(updated);
            RefreshSelectionVisuals();
            RefreshInspector();
        });
    }

    private void OnPlayPreviewClick(object sender, RoutedEventArgs e)
    {
        if (_selected != null) PlayInline(_selected);
    }

    private void OnViewModelClick(object sender, RoutedEventArgs e)
    {
        if (_selected != null) RichMediaDialogs.ShowModelPreview(Window.GetWindow(this), _selected, ResolvePlayableFile(_selected));
    }

    private void OnDeleteSelectedClick(object sender, RoutedEventArgs e)
    {
        if (_selected != null) DeleteObject(_selected);
    }

    private void OnControlPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var inInput = Keyboard.FocusedElement is TextBoxBase or ComboBox;
        if (e.Key == Key.Escape)
        {
            StopInlinePlayer();
            _activeTool = RichMediaKind.Select;
            _selected = null;
            UpdateToolbarVisuals();
            RefreshSelectionVisuals();
            RefreshInspector();
            e.Handled = true;
        }
        else if (!inInput && (e.Key == Key.Delete || e.Key == Key.Back) && _selected != null)
        {
            DeleteObject(_selected);
            e.Handled = true;
        }
    }

    private void OnZoomInClick(object sender, RoutedEventArgs e) => StepZoom(1.25);
    private void OnZoomOutClick(object sender, RoutedEventArgs e) => StepZoom(1.0 / 1.25);

    private void OnApplyClick(object sender, RoutedEventArgs e)
    {
        if (!HasUnappliedChanges) return;
        StopInlinePlayer();
        var draft = BuildDraftForApply();
        ApplyRequested?.Invoke(draft, false);
    }

    public RichMediaPageDraft BuildDraftForApply()
    {
        var allPages = new Dictionary<int, List<RichMediaObjectInfo>>();
        foreach (var kv in _objectsByPage) allPages[kv.Key] = kv.Value.Select(o => o.Clone()).ToList();
        return new RichMediaPageDraft { ObjectsByPage = allPages, ModifiedPageIndices = new HashSet<int>(_modifiedPages) };
    }

    public bool ConfirmDiscardIfDirty()
    {
        if (!HasUnappliedChanges) return true;
        var r = MessageBox.Show(Window.GetWindow(this), "当前有未应用的富媒体修改，确定放弃并退出吗？\n（若想保留请点击取消，然后点击「应用修改」）", "退出富媒体", MessageBoxButton.YesNo, MessageBoxImage.Question);
        return r == MessageBoxResult.Yes;
    }

    public void ApplyToAllBeforeSave()
    {
        if (!HasUnappliedChanges) return;
        OnApplyClick(this, new RoutedEventArgs());
    }

    private void OnExitClick(object sender, RoutedEventArgs e)
    {
        StopInlinePlayer();
        if (HasUnappliedChanges)
        {
            // 先异步应用，仅在写入成功后由主窗口退出富媒体模式，避免竞态与丢修改
            var draft = BuildDraftForApply();
            ApplyRequested?.Invoke(draft, true);
            return;
        }
        ExitRequested?.Invoke();
    }
}
