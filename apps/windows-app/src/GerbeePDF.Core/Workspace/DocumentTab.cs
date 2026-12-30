// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Runtime.CompilerServices;
using GerbeePDF.Core;

namespace GerbeePDF.Core;

/// <summary>
/// #30 多文档标签页：单个文档标签。
/// 持有独立的 <see cref="DocumentSessionManager"/>（撤销栈、临时目录、密码、保存目标）
/// 与该标签自己的视图状态（页码/缩放/模式/选择/搜索/侧栏等），切换标签或拖出为独立窗口时
/// 整个对象原样迁移，不重建文档状态。
/// </summary>
public sealed class DocumentTab : INotifyPropertyChanged, IDisposable
{
    public Guid Id { get; } = Guid.NewGuid();
    public DocumentSessionManager Session { get; } = new();

    private int _currentPageIndex;
    private double _zoom = 1.0;
    private bool _isOrganizerMode;
    private bool _isTextEditMode;
    private bool _isRichMediaMode;
    private bool _isHandPanMode;
    private bool _sidebarVisible = true;
    private int? _selectionAnchor;
    private string _searchText = string.Empty;
    private IReadOnlyList<SearchHit> _searchHits = Array.Empty<SearchHit>();
    private int _currentHitIndex = -1;
    private double _readerVerticalOffset;
    private double _readerHorizontalOffset;

    public IReadOnlyList<PageDimensionInfo> PageDims { get; set; } = Array.Empty<PageDimensionInfo>();
    public int PageCount { get; set; }
    public HashSet<int> SelectedPages { get; } = new();
    public List<string> DragExtractTempDirs { get; } = new();
    /// <summary>尚未提交到历史栈的文字编辑草稿（按页），切标签后恢复。</summary>
    public Dictionary<int, IReadOnlyList<EditableTextBlock>> TextEditDraft { get; set; } = new();
    public double TextEditorZoom { get; set; } = 1.25;
    public bool RemoveUnderlyingTextDraft { get; set; }
    /// <summary>富媒体未应用草稿（按页）与已修改页集合，切标签不丢失。</summary>
    public Dictionary<int, List<RichMediaObjectInfo>> RichMediaDraft { get; set; } = new();
    public HashSet<int> RichMediaModifiedPages { get; set; } = new();
    public double RichMediaZoom { get; set; } = 0.9;
    /// <summary>当前活动标签在富媒体编辑器中的实时脏状态（尚未切离标签快照前即同步到标题与保存按钮）。</summary>
    public bool LiveRichMediaDirty { get; set; }
    public bool HasUnappliedRichMediaDraft => LiveRichMediaDirty || RichMediaModifiedPages.Count > 0;
    /// <summary>标签级轻量文本/OCR 选择层缓存，切换标签再切回时无需重新 OCR（W-08）。</summary>
    public Dictionary<int, TextSelection.PageTextLayout> CachedTextLayouts { get; set; } = new();
    public bool HasUnappliedTextDraft => TextEditDraft.Values.Any(list => list.Any(b => b.IsModified));

    public int CurrentPageIndex
    {
        get => _currentPageIndex;
        set { if (_currentPageIndex != value) { _currentPageIndex = value; OnPropertyChanged(); } }
    }

    public double Zoom
    {
        get => _zoom;
        set { if (Math.Abs(_zoom - value) > 0.0001) { _zoom = value; OnPropertyChanged(); } }
    }

    public bool IsOrganizerMode
    {
        get => _isOrganizerMode;
        set { if (_isOrganizerMode != value) { _isOrganizerMode = value; OnPropertyChanged(); OnPropertyChanged(nameof(IsReaderMode)); } }
    }

    public bool IsTextEditMode
    {
        get => _isTextEditMode;
        set { if (_isTextEditMode != value) { _isTextEditMode = value; OnPropertyChanged(); OnPropertyChanged(nameof(IsReaderMode)); } }
    }

    public bool IsRichMediaMode
    {
        get => _isRichMediaMode;
        set { if (_isRichMediaMode != value) { _isRichMediaMode = value; OnPropertyChanged(); OnPropertyChanged(nameof(IsReaderMode)); } }
    }

