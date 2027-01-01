// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.Runtime.ExceptionServices;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using GerbeePDF.Desktop.Controls;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>直接使用产品的 WPF 输入控件，补足纯 Core 字符映射无法覆盖的真实事件链路。</summary>
public sealed class ScannedInlineEditorTests
{
    [Theory]
    [InlineData(Key.Back, 1)]
    [InlineData(Key.Delete, 0)]
    public void NativeDeleteKeysKeepTheActualRepeatedCharacterIdentity(Key key, int caret)
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture("AAA 1122");
            var original = fixture.Block.OcrCharBoundsDisplay.ToArray();
            fixture.Editor.Input.Select(caret, 0);

            fixture.Press(key);

            Assert.Equal("AA 1122", fixture.Editor.Input.Text);
            Assert.Equal(fixture.Editor.Input.Text, fixture.Block.EditedText);
            Assert.Equal(original.Skip(1).ToArray(), fixture.Block.CurrentCharacterBoundsDisplay.ToArray());
            Assert.True(fixture.Block.PreservesScannedPixels);
            Assert.Equal(0, fixture.Editor.Input.Opacity);
            Assert.Equal(1, fixture.BeforeCount);
            Assert.Equal(1, fixture.EditedCount);
            Assert.Empty(fixture.Errors);
        });
    }

    [Fact]
    public void NativeSelectionDeletionAndSelectAllKeepPixelsUntilTheLineIsEmpty()
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture("AAA 1122");
            var original = fixture.Block.OcrCharBoundsDisplay.ToArray();
            fixture.Editor.Input.Select(1, 2);
            fixture.Press(Key.Delete);

            Assert.Equal("A 1122", fixture.Block.EditedText);
            Assert.Equal(new[] { 0, 3, 4, 5, 6, 7 }.Select(i => original[i]).ToArray(),
                fixture.Block.CurrentCharacterBoundsDisplay.ToArray());

            fixture.Editor.Input.SelectAll();
            fixture.Press(Key.Back);

            Assert.Equal(string.Empty, fixture.Editor.Input.Text);
            Assert.True(fixture.Block.PreservesScannedPixels);
            Assert.True(fixture.Block.IsPureDeletionEdit);
            Assert.Empty(fixture.Block.CurrentCharacterBoundsDisplay);
            Assert.NotEmpty(fixture.Block.GetPureDeletionPatchRects(612, 792));
            Assert.Empty(fixture.Errors);
        });
    }

    [Theory]
    [InlineData("A\U0001F600A", 3)]
    [InlineData("Ae\u0301A", 3)]
    [InlineData("A\U0001F469\u200D\U0001F4BBA", 6)]
    public void NativeBackspaceRemovesTheWholeGrapheme(string text, int caret)
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture(text);
            var original = fixture.Block.OcrCharBoundsDisplay.ToArray();
            fixture.Editor.Input.Select(caret, 0);

            fixture.Press(Key.Back);

            Assert.Equal("AA", fixture.Editor.Input.Text);
            Assert.Equal(new[] { original[0], original[^1] }, fixture.Block.CurrentCharacterBoundsDisplay.ToArray());
            Assert.True(fixture.Block.PreservesScannedPixels);
            Assert.Empty(fixture.Errors);
        });
    }

    [Fact]
    public void NativeTextChangeUsesItsSelectionAndReplacementLeavesPixelMode()
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture("AAA");
            var original = fixture.Block.OcrCharBoundsDisplay.ToArray();
            fixture.Editor.Input.Select(1, 1);
            fixture.Editor.Input.SelectedText = string.Empty;

            Assert.Equal("AA", fixture.Editor.Input.Text);
            Assert.Equal(new[] { original[0], original[2] }, fixture.Block.CurrentCharacterBoundsDisplay.ToArray());
            Assert.True(fixture.Block.PreservesScannedPixels);

            fixture.Editor.Input.Select(1, 0);
            fixture.Editor.Input.SelectedText = "Z";

            Assert.Equal("AZA", fixture.Block.EditedText);
            Assert.False(fixture.Block.PreservesScannedPixels);
            Assert.Equal(1, fixture.Editor.Input.Opacity);
            Assert.Equal(2, fixture.BeforeCount);
            Assert.Equal(2, fixture.EditedCount);
            Assert.Empty(fixture.Errors);
        });
    }

    [Fact]
    public void NativeSameTextReinsertedAfterDeletion_IsDirtyAndOriginalUndoSnapshotIsClean()
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture("AAA");
            var undo = fixture.Block.CloneForDraft();
            Assert.False(fixture.Block.IsModified);
            fixture.Editor.Input.Select(1, 1);
            fixture.Press(Key.Delete);
            Assert.Equal("AA", fixture.Block.EditedText);
            Assert.True(fixture.Block.IsModified);

            fixture.Editor.Input.Select(1, 0);
            fixture.Editor.Input.SelectedText = "A";

            Assert.Equal("AAA", fixture.Editor.Input.Text);
            Assert.Equal(fixture.Block.OriginalText, fixture.Block.EditedText);
            Assert.False(fixture.Block.PreservesScannedPixels);
            Assert.True(fixture.Block.IsModified);
            Assert.Equal(1, fixture.Editor.Input.Opacity);
            Assert.Equal(2, fixture.BeforeCount);
            Assert.Equal(2, fixture.EditedCount);
            Assert.Empty(fixture.Errors);

            // 工作区撤销用 CloneForDraft 快照重建输入控件；相同文字的原始身份仍必须恢复 clean。
            using var restored = new EditorFixture("AAA", undo.CloneForDraft());
            Assert.Equal("AAA", restored.Editor.Input.Text);
            Assert.False(restored.Block.IsModified);
            Assert.True(restored.Block.PreservesScannedPixels);
            Assert.Equal(0, restored.Editor.Input.Opacity);
            Assert.Equal(0, restored.BeforeCount);
            Assert.Equal(0, restored.EditedCount);
            Assert.Empty(restored.Errors);
        });
    }

    [Fact]
    public void PointerSelectionUsesRetainedGlyphPositionsAfterDeletion()
    {
        RunSta(() =>
        {
            using var fixture = new EditorFixture("AAA");
            var original = fixture.Block.OcrCharBoundsDisplay.ToArray();
            fixture.Editor.Input.Select(1, 1);
            fixture.Press(Key.Back);

            fixture.Editor.SelectAtDisplayPoint(new Point(original[2].X + 0.1, original[2].Y + 7));

            Assert.Equal("AA", fixture.Block.EditedText);
            Assert.Equal(1, fixture.Editor.Input.SelectionStart);
            Assert.Equal(0, fixture.Editor.Input.SelectionLength);
            Assert.Equal(new[] { original[0], original[2] }, fixture.Block.CurrentCharacterBoundsDisplay.ToArray());
            fixture.Editor.SelectAtDisplayPoint(new Point(original[2].X + original[2].Width - 0.1, original[2].Y + 7), true);
            Assert.Equal(1, fixture.Editor.Input.SelectionStart);
            Assert.Equal(1, fixture.Editor.Input.SelectionLength);
            Assert.Empty(fixture.Errors);
        });
    }

    private static void RunSta(Action action)
    {
        Exception? failure = null;
        var thread = new Thread(() =>
        {
            try { action(); }
            catch (Exception ex) { failure = ex; }
            finally { Dispatcher.CurrentDispatcher.InvokeShutdown(); }
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        Assert.True(thread.Join(TimeSpan.FromSeconds(30)), "WPF 输入专项不应阻塞测试进程");
        if (failure is not null) ExceptionDispatchInfo.Capture(failure).Throw();
    }

    private sealed class EditorFixture : IDisposable
    {
        private readonly HwndSource _source;
        public EditableTextBlock Block { get; }
        public ScannedInlineTextEditor Editor { get; }
        public int BeforeCount { get; private set; }
        public int EditedCount { get; private set; }
        public List<string> Errors { get; } = [];
        public List<bool> UndoIntents { get; } = [];

        public EditorFixture(string text, EditableTextBlock? restoredBlock = null)
        {
            var starts = StringInfo.ParseCombiningCharacters(text);
            var boxes = new List<PdfRectPt>(text.Length);
            for (int i = 0; i < starts.Length; i++)
            {
                int end = i + 1 < starts.Length ? starts[i + 1] : text.Length;
                var box = new PdfRectPt(40 + i * 18, 80, 12, 14);
                for (int unit = starts[i]; unit < end; unit++) boxes.Add(box);
            }
            var bounds = new PdfRectPt(40, 80, Math.Max(12, starts.Length * 18 - 6), 14);
            Block = restoredBlock ?? new EditableTextBlock
            {
                PageIndex = 0, OriginalText = text, EditedText = text,
                OriginalBoundsDisplay = bounds, EditedBoundsDisplay = bounds,
                OriginalPdfFontName = "Arial", SelectedFamilyName = "Arial",
                FontMatch = new FontMatchResult("Arial", "Arial", "Arial", "Arial", FontMatchQuality.Exact,
                    "Deterministic WPF fixture", false, false, false, false),
                OriginalFontSize = 14, FontSize = 14,
                IsScannedBlock = true, OcrConfidence = 1,
                OriginalBaselineYFromTop = 94, OriginalInkLeftX = 40,
                OcrCharBoundsDisplay = boxes.ToArray()
            };
            Editor = new ScannedInlineTextEditor(Block, 612, 792,
                () => BeforeCount++,
                () => { EditedCount++; Editor!.RefreshAppearance(2, new Point(40, 80), 400); },
                Errors.Add, redo => { UndoIntents.Add(redo); return false; });
            Editor.RefreshAppearance(2, new Point(40, 80), 400);
            _source = new HwndSource(new HwndSourceParameters("GerbeePDF scan input test")
            {
                Width = 500, Height = 80, WindowStyle = unchecked((int)0x80000000)
            });
            _source.RootVisual = Editor;
            Editor.Measure(new Size(500, 80));
            Editor.Arrange(new Rect(0, 0, 500, 80));
            Editor.UpdateLayout();
        }

        public void Press(Key key)
        {
            var args = new KeyEventArgs(Keyboard.PrimaryDevice, _source, Environment.TickCount, key)
            {
                RoutedEvent = Keyboard.PreviewKeyDownEvent
            };
            Editor.Input.RaiseEvent(args);
            Assert.True(args.Handled, "保原字删除必须由实际 range 处理而非 WPF 默认重新排版");
        }

        public void Dispose()
        {
            _source.RootVisual = null;
            _source.Dispose();
        }
    }
}
