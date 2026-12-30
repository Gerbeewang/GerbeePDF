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
    private readonly Dictionary<string, BitmapImage> _fallbackPosters = new(StringComparer.Ordinal);
    private readonly HashSet<string> _fallbackPosterRequested = new(StringComparer.Ordinal);

    private RichMediaObjectInfo? _selected;
    private RichMediaKind _activeTool = RichMediaKind.Select;
    private CancellationTokenSource? _loadCts;

    private bool _suppressEvents;
    private bool _lockAspectRatio = true;

    private InlineRichMediaPlayerControl? _inlinePlayer;
    private Border? _inlinePlayerHost;
    private string? _inlinePlayerObjectId;
    private RichMediaObjectInfo? _inlinePlayerObj;

    // 拖动/缩放状态（不重建 Canvas，原地更新选择框与手柄，首下即拖不丢鼠标捕获！）
    private bool _isDragging;
    private Point _dragStartMouse;
    private double _dragOrigX, _dragOrigY;
    private bool _isResizing;
    private string _resizeHandleKey = "se";
    private double _resizeStartX, _resizeStartY, _resizeStartW, _resizeStartH;
    private Border? _transformHud;
    private TextBlock? _transformHudText;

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
        _fallbackPosters.Clear();
        _fallbackPosterRequested.Clear();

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
                catch (Exception ex)
                {
                    PdfRichMediaService.LogDiagnostic($"Workspace ListObjects failed for {path}: {ex}");
                    return new List<RichMediaObjectInfo>();
                }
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
                ScheduleMissingFallbackPosters(ct);
            });

            // 流式渲染纯页面矢量底图（renderAnnotations=false，不把整份多 GB PDF 读入内存）
            var totalPages = _pageCount;
            try
            {
                await Task.Run(() =>
                {
                    if (ct.IsCancellationRequested || !File.Exists(path)) return;
                    PdfRenderService.RenderPagesSequentiallyFromFile(
                        path,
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
            catch (Exception ex)
            {
                PdfRichMediaService.LogDiagnostic($"Workspace RenderPagesSequentiallyFromFile failed: {ex.Message}");
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            PdfRichMediaService.LogDiagnostic($"RichMedia load error: {ex}");
        }
    }

    private void ScheduleMissingFallbackPosters(CancellationToken ct)
    {
        var path = _activePath;
        var pw = _password;
        var dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
        foreach (var obj in _objectsByPage.Values.SelectMany(x => x))
        {
            if (obj.Kind != RichMediaKind.Video || obj.PosterJpeg != null) continue;
            if (!_fallbackPosterRequested.Add(obj.Id)) continue;
            var captured = obj.Clone();
            _ = Task.Run(() =>
            {
                if (ct.IsCancellationRequested) return;
                try
                {
                    var mediaPath = !string.IsNullOrEmpty(captured.SourceFilePath) && File.Exists(captured.SourceFilePath)
                        ? captured.SourceFilePath!
                        : PdfRichMediaService.MaterializePlayableFile(captured, path, pw);
                    var jpg = VideoPosterHelper.TryExtractDefaultPosterJpeg(mediaPath, 640);
                    var bmp = VideoPosterHelper.LoadBitmapFromBytes(jpg);
                    if (bmp == null || ct.IsCancellationRequested) return;
                    _ = dispatcher.InvokeAsync(() =>
                    {
                        if (ct.IsCancellationRequested) return;
                        _fallbackPosters[captured.Id] = bmp;
                        UpdateObjectCardVisualInPlace(captured.PageIndex, captured.Id);
                    });
                }
                catch { }
            }, ct);
        }
    }

    public void SnapshotDraftTo(Dictionary<int, List<RichMediaObjectInfo>> target, HashSet<int> modifiedPages, out double zoom)
    {
        target.Clear();
        foreach (var kv in _objectsByPage)
            target[kv.Key] = kv.Value.Select(o => o.Clone()).ToList();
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
        _fallbackPosters.Clear();
        _fallbackPosterRequested.Clear();
        UpdateStatusBar();
        DirtyStateChanged?.Invoke(false);
        if (IsLoaded && IsVisible) _ = LoadObjectsAndPagesAsync(ct, true);
    }

    public void ResetDraftState()
    {
        StopInlinePlayer();
        _objectsByPage.Clear();
        _modifiedPages.Clear();
        _fallbackPosters.Clear();
        _fallbackPosterRequested.Clear();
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
            UpdateAllSelectionVisualsInPlace();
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
            var pageCanvas = new Grid { ClipToBounds = false };
            pageCanvas.MouseLeftButtonDown += (s, e) => OnPageCanvasBackgroundClick(e, pageIdx);
            var card = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0xC8, 0xCF, 0xD9)),
                BorderThickness = new Thickness(1),
                ClipToBounds = false,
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
        RepositionInlinePlayerIfAny();
        UpdateStatusBar();
    }

    private void UpdatePageBackgroundVisual(int pageIndex)
    {
        if (!_pageCanvases.TryGetValue(pageIndex, out var canvas)) return;
        if (_pageBackgrounds.TryGetValue(pageIndex, out var bmp))
        {
            foreach (var child in canvas.Children)
            {
                if (child is Image existingImg && Equals(existingImg.Tag, "RMBackground"))
                {
                    existingImg.Source = bmp;
                    existingImg.Width = canvas.Width;
                    existingImg.Height = canvas.Height;
                    return;
                }
            }
            var img = new Image
            {
                Source = bmp,
                Stretch = Stretch.Fill,
                Width = canvas.Width,
                Height = canvas.Height,
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top,
                Tag = "RMBackground",
                IsHitTestVisible = false
            };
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
        var canvas = _pageCanvases[pageIndex];
        for (int i = canvas.Children.Count - 1; i >= 0; i--)
        {
            if (canvas.Children[i] is Canvas c && Equals(c.Tag, "RMOverlay"))
                canvas.Children.RemoveAt(i);
        }
        var overlay = new Canvas
        {
            Width = canvas.Width,
            Height = canvas.Height,
            Background = Brushes.Transparent,
            ClipToBounds = false,
            Tag = "RMOverlay"
        };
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
            // 若当前正在预览播放的对象属于此页，把活着的播放器重新挂载进去（不停止/不回封面！）
            if (_inlinePlayerHost != null && _inlinePlayerObj?.PageIndex == pIdx)
            {
                if (_inlinePlayerHost.Parent is Panel oldP) oldP.Children.Remove(_inlinePlayerHost);
                overlay.Children.Add(_inlinePlayerHost);
                RepositionInlinePlayerIfAny();
            }
        }
    }

    private Rect FrameInCanvas(Rect ptRect, int pageIndex)
    {
        var (_, ph) = DisplaySizeOf(pageIndex);
        return new Rect(ptRect.X * _editorZoom, (ph - ptRect.Y - ptRect.Height) * _editorZoom, ptRect.Width * _editorZoom, ptRect.Height * _editorZoom);
    }

    private void AddObjectVisual(Canvas overlay, RichMediaObjectInfo obj, int pageIndex)
    {
        var r = FrameInCanvas(new Rect(obj.X, obj.Y, obj.Width, obj.Height), pageIndex);
        var isSel = _selected != null && _selected.Id == obj.Id;
        if (isSel && !ReferenceEquals(_selected, obj)) _selected = obj;

        var wrapper = new Grid
        {
            Width = r.Width,
            Height = r.Height,
            ClipToBounds = false,
            Cursor = Cursors.SizeAll,
            Tag = obj.Id
        };
        Canvas.SetLeft(wrapper, r.X);
        Canvas.SetTop(wrapper, r.Y);

        var card = BuildObjectCard(obj);
        if (card is FrameworkElement cardFe) cardFe.Tag = "RMCard";
        wrapper.Children.Add(card);

        var selBorder = new Border
        {
            BorderBrush = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)),
            BorderThickness = new Thickness(2),
            CornerRadius = new CornerRadius(obj.Kind == RichMediaKind.Button ? 8 : 10),
            IsHitTestVisible = false,
            Visibility = isSel ? Visibility.Visible : Visibility.Collapsed,
            Tag = "RMSelectionBorder"
        };
        wrapper.Children.Add(selBorder);
        Panel.SetZIndex(wrapper, isSel ? 50 : 10);

        AddResizeHandles(wrapper, obj, pageIndex, overlay, isSel);

        wrapper.MouseLeftButtonDown += (s, e) => OnObjectMouseLeftDown(e, obj, pageIndex, wrapper);
        wrapper.MouseMove += OnDragMove;
        wrapper.PreviewMouseLeftButtonUp += OnDragRelease;
        wrapper.LostMouseCapture += (_, _) =>
        {
            _isDragging = false;
            HideTransformHud();
        };
        wrapper.MouseRightButtonUp += (s, e) => OnObjectContextMenu(obj, e);
        wrapper.ContextMenu = BuildObjectContextMenu(obj);

        overlay.Children.Add(wrapper);
    }

    private void UpdateObjectCardVisualInPlace(int pageIndex, string objectId)
    {
        var overlay = FindOverlayCanvas(pageIndex);
        if (overlay == null) return;
        var wrapper = FindObjectWrapper(overlay, objectId);
        if (wrapper == null) return;
        var obj = _objectsByPage.GetValueOrDefault(pageIndex)?.FirstOrDefault(o => o.Id == objectId);
        if (obj == null) return;

        for (int i = wrapper.Children.Count - 1; i >= 0; i--)
        {
            if (wrapper.Children[i] is FrameworkElement fe && Equals(fe.Tag, "RMCard"))
            {
                wrapper.Children.RemoveAt(i);
            }
        }
        var card = BuildObjectCard(obj);
        if (card is FrameworkElement cardFe) cardFe.Tag = "RMCard";
        wrapper.Children.Insert(0, card);
    }

    private UIElement BuildObjectCard(RichMediaObjectInfo obj)
    {
        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            {
                var grid = new Grid { ClipToBounds = true };
                var radius = new CornerRadius(10);
                grid.Children.Add(new Border
                {
                    Background = new LinearGradientBrush(Color.FromRgb(0x1A, 0x23, 0x3D), Color.FromRgb(0x2E, 0x3C, 0x61), 45),
                    CornerRadius = radius
                });
                BitmapImage? posterBmp = obj.PosterJpeg != null
                    ? VideoPosterHelper.LoadBitmapFromBytes(obj.PosterJpeg)
                    : _fallbackPosters.GetValueOrDefault(obj.Id);
                if (posterBmp != null)
                {
                    grid.Children.Add(new Image { Source = posterBmp, Stretch = Stretch.UniformToFill });
                }

                // 顶部标题栏（去掉底部标题条与右上角多余小按钮）
                var topBar = new Border
                {
                    VerticalAlignment = VerticalAlignment.Top,
                    Padding = new Thickness(9, 5, 9, 8),
                    Background = new LinearGradientBrush(Color.FromArgb(190, 0, 0, 0), Color.FromArgb(0, 0, 0, 0), 90),
                    Child = new TextBlock
                    {
                        Text = string.IsNullOrEmpty(obj.Title) ? Path.GetFileName(obj.FileName) : obj.Title,
                        Foreground = Brushes.White,
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        TextTrimming = TextTrimming.CharacterEllipsis
                    }
                };
                grid.Children.Add(topBar);

                // 居中蓝色播放大按钮（仅鼠标悬停时浮现，平时保持干净封面）
                var playRing = new Border
                {
                    Width = 46, Height = 46,
                    CornerRadius = new CornerRadius(23),
                    Background = new SolidColorBrush(Color.FromArgb(235, 0x25, 0x63, 0xEB)),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
                    BorderThickness = new Thickness(1.5),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 8, 0, 0),
                    Opacity = 0.0,
                    IsHitTestVisible = false,
                    Child = new TextBlock { Text = "▶", Foreground = Brushes.White, FontSize = 18, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(3, 0, 0, 0) }
                };
                grid.Children.Add(playRing);

                var cardBorder = new Border
                {
                    CornerRadius = radius,
                    BorderBrush = new SolidColorBrush(Color.FromArgb(110, 255, 255, 255)),
                    BorderThickness = new Thickness(1),
                    ClipToBounds = true,
                    Child = grid
                };
                cardBorder.MouseEnter += (_, _) => playRing.Opacity = 1.0;
                cardBorder.MouseLeave += (_, _) => playRing.Opacity = 0.0;
                return cardBorder;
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
                try { color = ColorConverter.ConvertFromString(obj.FillColorHex) is Color c ? c : Color.FromRgb(0x25, 0x63, 0xEB); }
                catch { color = Color.FromRgb(0x25, 0x63, 0xEB); }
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

    // MARK: - 选中与 8 向精准缩放手柄（20×20 命中热区，原地显示/隐藏不销毁对象！）

    private void AddResizeHandles(Grid wrapper, RichMediaObjectInfo obj, int pageIndex, Canvas overlay, bool visible)
    {
        var handles = new[] { "nw", "n", "ne", "e", "se", "s", "sw", "w" };
        const double hitSize = 20;
        const double dotSize = 10;
        foreach (var key in handles)
        {
            var dot = new Border
            {
                Width = dotSize, Height = dotSize,
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)),
                BorderThickness = new Thickness(1.8),
                CornerRadius = new CornerRadius(dotSize / 2),
                IsHitTestVisible = false
            };
            var hit = new Grid
            {
                Width = hitSize,
                Height = hitSize,
                Background = Brushes.Transparent,
                Cursor = key switch { "n" or "s" => Cursors.SizeNS, "e" or "w" => Cursors.SizeWE, "nw" or "se" => Cursors.SizeNWSE, _ => Cursors.SizeNESW },
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top,
                Visibility = visible ? Visibility.Visible : Visibility.Collapsed,
                Tag = key
            };
            hit.Children.Add(dot);
            Panel.SetZIndex(hit, 90);
            var pos = HandleAnchor(key, wrapper.Width, wrapper.Height);
            hit.Margin = new Thickness(pos.X - hitSize / 2, pos.Y - hitSize / 2, 0, 0);

            var capturedKey = key;
            hit.MouseLeftButtonDown += (s, e) => OnHandleMouseDown(e, capturedKey, obj, pageIndex, hit);
            hit.MouseMove += (s, e) => OnResizeMove(e, obj, pageIndex, overlay);
            hit.PreviewMouseLeftButtonUp += (s, e) => OnResizeUp(e);
            hit.LostMouseCapture += (_, _) =>
            {
                _isResizing = false;
                HideTransformHud();
            };
            wrapper.Children.Add(hit);
        }
    }

    private static Point HandleAnchor(string key, double w, double h)
    {
        var x = key.Contains('w') ? 0 : (key.Contains('e') ? w : w / 2);
        var y = key == "n" || key == "nw" || key == "ne" ? 0 : (key == "s" || key == "sw" || key == "se" ? h : h / 2);
        return new Point(x, y);
    }

    private void UpdateAllSelectionVisualsInPlace()
    {
        foreach (var (pIdx, _) in _pageCanvases)
        {
            var overlay = FindOverlayCanvas(pIdx);
            if (overlay == null) continue;
            foreach (UIElement el in overlay.Children)
            {
                if (el is not Grid g || g.Tag is not string id) continue;
                var isSel = _selected != null && _selected.Id == id;
                Panel.SetZIndex(g, isSel ? 50 : 10);
                foreach (UIElement child in g.Children)
                {
                    if (child is Border b && Equals(b.Tag, "RMSelectionBorder"))
                        b.Visibility = isSel ? Visibility.Visible : Visibility.Collapsed;
                    else if (child is Grid h && h.Tag is string hk && hk is "nw" or "n" or "ne" or "e" or "se" or "s" or "sw" or "w")
                        h.Visibility = isSel ? Visibility.Visible : Visibility.Collapsed;
                }
            }
        }
    }

    private void OnObjectMouseLeftDown(MouseButtonEventArgs e, RichMediaObjectInfo obj, int pageIndex, Grid wrapper)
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
            // 原地刷新选框与手柄，绝不销毁重建 wrapper 或中断鼠标捕获！
            UpdateAllSelectionVisualsInPlace();
        }
        RefreshInspector();

        if (isDouble && wasSelected)
        {
            _isDragging = false;
            ReleaseMouseCaptureIfAny();
            HandleDoubleClick(obj);
            return;
        }

        Focus();
        var overlay = FindOverlayCanvas(pageIndex);
        if (overlay != null)
        {
            _dragStartMouse = e.GetPosition(overlay);
            _dragOrigX = obj.X;
            _dragOrigY = obj.Y;
            _isDragging = true;
            wrapper.CaptureMouse();
        }
    }

    private static void ReleaseMouseCaptureIfAny()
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
        UpdateInspectorInputsOnly();
        ShowTransformHud(overlay, _selected);
        RepositionInlinePlayerIfAny();
    }

    private void OnDragRelease(object sender, MouseEventArgs e)
    {
        if (_isDragging)
        {
            _isDragging = false;
            ReleaseMouseCaptureIfAny();
            HideTransformHud();
            if (_selected != null)
            {
                var changed = Math.Abs(_selected.X - _dragOrigX) > 0.25 || Math.Abs(_selected.Y - _dragOrigY) > 0.25;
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
        _resizeStartX = obj.X;
        _resizeStartY = obj.Y;
        _resizeStartW = obj.Width;
        _resizeStartH = obj.Height;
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
        var dyPt = (cur.Y - _dragStartMouse.Y) / _editorZoom;
        var (pw, ph) = DisplaySizeOf(pageIndex);

        const double minW = 24, minH = 16;
        var minX = _resizeStartX;
        var maxX = _resizeStartX + _resizeStartW;
        var minY = _resizeStartY;
        var maxY = _resizeStartY + _resizeStartH;

        if (_resizeHandleKey.Contains('w')) minX = Math.Clamp(_resizeStartX + dxPt, 0, maxX - minW);
        if (_resizeHandleKey.Contains('e')) maxX = Math.Clamp(_resizeStartX + _resizeStartW + dxPt, minX + minW, pw);
        if (_resizeHandleKey.Contains('n')) maxY = Math.Clamp(_resizeStartY + _resizeStartH - dyPt, minY + minH, ph);
        if (_resizeHandleKey.Contains('s')) minY = Math.Clamp(_resizeStartY - dyPt, 0, maxY - minH);

        var shiftDown = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift);
        var keepRatio = obj.Kind != RichMediaKind.Button && (_lockAspectRatio != shiftDown);
        var isCorner = _resizeHandleKey.Length == 2;
        if (keepRatio && isCorner && _resizeStartW > 0 && _resizeStartH > 0)
        {
            var aspect = _resizeStartW / _resizeStartH;
            var w = maxX - minX;
            var h = maxY - minY;
            var dwRel = Math.Abs(w - _resizeStartW) / Math.Max(1, _resizeStartW);
            var dhRel = Math.Abs(h - _resizeStartH) / Math.Max(1, _resizeStartH);
            if (dwRel >= dhRel)
            {
                var targetH = Math.Max(minH, w / aspect);
                if (_resizeHandleKey.Contains('n'))
                {
                    h = Math.Min(targetH, ph - minY);
                    w = h * aspect;
                    maxY = minY + h;
                }
                else
                {
                    h = Math.Min(targetH, maxY);
                    w = h * aspect;
                    minY = maxY - h;
                }
                if (_resizeHandleKey.Contains('w')) minX = Math.Max(0, maxX - w);
                else maxX = Math.Min(pw, minX + w);
            }
            else
            {
                var targetW = Math.Max(minW, h * aspect);
                if (_resizeHandleKey.Contains('w'))
                {
                    w = Math.Min(targetW, maxX);
                    h = w / aspect;
                    minX = maxX - w;
                }
                else
                {
                    w = Math.Min(targetW, pw - minX);
                    h = w / aspect;
                    maxX = minX + w;
                }
                if (_resizeHandleKey.Contains('n')) maxY = Math.Min(ph, minY + h);
                else minY = Math.Max(0, maxY - h);
            }
        }

        obj.X = Math.Clamp(minX, 0, Math.Max(0, pw - minW));
        obj.Y = Math.Clamp(minY, 0, Math.Max(0, ph - minH));
        obj.Width = Math.Clamp(maxX - minX, minW, pw - obj.X);
        obj.Height = Math.Clamp(maxY - minY, minH, ph - obj.Y);
        PositionObjectWrapper(overlay, obj);
        UpdateInspectorInputsOnly();
        ShowTransformHud(overlay, obj);
        RepositionInlinePlayerIfAny();
    }

    private void OnResizeUp(MouseEventArgs e)
    {
        if (_isResizing)
        {
            _isResizing = false;
            ReleaseMouseCaptureIfAny();
            HideTransformHud();
            if (_selected != null)
            {
                MarkPageDirty(_selected.PageIndex);
                RefreshInspector();
            }
        }
    }

    private void ShowTransformHud(Canvas overlay, RichMediaObjectInfo obj)
    {
        if (_transformHud == null || _transformHudText == null)
        {
            _transformHudText = new TextBlock
            {
                Foreground = Brushes.White,
                FontFamily = new FontFamily("Consolas"),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold
            };
            _transformHud = new Border
            {
                Background = new SolidColorBrush(Color.FromArgb(205, 15, 23, 42)),
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(7, 3, 7, 3),
                IsHitTestVisible = false,
                Child = _transformHudText
            };
            Panel.SetZIndex(_transformHud, 200);
        }
        if (!ReferenceEquals(_transformHud.Parent, overlay))
        {
            if (_transformHud.Parent is Panel oldP) oldP.Children.Remove(_transformHud);
            overlay.Children.Add(_transformHud);
        }
        _transformHudText.Text = $"X {obj.X:0}, Y {obj.Y:0}  ·  {obj.Width:0} × {obj.Height:0} pt";
        var r = FrameInCanvas(new Rect(obj.X, obj.Y, obj.Width, obj.Height), obj.PageIndex);
        Canvas.SetLeft(_transformHud, Math.Max(0, r.X));
        Canvas.SetTop(_transformHud, Math.Max(0, r.Y - 26));
        _transformHud.Visibility = Visibility.Visible;
    }

    private void HideTransformHud()
    {
        if (_transformHud != null) _transformHud.Visibility = Visibility.Collapsed;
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
            if (child is Grid h && h.Tag is string handleKey && handleKey is "nw" or "n" or "ne" or "e" or "se" or "s" or "sw" or "w")
            {
                var pos = HandleAnchor(handleKey, g.Width, g.Height);
                h.Margin = new Thickness(pos.X - h.Width / 2, pos.Y - h.Height / 2, 0, 0);
            }
        }
    }

    private void RefreshSelectionVisuals()
    {
        RebuildAllObjectLayers();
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
            UpdateAllSelectionVisualsInPlace();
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
                AddMediaFromDialog(tool, pageIndex, pdfX, pdfY);
                break;
        }
    }

    private void AddMediaFromDialog(RichMediaKind kind, int pageIndex, double pdfX, double pdfY)
    {
        var owner = Window.GetWindow(this);
        var (path, error) = RichMediaDialogs.PickMediaFile(owner, kind);
        if (error != null) { BannerText.Text = error; return; }
        if (string.IsNullOrEmpty(path)) return;

        var fi = new FileInfo(path);
        var (pw, ph) = DisplaySizeOf(pageIndex);
        double w = kind switch { RichMediaKind.ThreeD => 220, RichMediaKind.Sound => 200, _ => 300 };
        double h = kind switch { RichMediaKind.ThreeD => 200, RichMediaKind.Sound => 60, _ => 190 };
        byte[]? poster = null;

        if (kind == RichMediaKind.Video)
        {
            poster = VideoPosterHelper.TryExtractDefaultPosterJpeg(path, 960);
            if (poster != null)
            {
                var bmp = VideoPosterHelper.LoadBitmapFromBytes(poster);
                if (bmp != null && bmp.PixelWidth > 0)
                {
                    var ratio = bmp.PixelHeight / (double)bmp.PixelWidth;
                    w = ratio > 1.2 ? 200 : 300;
                    h = Math.Clamp(w * ratio, 90, 320);
                }
            }
            // 需求 6：上传视频后弹出「设置视频封面」引导窗（自己上传图片 或 展开视频拖动进度条选静帧）
            if (!VideoPosterPickerDialog.Show(owner, path, poster, isNewVideo: true, out var chosenPoster))
            {
                BannerText.Text = "已取消添加视频";
                return;
            }
            poster = chosenPoster ?? poster;
            if (poster != null)
            {
                var bmp = VideoPosterHelper.LoadBitmapFromBytes(poster);
                if (bmp != null && bmp.PixelWidth > 0 && bmp.PixelHeight > 0)
                {
                    var ratio = bmp.PixelHeight / (double)bmp.PixelWidth;
                    w = ratio > 1.2 ? Math.Min(220, pw * 0.6) : Math.Min(300, pw * 0.8);
                    h = Math.Clamp(w * ratio, 90, Math.Min(340, ph * 0.6));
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

    private void OnChangePosterClick(object sender, RoutedEventArgs e)
    {
        if (_selected == null || _selected.Kind != RichMediaKind.Video) return;
        var mediaPath = ResolvePlayableFile(_selected);
        if (string.IsNullOrEmpty(mediaPath)) return;
        var defaultPoster = _selected.PosterJpeg ?? VideoPosterHelper.TryExtractDefaultPosterJpeg(mediaPath, 960);
        if (VideoPosterPickerDialog.Show(Window.GetWindow(this), mediaPath, defaultPoster, isNewVideo: false, out var chosen))
        {
            _selected.PosterJpeg = chosen;
            var bmp = VideoPosterHelper.LoadBitmapFromBytes(chosen);
            if (bmp != null) _fallbackPosters[_selected.Id] = bmp;
            UpdateObjectCardVisualInPlace(_selected.PageIndex, _selected.Id);
            MarkPageDirty(_selected.PageIndex);
            BannerText.Text = "已更新视频封面，点「应用修改」或 Ctrl+S 写入 PDF";
        }
    }

    // MARK: - 双击与右键菜单

    private void HandleDoubleClick(RichMediaObjectInfo obj)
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
        if (obj.Kind == RichMediaKind.Video)
        {
            var coverItem = new MenuItem { Header = "更换封面…" };
            coverItem.Click += (_, _) => { _selected = obj; OnChangePosterClick(this, new RoutedEventArgs()); };
            menu.Items.Add(coverItem);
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
            var overlay = FindOverlayCanvas(obj.PageIndex);
            if (overlay != null) PositionObjectWrapper(overlay, obj);
            UpdateInspectorInputsOnly();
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
        UpdateAllSelectionVisualsInPlace();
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

    // MARK: - 统一原位播放器（主动点击全屏才弹窗全屏）

    private void PlayInline(RichMediaObjectInfo obj)
    {
        var mediaPath = ResolvePlayableFile(obj);
        if (mediaPath == null) return;
        if (_inlinePlayerObjectId == obj.Id && _inlinePlayer != null)
        {
            _inlinePlayer.TogglePlayPause();
            return;
        }
        StopInlinePlayer();

        var overlay = FindOverlayCanvas(obj.PageIndex);
        if (overlay == null) return;

        var ctrl = new InlineRichMediaPlayerControl();
        var host = new Border
        {
            CornerRadius = new CornerRadius(8),
            ClipToBounds = true,
            Background = Brushes.Black,
            BorderBrush = new SolidColorBrush(Color.FromArgb(90, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Child = ctrl
        };
        host.MouseLeftButtonDown += (_, e) => e.Handled = true;
        Panel.SetZIndex(host, 120);

        ctrl.CloseRequested += StopInlinePlayer;
        ctrl.FullscreenRequested += () =>
        {
            if (_inlinePlayer == null || _inlinePlayerObj == null) return;
            var snap = _inlinePlayer.CaptureState();
            _inlinePlayer.PausePlayback();
            var fs = new FloatingMediaPlayerWindow(
                _inlinePlayerObj.Title,
                _inlinePlayer.MediaPath,
                _inlinePlayerObj.Kind == RichMediaKind.Sound,
                snap)
            { Owner = Window.GetWindow(this) };
            fs.ShowDialog();
            if (fs.FinalState != null && _inlinePlayer != null)
            {
                _inlinePlayer.ApplyState(fs.FinalState);
            }
        };

        overlay.Children.Add(host);
        _inlinePlayer = ctrl;
        _inlinePlayerHost = host;
        _inlinePlayerObjectId = obj.Id;
        _inlinePlayerObj = obj;
        RepositionInlinePlayerIfAny();
        ctrl.Load(obj.Title, mediaPath, obj.Kind == RichMediaKind.Sound, isFullscreenMode: false);
    }

    private void RepositionInlinePlayerIfAny()
    {
        if (_inlinePlayerHost == null || _inlinePlayerObj == null) return;
        var overlay = FindOverlayCanvas(_inlinePlayerObj.PageIndex);
        if (overlay == null) return;
        var r = FrameInCanvas(new Rect(_inlinePlayerObj.X, _inlinePlayerObj.Y, _inlinePlayerObj.Width, _inlinePlayerObj.Height), _inlinePlayerObj.PageIndex);
        double minW = _inlinePlayerObj.Kind == RichMediaKind.Sound ? 330 : 396;
        double minH = _inlinePlayerObj.Kind == RichMediaKind.Sound ? 116 : 238;
        var coverW = r.Width + 1.0;
        var coverH = r.Height + 1.0;
        var playerW = Math.Max(coverW, minW);
        var playerH = Math.Max(coverH, minH);
        var left = playerW > coverW
            ? (playerW <= overlay.Width
                ? Math.Clamp(r.X + (r.Width - playerW) / 2.0, 0, Math.Max(0, overlay.Width - playerW))
                : r.X + (r.Width - playerW) / 2.0)
            : r.X - 0.5;
        var top = playerH > coverH
            ? (playerH <= overlay.Height
                ? Math.Clamp(r.Y + (r.Height - playerH) / 2.0, 0, Math.Max(0, overlay.Height - playerH))
                : r.Y + (r.Height - playerH) / 2.0)
            : r.Y - 0.5;
        _inlinePlayerHost.Width = playerW;
        _inlinePlayerHost.Height = playerH;
        var radius = Math.Min(10.0, Math.Min(playerW, playerH) * 0.06);
        _inlinePlayerHost.CornerRadius = new CornerRadius(radius);
        _inlinePlayerHost.Clip = new RectangleGeometry(new Rect(0, 0, playerW, playerH), radius, radius);
        Canvas.SetLeft(_inlinePlayerHost, left);
        Canvas.SetTop(_inlinePlayerHost, top);
    }

    private void StopInlinePlayer()
    {
        if (_inlinePlayer != null)
        {
            _inlinePlayer.DisposePlayer();
            _inlinePlayer = null;
        }
        if (_inlinePlayerHost != null && _inlinePlayerHost.Parent is Panel p)
        {
            p.Children.Remove(_inlinePlayerHost);
        }
        _inlinePlayerHost = null;
        _inlinePlayerObjectId = null;
        _inlinePlayerObj = null;
    }

    // MARK: - Inspector 与键盘微调

    private void RefreshInspector()
    {
        if (_selected == null)
        {
            InspectorPanel.Visibility = Visibility.Collapsed;
            EmptyHintPanel.Visibility = Visibility.Visible;
            HintText.Text = _activeTool == RichMediaKind.Select
                ? "拖动对象任意位置即可移动，拖 8 个圆点精确缩放（按住 Shift 临时切换等比），方向键微调 1pt；双击视频预览播放。"
                : $"已选择「{_activeTool.ToolbarTitle()}」：在下方页面点击即可放置（按 Esc 切回「选择对象」）。";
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
        XInput.Text = ((int)Math.Round(_selected.X)).ToString(CultureInfo.InvariantCulture);
        YInput.Text = ((int)Math.Round(_selected.Y)).ToString(CultureInfo.InvariantCulture);
        WidthInput.Text = ((int)Math.Round(_selected.Width)).ToString(CultureInfo.InvariantCulture);
        HeightInput.Text = ((int)Math.Round(_selected.Height)).ToString(CultureInfo.InvariantCulture);
        BtnLockRatio.Visibility = _selected.Kind != RichMediaKind.Button ? Visibility.Visible : Visibility.Collapsed;
        BtnLockRatio.IsChecked = _lockAspectRatio;
        BtnChangePoster.Visibility = _selected.Kind == RichMediaKind.Video ? Visibility.Visible : Visibility.Collapsed;
        BtnPlayPreview.Visibility = _selected.Kind is RichMediaKind.Video or RichMediaKind.Sound ? Visibility.Visible : Visibility.Collapsed;
        BtnViewModel.Visibility = _selected.Kind == RichMediaKind.ThreeD ? Visibility.Visible : Visibility.Collapsed;
        _suppressEvents = false;
    }

    private void UpdateInspectorInputsOnly()
    {
        if (_selected == null) return;
        _suppressEvents = true;
        XInput.Text = ((int)Math.Round(_selected.X)).ToString(CultureInfo.InvariantCulture);
        YInput.Text = ((int)Math.Round(_selected.Y)).ToString(CultureInfo.InvariantCulture);
        WidthInput.Text = ((int)Math.Round(_selected.Width)).ToString(CultureInfo.InvariantCulture);
        HeightInput.Text = ((int)Math.Round(_selected.Height)).ToString(CultureInfo.InvariantCulture);
        _suppressEvents = false;
    }

    private void OnLockRatioClick(object sender, RoutedEventArgs e)
    {
        _lockAspectRatio = BtnLockRatio.IsChecked == true;
        BtnLockRatio.Content = _lockAspectRatio ? "🔒" : "🔓";
    }

    private void OnTitleInputChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        _selected.Title = TitleInput.Text;
        MarkPageDirty(_selected.PageIndex);
        UpdateObjectCardVisualInPlace(_selected.PageIndex, _selected.Id);
    }

    private void OnTitleInputKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) { OnTitleInputChanged(sender, e); e.Handled = true; }
    }

    private void OnNumericInputKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            if (sender == XInput || sender == YInput) OnPosInputChanged(sender, e);
            else OnSizeInputChanged(sender, e);
            e.Handled = true;
        }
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

    private void OnPosInputChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        var (pw, ph) = DisplaySizeOf(_selected.PageIndex);
        if (double.TryParse(XInput.Text, out var x)) _selected.X = Math.Clamp(x, 0, Math.Max(0, pw - _selected.Width));
        if (double.TryParse(YInput.Text, out var y)) _selected.Y = Math.Clamp(y, 0, Math.Max(0, ph - _selected.Height));
        var overlay = FindOverlayCanvas(_selected.PageIndex);
        if (overlay != null) PositionObjectWrapper(overlay, _selected);
        UpdateInspectorInputsOnly();
        MarkPageDirty(_selected.PageIndex);
    }

    private void OnSizeInputChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents || _selected == null) return;
        var (pw, ph) = DisplaySizeOf(_selected.PageIndex);
        var ratio = _selected.Height / Math.Max(1, _selected.Width);
        if (sender == WidthInput && double.TryParse(WidthInput.Text, out var w) && w >= 24)
        {
            _selected.Width = Math.Clamp(w, 24, pw);
            if (_lockAspectRatio && _selected.Kind != RichMediaKind.Button)
                _selected.Height = Math.Clamp(_selected.Width * ratio, 16, ph);
        }
        else if (sender == HeightInput && double.TryParse(HeightInput.Text, out var h) && h >= 16)
        {
            _selected.Height = Math.Clamp(h, 16, ph);
            if (_lockAspectRatio && _selected.Kind != RichMediaKind.Button)
                _selected.Width = Math.Clamp(_selected.Height / Math.Max(0.05, ratio), 24, pw);
        }
        _selected.X = Math.Clamp(_selected.X, 0, Math.Max(0, pw - _selected.Width));
        _selected.Y = Math.Clamp(_selected.Y, 0, Math.Max(0, ph - _selected.Height));
        var overlay = FindOverlayCanvas(_selected.PageIndex);
        if (overlay != null) PositionObjectWrapper(overlay, _selected);
        UpdateInspectorInputsOnly();
        MarkPageDirty(_selected.PageIndex);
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
            UpdateAllSelectionVisualsInPlace();
            RefreshInspector();
            e.Handled = true;
            return;
        }
        if (inInput || _selected == null) return;
        if (e.Key == Key.Delete || e.Key == Key.Back)
        {
            DeleteObject(_selected);
            e.Handled = true;
            return;
        }
        var step = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? 10.0 : 1.0;
        double dx = 0, dy = 0;
        switch (e.Key)
        {
            case Key.Left: dx = -step; break;
            case Key.Right: dx = step; break;
            case Key.Up: dy = step; break;
            case Key.Down: dy = -step; break;
        }
        if (dx != 0 || dy != 0)
        {
            var (pw, ph) = DisplaySizeOf(_selected.PageIndex);
            _selected.X = Math.Clamp(_selected.X + dx, 0, Math.Max(0, pw - _selected.Width));
            _selected.Y = Math.Clamp(_selected.Y + dy, 0, Math.Max(0, ph - _selected.Height));
            var overlay = FindOverlayCanvas(_selected.PageIndex);
            if (overlay != null) PositionObjectWrapper(overlay, _selected);
            UpdateInspectorInputsOnly();
            RepositionInlinePlayerIfAny();
            MarkPageDirty(_selected.PageIndex);
            e.Handled = true;
        }
    }

    private void OnZoomInClick(object sender, RoutedEventArgs e) => StepZoom(1.25);
    private void OnZoomOutClick(object sender, RoutedEventArgs e) => StepZoom(1.0 / 1.25);

    private void OnApplyClick(object sender, RoutedEventArgs e)
    {
        if (!HasUnappliedChanges) return;
        StopInlinePlayer();
        ApplyRequested?.Invoke(BuildDraftForApply(), false);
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
            ApplyRequested?.Invoke(BuildDraftForApply(), true);
            return;
        }
        ExitRequested?.Invoke();
    }
}