    public bool IsReaderMode => !_isOrganizerMode && !_isTextEditMode && !_isRichMediaMode;

    public bool IsHandPanMode
    {
        get => _isHandPanMode;
        set { if (_isHandPanMode != value) { _isHandPanMode = value; OnPropertyChanged(); } }
    }

    public bool SidebarVisible
    {
        get => _sidebarVisible;
        set { if (_sidebarVisible != value) { _sidebarVisible = value; OnPropertyChanged(); } }
    }

    public int? SelectionAnchor
    {
        get => _selectionAnchor;
        set { if (_selectionAnchor != value) { _selectionAnchor = value; OnPropertyChanged(); } }
    }

    public string SearchText
    {
        get => _searchText;
        set { if (_searchText != value) { _searchText = value; OnPropertyChanged(); } }
    }

    public IReadOnlyList<SearchHit> SearchHits
    {
        get => _searchHits;
        set { if (!ReferenceEquals(_searchHits, value)) { _searchHits = value; OnPropertyChanged(); } }
    }

    public int CurrentHitIndex
    {
        get => _currentHitIndex;
        set { if (_currentHitIndex != value) { _currentHitIndex = value; OnPropertyChanged(); } }
    }

    public double ReaderVerticalOffset
    {
        get => _readerVerticalOffset;
        set => _readerVerticalOffset = value;
    }

    public double ReaderHorizontalOffset
    {
        get => _readerHorizontalOffset;
        set => _readerHorizontalOffset = value;
    }

    /// <summary>所属窗口模型（由 WorkspaceViewModel 维护）。</summary>
    public WorkspaceViewModel? Owner { get; internal set; }

    public string Title => string.IsNullOrWhiteSpace(Session.DisplayFileName) ? "未命名" : Session.DisplayFileName;
    public bool IsDirty => Session.HasUnsavedChanges || HasUnappliedTextDraft || HasUnappliedRichMediaDraft;
    public bool HasDocument => Session.HasDocument;

    /// <summary>文档状态变化后由 MainWindow 调用，通知标题/脏标记/关闭按钮刷新。</summary>
    public void NotifyStateChanged()
    {
        OnPropertyChanged(nameof(Title));
        OnPropertyChanged(nameof(IsDirty));
        OnPropertyChanged(nameof(HasDocument));
    }

    /// <summary>关闭标签/退出时清理该标签的临时目录与拖出提取目录（不触碰正在迁移的会话）。</summary>
    public void Dispose()
    {
        try { Session.Dispose(); } catch { }
        foreach (var dir in DragExtractTempDirs)
        {
            try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); } catch { }
        }
        DragExtractTempDirs.Clear();
        TextEditDraft.Clear();
        RichMediaDraft.Clear();
        RichMediaModifiedPages.Clear();
        LiveRichMediaDirty = false;
        CachedTextLayouts.Clear();
        SelectedPages.Clear();
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

/// <summary>#30 窗口/工作区标签集合模型：支持打开、切换、重排、关闭确认与 detach/attach（不重建会话）。</summary>
public sealed class WorkspaceViewModel : INotifyPropertyChanged
{
    public ObservableCollection<DocumentTab> Tabs { get; } = new();

