// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>扫描字符真实 UTF16 范围回归：不创建 PDF、不调用 OCR，也不依赖系统字体匹配。</summary>
public sealed class ScannedTextMappingTests
{
    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    public void DeleteRepeatedA_UsesActualSelectedOccurrence(int deletedIndex)
    {
        var block = MakeBlock("AAA");
        var originals = block.OcrCharBoundsDisplay.ToArray();

        Assert.True(block.ReplaceTextInUtf16Range(deletedIndex, 1, string.Empty));

        Assert.Equal("AA", block.EditedText);
        Assert.True(block.PreservesScannedPixels);
        Assert.True(block.IsPureDeletionEdit);
        var retained = Enumerable.Range(0, 3).Where(i => i != deletedIndex).ToArray();
        AssertMappedBounds(block, originals, retained);
        AssertPatchesCoverOnlyDeletedGlyphs(block, originals, [deletedIndex], retained);
    }

    [Fact]
    public void DeleteRepeatedDigitsAcrossMultipleRanges_KeepsOriginalHoles()
    {
        var block = MakeBlock("111122221111");
        var originals = block.OcrCharBoundsDisplay.ToArray();

        Assert.True(block.ReplaceTextInUtf16Range(1, 2, string.Empty)); // 原位置 1、2
        Assert.True(block.ReplaceTextInUtf16Range(3, 2, string.Empty)); // 原位置 5、6
        Assert.True(block.ReplaceTextInUtf16Range(6, 1, string.Empty)); // 原位置 10

        Assert.Equal("1122111", block.EditedText);
        Assert.True(block.PreservesScannedPixels);
        AssertMappedBounds(block, originals, [0, 3, 4, 7, 8, 9, 11]);
        AssertPatchesCoverOnlyDeletedGlyphs(block, originals, [1, 2, 5, 6, 10], [0, 3, 4, 7, 8, 9, 11]);
    }

    [Fact]
    public void DeleteWhitespace_ChangesMappingWithoutErasingAdjacentInk()
    {
        var block = MakeBlock("A  A");
        var originals = block.OcrCharBoundsDisplay.ToArray();

        Assert.True(block.ReplaceTextInUtf16Range(1, 2, string.Empty));

        Assert.Equal("AA", block.EditedText);
        Assert.True(block.IsPureDeletionEdit);
        Assert.True(block.PreservesScannedPixels);
        AssertMappedBounds(block, originals, [0, 3]);
        Assert.Empty(block.GetPureDeletionPatchRects(612, 792));
    }

    [Theory]
    [InlineData("A\U0001F600A", 1, 2)]
    [InlineData("Ae\u0301A", 1, 2)]
    [InlineData("A\U0001F469\u200D\U0001F4BBA", 1, 5)]
    [InlineData("A\U0001F1E8\U0001F1F3A", 1, 4)]
    public void DeleteWholeGrapheme_MapsRemainingUtf16UnitsToTheirOriginalBoxes(string text, int start, int length)
    {
        var block = MakeBlock(text);
        var originals = block.OcrCharBoundsDisplay.ToArray();
        Assert.Equal(text.Length, originals.Length);
        Assert.All(originals.Skip(start).Take(length), b => Assert.Equal(originals[start], b));
        Assert.Single(block.CharBoundsForRange(start, length));

        Assert.True(block.ReplaceTextInUtf16Range(start, length, string.Empty));

        Assert.Equal("AA", block.EditedText);
        Assert.True(block.PreservesScannedPixels);
        AssertMappedBounds(block, originals, [0, text.Length - 1]);
        AssertPatchesCoverOnlyDeletedGlyphs(block, originals,
            Enumerable.Range(start, length).ToArray(), [0, text.Length - 1]);
    }

    [Theory]
    [InlineData("A\U0001F600B", 1, 1)]
    [InlineData("A\U0001F600B", 2, 1)]
    [InlineData("Ae\u0301B", 1, 1)]
    [InlineData("Ae\u0301B", 2, 1)]
    [InlineData("A\U0001F469\u200D\U0001F4BBB", 1, 2)]
    [InlineData("A\U0001F469\u200D\U0001F4BBB", 3, 1)]
    [InlineData("A\U0001F1E8\U0001F1F3B", 1, 2)]
    [InlineData("AAA", -1, 1)]
    [InlineData("AAA", 1, -1)]
    [InlineData("AAA", 2, 2)]
    public void DeleteInvalidUtf16Range_IsRejectedWithoutChangingDraft(string text, int start, int length)
    {
        var block = MakeBlock(text);
        var before = block.CurrentCharacterBoundsDisplay.ToArray();

        Assert.False(block.ReplaceTextInUtf16Range(start, length, string.Empty));

        Assert.Equal(text, block.EditedText);
        Assert.False(block.IsModified);
        Assert.True(block.PreservesScannedPixels);
        Assert.Equal(before, block.CurrentCharacterBoundsDisplay.ToArray());
        Assert.Empty(block.GetPureDeletionPatchRects(612, 792));
    }

