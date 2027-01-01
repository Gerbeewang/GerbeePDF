// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.ExceptionServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using GerbeePDF.Desktop.Controls;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>使用产品 WPF 工作区和延迟提取结果，验证缩放、切页及编辑会话隔离。</summary>
public sealed class TextEditorLoadingTests : IDisposable
{
    private readonly string _workDir = Path.Combine(Path.GetTempPath(), "gerbee-editor-load-" + Guid.NewGuid().ToString("N"));

    public TextEditorLoadingTests()
    {
        Directory.CreateDirectory(_workDir);
        WindowsCjkFontResolver.EnsureRegistered();
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    [Fact]
    public void ZoomAndReturnToPage_ReuseTheInitialExtraction()
    {
        RunSta(async () =>
        {
            var path = CreatePdf("zoom.pdf", 2);
            var firstResult = new TaskCompletionSource<(List<EditableTextBlock>, ScannedPageEditInfo)>(TaskCreationOptions.RunContinuationsAsynchronously);
            int firstPageCalls = 0, secondPageCalls = 0;
            var control = new TextEditorWorkspaceControl((_, page, _) =>
            {
                if (page == 0)
                {
                    Interlocked.Increment(ref firstPageCalls);
                    return firstResult.Task.WaitAsync(TimeSpan.FromSeconds(15)).GetAwaiter().GetResult();
                }
                Interlocked.Increment(ref secondPageCalls);
                return Result("second page", page);
            });
            try
            {
                Load(control, path, 2);
                await Until(() => Volatile.Read(ref firstPageCalls) > 0);
                control.SetEditorZoom(1.1);
                control.SetEditorZoom(1.4);
                control.SetEditorZoom(1.2);
                control.NavigateToPage(1);
                await Until(() => control.SnapshotDraftBlocks().ContainsKey(1));
                Assert.Equal(1, Volatile.Read(ref firstPageCalls));
                Assert.Equal(1, Volatile.Read(ref secondPageCalls));

                // 被切走的页面先完成，返回时也必须复用完成结果，而不是再次 OCR。
                firstResult.SetResult(Result("first page"));
                await Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
                control.NavigateToPage(0);
                await Until(() => control.SnapshotDraftBlocks().ContainsKey(0) && !IsLoading(control));
                var block = Assert.Single(control.SnapshotDraftBlocks()[0]);
                block.EditedText = "draft survives zoom";
                control.SetEditorZoom(1.5);
                await Until(() => !IsLoading(control));
                Assert.Same(block, Assert.Single(control.SnapshotDraftBlocks()[0]));
                Assert.Equal("draft survives zoom", block.EditedText);
                Assert.Equal(1, Volatile.Read(ref firstPageCalls));
            }
            finally
            {
                firstResult.TrySetResult(Result("released"));
                control.ResetState();
            }
        });
    }

    [Theory]
    [InlineData("reload-same-path")]
    [InlineData("switch-document")]
    [InlineData("reset-page")]
    [InlineData("reset-state")]
    public void ReplacedExtraction_CannotOverwriteTheNewSessionOrResetPage(string action)
    {
        RunSta(async () =>
        {
            var path = CreatePdf("old.pdf");
            var newPath = action == "switch-document" ? CreatePdf("new.pdf") : path;
            var oldResult = new TaskCompletionSource<(List<EditableTextBlock>, ScannedPageEditInfo)>(TaskCreationOptions.RunContinuationsAsynchronously);
            int calls = 0, oldReturned = 0;
            var control = new TextEditorWorkspaceControl((_, _, _) =>
            {
                if (Interlocked.Increment(ref calls) != 1) return Result("new result");
                var result = oldResult.Task.WaitAsync(TimeSpan.FromSeconds(15)).GetAwaiter().GetResult();
                Interlocked.Exchange(ref oldReturned, 1);
                return result;
            });
            try
            {
                Load(control, path);
                await Until(() => Volatile.Read(ref calls) == 1);
                if (action == "reset-page")
                {
                    FindButton(control, "重置本页").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
                else
                {
                    if (action == "reset-state") control.ResetState();
                    Load(control, newPath);
                }
                await Until(() => control.SnapshotDraftBlocks().ContainsKey(0) && !IsLoading(control));
                var current = Assert.Single(control.SnapshotDraftBlocks()[0]);
                Assert.Equal("new result", current.EditedText);
                oldResult.SetResult(Result("stale result"));
                await Until(() => Volatile.Read(ref oldReturned) == 1);
                await Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
                Assert.Same(current, Assert.Single(control.SnapshotDraftBlocks()[0]));
                Assert.Equal("new result", current.EditedText);
                Assert.Equal(2, Volatile.Read(ref calls));
            }
            finally
            {
                oldResult.TrySetResult(Result("released"));
                control.ResetState();
            }
        });
    }

    private string CreatePdf(string name, int pages = 1)
    {
        var path = Path.Combine(_workDir, name);
        PdfEngineFacade.CreateBlankPdf(path, pages, "editor loading test");
        return path;
    }

    private static void Load(TextEditorWorkspaceControl control, string path, int pages = 1) =>
        control.LoadDocument(path, null, pages,
            Enumerable.Range(0, pages).Select(_ => new PageDimensionInfo(595.28, 841.89)).ToArray(), 0);

    private static (List<EditableTextBlock>, ScannedPageEditInfo) Result(string text, int page = 0)
    {
        var bounds = new PdfRectPt(40, 60, 180, 20);
        return ([new EditableTextBlock
        {
            PageIndex = page, OriginalText = text, EditedText = text,
            OriginalBoundsDisplay = bounds, EditedBoundsDisplay = bounds,
            OriginalPdfFontName = "Arial", SelectedFamilyName = "Arial",
            FontMatch = WindowsFontMatcher.Match("Arial", null, text),
            OriginalFontSize = 14, FontSize = 14
        }], ScannedPageEditInfo.None);
    }

    private static bool IsLoading(TextEditorWorkspaceControl control) =>
        ((FrameworkElement)control.FindName("LoadingBadge")).Visibility == Visibility.Visible;

    private static Button FindButton(DependencyObject parent, string text)
    {
        foreach (var child in LogicalTreeHelper.GetChildren(parent).OfType<DependencyObject>())
        {
            if (child is Button button && Equals(button.Content, text)) return button;
            try { return FindButton(child, text); } catch (InvalidOperationException) { }
        }
        throw new InvalidOperationException($"Missing workspace button: {text}");
    }

    private static async Task Until(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "WPF 页加载不得永久等待");
            await Task.Delay(10);
        }
    }

    private static void RunSta(Func<Task> action)
    {
        Exception? failure = null;
        var thread = new Thread(() =>
        {
            var dispatcher = Dispatcher.CurrentDispatcher;
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(dispatcher));
            dispatcher.BeginInvoke(new Action(async () =>
            {
                try { await action(); }
                catch (Exception ex) { failure = ex; }
                finally { dispatcher.InvokeShutdown(); }
            }));
            Dispatcher.Run();
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        Assert.True(thread.Join(TimeSpan.FromSeconds(40)), "WPF 加载专项不应阻塞测试进程");
        if (failure is not null) ExceptionDispatchInfo.Capture(failure).Throw();
    }
}