    private DocumentTab? _activeTab;
    public DocumentTab? ActiveTab
    {
        get => _activeTab;
        set
        {
            if (ReferenceEquals(_activeTab, value)) return;
            _activeTab = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(HasActiveDocument));
        }
    }

    public bool HasActiveDocument => ActiveTab?.HasDocument == true;

    /// <summary>添加标签并（可选）激活。</summary>
    public DocumentTab Add(DocumentTab tab, bool activate = true)
    {
        tab.Owner = this;
        Tabs.Add(tab);
        if (activate) ActiveTab = tab;
        return tab;
    }

    /// <summary>移除标签（不 Dispose；调用方负责确认与清理）。返回被移除标签在列表中的索引。</summary>
    public int Remove(DocumentTab tab, bool keepNeighbourActive = true)
    {
        var idx = Tabs.IndexOf(tab);
        if (idx < 0) return -1;
        var wasActive = ReferenceEquals(ActiveTab, tab);
        Tabs.RemoveAt(idx);
        tab.Owner = null;
        if (wasActive)
        {
            if (Tabs.Count == 0) ActiveTab = null;
            else ActiveTab = Tabs[Math.Min(idx, Tabs.Count - 1)];
        }
        _ = keepNeighbourActive;
        return idx;
    }

    /// <summary>同窗口标签重排。</summary>
    public bool Move(int oldIndex, int newIndex)
    {
        if (oldIndex < 0 || oldIndex >= Tabs.Count) return false;
        newIndex = Math.Clamp(newIndex, 0, Tabs.Count - 1);
        if (oldIndex == newIndex) return false;
        Tabs.Move(oldIndex, newIndex);
        return true;
    }

    public bool MoveTab(Guid tabId, int newIndex)
    {
        var idx = IndexOf(tabId);
        return idx >= 0 && Move(idx, newIndex);
    }

    public int IndexOf(Guid tabId)
    {
        for (var i = 0; i < Tabs.Count; i++)
        {
            if (Tabs[i].Id == tabId) return i;
        }
        return -1;
    }

    public DocumentTab? Find(Guid tabId)
    {
        var i = IndexOf(tabId);
        return i >= 0 ? Tabs[i] : null;
    }

    public void SelectNext()
    {
        if (Tabs.Count < 2 || ActiveTab is null) return;
        var idx = Tabs.IndexOf(ActiveTab);
        if (idx < 0) { ActiveTab = Tabs[0]; return; }
        ActiveTab = Tabs[(idx + 1) % Tabs.Count];
    }

    public void SelectPrevious()
    {
        if (Tabs.Count < 2 || ActiveTab is null) return;
        var idx = Tabs.IndexOf(ActiveTab);
        if (idx < 0) { ActiveTab = Tabs[^1]; return; }
        ActiveTab = Tabs[(idx - 1 + Tabs.Count) % Tabs.Count];
    }

    /// <summary>
    /// 从本窗口 detach 一个标签（用于拖出为独立窗口）。保留同一个 DocumentTab / Session 对象，不 Dispose。
    /// 若本窗口不是主窗口且只剩这一个标签，则拒绝 detach（避免立刻又建一个相同窗口）。
    /// </summary>
    public DocumentTab? DetachTab(Guid tabId, bool allowLastTab = false)
    {
        var tab = Find(tabId);
        if (tab is null) return null;
        if (Tabs.Count <= 1 && !allowLastTab) return null;
        Remove(tab);
        return tab;
    }

    /// <summary>把标签 attach 到本窗口（跨窗口合并或拖回）。</summary>
    public void AttachTab(DocumentTab tab, int? index = null)
    {
        tab.Owner = this;
        if (index is int i && i >= 0 && i <= Tabs.Count) Tabs.Insert(i, tab);
        else Tabs.Add(tab);
        ActiveTab = tab;
    }

    /// <summary>查找包含指定标签的窗口（静态工具，供多窗口迁移使用）。</summary>
    public static WorkspaceViewModel? FindOwner(WorkspaceViewModel[] windows, DocumentTab tab)
        => windows.FirstOrDefault(w => w.Tabs.Contains(tab));

    /// <summary>关闭标签前确认：confirm 返回 false 时保留标签并返回 false。</summary>
    public bool CloseTab(DocumentTab tab, Func<DocumentTab, bool> confirm, Action<DocumentTab>? dispose = null)
    {
        if (!Tabs.Contains(tab)) return false;
        if (!confirm(tab)) return false;
        Remove(tab);
        dispose?.Invoke(tab);
        return true;
    }

    /// <summary>关闭窗口前逐个确认全部标签；任一取消则中止且不删除任何标签。</summary>
    public bool CloseAll(Func<DocumentTab, bool> confirm, Action<DocumentTab>? dispose = null)
    {
        var snapshot = Tabs.ToList();
        foreach (var tab in snapshot)
        {
            if (!confirm(tab)) return false;
        }
        foreach (var tab in snapshot)
        {
            Remove(tab);
            dispose?.Invoke(tab);
        }
        ActiveTab = null;
        return true;
    }


    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