    [Theory]
    [InlineData("A\U0001F600B", 1, 3)]
    [InlineData("Ae\u0301B", 1, 3)]
    [InlineData("A\U0001F469\u200D\U0001F4BBB", 1, 6)]
    public void CaretAndRangeGeometry_NeverSplitGrapheme(string text, int start, int end)
    {
        var block = MakeBlock(text);
        var box = block.OcrCharBoundsDisplay[start];
        Assert.True(EditableTextBlock.IsTextElementBoundary(text, start));
        Assert.True(EditableTextBlock.IsTextElementBoundary(text, end));
        Assert.Equal(start, EditableTextBlock.PreviousTextElementBoundary(text, end));
        Assert.Equal(end, EditableTextBlock.NextTextElementBoundary(text, start));
        for (int i = start + 1; i < end; i++)
            Assert.False(EditableTextBlock.IsTextElementBoundary(text, i));

        Assert.Equal(start, block.NearestUtf16InsertionIndex(box.X + 0.1, box.Y + box.Height / 2));
        Assert.Equal(end, block.NearestUtf16InsertionIndex(box.X + box.Width - 0.1, box.Y + box.Height / 2));
    }

    [Fact]
    public void DeleteAll_ProducesEmptySurvivorMappingAndErasePatch()
    {
        var block = MakeBlock("A\U0001F600e\u0301A");

        Assert.True(block.ReplaceTextInUtf16Range(0, block.EditedText.Length, string.Empty));

        Assert.Equal(string.Empty, block.EditedText);
        Assert.True(block.IsModified);
        Assert.True(block.IsPureDeletionEdit);
        Assert.True(block.PreservesScannedPixels);
        Assert.Empty(block.CurrentCharacterBoundsDisplay);
        Assert.Empty(block.CharBoundsForRange(0, 0));
        Assert.NotEmpty(block.GetPureDeletionPatchRects(612, 792));
        Assert.Equal(0, block.NearestUtf16InsertionIndex(100, 100));
    }

    [Fact]
    public void UnchangedOrRangeDeletion_PreservesPixels_ButReplacementAndInsertionDoNot()
    {
        var block = MakeBlock("AAA");
        Assert.True(block.PreservesScannedPixels);
        Assert.False(block.IsPureDeletionEdit);
        Assert.False(block.IsModified);

        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        Assert.True(block.PreservesScannedPixels);
        var survivorBoxes = block.CurrentCharacterBoundsDisplay.ToArray();
        Assert.True(block.ReplaceTextInUtf16Range(0, 1, "A")); // 相同文本必须是无操作，不丢已知映射
        Assert.True(block.PreservesScannedPixels);
        Assert.Equal(survivorBoxes, block.CurrentCharacterBoundsDisplay.ToArray());

        Assert.True(block.ReplaceTextInUtf16Range(0, 1, "B"));
        Assert.False(block.PreservesScannedPixels);
        Assert.False(block.IsPureDeletionEdit);

        block.ResetToOriginal();
        Assert.True(block.ReplaceTextInUtf16Range(1, 0, "A"));
        Assert.False(block.PreservesScannedPixels);
        Assert.False(block.IsPureDeletionEdit);
    }

    [Fact]
    public void SameTextReinsertedAfterDeletion_IsModifiedUntilOriginalIdentityIsRestored()
    {
        var block = MakeBlock("AAA");
        var original = block.CloneForDraft();
        Assert.False(block.IsModified);
        Assert.True(block.PreservesScannedPixels);

        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        Assert.True(block.IsModified);
        Assert.True(block.ReplaceTextInUtf16Range(1, 0, "A"));

        Assert.Equal(block.OriginalText, block.EditedText);
        Assert.False(block.PreservesScannedPixels);
        Assert.False(block.IsPureDeletionEdit);
        Assert.True(block.IsModified);
        Assert.True(block.CloneForDraft().IsModified);

        var undone = original.CloneForDraft(); // 工作区撤销恢复原始身份快照，而不是仅恢复相同字符串。
        Assert.False(undone.IsModified);
        Assert.True(undone.PreservesScannedPixels);
        Assert.Equal(original.OcrCharBoundsDisplay.ToArray(), undone.CurrentCharacterBoundsDisplay.ToArray());
        Assert.True(undone.ReplaceTextInUtf16Range(1, 1, "A"));
        Assert.False(undone.IsModified);
        block.ResetToOriginal();
        Assert.False(block.IsModified);
        Assert.True(block.PreservesScannedPixels);
    }

