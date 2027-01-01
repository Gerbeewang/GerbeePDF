// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Media.Imaging;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop.Controls;

public partial class TextEditorWorkspaceControl : UserControl
{
    private static readonly int[] PresetFontSizes = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 36, 48, 64, 72];
    private static readonly (byte R, byte G, byte B, string Name)[] PresetSwatches =
    [
        (0, 0, 0, "纯黑"),
        (72, 80, 94, "深灰"),
        (132, 142, 158, "中灰"),
        (196, 43, 28, "正红"),
        (216, 59, 1, "橘红"),
        (202, 138, 4, "琥珀"),
        (16, 124, 16, "深绿"),
        (0, 133, 117, "青绿"),
        (0, 103, 192, "深蓝"),
        (79, 70, 229, "靛蓝"),
        (136, 23, 152, "紫色"),
        (255, 255, 255, "纯白")
    ];

    private string _activePath = string.Empty;
    private string? _password;
    private IReadOnlyList<PageDimensionInfo> _pageDims = Array.Empty<PageDimensionInfo>();
    private int _pageCount;
    private int _currentPageIndex;
    private double _editorZoom = 1.25;

    private readonly Dictionary<int, List<EditableTextBlock>> _blocksByPage = new();
    private readonly Dictionary<int, ScannedPageEditInfo> _scanInfoByPage = new();
    private readonly Dictionary<int, Task<(List<EditableTextBlock> Blocks, ScannedPageEditInfo ScanInfo)>> _pageExtractions = new();
    private readonly Func<string, int, string?, (List<EditableTextBlock> Blocks, ScannedPageEditInfo ScanInfo)> _extractPage;
    private int _documentGeneration;
    private readonly List<Dictionary<int, List<EditableTextBlock>>> _undoDraftStack = new();
    private readonly List<Dictionary<int, List<EditableTextBlock>>> _redoDraftStack = new();
    private DateTime _lastTypingSnapshotTime = DateTime.MinValue;
    private readonly Dictionary<string, System.Windows.Media.ImageSource> _repairedPatchImageCache = new();
    private int _cachedPreviewPageIndex = -1;
    private string _cachedPreviewPath = string.Empty;
    private RenderedBitmapData? _cachedPreviewPageBgra;
    private EditableTextBlock? _selectedBlock;
    private TextBox? _activeTextBox;
    private ScannedInlineTextEditor? _activeScannedEditor;
    private Action? _refreshActiveScannedEditor;
    private CancellationTokenSource? _loadCts;

    private bool _suppressInspectorEvents;
    private bool _suppressColorEvents;
    private bool _isDraggingBlock;
    private Point _dragStartCanvasPos;
    private PdfRectPt _dragStartBounds = new(0, 0, 100, 20);
    private bool _isResizingBlock;
    private double _resizeStartCanvasX;
    private double _resizeStartWidthPt;

    public event Action<Dictionary<int, IReadOnlyList<EditableTextBlock>>, bool>? ApplyRequested;
    public event Action? CancelRequested;
    public event Action<int>? PageChanged;

    public int TotalModifiedCount =>
        _blocksByPage.Values.Sum(list => list.Count(b => b.IsModified));

    public int CurrentPageIndex => _currentPageIndex;

    public bool CanUndoDraft => _undoDraftStack.Count > 0;
    public bool CanRedoDraft => _redoDraftStack.Count > 0;

    private Dictionary<int, List<EditableTextBlock>> SnapshotDeepDraft() =>
        _blocksByPage.ToDictionary(kv => kv.Key, kv => kv.Value.Select(b => b.CloneForDraft()).ToList());

    private void RecordDraftSnapshot(bool coalesceTyping = false)
    {
        var now = DateTime.UtcNow;
        if (coalesceTyping && _undoDraftStack.Count > 0 && (now - _lastTypingSnapshotTime).TotalMilliseconds < 700)
        {
            _lastTypingSnapshotTime = now;
            return;
        }
        _lastTypingSnapshotTime = now;
        _undoDraftStack.Add(SnapshotDeepDraft());
        if (_undoDraftStack.Count > 40) _undoDraftStack.RemoveAt(0);
        _redoDraftStack.Clear();
        UpdateUndoRedoButtons();
    }

    public bool TryUndoDraft()
    {
        if (_undoDraftStack.Count == 0) return false;
        var prev = _undoDraftStack[^1];
        _undoDraftStack.RemoveAt(_undoDraftStack.Count - 1);
        _redoDraftStack.Add(SnapshotDeepDraft());
        _blocksByPage.Clear();
        foreach (var kv in prev) _blocksByPage[kv.Key] = kv.Value;
        _selectedBlock = null;
        _activeTextBox = null;
        RebuildCanvasOverlays();
        UpdateChrome();
        return true;
    }

    public bool TryRedoDraft()
    {
        if (_redoDraftStack.Count == 0) return false;
        var next = _redoDraftStack[^1];
        _redoDraftStack.RemoveAt(_redoDraftStack.Count - 1);
        _undoDraftStack.Add(SnapshotDeepDraft());
        _blocksByPage.Clear();
        foreach (var kv in next) _blocksByPage[kv.Key] = kv.Value;
        _selectedBlock = null;
        _activeTextBox = null;
        RebuildCanvasOverlays();
        UpdateChrome();
        return true;
    }

    public void ClearDraftHistory()
    {
        _undoDraftStack.Clear();
        _redoDraftStack.Clear();
        _scanInfoByPage.Clear();
        _repairedPatchImageCache.Clear();
        _cachedPreviewPageBgra = null;
        _cachedPreviewPageIndex = -1;
        _cachedPreviewPath = string.Empty;
        UpdateUndoRedoButtons();
    }

    private void UpdateUndoRedoButtons()
    {
        if (BtnUndoDraft is null) return;
        BtnUndoDraft.IsEnabled = CanUndoDraft;
        BtnRedoDraft.IsEnabled = CanRedoDraft;
    }

    private void OnUndoDraftClick(object sender, RoutedEventArgs e) => TryUndoDraft();
    private void OnRedoDraftClick(object sender, RoutedEventArgs e) => TryRedoDraft();

    private void OnResetPageClick(object sender, RoutedEventArgs e)
    {
        if (_pageCount <= 0 || _currentPageIndex < 0 || _currentPageIndex >= _pageCount) return;
        RecordDraftSnapshot();
        _blocksByPage.Remove(_currentPageIndex);
        _scanInfoByPage.Remove(_currentPageIndex);
        _pageExtractions.Remove(_currentPageIndex);
        _selectedBlock = null;
        _activeTextBox = null;
        _ = LoadPageAsync(_currentPageIndex);
    }

    /// <summary>供全局 Ctrl+Z / Ctrl+Shift+Z 在文字编辑模式下调用：有未应用草稿时先撤销/重做草稿。</summary>
    public bool HandleGlobalUndoShortcut(bool isRedo)
    {
        if (isRedo) return TryRedoDraft();
        return TryUndoDraft();
    }

    public TextEditorWorkspaceControl() : this(PdfTextEditService.ExtractEditableBlocksWithScanInfo)
    {
    }

    internal TextEditorWorkspaceControl(
        Func<string, int, string?, (List<EditableTextBlock> Blocks, ScannedPageEditInfo ScanInfo)> extractPage)
    {
        _extractPage = extractPage;
        InitializeComponent();
        InitializeStaticPickers();
    }

    private void InitializeStaticPickers()
    {
        var families = WindowsFontMatcher.AvailableSystemFontFamilies();
        FontFamilyCombo.ItemsSource = families;
        FontFamilyCombo.DisplayMemberPath = nameof(SystemFontFamilyOption.DisplayName);
        FontFamilyCombo.SelectedValuePath = nameof(SystemFontFamilyOption.FamilyName);

        foreach (var sz in PresetFontSizes)
        {
            FontSizeCombo.Items.Add(sz.ToString(CultureInfo.InvariantCulture));
        }

        PresetSwatchesGrid.Children.Clear();
        foreach (var sw in PresetSwatches)
        {
            var color = Color.FromRgb(sw.R, sw.G, sw.B);
            var btn = new Button
            {
                Width = 28,
                Height = 24,
                Margin = new Thickness(2),
                Padding = new Thickness(0),
                Background = new SolidColorBrush(color),
                BorderBrush = new SolidColorBrush(Color.FromRgb(180, 188, 200)),
                BorderThickness = new Thickness(1),
                ToolTip = sw.Name,
                Cursor = Cursors.Hand
            };
            var captured = (sw.R, sw.G, sw.B);
            btn.Click += (_, _) =>
            {
                ApplySelectedBlockColor(captured.R, captured.G, captured.B);
                ColorPopup.IsOpen = false;
            };
            PresetSwatchesGrid.Children.Add(btn);
        }
    }

    public void LoadDocument(
        string activePath,
        string? password,
        int pageCount,
        IReadOnlyList<PageDimensionInfo> pageDims,
        int initialPageIndex,
        Dictionary<int, List<EditableTextBlock>>? draftBlocks = null,
        double draftZoom = 1.25,
        bool draftRemoveUnderlying = false)
    {
        _loadCts?.Cancel();
        _documentGeneration++;
        _pageExtractions.Clear();
        _scanInfoByPage.Clear();
        _activePath = activePath;
        _password = password;
        _pageCount = pageCount;
        _pageDims = pageDims;
        _blocksByPage.Clear();
        _repairedPatchImageCache.Clear();
        _cachedPreviewPageBgra = null;
        _cachedPreviewPageIndex = -1;
        _cachedPreviewPath = string.Empty;
        if (draftBlocks is not null)
        {
            foreach (var kv in draftBlocks) _blocksByPage[kv.Key] = kv.Value.ToList();
        }
        _selectedBlock = null;
        _activeTextBox = null;
        _editorZoom = draftZoom;
        ChkRemoveUnderlying.IsChecked = draftRemoveUnderlying;
        _currentPageIndex = Math.Clamp(initialPageIndex, 0, Math.Max(0, pageCount - 1));
        UpdateChrome();
        _ = LoadPageAsync(_currentPageIndex);
    }

    /// <summary>#30：切出当前标签前保存未应用的文字编辑草稿。</summary>
    public Dictionary<int, List<EditableTextBlock>> SnapshotDraftBlocks()
    {
        return _blocksByPage.ToDictionary(kv => kv.Key, kv => kv.Value.ToList());
    }

    public double EditorZoom => _editorZoom;
    public bool RemoveUnderlyingText => ChkRemoveUnderlying.IsChecked == true;

    public void NavigateToPage(int pageIndex)
    {
        var target = Math.Clamp(pageIndex, 0, Math.Max(0, _pageCount - 1));
        if (target == _currentPageIndex && _blocksByPage.ContainsKey(target)) return;
        _currentPageIndex = target;
        _selectedBlock = null;
        _activeTextBox = null;
        UpdateChrome();
        _ = LoadPageAsync(_currentPageIndex);
        PageChanged?.Invoke(_currentPageIndex);
    }

    public void ResetState()
    {
        _loadCts?.Cancel();
        _documentGeneration++;
        _pageExtractions.Clear();
        _blocksByPage.Clear();
        ClearDraftHistory();
        _selectedBlock = null;
        _activeTextBox = null;
        PageBackgroundImage.Source = null;
        BlocksOverlayCanvas.Children.Clear();
    }

    private async Task LoadPageAsync(int pageIndex)
    {
        _loadCts?.Cancel();
        _loadCts = new CancellationTokenSource();
        var ct = _loadCts.Token;

        if (_pageCount <= 0 || pageIndex < 0 || pageIndex >= _pageCount || !File.Exists(_activePath))
        {
            return;
        }

        LoadingBadge.Visibility = Visibility.Visible;
        var activePath = _activePath;
        var password = _password;
        var generation = _documentGeneration;
        var renderDpi = Math.Clamp(135.0 * _editorZoom, 110.0, 320.0);
        Task<(List<EditableTextBlock> Blocks, ScannedPageEditInfo ScanInfo)>? extraction = null;

        try
        {
            if (!_blocksByPage.ContainsKey(pageIndex))
            {
                // 缩放只取消旧背景渲染；同页已开始的 OCR/字体匹配继续由新请求共享。
                if (!_pageExtractions.TryGetValue(pageIndex, out extraction))
                {
                    extraction = Task.Run(() => _extractPage(activePath, pageIndex, password));
                    _pageExtractions[pageIndex] = extraction;
                }
            }
            var render = Task.Run(() =>
            {
                ct.ThrowIfCancellationRequested();
                var bgData = PdfRenderService.RenderPageToBgra(activePath, pageIndex, renderDpi, false, false, 3600, password);
                return PdfRenderService.ToFrozenBitmapSource(bgData, 96.0);
            }, ct);
            if (extraction is not null) await Task.WhenAll(render, extraction);
            var bitmap = await render;

            if (ct.IsCancellationRequested || generation != _documentGeneration || pageIndex != _currentPageIndex)
            {
                return;
            }

            PageBackgroundImage.Source = bitmap;
            if (extraction is not null)
            {
                var (blocks, scanInfo) = await extraction;
                if (!_blocksByPage.ContainsKey(pageIndex))
                {
                    _blocksByPage[pageIndex] = blocks;
                    _scanInfoByPage[pageIndex] = scanInfo;
                }
                if (_pageExtractions.TryGetValue(pageIndex, out var pending) && ReferenceEquals(pending, extraction))
                {
                    _pageExtractions.Remove(pageIndex);
                }
            }
            RebuildCanvasOverlays();
            UpdateChrome();
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            if (generation == _documentGeneration && extraction?.IsFaulted == true &&
                _pageExtractions.TryGetValue(pageIndex, out var pending) && ReferenceEquals(pending, extraction))
            {
                _pageExtractions.Remove(pageIndex);
            }
            if (!ct.IsCancellationRequested)
            {
                MessageBox.Show(Window.GetWindow(this), $"读取页内文字失败：{ex.Message}", "编辑文字", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }
        finally
        {
            if (!ct.IsCancellationRequested)
            {
                LoadingBadge.Visibility = Visibility.Collapsed;
            }
        }
    }

    private void RebuildCanvasOverlays()
    {
        _refreshActiveScannedEditor = null;
        _activeScannedEditor = null;
        BlocksOverlayCanvas.Children.Clear();
        _activeTextBox = null;

        if (_pageCount <= 0 || _currentPageIndex >= _pageDims.Count)
        {
            return;
        }

        var dim = _pageDims[_currentPageIndex];
        var pxScale = (96.0 / 72.0) * _editorZoom;
        var dispW = Math.Max(120, dim.WidthPt * pxScale);
        var dispH = Math.Max(120, dim.HeightPt * pxScale);

        PageCanvasHost.Width = dispW;
        PageCanvasHost.Height = dispH;
        PageBackgroundImage.Width = dispW;
        PageBackgroundImage.Height = dispH;
        BlocksOverlayCanvas.Width = dispW;
        BlocksOverlayCanvas.Height = dispH;

        if (!_blocksByPage.TryGetValue(_currentPageIndex, out var blocks))
        {
            SyncInspectorFromSelection();
            return;
        }

        foreach (var block in blocks)
        {
            if (block.IsDeleted)
            {
                if (block.IsScannedBlock && !block.IsNewBlock)
                {
                    AddScannedRepairPreview(block, pxScale);
                }
                continue;
            }

            if (ReferenceEquals(block, _selectedBlock))
            {
                RenderSelectedBlock(block, pxScale, dispW, dispH);
            }
            else
            {
                RenderUnselectedBlock(block, pxScale, dispW, dispH);
            }
        }

        SyncInspectorFromSelection();
    }

    private void RenderUnselectedBlock(EditableTextBlock block, double pxScale, double canvasW, double canvasH)
    {
        if (block.IsModified)
        {
            // 删除空格可能没有任何贴片；也必须保留原扫描像素，不能回退到整行字体重绘。
            bool preservesScannedPixels = block.PreservesScannedPixels;
            if (preservesScannedPixels)
            {
                AddScannedDeletionPreview(block, pxScale);
            }

            if (!preservesScannedPixels)
            {
                // 已修改/新增块：先覆盖旧位置（若未设透明），再渲染实时文字预览
                if (block.IsScannedBlock && !block.IsNewBlock)
                {
                    AddScannedRepairPreview(block, pxScale);
                }
                else if (!block.IsNewBlock && HasOpaqueCover(block))
                {
                    var ob = block.OriginalBoundsDisplay;
                    var cover = new Rectangle
                    {
                        Width = Math.Max(4, (ob.Width + 3) * pxScale),
                        Height = Math.Max(4, (ob.Height + 3) * pxScale),
                        Fill = ToSolidBrush(block.BackgroundColorRgba!),
                        IsHitTestVisible = false
                    };
                    Canvas.SetLeft(cover, Math.Max(0, (ob.X - 1.5) * pxScale));
                    Canvas.SetTop(cover, Math.Max(0, (ob.Y - 1.5) * pxScale));
                    BlocksOverlayCanvas.Children.Add(cover);
                }

                if (!string.IsNullOrWhiteSpace(block.EditedText))
                {
                    var preview = new TextBlock
                    {
                        Text = block.EditedText,
                        FontFamily = new FontFamily(block.SelectedFamilyName),
                        FontWeight = block.IsBold ? FontWeights.Bold : FontWeights.Normal,
                        FontStyle = block.IsItalic ? FontStyles.Italic : FontStyles.Normal,
                        FontSize = Math.Max(4, block.FontSize * pxScale),
                        Foreground = ToSolidBrush(block.ColorRgba),
                        TextWrapping = TextWrapping.Wrap,
                        MaxWidth = Math.Max(28, (block.EditedBoundsDisplay.Width + 6) * pxScale),
                        IsHitTestVisible = false
                    };
                    Canvas.SetLeft(preview, block.EditedBoundsDisplay.X * pxScale);
                    Canvas.SetTop(preview, Math.Max(0, (block.EditedBoundsDisplay.Y - block.FontSize * 0.12) * pxScale));
                    BlocksOverlayCanvas.Children.Add(preview);
                }
            }
        }

        // 未选中块只画轻量虚线边框（绝不用不透明背景遮挡其他文字）
        var b = block.EditedBoundsDisplay;
        var w = Math.Max(14, (b.Width + 6) * pxScale);
        var h = Math.Max(14, (b.Height + 4) * pxScale);
        var hitBox = new Border
        {
            Width = Math.Min(canvasW, w),
            Height = Math.Min(canvasH, h),
            Background = Brushes.Transparent,
            BorderBrush = block.IsModified
                ? new SolidColorBrush(Color.FromArgb(190, 16, 124, 16))
                : new SolidColorBrush(Color.FromArgb(120, 48, 112, 192)),
            BorderThickness = new Thickness(1),
            Cursor = Cursors.IBeam,
            ToolTip = block.IsModified ? "已修改 · 点击继续编辑" : "点击就地编辑此行文字"
        };

        var captured = block;
        hitBox.MouseEnter += (_, _) =>
        {
            hitBox.Background = new SolidColorBrush(Color.FromArgb(24, 0, 120, 212));
            hitBox.BorderBrush = new SolidColorBrush(Color.FromRgb(0, 120, 212));
        };
        hitBox.MouseLeave += (_, _) =>
        {
            hitBox.Background = Brushes.Transparent;
            hitBox.BorderBrush = captured.IsModified
                ? new SolidColorBrush(Color.FromArgb(190, 16, 124, 16))
                : new SolidColorBrush(Color.FromArgb(120, 48, 112, 192));
        };
        hitBox.MouseLeftButtonDown += (_, ev) =>
        {
            var point = ev.GetPosition(BlocksOverlayCanvas);
            ev.Handled = true;
            SelectBlock(captured, focusEditor: true,
                displayPoint: new Point(point.X / pxScale, point.Y / pxScale));
        };

        Canvas.SetLeft(hitBox, Math.Max(0, (b.X - 2) * pxScale));
        Canvas.SetTop(hitBox, Math.Max(0, (b.Y - 2) * pxScale));
        BlocksOverlayCanvas.Children.Add(hitBox);
    }

    private void RenderSelectedBlock(EditableTextBlock block, double pxScale, double canvasW, double canvasH)
    {
        if (block.IsScannedBlock && !block.IsNewBlock)
        {
            RenderSelectedScannedBlock(block, pxScale, canvasW, canvasH);
            return;
        }
        // 原生块沿用现有文字编辑外观；扫描块由独立透明输入控件保持原像素。
        if (!block.IsNewBlock)
        {
            var ob = block.OriginalBoundsDisplay;
            var cover = new Rectangle
            {
                Width = Math.Max(6, (ob.Width + 4) * pxScale),
                Height = Math.Max(6, (ob.Height + 4) * pxScale),
                Fill = HasOpaqueCover(block)
                    ? ToSolidBrush(block.BackgroundColorRgba!)
                    : new SolidColorBrush(Color.FromArgb(210, 255, 255, 255)),
                IsHitTestVisible = false
            };
            Canvas.SetLeft(cover, Math.Max(0, (ob.X - 2) * pxScale));
            Canvas.SetTop(cover, Math.Max(0, (ob.Y - 2) * pxScale));
            BlocksOverlayCanvas.Children.Add(cover);
        }

        var eb = block.EditedBoundsDisplay;
        var leftPx = Math.Clamp((eb.X - 2) * pxScale, 0, Math.Max(0, canvasW - 36));
        var topPx = Math.Clamp((eb.Y - 2) * pxScale, 0, Math.Max(0, canvasH - 24));
        var boxW = Math.Max(48, (eb.Width + 12) * pxScale);

        var editorBox = new TextBox
        {
            Text = block.EditedText,
            Width = boxW,
            MinHeight = Math.Max(20, eb.Height * pxScale),
            FontFamily = new FontFamily(block.SelectedFamilyName),
            FontWeight = block.IsBold ? FontWeights.Bold : FontWeights.Normal,
            FontStyle = block.IsItalic ? FontStyles.Italic : FontStyles.Normal,
            FontSize = Math.Max(4, block.FontSize * pxScale),
            Foreground = ToSolidBrush(block.ColorRgba),
            Background = new SolidColorBrush(Color.FromArgb(28, 255, 255, 255)),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(2, 1, 8, 1),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };

        editorBox.TextChanged += (_, _) =>
        {
            RecordDraftSnapshot(coalesceTyping: true);
            block.EditedText = editorBox.Text;
            UpdateModifiedSummaryOnly();
        };

        // 右侧调宽手柄
        var resizeHandle = new Border
        {
            Width = 7,
            Background = new SolidColorBrush(Color.FromRgb(0, 120, 212)),
            Cursor = Cursors.SizeWE,
            ToolTip = "左右拖动调整文本框换行宽度",
            HorizontalAlignment = HorizontalAlignment.Right,
            Opacity = 0.75
        };

        var outerGrid = new Grid();
        outerGrid.Children.Add(editorBox);
        outerGrid.Children.Add(resizeHandle);

        var activeFrame = new Border
        {
            BorderBrush = new SolidColorBrush(Color.FromRgb(0, 120, 212)),
            BorderThickness = new Thickness(1.5),
            CornerRadius = new CornerRadius(2),
            Child = outerGrid
        };

        // 顶部小拖动把手（不影响内部 TextBox 文本选中）
        var dragPill = new Border
        {
            Background = new SolidColorBrush(Color.FromRgb(0, 120, 212)),
            CornerRadius = new CornerRadius(3, 3, 0, 0),
            Padding = new Thickness(6, 1, 6, 1),
            HorizontalAlignment = HorizontalAlignment.Left,
            Cursor = Cursors.SizeAll,
            ToolTip = "拖动移动文字位置",
            Child = new TextBlock
            {
                Text = "⋮⋮ 移动",
                Foreground = Brushes.White,
                FontSize = 10,
                FontWeight = FontWeights.SemiBold
            }
        };

        var wrapper = new StackPanel();
        wrapper.Children.Add(dragPill);
        wrapper.Children.Add(activeFrame);

        dragPill.MouseLeftButtonDown += (_, ev) =>
        {
            RecordDraftSnapshot();
            ev.Handled = true;
            _isDraggingBlock = true;
            _dragStartCanvasPos = ev.GetPosition(BlocksOverlayCanvas);
            _dragStartBounds = block.EditedBoundsDisplay;
            dragPill.CaptureMouse();
        };
        dragPill.MouseMove += (_, ev) =>
        {
            if (!_isDraggingBlock || ev.LeftButton != MouseButtonState.Pressed) return;
            var cur = ev.GetPosition(BlocksOverlayCanvas);
            var dxPt = (cur.X - _dragStartCanvasPos.X) / pxScale;
            var dyPt = (cur.Y - _dragStartCanvasPos.Y) / pxScale;
            var dim = _pageDims[_currentPageIndex];
            var newX = Math.Clamp(_dragStartBounds.X + dxPt, 0, Math.Max(0, dim.WidthPt - 18));
            var newY = Math.Clamp(_dragStartBounds.Y + dyPt, 0, Math.Max(0, dim.HeightPt - 12));
            block.EditedBoundsDisplay = _dragStartBounds with { X = newX, Y = newY };
            Canvas.SetLeft(wrapper, Math.Max(0, (newX - 2) * pxScale));
            Canvas.SetTop(wrapper, Math.Max(0, (newY - 2) * pxScale - 16));
            UpdateModifiedSummaryOnly();
        };
        dragPill.MouseLeftButtonUp += (_, _) =>
        {
            if (_isDraggingBlock)
            {
                _isDraggingBlock = false;
                dragPill.ReleaseMouseCapture();
            }
        };

        resizeHandle.MouseLeftButtonDown += (_, ev) =>
        {
            RecordDraftSnapshot();
            ev.Handled = true;
            _isResizingBlock = true;
            _resizeStartCanvasX = ev.GetPosition(BlocksOverlayCanvas).X;
            _resizeStartWidthPt = block.EditedBoundsDisplay.Width;
            resizeHandle.CaptureMouse();
        };
        resizeHandle.MouseMove += (_, ev) =>
        {
            if (!_isResizingBlock || ev.LeftButton != MouseButtonState.Pressed) return;
            var curX = ev.GetPosition(BlocksOverlayCanvas).X;
            var dWidthPt = (curX - _resizeStartCanvasX) / pxScale;
            var dim = _pageDims[_currentPageIndex];
            var newW = Math.Clamp(_resizeStartWidthPt + dWidthPt, 24, Math.Max(48, dim.WidthPt - block.EditedBoundsDisplay.X));
            block.EditedBoundsDisplay = block.EditedBoundsDisplay with { Width = newW };
            editorBox.Width = Math.Max(48, (newW + 12) * pxScale);
            UpdateModifiedSummaryOnly();
        };
        resizeHandle.MouseLeftButtonUp += (_, _) =>
        {
            if (_isResizingBlock)
            {
                _isResizingBlock = false;
                resizeHandle.ReleaseMouseCapture();
            }
        };

        Canvas.SetLeft(wrapper, leftPx);
        Canvas.SetTop(wrapper, Math.Max(0, topPx - 16));
        Panel.SetZIndex(wrapper, 50);
        BlocksOverlayCanvas.Children.Add(wrapper);
        _activeTextBox = editorBox;
    }

    private void RenderSelectedScannedBlock(EditableTextBlock block, double pxScale, double canvasW, double canvasH)
    {
        var dim = _pageDims[_currentPageIndex];
        // 修复层与输入层分离；每次输入只更新本块贴片，不重建 TextBox 或打断 IME。
        var patchLayer = new Canvas { Width = canvasW, Height = canvasH, IsHitTestVisible = false };
        BlocksOverlayCanvas.Children.Add(patchLayer);
        var editor = new ScannedInlineTextEditor(block, dim.WidthPt, dim.HeightPt,
            () => RecordDraftSnapshot(coalesceTyping: true),
            () => { _refreshActiveScannedEditor?.Invoke(); UpdateModifiedSummaryOnly(); },
            message => MessageBox.Show(Window.GetWindow(this), message, "扫描文字编辑", MessageBoxButton.OK, MessageBoxImage.Warning),
            HandleGlobalUndoShortcut);
        var resizeHandle = new Border
        {
            Width = 7,
            Background = new SolidColorBrush(Color.FromRgb(37, 99, 235)),
            HorizontalAlignment = HorizontalAlignment.Right,
            Cursor = Cursors.SizeWE,
            Opacity = 0.75,
            ToolTip = "左右拖动调整宽度（将切换为字体重绘）"
        };
        var inputGrid = new Grid();
        inputGrid.Children.Add(editor);
        inputGrid.Children.Add(resizeHandle);
        var frame = new Border
        {
            BorderBrush = new SolidColorBrush(Color.FromRgb(37, 99, 235)),
            BorderThickness = new Thickness(1.5),
            CornerRadius = new CornerRadius(2),
            Child = inputGrid
        };
        var dragPill = new Border
        {
            Background = new SolidColorBrush(Color.FromRgb(37, 99, 235)),
            CornerRadius = new CornerRadius(3, 3, 0, 0),
            Padding = new Thickness(6, 1, 6, 1),
            Cursor = Cursors.SizeAll,
            ToolTip = "拖动移动文字位置（将切换为字体重绘）",
            Child = new TextBlock { Text = "⋮⋮ 移动", Foreground = Brushes.White, FontSize = 10, FontWeight = FontWeights.SemiBold }
        };
        Panel.SetZIndex(frame, 50);
        Panel.SetZIndex(dragPill, 51);
        BlocksOverlayCanvas.Children.Add(frame);
        BlocksOverlayCanvas.Children.Add(dragPill);
        _activeTextBox = editor.Input;
        _activeScannedEditor = editor;

        void Refresh()
        {
            patchLayer.Children.Clear();
            if (block.PreservesScannedPixels)
                AddScannedDeletionPreview(block, pxScale, patchLayer);
            else
                AddScannedRepairPreview(block, pxScale, patchLayer);
            var b = block.EditedBoundsDisplay;
            double left = Math.Clamp((b.X - 2) * pxScale, 0, Math.Max(0, canvasW - 36));
            double top = Math.Clamp((b.Y - 2) * pxScale, 0, Math.Max(0, canvasH - 24));
            Canvas.SetLeft(frame, left);
            Canvas.SetTop(frame, top);
            Canvas.SetLeft(dragPill, left);
            Canvas.SetTop(dragPill, Math.Max(0, top - 16));
            editor.RefreshAppearance(pxScale, new Point((left + 1.5) / pxScale, (top + 1.5) / pxScale),
                Math.Max(48, (b.Width + 12) * pxScale));
        }
        _refreshActiveScannedEditor = Refresh;
        Refresh();

        dragPill.MouseLeftButtonDown += (_, e) =>
        {
            RecordDraftSnapshot();
            e.Handled = true;
            _isDraggingBlock = true;
            _dragStartCanvasPos = e.GetPosition(BlocksOverlayCanvas);
            _dragStartBounds = block.EditedBoundsDisplay;
            dragPill.CaptureMouse();
        };
        dragPill.MouseMove += (_, e) =>
        {
            if (!_isDraggingBlock || e.LeftButton != MouseButtonState.Pressed) return;
            var p = e.GetPosition(BlocksOverlayCanvas);
            block.EditedBoundsDisplay = _dragStartBounds with
            {
                X = Math.Clamp(_dragStartBounds.X + (p.X - _dragStartCanvasPos.X) / pxScale, 0, Math.Max(0, dim.WidthPt - 18)),
                Y = Math.Clamp(_dragStartBounds.Y + (p.Y - _dragStartCanvasPos.Y) / pxScale, 0, Math.Max(0, dim.HeightPt - 12))
            };
            Refresh();
            UpdateModifiedSummaryOnly();
        };
        dragPill.MouseLeftButtonUp += (_, e) =>
        {
            _isDraggingBlock = false;
            dragPill.ReleaseMouseCapture();
            e.Handled = true;
        };
        dragPill.LostMouseCapture += (_, _) => _isDraggingBlock = false;
        resizeHandle.MouseLeftButtonDown += (_, e) =>
        {
            RecordDraftSnapshot();
            e.Handled = true;
            _isResizingBlock = true;
            _resizeStartCanvasX = e.GetPosition(BlocksOverlayCanvas).X;
            _resizeStartWidthPt = block.EditedBoundsDisplay.Width;
            resizeHandle.CaptureMouse();
        };
        resizeHandle.MouseMove += (_, e) =>
        {
            if (!_isResizingBlock || e.LeftButton != MouseButtonState.Pressed) return;
            double delta = (e.GetPosition(BlocksOverlayCanvas).X - _resizeStartCanvasX) / pxScale;
            block.EditedBoundsDisplay = block.EditedBoundsDisplay with
            {
                Width = Math.Clamp(_resizeStartWidthPt + delta, 24, Math.Max(48, dim.WidthPt - block.EditedBoundsDisplay.X))
            };
            Refresh();
            UpdateModifiedSummaryOnly();
        };
        resizeHandle.MouseLeftButtonUp += (_, e) =>
        {
            _isResizingBlock = false;
            resizeHandle.ReleaseMouseCapture();
            e.Handled = true;
        };
        resizeHandle.LostMouseCapture += (_, _) => _isResizingBlock = false;
    }

    private void AddScannedDeletionPreview(EditableTextBlock block, double pxScale, Canvas? target = null)
    {
        if (!block.IsModified) return;
        try
        {
            var dim = _pageDims[_currentPageIndex];
            foreach (var rect in block.GetPureDeletionPatchRects(dim.WidthPt, dim.HeightPt))
                AddScannedRepairPreviewRect(block.Id, rect, pxScale, target);
        }
        catch (PdfEngineException ex)
        {
            // 缺少可靠框时禁止静默整行重绘，保存前的 Core 校验也会拒绝不安全擦除。
            ScanBannerTitleText.Text = "无法安全预览局部删除";
            ScanBannerDetailText.Text = ex.Message;
            ScanBannerBorder.Visibility = Visibility.Visible;
        }
    }

    private void AddScannedRepairPreview(EditableTextBlock block, double pxScale, Canvas? target = null)
    {
        var r = block.ErasePatchRect ?? new PdfRectPt(
            block.OriginalBoundsDisplay.X - 2, block.OriginalBoundsDisplay.Y - 2,
            block.OriginalBoundsDisplay.Width + 4, block.OriginalBoundsDisplay.Height + 4);
        AddScannedRepairPreviewRect(block.Id, r, pxScale, target);
    }

    private void AddScannedRepairPreviewRect(Guid blockId, PdfRectPt r, double pxScale, Canvas? target = null)
    {
        const double previewDpi = ScannedTextEditSupport.PatchDpi;
        double ppPt = previewDpi / 72.0;
        string cacheKey = $"{blockId:N}:{_currentPageIndex}:{r.X:F1},{r.Y:F1},{r.Width:F1},{r.Height:F1}";

        if (!_repairedPatchImageCache.TryGetValue(cacheKey, out var src) || src == null)
        {
            try
            {
                var dim = _pageDims[_currentPageIndex];
                if (_cachedPreviewPageBgra is null || _cachedPreviewPageIndex != _currentPageIndex || !string.Equals(_cachedPreviewPath, _activePath, StringComparison.Ordinal))
                {
                    _cachedPreviewPageBgra = PdfRenderService.RenderPageToBgra(_activePath, _currentPageIndex, dpi: previewDpi, false, false, 12000, _password);
                    _cachedPreviewPageIndex = _currentPageIndex;
                    _cachedPreviewPath = _activePath;
                }
                var fullBmp = _cachedPreviewPageBgra;
                double sX = (double)fullBmp.Width / Math.Max(1, dim.WidthPt);
                double sY = (double)fullBmp.Height / Math.Max(1, dim.HeightPt);
                int ox0 = Math.Clamp((int)Math.Floor(r.X * sX), 0, fullBmp.Width - 1);
                int oy0 = Math.Clamp((int)Math.Floor(r.Y * sY), 0, fullBmp.Height - 1);
                int ox1 = Math.Clamp((int)Math.Ceiling((r.X + r.Width) * sX), ox0 + 1, fullBmp.Width);
                int oy1 = Math.Clamp((int)Math.Ceiling((r.Y + r.Height) * sY), oy0 + 1, fullBmp.Height);
                int pw = ox1 - ox0, ph = oy1 - oy0;
                var local = new byte[pw * ph * 4];
                for (int y = 0; y < ph; y++) Buffer.BlockCopy(fullBmp.BgraPixels, (oy0 + y) * fullBmp.Stride + ox0 * 4, local, y * pw * 4, pw * 4);
                ScannedTextEditSupport.RepairBgraInPlace(local, pw, ph, fullBmp.BgraPixels, fullBmp.Width, fullBmp.Height, fullBmp.Stride, ox0, oy0);
                var wb = BitmapSource.Create(pw, ph, previewDpi, previewDpi, PixelFormats.Bgra32, null, local, pw * 4);
                wb.Freeze();
                src = wb;
                if (_repairedPatchImageCache.Count > 120) _repairedPatchImageCache.Clear();
                _repairedPatchImageCache[cacheKey] = src;
            }
            catch
            {
                return;
            }
        }

        var img = new Image
        {
            Source = src,
            Stretch = Stretch.Fill,
            IsHitTestVisible = false
        };
        RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
        // RenderPageToBgra 可能触及 maxDimension；按实际位图比例反算位置，避免缩放偏移碰到存活字。
        var pageDim = _pageDims[_currentPageIndex];
        var cached = _cachedPreviewPageBgra;
        double actualScaleX = cached is not null ? cached.Width / Math.Max(1, pageDim.WidthPt) : ppPt;
        double actualScaleY = cached is not null ? cached.Height / Math.Max(1, pageDim.HeightPt) : ppPt;
        double drawX = Math.Max(0, Math.Floor(r.X * actualScaleX)) / actualScaleX;
        double drawY = Math.Max(0, Math.Floor(r.Y * actualScaleY)) / actualScaleY;
        img.Width = (src is BitmapSource patch ? patch.PixelWidth / actualScaleX : r.Width) * pxScale;
        img.Height = (src is BitmapSource patchHeight ? patchHeight.PixelHeight / actualScaleY : r.Height) * pxScale;
        img.Clip = new RectangleGeometry(new Rect(
            Math.Max(0, (r.X - drawX) * pxScale), Math.Max(0, (r.Y - drawY) * pxScale),
            Math.Max(0, r.Width * pxScale), Math.Max(0, r.Height * pxScale)));
        Canvas.SetLeft(img, drawX * pxScale);
        Canvas.SetTop(img, drawY * pxScale);
        (target ?? BlocksOverlayCanvas).Children.Add(img);
    }

    private void SelectBlock(EditableTextBlock? block, bool focusEditor, Point? displayPoint = null)
    {
        _selectedBlock = block;
        RebuildCanvasOverlays();
        if (focusEditor && _activeTextBox is not null)
        {
            var input = _activeTextBox;
            var scannedEditor = _activeScannedEditor;
            Dispatcher.BeginInvoke(() =>
            {
                if (!ReferenceEquals(_activeTextBox, input)) return;
                input.Focus();
                if (_selectedBlock?.IsNewBlock == true)
                {
                    input.SelectAll();
                }
                else if (scannedEditor is not null && displayPoint is { } point && block?.PreservesScannedPixels == true)
                {
                    scannedEditor.SelectAtDisplayPoint(point);
                }
                else
                {
                    input.CaretIndex = input.Text.Length;
                }
            });
        }
    }

    private void SyncInspectorFromSelection()
    {
        var b = _selectedBlock;
        if (b is null || b.IsDeleted)
        {
            NoSelectionHintText.Visibility = Visibility.Visible;
            InspectorPanel.Visibility = Visibility.Collapsed;
            return;
        }

        NoSelectionHintText.Visibility = Visibility.Collapsed;
        InspectorPanel.Visibility = Visibility.Visible;

        _suppressInspectorEvents = true;
        try
        {
            var isExact = b.FontMatch.Quality == FontMatchQuality.Exact;
            MatchQualityText.Text = b.FontMatch.Quality.DisplayBadge();
            MatchQualityBadge.Background = isExact
                ? new SolidColorBrush(Color.FromRgb(223, 246, 221))
                : new SolidColorBrush(Color.FromRgb(255, 244, 206));
            MatchQualityBadge.ToolTip = b.FontMatch.Reason;
            MatchQualityText.Foreground = isExact
                ? new SolidColorBrush(Color.FromRgb(16, 124, 16))
                : new SolidColorBrush(Color.FromRgb(157, 93, 0));

            OriginalFontLabel.Text = b.IsNewBlock ? "新建文本块" : $"原字体：{b.OriginalPdfFontName}";
            OriginalFontLabel.ToolTip = b.FontMatch.Reason;

            FontFamilyCombo.SelectedValue = b.SelectedFamilyName;
            if (FontFamilyCombo.SelectedItem is null && FontFamilyCombo.Items.Count > 0)
            {
                FontFamilyCombo.SelectedIndex = 0;
            }

            BtnBold.IsChecked = b.IsBold;
            BtnItalic.IsChecked = b.IsItalic;
            FontSizeCombo.Text = Math.Round(b.FontSize, 1).ToString(CultureInfo.InvariantCulture);

            var brush = ToSolidBrush(b.ColorRgba);
            TextColorSwatch.Background = brush;
            SyncColorPopupControls(b.ColorRgba);

            if (b.BackgroundColorRgba is { Length: >= 4 } bg && bg[3] <= 0.01)
            {
                BgCoverCombo.SelectedIndex = 2;
            }
            else if (b.BackgroundColorRgba is { Length: >= 3 } bgW && bgW[0] > 0.99 && bgW[1] > 0.99 && bgW[2] > 0.99)
            {
                BgCoverCombo.SelectedIndex = 1;
            }
            else
            {
                BgCoverCombo.SelectedIndex = 0;
            }

            BtnResetBlock.IsEnabled = !b.IsNewBlock && b.IsModified;
        }
        finally
        {
            _suppressInspectorEvents = false;
        }
    }

    private void SyncColorPopupControls(double[] rgba)
    {
        _suppressColorEvents = true;
        try
        {
            var r = (byte)Math.Clamp((int)Math.Round(rgba[0] * 255), 0, 255);
            var g = (byte)Math.Clamp((int)Math.Round(rgba[1] * 255), 0, 255);
            var b = (byte)Math.Clamp((int)Math.Round(rgba[2] * 255), 0, 255);
            SliderR.Value = r;
            SliderG.Value = g;
            SliderB.Value = b;
            LabelR.Text = r.ToString(CultureInfo.InvariantCulture);
            LabelG.Text = g.ToString(CultureInfo.InvariantCulture);
            LabelB.Text = b.ToString(CultureInfo.InvariantCulture);
            HexColorBox.Text = $"#{r:X2}{g:X2}{b:X2}";
            CustomColorPreview.Background = new SolidColorBrush(Color.FromRgb(r, g, b));
        }
        finally
        {
            _suppressColorEvents = false;
        }
    }

    private void ApplySelectedBlockColor(byte r, byte g, byte b)
    {
        if (_selectedBlock is null) return;
        RecordDraftSnapshot(coalesceTyping: true);
        _selectedBlock.ColorRgba = [r / 255.0, g / 255.0, b / 255.0, 1.0];
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        TextColorSwatch.Background = brush;
        if (_activeScannedEditor is not null)
        {
            _refreshActiveScannedEditor?.Invoke();
        }
        else if (_activeTextBox is not null)
        {
            _activeTextBox.Foreground = brush;
        }
        SyncColorPopupControls(_selectedBlock.ColorRgba);
        UpdateModifiedSummaryOnly();
    }

    private void UpdateModifiedSummaryOnly()
    {
        UpdateUndoRedoButtons();
        var cnt = TotalModifiedCount;
        ModifiedCountText.Text = $"已修改 {cnt} 处";
        BtnResetBlock.IsEnabled = _selectedBlock is not null && !_selectedBlock.IsNewBlock && _selectedBlock.IsModified;
    }

    private void UpdateChrome()
    {
        PageStatusText.Text = $"第 {_currentPageIndex + 1} / {Math.Max(1, _pageCount)} 页";
        BtnPrevPage.IsEnabled = _currentPageIndex > 0;
        BtnNextPage.IsEnabled = _currentPageIndex < _pageCount - 1;
        EditorZoomText.Text = $"{(int)Math.Round(_editorZoom * 100)}%";
        UpdateModifiedSummaryOnly();
        UpdateUndoRedoButtons();
        UpdateScanBanner();
    }

    private void UpdateScanBanner()
    {
        if (ScanBannerBorder is null) return;
        if (!_scanInfoByPage.TryGetValue(_currentPageIndex, out var info) || (!info.IsScannedPage && !info.IsMixedPage))
        {
            ScanBannerBorder.Visibility = Visibility.Collapsed;
            return;
        }
        var parts = new List<string>();
        if (info.LowConfidenceCount > 0) parts.Add($"{info.LowConfidenceCount} 处识别置信度较低，请核对文字");
        if (info.ComplexBackgroundCount > 0) parts.Add($"{info.ComplexBackgroundCount} 处背景较复杂（印章/彩色底纹），修改时请检查字色与背景");
        if (info.IsScannedPage)
        {
            ScanBannerTitleText.Text = info.FailureMessage is not null
                ? $"扫描件编辑：{info.FailureMessage.Split('（')[0]}（可点击下方文字或「添加文字」）"
                : $"扫描件智能编辑：本地 OCR 已识别 {info.OcrLineCount} 行文字，已自动匹配近原字体、字号、字重与墨色";
            ScanBannerDetailText.Text = info.FailureMessage ?? (parts.Count > 0
                ? string.Join("；", parts)
                : "直接点击文字修改、拖动移动；应用时会按纸张底纹修复原字区域，完整保留表格线与印章，未识别到文字时可手动添加。");
        }
        else
        {
            ScanBannerTitleText.Text = $"混合页编辑：已合并 {info.OcrLineCount} 行扫描区域 OCR 文字与原有文本层（自动去重）";
            ScanBannerDetailText.Text = parts.Count > 0 ? string.Join("；", parts) : "扫描区域与原有文字互不重叠，点击对应虚线框即可编辑。";
        }
        if (info.ComplexBackgroundCount > 0 || info.LowConfidenceCount > 0 || info.FailureMessage is not null)
        {
            ScanBannerBorder.Background = new SolidColorBrush(Color.FromRgb(255, 251, 235));
            ScanBannerTitleText.Foreground = new SolidColorBrush(Color.FromRgb(180, 83, 9));
        }
        else
        {
            ScanBannerBorder.Background = new SolidColorBrush(Color.FromRgb(239, 246, 255));
            ScanBannerTitleText.Foreground = new SolidColorBrush(Color.FromRgb(29, 78, 216));
        }
        ScanBannerBorder.Visibility = Visibility.Visible;
    }

    private void OnCanvasBackgroundMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (_selectedBlock is not null)
        {
            SelectBlock(null, focusEditor: false);
        }
    }

    private void OnPrevPageClick(object sender, RoutedEventArgs e) => NavigateToPage(_currentPageIndex - 1);
    private void OnNextPageClick(object sender, RoutedEventArgs e) => NavigateToPage(_currentPageIndex + 1);

    private void OnEditorZoomInClick(object sender, RoutedEventArgs e) => SetEditorZoom(_editorZoom * 1.25);
    private void OnEditorZoomOutClick(object sender, RoutedEventArgs e) => SetEditorZoom(_editorZoom / 1.25);

    public void StepZoom(double factor) => SetEditorZoom(_editorZoom * factor);

    public void SetEditorZoom(double zoom)
    {
        _editorZoom = Math.Clamp(zoom, 0.5, 16.0);
        UpdateChrome();
        _ = LoadPageAsync(_currentPageIndex);
    }

    private void OnEditorPreviewMouseWheel(object sender, MouseWheelEventArgs e)
    {
        if ((Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Alt)) != 0)
        {
            e.Handled = true;
            SetEditorZoom(_editorZoom * (e.Delta > 0 ? 1.15 : 1.0 / 1.15));
        }
    }

    private void OnAddTextBlockClick(object sender, RoutedEventArgs e)
    {
        RecordDraftSnapshot();
        if (_pageCount <= 0 || _currentPageIndex >= _pageDims.Count) return;
        var dim = _pageDims[_currentPageIndex];
        var boxW = Math.Clamp(dim.WidthPt * 0.45, 120, 280);
        var bounds = new PdfRectPt(dim.WidthPt * 0.25, dim.HeightPt * 0.28, boxW, 24);
        var match = WindowsFontMatcher.Match("Microsoft YaHei", null, "新增文字");

        var created = new EditableTextBlock
        {
            PageIndex = _currentPageIndex,
            OriginalText = string.Empty,
            EditedText = "双击或输入文字",
            OriginalBoundsDisplay = bounds,
            EditedBoundsDisplay = bounds,
            OriginalPdfFontName = match.MatchedFamilyName,
            FontMatch = match,
            SelectedFamilyName = match.MatchedFamilyName,
            IsBold = false,
            IsItalic = false,
            OriginalFontSize = 16,
            FontSize = 16,
            OriginalColorRgba = [0, 0, 0, 1],
            ColorRgba = [0, 0, 0, 1],
            OriginalBackgroundColorRgba = [0, 0, 0, 0],
            BackgroundColorRgba = [0, 0, 0, 0],
            IsNewBlock = true,
            IsDeleted = false
        };

        if (!_blocksByPage.TryGetValue(_currentPageIndex, out var list))
        {
            list = [];
            _blocksByPage[_currentPageIndex] = list;
        }
        list.Add(created);
        SelectBlock(created, focusEditor: true);
        UpdateModifiedSummaryOnly();
    }

    private void OnFontFamilyChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressInspectorEvents || _selectedBlock is null) return;
        if (FontFamilyCombo.SelectedValue is string fam && !string.IsNullOrWhiteSpace(fam))
        {
            RecordDraftSnapshot();
            _selectedBlock.SelectedFamilyName = fam;
            if (_activeScannedEditor is not null)
            {
                _refreshActiveScannedEditor?.Invoke();
            }
            else if (_activeTextBox is not null)
            {
                _activeTextBox.FontFamily = new FontFamily(fam);
            }
            UpdateModifiedSummaryOnly();
        }
    }

    private void OnBoldOrItalicToggled(object sender, RoutedEventArgs e)
    {
        if (_suppressInspectorEvents || _selectedBlock is null) return;
        RecordDraftSnapshot();
        _selectedBlock.IsBold = BtnBold.IsChecked == true;
        _selectedBlock.IsItalic = BtnItalic.IsChecked == true;
        if (_activeScannedEditor is not null)
        {
            _refreshActiveScannedEditor?.Invoke();
        }
        else if (_activeTextBox is not null)
        {
            _activeTextBox.FontWeight = _selectedBlock.IsBold ? FontWeights.Bold : FontWeights.Normal;
            _activeTextBox.FontStyle = _selectedBlock.IsItalic ? FontStyles.Italic : FontStyles.Normal;
        }
        UpdateModifiedSummaryOnly();
    }

    private void ApplyFontSize(double sizePt)
    {
        if (_selectedBlock is null) return;
        RecordDraftSnapshot(coalesceTyping: true);
        _selectedBlock.FontSize = Math.Clamp(sizePt, 6.0, 144.0);
        if (_activeScannedEditor is not null)
        {
            _refreshActiveScannedEditor?.Invoke();
        }
        else if (_activeTextBox is not null)
        {
            var pxScale = (96.0 / 72.0) * _editorZoom;
            _activeTextBox.FontSize = Math.Max(4, _selectedBlock.FontSize * pxScale);
        }
        _suppressInspectorEvents = true;
        FontSizeCombo.Text = Math.Round(_selectedBlock.FontSize, 1).ToString(CultureInfo.InvariantCulture);
        _suppressInspectorEvents = false;
        UpdateModifiedSummaryOnly();
    }

    private void OnFontSizeDownClick(object sender, RoutedEventArgs e)
    {
        if (_selectedBlock is not null) ApplyFontSize(_selectedBlock.FontSize - 1);
    }

    private void OnFontSizeUpClick(object sender, RoutedEventArgs e)
    {
        if (_selectedBlock is not null) ApplyFontSize(_selectedBlock.FontSize + 1);
    }

    private void OnFontSizeComboChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressInspectorEvents || _selectedBlock is null) return;
        if (FontSizeCombo.SelectedItem is string s && double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var val))
        {
            ApplyFontSize(val);
        }
    }

    private void CommitOrRevertFontSizeInput()
    {
        if (_selectedBlock is null) return;
        var raw = FontSizeCombo.Text.Trim().Replace("pt", "", StringComparison.OrdinalIgnoreCase).Trim();
        if (double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out var val) && !double.IsNaN(val) && !double.IsInfinity(val))
        {
            ApplyFontSize(Math.Round(val, 1));
        }
        else
        {
            _suppressInspectorEvents = true;
            FontSizeCombo.Text = Math.Round(_selectedBlock.FontSize, 1).ToString(CultureInfo.InvariantCulture);
            _suppressInspectorEvents = false;
        }
    }

    private void OnFontSizeComboLostFocus(object sender, RoutedEventArgs e)
    {
        if (_suppressInspectorEvents || _selectedBlock is null) return;
        CommitOrRevertFontSizeInput();
    }

    private void OnFontSizeComboKeyDown(object sender, KeyEventArgs e)
    {
        if (_selectedBlock is null) return;
        if (e.Key == Key.Enter)
        {
            CommitOrRevertFontSizeInput();
            e.Handled = true;
        }
        else if (e.Key == Key.Escape)
        {
            _suppressInspectorEvents = true;
            FontSizeCombo.Text = Math.Round(_selectedBlock.FontSize, 1).ToString(CultureInfo.InvariantCulture);
            _suppressInspectorEvents = false;
            e.Handled = true;
        }
    }

    private void OnOpenColorPopupClick(object sender, RoutedEventArgs e) =>
        ColorPopup.IsOpen = !ColorPopup.IsOpen;

    private void OnRgbSliderChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_suppressColorEvents || _selectedBlock is null) return;
        ApplySelectedBlockColor((byte)SliderR.Value, (byte)SliderG.Value, (byte)SliderB.Value);
    }

    private void OnHexBoxKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            OnApplyHexColorClick(sender, e);
            e.Handled = true;
        }
    }

    private void OnApplyHexColorClick(object sender, RoutedEventArgs e)
    {
        var hex = HexColorBox.Text.Trim().TrimStart('#');
        if (hex.Length == 6 && int.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var rgb))
        {
            var r = (byte)((rgb >> 16) & 0xFF);
            var g = (byte)((rgb >> 8) & 0xFF);
            var b = (byte)(rgb & 0xFF);
            ApplySelectedBlockColor(r, g, b);
            ColorPopup.IsOpen = false;
        }
    }

    private void OnBgCoverChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressInspectorEvents || _selectedBlock is null) return;
        RecordDraftSnapshot();
        var tag = (BgCoverCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        _selectedBlock.BackgroundColorRgba = tag switch
        {
            "white" => [1, 1, 1, 1],
            "transparent" => [0, 0, 0, 0],
            _ => [.. _selectedBlock.OriginalBackgroundColorRgba]
        };
        if (_activeScannedEditor is not null) _refreshActiveScannedEditor?.Invoke();
        else RebuildCanvasOverlays();
        UpdateModifiedSummaryOnly();
    }

    private void OnResetBlockClick(object sender, RoutedEventArgs e)
    {
        if (_selectedBlock is null || _selectedBlock.IsNewBlock) return;
        RecordDraftSnapshot();
        _selectedBlock.ResetToOriginal();
        RebuildCanvasOverlays();
        UpdateModifiedSummaryOnly();
    }

    private void OnDeleteBlockClick(object sender, RoutedEventArgs e)
    {
        if (_selectedBlock is null) return;
        RecordDraftSnapshot();
        if (_selectedBlock.IsNewBlock && _blocksByPage.TryGetValue(_currentPageIndex, out var list))
        {
            list.Remove(_selectedBlock);
        }
        else
        {
            _selectedBlock.IsDeleted = true;
        }
        _selectedBlock = null;
        _activeTextBox = null;
        RebuildCanvasOverlays();
        UpdateModifiedSummaryOnly();
    }

    private void OnCancelClick(object sender, RoutedEventArgs e)
    {
        if (ConfirmDiscardIfDirty())
        {
            ResetState();
            CancelRequested?.Invoke();
        }
    }

    public bool ConfirmDiscardIfDirty()
    {
        var cnt = TotalModifiedCount;
        if (cnt <= 0) return true;
        var ans = MessageBox.Show(
            Window.GetWindow(this),
            $"当前有 {cnt} 处文字修改尚未应用，是否放弃并退出文字编辑？",
            "放弃文字修改",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning);
        return ans == MessageBoxResult.Yes;
    }

    private void OnApplyClick(object sender, RoutedEventArgs e)
    {
        if (TotalModifiedCount == 0)
        {
            MessageBox.Show(Window.GetWindow(this), "还没有修改或添加任何文字。", "编辑 PDF 文字", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }

        var snapshot = _blocksByPage
            .Where(kv => kv.Value.Any(b => b.IsModified))
            .ToDictionary(kv => kv.Key, kv => (IReadOnlyList<EditableTextBlock>)kv.Value.ToList());
        ApplyRequested?.Invoke(snapshot, ChkRemoveUnderlying.IsChecked == true);
    }

    private static bool HasOpaqueCover(EditableTextBlock b) =>
        b.BackgroundColorRgba is { Length: >= 3 } bg && (bg.Length < 4 || bg[3] > 0.01);

    private static SolidColorBrush ToSolidBrush(double[] rgba)
    {
        if (rgba.Length < 3) return Brushes.Black;
        var a = (byte)Math.Clamp((int)Math.Round((rgba.Length >= 4 ? rgba[3] : 1.0) * 255), 0, 255);
        var r = (byte)Math.Clamp((int)Math.Round(rgba[0] * 255), 0, 255);
        var g = (byte)Math.Clamp((int)Math.Round(rgba[1] * 255), 0, 255);
        var b = (byte)Math.Clamp((int)Math.Round(rgba[2] * 255), 0, 255);
        return new SolidColorBrush(Color.FromArgb(a, r, g, b));
    }
}
