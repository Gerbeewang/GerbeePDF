// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.Specialized;
using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using GerbeePDF.Core;
using GerbeePDF.Core.TextSelection;
using GerbeePDF.Desktop.Controls;
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Ocr;
using Microsoft.Win32;
using Wpf.Ui.Controls;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using Image = System.Windows.Controls.Image;
using MenuItem = System.Windows.Controls.MenuItem;
using MessageBox = System.Windows.MessageBox;
using MessageBoxButton = System.Windows.MessageBoxButton;
using MessageBoxResult = System.Windows.MessageBoxResult;
using Path = System.IO.Path;
using TextBlock = System.Windows.Controls.TextBlock;

namespace GerbeePDF.Desktop;

public partial class MainWindow : FluentWindow
{
    private readonly DocumentSessionManager _session = new();
    private readonly AppUserPreferences _prefs = new();

    private IReadOnlyList<PageDimensionInfo> _pageDims = Array.Empty<PageDimensionInfo>();
    private int _pageCount;
    private int _currentPageIndex;
    private double _zoom = 1.0;
    private bool _isOrganizerMode;
    private bool _isTextEditMode;
    private bool _sidebarVisible = true;
    private bool _isBusy;

    // 抓手平移画布状态
    private bool _isHandPanMode;
    private bool _isSpaceHeld;
    private bool _isPanningReader;
    private Point _panStartPoint;
    private double _panStartHOffset;
    private double _panStartVOffset;

    // 多选页（侧栏 & 组织视图共用）
    private readonly HashSet<int> _selectedPages = new();
    private int? _selectionAnchor;

    // 侧栏缩略图与页间插入指示条（0.._pageCount）
    private readonly List<Border> _thumbCards = new();
    private readonly List<Image> _thumbImages = new();
    private readonly List<Border> _thumbRestingLines = new();
    private readonly List<Grid> _thumbActiveBars = new();
    private int _activeSidebarDropSlot = -1;

    // 组织网格卡片与插入槽
    private readonly List<Border> _organizerCards = new();
    private int _activeOrganizerDropSlot = -1;

    // 渲染与搜索状态
    private CancellationTokenSource? _renderCts;
    private CancellationTokenSource? _thumbCts;
    private readonly List<Border> _readerPageContainers = new();
    private readonly List<Canvas> _readerHighlightLayers = new();
    private readonly List<Image> _readerPageImages = new();
    private IReadOnlyList<SearchHit> _searchHits = Array.Empty<SearchHit>();
    private int _currentHitIndex = -1;

    // Issue #29：透明文本选择层（只读覆盖层，不改 PDF 内容/字体/排版）
    private readonly List<SelectionVisual> _readerSelectionVisuals = new();
    private readonly List<PageTextHitLayer> _readerHitLayers = new();
    private PageTextLayerManager? _textLayerManager;
    private readonly TextSelectionModel _textSelection = new();
    private bool _selectionPressActive;
    private int _selectionPressPage = -1;
    private bool _selectionPressHadSelection;
    private DispatcherTimer? _autoScrollTimer;
    private Point _autoScrollLastPoint;
    private bool _autoScrollActive;
    private readonly Dictionary<int, SelectionVisual> _selectionVisualByPage = new();
    private readonly Dictionary<int, PageTextHitLayer> _hitLayerByPage = new();
    private PageTextLayerState? _lastTextLayerState;
    private int _lastHoverPageIndex = -1;
    private readonly HashSet<int> _lastSelectionPages = new();
    private bool _selectAllRequested;

    // 拖拽调序 / 拖出提取临时目录
    private Point _dragStartPoint;
    private int _dragCandidateIndex = -1;
    private bool _dragCollapseMultiOnClickUp;
    private bool _isDraggingPagesSession;
    private readonly List<string> _dragExtractTempDirs = new();

    // 左下角仿 Adobe 尺寸浮层计时器
    private readonly DispatcherTimer _hudHideTimer;
    private bool _hudHovered;

    // 全屏恢复状态
    private bool _isFullScreen;
    private WindowState _savedWindowState;
    private WindowStyle _savedWindowStyle;
    private ResizeMode _savedResizeMode;
    private Rect _savedBounds;