    [Theory]
    [InlineData("family")]
    [InlineData("size")]
    [InlineData("bold")]
    [InlineData("italic")]
    [InlineData("color")]
    [InlineData("spacing")]
    [InlineData("x")]
    [InlineData("y")]
    [InlineData("width")]
    [InlineData("height")]
    public void StyleOrBoundsChange_LeavesPixelPreservingMode_AndResetRestoresIt(string change)
    {
        var block = MakeBlock("AAA");
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        switch (change)
        {
            case "family": block.SelectedFamilyName = "Times New Roman"; break;
            case "size": block.FontSize += 2; break;
            case "bold": block.IsBold = true; break;
            case "italic": block.IsItalic = true; break;
            case "color": block.ColorRgba = [0.8, 0.1, 0.1, 1]; break;
            case "spacing": block.CharacterSpacing += 1; break;
            case "x": block.EditedBoundsDisplay = block.EditedBoundsDisplay with { X = 50 }; break;
            case "y": block.EditedBoundsDisplay = block.EditedBoundsDisplay with { Y = 90 }; break;
            case "width": block.EditedBoundsDisplay = block.EditedBoundsDisplay with { Width = 100 }; break;
            case "height": block.EditedBoundsDisplay = block.EditedBoundsDisplay with { Height = 30 }; break;
            default: throw new ArgumentOutOfRangeException(nameof(change));
        }

        Assert.False(block.PreservesScannedPixels);
        Assert.False(block.IsPureDeletionEdit);
        block.ResetToOriginal();
        Assert.True(block.PreservesScannedPixels);
        Assert.False(block.IsModified);
        Assert.Equal(block.OcrCharBoundsDisplay.ToArray(), block.CurrentCharacterBoundsDisplay.ToArray());
    }

    [Fact]
    public void DirectAssignment_RejectsAmbiguousRepeatedDeletionRatherThanGuessingPosition()
    {
        var repeated = MakeBlock("AAA");
        repeated.EditedText = "AA";
        Assert.False(repeated.PreservesScannedPixels);
        Assert.False(repeated.IsPureDeletionEdit);

        var unique = MakeBlock("ABCD");
        unique.EditedText = "AD";
        Assert.True(unique.PreservesScannedPixels);
        AssertMappedBounds(unique, unique.OcrCharBoundsDisplay.ToArray(), [0, 3]);
    }

