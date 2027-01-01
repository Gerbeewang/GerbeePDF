// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Security.Cryptography;
using System.Windows.Media;
using System.Windows.Media.Imaging;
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

    // MARK: 合并结果未保存生命周期

    private string CreateImage(string name, int frames = 1)
    {
        var path = Path.Combine(_workDir, name);
        BitmapEncoder encoder = frames > 1 ? new TiffBitmapEncoder() : new PngBitmapEncoder();
        for (var frame = 0; frame < frames; frame++)
        {
            const int width = 64;
            const int height = 80;
            var pixels = new byte[width * height * 4];
            for (var i = 0; i < pixels.Length; i += 4)
            {
                pixels[i] = (byte)(60 + frame * 30);
                pixels[i + 1] = 100;
                pixels[i + 2] = 180;
                pixels[i + 3] = 255;
            }
            var bitmap = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgra32, null, pixels, width * 4);
            encoder.Frames.Add(BitmapFrame.Create(bitmap));
        }
        using (var stream = File.Create(path)) encoder.Save(stream);
        return path;
    }

    private static string Digest(string path) => Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path)));

    private string[] SourceFiles() => Directory.GetFiles(_workDir).OrderBy(p => p, StringComparer.Ordinal).ToArray();

    private static DocumentTab MergeTab(IReadOnlyList<string> inputs, string name, string anchor)
    {
        var tab = new DocumentTab();
        try
        {
            tab.Session.OpenGeneratedDocument(output => PdfDocumentOperations.Merge(inputs, output), name, anchor);
            return tab;
        }
        catch
        {
            tab.Dispose();
            throw;
        }
    }

    [Fact]
    public void MergingPdfImageAndMultipageTiffCreatesOnlyDirtyTemporaryResults()
    {
        var first = CreatePdf("来源", 2);
        var second = CreatePdf("追加", 3);
        var image = CreateImage("图片.png");
        var tiff = CreateImage("多页.tiff", 3);
        var originalFiles = SourceFiles();
        var originalDigests = new[] { first, second, image, tiff }.Select(Digest).ToArray();
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (inputs, pages) in new[]
        {
            (new[] { first, second }, 5),
            (new[] { first, image }, 3),
            (new[] { first, tiff }, 5)
        })
        {
            using var tab = MergeTab(inputs, "来源-合并.pdf", first);
            Assert.True(tab.IsDirty);
            Assert.Null(tab.Session.SaveTargetPath);
            Assert.False(tab.Session.CanUndo);
            Assert.Equal("来源-合并.pdf", tab.Title);
            Assert.Equal(first, tab.Session.OutputAnchorPath);
            Assert.Equal(pages, PdfRenderService.GetPageCount(tab.Session.ActiveWorkingPath!));
            var resultDirectory = Path.GetDirectoryName(tab.Session.ActiveWorkingPath!)!;
            Assert.NotEqual(_workDir, resultDirectory);
            Assert.True(paths.Add(resultDirectory));
            Assert.Equal(originalFiles, SourceFiles());
        }
        Assert.Equal(originalDigests, new[] { first, second, image, tiff }.Select(Digest).ToArray());
    }

    [Fact]
    public void CurrentWorkingPathIsMergedFirstAndResultSurvivesClosingParentAndSibling()
    {
        var source = CreatePdf("原稿", 2);
        var second = CreatePdf("追加", 1);
        var sourceDigest = Digest(source);
        var workspace = new WorkspaceViewModel();
        using var parent = workspace.Add(OpenTab(source));
        var edited = parent.Session.AllocateTempOutputPath("current");
        PdfDocumentOperations.Merge([parent.Session.ActiveWorkingPath!, second], edited);
        parent.Session.CommitEditSnapshot(edited, "测试编辑");
        var current = parent.Session.ActiveWorkingPath!;
        var initialFiles = SourceFiles();
        using var result = workspace.Add(MergeTab([current, second], "原稿-合并.pdf", parent.Session.OutputAnchorPath!));
        using var sibling = workspace.Add(MergeTab([current, second], "原稿-合并.pdf", parent.Session.OutputAnchorPath!));
        var resultPath = result.Session.ActiveWorkingPath!;
        var siblingPath = sibling.Session.ActiveWorkingPath!;
        Assert.Equal(4, PdfRenderService.GetPageCount(resultPath));
        Assert.Equal(source, result.Session.OutputAnchorPath);
        Assert.Equal(initialFiles, SourceFiles());
        Assert.True(workspace.CloseTab(parent, _ => true, t => t.Dispose()));
        Assert.False(File.Exists(current));
        Assert.True(File.Exists(resultPath));
        Assert.True(File.Exists(siblingPath));
        Assert.False(workspace.CloseTab(result, _ => false, t => t.Dispose()));
        Assert.True(result.IsDirty);
        Assert.True(File.Exists(resultPath));
        Assert.True(workspace.CloseTab(result, _ => true, t => t.Dispose()));
        Assert.False(Directory.Exists(Path.GetDirectoryName(resultPath)));
        Assert.True(File.Exists(siblingPath));
        Assert.True(workspace.CloseTab(sibling, _ => true, t => t.Dispose()));
        Assert.False(Directory.Exists(Path.GetDirectoryName(siblingPath)));
        Assert.Equal(sourceDigest, Digest(source));
    }

    [Fact]
    public void GeneratedSaveAndSaveAsCancelKeepDirtyAndClosingSaveCancelKeepsTab()
    {
        var first = CreatePdf("保存来源", 1);
        var second = CreatePdf("保存追加", 1);
        var originalFiles = SourceFiles();
        var workspace = new WorkspaceViewModel();
        using var tab = workspace.Add(MergeTab([first, second], "保存来源-合并.pdf", first));
        var working = tab.Session.ActiveWorkingPath!;
        var pickerCount = 0;
        string? CancelPicker() { pickerCount++; return null; }
        Assert.False(tab.Session.TrySave(saveAs: false, CancelPicker));
        Assert.False(tab.Session.TrySave(saveAs: true, CancelPicker));
        Assert.Equal(2, pickerCount);
        Assert.True(tab.IsDirty);
        Assert.Null(tab.Session.SaveTargetPath);
        Assert.Equal(working, tab.Session.ActiveWorkingPath);
        Assert.Equal(originalFiles, SourceFiles());
        Assert.False(workspace.CloseTab(tab, t => t.Session.TrySave(saveAs: false, CancelPicker), t => t.Dispose()));
        Assert.Equal(3, pickerCount);
        Assert.Single(workspace.Tabs);
        Assert.True(File.Exists(working));
        var destination = Path.Combine(_workDir, "用户保存.pdf");
        Assert.True(workspace.CloseTab(tab,
            t => t.Session.TrySave(saveAs: false, () => destination), t => t.Dispose()));
        Assert.Empty(workspace.Tabs);
        Assert.True(File.Exists(destination));
        Assert.Equal(2, PdfRenderService.GetPageCount(destination));
        Assert.False(Directory.Exists(Path.GetDirectoryName(working)));
    }

    [Fact]
    public void GeneratedUnsavedBaselineRemainsDirtyAfterUndoAndSavedTargetIsIndependent()
    {
        var first = CreatePdf("基线", 1);
        var second = CreatePdf("基线追加", 1);
        using var tab = MergeTab([first, second], "基线-合并.pdf", first);
        MakeDirty(tab);
        Assert.NotNull(tab.Session.Undo());
        Assert.True(tab.IsDirty, "尚未保存过的新文档撤销回第 0 步也不能变成 clean");
        var destination = Path.Combine(_workDir, "已保存.pdf");
        Assert.True(tab.Session.TrySave(saveAs: false, () => destination));
        Assert.False(tab.IsDirty);
        Assert.Equal(destination, tab.Session.SaveTargetPath);
        Assert.Equal(destination, tab.Session.OutputAnchorPath);
        Assert.False(tab.Session.TrySave(saveAs: true, () => null));
        Assert.False(tab.IsDirty);
        Assert.Equal(destination, tab.Session.SaveTargetPath);
        MakeDirty(tab);
        Assert.True(tab.Session.TrySave(saveAs: false, () => throw new InvalidOperationException("已有保存目标不应再弹框")));
        Assert.False(tab.IsDirty);
    }

    [Fact]
    public void GeneratedFailureCleansStagingPreservesOriginalSessionAndExistingDestination()
    {
        var source = CreatePdf("失败保留", 1);
        var destination = CreatePdf("已有正式结果", 2);
        var destinationDigest = Digest(destination);
        using var tab = OpenTab(source);
        var originalWorking = tab.Session.ActiveWorkingPath!;
        string? stagingDirectory = null;
        Assert.Throws<InvalidOperationException>(() => tab.Session.OpenGeneratedDocument(output =>
        {
            stagingDirectory = Path.GetDirectoryName(output);
            File.Copy(source, output);
            throw new InvalidOperationException("模拟失败");
        }, "失败结果.pdf", source));
        Assert.NotNull(stagingDirectory);
        Assert.False(Directory.Exists(stagingDirectory));
        Assert.Equal(originalWorking, tab.Session.ActiveWorkingPath);
        Assert.True(File.Exists(originalWorking));
        Assert.False(tab.IsDirty);
        Assert.Equal(destinationDigest, Digest(destination));

        string? incompleteDirectory = null;
        Assert.Throws<FileNotFoundException>(() => tab.Session.OpenGeneratedDocument(output =>
        {
            incompleteDirectory = Path.GetDirectoryName(output);
        }, "缺失结果.pdf", source));
        Assert.False(Directory.Exists(incompleteDirectory));
        Assert.Equal(originalWorking, tab.Session.ActiveWorkingPath);
    }

    [Fact]
    public void ExplicitMergeSaveFailureKeepsAdoptedDirtyResultUntilUserDecides()
    {
        var source = CreatePdf("保存失败来源", 1);
        var extra = CreatePdf("保存失败追加", 1);
        var sourceDigest = Digest(source);
        var extraDigest = Digest(extra);
        var workspace = new WorkspaceViewModel();
        using var parent = workspace.Add(OpenTab(source));
        using var result = workspace.Add(MergeTab([parent.Session.ActiveWorkingPath!, extra], "合并结果.pdf", source));
        var working = result.Session.ActiveWorkingPath!;
        // 已存在的目录不能被 PDF 文件替换；模拟显式保存目标写入失败。
        var invalidDestination = Path.Combine(_workDir, "不可覆盖的目录.pdf");
        Directory.CreateDirectory(invalidDestination);
        var saveError = Record.Exception(() => result.Session.SaveToPath(invalidDestination));
        Assert.True(saveError is IOException or UnauthorizedAccessException, $"应明确报告保存失败，实际为：{saveError}");
        Assert.Same(workspace, result.Owner);
        Assert.True(result.IsDirty);
        Assert.Null(result.Session.SaveTargetPath);
        Assert.True(File.Exists(working));
        Assert.Equal(2, PdfRenderService.GetPageCount(working));
        Assert.True(workspace.CloseTab(parent, _ => true, t => t.Dispose()));
        Assert.True(File.Exists(working));
        Assert.False(workspace.CloseTab(result, _ => false, t => t.Dispose()));
        Assert.True(File.Exists(working));
        var retryDestination = Path.Combine(_workDir, "重试保存.pdf");
        Assert.True(result.Session.TrySave(saveAs: false, () => retryDestination));
        Assert.False(result.IsDirty);
        Assert.Equal(2, PdfRenderService.GetPageCount(retryDestination));
        Assert.Equal(sourceDigest, Digest(source));
        Assert.Equal(extraDigest, Digest(extra));
    }

    // UI 保护不能从 Core 模型测试直接执行：下列回归只核对生产入口连接与保护边界，非 WPF 交互测试。
    private static string ReadMainWindowSource()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Combine(dir.FullName, "src", "GerbeePDF.Desktop", "MainWindow.xaml.cs");
            if (File.Exists(candidate)) return File.ReadAllText(candidate);
        }
        throw new FileNotFoundException("源码集成边界回归需在 Windows 源码目录内运行。");
    }

    private static string SourceSection(string source, string start, string end)
    {
        var from = source.IndexOf(start, StringComparison.Ordinal);
        Assert.True(from >= 0, $"缺少源码入口：{start}");
        var to = source.IndexOf(end, from + start.Length, StringComparison.Ordinal);
        Assert.True(to > from, $"缺少源码边界：{end}");
        return source[from..to];
    }

    [Fact]
    public void MergeUiSourceKeepsLifecycleGuardThroughDialogResultAdoptionSaveAndFailure()
    {
        var source = ReadMainWindowSource();
        Assert.Contains("private bool HasPendingWindowTask => _isBusy || _mergeInProgress;", source);
        var merge = SourceSection(source, "private async void ShowMergeWithInitialFiles(", "private void OnSplitClick(");
        Assert.Contains("if (_isClosing || _isConfirmingClose) return;", merge);
        Assert.True(merge.IndexOf("if (HasPendingWindowTask)", StringComparison.Ordinal)
            < merge.IndexOf("_mergeInProgress = true;", StringComparison.Ordinal));
        Assert.True(merge.IndexOf("_mergeInProgress = true;", StringComparison.Ordinal)
            < merge.IndexOf("CoreToolDialogs.ShowMergeDialog(", StringComparison.Ordinal));
        Assert.Contains("var sourceSession = _session;", merge);
        Assert.Contains("var pw = sourceSession.CurrentPassword;", merge);
        Assert.Contains("sourceSession.OutputAnchorPath, sourceSession.DisplayFileName", merge);
        Assert.Contains("await RunBusyTaskAsync(", merge);
        Assert.Contains("resultTab.Session.OpenGeneratedDocument(", merge);
        var adopted = merge.IndexOf("AddPreparedDocumentTab(tab);", StringComparison.Ordinal);
        var saved = merge.IndexOf("tab.Session.SaveToPath(choice.OutputPath);", StringComparison.Ordinal);
        var cleanup = merge.IndexOf("finally", StringComparison.Ordinal);
        var released = merge.IndexOf("_mergeInProgress = false;", StringComparison.Ordinal);
        Assert.True(adopted >= 0 && saved > adopted && cleanup > saved && released > cleanup);
        Assert.Contains("if (resultTab.Owner is null) resultTab.Dispose();", merge);
        Assert.Equal(1, merge.Split("_mergeInProgress = false;", StringSplitOptions.None).Length - 1);
        // 错误提示在 await 的被调方法内完成；外层 finally 才能释放合并保护。
        var runner = SourceSection(source, "private async Task RunBusyTaskCoreAsync<", "private void SetStatus(string msg)");
        Assert.Contains("onSuccess(result);", runner);
        Assert.Contains("MessageBox.Show(this, ex.Message,", runner);
    }

    [Fact]
    public void MergeUiSourceChecksBothDragWindowsAndRechecksCloseAfterModalConfirmation()
    {
        var source = ReadMainWindowSource();
        Assert.Contains("private bool CanMoveTabs => !HasPendingWindowTask && !_isClosing && !_isConfirmingClose;", source);
        var drag = SourceSection(source, "private void StartTabDragSession(", "protected override void OnSourceInitialized(");
        Assert.Contains("if (!CanMoveTabs || !Workspace.Tabs.Contains(tab)) return;", drag);
        Assert.Contains("if (!CanMoveTabs || data.GetData(TabDragFormat)", drag);
        Assert.Contains("sourceWindow is not null && sourceWindow.CanMoveTabs", drag);
        Assert.Contains("if (!CanMoveTabs || !sourceWindow.CanMoveTabs || !sourceWindow.Workspace.Tabs.Contains(tab)) return;", drag);
        Assert.Contains("effect == DragDropEffects.None && CanMoveTabs", drag);
        Assert.Contains("w.IsVisible && !w.CanMoveTabs", drag);
        Assert.Contains("e.Effects = CanAcceptTabDrag(e.Data) ? DragDropEffects.Move : DragDropEffects.None;", drag);
        Assert.Contains("if (!CanAcceptTabDrag(e.Data))", drag);
        var drop = SourceSection(source, "private void OnWindowDrop(", "private enum AppStatusKind");
        Assert.Contains("if (!CanAcceptTabDrag(e.Data))", drop);
        var dragOver = SourceSection(source, "private void OnWindowDragOver(", "private void OnWindowDragLeave(");
        Assert.Contains("e.Effects = CanAcceptTabDrag(e.Data) ? DragDropEffects.Move : DragDropEffects.None;", dragOver);

        var closeTab = SourceSection(source, "private bool CloseTabWithConfirm(", "private void OnActiveTabChanged(");
        Assert.Contains("_isClosing || _isConfirmingClose || !Workspace.Tabs.Contains(tab)", closeTab);
        Assert.Contains("if (HasPendingWindowTask)", closeTab);
        var confirmed = closeTab.IndexOf("if (!ConfirmDiscardTab(tab)) return false;", StringComparison.Ordinal);
        var rechecked = closeTab.IndexOf("if (HasPendingWindowTask || !ReferenceEquals(tab.Owner, Workspace)", StringComparison.Ordinal);
        Assert.True(confirmed >= 0 && rechecked > confirmed);
        Assert.True(closeTab.IndexOf("Workspace.Remove(tab);", StringComparison.Ordinal) > rechecked);
        Assert.Contains("finally", closeTab);
        Assert.Contains("_isConfirmingClose = false;", closeTab);
        var closeWindow = SourceSection(source, "private void OnWindowClosing(", "private void CleanupDragTempDirs(");
        Assert.Contains("if (_isClosing || _isConfirmingClose)", closeWindow);
        Assert.Contains("if (HasPendingWindowTask)", closeWindow);
        Assert.Contains("var expectedTabs = Workspace.Tabs.ToArray();", closeWindow);
        var confirmWindow = closeWindow.IndexOf("if (!ConfirmDiscardTab(tab))", StringComparison.Ordinal);
        var recheckWindow = closeWindow.IndexOf("if (HasPendingWindowTask || !Workspace.Tabs.SequenceEqual(expectedTabs))", StringComparison.Ordinal);
        Assert.True(confirmWindow >= 0 && recheckWindow > confirmWindow);
        Assert.True(closeWindow.IndexOf("_isClosing = true;", StringComparison.Ordinal) > recheckWindow);
        Assert.Equal(2, closeWindow.Split("!Workspace.Tabs.SequenceEqual(expectedTabs)", StringSplitOptions.None).Length - 1);
        Assert.Contains("finally", closeWindow);
        Assert.Contains("_isConfirmingClose = false;", closeWindow);
    }

    [Fact]
    public void ReopeningGeneratedFileInsideSameSessionCopiesBeforeCleanup()
    {
        var source = CreatePdf("同会话", 1);
        using var tab = OpenTab(source);
        var produced = tab.Session.AllocateTempOutputPath("merge");
        File.Copy(tab.Session.ActiveWorkingPath!, produced);
        tab.Session.OpenDocument(produced, null, sourceWasEncrypted: false, displayName: "同会话-合并.pdf",
            outputAnchorPath: source, allowDirectSave: false, markUnsaved: true);
        Assert.True(tab.IsDirty);
        Assert.Null(tab.Session.SaveTargetPath);
        Assert.True(File.Exists(tab.Session.ActiveWorkingPath));
        Assert.False(File.Exists(produced));
        Assert.Equal(1, PdfRenderService.GetPageCount(tab.Session.ActiveWorkingPath!));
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