    public MainWindow()
    {
        InitializeComponent();
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";
        WelcomeVersionText.Text = $"版本 v{GerbeeAppInfo.Version} · Windows x64 · {mode}";
        StatusRightText.Text = $"v{GerbeeAppInfo.Version} · {mode}";

        _hudHideTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1600) };
        _hudHideTimer.Tick += (_, _) =>
        {
            _hudHideTimer.Stop();
            if (!_hudHovered) PageDimHud.Visibility = Visibility.Collapsed;
        };

        TextEditorControl.ApplyRequested += OnTextEditorApplyRequested;
        TextEditorControl.CancelRequested += ExitTextEditMode;
        TextEditorControl.PageChanged += idx =>
        {
            if (!_isTextEditMode) return;
            _currentPageIndex = Math.Clamp(idx, 0, Math.Max(0, _pageCount - 1));
            _selectedPages.Clear();
            _selectedPages.Add(_currentPageIndex);
            _selectionAnchor = _currentPageIndex;
            UpdateCurrentPageDisplays(flashHud: false);
        };

        UpdateChromeState();
    }

    // MARK: - 外部命令行 / 资源管理器右键菜单入口

    public void HandleExternalArgs(string[] args)
    {
        if (args.Length == 0) return;

        string? action = null;
        var files = new List<string>();
        for (var i = 0; i < args.Length; i++)
        {
            if (args[i].Equals("--action", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
            {
                action = args[++i].ToLowerInvariant();
            }
            else if (File.Exists(args[i]))
            {
                files.Add(args[i]);
            }
        }

        if (files.Count == 0) return;

        switch (action)
        {
            case "compress":
                RunQuickCompressFromShell(files[0]);
                break;
            case "images":
                RunQuickExportImagesFromShell(files[0]);
                break;
            case "merge":
                ShowMergeWithInitialFiles(files);
                break;
            default:
                if (files.Count > 1)
                {
                    ShowMergeWithInitialFiles(files);
                }
                else
                {
                    OpenPathAsync(files[0]);
                }
                break;
        }
    }

    private void RunQuickCompressFromShell(string pdfPath)
    {
        var outPath = OutputNaming.UniqueBasedOn(pdfPath, "-压缩");
        _ = RunBusyTaskAsync("正在快速压缩 PDF（均衡档）…", async progress =>
        {
            var r = await Task.Run(() => PdfDocumentOperations.Compress(
                new CompressionRequest(pdfPath, outPath, CompressionPreset.Balanced, null, true, true, null), progress));
            return r;
        }, r =>
        {
            OpenPathAsync(outPath);
            SetStatus($"压缩完成：{ByteSizeFormatter.Format(r.OriginalBytes)} → {ByteSizeFormatter.Format(r.CompressedBytes)}（节省 {r.SavedPercent:F1}%）");
            DialogHelpers.RevealInExplorer(outPath);
        });
    }

    private void RunQuickExportImagesFromShell(string pdfPath)
    {
        var outDir = OutputNaming.UniqueDirectory(
            Path.GetDirectoryName(pdfPath) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop),
            Path.GetFileNameWithoutExtension(pdfPath) + "-图片");
        _ = RunBusyTaskAsync("正在导出 PNG 图片…", async progress =>
        {
            return await Task.Run(() => PdfRenderService.ExportImages(
                pdfPath,
                new ExportImageOptions(outDir, _prefs.DefaultExportDpi, ExportImageFormat.Png, 0.85, null, Path.GetFileNameWithoutExtension(pdfPath)),
                null,
                progress));
        }, imgs =>
        {
            SetStatus($"已导出 {imgs.Count} 张图片到 {outDir}");
            DialogHelpers.RevealInExplorer(outDir);
        });
    }

    // MARK: - 打开 / 保存 / 撤销 / 重做

    private bool ConfirmDiscardIfDirty()
    {
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return false;
            TextEditorControl.ResetState();
            _isTextEditMode = false;
        }
        if (!_session.HasUnsavedChanges) return true;
        var ans = MessageBox.Show(
            this,
            $"「{_session.DisplayFileName}」有尚未保存的修改，是否先保存？",
            "未保存的修改",
            MessageBoxButton.YesNoCancel,
            MessageBoxImage.Warning);

        if (ans == MessageBoxResult.Cancel) return false;
        if (ans == MessageBoxResult.Yes) return PerformSave(saveAs: false);
        return true;
    }

    private void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        if (!ConfirmDiscardIfDirty())
        {
            e.Cancel = true;
            return;
        }
        _renderCts?.Cancel();
        _thumbCts?.Cancel();
        StopAutoScroll();
        _textLayerManager?.Dispose();
        _textLayerManager = null;
        TextEditorControl.ResetState();
        CleanupDragTempDirs();
        _session.Dispose();
    }

    private void CleanupDragTempDirs()
    {
        foreach (var dir in _dragExtractTempDirs)
        {
            try
            {
                if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
            }
            catch { }
        }
        _dragExtractTempDirs.Clear();
    }

    private void OnOpenClick(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFileDialog
        {
            Title = "打开 PDF、图片或可导入文档",
            Filter = "所有支持文件 (*.pdf;*.jpg;*.jpeg;*.png;*.bmp;*.tif;*.tiff;*.webp;*.md;*.txt;*.html;*.htm;*.rtf;*.docx;*.doc;*.odt)|*.pdf;*.jpg;*.jpeg;*.png;*.bmp;*.tif;*.tiff;*.webp;*.md;*.txt;*.html;*.htm;*.rtf;*.docx;*.doc;*.odt|PDF 文件 (*.pdf)|*.pdf|图片文件 (*.jpg;*.jpeg;*.png;*.bmp;*.webp)|*.jpg;*.jpeg;*.png;*.bmp;*.webp|所有文件 (*.*)|*.*",
            Multiselect = true
        };
        if (dlg.ShowDialog(this) != true) return;
        HandleDroppedOrPickedFiles(dlg.FileNames);
    }

    private void HandleDroppedOrPickedFiles(string[] paths)
    {
        var valid = paths.Where(File.Exists).ToList();
        if (valid.Count == 0) return;

        if (valid.Count > 1)
        {
            var mergeables = valid.Where(p => OutputNaming.IsPdf(p) || OutputNaming.IsSupportedImage(p)).ToList();
            if (mergeables.Count >= 2)
            {
                ShowMergeWithInitialFiles(mergeables);
                return;
            }
        }

        OpenPathAsync(valid[0]);
    }

    private void OpenPathAsync(string filePath)
    {
        if (!File.Exists(filePath)) return;
        if (!ConfirmDiscardIfDirty()) return;

        if (OutputNaming.IsSupportedImage(filePath))
        {
            var tmpPdf = Path.Combine(Path.GetTempPath(), $"gerbee-img-{Guid.NewGuid():N}.pdf");
            _ = RunBusyTaskAsync($"正在将图片转换为 PDF…", async _ =>
            {
                await Task.Run(() => PdfDocumentOperations.ConvertImageToPdf(filePath, tmpPdf));
                return tmpPdf;
            }, pdf =>
            {
                LoadPdfIntoSession(pdf, null, false, Path.GetFileNameWithoutExtension(filePath) + ".pdf", filePath, allowDirectSave: false);
                try { File.Delete(pdf); } catch { }
            });
            return;
        }

        if (!OutputNaming.IsPdf(filePath) && PdfExtrasService.IsSupportedImportDocument(filePath))
        {
            var tmpPdf = Path.Combine(Path.GetTempPath(), $"gerbee-import-{Guid.NewGuid():N}.pdf");
            _ = RunBusyTaskAsync($"正在导入并转换 {Path.GetFileName(filePath)}…", async progress =>
            {
                await Task.Run(() => PdfExtrasService.ImportToPdf(filePath, tmpPdf, new ImportDocumentOptions(), progress));
                return tmpPdf;
            }, pdf =>
            {
                LoadPdfIntoSession(pdf, null, false, Path.GetFileNameWithoutExtension(filePath) + ".pdf", filePath, allowDirectSave: false);
                try { File.Delete(pdf); } catch { }
            });
            return;
        }

        // PDF 文件：检测是否需要打开密码
        var (encrypted, needsPw) = PdfRenderService.CheckEncryptionStatus(filePath);
        string? password = null;
        if (needsPw)
        {
            var wrong = false;
            while (true)
            {
                var input = CoreToolDialogs.ShowPasswordDialog(this, Path.GetFileName(filePath), retryWrong: wrong);
                if (input is null) return;
                try
                {
                    _ = PdfRenderService.GetPageCount(filePath, input);
                    password = input;
                    break;
                }
                catch (PdfWrongPasswordException)
                {
                    wrong = true;
                }
                catch (Exception ex)
                {
                    MessageBox.Show(this, $"无法打开文档：{ex.Message}", "打开失败", MessageBoxButton.OK, MessageBoxImage.Error);
                    return;
                }
            }
        }

        LoadPdfIntoSession(filePath, password, encrypted, Path.GetFileName(filePath), filePath, allowDirectSave: !encrypted);
    }

    private void LoadPdfIntoSession(
        string workingPath,
        string? password,
        bool sourceWasEncrypted,
        string displayName,
        string outputAnchorPath,
        bool allowDirectSave)
    {
        try
        {
            _session.OpenDocument(workingPath, password, sourceWasEncrypted, displayName, outputAnchorPath, allowDirectSave);
            _zoom = Math.Clamp(_prefs.DefaultZoom, 0.05, 64.0);
            _currentPageIndex = 0;
            _isTextEditMode = false;
            TextEditorControl.ResetState();
            _selectedPages.Clear();
            _selectedPages.Add(0);
            _selectionAnchor = 0;
            ClearSearchState();
            ReloadActiveSnapshot(preservePageIndex: false);
            SetStatus($"已打开「{_session.DisplayFileName}」（共 {_pageCount} 页）");
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"打开失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void ReloadActiveSnapshot(bool preservePageIndex = true)
    {
        var active = _session.ActiveWorkingPath;
        if (active is null || !File.Exists(active))
        {
            _pageCount = 0;
            _pageDims = Array.Empty<PageDimensionInfo>();
            ResetTextSelectionForDocument(null);
            UpdateChromeState();
            return;
        }

        _pageDims = PdfRenderService.GetAllPageDimensions(active, _session.CurrentPassword);
        _pageCount = _pageDims.Count;
        _currentPageIndex = preservePageIndex
            ? Math.Clamp(_currentPageIndex, 0, Math.Max(0, _pageCount - 1))
            : 0;
        _selectedPages.RemoveWhere(i => i < 0 || i >= _pageCount);
        if (_selectedPages.Count == 0 && _pageCount > 0)
        {
            _selectedPages.Add(_currentPageIndex);
            _selectionAnchor = _currentPageIndex;
        }
        else if (_selectionAnchor is int anc && (anc < 0 || anc >= _pageCount))
        {
            _selectionAnchor = _currentPageIndex;
        }

        ResetTextSelectionForDocument(active);
        BuildThumbnails();
        BuildReaderPages();
        if (_isOrganizerMode) BuildOrganizerGrid();

        if (!string.IsNullOrWhiteSpace(SearchBox.Text))
        {
            ExecuteSearch(SearchBox.Text, jumpToFirst: false);
        }

        UpdateChromeState();
        UpdateCurrentPageDisplays(flashHud: true);
    }

    private void OnUndoClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            ExitTextEditMode();
        }
        var label = _session.NextUndoLabel;
        if (_session.Undo() is not null)
        {
            ReloadActiveSnapshot(preservePageIndex: true);
            SetStatus($"已撤销：{label}（还可撤销 {_session.UndoStepsAvailable} 步）");
        }
    }

    private void OnRedoClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            ExitTextEditMode();
        }
        var label = _session.NextRedoLabel;
        if (_session.Redo() is not null)
        {
            ReloadActiveSnapshot(preservePageIndex: true);
            SetStatus($"已重做：{label}");
        }
    }

    private void OnSaveClick(object sender, RoutedEventArgs e) => PerformSave(saveAs: false);
    private void OnSaveAsClick(object sender, RoutedEventArgs e) => PerformSave(saveAs: true);

    private bool PerformSave(bool saveAs)
    {
        if (!_session.HasDocument) return false;

        string? target = (!saveAs && _session.SaveTargetPath is not null)
            ? _session.SaveTargetPath
            : DialogHelpers.PickSavePdf(
                this,
                saveAs ? "另存为 PDF" : "保存 PDF",
                string.IsNullOrWhiteSpace(_session.DisplayFileName) ? "未命名.pdf" : _session.DisplayFileName,
                Path.GetDirectoryName(_session.OutputAnchorPath));

        if (string.IsNullOrEmpty(target)) return false;

        try
        {
            _session.SaveToPath(target);
            UpdateChromeState();
            SetStatus($"已保存到：{target}");
            return true;
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"保存失败：{ex.Message}", "保存错误", MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
    }

    // MARK: - 界面状态刷新 & 仿 Adobe 左下角尺寸浮层

    private void UpdateChromeState()
    {
        var has = _session.HasDocument;
        WelcomeView.Visibility = has ? Visibility.Collapsed : Visibility.Visible;
        WorkspaceView.Visibility = has ? Visibility.Visible : Visibility.Collapsed;
        DocSubBar.Visibility = has ? Visibility.Visible : Visibility.Collapsed;

        BtnSplit.IsEnabled = has;
        BtnExportImages.IsEnabled = has;
        BtnCompress.IsEnabled = has;
        BtnAnnotate.IsEnabled = has;
        BtnEditText.IsEnabled = has;
        BtnPrint.IsEnabled = has;
        BtnModeOrganizer.IsEnabled = has;
        BtnUndo.IsEnabled = has && _session.CanUndo;
        BtnRedo.IsEnabled = has && _session.CanRedo;
        BtnSave.IsEnabled = has && (_session.HasUnsavedChanges || _session.SaveTargetPath is null);
        BtnSaveAs.IsEnabled = has;

        BtnSave.Content = _session.HasUnsavedChanges ? "● 保存" : "保存";
        BtnSave.Foreground = _session.HasUnsavedChanges
            ? new SolidColorBrush(Color.FromRgb(0, 103, 192))
            : new SolidColorBrush(Color.FromRgb(30, 35, 43));
        BtnSave.FontWeight = _session.HasUnsavedChanges ? FontWeights.Bold : FontWeights.Normal;

        BtnEditText.Background = _isTextEditMode
            ? new SolidColorBrush(Color.FromRgb(216, 233, 250))
            : Brushes.Transparent;
        BtnEditText.BorderBrush = _isTextEditMode
            ? new SolidColorBrush(Color.FromRgb(0, 103, 192))
            : Brushes.Transparent;
        BtnEditText.FontWeight = _isTextEditMode ? FontWeights.SemiBold : FontWeights.Normal;

        BtnHandTool.Background = _isHandPanMode
            ? new SolidColorBrush(Color.FromRgb(216, 233, 250))
            : Brushes.Transparent;
        BtnHandTool.BorderBrush = _isHandPanMode
            ? new SolidColorBrush(Color.FromRgb(0, 103, 192))
            : Brushes.Transparent;
        BtnHandTool.FontWeight = _isHandPanMode ? FontWeights.SemiBold : FontWeights.Normal;

        var inReader = !_isOrganizerMode && !_isTextEditMode;
        BtnModeReader.Background = inReader ? Brushes.White : Brushes.Transparent;
        BtnModeReader.FontWeight = inReader ? FontWeights.SemiBold : FontWeights.Normal;
        BtnModeOrganizer.Background = (_isOrganizerMode && !_isTextEditMode) ? Brushes.White : Brushes.Transparent;
        BtnModeOrganizer.FontWeight = (_isOrganizerMode && !_isTextEditMode) ? FontWeights.SemiBold : FontWeights.Normal;

        ReaderScrollViewer.Visibility = inReader ? Visibility.Visible : Visibility.Collapsed;
        OrganizerPanel.Visibility = (_isOrganizerMode && !_isTextEditMode) ? Visibility.Visible : Visibility.Collapsed;
        TextEditorControl.Visibility = _isTextEditMode ? Visibility.Visible : Visibility.Collapsed;
        if (!inReader)
        {
            PageDimHud.Visibility = Visibility.Collapsed;
        }

        var titleDoc = has
            ? $"{(_session.HasUnsavedChanges ? "● " : "")}{_session.DisplayFileName} — GerbeePDF"
            : "GerbeePDF";
        Title = titleDoc;
        AppTitleBar.Title = titleDoc;

        BtnZoomMenu.Content = $"{(int)Math.Round(_zoom * 100)}% ▾";
        TotalPagesText.Text = $"/ {_pageCount} 页";
        BtnFullScreen.Content = _isFullScreen ? "退出全屏" : "全屏";
        UpdateReaderCursor();
    }

    private void UpdateCurrentPageDisplays(bool flashHud)
    {
        if (!_session.HasDocument || _pageCount <= 0)
        {
            PageDimHud.Visibility = Visibility.Collapsed;
            return;
        }

        var idx = Math.Clamp(_currentPageIndex, 0, _pageCount - 1);
        var dim = _pageDims[idx];
        PageJumpBox.Text = (idx + 1).ToString();
        HeaderDimText.Text = $"{dim.MmText} · {dim.BadgeText}";

        HudMmText.Text = dim.MmText;
        HudBadgeText.Text = dim.BadgeText;
        HudDetailText.Text = $"{dim.PtText} · {dim.InchText} · 第 {idx + 1} / {_pageCount} 页 · {(int)Math.Round(_zoom * 100)}%";

        RefreshSidebarSelectionVisuals();
        if (idx >= 0 && idx < _thumbCards.Count)
        {
            _thumbCards[idx].BringIntoView();
        }

        if (flashHud && !_isOrganizerMode && !_isTextEditMode)
        {
            PageDimHud.Visibility = Visibility.Visible;
            _hudHideTimer.Stop();
            _hudHideTimer.Start();
        }
    }

    private void OnReaderHostMouseMove(object sender, MouseEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode) return;
        var pos = e.GetPosition(ReaderHostGrid);
        var inBottomLeft = pos.X <= 260 && pos.Y >= ReaderHostGrid.ActualHeight - 135;
        if (inBottomLeft)
        {
            _hudHovered = true;
            _hudHideTimer.Stop();
            UpdateCurrentPageDisplays(flashHud: false);
            PageDimHud.Visibility = Visibility.Visible;
        }
        else if (_hudHovered)
        {
            _hudHovered = false;
            _hudHideTimer.Stop();
            _hudHideTimer.Start();
        }
    }

    private void OnReaderHostMouseLeave(object sender, MouseEventArgs e)
    {
        if (_hudHovered)
        {
            _hudHovered = false;
            _hudHideTimer.Stop();
            _hudHideTimer.Start();
        }
    }

    // MARK: - 阅读区渲染 & 缩放 & 滚动

    private void BuildReaderPages()
    {
        CancelSelectionDrag();
        _renderCts?.Cancel();
        _renderCts = new CancellationTokenSource();
        var ct = _renderCts.Token;

        ReaderPagesPanel.Children.Clear();
        _readerPageContainers.Clear();
        _readerHighlightLayers.Clear();
        _readerPageImages.Clear();
        _readerSelectionVisuals.Clear();
        _readerHitLayers.Clear();
        _selectionVisualByPage.Clear();
        _hitLayerByPage.Clear();
        _lastSelectionPages.Clear();
        _selectionPressActive = false;
        _textSelection.EndDrag();

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        for (var i = 0; i < _pageCount; i++)
        {
            var dim = _pageDims[i];
            var displayW = Math.Max(24, dim.WidthPt * (96.0 / 72.0) * _zoom);
            var displayH = Math.Max(24, dim.HeightPt * (96.0 / 72.0) * _zoom);

            var img = new Image
            {
                Width = displayW,
                Height = displayH,
                Stretch = Stretch.Fill
            };
            var overlay = new Canvas
            {
                Width = displayW,
                Height = displayH,
                IsHitTestVisible = false
            };
            var selectionVisual = new SelectionVisual
            {
                Width = displayW,
                Height = displayH,
                IsHitTestVisible = false
            };
            var hitLayer = new PageTextHitLayer(i)
            {
                Width = displayW,
                Height = displayH
            };

            var stack = new Grid { Width = displayW, Height = displayH, Background = Brushes.White };
            stack.Children.Add(img);
            stack.Children.Add(overlay);
            stack.Children.Add(selectionVisual);
            stack.Children.Add(hitLayer);

            var card = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(206, 212, 222)),
                BorderThickness = new Thickness(1),
                Margin = new Thickness(0, 0, 0, 18),
                Child = stack,
                Tag = i
            };
            // 超高倍率（1600%~6400%）下关闭大面积投影特效，防止 WPF 离屏位图溢出
            if (displayW <= 2200 && displayH <= 2200)
            {
                card.Effect = new System.Windows.Media.Effects.DropShadowEffect
                {
                    BlurRadius = 10,
                    ShadowDepth = 2,
                    Opacity = 0.14,
                    Color = Colors.Black
                };
            }

            ReaderPagesPanel.Children.Add(card);
            _readerPageContainers.Add(card);
            _readerHighlightLayers.Add(overlay);
            _readerPageImages.Add(img);
            _readerSelectionVisuals.Add(selectionVisual);
            _readerHitLayers.Add(hitLayer);
            _selectionVisualByPage[i] = selectionVisual;
            _hitLayerByPage[i] = hitLayer;
        }

        DrawSearchHighlights();
        RedrawSelectionVisuals();

        // 后台逐页异步渲染（高倍率时仅对当前及相邻页使用高 DPI，防止内存飙升）
        var focusPage = _currentPageIndex;
        var zoomNow = _zoom;
        var displayMode = PdfAppearanceService.Load().PdfMode;
        var order = Enumerable.Range(0, _pageCount)
            .OrderBy(i => Math.Abs(i - focusPage))
            .ToList();

        Task.Run(() =>
        {
            byte[] bytes;
            try { bytes = File.ReadAllBytes(activePath); } catch { return; }

            foreach (var pIdx in order)
            {
                if (ct.IsCancellationRequested) return;
                try
                {
                    var isNear = zoomNow <= 2.2 || Math.Abs(pIdx - focusPage) <= 1;
                    var renderDpi = isNear ? Math.Clamp(110.0 * zoomNow, 72.0, 480.0) : 110.0;
                    var maxDim = isNear ? (zoomNow > 2.2 ? 4200 : 3200) : 1800;
                    var data = PdfRenderService.RenderPageToBgra(bytes, pIdx, renderDpi, false, false, maxDim, pw);
                    if (displayMode != PdfDisplayFilterMode.Original)
                    {
                        data = PdfAppearanceService.ApplyDisplayFilter(data, displayMode);
                    }
                    var bs = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (!ct.IsCancellationRequested && pIdx < _readerPageImages.Count)
                        {
                            _readerPageImages[pIdx].Source = bs;
                        }
                    }, DispatcherPriority.Background);
                }
                catch { }
            }
        }, ct);
    }

    // MARK: - Issue #29：透明文本选择层（文本型 PDF 用 PDFium 字符框，扫描页自动后台 OCR；绝不改 PDF 内容/字体/排版）

    private void ResetTextSelectionForDocument(string? activePath)
    {
        StopAutoScroll();
        _textSelection.Clear();
        _selectionPressActive = false;
        _selectionPressPage = -1;
        _selectionPressHadSelection = false;
        _selectAllRequested = false;
        _ocrUnavailableTipShown = false;

        if (_textLayerManager is null)
        {
            _textLayerManager = new PageTextLayerManager(preferredLanguages: ["zh-Hans", "zh-CN", "en-US"]);
            _textLayerManager.StateChanged += OnTextLayerStateChanged;
            _textLayerManager.LayoutReady += OnTextLayerLayoutReady;
        }

        if (activePath is null || _pageCount <= 0 || !File.Exists(activePath))
        {
            _textLayerManager.CloseDocument();
            UpdateTextLayerStatus();
            RedrawSelectionVisuals();
            return;
        }

        _textLayerManager.ResetDocument(
            activePath,
            _session.CurrentPassword,
            _pageCount,
            _currentPageIndex,
            autoOcr: _prefs.AutoOcrForSelection);
        UpdateTextLayerStatus();
        RedrawSelectionVisuals();
        Dispatcher.BeginInvoke(() =>
        {
            if (_textLayerManager is not null) _textLayerManager.RequestAll();
        }, DispatcherPriority.ApplicationIdle);
    }

    private void OnTextLayerStateChanged(PageTextLayerState state)
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.BeginInvoke(() => OnTextLayerStateChanged(state));
            return;
        }
        _lastTextLayerState = state;
        UpdateTextLayerStatus();
        UpdateOcrStatusBadge(state);
        if (_selectAllRequested && _textLayerManager is not null && _pageCount > 0)
        {
            // 全选后后续页面布局陆续到达：持续扩展全选范围（直到用户清空/重新选择）
            var snapshot = _textLayerManager.SnapshotLayouts();
            if (snapshot.Count > 0 && _textSelection.SelectAll(snapshot))
            {
                RedrawSelectionVisuals();
                UpdateSelectionStatus();
                return;
            }
        }
        // 某页布局到达后，若当前选区覆盖该页，重画高亮
        RedrawSelectionVisuals();
    }

    private void OnTextLayerLayoutReady(int pageIndex, PageTextLayout layout)
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.BeginInvoke(() => OnTextLayerLayoutReady(pageIndex, layout));
            return;
        }
        RedrawSelectionVisuals();
        UpdateTextLayerStatus();
    }

    private void UpdateTextLayerStatus()
    {
        var state = _lastTextLayerState ?? _textLayerManager?.GetState();
        if (state is null || !_session.HasDocument) return;
        if (state.OcrUnavailable && state.TotalPages > 0)
        {
            // 只提示一次，不打断阅读
            if (!_ocrUnavailableTipShown)
            {
                _ocrUnavailableTipShown = true;
                SetStatus("未安装 Windows OCR 语言包：文字型页面仍可划词复制，扫描页需在「Windows 设置 → 时间和语言 → 语言和区域」安装语言包后才能识别");
            }
            return;
        }

        if (state.IsComplete)
        {
            if (state.OcrDonePages > 0)
            {
                SetStatus($"扫描页离线文字识别完成（共 {state.OcrDonePages} 页），可在阅读区拖动/双击选中文字并复制");
            }
            return;
        }

        if (state.ReadyPages > state.OcrDonePages && state.ReadyPages > 0 && state.OcrDonePages == 0)
        {
            // 文本型页面立即可用，不打扰
            return;
        }
        if (state.OcrDonePages > 0 || state.ReadyPages > 0)
        {
            SetStatus($"正在后台识别扫描页文字 {state.ReadyPages}/{state.TotalPages}…（可继续阅读和划词复制）");
        }
    }

    private bool _ocrUnavailableTipShown;

    private void UpdateOcrStatusBadge(PageTextLayerState state)
    {
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";
        var baseText = $"v{GerbeeAppInfo.Version} · {mode}";
        if (!state.HasDocument || state.TotalPages <= 0)
        {
            StatusRightText.Text = baseText;
            return;
        }
        if (state.OcrUnavailable)
        {
            StatusRightText.Text = $"{baseText} · OCR 语言包未安装";
        }
        else if (!state.IsComplete && state.OcrDonePages > 0)
        {
            StatusRightText.Text = $"{baseText} · OCR {state.ReadyPages}/{state.TotalPages}";
        }
        else
        {
            StatusRightText.Text = baseText;
        }
    }

    private PageTextLayout? GetTextLayout(int pageIndex)
    {
        if (_textLayerManager is null) return null;
        var layout = _textLayerManager.TryGetLayout(pageIndex);
        // 仅按需提取 PDF 文本层；OCR 由自动队列/显式操作触发，避免 hover 时绕过「自动 OCR」开关
        if (layout is null) _textLayerManager.RequestPage(pageIndex, allowOcr: false);
        return layout;
    }

    private void EnsureLayoutRequested(int pageIndex)
    {
        if (_textLayerManager is null) return;
        if (pageIndex < 0 || pageIndex >= _pageCount) return;
        _textLayerManager.RequestPage(pageIndex, allowOcr: _prefs.AutoOcrForSelection);
    }

    private PageTextLayout? LookupLayout(int pageIndex)
    {
        return _textLayerManager?.TryGetLayout(pageIndex);
    }

    /// <summary>阅读区是否允许文本选择（组织/文字编辑/抓手/空格/中键平移时让位）。</summary>
    private bool CanSelectTextInReader()
    {
        return _session.HasDocument
               && !_isOrganizerMode
               && !_isTextEditMode
               && !_isHandPanMode
               && !_isSpaceHeld
               && !_isPanningReader;
    }

    /// <summary>把窗口坐标转换为某页的归一化 (u,v)；点在页面外时 clamp 到 0..1。</summary>
    private (int PageIndex, double U, double V) ResolvePagePoint(Point hostPoint)
    {
        for (var i = 0; i < _readerPageContainers.Count; i++)
        {
            var card = _readerPageContainers[i];
            if (card.Visibility != Visibility.Visible) continue;
            var topLeft = card.TranslatePoint(new Point(0, 0), ReaderScrollViewer);
            // card 含 1px 边框；内容区（Grid）为 card 内部
            var contentW = Math.Max(1.0, card.ActualWidth - 2);
            var contentH = Math.Max(1.0, card.ActualHeight - 2);
            var x = hostPoint.X - topLeft.X - 1;
            var y = hostPoint.Y - topLeft.Y - 1;
            if (x >= -2 && x <= contentW + 2 && y >= -2 && y <= contentH + 2)
            {
                return (i, Math.Clamp(x / contentW, 0, 1), Math.Clamp(y / contentH, 0, 1));
            }
        }
        return (-1, 0, 0);
    }

    /// <summary>把某页的归一化 (u,v) 转成 ReaderScrollViewer 坐标（用于自动滚动时保持焦点）。</summary>
    private bool TryResolvePageAtViewportPoint(Point viewportPoint, out int pageIndex, out double u, out double v, bool clampToNearest = false)
    {
        pageIndex = -1; u = 0; v = 0;
        var bestDist = double.MaxValue;
        for (var i = 0; i < _readerPageContainers.Count; i++)
        {
            var card = _readerPageContainers[i];
            if (card.Visibility != Visibility.Visible) continue;
            var topLeft = card.TranslatePoint(new Point(0, 0), ReaderScrollViewer);
            var contentW = Math.Max(1.0, card.ActualWidth - 2);
            var contentH = Math.Max(1.0, card.ActualHeight - 2);
            var x = viewportPoint.X - topLeft.X - 1;
            var y = viewportPoint.Y - topLeft.Y - 1;
            if (x >= 0 && x <= contentW && y >= 0 && y <= contentH)
            {
                pageIndex = i;
                u = x / contentW;
                v = y / contentH;
                return true;
            }
            if (clampToNearest)
            {
                var dx = x < 0 ? -x : (x > contentW ? x - contentW : 0);
                var dy = y < 0 ? -y : (y > contentH ? y - contentH : 0);
                var d = dx * dx + dy * dy;
                if (d < bestDist)
                {
                    bestDist = d;
                    pageIndex = i;
                    u = Math.Clamp(x / contentW, 0, 1);
                    v = Math.Clamp(y / contentH, 0, 1);
                }
            }
        }
        return pageIndex >= 0;
    }

    private (double TolU, double TolV) GetHitTolerance(int pageIndex)
    {
        // 命中容差按屏幕像素固定（约 6px），随缩放自适应，避免超高倍率下容差过大
        if (pageIndex >= 0 && pageIndex < _readerPageContainers.Count)
        {
            var card = _readerPageContainers[pageIndex];
            var w = Math.Max(24.0, card.ActualWidth - 2);
            var h = Math.Max(24.0, card.ActualHeight - 2);
            return (Math.Clamp(6.0 / w, 0.0005, 0.02), Math.Clamp(6.0 / h, 0.0005, 0.02));
        }
        return (0.012, 0.012);
    }

    private bool ApplySelectionHit(int pageIndex, double u, double v, SelectionHitKind kind, bool extend)
    {
        _selectAllRequested = false;
        var layout = GetTextLayout(pageIndex);
        var (tolU, tolV) = GetHitTolerance(pageIndex);
        var ok = false;
        switch (kind)
        {
            case SelectionHitKind.Begin:
                ok = _textSelection.BeginDrag(layout, pageIndex, u, v, extend, tolU, tolV);
                if (!ok && layout is null)
                {
                    // 该页尚未加载（例如扫描页 OCR 中）：先记录锚点，布局到达后再命中
                    if (extend && _textSelection.Anchor is not null)
                    {
                        ok = _textSelection.ExtendToEdge(pageIndex, atEnd: false);
                    }
                    else
                    {
                        _textSelection.SetSelection(new TextCaretPosition(pageIndex, 0, false), new TextCaretPosition(pageIndex, 0, false), dragging: true);
                        ok = true;
                    }
                }
                break;
            case SelectionHitKind.Move:
                ok = _textSelection.DragTo(layout, pageIndex, u, v, tolU, tolV);
                if (!ok && layout is null) ok = _textSelection.DragToEdge(pageIndex, atEnd: false);
                break;
            case SelectionHitKind.Extend:
                ok = _textSelection.ExtendTo(layout, pageIndex, u, v, tolU, tolV);
                if (!ok && layout is null) ok = _textSelection.ExtendToEdge(pageIndex, atEnd: false);
                break;
            case SelectionHitKind.Word:
                ok = _textSelection.SelectWord(layout, pageIndex, u, v, tolU, tolV);
                break;
            case SelectionHitKind.Line:
                ok = _textSelection.SelectLine(layout, pageIndex, u, v, tolU, tolV);
                break;
        }
        if (ok)
        {
            RedrawSelectionVisuals();
            UpdateSelectionStatus();
        }
        return ok;
    }

    private enum SelectionHitKind { Begin, Move, Extend, Word, Line }

    private void UpdateSelectionStatus()
    {
        if (!_textSelection.HasSelection) return;
        var ranges = _textSelection.GetRanges(LookupLayout);
        var count = ranges.Sum(r => r.Length);
        if (count > 0) SetStatus($"已选中 {count} 个字符（Ctrl+C 或右键复制）");
    }

    private void RedrawSelectionVisuals()
    {
        if (_selectionVisualByPage.Count == 0) return;
        var highlights = _textSelection.GetHighlights(LookupLayout);
        var byPage = new Dictionary<int, IReadOnlyList<(double X, double Y, double W, double H)>>();
        foreach (var (page, rects) in highlights) byPage[page] = rects;

        var previous = new HashSet<int>(_lastSelectionPages);
        _lastSelectionPages.Clear();
        foreach (var kv in _selectionVisualByPage)
        {
            var hasNow = byPage.TryGetValue(kv.Key, out var list) && list.Count > 0;
            if (!hasNow && !previous.Contains(kv.Key))
            {
                // 之前没有选区、现在也没有：跳过 SetRects 触发的重绘
                continue;
            }
            kv.Value.SetRects(hasNow ? list! : Array.Empty<(double, double, double, double)>());
            if (hasNow) _lastSelectionPages.Add(kv.Key);
        }
    }

    private void ClearTextSelection()
    {
        _selectAllRequested = false;
        _textSelection.Clear();
        _selectionPressActive = false;
        RedrawSelectionVisuals();
    }

    private string GetSelectedText()
    {
        if (!_textSelection.HasSelection) return string.Empty;
        return _textSelection.GetSelectedText(LookupLayout);
    }

    private void CopyCurrentSelection()
    {
        var text = GetSelectedText();
        if (string.IsNullOrEmpty(text))
        {
            return;
        }
        try
        {
            Clipboard.SetText(text);
            SetStatus($"已复制 {text.Length} 个字符");
        }
        catch (Exception ex)
        {
            SetStatus($"复制失败：{ex.Message}");
        }
    }

    private void OnReaderPreviewMouseRightButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode) return;
        var ok = TryResolvePageAtViewportPoint(e.GetPosition(ReaderScrollViewer), out var pageIndex, out var u, out var v);
        if (!ok) return;

        // 右键落点不在选区范围内时，若命中文字则先选中该词；落在空白则清除选区（菜单打开期间保留）
        var layout = GetTextLayout(pageIndex);
        var inExistingSelection = IsPointInSelectionRects(pageIndex, u, v);
        var caret = TextSelectionModel.HitTest(layout, pageIndex, u, v);
        if (!inExistingSelection)
        {
            if (caret is not null && layout is not null)
            {
                var (tolU, tolV) = GetHitTolerance(pageIndex);
                _textSelection.SelectWord(layout, pageIndex, u, v, tolU, tolV);
                RedrawSelectionVisuals();
            }
            else if (_textSelection.HasSelection)
            {
                ClearTextSelection();
            }
        }

        BuildReaderSelectionMenu(pageIndex, layout?.HasSelectableText == true);
        e.Handled = true;
    }

    private bool IsPointInSelectionRects(int pageIndex, double u, double v)
    {
        var highlights = _textSelection.GetHighlights(LookupLayout, [pageIndex]);
        foreach (var (_, rects) in highlights)
        {
            foreach (var r in rects)
            {
                if (u >= r.X - 0.004 && u <= r.X + r.W + 0.004 && v >= r.Y - 0.004 && v <= r.Y + r.H + 0.004)
                {
                    return true;
                }
            }
        }
        return false;
    }

    private void OnReaderContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        // 选区菜单由 PreviewMouseRightButtonUp 显式打开；禁止默认/旧菜单覆盖
        if (_session.HasDocument && !_isOrganizerMode && !_isTextEditMode)
        {
            e.Handled = true;
        }
    }

    private void BuildReaderSelectionMenu(int pageIndex, bool pageHasText)
    {
        var menu = new ContextMenu { PlacementTarget = ReaderScrollViewer, Placement = PlacementMode.MousePoint };
        var hasSelection = _textSelection.HasSelection && !string.IsNullOrEmpty(GetSelectedText());

        var copyItem = new MenuItem { Header = "复制 (Ctrl+C)", IsEnabled = hasSelection };
        copyItem.Click += (_, _) => CopyCurrentSelection();
        menu.Items.Add(copyItem);

        var copyPageItem = new MenuItem { Header = "复制本页全部文字", IsEnabled = pageHasText };
        copyPageItem.Click += (_, _) => CopyPageText(pageIndex);
        menu.Items.Add(copyPageItem);

        var selectAllItem = new MenuItem { Header = "全选 (Ctrl+A)", IsEnabled = _pageCount > 0 };
        selectAllItem.Click += (_, _) => SelectAllReaderText();
        menu.Items.Add(selectAllItem);

        menu.Items.Add(new Separator());
        var clearItem = new MenuItem { Header = "取消选择 (Esc)", IsEnabled = _textSelection.HasSelection };
        clearItem.Click += (_, _) => ClearTextSelection();
        menu.Items.Add(clearItem);

        menu.IsOpen = true;
    }

    private void CopyPageText(int pageIndex)
    {
        var layout = GetTextLayout(pageIndex);
        if (layout is null)
        {
            EnsureLayoutRequested(pageIndex);
            SetStatus("该页文字尚未识别完成，请稍候再试");
            return;
        }
        if (layout.Source == PageTextSource.None && !layout.HasSelectableText && _textLayerManager is not null)
        {
            // 用户显式要求本页文字：无语言包时重新探测引擎，否则补排队一次 OCR（若此前因「自动 OCR 关闭」未识别）
            _ocrUnavailableTipShown = false;
            _textLayerManager.ForceRetryOcr(pageIndex);
            SetStatus("正在识别本页文字，请稍候再试");
            return;
        }
        var text = TextSelectionModel.NormalizeSelectedText(layout.RawText);
        if (string.IsNullOrEmpty(text))
        {
            SetStatus("该页没有可复制的文字");
            return;
        }
        try
        {
            Clipboard.SetText(text);
            SetStatus($"已复制本页 {text.Length} 个字符");
        }
        catch (Exception ex)
        {
            SetStatus($"复制失败：{ex.Message}");
        }
    }

    private void SelectAllReaderText()
    {
        if (_textLayerManager is null || _pageCount <= 0) return;
        var layouts = _textLayerManager.SnapshotLayouts();
        // 若有页面尚未加载，先请求全部页面（后台队列异步补齐），已有布局立即全选
        _textLayerManager.RequestAll();
        if (layouts.Count == 0)
        {
            SetStatus("正在加载文字层，请稍候再按 Ctrl+A");
            return;
        }
        if (_textSelection.SelectAll(layouts))
        {
            RedrawSelectionVisuals();
            UpdateSelectionStatus();
        }
        _selectAllRequested = true;
    }

    // MARK: - 画布 / 选区拖动事件

    private void ScrollToPage(int pageIndex)
    {
        if (pageIndex < 0 || pageIndex >= _pageCount) return;
        _currentPageIndex = pageIndex;
        if (_isTextEditMode)
        {
            TextEditorControl.NavigateToPage(pageIndex);
            UpdateCurrentPageDisplays(flashHud: false);
            return;
        }
        if (_isOrganizerMode)
        {
            _isOrganizerMode = false;
            UpdateChromeState();
        }
        if (pageIndex < _readerPageContainers.Count)
        {
            _readerPageContainers[pageIndex].BringIntoView();
        }
        UpdateCurrentPageDisplays(flashHud: true);
    }

    private void OnReaderScrollChanged(object sender, ScrollChangedEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode || _readerPageContainers.Count == 0) return;
        var viewportMid = ReaderScrollViewer.VerticalOffset + ReaderScrollViewer.ViewportHeight * 0.35;
        double acc = 20;
        var found = 0;
        for (var i = 0; i < _readerPageContainers.Count; i++)
        {
            var h = _readerPageContainers[i].ActualHeight + 18;
            if (viewportMid < acc + h || i == _readerPageContainers.Count - 1)
            {
                found = i;
                break;
            }
            acc += h;
        }
        if (found != _currentPageIndex)
        {
            _currentPageIndex = found;
            UpdateCurrentPageDisplays(flashHud: true);
        }
        // 当前页优先加载文本布局/触发 OCR（已入队或已就绪则忽略）
        if (_textLayerManager is not null)
        {
            _textLayerManager.SetCurrentPage(_currentPageIndex);
            EnsureLayoutRequested(_currentPageIndex);
        }
    }

    private void OnReaderPreviewMouseWheel(object sender, MouseWheelEventArgs e)
    {
        if ((Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Alt)) != 0)
        {
            e.Handled = true;
            var factor = e.Delta > 0 ? 1.15 : (1.0 / 1.15);
            SetZoom(_zoom * factor, e.GetPosition(ReaderScrollViewer));
        }
    }

    private void SetZoom(double newZoom, Point? viewportAnchor = null)
    {
        var clamped = Math.Clamp(newZoom, 0.05, 64.0);
        if (Math.Abs(clamped - _zoom) < 0.0005)
        {
            BtnZoomMenu.Content = $"{(int)Math.Round(_zoom * 100)}% ▾";
            return;
        }

        // 记录当前视口/指针比例，缩放后自动居中对齐原位置
        var anchor = viewportAnchor ?? new Point(ReaderScrollViewer.ViewportWidth * 0.5, ReaderScrollViewer.ViewportHeight * 0.5);
        var contentW = Math.Max(1.0, ReaderPagesPanel.ActualWidth);
        var contentH = Math.Max(1.0, ReaderPagesPanel.ActualHeight);
        var relX = (ReaderScrollViewer.HorizontalOffset + anchor.X) / contentW;
        var relY = (ReaderScrollViewer.VerticalOffset + anchor.Y) / contentH;

        _zoom = clamped;
        BtnZoomMenu.Content = $"{(int)Math.Round(_zoom * 100)}% ▾";
        BuildReaderPages();
        UpdateCurrentPageDisplays(flashHud: true);

        Dispatcher.BeginInvoke(() =>
        {
            var newW = ReaderPagesPanel.ActualWidth;
            var newH = ReaderPagesPanel.ActualHeight;
            if (newW > 10 && newH > 10)
            {
                ReaderScrollViewer.ScrollToHorizontalOffset(Math.Max(0, relX * newW - anchor.X));
                ReaderScrollViewer.ScrollToVerticalOffset(Math.Max(0, relY * newH - anchor.Y));
            }
        }, DispatcherPriority.Loaded);
    }

    private double AdaptiveZoomStep(bool zoomIn)
    {
        var factor = _zoom >= 4.0 ? 1.4 : 1.25;
        return zoomIn ? _zoom * factor : _zoom / factor;
    }

    private void OnZoomInClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode) { TextEditorControl.StepZoom(1.25); return; }
        SetZoom(AdaptiveZoomStep(zoomIn: true));
    }

    private void OnZoomOutClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode) { TextEditorControl.StepZoom(1.0 / 1.25); return; }
        SetZoom(AdaptiveZoomStep(zoomIn: false));
    }

    private void OnZoomFitWidthClick(object sender, RoutedEventArgs e)
    {
        if (_pageCount == 0) return;
        var dim = _pageDims[Math.Clamp(_currentPageIndex, 0, _pageCount - 1)];
        var availW = Math.Max(300, ReaderScrollViewer.ViewportWidth - 64);
        var basePx = dim.WidthPt * (96.0 / 72.0);
        if (basePx > 10) SetZoom(availW / basePx);
    }

    private void OnZoomFitPageClick(object sender, RoutedEventArgs e)
    {
        if (_pageCount == 0) return;
        var dim = _pageDims[Math.Clamp(_currentPageIndex, 0, _pageCount - 1)];
        var availW = Math.Max(220, ReaderScrollViewer.ViewportWidth - 64);
        var availH = Math.Max(220, ReaderScrollViewer.ViewportHeight - 48);
        var baseW = dim.WidthPt * (96.0 / 72.0);
        var baseH = dim.HeightPt * (96.0 / 72.0);
        if (baseW > 10 && baseH > 10)
        {
            SetZoom(Math.Min(availW / baseW, availH / baseH));
        }
    }

    private void OnZoomMenuClick(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = BtnZoomMenu, Placement = PlacementMode.Bottom };
        (string Label, double Value)[] presets =
        [
            ("25%", 0.25), ("50%", 0.5), ("75%", 0.75), ("100%（实际大小）", 1.0),
            ("125%", 1.25), ("150%", 1.5), ("200%", 2.0), ("400%", 4.0),
            ("800%", 8.0), ("1600%", 16.0), ("3200%", 32.0), ("6400%（最高清晰细节）", 64.0)
        ];
        foreach (var p in presets)
        {
            var mi = new MenuItem
            {
                Header = p.Label,
                IsCheckable = true,
                IsChecked = Math.Abs(_zoom - p.Value) < 0.01
            };
            var target = p.Value;
            mi.Click += (_, _) => SetZoom(target);
            menu.Items.Add(mi);
        }
        menu.Items.Add(new Separator());
        var fitPage = new MenuItem { Header = "适合页面 (Ctrl+9)" };
        fitPage.Click += OnZoomFitPageClick;
        menu.Items.Add(fitPage);
        var fitWidth = new MenuItem { Header = "适合宽度" };
        fitWidth.Click += OnZoomFitWidthClick;
        menu.Items.Add(fitWidth);
        menu.IsOpen = true;
    }

    // MARK: - 抓手工具与画布平移（按钮 / 空格键 + 左键 / 鼠标中键）

    private void OnToggleHandToolClick(object sender, RoutedEventArgs e)
    {
        _isHandPanMode = !_isHandPanMode;
        if (_isHandPanMode) CancelSelectionDrag();
        UpdateReaderCursor();
        UpdateChromeState();
    }

    private void UpdateReaderCursor()
    {
        if (_isPanningReader)
        {
            ReaderScrollViewer.Cursor = Cursors.ScrollAll;
        }
        else if (_isHandPanMode || _isSpaceHeld)
        {
            ReaderScrollViewer.Cursor = Cursors.Hand;
        }
        else if (_session.HasDocument && !_isOrganizerMode && !_isTextEditMode)
        {
            ReaderScrollViewer.Cursor = Cursors.IBeam;
        }
        else
        {
            ReaderScrollViewer.Cursor = Cursors.Arrow;
        }
    }

    private void BeginReaderPan(MouseButtonEventArgs e)
    {
        CancelSelectionDrag();
        _isPanningReader = true;
        _panStartPoint = e.GetPosition(ReaderScrollViewer);
        _panStartHOffset = ReaderScrollViewer.HorizontalOffset;
        _panStartVOffset = ReaderScrollViewer.VerticalOffset;
        ReaderScrollViewer.CaptureMouse();
        UpdateReaderCursor();
        e.Handled = true;
    }

    private void OnReaderPreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (_isOrganizerMode || _isTextEditMode) return;
        if (_isHandPanMode || _isSpaceHeld)
        {
            // 抓手 / 空格+左键：平移优先，不触发文本选择
            BeginReaderPan(e);
            return;
        }
        if (!_session.HasDocument) return;
        HandleReaderSelectionMouseDown(e);
    }

    private void OnReaderPreviewMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Middle && !_isOrganizerMode && !_isTextEditMode)
        {
            BeginReaderPan(e);
        }
    }

    private void OnReaderPreviewMouseMove(object sender, MouseEventArgs e)
    {
        if (_isPanningReader)
        {
            var cur = e.GetPosition(ReaderScrollViewer);
            var dx = cur.X - _panStartPoint.X;
            var dy = cur.Y - _panStartPoint.Y;
            ReaderScrollViewer.ScrollToHorizontalOffset(Math.Max(0, _panStartHOffset - dx));
            ReaderScrollViewer.ScrollToVerticalOffset(Math.Max(0, _panStartVOffset - dy));
            return;
        }

        if (_selectionPressActive && e.LeftButton == MouseButtonState.Pressed)
        {
            HandleReaderSelectionMouseMove(e);
            return;
        }

        UpdateReaderHoverCursor(e);
    }

    private void EndReaderPan()
    {
        if (!_isPanningReader) return;
        _isPanningReader = false;
        if (ReaderScrollViewer.IsMouseCaptured) ReaderScrollViewer.ReleaseMouseCapture();
        UpdateReaderCursor();
    }

    private void OnReaderPreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (_isPanningReader)
        {
            EndReaderPan();
            return;
        }
        if (_selectionPressActive)
        {
            HandleReaderSelectionMouseUp(e);
        }
    }

    private void OnReaderPreviewMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Middle) EndReaderPan();
    }

    // MARK: - 文本选择鼠标事件（左键拖选 / 双击选词 / 三击选行 / Shift 扩展 / 自动滚动）

    private void HandleReaderSelectionMouseDown(MouseButtonEventArgs e)
    {
        if (!CanSelectTextInReader()) return;
        if (e.ChangedButton != MouseButton.Left) return;
        var viewportPoint = e.GetPosition(ReaderScrollViewer);
        if (!TryResolvePageAtViewportPoint(viewportPoint, out var pageIndex, out var u, out var v))
        {
            // 点击页间空白：清除选区（右键菜单打开期间不处理）
            if (e.ClickCount == 1) ClearTextSelection();
            return;
        }

        var shift = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift;
        var clicks = e.ClickCount;

        _selectionPressActive = true;
        _selectionPressPage = pageIndex;
        _selectionPressHadSelection = _textSelection.HasSelection;

        if (clicks >= 3)
        {
            _selectAllRequested = false;
            ApplySelectionHit(pageIndex, u, v, SelectionHitKind.Line, extend: false);
            _selectionPressActive = false;
            e.Handled = true;
            return;
        }
        if (clicks == 2)
        {
            _selectAllRequested = false;
            ApplySelectionHit(pageIndex, u, v, SelectionHitKind.Word, extend: false);
            _selectionPressActive = false;
            e.Handled = true;
            return;
        }

        if (shift)
        {
            _selectAllRequested = false;
            ApplySelectionHit(pageIndex, u, v, SelectionHitKind.Extend, extend: true);
            _selectionPressActive = false;
            e.Handled = true;
            return;
        }

        ApplySelectionHit(pageIndex, u, v, SelectionHitKind.Begin, extend: false);
        // 让焦点落在命中层（Focusable=true 且非 TextBoxBase），保证 Ctrl+C/Ctrl+A 走选区逻辑
        if (pageIndex >= 0 && pageIndex < _readerHitLayers.Count)
        {
            _readerHitLayers[pageIndex].Focus();
        }
        // 捕获鼠标，拖动出页面/窗口边界时仍能收到移动事件
        if (!ReaderScrollViewer.IsMouseCaptured)
        {
            ReaderScrollViewer.CaptureMouse();
        }
        e.Handled = true;
    }

    private void HandleReaderSelectionMouseMove(MouseEventArgs e)
    {
        if (!_selectionPressActive) return;
        var viewportPoint = e.GetPosition(ReaderScrollViewer);
        ApplySelectionAtViewportPoint(viewportPoint, dragging: true);

        // 视口上下边缘自动滚动
        var vh = ReaderScrollViewer.ViewportHeight;
        const double edge = 36;
        var dy = 0.0;
        if (viewportPoint.Y < edge) dy = -(edge - viewportPoint.Y);
        else if (viewportPoint.Y > vh - edge) dy = viewportPoint.Y - (vh - edge);

        if (Math.Abs(dy) > 0.5)
        {
            _autoScrollLastPoint = viewportPoint;
            StartAutoScroll(dy);
        }
        else
        {
            StopAutoScroll();
        }
    }

    private void ApplySelectionAtViewportPoint(Point viewportPoint, bool dragging)
    {
        if (TryResolvePageAtViewportPoint(viewportPoint, out var pageIndex, out var u, out var v))
        {
            ApplySelectionHit(pageIndex, u, v, dragging ? SelectionHitKind.Move : SelectionHitKind.Extend, extend: !dragging);
            return;
        }

        // 页间空白/页外：按最近页面处理，让跨页拖动可继续到页首/页尾
        if (!TryResolvePageAtViewportPoint(viewportPoint, out var nearestPage, out var nu, out var nv, clampToNearest: true)) return;

        var card = _readerPageContainers[nearestPage];
        var topLeft = card.TranslatePoint(new Point(0, 0), ReaderScrollViewer);
        var contentH = Math.Max(1.0, card.ActualHeight - 2);
        var atEnd = viewportPoint.Y > topLeft.Y + contentH * 0.5;
        var layout = GetTextLayout(nearestPage);
        if (layout is not null)
        {
            // 页外上下间隙/已滚动出视口的页：按页顶或页底最近字符定位，避免全页选中
            var edgeV = atEnd ? 1.0 : 0.0;
            ApplySelectionHit(nearestPage, Math.Clamp(nu, 0, 1), edgeV,
                dragging ? SelectionHitKind.Move : SelectionHitKind.Extend, extend: !dragging);
        }
        else
        {
            if (dragging) _textSelection.DragToEdge(nearestPage, atEnd);
            else _textSelection.ExtendToEdge(nearestPage, atEnd);
            RedrawSelectionVisuals();
        }
    }

    private void HandleReaderSelectionMouseUp(MouseButtonEventArgs e)
    {
        StopAutoScroll();
        var wasPress = _selectionPressActive;
        var pressPage = _selectionPressPage;
        var hadSelectionBefore = _selectionPressHadSelection;
        var anchorPage = _textSelection.Anchor?.PageIndex;
        var anchorChar = _textSelection.Anchor?.CharIndex;
        var anchorAfter = _textSelection.Anchor?.After;
        var focusPage = _textSelection.Focus?.PageIndex;
        var focusChar = _textSelection.Focus?.CharIndex;
        var focusAfter = _textSelection.Focus?.After;

        _selectionPressActive = false;
        _selectionPressPage = -1;
        _textSelection.EndDrag();
        if (ReaderScrollViewer.IsMouseCaptured) ReaderScrollViewer.ReleaseMouseCapture();
        _ = pressPage;

        if (!wasPress) return;

        // 单击（无拖动、非 Shift 扩展、非双击/三击）：清除旧选区
        if (e.ClickCount == 1
            && hadSelectionBefore
            && anchorPage == focusPage && anchorChar == focusChar && anchorAfter == focusAfter)
        {
            ClearTextSelection();
            e.Handled = true;
            return;
        }
        RedrawSelectionVisuals();
        UpdateSelectionStatus();
        e.Handled = true;
    }

    private void UpdateReaderHoverCursor(MouseEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode) return;
        if (_isHandPanMode || _isSpaceHeld || _isPanningReader)
        {
            return;
        }
        var pt = e.GetPosition(ReaderScrollViewer);
        var pageChanged = false;
        if (TryResolvePageAtViewportPoint(pt, out var pageIndex, out _, out _))
        {
            if (pageIndex != _lastHoverPageIndex)
            {
                _lastHoverPageIndex = pageIndex;
                pageChanged = true;
            }
            if (pageChanged)
            {
                EnsureLayoutRequested(pageIndex);
            }
        }
        ReaderScrollViewer.Cursor = Cursors.IBeam;
    }

    // MARK: - 拖动选区时视口边缘自动滚动

    private void StartAutoScroll(double dy)
    {
        if (_autoScrollTimer is null)
        {
            _autoScrollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(30) };
            _autoScrollTimer.Tick += OnAutoScrollTick;
        }
        if (!_autoScrollActive)
        {
            _autoScrollActive = true;
            _autoScrollTimer.Start();
        }
    }

    private void StopAutoScroll()
    {
        if (_autoScrollTimer is not null)
        {
            _autoScrollTimer.Stop();
        }
        _autoScrollActive = false;
    }

    private void OnAutoScrollTick(object? sender, EventArgs e)
    {
        if (!_selectionPressActive)
        {
            StopAutoScroll();
            return;
        }
        var pt = _autoScrollLastPoint;
        var vh = ReaderScrollViewer.ViewportHeight;
        const double edge = 36;
        var dy = 0.0;
        if (pt.Y < edge) dy = -(edge - pt.Y);
        else if (pt.Y > vh - edge) dy = pt.Y - (vh - edge);
        if (Math.Abs(dy) < 0.5)
        {
            StopAutoScroll();
            return;
        }
        var step = Math.Sign(dy) * Math.Min(48, Math.Max(8, Math.Abs(dy) * 0.6));
        var maxV = Math.Max(0, ReaderScrollViewer.ScrollableHeight);
        var next = Math.Clamp(ReaderScrollViewer.VerticalOffset + step, 0, maxV);
        if (Math.Abs(next - ReaderScrollViewer.VerticalOffset) < 0.01)
        {
            return;
        }
        ReaderScrollViewer.ScrollToVerticalOffset(next);
        ApplySelectionAtViewportPoint(pt, dragging: true);
    }

    private void CancelSelectionDrag()
    {
        StopAutoScroll();
        _selectionPressActive = false;
        _selectionPressPage = -1;
        _textSelection.EndDrag();
        if (ReaderScrollViewer.IsMouseCaptured) ReaderScrollViewer.ReleaseMouseCapture();
    }

    private void OnPrevPageClick(object sender, RoutedEventArgs e) => ScrollToPage(Math.Max(0, _currentPageIndex - 1));
    private void OnNextPageClick(object sender, RoutedEventArgs e) => ScrollToPage(Math.Min(_pageCount - 1, _currentPageIndex + 1));

    private void OnPageJumpKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && int.TryParse(PageJumpBox.Text.Trim(), out var p))
        {
            ScrollToPage(Math.Clamp(p - 1, 0, Math.Max(0, _pageCount - 1)));
        }
    }

    private void OnToggleSidebarClick(object sender, RoutedEventArgs e)
    {
        _sidebarVisible = !_sidebarVisible;
        SidebarColumn.Width = _sidebarVisible ? new GridLength(196) : new GridLength(0);
        SidebarPanel.Visibility = _sidebarVisible ? Visibility.Visible : Visibility.Collapsed;
        SidebarSplitter.Visibility = _sidebarVisible ? Visibility.Visible : Visibility.Collapsed;
    }

    // MARK: - 左侧缩略图栏（Adobe 页间横线 + Ctrl/Shift 多选 + 拖入插页 + 拖出提取）

    private void BuildThumbnails()
    {
        _thumbCts?.Cancel();
        _thumbCts = new CancellationTokenSource();
        var ct = _thumbCts.Token;

        ThumbnailItemsPanel.Children.Clear();
        _thumbCards.Clear();
        _thumbImages.Clear();
        _thumbRestingLines.Clear();
        _thumbActiveBars.Clear();
        _activeSidebarDropSlot = -1;

        for (var i = 0; i <= _pageCount; i++)
        {
            AddSidebarDividerSlot(i);
            if (i == _pageCount) break;

            var pageIdx = i;
            var img = new Image { Width = 128, Height = 166, Stretch = Stretch.Uniform };
            _thumbImages.Add(img);

            var imgFrame = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(200, 206, 216)),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(2),
                Child = img
            };

            var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            stack.Children.Add(imgFrame);
            stack.Children.Add(new TextBlock
            {
                Text = $"第 {pageIdx + 1} 页",
                HorizontalAlignment = HorizontalAlignment.Center,
                FontSize = 11.5,
                Foreground = new SolidColorBrush(Color.FromRgb(64, 72, 84)),
                Margin = new Thickness(0, 4, 0, 0)
            });

            var card = new Border
            {
                Margin = new Thickness(8, 1, 8, 1),
                Padding = new Thickness(6, 5, 6, 5),
                CornerRadius = new CornerRadius(7),
                BorderThickness = new Thickness(2),
                Background = Brushes.Transparent,
                BorderBrush = Brushes.Transparent,
                Cursor = Cursors.Hand,
                Tag = pageIdx,
                ContextMenu = BuildPageContextMenu(pageIdx),
                Child = stack
            };

            card.MouseEnter += (_, _) =>
            {
                if (!IsSidebarCardSelected(pageIdx))
                {
                    card.Background = new SolidColorBrush(Color.FromRgb(228, 234, 242));
                }
            };
            card.MouseLeave += (_, _) => ApplySingleSidebarCardVisual(pageIdx);
            card.MouseLeftButtonDown += (_, ev) =>
            {
                if (ev.ClickCount == 2)
                {
                    ScrollToPage(pageIdx);
                    ev.Handled = true;
                    return;
                }

                var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control;
                var shift = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift;
                _dragStartPoint = ev.GetPosition(null);
                _dragCandidateIndex = pageIdx;

                if (ctrl || shift)
                {
                    _dragCollapseMultiOnClickUp = false;
                    HandleSelectionClick(pageIdx, ctrl, shift, jumpReaderIfPlain: true);
                }
                else if (_selectedPages.Contains(pageIdx) && _selectedPages.Count > 1)
                {
                    // 按下已多选中的某页先保留多选，若后续拖出则一起拖走，若松手未拖再折叠单选
                    _dragCollapseMultiOnClickUp = true;
                }
                else
                {
                    _dragCollapseMultiOnClickUp = false;
                    HandleSelectionClick(pageIdx, false, false, jumpReaderIfPlain: true);
                }
            };
            card.MouseLeftButtonUp += (_, _) =>
            {
                if (_dragCollapseMultiOnClickUp && _dragCandidateIndex == pageIdx)
                {
                    HandleSelectionClick(pageIdx, isCtrl: false, isShift: false, jumpReaderIfPlain: true);
                }
                _dragCollapseMultiOnClickUp = false;
                _dragCandidateIndex = -1;
            };
            card.MouseMove += (_, ev) =>
            {
                if (ev.LeftButton != MouseButtonState.Pressed || _dragCandidateIndex != pageIdx || _isDraggingPagesSession) return;
                var cur = ev.GetPosition(null);
                if (Math.Abs(cur.X - _dragStartPoint.X) > 6 || Math.Abs(cur.Y - _dragStartPoint.Y) > 6)
                {
                    _dragCollapseMultiOnClickUp = false;
                    _dragCandidateIndex = -1;
                    StartPageDragSession(card, pageIdx);
                }
            };

            _thumbCards.Add(card);
            ThumbnailItemsPanel.Children.Add(card);
        }

        RefreshSidebarSelectionVisuals();

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        Task.Run(() =>
        {
            byte[] bytes;
            try { bytes = File.ReadAllBytes(activePath); } catch { return; }

            for (var i = 0; i < _thumbImages.Count; i++)
            {
                if (ct.IsCancellationRequested) return;
                var idx = i;
                try
                {
                    var data = PdfRenderService.RenderPageToBgra(bytes, idx, 72, false, false, 200, pw);
                    var bs = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (!ct.IsCancellationRequested && idx < _thumbImages.Count)
                        {
                            _thumbImages[idx].Source = bs;
                        }
                    }, DispatcherPriority.Background);
                }
                catch { }
            }
        }, ct);
    }

    private void AddSidebarDividerSlot(int slot)
    {
        var restingLine = new Border
        {
            Height = 1,
            Margin = new Thickness(12, 0, 12, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Background = new SolidColorBrush(Color.FromRgb(202, 210, 222)),
            Visibility = (slot > 0 && slot < _pageCount) ? Visibility.Visible : Visibility.Collapsed
        };

        var activeBar = new Grid
        {
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(4, 0, 4, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        activeBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        activeBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        activeBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var accentBrush = new SolidColorBrush(Color.FromRgb(0, 120, 212));
        var dotLeft = new Ellipse { Width = 7, Height = 7, Fill = accentBrush, VerticalAlignment = VerticalAlignment.Center };
        var barMid = new Rectangle { Height = 3, Fill = accentBrush, VerticalAlignment = VerticalAlignment.Center };
        var dotRight = new Ellipse { Width = 7, Height = 7, Fill = accentBrush, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(dotLeft, 0);
        Grid.SetColumn(barMid, 1);
        Grid.SetColumn(dotRight, 2);
        activeBar.Children.Add(dotLeft);
        activeBar.Children.Add(barMid);
        activeBar.Children.Add(dotRight);

        var slotHost = new Grid
        {
            Height = 12,
            IsHitTestVisible = false,
            Tag = slot
        };
        slotHost.Children.Add(restingLine);
        slotHost.Children.Add(activeBar);

        _thumbRestingLines.Add(restingLine);
        _thumbActiveBars.Add(activeBar);
        ThumbnailItemsPanel.Children.Add(slotHost);
    }

    private bool IsSidebarCardSelected(int pageIdx) =>
        _selectedPages.Count > 1
            ? _selectedPages.Contains(pageIdx)
            : (_selectedPages.Count == 1 ? _selectedPages.Contains(pageIdx) : pageIdx == _currentPageIndex);

    private void ApplySingleSidebarCardVisual(int pageIdx)
    {
        if (pageIdx < 0 || pageIdx >= _thumbCards.Count) return;
        var card = _thumbCards[pageIdx];
        var selected = IsSidebarCardSelected(pageIdx);
        var isCurrent = pageIdx == _currentPageIndex;

        card.Background = selected
            ? new SolidColorBrush(Color.FromRgb(216, 233, 250))
            : Brushes.Transparent;
        card.BorderBrush = (isCurrent || selected)
            ? new SolidColorBrush(isCurrent ? Color.FromRgb(0, 103, 192) : Color.FromRgb(94, 156, 224))
            : Brushes.Transparent;
    }

    private void RefreshSidebarSelectionVisuals()
    {
        for (var i = 0; i < _thumbCards.Count; i++)
        {
            ApplySingleSidebarCardVisual(i);
        }

        if (_selectedPages.Count > 1)
        {
            SidebarSelectedBadge.Visibility = Visibility.Visible;
            SidebarSelectedCountText.Text = $"已选 {_selectedPages.Count} 页";
        }
        else
        {
            SidebarSelectedBadge.Visibility = Visibility.Collapsed;
        }
    }

    private void HandleSelectionClick(int clickedIndex, bool isCtrl, bool isShift, bool jumpReaderIfPlain)
    {
        if (clickedIndex < 0 || clickedIndex >= _pageCount) return;

        if (isShift)
        {
            var anchor = Math.Clamp(_selectionAnchor ?? _currentPageIndex, 0, Math.Max(0, _pageCount - 1));
            var lo = Math.Min(anchor, clickedIndex);
            var hi = Math.Max(anchor, clickedIndex);
            if (!isCtrl)
            {
                _selectedPages.Clear();
            }
            for (var i = lo; i <= hi; i++) _selectedPages.Add(i);
            _selectionAnchor = anchor;
            _currentPageIndex = clickedIndex;
            if (jumpReaderIfPlain) ScrollToPage(clickedIndex);
        }
        else if (isCtrl)
        {
            if (_selectedPages.Contains(clickedIndex))
            {
                _selectedPages.Remove(clickedIndex);
            }
            else
            {
                _selectedPages.Add(clickedIndex);
                _currentPageIndex = clickedIndex;
                if (jumpReaderIfPlain) ScrollToPage(clickedIndex);
            }
            _selectionAnchor = clickedIndex;
        }
        else
        {
            _selectedPages.Clear();
            _selectedPages.Add(clickedIndex);
            _selectionAnchor = clickedIndex;
            if (jumpReaderIfPlain) ScrollToPage(clickedIndex);
        }

        RefreshSidebarSelectionVisuals();
        if (_isOrganizerMode) RefreshOrganizerCardsVisuals();
    }

    private ContextMenu BuildPageContextMenu(int pageIndex)
    {
        var menu = new ContextMenu();
        menu.Opened += (_, _) =>
        {
            menu.Items.Clear();
            var targets = (_selectedPages.Contains(pageIndex) && _selectedPages.Count > 1)
                ? _selectedPages.OrderBy(i => i).ToList()
                : [pageIndex];
            var batchSuffix = targets.Count > 1 ? $"（已选 {targets.Count} 页）" : string.Empty;

            void Add(string header, Action action, bool enabled = true)
            {
                var mi = new MenuItem { Header = header, IsEnabled = enabled };
                mi.Click += (_, _) => action();
                menu.Items.Add(mi);
            }

            Add("跳转到此页", () => ScrollToPage(pageIndex));
            Add("编辑此页文字…", () =>
            {
                _currentPageIndex = pageIndex;
                EnterTextEditMode();
            });
            menu.Items.Add(new Separator());
            if (targets.Count == 1)
            {
                Add("上移一页", () => MovePage(pageIndex, pageIndex - 1), pageIndex > 0);
                Add("下移一页", () => MovePage(pageIndex, pageIndex + 1), pageIndex < _pageCount - 1);
            }
            Add($"顺时针旋转 90°{batchSuffix}", () => RotatePagesStaged(targets, 90));
            Add($"逆时针旋转 90°{batchSuffix}", () => RotatePagesStaged(targets, 270));
            Add(targets.Count > 1 ? $"提取选中 {targets.Count} 页…" : "提取此页…", () => ExtractPagesToFile(targets));
            menu.Items.Add(new Separator());
            Add(targets.Count > 1 ? $"删除选中 {targets.Count} 页" : "删除此页",
                () => DeletePagesStaged(targets),
                targets.Count < _pageCount);
        };
        return menu;
    }

    private void StartPageDragSession(DependencyObject source, int initiatedPageIndex)
    {
        if (!_session.HasDocument) return;
        var pagesToDrag = (_selectedPages.Contains(initiatedPageIndex) && _selectedPages.Count > 1)
            ? _selectedPages.OrderBy(i => i).ToList()
            : [initiatedPageIndex];

        if (!_selectedPages.Contains(initiatedPageIndex))
        {
            _selectedPages.Clear();
            _selectedPages.Add(initiatedPageIndex);
            _selectionAnchor = initiatedPageIndex;
            RefreshSidebarSelectionVisuals();
        }

        var data = new DataObject();
        data.SetData("GerbeePageDragList", string.Join(",", pagesToDrag));

        // 同步生成按需提取临时 PDF 供拖到桌面 / 资源管理器 / 任意外部应用
        var extractedTempPath = TryMaterializeDragOutPdf(pagesToDrag);
        if (extractedTempPath is not null)
        {
            var files = new StringCollection { extractedTempPath };
            data.SetFileDropList(files);
        }

        _isDraggingPagesSession = true;
        try
        {
            DragDrop.DoDragDrop(source, data, DragDropEffects.Move | DragDropEffects.Copy);
        }
        finally
        {
            _isDraggingPagesSession = false;
            ClearAllDropIndicators();
        }
    }

    private string? TryMaterializeDragOutPdf(IReadOnlyList<int> pagesToDrag)
    {
        var activePath = _session.ActiveWorkingPath;
        if (activePath is null || pagesToDrag.Count == 0 || pagesToDrag.Count > 50)
        {
            return null;
        }

        try
        {
            var dir = Path.Combine(Path.GetTempPath(), $"gerbee-dragout-{Guid.NewGuid():N}");
            Directory.CreateDirectory(dir);
            _dragExtractTempDirs.Add(dir);
            var fileName = PdfDocumentOperations.SuggestedExtractFileName(_session.DisplayFileName, pagesToDrag);
            var outPath = Path.Combine(dir, fileName);
            PdfDocumentOperations.ExtractPages(activePath, pagesToDrag, outPath, _session.CurrentPassword);
            return outPath;
        }
        catch
        {
            return null;
        }
    }

    private static List<int> ParseDragPageList(IDataObject data)
    {
        if (data.GetData("GerbeePageDragList") is not string raw) return [];
        return raw.Split(',', StringSplitOptions.RemoveEmptyEntries)
            .Select(s => int.TryParse(s.Trim(), out var v) ? v : -1)
            .Where(v => v >= 0)
            .Distinct()
            .OrderBy(v => v)
            .ToList();
    }

    private static List<string> ExtractSupportedExternalFiles(IDataObject data)
    {
        if (!data.GetDataPresent(DataFormats.FileDrop)) return [];
        if (data.GetData(DataFormats.FileDrop) is not string[] raw) return [];
        return raw.Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p) && (OutputNaming.IsPdf(p) || OutputNaming.IsSupportedImage(p))).ToList();
    }

    private void ClearAllDropIndicators()
    {
        SetSidebarDropSlot(-1);
        _activeOrganizerDropSlot = -1;
        OrganizerInsertionCanvas.Children.Clear();
    }

    private int ComputeSidebarSlot(Point posInPanel)
    {
        if (_pageCount <= 0 || _thumbCards.Count == 0) return 0;
        for (var i = 0; i < _thumbCards.Count; i++)
        {
            var card = _thumbCards[i];
            var midY = card.TranslatePoint(new Point(0, card.ActualHeight * 0.5), ThumbnailItemsPanel).Y;
            if (posInPanel.Y < midY)
            {
                return i;
            }
        }
        return _pageCount;
    }

    private void SetSidebarDropSlot(int slot)
    {
        if (_activeSidebarDropSlot == slot) return;
        if (_activeSidebarDropSlot >= 0 && _activeSidebarDropSlot < _thumbActiveBars.Count)
        {
            var old = _activeSidebarDropSlot;
            _thumbActiveBars[old].Visibility = Visibility.Collapsed;
            _thumbRestingLines[old].Visibility = (old > 0 && old < _pageCount) ? Visibility.Visible : Visibility.Collapsed;
        }
        _activeSidebarDropSlot = slot;
        if (slot >= 0 && slot < _thumbActiveBars.Count)
        {
            _thumbRestingLines[slot].Visibility = Visibility.Collapsed;
            _thumbActiveBars[slot].Visibility = Visibility.Visible;
        }
    }

    private void OnThumbnailDragOver(object sender, DragEventArgs e)
    {
        if (!_session.HasDocument)
        {
            e.Effects = DragDropEffects.None;
            return;
        }

        var isInternal = e.Data.GetDataPresent("GerbeePageDragList");
        var externalFiles = isInternal ? [] : ExtractSupportedExternalFiles(e.Data);
        if (!isInternal && externalFiles.Count == 0)
        {
            e.Effects = DragDropEffects.None;
            ClearAllDropIndicators();
            return;
        }

        e.Effects = isInternal ? DragDropEffects.Move : DragDropEffects.Copy;
        e.Handled = true;

        var posInScroller = e.GetPosition(ThumbnailScrollViewer);
        if (posInScroller.Y < 28)
        {
            ThumbnailScrollViewer.ScrollToVerticalOffset(Math.Max(0, ThumbnailScrollViewer.VerticalOffset - 18));
        }
        else if (posInScroller.Y > ThumbnailScrollViewer.ActualHeight - 28)
        {
            ThumbnailScrollViewer.ScrollToVerticalOffset(ThumbnailScrollViewer.VerticalOffset + 18);
        }

        var slot = ComputeSidebarSlot(e.GetPosition(ThumbnailItemsPanel));
        SetSidebarDropSlot(slot);
    }

    private void OnThumbnailDragLeave(object sender, DragEventArgs e) => SetSidebarDropSlot(-1);

    private void OnThumbnailDrop(object sender, DragEventArgs e)
    {
        var slot = ComputeSidebarSlot(e.GetPosition(ThumbnailItemsPanel));
        ClearAllDropIndicators();
        if (!_session.HasDocument) return;

        if (e.Data.GetDataPresent("GerbeePageDragList"))
        {
            var moving = ParseDragPageList(e.Data);
            e.Handled = true;
            ReorderMultiplePagesStaged(moving, slot);
            return;
        }

        var files = ExtractSupportedExternalFiles(e.Data);
        if (files.Count > 0)
        {
            e.Handled = true;
            InsertExternalFilesStaged(files, slot);
        }
    }

    // MARK: - 组织多列网格视图（Ctrl/Shift多选 + 页间横竖插页指示 + 拖出提取 + 双击进入阅读）

    private void OnSwitchReaderClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            TextEditorControl.ResetState();
            _isTextEditMode = false;
        }
        _isOrganizerMode = false;
        UpdateChromeState();
    }

    private void OnSwitchOrganizerClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            TextEditorControl.ResetState();
            _isTextEditMode = false;
        }
        CancelSelectionDrag();
        ClearTextSelection();
        _isOrganizerMode = true;
        PageDimHud.Visibility = Visibility.Collapsed;
        BuildOrganizerGrid();
        UpdateChromeState();
    }

    private void BuildOrganizerGrid()
    {
        OrganizerWrapPanel.Children.Clear();
        OrganizerInsertionCanvas.Children.Clear();
        _organizerCards.Clear();
        UpdateOrganizerToolbar();

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        var cardImgs = new List<Image>(_pageCount);
        for (var i = 0; i < _pageCount; i++)
        {
            var idx = i;
            var img = new Image { Width = 152, Height = 200, Stretch = Stretch.Uniform };
            cardImgs.Add(img);

            var footer = new DockPanel { Margin = new Thickness(0, 6, 0, 0) };
            var check = new CheckBox { IsChecked = _selectedPages.Contains(idx), Content = $"第 {idx + 1} 页", FontSize = 12, FontWeight = FontWeights.SemiBold };
            var dimTag = new TextBlock
            {
                Text = _pageDims[idx].BadgeText,
                FontSize = 11,
                Foreground = Brushes.Gray,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(dimTag, Dock.Right);
            footer.Children.Add(dimTag);
            footer.Children.Add(check);

            var inner = new StackPanel();
            inner.Children.Add(new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(215, 220, 228)),
                BorderThickness = new Thickness(1),
                Child = img
            });
            inner.Children.Add(footer);

            var card = new Border
            {
                Width = 176,
                Margin = new Thickness(8),
                Padding = new Thickness(10),
                CornerRadius = new CornerRadius(8),
                Tag = idx,
                Cursor = Cursors.Hand,
                ContextMenu = BuildPageContextMenu(idx),
                Child = inner
            };
            card.Tag = (idx, check);

            check.Click += (_, ev) =>
            {
                ev.Handled = true;
                HandleSelectionClick(idx, isCtrl: true, isShift: false, jumpReaderIfPlain: false);
            };
            card.MouseLeftButtonDown += (_, ev) =>
            {
                if (ev.ClickCount == 2)
                {
                    ScrollToPage(idx);
                    ev.Handled = true;
                    return;
                }

                var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control;
                var shift = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift;
                _dragStartPoint = ev.GetPosition(null);
                _dragCandidateIndex = idx;

                if (ctrl || shift)
                {
                    _dragCollapseMultiOnClickUp = false;
                    HandleSelectionClick(idx, ctrl, shift, jumpReaderIfPlain: false);
                }
                else if (_selectedPages.Contains(idx) && _selectedPages.Count > 1)
                {
                    _dragCollapseMultiOnClickUp = true;
                }
                else
                {
                    _dragCollapseMultiOnClickUp = false;
                    HandleSelectionClick(idx, false, false, jumpReaderIfPlain: false);
                }
            };
            card.MouseLeftButtonUp += (_, _) =>
            {
                if (_dragCollapseMultiOnClickUp && _dragCandidateIndex == idx)
                {
                    HandleSelectionClick(idx, isCtrl: false, isShift: false, jumpReaderIfPlain: false);
                }
                _dragCollapseMultiOnClickUp = false;
                _dragCandidateIndex = -1;
            };
            card.MouseMove += (_, ev) =>
            {
                if (ev.LeftButton != MouseButtonState.Pressed || _dragCandidateIndex != idx || _isDraggingPagesSession) return;
                var cur = ev.GetPosition(null);
                if (Math.Abs(cur.X - _dragStartPoint.X) > 8 || Math.Abs(cur.Y - _dragStartPoint.Y) > 8)
                {
                    _dragCollapseMultiOnClickUp = false;
                    _dragCandidateIndex = -1;
                    StartPageDragSession(card, idx);
                }
            };

            _organizerCards.Add(card);
            OrganizerWrapPanel.Children.Add(card);
        }

        RefreshOrganizerCardsVisuals();

        // 异步填充卡片缩略图
        Task.Run(() =>
        {
            byte[] bytes;
            try { bytes = File.ReadAllBytes(activePath); } catch { return; }
            for (var i = 0; i < cardImgs.Count; i++)
            {
                var idx = i;
                try
                {
                    var data = PdfRenderService.RenderPageToBgra(bytes, idx, 85, false, false, 260, pw);
                    var bs = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (idx < cardImgs.Count) cardImgs[idx].Source = bs;
                    }, DispatcherPriority.Background);
                }
                catch { }
            }
        });
    }

    private void RefreshOrganizerCardsVisuals()
    {
        for (var i = 0; i < _organizerCards.Count; i++)
        {
            var card = _organizerCards[i];
            var sel = _selectedPages.Contains(i);
            card.Background = sel ? new SolidColorBrush(Color.FromRgb(232, 243, 255)) : Brushes.White;
            card.BorderBrush = sel ? new SolidColorBrush(Color.FromRgb(0, 103, 192)) : new SolidColorBrush(Color.FromRgb(210, 216, 226));
            card.BorderThickness = new Thickness(sel ? 2 : 1);
            if (card.Tag is ValueTuple<int, CheckBox> pair)
            {
                pair.Item2.IsChecked = sel;
            }
        }
        UpdateOrganizerToolbar();
    }

    private int ComputeOrganizerGridSlot(Point loc, out List<(int Index, Rect Frame)> frames)
    {
        frames = new List<(int Index, Rect Frame)>(_organizerCards.Count);
        if (_organizerCards.Count == 0) return 0;

        for (var i = 0; i < _organizerCards.Count; i++)
        {
            var c = _organizerCards[i];
            var topLeft = c.TranslatePoint(new Point(0, 0), OrganizerWrapPanel);
            frames.Add((i, new Rect(topLeft.X, topLeft.Y, Math.Max(1, c.ActualWidth), Math.Max(1, c.ActualHeight))));
        }

        // 按行聚拢卡片（与 macOS PageDropHelper.gridSlot 算法一致）
        var rows = new List<List<(int Index, Rect Frame)>>();
        foreach (var entry in frames)
        {
            var repMidY = entry.Frame.Top + entry.Frame.Height * 0.5;
            if (rows.Count > 0)
            {
                var lastRow = rows[^1];
                var rowMid = lastRow[0].Frame.Top + lastRow[0].Frame.Height * 0.5;
                if (Math.Abs(repMidY - rowMid) < Math.Max(40, lastRow[0].Frame.Height * 0.45))
                {
                    lastRow.Add(entry);
                    continue;
                }
            }
            rows.Add([entry]);
        }

        var bottomRow = rows[^1];
        var lastBottom = bottomRow.Max(r => r.Frame.Bottom);
        if (loc.Y > lastBottom + 14)
        {
            return _organizerCards.Count;
        }

        var matchedRow = rows.OrderBy(r => Math.Abs(loc.Y - r.Average(x => x.Frame.Top + x.Frame.Height * 0.5))).First();
        foreach (var card in matchedRow)
        {
            if (loc.X < card.Frame.Left + card.Frame.Width * 0.5)
            {
                return card.Index;
            }
        }
        return Math.Min(_organizerCards.Count, matchedRow[^1].Index + 1);
    }

    private void RenderOrganizerInsertionLine(int slot, List<(int Index, Rect Frame)> frames)
    {
        if (_activeOrganizerDropSlot == slot && OrganizerInsertionCanvas.Children.Count > 0) return;
        _activeOrganizerDropSlot = slot;
        OrganizerInsertionCanvas.Children.Clear();
        if (frames.Count == 0) return;

        double lineX, topY, height;
        if (slot < frames.Count)
        {
            var f = frames[slot].Frame;
            lineX = Math.Max(0, f.Left - 8);
            topY = f.Top;
            height = f.Height;
        }
        else
        {
            var f = frames[^1].Frame;
            lineX = f.Right + 6;
            topY = f.Top;
            height = f.Height;
        }

        var accent = new SolidColorBrush(Color.FromRgb(0, 120, 212));
        var bar = new Rectangle { Width = 3, Height = Math.Max(20, height), Fill = accent };
        var topDot = new Ellipse { Width = 8, Height = 8, Fill = accent };
        var botDot = new Ellipse { Width = 8, Height = 8, Fill = accent };

        Canvas.SetLeft(bar, lineX - 1.5);
        Canvas.SetTop(bar, topY);
        Canvas.SetLeft(topDot, lineX - 4);
        Canvas.SetTop(topDot, topY - 4);
        Canvas.SetLeft(botDot, lineX - 4);
        Canvas.SetTop(botDot, topY + height - 4);

        OrganizerInsertionCanvas.Children.Add(bar);
        OrganizerInsertionCanvas.Children.Add(topDot);
        OrganizerInsertionCanvas.Children.Add(botDot);
    }

    private void OnOrganizerDragOver(object sender, DragEventArgs e)
    {
        if (!_session.HasDocument)
        {
            e.Effects = DragDropEffects.None;
            return;
        }

        var isInternal = e.Data.GetDataPresent("GerbeePageDragList");
        var externalFiles = isInternal ? [] : ExtractSupportedExternalFiles(e.Data);
        if (!isInternal && externalFiles.Count == 0)
        {
            e.Effects = DragDropEffects.None;
            ClearAllDropIndicators();
            return;
        }

        e.Effects = isInternal ? DragDropEffects.Move : DragDropEffects.Copy;
        e.Handled = true;

        var slot = ComputeOrganizerGridSlot(e.GetPosition(OrganizerWrapPanel), out var frames);
        RenderOrganizerInsertionLine(slot, frames);
    }

    private void OnOrganizerDragLeave(object sender, DragEventArgs e)
    {
        _activeOrganizerDropSlot = -1;
        OrganizerInsertionCanvas.Children.Clear();
    }

    private void OnOrganizerDrop(object sender, DragEventArgs e)
    {
        var slot = ComputeOrganizerGridSlot(e.GetPosition(OrganizerWrapPanel), out _);
        ClearAllDropIndicators();
        if (!_session.HasDocument) return;

        if (e.Data.GetDataPresent("GerbeePageDragList"))
        {
            var moving = ParseDragPageList(e.Data);
            e.Handled = true;
            ReorderMultiplePagesStaged(moving, slot);
            return;
        }

        var files = ExtractSupportedExternalFiles(e.Data);
        if (files.Count > 0)
        {
            e.Handled = true;
            InsertExternalFilesStaged(files, slot);
        }
    }

    private void UpdateOrganizerToolbar()
    {
        var count = _selectedPages.Count;
        OrganizerSelectionText.Text = $"已选 {count} / {_pageCount} 页（Ctrl/Shift 多选 · 拖出提取 · 拖入插页 · 双击进入阅读）";
        BtnOrgRotate.IsEnabled = count > 0;
        BtnOrgExtract.IsEnabled = count > 0;
        BtnOrgDelete.IsEnabled = count > 0 && count < _pageCount;
    }

    private void OnOrgSelectAllClick(object sender, RoutedEventArgs e)
    {
        _selectedPages.Clear();
        for (var i = 0; i < _pageCount; i++) _selectedPages.Add(i);
        _selectionAnchor = _pageCount > 0 ? 0 : null;
        RefreshOrganizerCardsVisuals();
        RefreshSidebarSelectionVisuals();
    }

    private void OnOrgClearSelectionClick(object sender, RoutedEventArgs e)
    {
        _selectedPages.Clear();
        _selectionAnchor = null;
        RefreshOrganizerCardsVisuals();
        RefreshSidebarSelectionVisuals();
    }

    private void OnOrgRotateSelectedClick(object sender, RoutedEventArgs e)
    {
        if (_selectedPages.Count > 0) RotatePagesStaged(_selectedPages.OrderBy(i => i).ToList(), 90);
    }

    private void OnOrgExtractSelectedClick(object sender, RoutedEventArgs e)
    {
        if (_selectedPages.Count > 0) ExtractPagesToFile(_selectedPages.OrderBy(i => i).ToList());
    }

    private void OnOrgDeleteSelectedClick(object sender, RoutedEventArgs e)
    {
        if (_selectedPages.Count > 0) DeletePagesStaged(_selectedPages.OrderBy(i => i).ToList());
    }

    // MARK: - 会话暂存页面操作（单/多页重排 / 外部插页 / 删除 / 旋转 / 提取）

    private void MovePage(int fromIndex, int toIndex)
    {
        if (!_session.HasDocument || fromIndex == toIndex) return;
        if (fromIndex < 0 || fromIndex >= _pageCount || toIndex < 0 || toIndex >= _pageCount) return;

        var destSlot = toIndex > fromIndex ? toIndex + 1 : toIndex;
        ReorderMultiplePagesStaged([fromIndex], destSlot);
    }

    private void ReorderMultiplePagesStaged(IReadOnlyList<int> movingPages, int destinationSlot)
    {
        if (!_session.HasDocument || movingPages.Count == 0) return;
        var currentOrder = Enumerable.Range(0, _pageCount).ToList();
        var nextOrder = PdfDocumentOperations.ReorderedOrder(_pageCount, movingPages, destinationSlot);
        if (currentOrder.SequenceEqual(nextOrder)) return;

        var movedCount = movingPages.Count;
        var removedBefore = movingPages.Count(i => i < Math.Clamp(destinationSlot, 0, _pageCount));
        var newStart = Math.Clamp(destinationSlot - removedBefore, 0, Math.Max(0, _pageCount - movedCount));

        var label = movedCount == 1
            ? $"移动第 {movingPages[0] + 1} 页"
            : $"重排 {movedCount} 页位置";

        StageInPlaceEdit(label, (src, dst, pw, _) =>
        {
            PdfDocumentOperations.ReorderMultiplePages(src, movingPages, destinationSlot, dst, pw);
        }, () =>
        {
            _selectedPages.Clear();
            for (var i = 0; i < movedCount; i++) _selectedPages.Add(newStart + i);
            _selectionAnchor = newStart;
            _currentPageIndex = newStart;
        });
    }

    private void InsertExternalFilesStaged(IReadOnlyList<string> externalPaths, int insertSlot)
    {
        if (!_session.HasDocument || externalPaths.Count == 0) return;
        var clampedSlot = Math.Clamp(insertSlot, 0, _pageCount);
        var insertedTotal = 0;
        var desc = externalPaths.Count == 1
            ? $"第 {clampedSlot + 1} 页位置插入「{Path.GetFileName(externalPaths[0])}」"
            : $"第 {clampedSlot + 1} 页位置插入 {externalPaths.Count} 个文件";

        StageInPlaceEdit(desc, (src, dst, pw, _) =>
        {
            insertedTotal = PdfDocumentOperations.InsertExternalFiles(src, externalPaths, clampedSlot, dst, pw);
        }, () =>
        {
            if (insertedTotal > 0)
            {
                _selectedPages.Clear();
                for (var i = 0; i < insertedTotal; i++) _selectedPages.Add(clampedSlot + i);
                _selectionAnchor = clampedSlot;
                _currentPageIndex = clampedSlot;
            }
        });
    }

    private void DeletePagesStaged(IReadOnlyList<int> indices)
    {
        if (!_session.HasDocument || indices.Count == 0) return;
        if (indices.Count >= _pageCount)
        {
            MessageBox.Show(this, "不能删除全部页面，文档至少需要保留 1 页。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }
        StageInPlaceEdit($"删除 {indices.Count} 页", (src, dst, pw, _) =>
        {
            PdfDocumentOperations.DeletePages(src, indices, dst, pw);
        }, () => _selectedPages.Clear());
    }

    private void RotatePagesStaged(IReadOnlyList<int> indices, int degrees)
    {
        if (!_session.HasDocument || indices.Count == 0) return;
        StageInPlaceEdit($"旋转 {indices.Count} 页 {degrees}°", (src, dst, pw, _) =>
        {
            PdfDocumentOperations.RotatePages(src, indices, degrees, dst, pw);
        });
    }

    private void ExtractPagesToFile(IReadOnlyList<int> indices)
    {
        if (!_session.HasDocument || indices.Count == 0) return;
        var anchor = _session.OutputAnchorPath ?? "document.pdf";
        var defName = Path.GetFileNameWithoutExtension(anchor) + "-提取.pdf";
        var outPath = DialogHelpers.PickSavePdf(this, "保存提取的页面", defName, Path.GetDirectoryName(anchor));
        if (outPath is null) return;

        var src = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        _ = RunBusyTaskAsync($"正在提取 {indices.Count} 页…", async _ =>
        {
            await Task.Run(() => PdfDocumentOperations.ExtractPages(src, indices, outPath, pw));
            return outPath;
        }, saved =>
        {
            SetStatus($"已提取 {indices.Count} 页到：{saved}");
            DialogHelpers.RevealInExplorer(saved);
        });
    }

    /// <summary>统一会话暂存编辑管线：后台执行 -> 提交到 25 步撤销栈 -> 刷新视图，绝不污染原目录。</summary>
    private void StageInPlaceEdit(
        string actionLabel,
        Action<string, string, string?, Action<double>> worker,
        Action? afterCommitBeforeReload = null,
        string? customDoneMessage = null)
    {
        if (!_session.HasDocument) return;
        var src = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        var dst = _session.AllocateTempOutputPath("edit");

        _ = RunBusyTaskAsync($"正在执行：{actionLabel}…", async progress =>
        {
            await Task.Run(() => worker(src, dst, pw, progress));
            return dst;
        }, produced =>
        {
            _session.CommitEditSnapshot(produced, actionLabel, newPassword: null);
            afterCommitBeforeReload?.Invoke();
            ReloadActiveSnapshot(preservePageIndex: true);
            SetStatus(customDoneMessage ?? $"已完成：{actionLabel}（已暂存，按 Ctrl+Z 撤销、Ctrl+S 保存）");
        });
    }

    // MARK: - 全文搜索与高亮

    private void OnSearchTextChanged(object sender, TextChangedEventArgs e)
    {
        BtnSearchClear.Visibility = string.IsNullOrEmpty(SearchBox.Text) ? Visibility.Collapsed : Visibility.Visible;
        if (string.IsNullOrWhiteSpace(SearchBox.Text))
        {
            ClearSearchState();
            return;
        }
        ExecuteSearch(SearchBox.Text, jumpToFirst: true);
    }

    private void OnSearchBoxKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            if ((Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift) NavigateSearchHit(-1);
            else NavigateSearchHit(+1);
            e.Handled = true;
        }
    }

    private void OnSearchPrevClick(object sender, RoutedEventArgs e) => NavigateSearchHit(-1);
    private void OnSearchNextClick(object sender, RoutedEventArgs e) => NavigateSearchHit(+1);
    private void OnSearchClearClick(object sender, RoutedEventArgs e)
    {
        SearchBox.Text = "";
        ClearSearchState();
    }

    private void ClearSearchState()
    {
        _searchHits = Array.Empty<SearchHit>();
        _currentHitIndex = -1;
        SearchHitText.Text = "";
        BtnSearchPrev.IsEnabled = false;
        BtnSearchNext.IsEnabled = false;
        DrawSearchHighlights();
    }

    private void ExecuteSearch(string query, bool jumpToFirst)
    {
        if (!_session.HasDocument) return;
        var active = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        try
        {
            _searchHits = PdfRenderService.SearchText(active, query, pw);
            _currentHitIndex = _searchHits.Count > 0 ? 0 : -1;
            BtnSearchPrev.IsEnabled = _searchHits.Count > 0;
            BtnSearchNext.IsEnabled = _searchHits.Count > 0;
            SearchHitText.Text = _searchHits.Count > 0 ? $"1 / {_searchHits.Count}" : "0 处";
            DrawSearchHighlights();
            if (jumpToFirst && _currentHitIndex >= 0)
            {
                ScrollToPage(_searchHits[0].PageIndex);
                SetStatus($"搜索命中 {_searchHits.Count} 处：{_searchHits[0].Snippet}");
            }
        }
        catch { }
    }

    private void NavigateSearchHit(int delta)
    {
        if (_searchHits.Count == 0) return;
        _currentHitIndex = (_currentHitIndex + delta + _searchHits.Count) % _searchHits.Count;
        SearchHitText.Text = $"{_currentHitIndex + 1} / {_searchHits.Count}";
        var hit = _searchHits[_currentHitIndex];
        ScrollToPage(hit.PageIndex);
        DrawSearchHighlights();
        SetStatus($"第 {hit.PageIndex + 1} 页：{hit.Snippet}");
    }

    private void DrawSearchHighlights()
    {
        foreach (var layer in _readerHighlightLayers) layer.Children.Clear();
        if (_searchHits.Count == 0) return;

        for (var hi = 0; hi < _searchHits.Count; hi++)
        {
            var hit = _searchHits[hi];
            if (hit.PageIndex < 0 || hit.PageIndex >= _readerHighlightLayers.Count) continue;
            var layer = _readerHighlightLayers[hit.PageIndex];
            var dim = _pageDims[hit.PageIndex];
            var sx = layer.Width / Math.Max(1.0, dim.WidthPt);
            var sy = layer.Height / Math.Max(1.0, dim.HeightPt);
            var isActive = hi == _currentHitIndex;

            foreach (var r in hit.Bounds)
            {
                var rect = new Rectangle
                {
                    Width = Math.Max(8, r.Width * sx),
                    Height = Math.Max(8, r.Height * sy),
                    Fill = new SolidColorBrush(isActive
                        ? Color.FromArgb(145, 255, 165, 0)
                        : Color.FromArgb(105, 255, 235, 59)),
                    Stroke = isActive ? Brushes.DarkOrange : null,
                    StrokeThickness = isActive ? 1.5 : 0
                };
                Canvas.SetLeft(rect, Math.Max(0, r.X * sx));
                Canvas.SetTop(rect, Math.Max(0, r.Y * sy));
                layer.Children.Add(rect);
            }
        }
    }

    // MARK: - 主工具栏按钮（合并 / 拆分 / 导出图片 / 压缩 / 批注 / 打印 / 更多）

    private void OnMergeClick(object sender, RoutedEventArgs e) => ShowMergeWithInitialFiles(null);
    private void OnRenameClick(object sender, RoutedEventArgs e) =>
        V1FeatureDialogs.ShowRenameByContentDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);

    private void ShowMergeWithInitialFiles(IEnumerable<string>? initial)
    {
        var choice = CoreToolDialogs.ShowMergeDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword, initial);
        if (choice is null) return;

        var pw = _session.CurrentPassword;
        _ = RunBusyTaskAsync($"正在合并 {choice.Inputs.Count} 个文件…", async progress =>
        {
            await Task.Run(() => PdfDocumentOperations.Merge(choice.Inputs, choice.OutputPath, pw, progress));
            return choice.OutputPath;
        }, outPath =>
        {
            SetStatus($"已合并 {choice.Inputs.Count} 个文件 → {Path.GetFileName(outPath)}");
            OpenPathAsync(outPath);
        });
    }

    private void OnSplitClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var opt = CoreToolDialogs.ShowSplitDialog(this, _session.OutputAnchorPath ?? "document.pdf", _pageCount);
        if (opt is null) return;

        var src = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        _ = RunBusyTaskAsync("正在拆分 PDF…", async progress =>
        {
            return await Task.Run(() => PdfDocumentOperations.Split(src, opt, pw, progress));
        }, outs =>
        {
            var dir = Path.GetDirectoryName(outs[0]) ?? opt.OutputDirectory;
            SetStatus($"已拆分为 {outs.Count} 个 PDF 到 {dir}");
            DialogHelpers.RevealInExplorer(dir);
        });
    }

    private void OnExportImagesClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var opt = CoreToolDialogs.ShowExportImagesDialog(
            this, _session.OutputAnchorPath ?? "document.pdf", _currentPageIndex,
            _selectedPages.OrderBy(i => i).ToList(), _pageCount, _prefs.DefaultExportDpi);
        if (opt is null) return;

        var src = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        _ = RunBusyTaskAsync("正在导出图片…", async progress =>
        {
            return await Task.Run(() => PdfRenderService.ExportImages(src, opt, pw, progress));
        }, imgs =>
        {
            SetStatus($"已导出 {imgs.Count} 张图片到 {opt.OutputDirectory}");
            DialogHelpers.RevealInExplorer(opt.OutputDirectory);
        });
    }

    private void OnCompressClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var size = new FileInfo(_session.ActiveWorkingPath!).Length;
        var choice = CoreToolDialogs.ShowCompressDialog(this, size);
        if (choice is null) return;

        CompressionResult? res = null;
        var src = _session.ActiveWorkingPath!;
        var pw = _session.CurrentPassword;
        var dst = _session.AllocateTempOutputPath("compress");

        if (choice.ExactTarget && choice.TargetBytes.HasValue)
        {
            _ = RunBusyTaskAsync($"正在精确压缩到 {ByteSizeFormatter.Format(choice.TargetBytes.Value)}…", async progress =>
                await Task.Run(() => PdfSizeTargetSolver.Solve(
                    src, dst,
                    new SizeTargetOptions(choice.TargetBytes.Value, KeepTextLayer: choice.KeepTextLayer, Password: pw),
                    progress)),
            sr =>
            {
                _session.CommitEditSnapshot(dst, $"精确压缩（目标 {ByteSizeFormatter.Format(sr.TargetBytes)}）", null);
                ReloadActiveSnapshot(preservePageIndex: true);
                SetStatus($"精确压缩：{ByteSizeFormatter.Format(sr.OriginalBytes)} → {ByteSizeFormatter.Format(sr.FinalBytes)}（误差 {sr.ErrorPercent:+0.0;-0.0;0}%）· {sr.Message}");
            });
            return;
        }

        _ = RunBusyTaskAsync($"正在压缩（{choice.Preset.DisplayName()}）…", async progress =>
        {
            res = await Task.Run(() => PdfDocumentOperations.Compress(
                new CompressionRequest(src, dst, choice.Preset, choice.TargetBytes, choice.KeepTextLayer, true, pw),
                progress));
            return res;
        }, r =>
        {
            _session.CommitEditSnapshot(dst, $"压缩（{r.UsedPreset.DisplayName()}）", null);
            ReloadActiveSnapshot(preservePageIndex: true);
            var msg = $"压缩：{ByteSizeFormatter.Format(r.OriginalBytes)} → {ByteSizeFormatter.Format(r.CompressedBytes)}（节省 {r.SavedPercent:F1}%）";
            if (!string.IsNullOrEmpty(r.Note)) msg += " · " + r.Note;
            SetStatus(msg);
        });
    }

    private void OnAnnotateClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var existing = PdfEnhancementService.ListAnnotations(_session.ActiveWorkingPath!, _currentPageIndex, _session.CurrentPassword);
        var dim = _pageDims[_currentPageIndex];
        var choice = CoreToolDialogs.ShowAnnotationDialog(this, _currentPageIndex, dim, existing);
        if (choice is null) return;

        if (choice.ClearPage)
        {
            StageInPlaceEdit($"清空第 {_currentPageIndex + 1} 页批注", (src, dst, pw, _) =>
                PdfEnhancementService.ClearAnnotations(src, _currentPageIndex, dst, pw));
        }
        else if (choice.AddSpec is not null)
        {
            var spec = choice.AddSpec;
            StageInPlaceEdit($"添加批注（第 {spec.PageIndex + 1} 页）", (src, dst, pw, _) =>
                PdfEnhancementService.AddAnnotation(src, spec, dst, pw));
        }
    }

    private void OnEditTextClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        if (_isTextEditMode)
        {
            if (TextEditorControl.ConfirmDiscardIfDirty()) ExitTextEditMode();
        }
        else
        {
            EnterTextEditMode();
        }
    }

    private void EnterTextEditMode()
    {
        if (!_session.HasDocument || _session.ActiveWorkingPath is null) return;
        CancelSelectionDrag();
        ClearTextSelection();
        _isOrganizerMode = false;
        _isTextEditMode = true;
        PageDimHud.Visibility = Visibility.Collapsed;
        UpdateChromeState();
        TextEditorControl.LoadDocument(
            _session.ActiveWorkingPath,
            _session.CurrentPassword,
            _pageCount,
            _pageDims,
            _currentPageIndex);
        SetStatus("已进入文字编辑模式：点击页面虚线框可就地修改文字、识别字体与字色");
    }

    private void ExitTextEditMode()
    {
        TextEditorControl.ResetState();
        _isTextEditMode = false;
        UpdateChromeState();
        UpdateCurrentPageDisplays(flashHud: false);
    }

    private void OnTextEditorApplyRequested(Dictionary<int, IReadOnlyList<EditableTextBlock>> editsByPage, bool removeUnderlyingText)
    {
        if (!_session.HasDocument) return;
        var editCount = editsByPage.Values.Sum(list => list.Count(b => b.IsModified));
        StageInPlaceEdit($"编辑 PDF 文字（{editCount} 处）", (src, dst, pw, progress) =>
        {
            PdfTextEditService.ApplyEdits(src, editsByPage, removeUnderlyingText, dst, pw, progress);
        }, () =>
        {
            TextEditorControl.ResetState();
            _isTextEditMode = false;
        }, $"已应用 {editCount} 处文字修改（已暂存，按 Ctrl+Z 撤销、Ctrl+S 保存）");
    }

    private void OnPrintClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var choice = CoreToolDialogs.ShowPrintModeDialog(this, _session.OutputAnchorPath ?? _session.DisplayFileName);
        if (choice is null) return;
        try
        {
            if (choice.SaveAsPdfConfig is not null && !string.IsNullOrEmpty(choice.SaveAsPdfPath))
            {
                var selected = _selectedPages.OrderBy(i => i).ToList();
                PdfPrintPreparation.PrepareToPdf(
                    _session.ActiveWorkingPath!,
                    choice.SaveAsPdfPath,
                    choice.SaveAsPdfConfig,
                    _session.CurrentPassword,
                    _currentPageIndex,
                    selected);
                SetStatus($"已按打印排版参数另存为 PDF：{choice.SaveAsPdfPath}");
                DialogHelpers.RevealInExplorer(choice.SaveAsPdfPath);
                return;
            }
            var ok = choice.IsNUp && choice.NUpOptions is not null
                ? PrintService.PrintNUp(_session.ActiveWorkingPath!, choice.NUpOptions, _session.DisplayFileName, _session.CurrentPassword)
                : PrintService.PrintPdf(_session.ActiveWorkingPath!, _session.DisplayFileName, _session.CurrentPassword);
            if (ok) SetStatus("已发送打印任务到 Windows 打印机。");
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"打印失败：{ex.Message}", "打印错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void OnAiAssistantClick(object sender, RoutedEventArgs e)
    {
        try
        {
            var path = _session.ActiveWorkingPath;
            var pw = _session.CurrentPassword;
            if (string.IsNullOrEmpty(path) || !File.Exists(path))
            {
                MessageBox.Show(this, "请先打开一个 PDF 文档再使用 AI 助手。", "AI 助手", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            V1FeatureDialogs.ShowAiAssistantDialog(this, path, pw,
                pIdx => ScrollToPage(pIdx),
                bms => StageInPlaceEdit($"AI 生成书签（{bms.Count} 项）", (s, d, pw2, _) => PdfBookmarkService.WriteLossless(bms, s, d, pw2)));
        }
        catch (Exception ex)
        {
            // 统一走 AiPaths.Log（2MB 轮转），不再无限累积 ai-error.log
            AiPaths.Log($"打开 AI 助手失败：{ex}");
            MessageBox.Show(this, "打开 AI 助手失败：" + ex.Message, "AI 助手", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // MARK: - 「更多」25 项工具统一分发

    private void OnMoreToolsClick(object sender, RoutedEventArgs e)
    {
        var act = MoreAndEnhancementDialogs.ShowMoreToolsDialog(this, _session.HasDocument);
        if (act is null) return;
        DispatchMoreTool(act.Value);
    }

    private void DispatchMoreTool(MoreToolAction action)
    {
        var selected = _selectedPages.OrderBy(i => i).ToList();
        var anchor = _session.OutputAnchorPath ?? "document.pdf";

        switch (action)
        {
            case MoreToolAction.EditText:
                EnterTextEditMode();
                break;

            case MoreToolAction.Watermark:
            {
                var r = MoreAndEnhancementDialogs.ShowWatermarkDialog(this, _currentPageIndex, selected, _pageCount);
                if (r is not null)
                    StageInPlaceEdit($"添加水印：{r.Options.Text}", (s, d, pw, _) => PdfEnhancementService.AddWatermark(s, r.Options, r.PageIndices, d, pw));
                break;
            }
            case MoreToolAction.HeaderFooter:
            {
                var r = MoreAndEnhancementDialogs.ShowHeaderFooterDialog(this, _currentPageIndex, selected, _pageCount);
                if (r is not null)
                    StageInPlaceEdit("添加页眉页脚", (s, d, pw, _) => PdfEnhancementService.AddHeaderFooter(s, r.Options, r.PageIndices, d, pw));
                break;
            }
            case MoreToolAction.Bookmarks:
            {
                var current = PdfEnhancementService.ReadBookmarks(_session.ActiveWorkingPath!, _session.CurrentPassword);
                var updated = MoreAndEnhancementDialogs.ShowBookmarksDialog(this, current, _currentPageIndex, _pageCount);
                if (updated is not null)
                    StageInPlaceEdit($"保存书签（{updated.Count} 项）", (s, d, pw, _) => PdfBookmarkService.WriteLossless(updated, s, d, pw));
                break;
            }
            case MoreToolAction.FormsAndStamp:
            {
                var fields = PdfEnhancementService.ReadFormFields(_session.ActiveWorkingPath!, _session.CurrentPassword);
                var r = MoreAndEnhancementDialogs.ShowFormsAndStampDialog(this, fields, _currentPageIndex, _pageCount);
                if (r is null) break;
                if (r.FormValuesToSave is not null)
                    StageInPlaceEdit("保存表单值", (s, d, pw, _) => PdfEnhancementService.FillFormFields(s, r.FormValuesToSave, d, pw));
                else if (r.StampImagePath is not null)
                    StageInPlaceEdit($"第 {r.StampPageIndex + 1} 页盖章", (s, d, pw, _) => PdfEnhancementService.StampImage(s, r.StampImagePath, r.StampPageIndex, r.StampRect, d, pw));
                break;
            }
            case MoreToolAction.Flatten:
                StageInPlaceEdit("拍平批注与表单", (s, d, pw, p) => PdfExtrasService.Flatten(s, d, null, pw, p));
                break;

            case MoreToolAction.EncryptDecrypt:
            {
                var r = MoreAndEnhancementDialogs.ShowEncryptDecryptDialog(this, anchor, _session.SourceWasEncrypted);
                if (r is null) break;
                var src = _session.ActiveWorkingPath!;
                var curPw = _session.CurrentPassword;
                _ = RunBusyTaskAsync(r.IsEncrypt ? "正在加密 PDF…" : "正在解密 PDF…", async _ =>
                {
                    await Task.Run(() =>
                    {
                        if (r.IsEncrypt) PdfEnhancementService.Encrypt(src, r.UserPassword, r.OwnerPassword, r.OutputPath, curPw);
                        else PdfEnhancementService.Decrypt(src, r.UserPassword, r.OutputPath);
                    });
                    return r.OutputPath;
                }, saved =>
                {
                    SetStatus($"{(r.IsEncrypt ? "加密" : "解密")}完成 → {saved}");
                    DialogHelpers.RevealInExplorer(saved);
                });
                break;
            }
            case MoreToolAction.Redact:
            {
                var rect = MoreAndEnhancementDialogs.ShowRedactDialog(this, _currentPageIndex, _pageDims[_currentPageIndex]);
                if (rect is not null)
                    StageInPlaceEdit($"真涂黑第 {_currentPageIndex + 1} 页", (s, d, pw, _) =>
                        PdfEnhancementService.Redact(s, new Dictionary<int, IReadOnlyList<PdfRectPt>> { [_currentPageIndex] = [rect] }, d, pw));
                break;
            }
            case MoreToolAction.ClearMetadata:
                StageInPlaceEdit("清理元数据", (s, d, pw, _) => PdfEnhancementService.ClearMetadata(s, d, pw));
                break;

            case MoreToolAction.EditMetadata:
            {
                var cur = PdfEnhancementService.ReadMetadata(_session.ActiveWorkingPath!, _session.CurrentPassword);
                var updated = MoreAndEnhancementDialogs.ShowEditMetadataDialog(this, cur);
                if (updated is not null)
                    StageInPlaceEdit("修改文档属性", (s, d, pw, _) => PdfEnhancementService.WriteMetadata(updated, s, d, pw));
                break;
            }
            case MoreToolAction.Ocr:
            {
                var choice = MoreAndEnhancementDialogs.ShowOcrDialog(this, _currentPageIndex, selected, _pageCount);
                if (choice is null) break;
                if (choice.MakeSearchablePdf)
                {
                    StageInPlaceEdit("离线 OCR 生成可搜索 PDF", (s, d, pw, p) =>
                        WindowsOcrService.MakeSearchablePdf(s, d, choice.PageIndices, choice.Options, pw, p));
                }
                else
                {
                    var src = _session.ActiveWorkingPath!;
                    var pw = _session.CurrentPassword;
                    _ = RunBusyTaskAsync("正在执行 Windows 离线 OCR 识别…", async p =>
                        await Task.Run(() => WindowsOcrService.Recognize(src, choice.PageIndices, choice.Options, pw, p)),
                        pages =>
                        {
                            var text = string.Join("\n\n", pages.Select(x => $"=== 第 {x.PageIndex + 1} 页 ({x.UsedLanguage}) ===\n{x.Text}"));
                            MoreAndEnhancementDialogs.ShowTextOutputDialog(this, "离线 OCR 识别结果", $"共识别 {pages.Count} 页", text);
                        });
                }
                break;
            }
            case MoreToolAction.Crop:
            {
                var opt = LayoutAndExtrasDialogs.ShowCropDialog(this, _pageDims[_currentPageIndex], _currentPageIndex, selected, _pageCount);
                if (opt is not null) StageInPlaceEdit("裁剪页面", (s, d, pw, p) => PdfLayoutService.Crop(s, opt, d, pw, p));
                break;
            }
            case MoreToolAction.PageSize:
            {
                var opt = LayoutAndExtrasDialogs.ShowPageSizeDialog(this);
                if (opt is not null) StageInPlaceEdit("修改页面尺寸", (s, d, pw, p) => PdfLayoutService.ChangePageSize(s, opt, d, pw, p));
                break;
            }
            case MoreToolAction.NUp:
            {
                var opt = LayoutAndExtrasDialogs.ShowNUpDialog(this);
                if (opt is not null) StageInPlaceEdit($"N 合 1（{opt.Columns}×{opt.Rows}）", (s, d, pw, p) => PdfLayoutService.NUp(s, opt, d, pw, p));
                break;
            }
            case MoreToolAction.Booklet:
            {
                var opt = LayoutAndExtrasDialogs.ShowBookletDialog(this, _pageCount);
                if (opt is not null) StageInPlaceEdit("生成小册子", (s, d, pw, p) => PdfLayoutService.MakeBooklet(s, opt, d, pw, p));
                break;
            }
            case MoreToolAction.Poster:
            {
                var r = LayoutAndExtrasDialogs.ShowPosterDialog(this, _currentPageIndex, selected, _pageCount);
                if (r is not null) StageInPlaceEdit("海报分块", (s, d, pw, p) => PdfLayoutService.MakePoster(s, r.Options, d, r.PageIndices, pw, p));
                break;
            }
            case MoreToolAction.Halve:
            {
                var v = LayoutAndExtrasDialogs.ShowHalveDialog(this);
                if (v.HasValue) StageInPlaceEdit(v.Value ? "一页拆两半（左右竖切）" : "一页拆两半（上下横切）",
                    (s, d, pw, p) => PdfLayoutService.HalvePages(s, v.Value, d, pw, p));
                break;
            }
            case MoreToolAction.ExtractEmbeddedImages:
            {
                var r = LayoutAndExtrasDialogs.ShowExtractEmbeddedImagesDialog(this, anchor);
                if (r is null) break;
                var src = _session.ActiveWorkingPath!;
                var pw = _session.CurrentPassword;
                _ = RunBusyTaskAsync("正在提取内嵌图片…", async p =>
                    await Task.Run(() => PdfImageExtractorService.Extract(src, r.OutputDirectory, r.Options, pw, p)),
                    imgs =>
                    {
                        SetStatus($"共提取 {imgs.Count} 张内嵌图片到 {r.OutputDirectory}");
                        if (imgs.Count > 0) DialogHelpers.RevealInExplorer(r.OutputDirectory);
                        else MessageBox.Show(this, "当前文档未检测到符合过滤条件的可解码内嵌图片。", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
                    });
                break;
            }
            case MoreToolAction.ExportWord:
            {
                var r = LayoutAndExtrasDialogs.ShowExportWordDialog(this, anchor);
                if (r is null) break;
                var src = _session.ActiveWorkingPath!;
                var pw = _session.CurrentPassword;
                _ = RunBusyTaskAsync("正在导出 Word 文档…", async p =>
                {
                    await Task.Run(() => PdfExtrasService.ExportWord(src, r.OutputPath, r.Strategy, pw, p));
                    return r.OutputPath;
                }, saved =>
                {
                    SetStatus($"已导出 Word → {saved}");
                    DialogHelpers.RevealInExplorer(saved);
                });
                break;
            }
            case MoreToolAction.ImportDocument:
                OnImportDocumentClick(this, new RoutedEventArgs());
                break;

            case MoreToolAction.Compare:
                LayoutAndExtrasDialogs.ShowCompareDialog(this, _session.ActiveWorkingPath!, _session.CurrentPassword);
                break;

            case MoreToolAction.Repair:
                OnRepairClick(this, new RoutedEventArgs());
                break;

            case MoreToolAction.ColorConvert:
            {
                var opt = LayoutAndExtrasDialogs.ShowColorDialog(this);
                if (opt is not null) StageInPlaceEdit($"色彩转换（{opt.Mode}）", (s, d, pw, p) => PdfExtrasService.ConvertColor(s, opt, d, pw, p));
                break;
            }
            case MoreToolAction.AnalyzeElements:
                LayoutAndExtrasDialogs.ShowAnalyzeElementsDialog(this, _session.ActiveWorkingPath!);
                break;

            case MoreToolAction.Workflow:
            {
                var r = LayoutAndExtrasDialogs.ShowWorkflowDialog(this, anchor);
                if (r is null) break;
                if (r.ExportDirectoryIfNeeded is not null)
                {
                    var src = _session.ActiveWorkingPath!;
                    var pw = _session.CurrentPassword;
                    var outPdf = OutputNaming.UniqueFilePath(r.ExportDirectoryIfNeeded, Path.GetFileNameWithoutExtension(anchor) + "-工作流", "pdf");
                    _ = RunBusyTaskAsync($"正在运行批量工作流（{r.Steps.Count} 步）…", async p =>
                        await Task.Run(() => PdfExtrasService.RunWorkflow(src, outPdf, r.Steps, pw,
                            (a, b, c, pr) => WindowsOcrService.MakeSearchablePdf(a, b, null, null, c, pr), p)),
                        res =>
                        {
                            SetStatus($"工作流完成，产出 {res.ProducedFiles.Count} 个文件");
                            DialogHelpers.RevealInExplorer(r.ExportDirectoryIfNeeded);
                        });
                }
                else
                {
                    StageInPlaceEdit($"批量工作流（{r.Steps.Count} 步）", (s, d, pw, p) =>
                        PdfExtrasService.RunWorkflow(s, d, r.Steps, pw,
                            (a, b, c, pr) => WindowsOcrService.MakeSearchablePdf(a, b, null, null, c, pr), p));
                }
                break;
            }
            case MoreToolAction.ExplorerMenu:
                SettingsAndAboutDialogs.ShowSettingsWindow(this, _prefs, initialTabIndex: 1);
                break;

            case MoreToolAction.Interleave:
                V1FeatureDialogs.ShowInterleaveDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.Bleed:
            {
                var opt = V1FeatureDialogs.ShowBleedDialog(this);
                if (opt is not null)
                    StageInPlaceEdit("出血位与裁切线", (s, d, pw, _) => PdfMarkDrawer.ApplyBleed(s, d, opt, pw));
                break;
            }
            case MoreToolAction.Outline:
            {
                var opt = V1FeatureDialogs.ShowOutlineDialog(this, _currentPageIndex, selected, _pageCount);
                if (opt is not null)
                    StageInPlaceEdit("文字转曲（Create Outlines）", (s, d, pw, p) => PdfOutlineService.Outline(s, d, opt, pw, p));
                break;
            }
            case MoreToolAction.StraddleSeal:
            {
                var opt = V1FeatureDialogs.ShowStraddleSealDialog(this, _pageCount);
                if (opt is not null)
                    StageInPlaceEdit("盖骑缝章", (s, d, pw, _) => PdfSealAndStampService.ApplyStraddleSeal(s, d, opt, pw));
                break;
            }
            case MoreToolAction.BatchStamp:
                V1FeatureDialogs.ShowBatchStampDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.InvoicePack:
                V1FeatureDialogs.ShowInvoicePackDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.MarkdownExport:
                if (_session.ActiveWorkingPath is not null)
                    V1FeatureDialogs.ShowMarkdownExportDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.StructuredData:
                if (_session.ActiveWorkingPath is not null)
                    V1FeatureDialogs.ShowStructuredDataDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.RenameByContent:
                V1FeatureDialogs.ShowRenameByContentDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.RenameFromList:
                V1FeatureDialogs.ShowRenameFromListDialog(this, _session.CurrentPassword);
                break;

            case MoreToolAction.AiAssistant:
                if (_session.ActiveWorkingPath is not null)
                    V1FeatureDialogs.ShowAiAssistantDialog(this, _session.ActiveWorkingPath, _session.CurrentPassword,
                        pIdx => ScrollToPage(pIdx),
                        bms => StageInPlaceEdit($"AI 生成书签（{bms.Count} 项）", (s, d, pw, _) => PdfBookmarkService.WriteLossless(bms, s, d, pw)));
                break;

            case MoreToolAction.Appearance:
            {
                var next = V1FeatureDialogs.ShowAppearanceDialog(this);
                if (next is not null)
                {
                    if (_session.ActiveWorkingPath is not null) BuildReaderPages();
                    SetStatus($"外观已更新：{next.Theme} / 页面滤镜：{next.PdfMode}");
                }
                break;
            }
            case MoreToolAction.BatchWorkflowV1:
                V1FeatureDialogs.ShowBatchWorkflowV1Dialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;

            case MoreToolAction.RepairV1:
                V1FeatureDialogs.ShowRepairV1Dialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
                break;
        }
    }

    private void OnImportDocumentClick(object sender, RoutedEventArgs e)
    {
        var choice = LayoutAndExtrasDialogs.ShowImportDocumentDialog(this);
        if (choice is null) return;
        if (!ConfirmDiscardIfDirty()) return;

        var tmp = Path.Combine(Path.GetTempPath(), $"gerbee-import-{Guid.NewGuid():N}.pdf");
        _ = RunBusyTaskAsync($"正在导入 {Path.GetFileName(choice.InputPath)}…", async p =>
        {
            await Task.Run(() => PdfExtrasService.ImportToPdf(choice.InputPath, tmp, choice.Options, p));
            return tmp;
        }, pdf =>
        {
            LoadPdfIntoSession(pdf, null, false, Path.GetFileNameWithoutExtension(choice.InputPath) + ".pdf", choice.InputPath, allowDirectSave: false);
            try { File.Delete(pdf); } catch { }
        });
    }

    private void OnRepairClick(object sender, RoutedEventArgs e)
    {
        var choice = LayoutAndExtrasDialogs.ShowRepairDialog(this, _session.ActiveWorkingPath);
        if (choice is null) return;
        var pw = choice.InputPath == _session.ActiveWorkingPath ? _session.CurrentPassword : null;

        _ = RunBusyTaskAsync("正在修复 PDF…", async p =>
            await Task.Run(() => PdfExtrasService.Repair(choice.InputPath, choice.OutputPath, pw, p)),
            res =>
            {
                SetStatus($"修复完成（{res.Method}，共 {res.PageCount} 页）：{res.Note}");
                if (choice.OpenAfterRepair) OpenPathAsync(res.OutputPath);
            });
    }

    // MARK: - 全屏 / 设置 / 关于 / 右键菜单

    private void OnToggleFullScreenClick(object sender, RoutedEventArgs e) => ToggleFullScreen();

    private void ToggleFullScreen()
    {
        if (!_isFullScreen)
        {
            _savedWindowState = WindowState;
            _savedWindowStyle = WindowStyle;
            _savedResizeMode = ResizeMode;
            _savedBounds = new Rect(Left, Top, Width, Height);

            AppTitleBar.Visibility = Visibility.Collapsed;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            WindowState = WindowState.Normal;
            WindowState = WindowState.Maximized;
            _isFullScreen = true;
            SetStatus("已进入全屏模式（按 F11 或 Esc 退出）");
        }
        else
        {
            AppTitleBar.Visibility = Visibility.Visible;
            WindowStyle = _savedWindowStyle;
            ResizeMode = _savedResizeMode;
            WindowState = _savedWindowState;
            if (_savedWindowState == WindowState.Normal)
            {
                Left = _savedBounds.Left;
                Top = _savedBounds.Top;
                Width = _savedBounds.Width;
                Height = _savedBounds.Height;
            }
            _isFullScreen = false;
            SetStatus("已退出全屏模式");
        }

        UpdateChromeState();
    }

    private void OnExplorerMenuClick(object sender, RoutedEventArgs e) =>
        SettingsAndAboutDialogs.ShowSettingsWindow(this, _prefs, initialTabIndex: 1);

    private void OnSettingsClick(object sender, RoutedEventArgs e) =>
        SettingsAndAboutDialogs.ShowSettingsWindow(this, _prefs, initialTabIndex: 0);

    private void OnAboutClick(object sender, RoutedEventArgs e) =>
        SettingsAndAboutDialogs.ShowAboutWindow(this, _prefs);

    // MARK: - 快捷键与拖拽

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control;
        var shift = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift;
        var inTextInput = Keyboard.FocusedElement is TextBoxBase;

        if (e.Key == Key.F11)
        {
            ToggleFullScreen();
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape && _isFullScreen)
        {
            ToggleFullScreen();
            e.Handled = true;
            return;
        }
        // Issue #29：Esc 清除文本选区（保留原有「全屏优先退出」语义：上面已先处理全屏）
        if (e.Key == Key.Escape && !inTextInput && _textSelection.HasSelection && !_isOrganizerMode && !_isTextEditMode)
        {
            CancelSelectionDrag();
            ClearTextSelection();
            e.Handled = true;
            return;
        }
        if (e.Key == Key.F3 && _session.HasDocument)
        {
            NavigateSearchHit(shift ? -1 : +1);
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Space && !ctrl && !inTextInput && _session.HasDocument && !_isOrganizerMode && !_isTextEditMode)
        {
            if (!_isSpaceHeld)
            {
                _isSpaceHeld = true;
                CancelSelectionDrag();
                UpdateReaderCursor();
            }
            e.Handled = true;
            return;
        }

        if (!ctrl) return;

        // Issue #29：Ctrl+C 复制选区 / Ctrl+A 全选（不干扰文本框/对话框/编辑/组织模式）
        if (e.Key == Key.C && !inTextInput && !_isOrganizerMode && !_isTextEditMode && _session.HasDocument)
        {
            if (_textSelection.HasSelection && !string.IsNullOrEmpty(GetSelectedText()))
            {
                CopyCurrentSelection();
                e.Handled = true;
                return;
            }
            // 无选区时不处理，让系统默认行为生效
        }
        if (e.Key == Key.A && !shift && !inTextInput && !_isOrganizerMode && !_isTextEditMode && _session.HasDocument)
        {
            SelectAllReaderText();
            e.Handled = true;
            return;
        }

        switch (e.Key)
        {
            case Key.O:
                OnOpenClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.S:
                if (_session.HasDocument) PerformSave(saveAs: shift);
                e.Handled = true;
                break;
            case Key.P:
                if (_session.HasDocument) OnPrintClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.F:
                if (_session.HasDocument) { SearchBox.Focus(); SearchBox.SelectAll(); }
                e.Handled = true;
                break;
            case Key.C when shift:
                if (_session.HasDocument && !_isTextEditMode && !_isOrganizerMode)
                {
                    CopyPageText(_currentPageIndex);
                    e.Handled = true;
                }
                break;
            case Key.G:
                if (_session.HasDocument) NavigateSearchHit(shift ? -1 : +1);
                e.Handled = true;
                break;
            case Key.E when shift:
                if (_session.HasDocument) OnEditTextClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.A when shift:
                if (_session.HasDocument)
                    V1FeatureDialogs.ShowAiAssistantDialog(this, _session.ActiveWorkingPath!, _session.CurrentPassword,
                        pIdx => ScrollToPage(pIdx),
                        bms => StageInPlaceEdit($"AI 生成书签（{bms.Count} 项）", (s, d, pw, _) => PdfBookmarkService.WriteLossless(bms, s, d, pw)));
                e.Handled = true;
                break;
            case Key.Z when !inTextInput:
                if (shift) OnRedoClick(this, new RoutedEventArgs());
                else OnUndoClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.Y when !inTextInput:
                OnRedoClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.OemPlus or Key.Add:
                if (_session.HasDocument) OnZoomInClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.OemMinus or Key.Subtract:
                if (_session.HasDocument) OnZoomOutClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
            case Key.D0 or Key.NumPad0:
                if (_session.HasDocument)
                {
                    if (_isTextEditMode) TextEditorControl.SetEditorZoom(1.0);
                    else SetZoom(1.0);
                }
                e.Handled = true;
                break;
            case Key.D9 or Key.NumPad9:
                if (_session.HasDocument && !_isTextEditMode) OnZoomFitPageClick(this, new RoutedEventArgs());
                e.Handled = true;
                break;
        }
    }

    private void OnWindowPreviewKeyUp(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Space && _isSpaceHeld)
        {
            _isSpaceHeld = false;
            EndReaderPan();
            UpdateReaderCursor();
        }
    }

    private void OnWindowDragOver(object sender, DragEventArgs e)
    {
        if (_isDraggingPagesSession || e.Data.GetDataPresent("GerbeePageDragList"))
        {
            e.Effects = DragDropEffects.None;
            e.Handled = true;
            return;
        }
        if (e.Data.GetDataPresent(DataFormats.FileDrop))
        {
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
        }
    }

    private void OnWindowDrop(object sender, DragEventArgs e)
    {
        if (_isDraggingPagesSession || e.Data.GetDataPresent("GerbeePageDragList"))
        {
            e.Handled = true;
            return;
        }
        if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
        {
            e.Handled = true;
            HandleDroppedOrPickedFiles(files);
        }
    }

    // MARK: - 通用异步忙碌进度条

    private async Task RunBusyTaskAsync<T>(string title, Func<Action<double>, Task<T>> work, Action<T> onSuccess)
    {
        if (_isBusy) return;
        _isBusy = true;
        BusyTitleText.Text = title;
        BusyProgressBar.Value = 0;
        BusyPercentText.Text = "0%";
        BusyOverlay.Visibility = Visibility.Visible;

        try
        {
            Action<double> report = p =>
            {
                var pct = Math.Clamp(p * 100.0, 0.0, 100.0);
                Dispatcher.BeginInvoke(() =>
                {
                    BusyProgressBar.Value = pct;
                    BusyPercentText.Text = $"{(int)Math.Round(pct)}%";
                });
            };
            var result = await work(report);
            BusyOverlay.Visibility = Visibility.Collapsed;
            _isBusy = false;
            onSuccess(result);
        }
        catch (Exception ex)
        {
            BusyOverlay.Visibility = Visibility.Collapsed;
            _isBusy = false;
            MessageBox.Show(this, ex.Message, "操作失败", MessageBoxButton.OK, MessageBoxImage.Error);
            SetStatus($"失败：{ex.Message}");
        }
    }

    private void SetStatus(string msg) => StatusLeftText.Text = msg;
}
