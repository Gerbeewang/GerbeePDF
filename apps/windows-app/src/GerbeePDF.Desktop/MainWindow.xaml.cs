// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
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
using GerbeePDF.Desktop.Dialogs;
using GerbeePDF.Ocr;
using Microsoft.Win32;
using Wpf.Ui.Controls;
using Button = System.Windows.Controls.Button;
using Image = System.Windows.Controls.Image;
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
    private bool _sidebarVisible = true;
    private bool _isBusy;

    // 多选页（组织模式 / 范围选择）
    private readonly HashSet<int> _selectedPages = new();

    // 渲染与搜索状态
    private CancellationTokenSource? _renderCts;
    private CancellationTokenSource? _thumbCts;
    private readonly List<Border> _readerPageContainers = new();
    private readonly List<Canvas> _readerHighlightLayers = new();
    private readonly List<Image> _readerPageImages = new();
    private IReadOnlyList<SearchHit> _searchHits = Array.Empty<SearchHit>();
    private int _currentHitIndex = -1;
    private bool _suppressThumbSelection;

    // 拖拽调序状态
    private Point _dragStartPoint;
    private int _dragSourceIndex = -1;
    private Border? _currentDropIndicatorBorder;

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
        _session.Dispose();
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
            _zoom = _prefs.DefaultZoom;
            _currentPageIndex = 0;
            _selectedPages.Clear();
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
            UpdateChromeState();
            return;
        }

        _pageDims = PdfRenderService.GetAllPageDimensions(active, _session.CurrentPassword);
        _pageCount = _pageDims.Count;
        _currentPageIndex = preservePageIndex
            ? Math.Clamp(_currentPageIndex, 0, Math.Max(0, _pageCount - 1))
            : 0;
        _selectedPages.RemoveWhere(i => i < 0 || i >= _pageCount);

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
        var label = _session.NextUndoLabel;
        if (_session.Undo() is not null)
        {
            ReloadActiveSnapshot(preservePageIndex: true);
            SetStatus($"已撤销：{label}（还可撤销 {_session.UndoStepsAvailable} 步）");
        }
    }

    private void OnRedoClick(object sender, RoutedEventArgs e)
    {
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

        BtnModeReader.Background = !_isOrganizerMode ? Brushes.White : Brushes.Transparent;
        BtnModeReader.FontWeight = !_isOrganizerMode ? FontWeights.SemiBold : FontWeights.Normal;
        BtnModeOrganizer.Background = _isOrganizerMode ? Brushes.White : Brushes.Transparent;
        BtnModeOrganizer.FontWeight = _isOrganizerMode ? FontWeights.SemiBold : FontWeights.Normal;

        ReaderScrollViewer.Visibility = !_isOrganizerMode ? Visibility.Visible : Visibility.Collapsed;
        OrganizerPanel.Visibility = _isOrganizerMode ? Visibility.Visible : Visibility.Collapsed;

        var titleDoc = has
            ? $"{(_session.HasUnsavedChanges ? "● " : "")}{_session.DisplayFileName} — GerbeePDF"
            : "GerbeePDF";
        Title = titleDoc;
        AppTitleBar.Title = titleDoc;

        ZoomPercentText.Text = $"{(int)Math.Round(_zoom * 100)}%";
        TotalPagesText.Text = $"/ {_pageCount} 页";
        BtnFullScreen.Content = _isFullScreen ? "退出全屏" : "全屏";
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

        _suppressThumbSelection = true;
        if (idx < ThumbnailList.Items.Count)
        {
            ThumbnailList.SelectedIndex = idx;
            ThumbnailList.ScrollIntoView(ThumbnailList.Items[idx]);
        }
        _suppressThumbSelection = false;

        if (flashHud && !_isOrganizerMode)
        {
            PageDimHud.Visibility = Visibility.Visible;
            _hudHideTimer.Stop();
            _hudHideTimer.Start();
        }
    }

    private void OnReaderHostMouseMove(object sender, MouseEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode) return;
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
        _renderCts?.Cancel();
        _renderCts = new CancellationTokenSource();
        var ct = _renderCts.Token;

        ReaderPagesPanel.Children.Clear();
        _readerPageContainers.Clear();
        _readerHighlightLayers.Clear();
        _readerPageImages.Clear();

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        for (var i = 0; i < _pageCount; i++)
        {
            var dim = _pageDims[i];
            var displayW = Math.Max(120, dim.WidthPt * (96.0 / 72.0) * _zoom);
            var displayH = Math.Max(120, dim.HeightPt * (96.0 / 72.0) * _zoom);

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

            var stack = new Grid { Width = displayW, Height = displayH, Background = Brushes.White };
            stack.Children.Add(img);
            stack.Children.Add(overlay);

            var card = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(206, 212, 222)),
                BorderThickness = new Thickness(1),
                Margin = new Thickness(0, 0, 0, 18),
                Child = stack,
                Tag = i
            };
            card.Effect = new System.Windows.Media.Effects.DropShadowEffect
            {
                BlurRadius = 10,
                ShadowDepth = 2,
                Opacity = 0.14,
                Color = Colors.Black
            };

            ReaderPagesPanel.Children.Add(card);
            _readerPageContainers.Add(card);
            _readerHighlightLayers.Add(overlay);
            _readerPageImages.Add(img);
        }

        DrawSearchHighlights();

        // 后台逐页异步渲染（优先渲染当前页附近，再渲染其余页，响应极快）
        var renderDpi = Math.Clamp(110.0 * _zoom, 72.0, 260.0);
        var order = Enumerable.Range(0, _pageCount)
            .OrderBy(i => Math.Abs(i - _currentPageIndex))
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
                    var data = PdfRenderService.RenderPageToBgra(bytes, pIdx, renderDpi, false, false, 3200, pw);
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

    private void ScrollToPage(int pageIndex)
    {
        if (pageIndex < 0 || pageIndex >= _readerPageContainers.Count) return;
        _currentPageIndex = pageIndex;
        if (_isOrganizerMode)
        {
            _isOrganizerMode = false;
            UpdateChromeState();
        }
        _readerPageContainers[pageIndex].BringIntoView();
        UpdateCurrentPageDisplays(flashHud: true);
    }

    private void OnReaderScrollChanged(object sender, ScrollChangedEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _readerPageContainers.Count == 0) return;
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
    }

    private void OnReaderPreviewMouseWheel(object sender, MouseWheelEventArgs e)
    {
        if ((Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
        {
            e.Handled = true;
            SetZoom(_zoom * (e.Delta > 0 ? 1.12 : 1.0 / 1.12));
        }
    }

    private void SetZoom(double newZoom)
    {
        _zoom = Math.Clamp(newZoom, 0.35, 3.5);
        ZoomPercentText.Text = $"{(int)Math.Round(_zoom * 100)}%";
        BuildReaderPages();
        UpdateCurrentPageDisplays(flashHud: true);
    }

    private void OnZoomInClick(object sender, RoutedEventArgs e) => SetZoom(_zoom * 1.15);
    private void OnZoomOutClick(object sender, RoutedEventArgs e) => SetZoom(_zoom / 1.15);

    private void OnZoomFitWidthClick(object sender, RoutedEventArgs e)
    {
        if (_pageCount == 0) return;
        var dim = _pageDims[Math.Clamp(_currentPageIndex, 0, _pageCount - 1)];
        var availW = Math.Max(300, ReaderScrollViewer.ViewportWidth - 64);
        var basePx = dim.WidthPt * (96.0 / 72.0);
        if (basePx > 10) SetZoom(availW / basePx);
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

    // MARK: - 左侧缩略图栏（异步渲染 + 拖拽调序 + 右键菜单）

    private void BuildThumbnails()
    {
        _thumbCts?.Cancel();
        _thumbCts = new CancellationTokenSource();
        var ct = _thumbCts.Token;

        _suppressThumbSelection = true;
        ThumbnailList.Items.Clear();

        var thumbImages = new List<Image>(_pageCount);
        for (var i = 0; i < _pageCount; i++)
        {
            var pageIdx = i;
            var img = new Image { Width = 128, Height = 166, Stretch = Stretch.Uniform };
            thumbImages.Add(img);

            var imgFrame = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(200, 206, 216)),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(2),
                Child = img
            };

            var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(6, 6, 6, 4) };
            stack.Children.Add(imgFrame);
            stack.Children.Add(new TextBlock
            {
                Text = $"第 {i + 1} 页",
                HorizontalAlignment = HorizontalAlignment.Center,
                FontSize = 11.5,
                Foreground = new SolidColorBrush(Color.FromRgb(64, 72, 84)),
                Margin = new Thickness(0, 4, 0, 0)
            });

            var dropBorder = new Border
            {
                BorderThickness = new Thickness(0, 3, 0, 0),
                BorderBrush = Brushes.Transparent,
                Child = stack,
                Tag = pageIdx,
                ContextMenu = BuildPageContextMenu(pageIdx)
            };

            ThumbnailList.Items.Add(dropBorder);
        }

        if (_currentPageIndex >= 0 && _currentPageIndex < ThumbnailList.Items.Count)
        {
            ThumbnailList.SelectedIndex = _currentPageIndex;
        }
        _suppressThumbSelection = false;

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        Task.Run(() =>
        {
            byte[] bytes;
            try { bytes = File.ReadAllBytes(activePath); } catch { return; }

            for (var i = 0; i < thumbImages.Count; i++)
            {
                if (ct.IsCancellationRequested) return;
                var idx = i;
                try
                {
                    var data = PdfRenderService.RenderPageToBgra(bytes, idx, 72, false, false, 200, pw);
                    var bs = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (!ct.IsCancellationRequested && idx < thumbImages.Count)
                        {
                            thumbImages[idx].Source = bs;
                        }
                    }, DispatcherPriority.Background);
                }
                catch { }
            }
        }, ct);
    }

    private ContextMenu BuildPageContextMenu(int pageIndex)
    {
        var menu = new ContextMenu();
        void Add(string header, Action action, bool enabled = true)
        {
            var mi = new System.Windows.Controls.MenuItem { Header = header, IsEnabled = enabled };
            mi.Click += (_, _) => action();
            menu.Items.Add(mi);
        }

        Add("跳转到此页", () => ScrollToPage(pageIndex));
        menu.Items.Add(new Separator());
        Add("上移一页", () => MovePage(pageIndex, pageIndex - 1), pageIndex > 0);
        Add("下移一页", () => MovePage(pageIndex, pageIndex + 1), pageIndex < _pageCount - 1);
        Add("旋转 90°", () => RotatePagesStaged([pageIndex], 90));
        Add("提取此页…", () => ExtractPagesToFile([pageIndex]));
        menu.Items.Add(new Separator());
        Add("删除此页", () => DeletePagesStaged([pageIndex]), _pageCount > 1);
        return menu;
    }

    private void OnThumbnailSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressThumbSelection || ThumbnailList.SelectedIndex < 0) return;
        ScrollToPage(ThumbnailList.SelectedIndex);
    }

    private void OnThumbnailMouseDown(object sender, MouseButtonEventArgs e)
    {
        _dragStartPoint = e.GetPosition(null);
        _dragSourceIndex = FindPageIndexFromVisual(e.OriginalSource as DependencyObject);
    }

    private void OnThumbnailMouseMove(object sender, MouseEventArgs e)
    {
        if (e.LeftButton != MouseButtonState.Pressed || _dragSourceIndex < 0) return;
        var cur = e.GetPosition(null);
        if (Math.Abs(cur.X - _dragStartPoint.X) > 6 || Math.Abs(cur.Y - _dragStartPoint.Y) > 6)
        {
            var src = _dragSourceIndex;
            _dragSourceIndex = -1;
            DragDrop.DoDragDrop(ThumbnailList, new DataObject("GerbeePageIndex", src), DragDropEffects.Move);
            ClearDropIndicator();
        }
    }

    private void OnThumbnailDragOver(object sender, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent("GerbeePageIndex"))
        {
            e.Effects = DragDropEffects.None;
            return;
        }
        e.Effects = DragDropEffects.Move;
        e.Handled = true;
        var border = FindTaggedBorder(e.OriginalSource as DependencyObject);
        SetDropIndicator(border);
    }

    private void OnThumbnailDragLeave(object sender, DragEventArgs e) => ClearDropIndicator();

    private void OnThumbnailDrop(object sender, DragEventArgs e)
    {
        ClearDropIndicator();
        if (!e.Data.GetDataPresent("GerbeePageIndex")) return;
        var from = (int)e.Data.GetData("GerbeePageIndex");
        var to = FindPageIndexFromVisual(e.OriginalSource as DependencyObject);
        if (to < 0) to = _pageCount - 1;
        e.Handled = true;
        if (from != to) MovePage(from, to);
    }

    private void SetDropIndicator(Border? target)
    {
        if (_currentDropIndicatorBorder == target) return;
        ClearDropIndicator();
        if (target is not null)
        {
            target.BorderBrush = new SolidColorBrush(Color.FromRgb(0, 120, 212));
            _currentDropIndicatorBorder = target;
        }
    }

    private void ClearDropIndicator()
    {
        if (_currentDropIndicatorBorder is not null)
        {
            _currentDropIndicatorBorder.BorderBrush = Brushes.Transparent;
            _currentDropIndicatorBorder = null;
        }
    }

    private static int FindPageIndexFromVisual(DependencyObject? dep)
    {
        var b = FindTaggedBorder(dep);
        return b?.Tag is int idx ? idx : -1;
    }

    private static Border? FindTaggedBorder(DependencyObject? dep)
    {
        while (dep is not null)
        {
            if (dep is Border b && b.Tag is int) return b;
            dep = VisualTreeHelper.GetParent(dep);
        }
        return null;
    }

    // MARK: - 组织多列网格视图（多选 + 拖拽调序 + 双击进入阅读）

    private void OnSwitchReaderClick(object sender, RoutedEventArgs e)
    {
        _isOrganizerMode = false;
        UpdateChromeState();
    }

    private void OnSwitchOrganizerClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        _isOrganizerMode = true;
        PageDimHud.Visibility = Visibility.Collapsed;
        BuildOrganizerGrid();
        UpdateChromeState();
    }

    private void BuildOrganizerGrid()
    {
        OrganizerWrapPanel.Children.Clear();
        UpdateOrganizerToolbar();

        var activePath = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        if (activePath is null) return;

        var cardImgs = new List<Image>(_pageCount);
        for (var i = 0; i < _pageCount; i++)
        {
            var idx = i;
            var isSelected = _selectedPages.Contains(idx);

            var img = new Image { Width = 152, Height = 200, Stretch = Stretch.Uniform };
            cardImgs.Add(img);

            var footer = new DockPanel { Margin = new Thickness(0, 6, 0, 0) };
            var check = new CheckBox { IsChecked = isSelected, Content = $"第 {idx + 1} 页", FontSize = 12, FontWeight = FontWeights.SemiBold };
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
                Background = isSelected ? new SolidColorBrush(Color.FromRgb(232, 243, 255)) : Brushes.White,
                BorderBrush = isSelected ? new SolidColorBrush(Color.FromRgb(0, 103, 192)) : new SolidColorBrush(Color.FromRgb(210, 216, 226)),
                BorderThickness = new Thickness(isSelected ? 2 : 1),
                Tag = idx,
                AllowDrop = true,
                Cursor = Cursors.Hand,
                ContextMenu = BuildPageContextMenu(idx),
                Child = inner
            };

            void ToggleSelect()
            {
                if (_selectedPages.Contains(idx)) _selectedPages.Remove(idx);
                else _selectedPages.Add(idx);
                var nowSel = _selectedPages.Contains(idx);
                check.IsChecked = nowSel;
                card.Background = nowSel ? new SolidColorBrush(Color.FromRgb(232, 243, 255)) : Brushes.White;
                card.BorderBrush = nowSel ? new SolidColorBrush(Color.FromRgb(0, 103, 192)) : new SolidColorBrush(Color.FromRgb(210, 216, 226));
                card.BorderThickness = new Thickness(nowSel ? 2 : 1);
                UpdateOrganizerToolbar();
            }

            check.Click += (_, ev) => { ev.Handled = true; ToggleSelect(); };
            card.MouseLeftButtonDown += (_, ev) =>
            {
                if (ev.ClickCount == 2)
                {
                    ScrollToPage(idx);
                    ev.Handled = true;
                    return;
                }
                _dragStartPoint = ev.GetPosition(null);
                _dragSourceIndex = idx;
                ToggleSelect();
            };
            card.MouseMove += (_, ev) =>
            {
                if (ev.LeftButton != MouseButtonState.Pressed || _dragSourceIndex < 0) return;
                var cur = ev.GetPosition(null);
                if (Math.Abs(cur.X - _dragStartPoint.X) > 8 || Math.Abs(cur.Y - _dragStartPoint.Y) > 8)
                {
                    var from = _dragSourceIndex;
                    _dragSourceIndex = -1;
                    DragDrop.DoDragDrop(card, new DataObject("GerbeePageIndex", from), DragDropEffects.Move);
                }
            };
            card.DragOver += (_, ev) =>
            {
                if (ev.Data.GetDataPresent("GerbeePageIndex"))
                {
                    ev.Effects = DragDropEffects.Move;
                    ev.Handled = true;
                    card.BorderBrush = new SolidColorBrush(Color.FromRgb(0, 120, 212));
                    card.BorderThickness = new Thickness(3);
                }
            };
            card.DragLeave += (_, _) =>
            {
                var sel = _selectedPages.Contains(idx);
                card.BorderBrush = sel ? new SolidColorBrush(Color.FromRgb(0, 103, 192)) : new SolidColorBrush(Color.FromRgb(210, 216, 226));
                card.BorderThickness = new Thickness(sel ? 2 : 1);
            };
            card.Drop += (_, ev) =>
            {
                if (!ev.Data.GetDataPresent("GerbeePageIndex")) return;
                var from = (int)ev.Data.GetData("GerbeePageIndex");
                ev.Handled = true;
                if (from != idx) MovePage(from, idx);
            };

            OrganizerWrapPanel.Children.Add(card);
        }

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

    private void UpdateOrganizerToolbar()
    {
        var count = _selectedPages.Count;
        OrganizerSelectionText.Text = $"已选 {count} / {_pageCount} 页（单击多选 · 拖拽调序 · 双击进入阅读）";
        BtnOrgRotate.IsEnabled = count > 0;
        BtnOrgExtract.IsEnabled = count > 0;
        BtnOrgDelete.IsEnabled = count > 0 && count < _pageCount;
    }

    private void OnOrgSelectAllClick(object sender, RoutedEventArgs e)
    {
        _selectedPages.Clear();
        for (var i = 0; i < _pageCount; i++) _selectedPages.Add(i);
        BuildOrganizerGrid();
    }

    private void OnOrgClearSelectionClick(object sender, RoutedEventArgs e)
    {
        _selectedPages.Clear();
        BuildOrganizerGrid();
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

    // MARK: - 会话暂存页面操作（拖拽重排 / 删除 / 旋转 / 提取）

    private void MovePage(int fromIndex, int toIndex)
    {
        if (!_session.HasDocument || fromIndex == toIndex) return;
        if (fromIndex < 0 || fromIndex >= _pageCount || toIndex < 0 || toIndex >= _pageCount) return;

        var order = Enumerable.Range(0, _pageCount).ToList();
        var item = order[fromIndex];
        order.RemoveAt(fromIndex);
        order.Insert(toIndex, item);

        StageInPlaceEdit($"调换页面顺序（第 {fromIndex + 1} → {toIndex + 1} 页）", (src, dst, pw, _) =>
        {
            PdfDocumentOperations.ReorderPages(src, order, dst, pw);
        }, () => _currentPageIndex = toIndex);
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

    private void OnPrintClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        var choice = CoreToolDialogs.ShowPrintModeDialog(this);
        if (choice is null) return;
        try
        {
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
                    StageInPlaceEdit($"保存书签（{updated.Count} 项）", (s, d, pw, _) => PdfEnhancementService.WriteBookmarks(updated, s, d, pw));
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
                    await Task.Run(() => PdfExtrasService.ExtractEmbeddedImages(src, r.OutputDirectory, r.Options, pw, p)),
                    imgs =>
                    {
                        SetStatus($"共提取 {imgs.Count} 张内嵌图片到 {r.OutputDirectory}");
                        if (imgs.Count > 0) DialogHelpers.RevealInExplorer(r.OutputDirectory);
                        else MessageBox.Show(this, "当前文档未检测到符合尺寸过滤条件的可解码内嵌图片。", "完成", MessageBoxButton.OK, MessageBoxImage.Information);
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
        if (e.Key == Key.F3 && _session.HasDocument)
        {
            NavigateSearchHit(shift ? -1 : +1);
            e.Handled = true;
            return;
        }

        if (!ctrl) return;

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
            case Key.G:
                if (_session.HasDocument) NavigateSearchHit(shift ? -1 : +1);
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
                if (_session.HasDocument) SetZoom(_zoom * 1.15);
                e.Handled = true;
                break;
            case Key.OemMinus or Key.Subtract:
                if (_session.HasDocument) SetZoom(_zoom / 1.15);
                e.Handled = true;
                break;
            case Key.D0 or Key.NumPad0:
                if (_session.HasDocument) SetZoom(1.0);
                e.Handled = true;
                break;
        }
    }

    private void OnWindowDragOver(object sender, DragEventArgs e)
    {
        if (e.Data.GetDataPresent(DataFormats.FileDrop))
        {
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
        }
    }

    private void OnWindowDrop(object sender, DragEventArgs e)
    {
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
