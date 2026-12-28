// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using GerbeePDF.Core;

namespace GerbeePDF.Desktop;

/// <summary>#30 多窗口协调器：登记所有 <see cref="MainWindow"/>，供拖出/合并/外部参数路由。</summary>
public sealed class WorkspaceWindowRegistry
{
    public static WorkspaceWindowRegistry Shared { get; } = new();

    private readonly List<MainWindow> _windows = new();
    public IReadOnlyList<MainWindow> Windows => _windows;
    public MainWindow? LastActive { get; set; }

    public void Register(MainWindow window)
    {
        if (!_windows.Contains(window)) _windows.Add(window);
        LastActive = window;
    }

    public void Unregister(MainWindow window)
    {
        _windows.Remove(window);
        if (ReferenceEquals(LastActive, window))
            LastActive = _windows.LastOrDefault();
    }

    /// <summary>找到持有该标签的窗口。</summary>
    public MainWindow? FindWindowHosting(DocumentTab tab)
    {
        foreach (var w in _windows)
        {
            if (w.Workspace.Tabs.Contains(tab)) return w;
        }
        return null;
    }

    public MainWindow? FindWindowWithTab(Guid tabId)
    {
        foreach (var w in _windows)
        {
            if (w.Workspace.Find(tabId) is not null) return w;
        }
        return null;
    }

    /// <summary>活动窗口（最后激活的存活窗口）。</summary>
    public MainWindow? ActiveWindow
    {
        get
        {
            if (LastActive is { IsLoaded: true }) return LastActive;
            return _windows.LastOrDefault(w => w.IsLoaded);
        }
    }
}
