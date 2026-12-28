// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// #30 多文档标签页：纯模型/状态隔离测试（DocumentTab / WorkspaceViewModel / DocumentSessionManager）。
/// </summary>
public sealed class MultiTabWorkspaceTests : IDisposable
{
    private readonly string _workDir;

    public MultiTabWorkspaceTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"gerbee-multitab-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    private string CreatePdf(string name, int pages = 2)
    {
        var pdf = Path.Combine(_workDir, name + ".pdf");
        PdfEngineFacade.CreateBlankPdf(pdf, pages, name);
        return pdf;
    }

    private static DocumentTab OpenTab(string pdf, bool sourceWasEncrypted = false)
    {
        var tab = new DocumentTab();
        tab.Session.OpenDocument(pdf, null, sourceWasEncrypted, Path.GetFileName(pdf), pdf, allowDirectSave: !sourceWasEncrypted);
        return tab;
    }

    private static void MakeDirty(DocumentTab tab)
    {
        // 通过一次真实会话快照提交把标签标记为未保存
        var tmp = tab.Session.AllocateTempOutputPath("dirty");
        File.Copy(tab.Session.ActiveWorkingPath!, tmp, overwrite: true);
        tab.Session.CommitEditSnapshot(tmp, "测试编辑");
    }

    // MARK: 打开多份不互相覆盖

