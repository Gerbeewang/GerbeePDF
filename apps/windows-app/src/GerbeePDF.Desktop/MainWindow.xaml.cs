// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.Specialized;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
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
using GerbeePDF.Desktop.Ui;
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
    /// <summary>#30 多文档标签页：本窗口的标签集合与活动标签。</summary>
    public WorkspaceViewModel Workspace { get; } = new();
    /// <summary>共享用户偏好单例，确保多窗口设置同步（W-22）。</summary>
    private AppUserPreferences _prefs => AppUserPreferences.Shared;
    /// <summary>当前界面实际展示中的标签，用于在切换标签前精准保存旧标签视图状态（W-02）。</summary>
    private DocumentTab? _displayedTab;
    private bool _isClosing;
    private bool _isConfirmingClose;
    // RunBusyTaskAsync 在成功/失败回调前已清除 _isBusy；合并仍须保护到结果接管与保存收尾结束。
    private bool _mergeInProgress;
    private bool HasPendingWindowTask => _isBusy || _mergeInProgress;
    private bool CanMoveTabs => !HasPendingWindowTask && !_isClosing && !_isConfirmingClose;

    /// <summary>当前活动标签的文档会话（无标签时为回退空会话）。</summary>
    private DocumentSessionManager _session => Workspace.ActiveTab?.Session ?? _fallbackSession;
    private readonly DocumentSessionManager _fallbackSession = new();

    /// <summary>当前活动标签（无标签时为 null）。</summary>
    private DocumentTab? ActiveTab => Workspace.ActiveTab;

    // 以下字段均转发到活动标签的视图状态，保证 141 处 _session. 与现有 UI 逻辑无需逐处改写，
    // 而每个标签各自保留页码/缩放/模式/选择/搜索状态。
    private IReadOnlyList<PageDimensionInfo> _pageDims
    {
        get => ActiveTab?.PageDims ?? Array.Empty<PageDimensionInfo>();
        set { if (ActiveTab is not null) ActiveTab.PageDims = value; }
    }
    private int _pageCount
    {
        get => ActiveTab?.PageCount ?? 0;
        set { if (ActiveTab is not null) ActiveTab.PageCount = value; }
    }
    private int _currentPageIndex
    {
        get => ActiveTab?.CurrentPageIndex ?? 0;
        set { if (ActiveTab is not null) ActiveTab.CurrentPageIndex = value; }
    }
    private double _zoom
    {
        get => ActiveTab?.Zoom ?? 1.0;
        set { if (ActiveTab is not null) ActiveTab.Zoom = value; }
    }
    private bool _isOrganizerMode
    {
        get => ActiveTab?.IsOrganizerMode ?? false;
        set { if (ActiveTab is not null) ActiveTab.IsOrganizerMode = value; }
    }
    private bool _isTextEditMode
    {
        get => ActiveTab?.IsTextEditMode ?? false;
        set { if (ActiveTab is not null) ActiveTab.IsTextEditMode = value; }
    }
    private bool _isRichMediaMode
    {
        get => ActiveTab?.IsRichMediaMode ?? false;
        set { if (ActiveTab is not null) ActiveTab.IsRichMediaMode = value; }
    }
    private bool _sidebarVisible
    {
        get => ActiveTab?.SidebarVisible ?? true;
        set { if (ActiveTab is not null) ActiveTab.SidebarVisible = value; }
    }

    // #28 自定义快捷键 + 老板键（老板键由应用级 BossKeyCoordinator.Shared 单例托管，W-03）
    private readonly Hotkeys.ShortcutDispatcher _shortcutDispatcher;
    private bool _shortcutInitialized;
    private bool _isBusy;

    // 抓手平移画布状态
    private bool _isHandPanMode
    {
        get => ActiveTab?.IsHandPanMode ?? false;
        set { if (ActiveTab is not null) ActiveTab.IsHandPanMode = value; }
    }
    private bool _isSpaceHeld;
    private bool _isPanningReader;
    private Point _panStartPoint;
    private double _panStartHOffset;
    private double _panStartVOffset;

    // 多选页（侧栏 & 组织视图共用，按标签隔离）
    private HashSet<int> _selectedPages => ActiveTab?.SelectedPages ?? _fallbackSelection;
    private readonly HashSet<int> _fallbackSelection = new();
    private int? _selectionAnchor
    {
        get => ActiveTab?.SelectionAnchor;
        set { if (ActiveTab is not null) ActiveTab.SelectionAnchor = value; }
    }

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
    private CancellationTokenSource? _organizerCts;
    private int _activeTextLayerGeneration;
    private readonly List<Border> _readerPageContainers = new();
    private readonly List<Canvas> _readerHighlightLayers = new();
    private readonly List<Image> _readerPageImages = new();
    private IReadOnlyList<SearchHit> _searchHits
    {
        get => ActiveTab?.SearchHits ?? Array.Empty<SearchHit>();
        set { if (ActiveTab is not null) ActiveTab.SearchHits = value; }
    }
    private int _currentHitIndex
    {
        get => ActiveTab?.CurrentHitIndex ?? -1;
        set { if (ActiveTab is not null) ActiveTab.CurrentHitIndex = value; }
    }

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

    // 拖拽调序 / 拖出提取临时目录（已按标签托管于 DocumentTab.DragExtractTempDirs，W-12）
    private Point _dragStartPoint;
    private int _dragCandidateIndex = -1;
    private bool _dragCollapseMultiOnClickUp;
    private bool _isDraggingPagesSession;

    // 左下角仿 Adobe 尺寸浮层计时器
    private readonly DispatcherTimer _hudHideTimer;
    private bool _hudHovered;

    // 自适应工具栏项原始测量宽度（DPI 变化时重新测量）
    private readonly List<(UIElement Element, double Width)> _toolbarItemWidths = new();
    private bool _toolbarMeasured;
    private bool _updatingOverflow;
    private bool? _prevHasDocumentForAnim;
    private bool _prevOrganizerModeForSlider;

    // 拖拽区高亮与防抖计时器
    private readonly DispatcherTimer _dragLeaveTimer;
    private bool _isDragOverActive;
    private readonly SolidColorBrush _dropBgBrush = new(Color.FromRgb(0xFA, 0xFC, 0xFF));
    private readonly SolidColorBrush _dropDashBrush = new(Color.FromRgb(0xCB, 0xD5, 0xE1));
    private readonly SolidColorBrush _statusDotBrush = new(WinUiTokens.StatusReady);

    // 底部非遮挡 Toast 提示条与文件打开串行队列
    private readonly DispatcherTimer _toastHideTimer;
    private bool _toastVisible;
    private readonly List<Button> _welcomeCardButtons = new();
    private readonly Queue<string> _pendingOpenQueue = new();
    private bool _drainingOpenQueue;

    // 全屏恢复状态
    private bool _isFullScreen;
    private WindowState _savedWindowState;
    private WindowStyle _savedWindowStyle;
    private ResizeMode _savedResizeMode;
    private Rect _savedBounds;

    public MainWindow()
    {
        InitializeComponent();

        // 绑定全新透明底品牌图标与全规格窗口/任务栏图标
        Icon = AppBrandIcons.GetWindowIcon();
        var brandPng = AppBrandIcons.GetBrandPng();
        TitleBarBrandIcon.Source = brandPng;
        WelcomeBrandIcon.Source = brandPng;

        RichMediaControl.ApplyRequested += OnRichMediaApplyRequested;
        RichMediaControl.ExitRequested += () => ExitRichMediaMode();
        RichMediaControl.DirtyStateChanged += dirty =>
        {
            if (ActiveTab is not null && ActiveTab.IsRichMediaMode)
            {
                ActiveTab.LiveRichMediaDirty = dirty;
                ActiveTab.NotifyStateChanged();
            }
            UpdateChromeState();
            RebuildTabStrip();
        };
        ClampWindowToWorkArea();
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";
        TitleBarVersionText.Text = $"v{GerbeeAppInfo.Version}";
        WelcomeVersionText.Text = $"v{GerbeeAppInfo.Version} · Windows x64 · {mode}";
        StatusRightText.Text = $"v{GerbeeAppInfo.Version} · {mode}";

        WelcomeDropBg.Background = _dropBgBrush;
        WelcomeDropDash.Stroke = _dropDashBrush;
        StatusDot.Fill = _statusDotBrush;

        _dragLeaveTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(85) };
        _dragLeaveTimer.Tick += (_, _) =>
        {
            _dragLeaveTimer.Stop();
            SetDropZoneActive(false);
        };

        _toastHideTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(3000) };
        _toastHideTimer.Tick += (_, _) =>
        {
            _toastHideTimer.Stop();
            HideToast();
        };

        MoreToolsOverlay.ToolSelected += DispatchMoreTool;
        var toolCount = MoreToolsCatalog.BuildAll().Count;
        WelcomeFooterHint.Text = $"支持快捷键 Ctrl+O 打开文件 · 点击工具栏「更多」或 Ctrl+K 查看全部 {toolCount} 项 PDF 工具";
        BuildWelcomeCards();
        WireToolbarButtonMotion();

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

        Workspace.Tabs.CollectionChanged += (_, _) =>
        {
            RebuildTabStrip();
            UpdateChromeState();
        };
        Workspace.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(WorkspaceViewModel.ActiveTab)) OnActiveTabChanged();
        };
        WorkspaceWindowRegistry.Shared.Register(this);
        Activated += (_, _) => WorkspaceWindowRegistry.Shared.LastActive = this;
        TabBarBorder.AllowDrop = true;
        TabBarBorder.DragOver += OnTabStripDragOver;
        TabBarBorder.Drop += OnTabStripDrop;
        TabItemsPanel.AllowDrop = true;
        TabItemsPanel.DragOver += OnTabStripDragOver;
        TabItemsPanel.Drop += OnTabStripDrop;
        RebuildTabStrip();
        UpdateChromeState();

        // #28 自定义快捷键 + 老板键（老板键由应用级 BossKeyCoordinator.Shared 统一管理，W-03）
        _shortcutDispatcher = new Hotkeys.ShortcutDispatcher(this);
    }

    // MARK: - #30 多标签栏与标签切换

    private void RebuildTabStrip()
    {
        if (TabItemsPanel is null) return;
        TabItemsPanel.Children.Clear();
        TabBarBorder.Visibility = Workspace.Tabs.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var tab in Workspace.Tabs)
        {
            var isActive = ReferenceEquals(tab, Workspace.ActiveTab);
            var title = tab.Title;
            var dirty = tab.IsDirty;

            var titleText = new TextBlock
            {
                Text = (dirty ? "● " : "") + title,
                FontSize = 12.5,
                FontWeight = isActive ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = new SolidColorBrush(Color.FromRgb(30, 35, 43)),
                VerticalAlignment = VerticalAlignment.Center,
                MaxWidth = 190,
                TextTrimming = TextTrimming.CharacterEllipsis
            };

            var closeBtn = new Button
            {
                Content = "✕",
                FontSize = 10,
                Width = 20,
                Height = 20,
                Padding = new Thickness(0),
                Margin = new Thickness(6, 0, 0, 0),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Foreground = new SolidColorBrush(Color.FromRgb(90, 98, 110)),
                Cursor = Cursors.Hand,
                ToolTip = "关闭标签 (Ctrl+W)",
                Focusable = false,
                Tag = tab
            };
            closeBtn.Click += (_, ev) =>
            {
                ev.Handled = true;
                CloseTabWithConfirm(tab);
            };

            var header = new DockPanel();
            DockPanel.SetDock(closeBtn, Dock.Right);
            header.Children.Add(closeBtn);
            header.Children.Add(titleText);

            var border = new Border
            {
                Child = header,
                Padding = new Thickness(10, 5, 8, 5),
                Margin = new Thickness(0, 0, 4, 0),
                CornerRadius = new CornerRadius(6),
                Cursor = Cursors.Hand,
                Background = isActive ? Brushes.White : Brushes.Transparent,
                BorderBrush = isActive ? new SolidColorBrush(Color.FromRgb(0, 103, 192)) : Brushes.Transparent,
                BorderThickness = new Thickness(1),
                Tag = tab,
                ToolTip = "拖动可重排或拖出为独立窗口；右键可关闭"
            };

            border.MouseLeftButtonDown += (_, ev) =>
            {
                if (ev.OriginalSource is DependencyObject dep && IsVisualDescendantOf(dep, closeBtn)) return;
                if (ev.ClickCount == 2)
                {
                    DetachTabToNewWindow(tab);
                    ev.Handled = true;
                }
            };
            border.PreviewMouseLeftButtonDown += (_, ev) =>
            {
                // 点击关闭按钮时不触发切换或拖拽候选（W-11）
                if (ev.OriginalSource is DependencyObject dep && IsVisualDescendantOf(dep, closeBtn))
                {
                    _tabDragCandidate = null;
                    return;
                }
                _tabDragStart = ev.GetPosition(null);
                _tabDragCandidate = tab;
            };
            border.PreviewMouseMove += (_, ev) =>
            {
                if (ev.LeftButton != MouseButtonState.Pressed || _tabDragCandidate is null || _isDraggingPagesSession) return;
                var cur = ev.GetPosition(null);
                if (Math.Abs(cur.X - _tabDragStart.X) > 8 || Math.Abs(cur.Y - _tabDragStart.Y) > 8)
                {
                    var dragTab = _tabDragCandidate;
                    _tabDragCandidate = null;
                    StartTabDragSession(border, dragTab);
                }
            };
            border.PreviewMouseLeftButtonUp += (_, ev) =>
            {
                if (ReferenceEquals(_tabDragCandidate, tab))
                {
                    _tabDragCandidate = null;
                    Workspace.ActiveTab = tab;
                }
            };

            border.ContextMenu = BuildTabContextMenu(tab);
            TabItemsPanel.Children.Add(border);
        }
        UpdateTabBarDensity();
    }

    private static bool IsVisualDescendantOf(DependencyObject? node, DependencyObject ancestor)
    {
        while (node is not null)
        {
            if (ReferenceEquals(node, ancestor)) return true;
            node = VisualTreeHelper.GetParent(node);
        }
        return false;
    }

    private Point _tabDragStart;
    private DocumentTab? _tabDragCandidate;

    private ContextMenu BuildTabContextMenu(DocumentTab tab)
    {
        var menu = new ContextMenu();
        var close = new MenuItem { Header = "关闭标签" };
        close.Click += (_, _) => CloseTabWithConfirm(tab);
        menu.Items.Add(close);
        var closeOthers = new MenuItem { Header = "关闭其他标签" };
        closeOthers.Click += (_, _) =>
        {
            foreach (var other in Workspace.Tabs.Where(t => !ReferenceEquals(t, tab)).ToList())
            {
                if (!CloseTabWithConfirm(other)) break;
            }
        };
        menu.Items.Add(closeOthers);
        menu.Items.Add(new Separator());
        var detach = new MenuItem { Header = "在新窗口中打开" };
        detach.Click += (_, _) => DetachTabToNewWindow(tab);
        menu.Items.Add(detach);
        return menu;
    }

    private void OnNewTabClick(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFileDialog
        {
            Title = "打开新标签：PDF、图片或可导入文档",
            Filter = "所有支持文件 (*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg;*.doc;*.docx;*.rtf;*.odt;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.md;*.markdown;*.txt;*.html;*.htm)|*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg;*.doc;*.docx;*.rtf;*.odt;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.md;*.markdown;*.txt;*.html;*.htm|PDF 文件 (*.pdf)|*.pdf|图片文件 (*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg)|*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg|Office 与文档 (*.doc;*.docx;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.rtf;*.odt;*.md;*.txt;*.html;*.htm)|*.doc;*.docx;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.rtf;*.odt;*.md;*.txt;*.html;*.htm|所有文件 (*.*)|*.*",
            Multiselect = true
        };
        if (dlg.ShowDialog(this) != true) return;
        HandleDroppedOrPickedFiles(dlg.FileNames);
    }

    private void OnDetachActiveTabClick(object sender, RoutedEventArgs e)
    {
        if (ActiveTab is not null) DetachTabToNewWindow(ActiveTab);
    }

    /// <summary>关闭标签：未保存确认；取消保留；关闭后清理会话/临时目录。</summary>
    private bool CloseTabWithConfirm(DocumentTab tab)
    {
        if (_isClosing || _isConfirmingClose || !Workspace.Tabs.Contains(tab)) return false;
        if (HasPendingWindowTask)
        {
            ShowToast("当前有后台任务正在处理，请稍候完成后再关闭标签", showUndo: false, isError: false);
            return false;
        }
        _isConfirmingClose = true;
        try
        {
            if (!ConfirmDiscardTab(tab)) return false;
            // 保存/放弃确认会进入嵌套消息循环，不能继续关闭已迁移或新增任务正在使用的标签。
            if (HasPendingWindowTask || !ReferenceEquals(tab.Owner, Workspace) || !Workspace.Tabs.Contains(tab)) return false;
            var wasActive = ReferenceEquals(tab, ActiveTab);
            // 仅当关闭的是当前活动标签时才重置共享的 TextEditorControl（W-10）
            if (tab.IsTextEditMode)
            {
                if (wasActive) TextEditorControl.ResetState();
                tab.IsTextEditMode = false;
            }
            if (ReferenceEquals(_displayedTab, tab)) _displayedTab = null;
            Workspace.Remove(tab);
            tab.Dispose();
            // Workspace.Remove 改变 ActiveTab 时已通过 OnActiveTabChanged 自动刷新；仅未触发变更时才补刷标签栏（W-12）
            if (!wasActive) RebuildTabStrip();
            return true;
        }
        finally
        {
            _isConfirmingClose = false;
        }
    }

    private void OnActiveTabChanged()
    {
        RestoreTabView();
    }

    /// <summary>切换离开指定标签前：保存其文字编辑草稿、滚动偏移、搜索词与 OCR 选择层缓存（W-02/W-08）。</summary>
    private void CaptureTabViewState(DocumentTab? old)
    {
        if (old is null) return;
        if (old.IsTextEditMode && TextEditorControl.IsLoaded)
        {
            old.TextEditDraft = TextEditorControl.SnapshotDraftBlocks()
                .ToDictionary(kv => kv.Key, kv => (IReadOnlyList<EditableTextBlock>)kv.Value);
            old.TextEditorZoom = TextEditorControl.EditorZoom;
            old.RemoveUnderlyingTextDraft = TextEditorControl.RemoveUnderlyingText;
        }
        if (old.IsRichMediaMode && RichMediaControl.IsLoaded)
        {
            RichMediaControl.SnapshotDraftTo(old.RichMediaDraft, old.RichMediaModifiedPages, out var rmZoom);
            old.RichMediaZoom = rmZoom;
            old.LiveRichMediaDirty = old.RichMediaModifiedPages.Count > 0;
        }
        old.ReaderVerticalOffset = ReaderScrollViewer.VerticalOffset;
        old.ReaderHorizontalOffset = ReaderScrollViewer.HorizontalOffset;
        if (old.HasDocument)
        {
            old.SearchText = SearchBox.Text;
            if (_textLayerManager is not null && _textLayerManager.Generation == _activeTextLayerGeneration)
            {
                var snap = _textLayerManager.SnapshotLayouts();
                if (snap.Count > 0)
                {
                    old.CachedTextLayouts = new Dictionary<int, PageTextLayout>(snap);
                }
            }
        }
    }

    private void CaptureActiveTabViewState() => CaptureTabViewState(_displayedTab ?? ActiveTab);

    private static void CancelAndDisposeCts(ref CancellationTokenSource? cts)
    {
        var old = cts;
        cts = null;
        if (old is null) return;
        try { old.Cancel(); } catch { }
        try { old.Dispose(); } catch { }
    }

    /// <summary>切换到活动标签后：先保存旧展示标签状态，再恢复新活动标签视图并重建渲染（W-02/W-06）。</summary>
    private void RestoreTabView()
    {
        // 先保存此前实际展示中的标签状态（切标签时 Workspace.ActiveTab 已先变，必须用 _displayedTab，W-02）
        if (_displayedTab is not null && !ReferenceEquals(_displayedTab, ActiveTab) && Workspace.Tabs.Contains(_displayedTab))
        {
            CaptureTabViewState(_displayedTab);
        }

        // 切标签时停止浮动播放器并使阅读态富媒体缓存失效（递增代际，防止旧标签异步结果串台）
        StopFloatingMediaPlayers();
        InvalidateRichMediaReaderCache();
        RichMediaControl.StopPlayerAndCleanup();

        // 停止并释放旧标签的后台渲染（含组织网格，W-18/W-22）
        CancelAndDisposeCts(ref _renderCts);
        CancelAndDisposeCts(ref _thumbCts);
        CancelAndDisposeCts(ref _organizerCts);

        var tab = ActiveTab;
        _displayedTab = tab;
        if (tab is null || !tab.HasDocument)
        {
            // W-06：关闭最后一个标签时停止后台 OCR 并释放所有渲染位图与面板引用
            ResetTextSelectionForDocument(null);
            // 仅重建页面容器（如缩放）时先摘下内联播放器，避免销毁 MediaElement 导致播放中断或跳回封面
        if (_activeReaderPlayerHost?.Parent is Panel prevHostParent)
        {
            prevHostParent.Children.Remove(_activeReaderPlayerHost);
        }

        ReaderPagesPanel.Children.Clear();
            _readerPageContainers.Clear();
            _readerHighlightLayers.Clear();
            _readerPageImages.Clear();
            _readerSelectionVisuals.Clear();
            _readerHitLayers.Clear();
            _selectionVisualByPage.Clear();
            _hitLayerByPage.Clear();
            ThumbnailItemsPanel.Children.Clear();
            _thumbCards.Clear();
            _thumbImages.Clear();
            _thumbRestingLines.Clear();
            _thumbActiveBars.Clear();
            OrganizerWrapPanel.Children.Clear();
            _organizerCards.Clear();

            WelcomeView.Visibility = Visibility.Visible;
            WorkspaceView.Visibility = Visibility.Collapsed;
            DocSubBar.Visibility = Visibility.Collapsed;
            TabBarBorder.Visibility = Workspace.Tabs.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            Title = "GerbeePDF";
            TitleBarDocText.Text = "";
            SidebarColumn.Width = new GridLength(0);
            SidebarPanel.Visibility = Visibility.Collapsed;
            SidebarSplitter.Visibility = Visibility.Collapsed;
            TextEditorControl.ResetState();
            RichMediaControl.ResetDraftState();
            UpdateChromeState();
            return;
        }

        // 恢复侧栏显示
        SidebarColumn.Width = tab.SidebarVisible ? new GridLength(196) : new GridLength(0);
        SidebarPanel.Visibility = tab.SidebarVisible ? Visibility.Visible : Visibility.Collapsed;
        SidebarSplitter.Visibility = tab.SidebarVisible ? Visibility.Visible : Visibility.Collapsed;

        // 恢复搜索框（避免 TextChanged 触发重新搜索两次）
        _suppressSearchTextChanged = true;
        SearchBox.Text = tab.SearchText;
        _suppressSearchTextChanged = false;
        _currentHitIndex = tab.CurrentHitIndex;
        SearchHitText.Text = tab.SearchHits.Count > 0
            ? $"{(tab.CurrentHitIndex >= 0 ? tab.CurrentHitIndex + 1 : 1)} / {tab.SearchHits.Count}"
            : "";
        BtnSearchClear.Visibility = string.IsNullOrEmpty(tab.SearchText) ? Visibility.Collapsed : Visibility.Visible;
        BtnSearchPrev.IsEnabled = tab.SearchHits.Count > 0;
        BtnSearchNext.IsEnabled = tab.SearchHits.Count > 0;

        // 刷新页尺寸（若尚未加载过）
        if (tab.PageCount == 0 && tab.Session.ActiveWorkingPath is string path && File.Exists(path))
        {
            tab.PageDims = PdfRenderService.GetAllPageDimensions(path, tab.Session.CurrentPassword);
            tab.PageCount = tab.PageDims.Count;
            if (tab.SelectedPages.Count == 0 && tab.PageCount > 0)
            {
                tab.SelectedPages.Add(tab.CurrentPageIndex);
                tab.SelectionAnchor = tab.CurrentPageIndex;
            }
        }

        // #29：切换标签后重置透明文本选择层，绑定到新活动标签的文档路径
        ResetTextSelectionForDocument(tab.Session.ActiveWorkingPath);
        BuildThumbnails();
        if (tab.IsOrganizerMode)
        {
            BuildOrganizerGrid();
            BuildReaderPages();
        }
        else
        {
            BuildReaderPages();
        }
        if (tab.IsTextEditMode)
        {
            TextEditorControl.LoadDocument(
                tab.Session.ActiveWorkingPath!,
                tab.Session.CurrentPassword,
                tab.PageCount,
                tab.PageDims,
                tab.CurrentPageIndex,
                tab.TextEditDraft.ToDictionary(kv => kv.Key, kv => kv.Value.ToList()),
                tab.TextEditorZoom,
                tab.RemoveUnderlyingTextDraft);
        }
        else
        {
            TextEditorControl.ResetState();
        }
        if (tab.IsRichMediaMode && !string.IsNullOrEmpty(tab.Session.ActiveWorkingPath))
        {
            tab.LiveRichMediaDirty = tab.RichMediaModifiedPages.Count > 0;
            RichMediaControl.LoadDocument(
                tab.Session.ActiveWorkingPath!,
                tab.Session.CurrentPassword,
                tab.PageCount,
                tab.PageDims,
                tab.CurrentPageIndex,
                tab.RichMediaDraft.Count > 0 ? tab.RichMediaDraft : null,
                tab.RichMediaModifiedPages.Count > 0 ? tab.RichMediaModifiedPages : null,
                tab.RichMediaZoom);
        }
        else
        {
            RichMediaControl.ResetDraftState();
        }

        UpdateChromeState();
        UpdateCurrentPageDisplays(flashHud: false);
        RebuildTabStrip();
        Dispatcher.BeginInvoke(() =>
        {
            // W-19：确认回调执行时仍是同一活动标签，防止快速切标签后滚动位置串台
            if (!ReferenceEquals(ActiveTab, tab)) return;
            ReaderScrollViewer.ScrollToVerticalOffset(Math.Max(0, tab.ReaderVerticalOffset));
            ReaderScrollViewer.ScrollToHorizontalOffset(Math.Max(0, tab.ReaderHorizontalOffset));
        }, DispatcherPriority.Loaded);
    }

    private void SwitchActiveTabView() => RestoreTabView();

    private bool _suppressSearchTextChanged;

    private void ClearSearchBoxSilently()
    {
        if (SearchBox is null) return;
        _suppressSearchTextChanged = true;
        SearchBox.Text = "";
        _suppressSearchTextChanged = false;
    }

    // MARK: - 标签拖拽：重排 / 拖出独立窗口

    private const string TabDragFormat = "GerbeeTabDragId";

    [StructLayout(LayoutKind.Sequential)]
    private struct Win32Point { public int X; public int Y; }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetCursorPos(out Win32Point lpPoint);

    /// <summary>获取鼠标当前屏幕像素坐标（W-11：WPF Mouse.GetPosition 在 DoDragDrop 结束后不可靠）。</summary>
    private Point GetScreenCursorPhysicalPoint()
    {
        if (GetCursorPos(out var pt)) return new Point(pt.X, pt.Y);
        return PointToScreen(Mouse.GetPosition(this));
    }

    private Point PhysicalToDip(Point physicalScreenPoint)
    {
        var src = PresentationSource.FromVisual(this);
        if (src?.CompositionTarget is not null)
        {
            return src.CompositionTarget.TransformFromDevice.Transform(physicalScreenPoint);
        }
        return physicalScreenPoint;
    }

    private void StartTabDragSession(DependencyObject source, DocumentTab tab)
    {
        if (!CanMoveTabs || !Workspace.Tabs.Contains(tab)) return;
        var data = new DataObject();
        data.SetData(TabDragFormat, tab.Id.ToString());
        _tabDragOrigin = tab;
        var effect = DragDropEffects.None;
        try
        {
            effect = DragDrop.DoDragDrop(source, data, DragDropEffects.Move);
        }
        finally
        {
            _tabDragOrigin = null;
        }
        // 未落在任何窗口 Drop 目标：用 Win32 GetCursorPos + TabBarBorder 真实屏幕矩形判断是否拖出（W-11）
        if (effect == DragDropEffects.None && CanMoveTabs && Workspace.Tabs.Contains(tab) && TabBarBorder.ActualHeight > 0)
        {
            var pt = GetScreenCursorPhysicalPoint();
            // 拒绝落到忙碌/关闭确认中的窗口时，不应被兜底逻辑误当成“拖到桌面”再拆出新窗。
            if (WorkspaceWindowRegistry.Shared.Windows.Any(w => w.IsVisible && !w.CanMoveTabs
                && w.WindowState != WindowState.Minimized
                && new Rect(w.PointToScreen(new Point(0, 0)),
                    w.PointToScreen(new Point(w.ActualWidth, w.ActualHeight))).Contains(pt))) return;
            var barTopLeft = TabBarBorder.PointToScreen(new Point(0, 0));
            var barBottomRight = TabBarBorder.PointToScreen(new Point(TabBarBorder.ActualWidth, TabBarBorder.ActualHeight));
            var inOwnTabBar = pt.X >= barTopLeft.X - 8 && pt.X <= barBottomRight.X + 8
                              && pt.Y >= barTopLeft.Y - 8 && pt.Y <= barBottomRight.Y + 8;
            if (!inOwnTabBar)
            {
                DetachTabToNewWindow(tab);
            }
        }
    }

    private DocumentTab? _tabDragOrigin;

    private bool CanAcceptTabDrag(IDataObject data)
    {
        if (!CanMoveTabs || data.GetData(TabDragFormat) is not string text || !Guid.TryParse(text, out var tabId)) return false;
        var sourceWindow = WorkspaceWindowRegistry.Shared.FindWindowWithTab(tabId);
        return sourceWindow is not null && sourceWindow.CanMoveTabs;
    }

    private void OnTabStripDragOver(object sender, DragEventArgs e)
    {
        if (e.Data.GetDataPresent(TabDragFormat))
        {
            e.Effects = CanAcceptTabDrag(e.Data) ? DragDropEffects.Move : DragDropEffects.None;
            e.Handled = true;
        }
    }

    private void OnTabStripDrop(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(TabDragFormat) is not string idText || !Guid.TryParse(idText, out var tabId)) return;
        e.Handled = true;
        if (!CanAcceptTabDrag(e.Data))
        {
            e.Effects = DragDropEffects.None;
            return;
        }
        var sourceWindow = WorkspaceWindowRegistry.Shared.FindWindowWithTab(tabId);
        if (sourceWindow is null) return;
        var tab = sourceWindow.Workspace.Find(tabId);
        if (tab is null) return;

        var pos = e.GetPosition(TabItemsPanel);
        var targetIndex = ComputeTabDropIndex(pos.X);

        if (ReferenceEquals(sourceWindow, this))
        {
            Workspace.MoveTab(tabId, targetIndex);
        }
        else
        {
            MoveTabFromWindow(sourceWindow, tab, targetIndex);
            Activate();
        }
    }

    /// <summary>跨窗口迁移标签：保留文字编辑态与草稿，源窗口空标签时直接 Close 避免僵尸窗（W-01/W-10/W-12）。</summary>
    private void MoveTabFromWindow(MainWindow sourceWindow, DocumentTab tab, int targetIndex)
    {
        // 任务持有的工作快照不能迁入空闲窗口后被关闭；目标窗口收尾/关闭时也不能接管新标签。
        if (!CanMoveTabs || !sourceWindow.CanMoveTabs || !sourceWindow.Workspace.Tabs.Contains(tab)) return;
        if (ReferenceEquals(sourceWindow.ActiveTab, tab))
        {
            sourceWindow.CaptureTabViewState(tab);
            sourceWindow.StopFloatingMediaPlayers();
            if (tab.IsTextEditMode) sourceWindow.TextEditorControl.ResetState();
            if (tab.IsRichMediaMode)
            {
                sourceWindow.RichMediaControl.StopPlayerAndCleanup();
                sourceWindow.RichMediaControl.ResetDraftState();
            }
            sourceWindow._displayedTab = null;
        }
        sourceWindow.Workspace.Remove(tab);
        Workspace.AttachTab(tab, targetIndex);
        if (sourceWindow.Workspace.Tabs.Count == 0)
        {
            sourceWindow.Close();
        }
    }

    private int ComputeTabDropIndex(double x)
    {
        var idx = 0;
        foreach (var child in TabItemsPanel.Children)
        {
            if (child is FrameworkElement fe)
            {
                var left = fe.TranslatePoint(new Point(0, 0), TabItemsPanel).X;
                var mid = left + fe.ActualWidth / 2;
                if (x > mid) idx++;
            }
        }
        return Math.Clamp(idx, 0, Workspace.Tabs.Count);
    }

    /// <summary>把标签从本窗口迁移到新的独立窗口（保留同一个 Session/撤销栈/未保存状态与文字编辑态，W-01/W-10/W-11）。</summary>
    private bool DetachTabToNewWindow(DocumentTab tab)
    {
        if (!CanMoveTabs || !Workspace.Tabs.Contains(tab)) return false;
        // 仅剩 1 个标签时不再拆出，避免源窗口变成 Hide() 僵尸窗口导致进程永不退出（W-01）
        if (Workspace.Tabs.Count <= 1) return false;

        // 迁移前保存草稿与滚动位置，并保留 tab.IsTextEditMode 供新窗口自动恢复（W-10）
        if (ReferenceEquals(tab, ActiveTab))
        {
            CaptureTabViewState(tab);
            StopFloatingMediaPlayers();
            if (tab.IsTextEditMode) TextEditorControl.ResetState();
            if (tab.IsRichMediaMode)
            {
                RichMediaControl.StopPlayerAndCleanup();
                RichMediaControl.ResetDraftState();
            }
            _displayedTab = null;
        }
        Workspace.Remove(tab);

        var newWin = new MainWindow();
        newWin.WindowStartupLocation = WindowStartupLocation.Manual;
        var dipPos = PhysicalToDip(GetScreenCursorPhysicalPoint());
        var work = SystemParameters.WorkArea;
        var newW = Math.Max(920, Math.Min(Width, 1400));
        var newH = Math.Max(620, Math.Min(Height, 980));
        newWin.Left = Math.Clamp(dipPos.X - 80, work.Left + 8, Math.Max(work.Left + 8, work.Right - newW));
        newWin.Top = Math.Clamp(dipPos.Y - 30, work.Top + 8, Math.Max(work.Top + 8, work.Bottom - newH));
        newWin.Width = newW;
        newWin.Height = newH;
        newWin.Show();
        newWin.Workspace.AttachTab(tab);
        newWin.Activate();
        return true;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        InitializeShortcuts();
    }

    // MARK: - #28 快捷键 / 老板键接线

    /// <summary>当前是否有可用于快捷键的文档上下文（无文档时需文档的动作不执行）。</summary>
    internal bool HasDocumentForShortcut => _session.HasDocument;

    /// <summary>供应用级老板键协调器读写本窗口全屏状态（W-03）。</summary>
    internal bool IsFullScreenMode => _isFullScreen;
    internal void ExitFullScreenForBossKey() { if (_isFullScreen) ToggleFullScreen(); }
    internal void EnterFullScreenForBossKey() { if (!_isFullScreen) ToggleFullScreen(); }

    /// <summary>窗口加载后初始化：启动应用级唯一老板键协调器（W-03）。</summary>
    public void InitializeShortcuts()
    {
        if (_shortcutInitialized) return;
        _shortcutInitialized = true;
        Hotkeys.BossKeyCoordinator.Shared.EnsureInitialized();
        Activated += (_, _) => Hotkeys.BossKeyCoordinator.Shared.NoteExternallyShown();
    }

    /// <summary>老板键状态文本（设置页展示注册失败原因，如被其他程序占用）。</summary>
    internal string? BossKeyStatusMessage => Hotkeys.BossKeyCoordinator.Shared.StatusMessage;

    /// <summary>执行动作（快捷键 / 分配器统一入口）；返回是否实际执行。</summary>
    internal bool DispatchCommand(CommandId id)
    {
        var def = CommandRegistry.Definition(id);
        if (def is { RequiresDocument: true } && !_session.HasDocument) return false;
        var routed = new RoutedEventArgs();
        switch (id)
        {
            case CommandId.FileOpen: OnOpenClick(this, routed); return true;
            case CommandId.FileMerge: OnMergeClick(this, routed); return true;
            case CommandId.FileRename: OnRenameClick(this, routed); return true;
            case CommandId.FileSplit: OnSplitClick(this, routed); return true;
            case CommandId.FileExportImages: OnExportImagesClick(this, routed); return true;
            case CommandId.FileCompress: OnCompressClick(this, routed); return true;
            case CommandId.FileSave: return PerformSave(saveAs: false);
            case CommandId.FileSaveAs: return PerformSave(saveAs: true);
            case CommandId.FilePrint: OnPrintClick(this, routed); return true;
            case CommandId.FileBatchPrint: OnBatchPrintClick(this, routed); return true;
            case CommandId.FileImportDocument: OnImportDocumentClick(this, routed); return true;
            case CommandId.FileRepair: OnRepairClick(this, routed); return true;

            case CommandId.EditUndo: OnUndoClick(this, routed); return true;
            case CommandId.EditRedo: OnRedoClick(this, routed); return true;
            case CommandId.EditTextToggle: OnEditTextClick(this, routed); return true;
            case CommandId.RichMediaToggle: OnRichMediaClick(this, routed); return true;

            case CommandId.PageOrganizerMode: OnSwitchOrganizerClick(this, routed); return true;
            case CommandId.ViewReaderMode: OnSwitchReaderClick(this, routed); return true;
            case CommandId.PageSelectAll: OnOrgSelectAllClick(this, routed); return true;
            case CommandId.PageClearSelection: OnOrgClearSelectionClick(this, routed); return true;
            case CommandId.PageRotate90: OnOrgRotateSelectedClick(this, routed); return true;
            case CommandId.PageExtract: OnOrgExtractSelectedClick(this, routed); return true;
            case CommandId.PageDelete: OnOrgDeleteSelectedClick(this, routed); return true;
            case CommandId.PagePrev: OnPrevPageClick(this, routed); return true;
            case CommandId.PageNext: OnNextPageClick(this, routed); return true;
            case CommandId.ViewZoomIn: OnZoomInClick(this, routed); return true;
            case CommandId.ViewZoomOut: OnZoomOutClick(this, routed); return true;
            case CommandId.ViewZoomActual:
                if (_isTextEditMode) TextEditorControl.SetEditorZoom(1.0);
                else if (_isRichMediaMode) RichMediaControl.ResetZoom();
                else SetZoom(1.0);
                return true;
            case CommandId.ViewZoomFitPage: OnZoomFitPageClick(this, routed); return true;
            case CommandId.ViewZoomFitWidth: OnZoomFitWidthClick(this, routed); return true;
            case CommandId.ViewToggleHandPan: OnToggleHandToolClick(this, routed); return true;
            case CommandId.ViewCycleDisplayMode:
                CycleDisplayFilter();
                return true;
            case CommandId.ViewSearchNext: OnSearchNextClick(this, routed); return true;
            case CommandId.ViewSearchPrev: OnSearchPrevClick(this, routed); return true;
            case CommandId.ViewSearchClear: OnSearchClearClick(this, routed); return true;

            case CommandId.AppSettings: OnSettingsClick(this, routed); return true;
            case CommandId.AppAbout: OnAboutClick(this, routed); return true;
            case CommandId.AppCheckUpdate:
                SettingsAndAboutDialogs.ShowSettingsWindow(this, _prefs, initialTabIndex: 2);
                return true;
            case CommandId.AppExplorerMenu: OnExplorerMenuClick(this, routed); return true;
            case CommandId.AppAiAssistant: OnAiAssistantClick(this, routed); return true;
            case CommandId.AppMoreTools: OnMoreToolsClick(this, routed); return true;
            // 兼容跨端经典入口 ID，确保绑定后有明确动作（W-14）
            case CommandId.MorePrepressChain: DispatchMoreTool(MoreToolAction.Bleed); return true;
            case CommandId.MoreSignature: DispatchMoreTool(MoreToolAction.FormsAndStamp); return true;
            case CommandId.MoreWorkflowLegacy: DispatchMoreTool(MoreToolAction.Workflow); return true;
        }

        if (id == CommandId.MoreAnnotation)
        {
            OnAnnotateClick(this, routed);
            return true;
        }
        if (id == CommandId.MoreAppearance)
        {
            var next = V1FeatureDialogs.ShowAppearanceDialog(this);
            if (next is not null)
            {
                if (_session.ActiveWorkingPath is not null) BuildReaderPages();
                SetStatus($"外观已更新：{next.Theme} / 页面滤镜：{next.PdfMode}");
            }
            return true;
        }
        if (id == CommandId.MoreRepairV1)
        {
            V1FeatureDialogs.ShowRepairV1Dialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
            return true;
        }
        if (id == CommandId.AppBatchWorkflowV1)
        {
            V1FeatureDialogs.ShowBatchWorkflowV1Dialog(this, _session.ActiveWorkingPath, _session.CurrentPassword);
            return true;
        }
        // 「更多」工具 / 其余动作统一复用现有 DispatchMoreTool（MoreToolShortcutMap 覆盖全部 40 项）
        if (Hotkeys.MoreToolShortcutMap.TryMap(id, out var moreAction))
        {
            DispatchMoreTool(moreAction);
            return true;
        }
        return false;
    }

    private void CycleDisplayFilter()
    {
        var cur = PdfAppearanceService.Load();
        var nextMode = cur.PdfMode switch
        {
            PdfDisplayFilterMode.Original => PdfDisplayFilterMode.Inverted,
            PdfDisplayFilterMode.Inverted => PdfDisplayFilterMode.Grayscale,
            PdfDisplayFilterMode.Grayscale => PdfDisplayFilterMode.PaperGray,
            _ => PdfDisplayFilterMode.Original,
        };
        var next = new AppearanceSettings { Theme = cur.Theme, PdfMode = nextMode };
        PdfAppearanceService.Save(next);
        if (_session.ActiveWorkingPath is not null) BuildReaderPages();
        SetStatus($"页面显示模式已切换：{nextMode}");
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
            else if (File.Exists(args[i]) || Directory.Exists(args[i]))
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
            case "batchprint":
                ShowBatchPrintDialog(files);
                break;
            default:
                // #30：外部多文件打开 → 每个文件各开一个标签（合并仅走显式 --action merge 或合并按钮）
                HandleDroppedOrPickedFiles(files.ToArray());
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

    /// <summary>确认单个标签是否有未保存修改（文字编辑草稿 + 会话脏状态）；支持非活动标签草稿检查（W-10）。</summary>
    private bool ConfirmDiscardTab(DocumentTab tab)
    {
        if (tab.IsRichMediaMode && ReferenceEquals(tab, ActiveTab))
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return false;
            RichMediaControl.StopPlayerAndCleanup();
            RichMediaControl.ResetDraftState();
            tab.RichMediaDraft.Clear();
            tab.RichMediaModifiedPages.Clear();
            tab.LiveRichMediaDirty = false;
            tab.IsRichMediaMode = false;
            tab.NotifyStateChanged();
        }
        else if (tab.HasUnappliedRichMediaDraft)
        {
            var ansRm = MessageBox.Show(this, $"「{tab.Title}」中有尚未应用的富媒体修改。关闭将丢失这些修改，是否放弃？", "未应用的富媒体修改", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (ansRm != MessageBoxResult.Yes) return false;
            tab.RichMediaDraft.Clear();
            tab.RichMediaModifiedPages.Clear();
            tab.LiveRichMediaDirty = false;
            tab.IsRichMediaMode = false;
            tab.NotifyStateChanged();
        }
        if (tab.IsTextEditMode && ReferenceEquals(tab, ActiveTab))
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return false;
            TextEditorControl.ResetState();
            tab.TextEditDraft.Clear();
            tab.IsTextEditMode = false;
        }
        else if (tab.HasUnappliedTextDraft)
        {
            var draftAns = MessageBox.Show(
                this,
                $"「{tab.Title}」在文字编辑模式中有尚未应用的文字修改草稿。关闭将丢失这些草稿，是否放弃？",
                "未应用的文字草稿",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);
            if (draftAns != MessageBoxResult.Yes) return false;
            tab.TextEditDraft.Clear();
            tab.IsTextEditMode = false;
        }
        if (!tab.Session.HasUnsavedChanges) return true;
        var ans = MessageBox.Show(
            this,
            $"「{tab.Session.DisplayFileName}」有尚未保存的修改，是否先保存？",
            "未保存的修改",
            MessageBoxButton.YesNoCancel,
            MessageBoxImage.Warning);

        if (ans == MessageBoxResult.Cancel) return false;
        if (ans == MessageBoxResult.Yes)
        {
            // 保存必须针对该标签自己的会话，而不是当前活动标签
            return PerformSaveTab(tab, saveAs: false);
        }
        return true;
    }

    private bool ConfirmDiscardIfDirty() => ActiveTab is null || ConfirmDiscardTab(ActiveTab);

    private void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        if (_isClosing || _isConfirmingClose)
        {
            e.Cancel = true;
            return;
        }
        if (HasPendingWindowTask)
        {
            e.Cancel = true;
            ShowToast("当前有后台任务正在处理，请稍候完成后再关闭窗口", showUndo: false, isError: false);
            return;
        }
        // 模态确认期间仍会处理异步回调；只有标签集合与任务状态均未变化才可释放会话。
        var expectedTabs = Workspace.Tabs.ToArray();
        _isConfirmingClose = true;
        try
        {
            foreach (var tab in expectedTabs)
            {
                if (!ConfirmDiscardTab(tab))
                {
                    e.Cancel = true;
                    return;
                }
                if (HasPendingWindowTask || !Workspace.Tabs.SequenceEqual(expectedTabs))
                {
                    e.Cancel = true;
                    ShowToast("确认期间文档或任务已变化，请检查所有标签后再次关闭", showUndo: false, isError: false);
                    return;
                }
            }
            if (HasPendingWindowTask || !Workspace.Tabs.SequenceEqual(expectedTabs))
            {
                e.Cancel = true;
                return;
            }
        }
        finally
        {
            _isConfirmingClose = false;
        }
        _isClosing = true;
        StopFloatingMediaPlayers();
        RichMediaControl.StopPlayerAndCleanup();
        RichMediaControl.ResetDraftState();
        CancelAndDisposeCts(ref _renderCts);
        CancelAndDisposeCts(ref _thumbCts);
        CancelAndDisposeCts(ref _organizerCts);
        StopAutoScroll();
        _textLayerManager?.Dispose();
        _textLayerManager = null;
        TextEditorControl.ResetState();
        // #30：逐个标签清理临时目录与资源（含标签自己的 Session）
        foreach (var tab in Workspace.Tabs.ToList())
        {
            foreach (var dir in tab.DragExtractTempDirs)
            {
                try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); } catch { }
            }
            tab.DragExtractTempDirs.Clear();
            tab.Dispose();
        }
        _displayedTab = null;
        Workspace.Tabs.Clear();
        Workspace.ActiveTab = null;
        SharedAvailableUpdateChanged -= OnSharedAvailableUpdateChanged;
        _updatePopupHideTimer?.Stop();
        WorkspaceWindowRegistry.Shared.Unregister(this);
    }

    private void CleanupDragTempDirs()
    {
        if (ActiveTab is null) return;
        foreach (var dir in ActiveTab.DragExtractTempDirs)
        {
            try
            {
                if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
            }
            catch { }
        }
        ActiveTab.DragExtractTempDirs.Clear();
    }

    private void OnOpenClick(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFileDialog
        {
            Title = "打开 PDF、图片或可导入文档",
            Filter = "所有支持文件 (*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg;*.doc;*.docx;*.rtf;*.odt;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.md;*.markdown;*.txt;*.html;*.htm)|*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg;*.doc;*.docx;*.rtf;*.odt;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.md;*.markdown;*.txt;*.html;*.htm|PDF 文件 (*.pdf)|*.pdf|图片文件 (*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg)|*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.tif;*.tiff;*.bmp;*.gif;*.ico;*.avif;*.svg|Office 与文档 (*.doc;*.docx;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.rtf;*.odt;*.md;*.txt;*.html;*.htm)|*.doc;*.docx;*.ppt;*.pptx;*.xls;*.xlsx;*.csv;*.rtf;*.odt;*.md;*.txt;*.html;*.htm|所有文件 (*.*)|*.*",
            Multiselect = true
        };
        if (dlg.ShowDialog(this) != true) return;
        HandleDroppedOrPickedFiles(dlg.FileNames);
    }

    /// <summary>#30：多文件打开 → 串行排队，每个文件各开一个标签（不再并发争抢忙碌槽位或 N 连弹窗）。</summary>
    private void HandleDroppedOrPickedFiles(string[] paths)
    {
        var valid = paths.Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p)).ToList();
        if (valid.Count == 0) return;
        foreach (var p in valid) _pendingOpenQueue.Enqueue(p);
        if (!_drainingOpenQueue) _ = DrainPendingOpenQueueAsync();
    }

    private async Task DrainPendingOpenQueueAsync()
    {
        if (_drainingOpenQueue) return;
        _drainingOpenQueue = true;
        var failures = new List<(string Name, string Reason)>();
        try
        {
            while (_pendingOpenQueue.Count > 0)
            {
                // 若此时正好有其他后台任务在运行，短暂等待释放后再继续打开队列
                while (_isBusy && !_isClosing)
                {
                    await Task.Delay(120);
                }
                if (_isClosing) break;
                var path = _pendingOpenQueue.Dequeue();
                var (ok, reason) = await OpenPathAsNewTabAsync(path);
                if (!ok && !string.IsNullOrWhiteSpace(reason))
                {
                    failures.Add((Path.GetFileName(path), reason));
                }
            }
        }
        finally
        {
            _drainingOpenQueue = false;
        }

        if (failures.Count > 0 && !_isClosing)
        {
            var summary = failures.Count == 1
                ? $"未能打开 {failures[0].Name}：{failures[0].Reason}"
                : $"有 {failures.Count} 个文件未能打开：\n" + string.Join("\n", failures.Take(8).Select(f => $"• {f.Name}：{f.Reason}"))
                    + (failures.Count > 8 ? $"\n…其余 {failures.Count - 8} 个已省略" : "");
            SetStatus(failures.Count == 1 ? $"未能打开：{failures[0].Name}" : $"已跳过 {failures.Count} 个无法打开的文件", AppStatusKind.Error);
            ShowToast(failures.Count == 1 ? $"未能打开：{failures[0].Name}" : $"已跳过 {failures.Count} 个无法打开的文件", showUndo: false, isError: true);
            MessageBox.Show(this, summary, "部分文件未能打开", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    /// <summary>以新标签打开单个文件（图片/导入文档先转临时 PDF 并用后清理）；失败返回原因以便批次汇总提示（W-12/R12-W01）。</summary>
    private async Task<(bool Ok, string? Reason)> OpenPathAsNewTabAsync(string filePath)
    {
        if (!File.Exists(filePath)) return (false, "文件不存在");
        string? tempConvertedPdf = null;
        try
        {
            string? workingPath = filePath;
            string? password = null;
            var sourceWasEncrypted = false;
            var displayName = Path.GetFileName(filePath);
            var anchor = filePath;
            var allowDirectSave = true;

            if (OutputNaming.IsSupportedImage(filePath))
            {
                var tmpPdf = Path.Combine(Path.GetTempPath(), $"gerbee-img-{Guid.NewGuid():N}.pdf");
                tempConvertedPdf = tmpPdf;
                string? convertErr = null;
                var t = await RunBusyTaskAsync<bool?>($"正在转换图片：{displayName}…", async _ =>
                {
                    try
                    {
                        await Task.Run(() => PdfDocumentOperations.ConvertImageToPdf(filePath, tmpPdf));
                        return true;
                    }
                    catch (Exception ex)
                    {
                        convertErr = ex.Message;
                        return false;
                    }
                });
                if (t != true) return (false, convertErr ?? "图片转换失败");
                workingPath = tmpPdf;
                displayName = Path.GetFileNameWithoutExtension(filePath) + ".pdf";
                allowDirectSave = false;
            }
            else if (!OutputNaming.IsPdf(filePath) && PdfExtrasService.IsSupportedImportDocument(filePath))
            {
                var tmpPdf = Path.Combine(Path.GetTempPath(), $"gerbee-import-{Guid.NewGuid():N}.pdf");
                tempConvertedPdf = tmpPdf;
                string? convertErr = null;
                var t = await RunBusyTaskAsync<bool?>($"正在转换文档：{displayName}…", async progress =>
                {
                    try
                    {
                        await Task.Run(() => PdfExtrasService.ImportToPdf(filePath, tmpPdf, new ImportDocumentOptions(), progress));
                        return true;
                    }
                    catch (Exception ex)
                    {
                        convertErr = ex.Message;
                        return false;
                    }
                });
                if (t != true) return (false, convertErr ?? "文档转换失败");
                workingPath = tmpPdf;
                displayName = Path.GetFileNameWithoutExtension(filePath) + ".pdf";
                allowDirectSave = false;
            }
            else if (OutputNaming.IsPdf(filePath))
            {
                // PDF 文件：检测是否需要打开密码（独立于当前标签，不影响已有标签）
                var (encrypted, needsPw) = PdfRenderService.CheckEncryptionStatus(filePath);
                sourceWasEncrypted = encrypted;
                allowDirectSave = !encrypted;
                if (needsPw)
                {
                    var wrong = false;
                    while (true)
                    {
                        var input = CoreToolDialogs.ShowPasswordDialog(this, Path.GetFileName(filePath), retryWrong: wrong);
                        if (input is null) return (false, null); // 用户取消密码输入，不作为错误弹窗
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
                            return (false, $"无法打开文档：{ex.Message}");
                        }
                    }
                }
            }
            else
            {
                var ext = Path.GetExtension(filePath);
                return (false, $"不支持的文件格式（{(string.IsNullOrEmpty(ext) ? "无扩展名" : ext)}），支持 PDF、常见图片（JPG/PNG/HEIC/WebP/TIFF/BMP/GIF/ICO/AVIF/SVG）及 Office/CSV/RTF/MD/TXT/HTML");
            }

            LoadPdfIntoNewTab(workingPath!, password, sourceWasEncrypted, displayName, anchor, allowDirectSave);
            return (true, null);
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
        finally
        {
            if (tempConvertedPdf is not null && File.Exists(tempConvertedPdf))
            {
                try { File.Delete(tempConvertedPdf); } catch { }
            }
        }
    }

    /// <summary>以新标签打开（兼容单文件入口）。保留工作区已有标签，不再替换当前文档。</summary>
    private void OpenPathAsync(string filePath) => HandleDroppedOrPickedFiles([filePath]);

    private void LoadPdfIntoNewTab(
        string workingPath,
        string? password,
        bool sourceWasEncrypted,
        string displayName,
        string outputAnchorPath,
        bool allowDirectSave)
    {
        var tab = new DocumentTab();
        try
        {
            tab.Session.OpenDocument(workingPath, password, sourceWasEncrypted, displayName, outputAnchorPath, allowDirectSave);
            AddPreparedDocumentTab(tab);
        }
        catch (Exception ex)
        {
            tab.Dispose();
            MessageBox.Show(this, $"打开失败：{ex.Message}", "错误", MessageBoxButton.OK, MessageBoxImage.Error);
            return;
        }
        SetStatus($"已打开「{tab.Session.DisplayFileName}」（共 {tab.PageCount} 页）");
    }

    /// <summary>普通打开与工具生成结果共用新标签激活，结果会话绝不归来源标签管理。</summary>
    private void AddPreparedDocumentTab(DocumentTab tab)
    {
        tab.Zoom = Math.Clamp(_prefs.DefaultZoom, 0.05, 64.0);
        tab.CurrentPageIndex = 0;
        tab.SelectedPages.Add(0);
        tab.SelectionAnchor = 0;
        // ActiveTab PropertyChanged → OnActiveTabChanged → RestoreTabView，无需二次渲染（W-12）
        Workspace.Add(tab, activate: true);
    }

    /// <summary>兼容旧调用：加载到新的独立标签。</summary>
    private void LoadPdfIntoSession(
        string workingPath,
        string? password,
        bool sourceWasEncrypted,
        string displayName,
        string outputAnchorPath,
        bool allowDirectSave)
        => LoadPdfIntoNewTab(workingPath, password, sourceWasEncrypted, displayName, outputAnchorPath, allowDirectSave);

    private void ReloadActiveSnapshot(bool preservePageIndex = true)
    {
        InvalidateRichMediaReaderCache();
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
            if (TextEditorControl.TryUndoDraft()) return;
        }
        if (!_session.CanUndo) return;
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            ExitTextEditMode();
        }
        var wasRichMedia = _isRichMediaMode;
        if (wasRichMedia)
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return;
            RichMediaControl.StopPlayerAndCleanup();
            RichMediaControl.ResetDraftState();
            if (ActiveTab is not null)
            {
                ActiveTab.RichMediaDraft.Clear();
                ActiveTab.RichMediaModifiedPages.Clear();
                ActiveTab.LiveRichMediaDirty = false;
            }
        }
        var label = _session.NextUndoLabel;
        if (_session.Undo() is not null)
        {
            ActiveTab?.NotifyStateChanged();
            ReloadActiveSnapshot(preservePageIndex: true);
            if (wasRichMedia && ActiveTab is { Session.ActiveWorkingPath: not null } rmTab)
            {
                RichMediaControl.LoadDocument(
                    rmTab.Session.ActiveWorkingPath,
                    rmTab.Session.CurrentPassword,
                    _pageCount,
                    _pageDims,
                    _currentPageIndex,
                    null,
                    null,
                    rmTab.RichMediaZoom);
            }
            RebuildTabStrip();
            var msg = $"已撤销：{label}（还可撤销 {_session.UndoStepsAvailable} 步）";
            SetStatus(msg);
            ShowToast(msg, showUndo: _session.CanUndo);
        }
    }

    private void OnRedoClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode)
        {
            if (TextEditorControl.TryRedoDraft()) return;
        }
        if (!_session.CanRedo) return;
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            ExitTextEditMode();
        }
        var wasRichMedia = _isRichMediaMode;
        if (wasRichMedia)
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return;
            RichMediaControl.StopPlayerAndCleanup();
            RichMediaControl.ResetDraftState();
            if (ActiveTab is not null)
            {
                ActiveTab.RichMediaDraft.Clear();
                ActiveTab.RichMediaModifiedPages.Clear();
                ActiveTab.LiveRichMediaDirty = false;
            }
        }
        var label = _session.NextRedoLabel;
        if (_session.Redo() is not null)
        {
            ActiveTab?.NotifyStateChanged();
            ReloadActiveSnapshot(preservePageIndex: true);
            if (wasRichMedia && ActiveTab is { Session.ActiveWorkingPath: not null } rmTab)
            {
                RichMediaControl.LoadDocument(
                    rmTab.Session.ActiveWorkingPath,
                    rmTab.Session.CurrentPassword,
                    _pageCount,
                    _pageDims,
                    _currentPageIndex,
                    null,
                    null,
                    rmTab.RichMediaZoom);
            }
            RebuildTabStrip();
            var msg = $"已重做：{label}";
            SetStatus(msg);
            ShowToast(msg, showUndo: _session.CanUndo);
        }
    }

    private void OnSaveClick(object sender, RoutedEventArgs e) => PerformSave(saveAs: false);
    private void OnSaveAsClick(object sender, RoutedEventArgs e) => PerformSave(saveAs: true);

    private bool PerformSave(bool saveAs) => ActiveTab is not null && PerformSaveTab(ActiveTab, saveAs);

    private bool PerformSaveTab(DocumentTab tab, bool saveAs)
    {
        if (!tab.Session.HasDocument) return false;
        if (!EnsureRichMediaDraftAppliedBeforeSave(tab)) return false;

        try
        {
            if (!tab.Session.TrySave(saveAs, () => DialogHelpers.PickSavePdf(
                this,
                saveAs ? "另存为 PDF" : "保存 PDF",
                string.IsNullOrWhiteSpace(tab.Session.DisplayFileName) ? "未命名.pdf" : tab.Session.DisplayFileName,
                Path.GetDirectoryName(tab.Session.OutputAnchorPath)))) return false;
            var target = tab.Session.SaveTargetPath!;
            tab.NotifyStateChanged();
            if (ReferenceEquals(tab, ActiveTab)) UpdateChromeState();
            RebuildTabStrip();
            SetStatus($"已保存到：{target}", AppStatusKind.Saved);
            ShowToast($"已保存：{Path.GetFileName(target)}", showUndo: false);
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

        var docBtns = new[] { BtnSplit, BtnExportImages, BtnCompress, BtnAnnotate, BtnEditText, BtnRichMedia, BtnPrint, BtnSaveAs };
        BtnSplit.IsEnabled = has;
        BtnExportImages.IsEnabled = has;
        BtnCompress.IsEnabled = has;
        BtnAnnotate.IsEnabled = has;
        BtnEditText.IsEnabled = has;
        BtnRichMedia.IsEnabled = has;
        BtnPrint.IsEnabled = has;
        BtnModeOrganizer.IsEnabled = has;
        var hasDirtyChanges = _session.HasUnsavedChanges || (ActiveTab?.HasUnappliedRichMediaDraft == true);
        BtnUndo.IsEnabled = has && _session.CanUndo;
        BtnRedo.IsEnabled = has && _session.CanRedo;
        BtnSave.IsEnabled = has && (hasDirtyChanges || _session.SaveTargetPath is null);
        BtnSaveAs.IsEnabled = has;

        // 400ms 悬停禁用原因气泡（已开启 ToolTipService.ShowOnDisabled）
        BtnSplit.ToolTip = has ? "拆分 PDF" : "打开 PDF 后可用";
        BtnExportImages.ToolTip = has ? "导出页面为图片" : "打开 PDF 后可用";
        BtnCompress.ToolTip = has ? "压缩 PDF 体积" : "打开 PDF 后可用";
        BtnAnnotate.ToolTip = has ? "添加批注" : "打开 PDF 后可用";
        BtnEditText.ToolTip = has ? "交互式编辑 PDF 已有文字与字体" : "打开 PDF 后可用";
        BtnRichMedia.ToolTip = has ? "富媒体：添加 3D、按钮、声音、视频并管理对象" : "打开 PDF 后可用";
        BtnPrint.ToolTip = has ? "打印或 N 合 1 拼版打印" : "打开 PDF 后可用";
        BtnModeOrganizer.ToolTip = has ? "组织视图（多列缩略图网格）" : "打开 PDF 后可用";
        BtnUndo.ToolTip = !has ? "打开 PDF 后可用" : (_session.CanUndo ? $"撤销：{_session.NextUndoLabel} (Ctrl+Z)" : "当前暂无可撤销步骤");
        BtnRedo.ToolTip = !has ? "打开 PDF 后可用" : (_session.CanRedo ? $"重做：{_session.NextRedoLabel} (Ctrl+Shift+Z)" : "当前暂无可重做步骤");
        BtnSave.ToolTip = !has ? "打开 PDF 后可用" : (hasDirtyChanges ? "保存修改（有未保存变更）" : "保存 PDF");
        BtnSaveAs.ToolTip = has ? "另存为新 PDF" : "打开 PDF 后可用";

        // 文档打开/关闭时平滑过渡工具栏透明度（150ms），避免闪烁
        var docStateChanged = _prevHasDocumentForAnim.HasValue && _prevHasDocumentForAnim.Value != has;
        foreach (var b in docBtns)
        {
            var targetOp = b.IsEnabled ? 1.0 : 0.48;
            if (docStateChanged) WinMotion.AnimateDouble(b, OpacityProperty, targetOp, WinUiTokens.StateMs, allowSubtleWhenReduced: true);
            else b.Opacity = targetOp;
        }
        BtnUndo.Opacity = BtnUndo.IsEnabled ? 1.0 : 0.48;
        BtnRedo.Opacity = BtnRedo.IsEnabled ? 1.0 : 0.48;
        BtnSave.Opacity = BtnSave.IsEnabled ? 1.0 : 0.48;
        _prevHasDocumentForAnim = has;

        SaveDirtyDot.Visibility = hasDirtyChanges ? Visibility.Visible : Visibility.Collapsed;

        BtnEditText.Background = _isTextEditMode
            ? new SolidColorBrush(Color.FromRgb(0xDB, 0xEA, 0xFE))
            : Brushes.Transparent;
        BtnEditText.BorderBrush = _isTextEditMode
            ? WinUiTokens.BrandBlueBorderBrush
            : Brushes.Transparent;
        BtnEditText.FontWeight = _isTextEditMode ? FontWeights.SemiBold : FontWeights.Medium;

        BtnHandTool.Background = _isHandPanMode
            ? new SolidColorBrush(Color.FromRgb(0xDB, 0xEA, 0xFE))
            : Brushes.Transparent;
        BtnHandTool.BorderBrush = _isHandPanMode
            ? WinUiTokens.BrandBlueBorderBrush
            : Brushes.Transparent;
        BtnHandTool.FontWeight = _isHandPanMode ? FontWeights.SemiBold : FontWeights.Normal;

        BtnRichMedia.Background = _isRichMediaMode ? new SolidColorBrush(Color.FromRgb(0xDB, 0xEA, 0xFE)) : Brushes.Transparent;
        BtnRichMedia.BorderBrush = _isRichMediaMode ? WinUiTokens.BrandBlueBorderBrush : Brushes.Transparent;
        BtnRichMedia.FontWeight = _isRichMediaMode ? FontWeights.SemiBold : FontWeights.Medium;

        var inReader = !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode;
        var isOrgActive = _isOrganizerMode && !_isTextEditMode && !_isRichMediaMode;
        BtnModeReader.Foreground = inReader ? WinUiTokens.TextPrimaryBrush : WinUiTokens.TextSecondaryBrush;
        BtnModeReader.FontWeight = inReader ? FontWeights.SemiBold : FontWeights.Medium;
        BtnModeOrganizer.Foreground = isOrgActive ? WinUiTokens.TextPrimaryBrush : WinUiTokens.TextSecondaryBrush;
        BtnModeOrganizer.FontWeight = isOrgActive ? FontWeights.SemiBold : FontWeights.Medium;
        UpdateModeSlider(animate: _prevOrganizerModeForSlider != isOrgActive);
        _prevOrganizerModeForSlider = isOrgActive;

        ReaderScrollViewer.Visibility = inReader ? Visibility.Visible : Visibility.Collapsed;
        OrganizerPanel.Visibility = isOrgActive ? Visibility.Visible : Visibility.Collapsed;
        TextEditorControl.Visibility = _isTextEditMode ? Visibility.Visible : Visibility.Collapsed;
        RichMediaControl.Visibility = _isRichMediaMode ? Visibility.Visible : Visibility.Collapsed;
        if (!_isRichMediaMode) RichMediaControl.StopPlayerAndCleanup();
        if (!inReader)
        {
            PageDimHud.Visibility = Visibility.Collapsed;
        }

        TabBarBorder.Visibility = Workspace.Tabs.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        var activeTab = ActiveTab;
        var titleDoc = has && activeTab is not null
            ? $"{(hasDirtyChanges ? "● " : "")}{_session.DisplayFileName} — GerbeePDF"
            : "GerbeePDF";
        Title = titleDoc;
        TitleBarDocText.Text = has && activeTab is not null
            ? $"{(hasDirtyChanges ? "● " : "")}{_session.DisplayFileName}"
            : "";

        BtnZoomMenu.Content = $"{(int)Math.Round(_zoom * 100)}% ▾";
        TotalPagesText.Text = $"/ {_pageCount} 页";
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

        if (flashHud && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
        {
            PageDimHud.Visibility = Visibility.Visible;
            _hudHideTimer.Stop();
            _hudHideTimer.Start();
        }
    }

    private void OnReaderHostMouseMove(object sender, MouseEventArgs e)
    {
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode || _isRichMediaMode) return;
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
        CancelAndDisposeCts(ref _renderCts);
        _renderCts = new CancellationTokenSource();
        var ct = _renderCts.Token;

        // 仅重建页面容器（如缩放）时先摘下内联播放器，避免销毁 MediaElement 导致播放中断或跳回封面
        if (_activeReaderPlayerHost?.Parent is Panel prevHostParent)
        {
            prevHostParent.Children.Remove(_activeReaderPlayerHost);
        }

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
            stack.Children.Add(BuildRichMediaReaderOverlay(i, dim.WidthPt, dim.HeightPt));

            var card = new Border
            {
                Background = Brushes.White,
                BorderBrush = new SolidColorBrush(Color.FromRgb(206, 212, 222)),
                BorderThickness = new Thickness(1),
                Child = stack,
                Tag = i
            };
            // 独立兄弟阴影层（禁止把 DropShadowEffect 直接挂在包裹 MediaElement 的父 Border 上，
            // 否则 WPF ShaderEffect 离屏缓存会导致内联视频出现底部白条/叠帧）
            var pageOuter = new Grid { Margin = new Thickness(0, 0, 0, 18) };
            if (displayW <= 2200 && displayH <= 2200)
            {
                pageOuter.Children.Add(new Border
                {
                    Background = Brushes.White,
                    IsHitTestVisible = false,
                    Effect = new System.Windows.Media.Effects.DropShadowEffect
                    {
                        BlurRadius = 10,
                        ShadowDepth = 2,
                        Opacity = 0.14,
                        Color = Colors.Black
                    }
                });
            }
            pageOuter.Children.Add(card);

            ReaderPagesPanel.Children.Add(pageOuter);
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
            _activeTextLayerGeneration = _textLayerManager.Generation;
            _lastTextLayerState = _textLayerManager.GetState();
            UpdateTextLayerStatus();
            UpdateOcrStatusBadge(_lastTextLayerState);
            RedrawSelectionVisuals();
            return;
        }

        _textLayerManager.ResetDocument(
            activePath,
            _session.CurrentPassword,
            _pageCount,
            _currentPageIndex,
            autoOcr: _prefs.AutoOcrForSelection,
            cachedLayouts: ActiveTab?.CachedTextLayouts);
        _activeTextLayerGeneration = _textLayerManager.Generation;
        _lastTextLayerState = _textLayerManager.GetState();
        UpdateTextLayerStatus();
        UpdateOcrStatusBadge(_lastTextLayerState);
        RedrawSelectionVisuals();
        var genForIdle = _activeTextLayerGeneration;
        Dispatcher.BeginInvoke(() =>
        {
            if (_textLayerManager is not null && _activeTextLayerGeneration == genForIdle)
                _textLayerManager.RequestAll();
        }, DispatcherPriority.ApplicationIdle);
    }

    private void OnTextLayerStateChanged(PageTextLayerState state)
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.BeginInvoke(() => OnTextLayerStateChanged(state));
            return;
        }
        // W-08：丢弃切标签/切文档前残留的旧代际异步回调
        if (state.Generation != _activeTextLayerGeneration) return;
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
        var callbackGen = _textLayerManager?.Generation ?? -1;
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.BeginInvoke(() => ApplyTextLayerLayoutReadyOnUi(pageIndex, layout, callbackGen));
            return;
        }
        ApplyTextLayerLayoutReadyOnUi(pageIndex, layout, callbackGen);
    }

    private void ApplyTextLayerLayoutReadyOnUi(int pageIndex, PageTextLayout layout, int callbackGen)
    {
        if (callbackGen != _activeTextLayerGeneration) return;
        if (ActiveTab is not null)
        {
            ActiveTab.CachedTextLayouts[pageIndex] = layout;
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

    /// <summary>阅读区是否允许文本选择（组织/文字编辑/富媒体/抓手/空格/中键平移时让位）。</summary>
    private bool CanSelectTextInReader()
    {
        return _session.HasDocument
               && !_isOrganizerMode
               && !_isTextEditMode
               && !_isRichMediaMode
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
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode || _isRichMediaMode) return;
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
        if (_session.HasDocument && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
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
        if (_isRichMediaMode)
        {
            RichMediaControl.ScrollToPage(pageIndex);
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
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode || _isRichMediaMode || _readerPageContainers.Count == 0) return;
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
        if (_isRichMediaMode) { RichMediaControl.ZoomIn(); return; }
        SetZoom(AdaptiveZoomStep(zoomIn: true));
    }

    private void OnZoomOutClick(object sender, RoutedEventArgs e)
    {
        if (_isTextEditMode) { TextEditorControl.StepZoom(1.0 / 1.25); return; }
        if (_isRichMediaMode) { RichMediaControl.ZoomOut(); return; }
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
        else if (_session.HasDocument && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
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

    private static bool IsClickInsideRichMediaOverlay(DependencyObject? source)
    {
        var cur = source;
        while (cur is not null)
        {
            if (cur is Button) return true;
            if (cur is Canvas c && Equals(c.Tag, "RichMediaReaderCanvas")) return true;
            if (cur is Visual || cur is System.Windows.Media.Media3D.Visual3D)
                cur = VisualTreeHelper.GetParent(cur);
            else
                cur = LogicalTreeHelper.GetParent(cur);
        }
        return false;
    }

    private void OnReaderPreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (_isOrganizerMode || _isTextEditMode || _isRichMediaMode) return;
        if (IsClickInsideRichMediaOverlay(e.OriginalSource as DependencyObject)) return;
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
        if (e.ChangedButton == MouseButton.Middle && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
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
        if (IsClickInsideRichMediaOverlay(e.OriginalSource as DependencyObject)) return;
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
        if (!_session.HasDocument || _isOrganizerMode || _isTextEditMode || _isRichMediaMode) return;
        if (_isHandPanMode || _isSpaceHeld || _isPanningReader)
        {
            return;
        }
        if (IsClickInsideRichMediaOverlay(e.OriginalSource as DependencyObject))
        {
            ReaderScrollViewer.Cursor = Cursors.Arrow;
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

    private void OnReaderLostMouseCapture(object sender, MouseEventArgs e)
    {
        // W-20：Alt+Tab/弹窗/系统打断鼠标捕获时停止边缘自动滚动并清理拖动状态
        CancelSelectionDrag();
        EndReaderPan();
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
        CancelAndDisposeCts(ref _thumbCts);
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
            ActiveTab?.DragExtractTempDirs.Add(dir);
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
        if (_isRichMediaMode)
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return;
            ExitRichMediaMode();
        }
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
        if (_isRichMediaMode)
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return;
            ExitRichMediaMode();
        }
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

        // 异步填充卡片缩略图（可取消，切标签/关闭窗口立即中止，W-18）
        CancelAndDisposeCts(ref _organizerCts);
        _organizerCts = new CancellationTokenSource();
        var orgCt = _organizerCts.Token;
        Task.Run(() =>
        {
            if (orgCt.IsCancellationRequested) return;
            byte[] bytes;
            try { bytes = File.ReadAllBytes(activePath); } catch { return; }
            for (var i = 0; i < cardImgs.Count; i++)
            {
                if (orgCt.IsCancellationRequested) return;
                var idx = i;
                try
                {
                    var data = PdfRenderService.RenderPageToBgra(bytes, idx, 85, false, false, 260, pw);
                    if (orgCt.IsCancellationRequested) return;
                    var bs = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (!orgCt.IsCancellationRequested && idx < cardImgs.Count) cardImgs[idx].Source = bs;
                    }, DispatcherPriority.Background);
                }
                catch { }
            }
        }, orgCt);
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
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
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
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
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
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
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
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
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
        string? customDoneMessage = null,
        DocumentTab? targetTab = null)
    {
        var tab = targetTab ?? ActiveTab;
        if (tab is null || !tab.Session.HasDocument) return;
        var src = tab.Session.ActiveWorkingPath!;
        var pw = tab.Session.CurrentPassword;
        var dst = tab.Session.AllocateTempOutputPath("edit");

        _ = RunBusyTaskAsync($"正在执行：{actionLabel}…", async progress =>
        {
            await Task.Run(() => worker(src, dst, pw, progress));
            return dst;
        }, produced =>
        {
            // 结果始终提交回发起任务的标签；清空该标签过期的 OCR 缓存并使页数元数据失效（W-05/W-08）
            if (!Workspace.Tabs.Contains(tab)) return;
            tab.Session.CommitEditSnapshot(produced, actionLabel, newPassword: null);
            InvalidateRichMediaReaderCache();
            tab.CachedTextLayouts.Clear();
            afterCommitBeforeReload?.Invoke();
            tab.NotifyStateChanged();
            if (ReferenceEquals(tab, ActiveTab))
            {
                ReloadActiveSnapshot(preservePageIndex: true);
                var msg = customDoneMessage ?? $"已完成：{actionLabel}";
                SetStatus(msg + "（Ctrl+Z 撤销、Ctrl+S 保存）");
                ShowToast($"{msg} · Ctrl+Z 撤销", showUndo: tab.Session.CanUndo);
            }
            else
            {
                // 非活动标签：置零 PageCount，切回时由 RestoreTabView 重新读取真实页数与尺寸
                tab.PageCount = 0;
                tab.PageDims = Array.Empty<PageDimensionInfo>();
                SetStatus($"标签「{tab.Title}」已完成：{actionLabel}");
            }
            RebuildTabStrip();
        });
    }

    // MARK: - 全文搜索与高亮

    private void OnSearchTextChanged(object sender, TextChangedEventArgs e)
    {
        if (_suppressSearchTextChanged) return;
        if (ActiveTab is not null) ActiveTab.SearchText = SearchBox.Text;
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
        if (ActiveTab is not null && !_suppressSearchTextChanged) ActiveTab.SearchText = string.Empty;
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

    private async void ShowMergeWithInitialFiles(IEnumerable<string>? initial)
    {
        if (_isClosing || _isConfirmingClose) return;
        if (HasPendingWindowTask)
        {
            ShowToast("已有任务正在后台处理，请稍候完成后再合并", showUndo: false, isError: false);
            return;
        }
        var resultTab = new DocumentTab();
        // 对话框也会进入嵌套消息循环；保护来源临时快照，并持续覆盖成功/失败回调与显式保存。
        _mergeInProgress = true;
        try
        {
            var sourceSession = _session;
            var pw = sourceSession.CurrentPassword;
            var choice = CoreToolDialogs.ShowMergeDialog(this, sourceSession.ActiveWorkingPath, pw, initial,
                sourceSession.OutputAnchorPath, sourceSession.DisplayFileName);
            if (choice is null) return;

            await RunBusyTaskAsync($"正在合并 {choice.Inputs.Count} 个文件…", async progress =>
            {
                await Task.Run(() => resultTab.Session.OpenGeneratedDocument(
                    output => PdfDocumentOperations.Merge(choice.Inputs, output, pw, progress),
                    choice.DisplayName, choice.OutputAnchorPath));
                return resultTab;
            }, tab =>
            {
                AddPreparedDocumentTab(tab);
                if (choice.OutputPath is not null)
                {
                    // 与默认预览相同的生成流程；只有明确选择过目标才写入正式文件。
                    tab.Session.SaveToPath(choice.OutputPath);
                    tab.NotifyStateChanged();
                    UpdateChromeState();
                    RebuildTabStrip();
                    SetStatus($"已合并并保存到：{choice.OutputPath}", AppStatusKind.Saved);
                }
                else
                {
                    SetStatus($"已合并 {choice.Inputs.Count} 个文件（尚未保存）");
                    ShowToast("合并结果已在新标签预览；按 Ctrl+S 选择保存位置", showUndo: false);
                }
            });
        }
        finally
        {
            // 忙碌拒绝、合并失败或放弃时，仅清理本次结果会话；不删除用户已有文件。
            if (resultTab.Owner is null) resultTab.Dispose();
            _mergeInProgress = false;
        }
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
        var tab = ActiveTab;
        if (tab is null || !tab.Session.HasDocument) return;
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
        var size = new FileInfo(tab.Session.ActiveWorkingPath!).Length;
        var choice = CoreToolDialogs.ShowCompressDialog(this, size);
        if (choice is null) return;

        CompressionResult? res = null;
        var src = tab.Session.ActiveWorkingPath!;
        var pw = tab.Session.CurrentPassword;
        var dst = tab.Session.AllocateTempOutputPath("compress");

        if (choice.ExactTarget && choice.TargetBytes.HasValue)
        {
            _ = RunBusyTaskAsync($"正在精确压缩到 {ByteSizeFormatter.Format(choice.TargetBytes.Value)}…", async progress =>
                await Task.Run(() => PdfSizeTargetSolver.Solve(
                    src, dst,
                    new SizeTargetOptions(choice.TargetBytes.Value, KeepTextLayer: choice.KeepTextLayer, Password: pw),
                    progress)),
            sr =>
            {
                if (!Workspace.Tabs.Contains(tab)) return;
                tab.Session.CommitEditSnapshot(dst, $"精确压缩（目标 {ByteSizeFormatter.Format(sr.TargetBytes)}）", null);
                InvalidateRichMediaReaderCache();
                tab.NotifyStateChanged();
                if (ReferenceEquals(tab, ActiveTab)) ReloadActiveSnapshot(preservePageIndex: true);
                SetStatus($"精确压缩：{ByteSizeFormatter.Format(sr.OriginalBytes)} → {ByteSizeFormatter.Format(sr.FinalBytes)}（误差 {sr.ErrorPercent:+0.0;-0.0;0}%）· {sr.Message}");
                if (ReferenceEquals(tab, ActiveTab))
                    ShowToast($"已精确压缩至 {ByteSizeFormatter.Format(sr.FinalBytes)}", showUndo: tab.Session.CanUndo);
                RebuildTabStrip();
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
            if (!Workspace.Tabs.Contains(tab)) return;
            tab.Session.CommitEditSnapshot(dst, $"压缩（{r.UsedPreset.DisplayName()}）", null);
            InvalidateRichMediaReaderCache();
            tab.NotifyStateChanged();
            if (ReferenceEquals(tab, ActiveTab)) ReloadActiveSnapshot(preservePageIndex: true);
            var msg = $"压缩：{ByteSizeFormatter.Format(r.OriginalBytes)} → {ByteSizeFormatter.Format(r.CompressedBytes)}（节省 {r.SavedPercent:F1}%）";
            if (!string.IsNullOrEmpty(r.Note)) msg += " · " + r.Note;
            SetStatus(msg);
            if (ReferenceEquals(tab, ActiveTab))
                ShowToast($"已压缩（节省 {r.SavedPercent:F1}%）", showUndo: tab.Session.CanUndo);
            RebuildTabStrip();
        });
    }

    private void OnAnnotateClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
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
        if (_isRichMediaMode)
        {
            if (!RichMediaControl.ConfirmDiscardIfDirty()) return;
            ExitRichMediaMode();
        }
        CancelSelectionDrag();
        ClearTextSelection();
        _isOrganizerMode = false;
        _isTextEditMode = true;
        PageDimHud.Visibility = Visibility.Collapsed;
        UpdateChromeState();
        var tab = ActiveTab;
        TextEditorControl.LoadDocument(
            tab?.Session.ActiveWorkingPath ?? _session.ActiveWorkingPath,
            tab?.Session.CurrentPassword ?? _session.CurrentPassword,
            _pageCount,
            _pageDims,
            _currentPageIndex,
            tab?.TextEditDraft.ToDictionary(kv => kv.Key, kv => kv.Value.ToList()),
            tab?.TextEditorZoom ?? 1.25,
            tab?.RemoveUnderlyingTextDraft ?? false);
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
        var tab = ActiveTab;
        if (tab is null || !tab.Session.HasDocument) return;
        var editCount = editsByPage.Values.Sum(list => list.Count(b => b.IsModified));
        StageInPlaceEdit($"编辑 PDF 文字（{editCount} 处）", (src, dst, pw, progress) =>
        {
            PdfTextEditService.ApplyEdits(src, editsByPage, removeUnderlyingText, dst, pw, progress);
        }, () =>
        {
            if (ReferenceEquals(tab, ActiveTab)) TextEditorControl.ResetState();
            tab.IsTextEditMode = false;
            tab.TextEditDraft.Clear();
        }, $"已应用 {editCount} 处文字修改（已暂存，按 Ctrl+Z 撤销、Ctrl+S 保存）", targetTab: tab);
    }



    private void InvalidateRichMediaReaderCache()
    {
        StopActiveReaderPlayer();
        _richMediaReaderGeneration++;
        _richMediaReaderCache = null;
        _richMediaReaderLoading = false;
        _readerFallbackPosters.Clear();
        _readerEmbeddedPosters.Clear();
        _readerFallbackPosterRequested.Clear();
    }

    private Canvas BuildRichMediaReaderOverlay(int pageIndex, double pageWidthPt, double pageHeightPt)
    {
        // Background 保持 null（空白处点击自动穿透给下方文字命中层），IsHitTestVisible 默认 true 以便子卡片与播放器可正常交互
        var canvas = new Canvas
        {
            Width = Math.Max(24, pageWidthPt * (96.0 / 72.0) * _zoom),
            Height = Math.Max(24, pageHeightPt * (96.0 / 72.0) * _zoom),
            Tag = "RichMediaReaderCanvas"
        };
        Panel.SetZIndex(canvas, 50);

        // 富媒体对象缓存：构建页面时如果已有缓存直接填，否则按代际异步加载一次
        if (_richMediaReaderCache != null)
        {
            PopulateRichMediaOverlay(canvas, pageIndex, pageWidthPt, pageHeightPt);
        }
        else
        {
            var path = _session.ActiveWorkingPath;
            var pw = _session.CurrentPassword;
            var gen = _richMediaReaderGeneration;
            var capturedTab = ActiveTab;
            if (path != null && capturedTab != null && !_richMediaReaderLoading)
            {
                _richMediaReaderLoading = true;
                _ = Task.Run(() =>
                {
                    List<RichMediaObjectInfo>? list = null;
                    Exception? loadError = null;
                    try
                    {
                        list = PdfRichMediaService.ListObjects(path, pw);
                    }
                    catch (Exception ex)
                    {
                        loadError = ex;
                        PdfRichMediaService.LogDiagnostic($"Reader ListObjects failed for '{path}': {ex}");
                    }

                    _ = Dispatcher.InvokeAsync(() =>
                    {
                        if (gen != _richMediaReaderGeneration || !ReferenceEquals(ActiveTab, capturedTab))
                        {
                            return;
                        }
                        _richMediaReaderLoading = false;
                        if (loadError != null)
                        {
                            ShowToast($"读取页面富媒体失败：{loadError.Message}", isError: true);
                        }
                        if (!_isReaderRichMediaOverlayVisible) return;
                        _richMediaReaderCache = list ?? new List<RichMediaObjectInfo>();
                        RefreshAllRichMediaReaderOverlays();
                    });
                });
            }
        }
        return canvas;
    }

    private void RefreshAllRichMediaReaderOverlays()
    {
        foreach (var card in _readerPageContainers)
        {
            if (card.Child is Grid st)
            {
                var rm = st.Children.OfType<Canvas>().LastOrDefault(c => Equals(c.Tag, "RichMediaReaderCanvas"));
                if (rm != null)
                {
                    if (_activeReaderPlayerHost != null && ReferenceEquals(_activeReaderPlayerHost.Parent, rm))
                    {
                        rm.Children.Remove(_activeReaderPlayerHost);
                    }
                    rm.Children.Clear();
                    var idx = card.Tag is int pIdx ? pIdx : -1;
                    if (idx >= 0) PopulateRichMediaOverlay(rm, idx, 0, 0);
                }
            }
        }
    }

    private void PopulateRichMediaOverlay(Canvas canvas, int pageIndex, double dimWPx, double dimHPx)
    {
        var items = _richMediaReaderCache?.Where(o => o.PageIndex == pageIndex).ToList();
        if (items == null || items.Count == 0 || _pageDims.Count <= pageIndex) return;
        // 使用对象真实显示宽换算比例（与页面像素宽对齐）
        var dim = _pageDims[pageIndex];
        var sx = canvas.Width / Math.Max(1, dim.WidthPt);
        var sy = canvas.Height / Math.Max(1, dim.HeightPt);
        var missingVideoPosters = new List<RichMediaObjectInfo>();

        foreach (var obj in items)
        {
            var left = obj.X * sx;
            var top = (dim.HeightPt - obj.Y - obj.Height) * sy;
            var width = Math.Max(24, obj.Width * sx);
            var height = Math.Max(20, obj.Height * sy);

            if (obj.Kind == RichMediaKind.Button)
            {
                // 按钮：透明热区覆盖按钮区域，单击触发配置动作
                var btnRect = new Button
                {
                    Width = width,
                    Height = height,
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand,
                    Opacity = 0.01,
                    ToolTip = $"富媒体按钮：{obj.Title}",
                    IsHitTestVisible = true,
                    Focusable = false
                };
                btnRect.Click += (_, e) => { e.Handled = true; HandleReaderRichMediaClick(obj); };
                Canvas.SetLeft(btnRect, left);
                Canvas.SetTop(btnRect, top);
                canvas.Children.Add(btnRect);
            }
            else if (obj.Kind == RichMediaKind.Video)
            {
                var captured = obj;
                var card = BuildReaderVideoHitCard(captured, width, height, out var needsPoster);
                if (needsPoster) missingVideoPosters.Add(captured);
                if (_activeReaderPlayerObj != null && _activeReaderPlayerObj.Id == captured.Id)
                {
                    card.Visibility = Visibility.Collapsed;
                }
                Canvas.SetLeft(card, left - 0.5);
                Canvas.SetTop(card, top - 0.5);
                canvas.Children.Add(card);
            }
            else
            {
                var captured = obj;
                var tip = obj.Kind switch
                {
                    RichMediaKind.Sound => $"点击在页面内播放声音：{obj.Title}（{obj.FileName}）",
                    RichMediaKind.ThreeD => $"点击预览 3D 模型：{obj.Title}（{obj.FileName}）",
                    _ => $"点击导出附件：{obj.Title}（{obj.FileName}）"
                };
                var accent = obj.Kind == RichMediaKind.ThreeD
                    ? Color.FromArgb(200, 0x10, 0xB9, 0x81)
                    : Color.FromArgb(200, 0x25, 0x63, 0xEB);
                var hoverBorder = new Border
                {
                    Width = width,
                    Height = height,
                    Background = Brushes.Transparent,
                    BorderBrush = Brushes.Transparent,
                    BorderThickness = new Thickness(2),
                    CornerRadius = new CornerRadius(8),
                    Cursor = Cursors.Hand,
                    ToolTip = tip,
                    IsHitTestVisible = true
                };
                hoverBorder.MouseEnter += (_, _) => hoverBorder.BorderBrush = new SolidColorBrush(accent);
                hoverBorder.MouseLeave += (_, _) => hoverBorder.BorderBrush = Brushes.Transparent;
                hoverBorder.MouseLeftButtonDown += (_, e) =>
                {
                    e.Handled = true;
                    HandleReaderRichMediaClick(captured);
                };
                Canvas.SetLeft(hoverBorder, left);
                Canvas.SetTop(hoverBorder, top);
                canvas.Children.Add(hoverBorder);
            }
        }

        // 恢复当前页面活跃的内联播放器（如缩放导致重建页面容器时无缝衔接）
        if (_activeReaderPlayerObj != null && _activeReaderPlayerObj.PageIndex == pageIndex && _activeReaderPlayerHost != null)
        {
            if (_activeReaderPlayerHost.Parent is Panel oldP && !ReferenceEquals(oldP, canvas))
            {
                oldP.Children.Remove(_activeReaderPlayerHost);
            }
            if (_activeReaderPlayerHost.Parent == null)
            {
                canvas.Children.Add(_activeReaderPlayerHost);
            }
            PositionActiveReaderPlayer(canvas, _activeReaderPlayerObj);
        }

        if (missingVideoPosters.Count > 0)
        {
            ScheduleReaderMissingVideoPosters(missingVideoPosters);
        }
        _ = dimWPx; _ = dimHPx;
    }

    private System.Windows.Media.Imaging.BitmapImage? ResolveReaderVideoPoster(RichMediaObjectInfo obj)
    {
        if (obj.PosterJpeg != null && obj.PosterJpeg.Length > 0)
        {
            if (_readerEmbeddedPosters.TryGetValue(obj.Id, out var cached)) return cached;
            var decoded = Dialogs.VideoPosterHelper.LoadBitmapFromBytes(obj.PosterJpeg);
            if (decoded != null)
            {
                _readerEmbeddedPosters[obj.Id] = decoded;
                return decoded;
            }
        }
        return _readerFallbackPosters.TryGetValue(obj.Id, out var fb) ? fb : null;
    }

    private FrameworkElement BuildReaderVideoHitCard(RichMediaObjectInfo obj, double width, double height, out bool needsPoster)
    {
        needsPoster = obj.PosterJpeg == null && !_readerFallbackPosters.ContainsKey(obj.Id);
        var coverW = width + 1.0;
        var coverH = height + 1.0;
        var cornerR = Math.Min(10.0, Math.Min(coverW, coverH) * 0.06);
        var posterBmp = ResolveReaderVideoPoster(obj);

        var root = new Grid
        {
            Width = coverW,
            Height = coverH,
            Background = Brushes.Transparent,
            Cursor = Cursors.Hand,
            ClipToBounds = true,
            SnapsToDevicePixels = true,
            Tag = "RMVideoCard:" + obj.Id,
            ToolTip = $"点击在页面内播放视频：{obj.Title}（{obj.FileName}）"
        };

        // v1.5.2：叠加层始终用干净的「封面 + 顶部标题栏」完整覆盖底层 PDF /AP 外观流，
        // 兼容旧版 PDF 里烘焙的静态播放按钮；未悬停时不显示任何播放按钮，仅指针悬停时浮现唯一蓝色播放按钮。
        Brush coverBg = posterBmp != null
            ? new ImageBrush(posterBmp) { Stretch = Stretch.UniformToFill, AlignmentX = AlignmentX.Center, AlignmentY = AlignmentY.Center }
            : new LinearGradientBrush(Color.FromRgb(0x10, 0x18, 0x2C), Color.FromRgb(0x1E, 0x29, 0x42), 45);
        var coverBorder = new Border
        {
            CornerRadius = new CornerRadius(cornerR),
            Background = coverBg,
            BorderBrush = new SolidColorBrush(Color.FromRgb(0xD9, 0xE0, 0xED)),
            BorderThickness = new Thickness(0.8),
            Clip = new RectangleGeometry(new Rect(0, 0, coverW, coverH), cornerR, cornerR),
            IsHitTestVisible = false
        };
        var barH = Math.Clamp(coverH * 0.14, 20, 34);
        var titleBar = new Border
        {
            Height = barH,
            VerticalAlignment = VerticalAlignment.Top,
            Background = new SolidColorBrush(Color.FromArgb(232, 0x0F, 0x17, 0x2A)),
            Padding = new Thickness(Math.Clamp(coverW * 0.04, 6, 12), 0, Math.Clamp(coverW * 0.04, 6, 12), 0),
            Child = new TextBlock
            {
                Text = string.IsNullOrWhiteSpace(obj.Title) ? (string.IsNullOrWhiteSpace(obj.FileName) ? "视频" : obj.FileName) : obj.Title,
                Foreground = Brushes.White,
                FontSize = Math.Clamp(barH * 0.45, 9, 13),
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            }
        };
        var coverInner = new Grid();
        coverInner.Children.Add(titleBar);
        coverBorder.Child = coverInner;
        root.Children.Add(coverBorder);

        var hoverScrim = new Border
        {
            CornerRadius = new CornerRadius(cornerR),
            Background = new SolidColorBrush(Color.FromArgb(28, 0, 0, 0)),
            Opacity = 0.0,
            IsHitTestVisible = false
        };
        root.Children.Add(hoverScrim);

        // 唯一居中蓝色播放按钮：默认完全隐藏（Opacity=0），仅鼠标指向上方时浮现
        var contentH = Math.Max(20, coverH - barH);
        var playDiam = Math.Clamp(Math.Min(coverW, contentH) * 0.30, 32, 58);
        var playScale = new ScaleTransform(1, 1);
        var triSize = playDiam * 0.36;
        var triangle = new System.Windows.Shapes.Polygon
        {
            Points = new PointCollection
            {
                new Point(0, 0),
                new Point(triSize, triSize * 0.58),
                new Point(0, triSize * 1.16)
            },
            Fill = Brushes.White,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(playDiam * 0.08, 0, 0, 0),
            IsHitTestVisible = false
        };
        var centerPlay = new Border
        {
            Width = playDiam,
            Height = playDiam,
            CornerRadius = new CornerRadius(playDiam / 2),
            Background = new SolidColorBrush(Color.FromArgb(242, 0x25, 0x63, 0xEB)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(210, 255, 255, 255)),
            BorderThickness = new Thickness(1.8),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, barH, 0, 0),
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = playScale,
            Opacity = 0.0,
            Child = triangle,
            IsHitTestVisible = false
        };
        root.Children.Add(centerPlay);

        var borderHighlight = new Border
        {
            CornerRadius = new CornerRadius(cornerR),
            BorderBrush = Brushes.Transparent,
            BorderThickness = new Thickness(2),
            IsHitTestVisible = false
        };
        root.Children.Add(borderHighlight);

        root.MouseEnter += (_, _) =>
        {
            borderHighlight.BorderBrush = new SolidColorBrush(Color.FromArgb(220, 0x3B, 0x82, 0xF6));
            hoverScrim.Opacity = 1.0;
            centerPlay.Opacity = 1.0;
            playScale.ScaleX = 1.06;
            playScale.ScaleY = 1.06;
        };
        root.MouseLeave += (_, _) =>
        {
            borderHighlight.BorderBrush = Brushes.Transparent;
            hoverScrim.Opacity = 0.0;
            centerPlay.Opacity = 0.0;
            playScale.ScaleX = 1.0;
            playScale.ScaleY = 1.0;
        };
        root.MouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            HandleReaderRichMediaClick(obj);
        };
        return root;
    }

    private void ScheduleReaderMissingVideoPosters(List<RichMediaObjectInfo> videos)
    {
        var path = _session.ActiveWorkingPath;
        var pw = _session.CurrentPassword;
        var gen = _richMediaReaderGeneration;
        var capturedTab = ActiveTab;
        if (path == null || capturedTab == null) return;

        foreach (var v in videos)
        {
            if (!_readerFallbackPosterRequested.Add(v.Id)) continue;
            var objCopy = v;
            _ = Task.Run(() =>
            {
                try
                {
                    var mediaPath = PdfRichMediaService.MaterializePlayableFile(objCopy, path, pw);
                    var jpeg = Dialogs.VideoPosterHelper.TryExtractDefaultPosterJpeg(mediaPath);
                    if (jpeg == null || jpeg.Length == 0) return;
                    var bmp = Dialogs.VideoPosterHelper.LoadBitmapFromBytes(jpeg);
                    if (bmp == null) return;
                    _ = Dispatcher.InvokeAsync(() =>
                    {
                        if (gen != _richMediaReaderGeneration || !ReferenceEquals(ActiveTab, capturedTab)) return;
                        _readerFallbackPosters[objCopy.Id] = bmp;
                        RefreshAllRichMediaReaderOverlays();
                    });
                }
                catch (Exception ex)
                {
                    PdfRichMediaService.LogDiagnostic($"Fallback poster extract failed for '{objCopy.Id}': {ex.Message}");
                }
            });
        }
    }

    private Canvas? FindReaderCanvasForPage(int pageIndex)
    {
        foreach (var card in _readerPageContainers)
        {
            if (card.Tag is int idx && idx == pageIndex && card.Child is Grid st)
            {
                return st.Children.OfType<Canvas>().LastOrDefault(c => Equals(c.Tag, "RichMediaReaderCanvas"));
            }
        }
        return null;
    }

    private void PositionActiveReaderPlayer(Canvas canvas, RichMediaObjectInfo obj)
    {
        if (_activeReaderPlayerHost == null || _pageDims.Count <= obj.PageIndex) return;
        var dim = _pageDims[obj.PageIndex];
        var sx = canvas.Width / Math.Max(1, dim.WidthPt);
        var sy = canvas.Height / Math.Max(1, dim.HeightPt);
        var rectW = Math.Max(24, obj.Width * sx);
        var rectH = Math.Max(20, obj.Height * sy);
        var rectX = obj.X * sx;
        var rectY = (dim.HeightPt - obj.Y - obj.Height) * sy;

        double minW = obj.Kind == RichMediaKind.Sound ? 330 : 396;
        double minH = obj.Kind == RichMediaKind.Sound ? 116 : 238;
        // 严禁把播放器缩小到小于视频原容器 rectW/rectH（此前用 viewportH 截断导致高倍率下底部露出一截白条/原容器边框！）
        // 播放器位于可滚动页面 Canvas 上：放大时 1:1 严丝合缝盖住整个视频容器（额外 +1px 消除亚像素缝隙），缩小时才温柔扩至 minW/minH。
        var coverW = rectW + 1.0;
        var coverH = rectH + 1.0;
        var playerW = Math.Max(coverW, minW);
        var playerH = Math.Max(coverH, minH);
        double left = playerW > coverW
            ? (playerW <= canvas.Width
                ? Math.Clamp(rectX + (rectW - playerW) / 2.0, 0, Math.Max(0, canvas.Width - playerW))
                : rectX + (rectW - playerW) / 2.0)
            : rectX - 0.5;
        double top = playerH > coverH
            ? (playerH <= canvas.Height
                ? Math.Clamp(rectY + (rectH - playerH) / 2.0, 0, Math.Max(0, canvas.Height - playerH))
                : rectY + (rectH - playerH) / 2.0)
            : rectY - 0.5;

        _activeReaderPlayerHost.Width = playerW;
        _activeReaderPlayerHost.Height = playerH;
        var radius = Math.Min(10.0, Math.Min(playerW, playerH) * 0.06);
        _activeReaderPlayerHost.CornerRadius = new CornerRadius(radius);
        _activeReaderPlayerHost.Clip = new RectangleGeometry(new Rect(0, 0, playerW, playerH), radius, radius);
        Canvas.SetLeft(_activeReaderPlayerHost, left);
        Canvas.SetTop(_activeReaderPlayerHost, top);
    }

    private void SetReaderVideoCardVisibility(int pageIndex, string objectId, Visibility visibility)
    {
        var canvas = FindReaderCanvasForPage(pageIndex);
        if (canvas == null) return;
        var tag = "RMVideoCard:" + objectId;
        foreach (UIElement el in canvas.Children)
        {
            if (el is FrameworkElement fe && Equals(fe.Tag, tag))
            {
                fe.Visibility = visibility;
                break;
            }
        }
    }

    private List<RichMediaObjectInfo>? _richMediaReaderCache;
    private int _richMediaReaderGeneration;
    private bool _richMediaReaderLoading;
    private bool _isReaderRichMediaOverlayVisible = true;
    private readonly Dictionary<string, System.Windows.Media.Imaging.BitmapImage> _readerFallbackPosters = new(StringComparer.Ordinal);
    private readonly Dictionary<string, System.Windows.Media.Imaging.BitmapImage> _readerEmbeddedPosters = new(StringComparer.Ordinal);
    private readonly HashSet<string> _readerFallbackPosterRequested = new(StringComparer.Ordinal);

    private Controls.InlineRichMediaPlayerControl? _activeReaderPlayer;
    private Border? _activeReaderPlayerHost;
    private RichMediaObjectInfo? _activeReaderPlayerObj;
    private string? _activeReaderPlayerMediaPath;
    private int _readerPlayerRequestSeq;

    private void PlayReaderMediaInline(RichMediaObjectInfo obj)
    {
        var tab = ActiveTab;
        var path = tab?.Session.ActiveWorkingPath;
        if (tab == null || path == null) return;
        var pw = tab.Session.CurrentPassword;

        if (_activeReaderPlayer != null && _activeReaderPlayerObj?.Id == obj.Id)
        {
            _activeReaderPlayer.TogglePlayPause();
            return;
        }

        StopActiveReaderPlayer();
        var gen = _richMediaReaderGeneration;
        var reqSeq = ++_readerPlayerRequestSeq;
        SetStatus($"正在准备播放「{obj.Title}」…");

        _ = Task.Run(() =>
        {
            string? mediaFile = null;
            Exception? err = null;
            try
            {
                mediaFile = PdfRichMediaService.MaterializePlayableFile(obj, path, pw);
            }
            catch (Exception ex)
            {
                err = ex;
                PdfRichMediaService.LogDiagnostic($"MaterializePlayableFile failed for '{obj.Id}': {ex}");
            }

            _ = Dispatcher.InvokeAsync(() =>
            {
                if (gen != _richMediaReaderGeneration || reqSeq != _readerPlayerRequestSeq || !ReferenceEquals(ActiveTab, tab))
                    return;
                if (err != null || string.IsNullOrEmpty(mediaFile))
                {
                    SetStatus("就绪");
                    ShowToast($"无法播放「{obj.Title}」：{err?.Message ?? "未提取到媒体文件"}", isError: true);
                    return;
                }

                var canvas = FindReaderCanvasForPage(obj.PageIndex);
                if (canvas == null)
                {
                    SetStatus("就绪");
                    return;
                }

                MountActiveReaderPlayer(canvas, obj, mediaFile);
                SetStatus($"正在页内播放：{obj.Title}");
            });
        });
    }

    private void MountActiveReaderPlayer(Canvas canvas, RichMediaObjectInfo obj, string mediaFile)
    {
        StopActiveReaderPlayer();

        var ctrl = new Controls.InlineRichMediaPlayerControl();
        var host = new Border
        {
            CornerRadius = new CornerRadius(8),
            ClipToBounds = true,
            Background = Brushes.Black,
            BorderBrush = new SolidColorBrush(Color.FromArgb(110, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Child = ctrl
        };
        host.MouseLeftButtonDown += (_, e) => e.Handled = true;
        Panel.SetZIndex(host, 120);

        ctrl.CloseRequested += StopActiveReaderPlayer;
        ctrl.FullscreenRequested += () =>
        {
            if (_activeReaderPlayer == null || _activeReaderPlayerObj == null || string.IsNullOrEmpty(_activeReaderPlayerMediaPath))
                return;
            var snap = _activeReaderPlayer.CaptureState();
            _activeReaderPlayer.PausePlayback();
            var fs = new FloatingMediaPlayerWindow(
                _activeReaderPlayerObj.Title,
                _activeReaderPlayerMediaPath,
                _activeReaderPlayerObj.Kind == RichMediaKind.Sound,
                snap)
            { Owner = this };
            _floatingPlayers.Add(fs);
            _floatingPlayersByObjectId[_activeReaderPlayerObj.Id] = fs;
            var objId = _activeReaderPlayerObj.Id;
            fs.Closed += (_, _) =>
            {
                _floatingPlayers.Remove(fs);
                if (_floatingPlayersByObjectId.TryGetValue(objId, out var t) && ReferenceEquals(t, fs))
                    _floatingPlayersByObjectId.Remove(objId);
            };
            fs.ShowDialog();
            if (fs.FinalState != null && _activeReaderPlayer != null)
            {
                _activeReaderPlayer.ApplyState(fs.FinalState);
            }
        };

        canvas.Children.Add(host);
        _activeReaderPlayer = ctrl;
        _activeReaderPlayerHost = host;
        _activeReaderPlayerObj = obj;
        _activeReaderPlayerMediaPath = mediaFile;
        SetReaderVideoCardVisibility(obj.PageIndex, obj.Id, Visibility.Collapsed);
        PositionActiveReaderPlayer(canvas, obj);
        ctrl.Load(obj.Title, mediaFile, obj.Kind == RichMediaKind.Sound, isFullscreenMode: false);
    }

    private void StopActiveReaderPlayer()
    {
        _readerPlayerRequestSeq++;
        var prevObj = _activeReaderPlayerObj;
        if (_activeReaderPlayer != null)
        {
            _activeReaderPlayer.DisposePlayer();
            _activeReaderPlayer = null;
        }
        if (_activeReaderPlayerHost?.Parent is Panel p)
        {
            p.Children.Remove(_activeReaderPlayerHost);
        }
        _activeReaderPlayerHost = null;
        _activeReaderPlayerObj = null;
        _activeReaderPlayerMediaPath = null;
        if (prevObj != null)
        {
            SetReaderVideoCardVisibility(prevObj.PageIndex, prevObj.Id, Visibility.Visible);
        }
    }

    private void HandleReaderRichMediaClick(RichMediaObjectInfo obj)
    {
        var tab = ActiveTab;
        if (tab?.Session.ActiveWorkingPath is null) return;
        var path = tab.Session.ActiveWorkingPath;
        var pw = tab.Session.CurrentPassword;
        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            case RichMediaKind.Sound:
                PlayReaderMediaInline(obj);
                break;
            case RichMediaKind.ThreeD:
                Dialogs.RichMediaDialogs.ShowModelPreview(this, obj, ResolveModelExtracted(obj, path, pw));
                break;
            case RichMediaKind.FileAttachment:
                ExportRichMediaAttachment(obj, tab);
                break;
            case RichMediaKind.Button:
                HandleReaderButtonAction(obj, tab);
                break;
        }
    }

    private static string? ResolveModelExtracted(RichMediaObjectInfo obj, string path, string? pw)
    {
        try { return PdfRichMediaService.MaterializePlayableFile(obj, path, pw); } catch { return null; }
    }

    private void ExportRichMediaAttachment(RichMediaObjectInfo target, DocumentTab tab)
    {
        if (tab.Session.ActiveWorkingPath is null) return;
        try
        {
            var extracted = PdfRichMediaService.MaterializePlayableFile(target, tab.Session.ActiveWorkingPath, tab.Session.CurrentPassword);
            try
            {
                var leaf = Path.GetFileName(string.IsNullOrWhiteSpace(target.FileName) ? Path.GetFileName(extracted) : target.FileName);
                foreach (var ch in Path.GetInvalidFileNameChars()) leaf = leaf.Replace(ch, '_');
                if (string.IsNullOrWhiteSpace(leaf)) leaf = "attachment";
                var sfd = new SaveFileDialog
                {
                    Title = "保存内嵌附件到本地",
                    FileName = leaf,
                    Filter = "所有文件 (*.*)|*.*"
                };
                if (sfd.ShowDialog(this) == true)
                {
                    File.Copy(extracted, sfd.FileName, overwrite: true);
                    ShowToast($"已导出附件：{Path.GetFileName(sfd.FileName)}");
                    DialogHelpers.RevealInExplorer(sfd.FileName);
                }
            }
            finally
            {
                PdfRichMediaService.CleanupPlaybackTempFile(extracted);
            }
        }
        catch (Exception ex)
        {
            ShowToast($"无法提取附件：{ex.Message}", isError: true);
        }
    }

    private void HandleReaderButtonAction(RichMediaObjectInfo obj, DocumentTab tab)
    {
        switch (obj.ButtonAction)
        {
            case RichMediaButtonAction.OpenUrl:
            {
                var raw = (obj.TargetUrl ?? "").Trim();
                if (raw.Length == 0) break;
                var candidate = !raw.Contains(':') ? "https://" + raw : raw;
                if (!PdfRichMediaService.IsSafeExternalUrl(candidate, out var safeUrl))
                {
                    ShowToast($"已拦截不安全的链接协议：{raw}", isError: true);
                    break;
                }
                try
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(safeUrl) { UseShellExecute = true });
                }
                catch (Exception ex) { ShowToast($"无法打开链接：{ex.Message}", isError: true); }
                break;
            }
            case RichMediaButtonAction.GoToPage:
            {
                var target = Math.Clamp(obj.TargetPageIndex, 0, Math.Max(0, _pageCount - 1));
                ScrollToPage(target);
                ShowToast($"已跳转到第 {target + 1} 页");
                break;
            }
            case RichMediaButtonAction.PlayMedia:
            {
                if (_richMediaReaderCache == null) return;
                var candidates = _richMediaReaderCache.Where(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound).ToList();
                var target = (!string.IsNullOrEmpty(obj.TargetMediaId) ? candidates.FirstOrDefault(o => o.Id == obj.TargetMediaId) : null)
                    ?? candidates.FirstOrDefault(o => o.PageIndex == obj.PageIndex)
                    ?? candidates.FirstOrDefault();
                if (target == null) { ShowToast("未找到可播放的媒体对象"); break; }
                PlayReaderMediaInline(target);
                break;
            }
            case RichMediaButtonAction.PauseMedia:
            {
                if (_richMediaReaderCache == null) return;
                var candidates = _richMediaReaderCache.Where(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound).ToList();
                var target = (!string.IsNullOrEmpty(obj.TargetMediaId) ? candidates.FirstOrDefault(o => o.Id == obj.TargetMediaId) : null)
                    ?? candidates.FirstOrDefault(o => o.PageIndex == obj.PageIndex)
                    ?? candidates.FirstOrDefault();
                if (target != null && _floatingPlayersByObjectId.TryGetValue(target.Id, out var existingFs))
                {
                    existingFs.PausePlayback();
                    ShowToast($"已暂停：{target.Title}");
                }
                else if (target != null && _activeReaderPlayer != null && _activeReaderPlayerObj?.Id == target.Id)
                {
                    _activeReaderPlayer.PausePlayback();
                    ShowToast($"已暂停：{target.Title}");
                }
                else if (string.IsNullOrEmpty(obj.TargetMediaId) && (_activeReaderPlayer != null || _floatingPlayers.Count > 0))
                {
                    _activeReaderPlayer?.PausePlayback();
                    foreach (var p in _floatingPlayers) p.PausePlayback();
                    ShowToast("已暂停播放");
                }
                else
                {
                    ShowToast("当前没有正在播放的目标媒体");
                }
                break;
            }
            case RichMediaButtonAction.StopMedia:
            {
                if (_richMediaReaderCache != null)
                {
                    var candidates = _richMediaReaderCache.Where(o => o.Kind is RichMediaKind.Video or RichMediaKind.Sound).ToList();
                    var target = (!string.IsNullOrEmpty(obj.TargetMediaId) ? candidates.FirstOrDefault(o => o.Id == obj.TargetMediaId) : null)
                        ?? candidates.FirstOrDefault(o => o.PageIndex == obj.PageIndex);
                    if (target != null)
                    {
                        var stopped = false;
                        if (_floatingPlayersByObjectId.TryGetValue(target.Id, out var existingFs))
                        {
                            try { existingFs.Close(); } catch { }
                            stopped = true;
                        }
                        if (_activeReaderPlayerObj?.Id == target.Id)
                        {
                            StopActiveReaderPlayer();
                            stopped = true;
                        }
                        if (stopped)
                        {
                            ShowToast($"已停止：{target.Title}");
                            break;
                        }
                    }
                }
                if (_activeReaderPlayer != null || _floatingPlayers.Count > 0)
                {
                    StopFloatingMediaPlayers();
                    ShowToast("已停止播放");
                }
                else
                {
                    ShowToast("当前没有正在播放的媒体");
                }
                break;
            }
            case RichMediaButtonAction.OpenFile:
            {
                if (_richMediaReaderCache == null) return;
                var fileCandidates = _richMediaReaderCache
                    .Where(o => o.Kind is RichMediaKind.FileAttachment or RichMediaKind.Video or RichMediaKind.Sound or RichMediaKind.ThreeD)
                    .ToList();
                var target = (!string.IsNullOrEmpty(obj.TargetMediaId) ? fileCandidates.FirstOrDefault(o => o.Id == obj.TargetMediaId) : null)
                    ?? fileCandidates.FirstOrDefault(o => o.Kind == RichMediaKind.FileAttachment && o.PageIndex == obj.PageIndex)
                    ?? fileCandidates.FirstOrDefault(o => o.Kind == RichMediaKind.FileAttachment)
                    ?? fileCandidates.FirstOrDefault(o => o.PageIndex == obj.PageIndex)
                    ?? fileCandidates.FirstOrDefault();
                if (target == null)
                {
                    ShowToast("未找到绑定的内嵌附件");
                    break;
                }
                ExportRichMediaAttachment(target, tab);
                break;
            }
            default:
                ShowToast($"按钮「{obj.Title}」已触发");
                break;
        }
    }

    private readonly List<FloatingMediaPlayerWindow> _floatingPlayers = new();
    private readonly Dictionary<string, FloatingMediaPlayerWindow> _floatingPlayersByObjectId = new(StringComparer.Ordinal);

    private FloatingMediaPlayerWindow? ShowFloatingMediaPlayer(string title, string filePath, bool isAudio, string? objectId = null)
    {
        if (!string.IsNullOrEmpty(objectId) && _floatingPlayersByObjectId.TryGetValue(objectId, out var existing))
        {
            existing.ResumePlayback();
            return existing;
        }
        try
        {
            var win = new FloatingMediaPlayerWindow(title, filePath, isAudio) { Owner = this };
            _floatingPlayers.Add(win);
            if (!string.IsNullOrEmpty(objectId)) _floatingPlayersByObjectId[objectId] = win;
            win.Closed += (_, _) =>
            {
                _floatingPlayers.Remove(win);
                if (!string.IsNullOrEmpty(objectId) &&
                    _floatingPlayersByObjectId.TryGetValue(objectId, out var tracked) &&
                    ReferenceEquals(tracked, win))
                {
                    _floatingPlayersByObjectId.Remove(objectId);
                }
            };
            win.Show();
            return win;
        }
        catch (Exception ex)
        {
            PdfRichMediaService.CleanupPlaybackTempFile(filePath);
            MessageBox.Show(this, $"播放器启动失败：{ex.Message}", "富媒体", MessageBoxButton.OK, MessageBoxImage.Warning);
            return null;
        }
    }

    private void StopFloatingMediaPlayers()
    {
        StopActiveReaderPlayer();
        foreach (var w in _floatingPlayers.ToList())
        {
            try { w.Close(); } catch { }
        }
        _floatingPlayers.Clear();
        _floatingPlayersByObjectId.Clear();
    }

    private bool EnsureExitRichMediaBeforeDocumentMutation()
    {
        if (!_isRichMediaMode) return true;
        if (_isBusy)
        {
            ShowToast("已有任务正在后台处理，请稍候完成后再操作");
            return false;
        }
        if (!RichMediaControl.ConfirmDiscardIfDirty()) return false;
        ExitRichMediaMode(refreshReader: false);
        return true;
    }

    private void OnRichMediaClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        if (_isRichMediaMode)
        {
            if (_isBusy)
            {
                ShowToast("已有任务正在后台处理，请稍候完成后再退出富媒体模式");
                return;
            }
            if (RichMediaControl.HasUnappliedChanges)
            {
                var draft = RichMediaControl.BuildDraftForApply();
                OnRichMediaApplyRequested(draft, exitAfterApply: true);
                return;
            }
            ExitRichMediaMode();
            return;
        }
        EnterRichMediaMode();
    }

    private void EnterRichMediaMode()
    {
        if (!_session.HasDocument || _session.ActiveWorkingPath is null) return;
        if (_isTextEditMode)
        {
            if (!TextEditorControl.ConfirmDiscardIfDirty()) return;
            TextEditorControl.ResetState();
            _isTextEditMode = false;
        }
        CancelSelectionDrag();
        ClearTextSelection();
        _isOrganizerMode = false;
        _isRichMediaMode = true;
        PageDimHud.Visibility = Visibility.Collapsed;
        UpdateChromeState();
        var tab = ActiveTab;
        if (tab != null)
        {
            tab.LiveRichMediaDirty = tab.RichMediaModifiedPages.Count > 0;
            RichMediaControl.LoadDocument(
                tab.Session.ActiveWorkingPath!,
                tab.Session.CurrentPassword,
                _pageCount,
                _pageDims,
                _currentPageIndex,
                tab.RichMediaDraft.Count > 0 ? tab.RichMediaDraft : null,
                tab.RichMediaModifiedPages.Count > 0 ? tab.RichMediaModifiedPages : null,
                tab.RichMediaZoom);
        }
        SetStatus("已进入富媒体模式：使用顶部富媒体工具栏添加 3D、按钮、声音、视频，或选择对象后拖动调整");
    }

    private void ExitRichMediaMode(bool refreshReader = true)
    {
        RichMediaControl.StopPlayerAndCleanup();
        RichMediaControl.ResetDraftState();
        if (ActiveTab is not null)
        {
            ActiveTab.RichMediaDraft.Clear();
            ActiveTab.RichMediaModifiedPages.Clear();
            ActiveTab.LiveRichMediaDirty = false;
            ActiveTab.IsRichMediaMode = false;
            ActiveTab.NotifyStateChanged();
        }
        _isRichMediaMode = false;
        InvalidateRichMediaReaderCache();
        UpdateChromeState();
        if (refreshReader && _session.HasDocument) BuildReaderPages();
        UpdateCurrentPageDisplays(flashHud: false);
        RebuildTabStrip();
    }

    private void OnRichMediaApplyRequested(RichMediaPageDraft draft, bool exitAfterApply = false)
    {
        if (_isBusy)
        {
            ShowToast("已有任务正在后台处理，请稍候完成后再操作");
            return;
        }
        var tab = ActiveTab;
        if (tab is null || !tab.Session.HasDocument) return;
        var modifiedCount = draft.ModifiedPageIndices.Count;
        var objsCount = draft.ObjectsByPage.Values.Sum(list => list.Count);
        StageInPlaceEdit($"富媒体修改（{objsCount} 个对象 / {modifiedCount} 页）", (src, dst, pw, progress) =>
        {
            PdfRichMediaService.ApplyDraft(draft, src, dst, pw);
        }, () =>
        {
            tab.RichMediaDraft.Clear();
            tab.RichMediaModifiedPages.Clear();
            tab.LiveRichMediaDirty = false;
            if (exitAfterApply)
            {
                tab.IsRichMediaMode = false;
                if (ReferenceEquals(tab, ActiveTab)) ExitRichMediaMode(refreshReader: false);
            }
            else if (ReferenceEquals(tab, ActiveTab) && tab.Session.ActiveWorkingPath is not null)
            {
                RichMediaControl.ApplyCommittedRefresh(tab.Session.ActiveWorkingPath, tab.Session.CurrentPassword);
            }
        }, $"已写入 {modifiedCount} 页的富媒体修改（增量保留原书签与批注，按 Ctrl+Z 撤销、Ctrl+S 保存）", targetTab: tab);
    }

    private bool EnsureRichMediaDraftAppliedBeforeSave(DocumentTab tab)
    {
        if (!ReferenceEquals(tab, ActiveTab) || !tab.IsRichMediaMode || !RichMediaControl.HasUnappliedChanges) return true;
        var draft = RichMediaControl.BuildDraftForApply();
        var dst = tab.Session.AllocateTempOutputPath("richmedia");
        try
        {
            PdfRichMediaService.ApplyDraft(draft, tab.Session.ActiveWorkingPath!, dst, tab.Session.CurrentPassword);
            tab.Session.CommitEditSnapshot(dst, "富媒体修改（自动应用）", newPassword: null);
            tab.RichMediaDraft.Clear();
            tab.RichMediaModifiedPages.Clear();
            tab.LiveRichMediaDirty = false;
            InvalidateRichMediaReaderCache();
            if (tab.Session.ActiveWorkingPath is not null)
                RichMediaControl.ApplyCommittedRefresh(tab.Session.ActiveWorkingPath, tab.Session.CurrentPassword);
            tab.NotifyStateChanged();
            UpdateChromeState();
            ShowToast("已自动应用富媒体修改并保存", showUndo: true);
            return true;
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"写入富媒体修改失败：{ex.Message}", "保存失败", MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
    }

    private void OnPrintClick(object sender, RoutedEventArgs e)
    {
        if (!_session.HasDocument) return;
        try
        {
            var selected = _selectedPages.OrderBy(i => i).ToList();
            var ok = PrintService.PrintPdf(
                _session.ActiveWorkingPath!,
                _session.DisplayFileName,
                _session.CurrentPassword,
                selected,
                owner: this,
                defaultAnchor: _session.OutputAnchorPath ?? _session.DisplayFileName,
                onSavedPdf: savedPath =>
                {
                    SetStatus($"已按打印排版参数另存为 PDF：{savedPath}");
                    DialogHelpers.RevealInExplorer(savedPath);
                });
            if (ok) SetStatus("已发送打印任务到 Windows 打印机。");
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, $"打印失败：{ex.Message}", "打印错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // MARK: - #31 批量打印（新通道，不占当前文档、不影响 Ctrl+P）

    private void OnBatchPrintClick(object sender, RoutedEventArgs e) => ShowBatchPrintDialog(null);

    private void ShowBatchPrintDialog(IEnumerable<string>? initialFiles)
    {
        if (_isBusy)
        {
            SetStatus("当前有任务正在进行，请稍候再使用批量打印。");
            return;
        }
        var plan = BatchPrintDialog.Show(this, initialFiles);
        if (plan is null) return;
        var jobTitle = plan.JobTitle;
        _ = RunBusyTaskAsync($"正在静默合并 {plan.ValidFileCount} 个文件（共 {plan.TotalPages} 页）…", async progress =>
        {
            return await Task.Run(() => BatchPrintPlan.MergeToTemporaryPdf(plan, progress));
        }, tempPath =>
        {
            // W-15：若合并期间窗口已关闭，立即删除临时文件避免泄漏
            if (_isClosing)
            {
                BatchPrintPlan.TryDeleteTemporaryFile(tempPath);
                return;
            }
            try
            {
                var ok = PrintService.PrintBatchTemporaryPdf(tempPath, jobTitle, owner: this);
                if (ok) SetStatus($"已发送批量打印任务：{plan.ValidFileCount} 个文件，共 {plan.TotalPages} 页。");
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, $"打印失败：{ex.Message}", "批量打印", MessageBoxButton.OK, MessageBoxImage.Error);
                SetStatus($"批量打印失败：{ex.Message}");
            }
        });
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

    // MARK: - 「更多」41 项工具统一分发

    private void OnMoreToolsClick(object sender, RoutedEventArgs e)
    {
        if (MoreToolsOverlay.IsOpen) MoreToolsOverlay.CloseAnimated();
        else MoreToolsOverlay.Open(_session.HasDocument);
    }

    private void DispatchMoreTool(MoreToolAction action)
    {
        if (action is MoreToolAction.Watermark or MoreToolAction.HeaderFooter or MoreToolAction.Bookmarks
            or MoreToolAction.FormsAndStamp or MoreToolAction.Flatten or MoreToolAction.Redact
            or MoreToolAction.ClearMetadata or MoreToolAction.EditMetadata or MoreToolAction.Ocr
            or MoreToolAction.Crop or MoreToolAction.PageSize or MoreToolAction.NUp
            or MoreToolAction.Booklet or MoreToolAction.Poster or MoreToolAction.Halve
            or MoreToolAction.ColorConvert or MoreToolAction.Workflow or MoreToolAction.Bleed
            or MoreToolAction.Outline or MoreToolAction.StraddleSeal)
        {
            if (!EnsureExitRichMediaBeforeDocumentMutation()) return;
        }
        var selected = _selectedPages.OrderBy(i => i).ToList();
        var anchor = _session.OutputAnchorPath ?? "document.pdf";

        switch (action)
        {
            case MoreToolAction.BatchPrint:
                OnBatchPrintClick(this, new RoutedEventArgs());
                break;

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

    // MARK: - 自适应窗口与工具栏溢出菜单

    private void ClampWindowToWorkArea()
    {
        var wa = SystemParameters.WorkArea;
        if (wa.Width <= 0 || wa.Height <= 0) return;

        var targetW = Math.Min(1240, Math.Max(MinWidth, wa.Width * 0.94));
        var targetH = Math.Min(800, Math.Max(MinHeight, wa.Height * 0.92));
        Width = Math.Min(targetW, wa.Width);
        Height = Math.Min(targetH, wa.Height);
        Left = wa.Left + Math.Max(0, (wa.Width - Width) / 2);
        Top = wa.Top + Math.Max(0, (wa.Height - Height) / 2);
    }

    // MARK: - 自动更新检查、顶栏绿标与悬停更新日志浮层（与 macOS 1:1 对齐）

    private static UpdateCheckResult? _sharedAvailableUpdate;
    private static event Action? SharedAvailableUpdateChanged;
    private static bool _autoUpdateStarted;
    private static DispatcherTimer? _periodicUpdateTimer;
    private DispatcherTimer? _updatePopupHideTimer;
    private bool _isHoveringUpdateBadge;
    private bool _isHoveringUpdatePopup;

    internal static void SetSharedAvailableUpdate(UpdateCheckResult? update)
    {
        _sharedAvailableUpdate = update;
        SharedAvailableUpdateChanged?.Invoke();
    }

    private void OnSharedAvailableUpdateChanged()
    {
        Dispatcher.BeginInvoke(RefreshUpdateBadgeUi);
    }

    private void RefreshUpdateBadgeUi()
    {
        if (BtnTitleUpdateBadge is null) return;
        var upd = _sharedAvailableUpdate;
        if (upd is null || !upd.HasUpdate)
        {
            BtnTitleUpdateBadge.Visibility = Visibility.Collapsed;
            UpdateChangelogPopup.IsOpen = false;
            return;
        }

        BtnTitleUpdateBadge.Visibility = Visibility.Visible;
        UpdatePopupTitleText.Text = $"v{upd.LatestVersion} 更新日志";
        UpdatePopupSourceBadge.Visibility = upd.Source == UpdateReleaseSource.Mirror ? Visibility.Visible : Visibility.Collapsed;
        var dateText = UpdateCheckerService.FormatReleaseDate(upd.PublishedAt);
        UpdatePopupDateText.Text = dateText ?? "";
        UpdatePopupDateText.Visibility = string.IsNullOrEmpty(dateText) ? Visibility.Collapsed : Visibility.Visible;
        var (heading, items) = UpdateCheckerService.ParseChangelogSummary(upd.ReleaseNotes);
        UpdatePopupHeadingText.Text = heading;
        UpdatePopupItemsPanel.Children.Clear();
        foreach (var line in items.Take(8))
        {
            var row = new Grid { Margin = new Thickness(0, 0, 0, 5) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.Children.Add(new TextBlock
            {
                Text = "• ",
                FontSize = 12.5,
                Foreground = new SolidColorBrush(Color.FromRgb(0x64, 0x74, 0x8B))
            });
            var text = new TextBlock
            {
                Text = line,
                FontSize = 12.5,
                Foreground = new SolidColorBrush(Color.FromRgb(0x1E, 0x29, 0x3B)),
                TextWrapping = TextWrapping.Wrap
            };
            Grid.SetColumn(text, 1);
            row.Children.Add(text);
            UpdatePopupItemsPanel.Children.Add(row);
        }
        UpdatePopupCurrentText.Text = $"当前版本 v{GerbeeAppInfo.Version}";
    }

    private void StartAutomaticUpdateChecksOnce()
    {
        if (_autoUpdateStarted) return;
        _autoUpdateStarted = true;

        _ = Task.Run(async () =>
        {
            await Task.Delay(2500);
            await RunSilentAutoUpdateCheckAsync();
        });

        _periodicUpdateTimer = new DispatcherTimer { Interval = TimeSpan.FromHours(12) };
        _periodicUpdateTimer.Tick += async (_, _) => await RunSilentAutoUpdateCheckAsync();
        _periodicUpdateTimer.Start();
    }

    private static async Task RunSilentAutoUpdateCheckAsync()
    {
        try
        {
            var prefs = UpdatePreferencesStore.Load();
            if (!prefs.AutoCheckOnLaunch) return;

            var result = await UpdateCheckerService.CheckForUpdateAsync();
            if (!UpdateCheckerService.ShouldAutoPrompt(result, prefs, userInitiated: false))
            {
                return;
            }

            var app = Application.Current;
            if (app is null) return;
            await app.Dispatcher.InvokeAsync(() =>
            {
                SetSharedAvailableUpdate(result);
                var hostWindow = WorkspaceWindowRegistry.Shared.LastActive ?? app.MainWindow;
                if (hostWindow is null || !hostWindow.IsLoaded) return;
                var autoStart = prefs.AutoDownloadAndInstall && result.RecommendedAsset is not null;
                SettingsAndAboutDialogs.ShowUpdateNotesDialog(
                    hostWindow,
                    result,
                    autoStartDownload: autoStart,
                    onSkipped: () => SetSharedAvailableUpdate(null));
            });
        }
        catch
        {
            // 后台静默检测遇网络异常不打扰用户
        }
    }

    private void EnsureUpdatePopupHideTimer()
    {
        if (_updatePopupHideTimer is not null) return;
        _updatePopupHideTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(180) };
        _updatePopupHideTimer.Tick += (_, _) =>
        {
            _updatePopupHideTimer.Stop();
            if (!_isHoveringUpdateBadge && !_isHoveringUpdatePopup)
            {
                UpdateChangelogPopup.IsOpen = false;
            }
        };
    }

    private void OnUpdateBadgeMouseEnter(object sender, MouseEventArgs e)
    {
        if (_sharedAvailableUpdate is null) return;
        _isHoveringUpdateBadge = true;
        _updatePopupHideTimer?.Stop();
        UpdateChangelogPopup.IsOpen = true;
    }

    private void OnUpdateBadgeMouseLeave(object sender, MouseEventArgs e)
    {
        _isHoveringUpdateBadge = false;
        EnsureUpdatePopupHideTimer();
        _updatePopupHideTimer?.Stop();
        _updatePopupHideTimer?.Start();
    }

    private void OnUpdatePopupMouseEnter(object sender, MouseEventArgs e)
    {
        _isHoveringUpdatePopup = true;
        _updatePopupHideTimer?.Stop();
    }

    private void OnUpdatePopupMouseLeave(object sender, MouseEventArgs e)
    {
        _isHoveringUpdatePopup = false;
        EnsureUpdatePopupHideTimer();
        _updatePopupHideTimer?.Stop();
        _updatePopupHideTimer?.Start();
    }

    private void OnTitleUpdateBadgeClick(object sender, RoutedEventArgs e)
    {
        UpdateChangelogPopup.IsOpen = false;
        var upd = _sharedAvailableUpdate;
        if (upd is null) return;
        SettingsAndAboutDialogs.ShowUpdateNotesDialog(
            this,
            upd,
            autoStartDownload: false,
            onSkipped: () => SetSharedAvailableUpdate(null));
    }

    private void OnWindowLoaded(object sender, RoutedEventArgs e)
    {
        EnsureToolbarItemWidths(force: true);
        UpdateResponsiveLayout();
        UpdateModeSlider(animate: false);
        SharedAvailableUpdateChanged -= OnSharedAvailableUpdateChanged;
        SharedAvailableUpdateChanged += OnSharedAvailableUpdateChanged;
        RefreshUpdateBadgeUi();
        StartAutomaticUpdateChecksOnce();
    }

    private void OnWindowSizeChanged(object sender, SizeChangedEventArgs e) => UpdateResponsiveLayout();

    private void OnWindowDpiChanged(object sender, DpiChangedEventArgs e)
    {
        EnsureToolbarItemWidths(force: true);
        UpdateResponsiveLayout();
    }

    private void OnMainToolbarSizeChanged(object sender, SizeChangedEventArgs e) => UpdateMainToolbarOverflow();

    private void OnDocSubBarSizeChanged(object sender, SizeChangedEventArgs e) => UpdateDocSubBarLayout();

    private void OnTabScrollPreviewMouseWheel(object sender, MouseWheelEventArgs e)
    {
        if (TabScrollViewer.ScrollableWidth <= 0) return;
        TabScrollViewer.ScrollToHorizontalOffset(TabScrollViewer.HorizontalOffset - e.Delta * 0.5);
        e.Handled = true;
    }

    private void EnsureToolbarItemWidths(bool force)
    {
        if (MainToolbarItems is null) return;
        if (_toolbarMeasured && !force) return;

        var prevVis = new List<Visibility>(MainToolbarItems.Children.Count);
        foreach (UIElement child in MainToolbarItems.Children)
        {
            prevVis.Add(child.Visibility);
            child.Visibility = Visibility.Visible;
        }

        _toolbarItemWidths.Clear();
        var inf = new Size(double.PositiveInfinity, double.PositiveInfinity);
        foreach (UIElement child in MainToolbarItems.Children)
        {
            child.Measure(inf);
            _toolbarItemWidths.Add((child, child.DesiredSize.Width));
        }

        for (var i = 0; i < prevVis.Count; i++)
        {
            MainToolbarItems.Children[i].Visibility = prevVis[i];
        }
        _toolbarMeasured = _toolbarItemWidths.Count > 0;
    }

    private void UpdateResponsiveLayout()
    {
        if (!IsLoaded) return;
        UpdateMainToolbarOverflow();
        UpdateDocSubBarLayout();
        UpdateTabBarDensity();

        if (ActualWidth > 0)
        {
            SidebarColumn.MaxWidth = Math.Max(110, ActualWidth * 0.36);

            var compactWelcome = ActualWidth < 640 || ActualHeight < 560;
            WelcomeCard.Padding = compactWelcome ? new Thickness(20, 20, 20, 20) : new Thickness(44, 36, 44, 36);
            WelcomeDropContent.Margin = compactWelcome ? new Thickness(14, 14, 14, 14) : new Thickness(28, 24, 28, 24);
            WelcomeCardsGrid.Columns = ActualWidth switch
            {
                < 490 => 1,
                < 660 => 2,
                _ => 3
            };
            UpdateModeSlider(animate: false);
        }
    }

    private void UpdateTabBarDensity()
    {
        if (BtnNewTab is null || BtnDetachTab is null) return;
        var compact = ActualWidth > 0 && ActualWidth < 680;
        BtnNewTab.Content = compact ? "＋" : "＋ 新标签";
        BtnDetachTab.Content = compact ? "↗" : "在新窗口打开";
    }

    private void UpdateDocSubBarLayout()
    {
        if (DocSubBarGrid is null || DocSearchPanel is null || SearchBox is null) return;
        var w = DocSubBarGrid.ActualWidth;
        if (w <= 0) w = Math.Max(0, ActualWidth - 24);
        var narrow = w < 980;
        if (narrow)
        {
            Grid.SetRow(DocSearchPanel, 1);
            Grid.SetColumn(DocSearchPanel, 0);
            Grid.SetColumnSpan(DocSearchPanel, 2);
            DocSearchPanel.Margin = new Thickness(0, 5, 0, 0);
            SearchBox.Width = double.NaN;
            SearchBox.HorizontalAlignment = HorizontalAlignment.Stretch;
        }
        else
        {
            Grid.SetRow(DocSearchPanel, 0);
            Grid.SetColumn(DocSearchPanel, 1);
            Grid.SetColumnSpan(DocSearchPanel, 1);
            DocSearchPanel.Margin = new Thickness(10, 0, 0, 0);
            SearchBox.Width = 200;
            SearchBox.HorizontalAlignment = HorizontalAlignment.Left;
        }
    }

    private void UpdateMainToolbarOverflow()
    {
        if (_updatingOverflow || MainToolbarGrid is null || MainToolbarItems is null || BtnAbout is null || BtnToolbarOverflow is null)
            return;
        if (!_toolbarMeasured) EnsureToolbarItemWidths(force: false);
        if (_toolbarItemWidths.Count == 0) return;

        var gridW = MainToolbarGrid.ActualWidth;
        if (gridW <= 0) return;

        _updatingOverflow = true;
        try
        {
            var inf = new Size(double.PositiveInfinity, double.PositiveInfinity);
            BtnAbout.Measure(inf);
            var aboutW = Math.Max(BtnAbout.ActualWidth, BtnAbout.DesiredSize.Width) + 12;
            var avail = Math.Max(0, gridW - aboutW);

            double totalW = 0;
            foreach (var (_, w) in _toolbarItemWidths) totalW += w;

            if (totalW <= avail + 0.5)
            {
                foreach (var (el, _) in _toolbarItemWidths) el.Visibility = Visibility.Visible;
                BtnToolbarOverflow.Visibility = Visibility.Collapsed;
                return;
            }

            const double overflowReserve = 42;
            var budget = Math.Max(0, avail - overflowReserve);
            double used = 0;
            var overflowed = false;
            var lastVisibleIdx = -1;

            for (var i = 0; i < _toolbarItemWidths.Count; i++)
            {
                var (el, w) = _toolbarItemWidths[i];
                if (i == 0)
                {
                    el.Visibility = Visibility.Visible;
                    used += w;
                    lastVisibleIdx = 0;
                    continue;
                }

                if (!overflowed && used + w <= budget)
                {
                    el.Visibility = Visibility.Visible;
                    used += w;
                    lastVisibleIdx = i;
                }
                else
                {
                    overflowed = true;
                    el.Visibility = Visibility.Collapsed;
                }
            }

            // 隐藏尾部残留分隔线
            for (var i = lastVisibleIdx; i >= 0; i--)
            {
                var el = _toolbarItemWidths[i].Element;
                if (el is FrameworkElement fe && Equals(fe.Tag, "sep"))
                    el.Visibility = Visibility.Collapsed;
                else
                    break;
            }

            BtnToolbarOverflow.Visibility = Visibility.Visible;
        }
        finally
        {
            _updatingOverflow = false;
        }
    }

    private void OnToolbarOverflowClick(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu();
        var pendingSep = false;

        foreach (UIElement child in MainToolbarItems.Children)
        {
            if (child.Visibility == Visibility.Visible) continue;
            if (child is FrameworkElement fe && Equals(fe.Tag, "sep"))
            {
                if (menu.Items.Count > 0) pendingSep = true;
                continue;
            }

            void FlushSeparator()
            {
                if (pendingSep && menu.Items.Count > 0) menu.Items.Add(new Separator());
                pendingSep = false;
            }

            if (child is FrameworkElement group && Equals(group.Tag, "mode-group"))
            {
                FlushSeparator();
                var readerItem = new MenuItem
                {
                    Header = "阅读",
                    IsCheckable = true,
                    IsChecked = !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode,
                    IsEnabled = BtnModeReader.IsEnabled
                };
                readerItem.Click += (_, _) => BtnModeReader.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                menu.Items.Add(readerItem);

                var orgItem = new MenuItem
                {
                    Header = "组织",
                    IsCheckable = true,
                    IsChecked = _isOrganizerMode && !_isTextEditMode && !_isRichMediaMode,
                    IsEnabled = BtnModeOrganizer.IsEnabled
                };
                orgItem.Click += (_, _) => BtnModeOrganizer.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                menu.Items.Add(orgItem);
                continue;
            }

            if (child is Button btn)
            {
                FlushSeparator();
                var label = btn.Tag as string ?? btn.Content as string ?? "";
                var item = new MenuItem
                {
                    Header = label,
                    IsEnabled = btn.IsEnabled,
                    ToolTip = btn.ToolTip
                };
                item.Click += (_, _) => btn.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                menu.Items.Add(item);
            }
        }

        if (menu.Items.Count == 0) return;
        menu.PlacementTarget = BtnToolbarOverflow;
        menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
        menu.IsOpen = true;
    }

    // MARK: - 快捷键与拖拽

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control;
        var shift = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift;
        var alt = (Keyboard.Modifiers & ModifierKeys.Alt) == ModifierKeys.Alt;
        var inTextInput = Keyboard.FocusedElement is TextBoxBase or System.Windows.Controls.PasswordBox or Wpf.Ui.Controls.PasswordBox;

        // 顶层固定阅读交互键（仅在无额外冲突修饰键时生效，不劫持用户自定义快捷键，W-04）：
        if (e.Key == Key.F11 && !ctrl && !alt && !shift)
        {
            ToggleFullScreen();
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape && !ctrl && !alt && !shift && _isFullScreen)
        {
            ToggleFullScreen();
            e.Handled = true;
            return;
        }
        // Issue #29：Esc 清除文本选区（保留原有「全屏优先退出」语义：上面已先处理全屏）
        if (e.Key == Key.Escape && !ctrl && !alt && !shift && !inTextInput && _textSelection.HasSelection && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
        {
            CancelSelectionDrag();
            ClearTextSelection();
            e.Handled = true;
            return;
        }
        if (e.Key == Key.F3 && !ctrl && !alt && _session.HasDocument)
        {
            NavigateSearchHit(shift ? -1 : +1);
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Space && !ctrl && !alt && !shift && !inTextInput && _session.HasDocument && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode)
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

        // Issue #29：Ctrl+C 复制选区 / Ctrl+Shift+C 复制当前页 / Ctrl+A 全选（W-04 修复 Ctrl+Shift+C 不可达）
        if (ctrl && !shift && !alt && e.Key == Key.C && !inTextInput && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode && _session.HasDocument)
        {
            if (_textSelection.HasSelection && !string.IsNullOrEmpty(GetSelectedText()))
            {
                CopyCurrentSelection();
                e.Handled = true;
                return;
            }
        }
        if (ctrl && !shift && !alt && e.Key == Key.A && !inTextInput && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode && _session.HasDocument)
        {
            SelectAllReaderText();
            e.Handled = true;
            return;
        }
        if (ctrl && shift && !alt && e.Key == Key.C && !inTextInput && !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode && _session.HasDocument)
        {
            CopyPageText(_currentPageIndex);
            e.Handled = true;
            return;
        }

        // 二级「全部 PDF 工具」全局快捷键 Ctrl+K
        if (ctrl && !shift && !alt && e.Key == Key.K)
        {
            OnMoreToolsClick(this, new RoutedEventArgs());
            e.Handled = true;
            return;
        }
        if (MoreToolsOverlay.IsOpen)
        {
            return;
        }

        // #30 标签页固定导航键（与 #28 可自定义快捷键共存：已在 WinReserved 保留，绝不拦截带 Alt 的组合）
        if (ctrl && !alt)
        {
            if (e.Key == Key.Tab)
            {
                if (shift) Workspace.SelectPrevious();
                else Workspace.SelectNext();
                e.Handled = true;
                return;
            }
            if (e.Key == Key.T && !shift)
            {
                OnNewTabClick(this, new RoutedEventArgs());
                e.Handled = true;
                return;
            }
            if (e.Key == Key.W && !shift)
            {
                if (ActiveTab is not null) CloseTabWithConfirm(ActiveTab);
                e.Handled = true;
                return;
            }
        }

        // #28：所有功能快捷键（含批量打印）统一查表分发（默认全部为空，绝不保留硬编码键位，W-04）。
        if (_shortcutDispatcher.TryHandleKeyDown(e))
        {
            return;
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
        if (e.Data.GetDataPresent(TabDragFormat))
        {
            // 来源/目标任一窗口仍有任务或正在关闭确认时，不能跨窗口迁移来源快照。
            e.Effects = CanAcceptTabDrag(e.Data) ? DragDropEffects.Move : DragDropEffects.None;
            e.Handled = true;
            return;
        }
        if (e.Data.GetDataPresent(DataFormats.FileDrop))
        {
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
            _dragLeaveTimer.Stop();
            if (!_session.HasDocument) SetDropZoneActive(true);
        }
    }

    private void OnWindowDragLeave(object sender, DragEventArgs e)
    {
        if (_isDragOverActive)
        {
            _dragLeaveTimer.Stop();
            _dragLeaveTimer.Start();
        }
    }

    private void OnWindowDrop(object sender, DragEventArgs e)
    {
        _dragLeaveTimer.Stop();
        SetDropZoneActive(false);
        if (_isDraggingPagesSession || e.Data.GetDataPresent("GerbeePageDragList"))
        {
            e.Handled = true;
            return;
        }
        if (e.Data.GetData(TabDragFormat) is string tabIdText && Guid.TryParse(tabIdText, out var tabId))
        {
            e.Handled = true;
            if (!CanAcceptTabDrag(e.Data))
            {
                e.Effects = DragDropEffects.None;
                return;
            }
            var pos = e.GetPosition(TabItemsPanel);
            var inTabBar = pos.Y >= -8 && pos.Y <= TabBarBorder.ActualHeight + 12;
            var sourceWindow = WorkspaceWindowRegistry.Shared.FindWindowWithTab(tabId);
            var tab = sourceWindow?.Workspace.Find(tabId);
            if (tab is null) return;
            if (inTabBar)
            {
                var idx = ComputeTabDropIndex(pos.X);
                if (ReferenceEquals(sourceWindow, this)) Workspace.MoveTab(tabId, idx);
                else
                {
                    MoveTabFromWindow(sourceWindow!, tab, idx);
                    Activate();
                }
            }
            else
            {
                // 松开在标签栏之外：从真正持有该标签的源窗口拆出（W-10）
                sourceWindow!.DetachTabToNewWindow(tab);
            }
            return;
        }
        if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
        {
            e.Handled = true;
            HandleDroppedOrPickedFiles(files);
        }
    }

    // MARK: - 通用异步任务（克制的细线进度条 + 状态点，取代阻塞整窗的模态遮罩）

    private enum AppStatusKind { Ready, Busy, Saved, Error }

    private void WireToolbarButtonMotion()
    {
        foreach (UIElement el in MainToolbarItems.Children)
        {
            if (el is Button b) WinMotion.AttachPressScale(b, 0.98);
        }
        WinMotion.AttachPressScale(BtnAbout, 0.98);
        WinMotion.AttachPressScale(BtnToolbarOverflow, 0.96);
    }

    private void UpdateModeSlider(bool animate)
    {
        if (ModeSliderThumb is null || BtnModeReader is null || BtnModeOrganizer is null) return;
        var isOrg = _isOrganizerMode && !_isTextEditMode && !_isRichMediaMode;
        var targetX = isOrg ? Math.Max(0, BtnModeReader.ActualWidth) : 0;
        if (targetX == 0 && isOrg && ModeSwitchHost.ActualWidth > 0)
            targetX = ModeSwitchHost.ActualWidth / 2.0;

        if (animate && !WinUiTokens.ReduceMotion)
            WinMotion.AnimateDouble(ModeSliderX, TranslateTransform.XProperty, targetX, WinUiTokens.SegmentMs);
        else
        {
            ModeSliderX.BeginAnimation(TranslateTransform.XProperty, null);
            ModeSliderX.X = targetX;
        }
    }

    private void SetDropZoneActive(bool active)
    {
        if (_isDragOverActive == active) return;
        _isDragOverActive = active;
        if (active)
        {
            WinMotion.AnimateColor(_dropBgBrush, WinUiTokens.BrandBlueSoft, WinUiTokens.StateMs);
            WinMotion.AnimateColor(_dropDashBrush, WinUiTokens.BrandBlue, WinUiTokens.StateMs);
            WelcomeDropTitle.Text = "松开即可打开（多份文件将各自成标签）";
            WelcomeDropTitle.Foreground = WinUiTokens.BrandBlueBrush;
            WelcomeDropSub.Text = "支持 PDF、图片（HEIC/WebP/TIFF/BMP/GIF 等）及 Office 文档（自动检测 LibreOffice）";
            WinMotion.StartBreathOpacity(WelcomeDropIconBadge, 0.65, 1.0, 900);
        }
        else
        {
            WinMotion.AnimateColor(_dropBgBrush, Color.FromRgb(0xFA, 0xFC, 0xFF), WinUiTokens.StateMs);
            WinMotion.AnimateColor(_dropDashBrush, Color.FromRgb(0xCB, 0xD5, 0xE1), WinUiTokens.StateMs);
            WelcomeDropTitle.Text = "拖拽 PDF、图片或 Office / 文档到此窗口";
            WelcomeDropTitle.Foreground = WinUiTokens.TextPrimaryBrush;
            WelcomeDropSub.Text = "支持 PDF、图片（JPG/PNG/HEIC/WebP/TIFF 等）及 Office / CSV / MD / HTML";
            WinMotion.StopOpacityAnimation(WelcomeDropIconBadge, 1.0, WinUiTokens.StateMs);
        }
    }

    private void BuildWelcomeCards()
    {
        WelcomeCardsGrid.Children.Clear();
        _welcomeCardButtons.Clear();

        var specs = new (string Title, string Sub, string Icon, bool Primary, RoutedEventHandler Click)[]
        {
            ("打开 PDF / 图片", "浏览本地文件", WinIcons.Folder, true, OnOpenClick),
            ("合并多个文件", "多文档合成一份", WinIcons.Layers, false, OnMergeClick),
            ("批量重命名", "按规则快速命名", WinIcons.EditPen, false, OnRenameClick),
            ("批量打印", "队列一键输出", WinIcons.Printer, false, OnBatchPrintClick),
            ("导入文档转 PDF", "Office / CSV / MD / HTML", WinIcons.ImportDoc, false, OnImportDocumentClick),
            ("修复损坏 PDF", "尝试恢复异常文档", WinIcons.Wrench, false, OnRepairClick),
        };

        foreach (var spec in specs)
        {
            var card = MakeWelcomeCard(spec.Title, spec.Sub, spec.Icon, spec.Primary, spec.Click);
            card.PreviewKeyDown += OnWelcomeCardPreviewKeyDown;
            WelcomeCardsGrid.Children.Add(card);
            _welcomeCardButtons.Add(card);
        }
    }

    private static Button MakeWelcomeCard(string title, string sub, string iconPath, bool primary, RoutedEventHandler onClick)
    {
        var shadowOpacity = primary ? 0.24 : 0.04;
        var shadowEffect = new System.Windows.Media.Effects.DropShadowEffect
        {
            BlurRadius = primary ? 16 : 12,
            ShadowDepth = primary ? 4 : 2,
            Opacity = shadowOpacity,
            Color = primary ? WinUiTokens.BrandBlue : Color.FromRgb(0x0F, 0x17, 0x2A)
        };
        var borderBrush = new SolidColorBrush(primary ? WinUiTokens.BrandBlue : Color.FromRgb(0xE5, 0xEA, 0xF2));
        var bgBrush = new SolidColorBrush(primary ? WinUiTokens.BrandBlue : Colors.White);

        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var badge = WinIcons.MakeIconBadge(
            iconPath,
            primary ? Color.FromArgb(0x38, 0xFF, 0xFF, 0xFF) : WinUiTokens.BrandBlueSoft,
            primary ? Colors.White : WinUiTokens.BrandBlue,
            boxSize: 38,
            iconSize: 18,
            cornerRadius: 10);
        Grid.SetColumn(badge, 0);
        row.Children.Add(badge);

        var textStack = new StackPanel { Margin = new Thickness(12, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        textStack.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = primary ? Brushes.White : WinUiTokens.TextPrimaryBrush,
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        textStack.Children.Add(new TextBlock
        {
            Text = sub,
            FontSize = 11.5,
            Foreground = primary ? WinUiTokens.Freeze(new SolidColorBrush(Color.FromArgb(0xDC, 0xFF, 0xFF, 0xFF))) : WinUiTokens.TextMutedBrush,
            Margin = new Thickness(0, 2, 0, 0),
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        Grid.SetColumn(textStack, 1);
        row.Children.Add(textStack);

        var chevron = WinIcons.MakeIcon(
            WinIcons.ChevronRight,
            primary ? WinUiTokens.Freeze(new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0xFF, 0xFF))) : WinUiTokens.Freeze(new SolidColorBrush(Color.FromRgb(0xCB, 0xD5, 0xE1))),
            15, 2.0);
        chevron.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(chevron, 2);
        row.Children.Add(chevron);

        // 独立兄弟阴影层 + 内容层（避免 ShaderEffect 包裹文字）
        var host = new Grid();
        var shadowLayer = new Border { CornerRadius = new CornerRadius(14), Background = bgBrush, Effect = shadowEffect, IsHitTestVisible = false };
        var contentLayer = new Border
        {
            CornerRadius = new CornerRadius(14),
            Background = bgBrush,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 14, 14, 14),
            Child = row
        };
        host.Children.Add(shadowLayer);
        host.Children.Add(contentLayer);

        var lift = new TranslateTransform(0, 0);
        var press = new ScaleTransform(1.0, 1.0);
        var tg = new TransformGroup();
        tg.Children.Add(press);
        tg.Children.Add(lift);

        var btn = new Button
        {
            Style = null,
            Margin = new Thickness(0, 0, 12, 12),
            MinHeight = 72,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = tg,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(14)),
            Content = host
        };

        var templateFactory = new FrameworkElementFactory(typeof(ContentPresenter));
        templateFactory.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Stretch);
        templateFactory.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Stretch);
        btn.Template = new ControlTemplate(typeof(Button)) { VisualTree = templateFactory };

        btn.MouseEnter += (_, _) =>
        {
            if (!WinUiTokens.ReduceMotion)
                WinMotion.AnimateDouble(lift, TranslateTransform.YProperty, -2.0, WinUiTokens.MicroMs);
            if (primary)
                WinMotion.AnimateColor(bgBrush, WinUiTokens.BrandBlueHover, WinUiTokens.MicroMs);
            else
                WinMotion.AnimateColor(borderBrush, WinUiTokens.BorderHover, WinUiTokens.MicroMs);
            WinMotion.AnimateDouble(shadowEffect, System.Windows.Media.Effects.DropShadowEffect.OpacityProperty, primary ? 0.34 : 0.11, WinUiTokens.MicroMs);
        };
        btn.MouseLeave += (_, _) =>
        {
            WinMotion.AnimateDouble(lift, TranslateTransform.YProperty, 0.0, WinUiTokens.MicroMs);
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleXProperty, 1.0, 100);
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleYProperty, 1.0, 100);
            if (primary)
                WinMotion.AnimateColor(bgBrush, WinUiTokens.BrandBlue, WinUiTokens.MicroMs);
            else
                WinMotion.AnimateColor(borderBrush, Color.FromRgb(0xE5, 0xEA, 0xF2), WinUiTokens.MicroMs);
            WinMotion.AnimateDouble(shadowEffect, System.Windows.Media.Effects.DropShadowEffect.OpacityProperty, shadowOpacity, WinUiTokens.MicroMs);
        };
        btn.PreviewMouseLeftButtonDown += (_, _) =>
        {
            if (WinUiTokens.ReduceMotion) return;
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleXProperty, 0.98, 100);
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleYProperty, 0.98, 100);
        };
        btn.PreviewMouseLeftButtonUp += (_, _) =>
        {
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleXProperty, 1.0, 120);
            WinMotion.AnimateDouble(press, ScaleTransform.ScaleYProperty, 1.0, 120);
        };
        btn.Click += onClick;
        return btn;
    }

    private void OnWelcomeCardPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (sender is not Button cur) return;
        var idx = _welcomeCardButtons.IndexOf(cur);
        if (idx < 0) return;
        var cols = Math.Max(1, WelcomeCardsGrid.Columns);
        var next = e.Key switch
        {
            Key.Right => idx + 1,
            Key.Left => idx - 1,
            Key.Down => idx + cols,
            Key.Up => idx - cols,
            _ => -1
        };
        if (next >= 0 && next < _welcomeCardButtons.Count)
        {
            _welcomeCardButtons[next].Focus();
            e.Handled = true;
        }
    }

    private void ShowToast(string message, bool showUndo = false, bool isError = false)
    {
        _toastHideTimer.Stop();
        ToastText.Text = message;
        ToastDot.Fill = WinUiTokens.Freeze(new SolidColorBrush(isError ? WinUiTokens.StatusError : WinUiTokens.StatusReady));
        ToastUndoBtn.Visibility = showUndo ? Visibility.Visible : Visibility.Collapsed;
        ToastBanner.Visibility = Visibility.Visible;
        _toastVisible = true;

        if (WinUiTokens.ReduceMotion)
        {
            ToastBanner.Opacity = 1.0;
            ToastTranslate.Y = 0.0;
        }
        else
        {
            ToastBanner.Opacity = 0.0;
            ToastTranslate.Y = 10.0;
            WinMotion.AnimateDouble(ToastBanner, OpacityProperty, 1.0, WinUiTokens.OverlayInMs);
            WinMotion.AnimateDouble(ToastTranslate, TranslateTransform.YProperty, 0.0, WinUiTokens.OverlayInMs);
        }
        _toastHideTimer.Start();
    }

    private void HideToast()
    {
        if (!_toastVisible) return;
        _toastVisible = false;
        _toastHideTimer.Stop();
        WinMotion.AnimateDouble(ToastBanner, OpacityProperty, 0.0, WinUiTokens.OverlayOutMs, onCompleted: () =>
        {
            if (!_toastVisible) ToastBanner.Visibility = Visibility.Collapsed;
        });
        WinMotion.AnimateDouble(ToastTranslate, TranslateTransform.YProperty, 6.0, WinUiTokens.OverlayOutMs);
    }

    private void OnToastMouseEnter(object sender, MouseEventArgs e) => _toastHideTimer.Stop();
    private void OnToastMouseLeave(object sender, MouseEventArgs e) { if (_toastVisible) _toastHideTimer.Start(); }

    private void OnToastUndoClick(object sender, RoutedEventArgs e)
    {
        HideToast();
        if (_session.CanUndo) OnUndoClick(this, new RoutedEventArgs());
    }

    private async Task<T?> RunBusyTaskAsync<T>(string title, Func<Action<double>, Task<T>> work)
    {
        T? result = default;
        var ok = false;
        await RunBusyTaskCoreAsync(title, work, v => { result = v; ok = true; });
        return ok ? result : default;
    }

    private Task RunBusyTaskAsync<T>(string title, Func<Action<double>, Task<T>> work, Action<T> onSuccess)
        => RunBusyTaskCoreAsync(title, work, onSuccess);

    private async Task RunBusyTaskCoreAsync<T>(string title, Func<Action<double>, Task<T>> work, Action<T> onSuccess)
    {
        if (_isBusy)
        {
            ShowToast("已有任务正在后台处理，请稍候完成后再操作", showUndo: false, isError: false);
            return;
        }
        _isBusy = true;
        SlimProgressBar.Value = 0;
        SlimProgressBar.IsIndeterminate = true;
        SlimProgressBar.Visibility = Visibility.Visible;
        StatusProgressText.Text = "处理中…";
        StatusProgressText.Visibility = Visibility.Visible;
        SetStatus(title, AppStatusKind.Busy);

        try
        {
            Action<double> report = p =>
            {
                var pct = Math.Clamp(p * 100.0, 0.0, 100.0);
                Dispatcher.BeginInvoke(() =>
                {
                    if (!_isBusy) return;
                    SlimProgressBar.IsIndeterminate = false;
                    SlimProgressBar.Value = pct;
                    StatusProgressText.Text = $"{(int)Math.Round(pct)}%";
                });
            };
            var result = await work(report);
            SlimProgressBar.Visibility = Visibility.Collapsed;
            SlimProgressBar.IsIndeterminate = false;
            StatusProgressText.Visibility = Visibility.Collapsed;
            _isBusy = false;
            onSuccess(result);
        }
        catch (Exception ex)
        {
            SlimProgressBar.Visibility = Visibility.Collapsed;
            SlimProgressBar.IsIndeterminate = false;
            StatusProgressText.Visibility = Visibility.Collapsed;
            _isBusy = false;
            MessageBox.Show(this, ex.Message, "操作失败", MessageBoxButton.OK, MessageBoxImage.Error);
            SetStatus($"失败：{ex.Message}", AppStatusKind.Error);
            ShowToast($"操作失败：{ex.Message}", showUndo: false, isError: true);
        }
    }

    private void SetStatus(string msg)
    {
        var kind = msg.StartsWith("失败") || msg.StartsWith("错误") ? AppStatusKind.Error
            : msg.StartsWith("已保存") ? AppStatusKind.Saved
            : msg.StartsWith("正在") ? AppStatusKind.Busy
            : AppStatusKind.Ready;
        SetStatus(msg, kind);
    }

    private void SetStatus(string msg, AppStatusKind kind)
    {
        StatusLeftText.Text = msg;
        var color = kind switch
        {
            AppStatusKind.Busy => WinUiTokens.StatusBusy,
            AppStatusKind.Saved => WinUiTokens.StatusSaved,
            AppStatusKind.Error => WinUiTokens.StatusError,
            _ => WinUiTokens.StatusReady
        };
        WinMotion.AnimateColor(_statusDotBrush, color, WinUiTokens.StateMs);
        if (kind == AppStatusKind.Busy) WinMotion.StartBreathOpacity(StatusDot, 0.45, 1.0, 700);
        else WinMotion.StopOpacityAnimation(StatusDot, 1.0, WinUiTokens.StateMs);
    }
}