    [Fact]
    public void CloneResetAndUndoSnapshots_KeepIndependentExactRepeatedCharacterMapping()
    {
        var live = MakeBlock("AAAA");
        var originals = live.OcrCharBoundsDisplay.ToArray();
        Assert.True(live.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var undo = live.CloneForDraft();
        var redo = undo.CloneForDraft();
        Assert.Equal(live.Id, undo.Id);
        Assert.NotSame(live.OcrCharBoundsDisplay, undo.OcrCharBoundsDisplay);
        Assert.NotSame(live.ColorRgba, undo.ColorRgba);

        Assert.True(live.ReplaceTextInUtf16Range(1, 1, string.Empty));
        live.ColorRgba[0] = 0.7;
        AssertMappedBounds(undo, originals, [0, 2, 3]);
        Assert.Equal(0, undo.ColorRgba[0]);
        Assert.True(undo.PreservesScannedPixels);

        live.ResetToOriginal();
        AssertMappedBounds(live, originals, [0, 1, 2, 3]);
        Assert.False(live.IsModified);
        AssertMappedBounds(undo, originals, [0, 2, 3]);

        var restored = undo.CloneForDraft(); // 工作区撤销用深拷贝恢复，而不是复用可变实例
        Assert.True(restored.ReplaceTextInUtf16Range(0, 1, string.Empty));
        AssertMappedBounds(restored, originals, [2, 3]);
        AssertMappedBounds(undo, originals, [0, 2, 3]);
        AssertMappedBounds(redo, originals, [0, 2, 3]);
        Assert.NotEmpty(restored.GetPureDeletionPatchRects(612, 792));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(90)]
    [InlineData(180)]
    [InlineData(270)]
    public void RotatedCharacterOrder_DeletionPatchAvoidsEveryRetainedBox(int rotation)
    {
        var source = MakeBlock("AAAA");
        PdfRectPt Rotate(PdfRectPt r) => rotation switch
        {
            90 => new PdfRectPt(792 - r.Y - r.Height, r.X, r.Height, r.Width),
            180 => new PdfRectPt(612 - r.X - r.Width, 792 - r.Y - r.Height, r.Width, r.Height),
            270 => new PdfRectPt(r.Y, 612 - r.X - r.Width, r.Height, r.Width),
            _ => r
        };
        var bounds = Rotate(source.OriginalBoundsDisplay);
        var boxes = source.OcrCharBoundsDisplay.Select(Rotate).ToArray();
        var block = new EditableTextBlock
        {
            OriginalText = source.OriginalText, EditedText = source.EditedText,
            OriginalBoundsDisplay = bounds, EditedBoundsDisplay = bounds,
            FontMatch = source.FontMatch, SelectedFamilyName = "Arial", OriginalPdfFontName = "Arial",
            OriginalFontSize = 14, FontSize = 14, IsScannedBlock = true, OcrCharBoundsDisplay = boxes
        };
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        double width = rotation is 90 or 270 ? 792 : 612, height = rotation is 90 or 270 ? 612 : 792;
        var patch = Assert.Single(block.GetPureDeletionPatchRects(width, height));
        var deleted = boxes[1];
        Assert.True(patch.X <= deleted.X && patch.Y <= deleted.Y
            && patch.X + patch.Width >= deleted.X + deleted.Width && patch.Y + patch.Height >= deleted.Y + deleted.Height);
        foreach (int i in new[] { 0, 2, 3 })
        {
            var retained = boxes[i];
            Assert.False(patch.X < retained.X + retained.Width && patch.X + patch.Width > retained.X
                && patch.Y < retained.Y + retained.Height && patch.Y + patch.Height > retained.Y);
        }
    }

    private static EditableTextBlock MakeBlock(string text)
    {
        var starts = StringInfo.ParseCombiningCharacters(text);
        var boxes = new List<PdfRectPt>(text.Length);
        for (int element = 0; element < starts.Length; element++)
        {
            int end = element + 1 < starts.Length ? starts[element + 1] : text.Length;
            var box = new PdfRectPt(40 + element * 18, 80, 12, 14);
            for (int unit = starts[element]; unit < end; unit++) boxes.Add(box);
        }
        var bounds = new PdfRectPt(40, 80, Math.Max(12, starts.Length * 18 - 6), 14);
        return new EditableTextBlock
        {
            PageIndex = 0,
            OriginalText = text,
            EditedText = text,
            OriginalBoundsDisplay = bounds,
            EditedBoundsDisplay = bounds,
            OriginalPdfFontName = "Arial",
            FontMatch = new FontMatchResult("Arial", "Arial", "Arial", "Arial", FontMatchQuality.Exact,
                "Deterministic scan model fixture", false, false, false, false),
            SelectedFamilyName = "Arial",
            OriginalFontSize = 14,
            FontSize = 14,
            IsScannedBlock = true,
            OcrConfidence = 1,
            OriginalBaselineYFromTop = 94,
            OriginalInkLeftX = 40,
            OcrCharBoundsDisplay = boxes.ToArray()
        };
    }

    private static void AssertMappedBounds(EditableTextBlock block, PdfRectPt[] originals, int[] retained)
    {
        Assert.Equal(block.EditedText.Length, retained.Length);
        Assert.Equal(retained.Select(i => originals[i]).ToArray(), block.CurrentCharacterBoundsDisplay.ToArray());
        for (int i = 0; i < retained.Length; i++)
            Assert.Equal(originals[retained[i]], Assert.Single(block.CharBoundsForRange(i, 1)));
    }

    private static void AssertPatchesCoverOnlyDeletedGlyphs(
        EditableTextBlock block, PdfRectPt[] originals, int[] deleted, int[] retained)
    {
        var patches = block.GetPureDeletionPatchRects(612, 792);
        Assert.NotEmpty(patches);
        foreach (int i in deleted)
        {
            var b = originals[i];
            Assert.Contains(patches, p => p.X <= b.X + b.Width / 2 && p.X + p.Width >= b.X + b.Width / 2
                && p.Y <= b.Y + b.Height / 2 && p.Y + p.Height >= b.Y + b.Height / 2);
        }
        foreach (int i in retained)
        {
            var b = originals[i];
            Assert.DoesNotContain(patches, p => p.X < b.X + b.Width && p.X + p.Width > b.X
                && p.Y < b.Y + b.Height && p.Y + p.Height > b.Y);
        }
    }
}