    [Fact]
    public void OpeningMultipleFilesCreatesSeparateTabsAndKeepsEachSession()
    {
        var a = CreatePdf("alpha", 3);
        var b = CreatePdf("beta", 5);
        var ws = new WorkspaceViewModel();

        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));

        Assert.Equal(2, ws.Tabs.Count);
        Assert.Same(tabB, ws.ActiveTab);
        Assert.Equal(3, PdfRenderService.GetPageCount(tabA.Session.ActiveWorkingPath!, null));
        Assert.Equal(5, PdfRenderService.GetPageCount(tabB.Session.ActiveWorkingPath!, null));
        Assert.NotSame(tabA.Session, tabB.Session);
        Assert.NotEqual(tabA.Id, tabB.Id);
        Assert.Equal("alpha.pdf", tabA.Title);
        Assert.Equal("beta.pdf", tabB.Title);
    }

    [Fact]
    public void EachTabKeepsOwnPageZoomSelectionAndSearchState()
    {
        var a = CreatePdf("a");
        var b = CreatePdf("b");
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));

        tabA.CurrentPageIndex = 2;
        tabA.Zoom = 2.5;
        tabA.SelectedPages.Add(1);
        tabA.SelectedPages.Add(2);
        tabA.SearchText = "alpha";
        tabA.SearchHits = new[] { new SearchHit(0, 0, 5, "alpha", "alpha snippet", new List<PdfRectPt>(), 0) };
        tabA.IsOrganizerMode = true;

        tabB.CurrentPageIndex = 4;
        tabB.Zoom = 0.75;
        tabB.SelectedPages.Add(5);
        tabB.SearchText = "beta";
        tabB.IsTextEditMode = true;

        // 切回 A：A 的状态保持不变且未被 B 污染
        ws.ActiveTab = tabA;
        Assert.Equal(2, ws.ActiveTab!.CurrentPageIndex);
        Assert.Equal(2.5, ws.ActiveTab.Zoom, 4);
        Assert.Equal(new[] { 1, 2 }, ws.ActiveTab.SelectedPages.OrderBy(i => i).ToArray());
        Assert.Equal("alpha", ws.ActiveTab.SearchText);
        Assert.Single(tabA.SearchHits);
        Assert.True(ws.ActiveTab.IsOrganizerMode);
        Assert.False(ws.ActiveTab.IsTextEditMode);

        // 切回 B：B 的状态保持不变
        ws.ActiveTab = tabB;
        Assert.Equal(4, ws.ActiveTab!.CurrentPageIndex);
        Assert.Equal(0.75, ws.ActiveTab.Zoom, 4);
        Assert.Equal(new[] { 5 }, ws.ActiveTab.SelectedPages.ToArray());
        Assert.Equal("beta", ws.ActiveTab.SearchText);
        Assert.True(ws.ActiveTab.IsTextEditMode);
        Assert.False(ws.ActiveTab.IsOrganizerMode);
    }

    [Fact]
    public void DirtyStateIsIndependentPerTab()
    {
        var a = CreatePdf("dirty-a");
        var b = CreatePdf("dirty-b");
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));

        MakeDirty(tabA);

        Assert.True(tabA.IsDirty);
        Assert.False(tabB.IsDirty);
        Assert.True(tabA.Session.CanUndo);
        Assert.False(tabB.Session.CanUndo);
    }

    // MARK: 撤销栈按标签隔离

    [Fact]
    public void UndoStacksAreIsolatedBetweenTabs()
    {
        var a = CreatePdf("undo-a", 2);
        var b = CreatePdf("undo-b", 4);
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));

        MakeDirty(tabA);
        MakeDirty(tabA);
        MakeDirty(tabB);

        Assert.True(tabA.Session.CanUndo);
        Assert.True(tabB.Session.CanUndo);
        tabA.Session.Undo();
        Assert.True(tabA.Session.CanRedo);
        Assert.False(tabB.Session.CanRedo);
        Assert.Equal(4, PdfRenderService.GetPageCount(tabB.Session.ActiveWorkingPath!, null));
    }

    // MARK: 关闭标签确认

    [Fact]
    public void CloseTabCancelKeepsTabAndDisposeRunsOnlyWhenConfirmed()
    {
        var a = CreatePdf("close-a");
        var ws = new WorkspaceViewModel();
        var tab = ws.Add(OpenTab(a));
        MakeDirty(tab);
        var disposed = false;

        var closed = ws.CloseTab(tab, _ => false, t => disposed = true);
        Assert.False(closed);
        Assert.Single(ws.Tabs);
        Assert.False(disposed);

        closed = ws.CloseTab(tab, _ => true, t => disposed = true);
        Assert.True(closed);
        Assert.Empty(ws.Tabs);
        Assert.Null(ws.ActiveTab);
        Assert.True(disposed);
    }

    [Fact]
    public void CloseAllStopsOnFirstCancel()
    {
        var a = CreatePdf("ca");
        var b = CreatePdf("cb");
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));
        MakeDirty(tabA);
        MakeDirty(tabB);

        var closed = ws.CloseAll(tab => !ReferenceEquals(tab, tabB), null);
        Assert.False(closed);
        Assert.Equal(2, ws.Tabs.Count);

        closed = ws.CloseAll(_ => true, null);
        Assert.True(closed);
        Assert.Empty(ws.Tabs);
    }

    // MARK: 重排 / 切换

    [Fact]
    public void MoveAndCycleThroughTabs()
    {
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(CreatePdf("r1")));
        var tabB = ws.Add(OpenTab(CreatePdf("r2")));
        var tabC = ws.Add(OpenTab(CreatePdf("r3")));
        ws.ActiveTab = tabC;

        Assert.True(ws.MoveTab(tabC.Id, 0));
        Assert.Equal(new[] { tabC.Id, tabA.Id, tabB.Id }, ws.Tabs.Select(t => t.Id).ToArray());

        ws.ActiveTab = tabC;
        ws.SelectNext();
        Assert.Same(tabA, ws.ActiveTab);
        ws.SelectPrevious();
        Assert.Same(tabC, ws.ActiveTab);
        ws.SelectPrevious();
        Assert.Same(tabB, ws.ActiveTab);
    }

    // MARK: detach / attach 不丢状态（同一 Session 对象）

    [Fact]
    public void DetachAndAttachPreservesSessionUndoPasswordAndSaveTarget()
    {
        var a = CreatePdf("detach-a", 2);
        var b = CreatePdf("detach-b", 3);
        var source = new WorkspaceViewModel();
        var tabA = source.Add(OpenTab(a));
        var tabB = source.Add(OpenTab(b));
        tabB.CurrentPageIndex = 2;
        tabB.Zoom = 1.75;
        MakeDirty(tabB);

        var sessionBefore = tabB.Session;
        var detached = source.DetachTab(tabB.Id, allowLastTab: false);
        Assert.Same(tabB, detached);
        Assert.Single(source.Tabs);
        Assert.Same(tabA, source.ActiveTab);

        // 新独立窗口接管同一个 DocumentTab / Session（不重建、不 Dispose）
        var target = new WorkspaceViewModel();
        target.AttachTab(detached!);
        Assert.Single(target.Tabs);
        Assert.Same(tabB, target.ActiveTab);
        Assert.Same(sessionBefore, target.ActiveTab!.Session);
        Assert.Equal(2, target.ActiveTab.CurrentPageIndex);
        Assert.Equal(1.75, target.ActiveTab.Zoom, 4);
        Assert.True(target.ActiveTab.IsDirty);
        Assert.True(target.ActiveTab.Session.CanUndo);
        Assert.Equal(b, target.ActiveTab.Session.SaveTargetPath);
        Assert.Equal(3, PdfRenderService.GetPageCount(target.ActiveTab.Session.ActiveWorkingPath!, null));

        // 拖回/合并：同一个对象迁回主窗口
        var moved = target.DetachTab(tabB.Id, allowLastTab: true);
        source.AttachTab(moved!, 0);
        Assert.Same(tabB, source.Tabs[0]);
        Assert.Same(sessionBefore, source.Tabs[0].Session);
        Assert.True(source.Tabs[0].IsDirty);
        Assert.Equal(2, source.Tabs[0].CurrentPageIndex);
    }

    [Fact]
    public void DetachRejectsLastTabWhenNotAllowed()
    {
        var ws = new WorkspaceViewModel();
        var tab = ws.Add(OpenTab(CreatePdf("solo")));
        Assert.Null(ws.DetachTab(tab.Id, allowLastTab: false));
        Assert.Single(ws.Tabs);
        Assert.Same(tab, ws.DetachTab(tab.Id, allowLastTab: true));
        Assert.Empty(ws.Tabs);
    }

    [Fact]
    public void TemporarySessionDirectoryIsUniquePerTabAndCleanedOnDispose()
    {
        var a = CreatePdf("tmp-a");
        var b = CreatePdf("tmp-b");
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(a));
        var tabB = ws.Add(OpenTab(b));

        var pathA = Path.GetDirectoryName(tabA.Session.ActiveWorkingPath)!;
        var pathB = Path.GetDirectoryName(tabB.Session.ActiveWorkingPath)!;
        Assert.NotEqual(pathA, pathB);
        Assert.True(Directory.Exists(pathA));
        Assert.True(Directory.Exists(pathB));

        tabA.Dispose();
        Assert.False(Directory.Exists(pathA));
        Assert.True(Directory.Exists(pathB));
        tabB.Dispose();
        Assert.False(Directory.Exists(pathB));
    }

    // MARK: 拖出提取临时目录按标签清理

    [Fact]
    public void DragExtractTempDirsAreOwnedByTab()
    {
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(CreatePdf("drag-a")));
        var tabB = ws.Add(OpenTab(CreatePdf("drag-b")));
        var dirA = Path.Combine(_workDir, "extract-a");
        var dirB = Path.Combine(_workDir, "extract-b");
        Directory.CreateDirectory(dirA);
        Directory.CreateDirectory(dirB);
        tabA.DragExtractTempDirs.Add(dirA);
        tabB.DragExtractTempDirs.Add(dirB);

        tabA.Dispose();
        Assert.False(Directory.Exists(dirA));
        Assert.True(Directory.Exists(dirB));
        tabB.Dispose();
        Assert.False(Directory.Exists(dirB));
    }

    // MARK: 文字编辑草稿按标签保存

    [Fact]
    public void TextEditDraftIsKeptPerTab()
    {
        var ws = new WorkspaceViewModel();
        var tabA = ws.Add(OpenTab(CreatePdf("text-a")));
        var tabB = ws.Add(OpenTab(CreatePdf("text-b")));
        tabA.TextEditDraft[0] = new List<EditableTextBlock>();
        tabA.TextEditorZoom = 2.0;
        tabA.RemoveUnderlyingTextDraft = true;

        Assert.True(tabA.TextEditDraft.ContainsKey(0));
        Assert.Empty(tabB.TextEditDraft);
        Assert.Equal(1.25, tabB.TextEditorZoom, 4);
        Assert.False(tabB.RemoveUnderlyingTextDraft);
    }
}
