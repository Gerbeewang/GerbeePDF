// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core.TextSelection;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.Advanced;
using PdfSharp.Pdf.IO;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// Issue #36 Windows 回归：扫描页 OCR 编辑、近原字体/字号/基线匹配、保表格线局部背景修复、
/// 保存重开可搜索且旧字不命中、混合页与原生页兼容。
/// </summary>
public sealed class ScannedTextEditTests : IDisposable
{
    private readonly string _workDir;

    public ScannedTextEditTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), "gerbee-scanedit-tests-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(_workDir);
        WindowsCjkFontResolver.EnsureRegistered();
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    /// <summary>用 WPF DrawingVisual 画暖灰纸底、表格线与中英文文字并光栅化成位图嵌入 PDF，确保页面没有文本层。</summary>
    private string MakeScannedPdf(string fileName, bool withNativeFooter = false, EditableTextBlock? mappedBlock = null)
    {
        const double wPt = 612, hPt = 792;
        const double scale = 3.0; // 216 DPI 源图

        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            // 注意 WPF DrawingVisual 坐标系原点在左上角
            dc.DrawRectangle(new SolidColorBrush(Color.FromRgb(247, 245, 240)), null, new Rect(0, 0, wPt * scale, hPt * scale));
            var pen = new Pen(new SolidColorBrush(Color.FromRgb(50, 50, 55)), 1.2 * scale);
            dc.DrawRectangle(null, pen, new Rect(60 * scale, 112 * scale, 492 * scale, 260 * scale)); // 顶部表格 420..680pt from bottom -> top y 112..372
            dc.DrawLine(pen, new Point(60 * scale, 142 * scale), new Point(552 * scale, 142 * scale)); // y from top = 792-650 = 142
            dc.DrawLine(pen, new Point(60 * scale, 202 * scale), new Point(552 * scale, 202 * scale)); // y from top = 792-590 = 202
            dc.DrawLine(pen, new Point(380 * scale, 202 * scale), new Point(380 * scale, 372 * scale));

            if (mappedBlock is null)
            {
                DrawLineOnDc(dc, "INVOICE", 255, 46, 26, false, scale);
                DrawLineOnDc(dc, "AMOUNT DUE", 75, 154, 20, true, scale);
                DrawLineOnDc(dc, "USD 1280.50", 395, 154, 20, false, scale);
            }
            else
            {
                for (int i = 0; i < mappedBlock.OriginalText.Length; i++)
                {
                    var box = mappedBlock.OcrCharBoundsDisplay[i];
                    DrawLineOnDc(dc, mappedBlock.OriginalText[i].ToString(), box.X, box.Y,
                        mappedBlock.FontSize, mappedBlock.IsBold, scale);
                }
            }
        }

        int pxW = (int)(wPt * scale), pxH = (int)(hPt * scale);
        var rtb = new RenderTargetBitmap(pxW, pxH, 96, 96, PixelFormats.Pbgra32);
        rtb.Render(dv);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(rtb));
        byte[] pngBytes;
        using (var ms = new MemoryStream())
        {
            encoder.Save(ms);
            pngBytes = ms.ToArray();
        }

        string path = Path.Combine(_workDir, fileName);
        using (var doc = new PdfDocument())
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(wPt);
            page.Height = XUnit.FromPoint(hPt);
            using (var gfx = XGraphics.FromPdfPage(page))
            using (var ms = new MemoryStream(pngBytes))
            using (var img = XImage.FromStream(ms))
            {
                gfx.DrawImage(img, 0, 0, wPt, hPt);
                if (withNativeFooter)
                {
                    gfx.DrawString("NativeFooterNote789", new XFont("Arial", 14, XFontStyleEx.Regular, new XPdfFontOptions(PdfFontEncoding.Unicode)), XBrushes.Black, new XPoint(60, 700));
                }
            }
            doc.Save(path);
        }
        return path;
    }

    private static void DrawLineOnDc(DrawingContext dc, string text, double xTopPt, double yTopPt, double fontSizePt, bool bold, double scale)
    {
        var tf = new Typeface(new FontFamily("Arial"), FontStyles.Normal, bold ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
        var ft = new FormattedText(text, System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, fontSizePt * scale, Brushes.Black, 1.0);
        dc.DrawText(ft, new Point(xTopPt * scale, yTopPt * scale));
    }

    [Fact]
    public void ScannedPage_OcrExtractApply_ReopenSearchableAndTablePreserved()
    {
        var src = MakeScannedPdf("scan.pdf");
        var (blocks, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(src, 0);

        Assert.True(info.IsScannedPage, $"应为扫描页，实际：{info}");
        Assert.False(info.IsMixedPage);
        Assert.True(blocks.Count >= 3, $"应识别出至少 3 行，实际 {blocks.Count}：{string.Join(" | ", blocks.Select(b => b.OriginalText))}");

        var target = blocks.FirstOrDefault(b => b.OriginalText.Contains("1280") || b.OriginalText.Contains("128"));
        Assert.NotNull(target);
        Assert.True(target!.IsScannedBlock);
        Assert.True(target.FontSize > 10 && target.FontSize < 36, $"字号估计应在合理区间，实际 {target.FontSize}");
        Assert.NotNull(target.OcrConfidence);
        Assert.False(string.IsNullOrWhiteSpace(target.SelectedFamilyName));

        target.EditedText = "USD 7777.88";

        var outPdf = Path.Combine(_workDir, "scan-edited.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = blocks }, removeUnderlyingText: false, outPdf);

        Assert.NotEmpty(PdfRenderService.SearchText(outPdf, "7777.88"));
        Assert.Empty(PdfRenderService.SearchText(outPdf, "1280.50"));
        Assert.Equal(1, PdfRenderService.GetPageCount(outPdf));

        // 校验表格横线（y from top = 202pt）保留
        var origBmp = PdfRenderService.RenderPageToBgra(src, 0, 144, false, false, null, null);
        var outBmp = PdfRenderService.RenderPageToBgra(outPdf, 0, 144, false, false, null, null);
        int origDark = CountDarkInBand(origBmp, yCenterPt: 202, xStartPt: 62, xEndPt: 365);
        int outDark = CountDarkInBand(outBmp, yCenterPt: 202, xStartPt: 62, xEndPt: 365);
        Assert.True(origDark > 80, $"原表格线采样不足：{origDark}");
        Assert.True(outDark > origDark * 0.7, $"表格横线应完整保留，原 {origDark} / 后 {outDark}");
    }

    private static int CountDarkInBand(RenderedBitmapData bmp, double yCenterPt, double xStartPt, double xEndPt)
    {
        double sx = (double)bmp.Width / 612.0, sy = (double)bmp.Height / 792.0;
        int yPx = (int)(yCenterPt * sy);
        int count = 0;
        for (int dy = -3; dy <= 3; dy++)
        {
            int y = yPx + dy;
            if (y < 0 || y >= bmp.Height) continue;
            for (int x = (int)(xStartPt * sx); x < (int)(xEndPt * sx); x += 2)
            {
                if (x < 0 || x >= bmp.Width) continue;
                int o = y * bmp.Stride + x * 4;
                if (bmp.BgraPixels[o] < 160) count++;
            }
        }
        return count;
    }

    [Fact]
    public void MixedPage_MergesNativeAndScannedOcrWithoutDuplicates()
    {
        var src = MakeScannedPdf("mixed.pdf", withNativeFooter: true);
        var (blocks, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(src, 0);

        Assert.False(info.IsScannedPage);
        Assert.True(info.IsMixedPage, $"应识别为混合页：{info}");
        var native = blocks.Where(b => !b.IsScannedBlock).ToList();
        var scanned = blocks.Where(b => b.IsScannedBlock).ToList();
        Assert.Contains(native, b => b.OriginalText.Contains("NativeFooterNote789"));
        Assert.NotEmpty(scanned);
        Assert.DoesNotContain(scanned, b => b.OriginalText.Contains("NativeFooterNote789"));
    }

    [Fact]
    public void NativeTextPage_DoesNotTriggerOcr()
    {
        string path = Path.Combine(_workDir, "native.pdf");
        using (var doc = new PdfDocument())
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(612);
            page.Height = XUnit.FromPoint(792);
            using var gfx = XGraphics.FromPdfPage(page);
            var font = new XFont("Arial", 14, XFontStyleEx.Regular, new XPdfFontOptions(PdfFontEncoding.Unicode));
            for (int i = 0; i < 5; i++)
            {
                gfx.DrawString($"Native line {i + 1} invoice total payment statement", font, XBrushes.Black, new XPoint(50, 100 + i * 30));
            }
            doc.Save(path);
        }

        var (blocks, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(path, 0);
        Assert.False(info.IsScannedPage);
        Assert.False(info.IsMixedPage);
        Assert.NotEmpty(blocks);
        Assert.All(blocks, b => Assert.False(b.IsScannedBlock));
    }

    /// <summary>
    /// 与 MakeScannedPdf 共用纯位图 PDF helper，但额外画出已知字符位置的合成扫描行；
    /// 模型由实际绘制的字框创建，保存/提取回归无需依赖 OCR 识别重复字符的稳定性。
    /// </summary>
    private (string Path, EditableTextBlock Block) MakeMappedScannedPdf(string fileName, bool withNativeFooter = false)
    {
        const string text = "ABCD";
        const double size = 20, baseline = 290;
        var tf = new Typeface(new FontFamily("Arial"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        var boxes = new List<PdfRectPt>();
        for (int i = 0; i < text.Length; i++)
        {
            var ft = new FormattedText(text[i].ToString(), System.Globalization.CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight, tf, size, Brushes.Black, 1.0);
            boxes.Add(new PdfRectPt(90 + i * 36, baseline - ft.Baseline,
                Math.Max(1, ft.WidthIncludingTrailingWhitespace), ft.Height));
        }
        double left = boxes.Min(b => b.X), top = boxes.Min(b => b.Y);
        var bounds = new PdfRectPt(left, top, boxes.Max(b => b.X + b.Width) - left,
            boxes.Max(b => b.Y + b.Height) - top);
        var block = new EditableTextBlock
        {
            PageIndex = 0,
            OriginalText = text,
            EditedText = text,
            OriginalBoundsDisplay = bounds,
            EditedBoundsDisplay = bounds,
            OriginalPdfFontName = "Arial",
            FontMatch = new FontMatchResult("Arial", "Arial", "Arial", "Arial", FontMatchQuality.Exact,
                "Known raster fixture geometry", false, false, false, false),
            SelectedFamilyName = "Arial",
            OriginalFontSize = size,
            FontSize = size,
            OriginalBackgroundColorRgba = [247.0 / 255, 245.0 / 255, 240.0 / 255, 1],
            BackgroundColorRgba = [247.0 / 255, 245.0 / 255, 240.0 / 255, 1],
            IsScannedBlock = true,
            OcrConfidence = 1,
            OriginalBaselineYFromTop = baseline,
            OriginalInkLeftX = left,
            OcrCharBoundsDisplay = boxes.ToArray()
        };
        return (MakeScannedPdf(fileName, withNativeFooter, block), block);
    }

    [Fact]
    public void RangeDeletion_ApplyExtractDeleteApply_ReopensWithSurvivorMetadataAndAlignedHiddenText()
    {
        var (src, block) = MakeMappedScannedPdf("mapped-source.pdf");
        var originals = block.OcrCharBoundsDisplay.ToArray();
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        Assert.Equal("ACD", block.EditedText);
        Assert.True(block.PreservesScannedPixels);

        var first = Path.Combine(_workDir, "mapped-first.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [block] },
            removeUnderlyingText: false, first);
        Assert.Empty(PdfRenderService.SearchText(first, "B"));
        Assert.NotEmpty(PdfRenderService.SearchText(first, "C"));
        AssertSavedScanMetadata(first, "ACD", [originals[0], originals[2], originals[3]]);
        AssertHiddenGlyphPositions(first, "ACD", [originals[0], originals[2], originals[3]]);
        AssertGlyphPixelsPreserved(src, first, [originals[0], originals[2], originals[3]]);
        AssertGlyphErased(src, first, originals[1]);

        var (reopened, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(first, 0);
        var current = Assert.Single(reopened, b => b.IsScannedBlock && b.OriginalText == "ACD");
        Assert.True(info.IsScannedPage);
        Assert.False(info.IsMixedPage);
        Assert.False(current.IsModified);
        Assert.True(current.PreservesScannedPixels);
        Assert.Equal("ACD", current.EditedText);
        AssertRectsEqual([originals[0], originals[2], originals[3]], current.OcrCharBoundsDisplay);
        AssertRectsEqual(current.OcrCharBoundsDisplay, current.CurrentCharacterBoundsDisplay);
        Assert.Equal(block.OriginalBaselineYFromTop, current.OriginalBaselineYFromTop, 4);
        Assert.Equal(block.SkewAngleRadians, current.SkewAngleRadians, 6);

        Assert.True(current.ReplaceTextInUtf16Range(1, 1, string.Empty)); // 删除现存 C，而不是重新 OCR 出 B
        Assert.Equal("AD", current.EditedText);
        var second = Path.Combine(_workDir, "mapped-second.pdf");
        PdfTextEditService.ApplyEdits(first, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = reopened },
            removeUnderlyingText: false, second);

        Assert.Empty(PdfRenderService.SearchText(second, "B"));
        Assert.Empty(PdfRenderService.SearchText(second, "C"));
        Assert.Single(PdfRenderService.SearchText(second, "A"));
        Assert.Single(PdfRenderService.SearchText(second, "D"));
        AssertSavedScanMetadata(second, "AD", [originals[0], originals[3]]);
        AssertHiddenGlyphPositions(second, "AD", [originals[0], originals[3]]);
        AssertGlyphPixelsPreserved(src, second, [originals[0], originals[3]]);
        AssertGlyphErased(src, second, originals[1]);
        AssertGlyphErased(src, second, originals[2]);

        var final = PdfTextEditService.ExtractEditableBlocks(second, 0);
        var finalBlock = Assert.Single(final, b => b.IsScannedBlock && b.OriginalText == "AD");
        Assert.False(finalBlock.IsModified);
        Assert.True(finalBlock.PreservesScannedPixels);
        AssertRectsEqual([originals[0], originals[3]], finalBlock.CurrentCharacterBoundsDisplay);
        Assert.DoesNotContain(final, b => b.OriginalText == "ABCD" || b.OriginalText == "ACD");

        Assert.True(finalBlock.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var third = Path.Combine(_workDir, "mapped-third.pdf");
        PdfTextEditService.ApplyEdits(second, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [finalBlock] },
            removeUnderlyingText: false, third);
        AssertSavedScanMetadata(third, "A", [originals[0]]);
        AssertHiddenGlyphPositions(third, "A", [originals[0]]);
        AssertGlyphPixelsPreserved(src, third, [originals[0]]);
        foreach (var erased in originals.Skip(1)) AssertGlyphErased(src, third, erased);
        ExportVerification(src, "range-deletion-source.pdf");
        ExportVerification(first, "range-deletion-first.pdf");
        ExportVerification(second, "range-deletion-second.pdf");
        ExportVerification(third, "range-deletion-third.pdf");
    }

    [Fact]
    public void MixedPage_RepeatedScanDeletion_DoesNotRemoveOrDuplicateVisibleNativeText()
    {
        var (src, block) = MakeMappedScannedPdf("mapped-mixed-source.pdf", withNativeFooter: true);
        var native = PdfTextEditService.ExtractNativeEditableBlocks(src, 0);
        Assert.Contains(native, b => b.OriginalText.Contains("NativeFooterNote789"));
        var nativeOnly = native.Where(b => b.OriginalText.Contains("NativeFooterNote789")).ToList();
        var pageBlocks = new List<EditableTextBlock>(nativeOnly) { block };
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));

        var first = Path.Combine(_workDir, "mapped-mixed-first.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = pageBlocks },
            removeUnderlyingText: false, first);
        var (reopened, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(first, 0);
        Assert.True(info.IsMixedPage);
        var restoredScan = Assert.Single(reopened, b => b.IsScannedBlock && b.OriginalText == "ACD");
        Assert.Single(reopened, b => !b.IsScannedBlock && b.OriginalText.Contains("NativeFooterNote789"));
        Assert.True(restoredScan.ReplaceTextInUtf16Range(1, 1, string.Empty));

        var second = Path.Combine(_workDir, "mapped-mixed-second.pdf");
        PdfTextEditService.ApplyEdits(first, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = reopened },
            removeUnderlyingText: false, second);
        Assert.Single(PdfRenderService.SearchText(second, "NativeFooterNote789"));
        Assert.Empty(PdfRenderService.SearchText(second, "B"));
        Assert.Empty(PdfRenderService.SearchText(second, "C"));
        AssertSavedScanMetadata(second, "AD", [block.OcrCharBoundsDisplay[0], block.OcrCharBoundsDisplay[3]]);
        AssertGlyphPixelsPreserved(src, second, [new PdfRectPt(56, 675, 230, 32)]);
        var final = PdfTextEditService.ExtractEditableBlocks(second, 0);
        Assert.Single(final, b => !b.IsScannedBlock && b.OriginalText.Contains("NativeFooterNote789"));
        Assert.DoesNotContain(final, b => b.IsScannedBlock && b.OriginalText.Contains("NativeFooterNote789"));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void PartialScanCommit_FirstAndSubsequentSave_RetainsUnsubmittedLines(bool removeUnderlyingText)
    {
        var src = MakeScannedPdf("partial-source.pdf");
        var originalHash = System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(src));
        var blocks = PdfTextEditService.ExtractEditableBlocks(src, 0);
        var target = Assert.Single(blocks, b => b.OriginalText.Contains("1280"));
        var untouched = Assert.Single(blocks, b => b.OriginalText == "INVOICE");
        target.EditedText = "USD 7777.88";

        var first = Path.Combine(_workDir, "partial-first.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [target] },
            removeUnderlyingText, first);
        var reopened = PdfTextEditService.ExtractEditableBlocks(first, 0);
        Assert.Contains(reopened, b => b.IsScannedBlock && b.OriginalText == untouched.OriginalText);
        Assert.Single(PdfRenderService.SearchText(first, "INVOICE"));
        var restored = Assert.Single(reopened, b => b.Id == target.Id);
        restored.EditedText = "USD 9999.66";

        var second = Path.Combine(_workDir, "partial-second.pdf");
        PdfTextEditService.ApplyEdits(first, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [restored] },
            removeUnderlyingText, second);
        Assert.Single(PdfRenderService.SearchText(second, "INVOICE"));
        Assert.Single(PdfRenderService.SearchText(second, "9999.66"));
        Assert.Empty(PdfRenderService.SearchText(second, "7777.88"));
        Assert.Empty(PdfRenderService.SearchText(second, "1280.50"));
        Assert.Contains(PdfTextEditService.ExtractEditableBlocks(second, 0),
            b => b.IsScannedBlock && b.OriginalText == untouched.OriginalText);
        Assert.Equal(originalHash, System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(src)));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(90, 0)]
    [InlineData(180, 0)]
    [InlineData(270, 0)]
    [InlineData(0, 25)]
    [InlineData(90, 25)]
    [InlineData(180, 25)]
    [InlineData(270, 25)]
    public void CroppedRotatedScan_DeletionAndHiddenText_UseDisplayedCropCoordinates(int rotation, double mediaOrigin)
    {
        var (basePath, original) = MakeMappedScannedPdf("crop-base.pdf");
        const double cropLeft = 40, cropBottom = 50, cropRight = 572, cropTop = 742;
        string src = Path.Combine(_workDir, $"crop-{rotation}-{mediaOrigin}.pdf");
        using (var updater = new PdfIncrementalUpdater(basePath))
        {
            updater.UpdateDictionary(updater.PageReferences()[0], new Dictionary<string, PdfVal?>
            {
                ["MediaBox"] = PdfVal.Arr([PdfVal.Real(mediaOrigin), PdfVal.Real(mediaOrigin),
                    PdfVal.Real(612 + mediaOrigin), PdfVal.Real(792 + mediaOrigin)]),
                ["CropBox"] = PdfVal.Arr([PdfVal.Real(cropLeft), PdfVal.Real(cropBottom),
                    PdfVal.Real(cropRight), PdfVal.Real(cropTop)]),
                ["Rotate"] = PdfVal.Int(rotation)
            });
            updater.WriteIncremental(src);
        }
        PdfRectPt Display(PdfRectPt r)
        {
            double x = r.X - cropLeft, y = r.Y - (792 - cropTop);
            double w = cropRight - cropLeft, h = cropTop - cropBottom;
            return rotation switch
            {
                90 => new PdfRectPt(h - y - r.Height, x, r.Height, r.Width),
                180 => new PdfRectPt(w - x - r.Width, h - y - r.Height, r.Width, r.Height),
                270 => new PdfRectPt(y, w - x - r.Width, r.Height, r.Width),
                _ => new PdfRectPt(x, y, r.Width, r.Height)
            };
        }
        var boxes = original.OcrCharBoundsDisplay.Select(Display).ToArray();
        var bounds = Display(original.OriginalBoundsDisplay);
        var block = new EditableTextBlock
        {
            PageIndex = 0, OriginalText = original.OriginalText, EditedText = original.EditedText,
            OriginalBoundsDisplay = bounds, EditedBoundsDisplay = bounds,
            OriginalPdfFontName = "Arial", SelectedFamilyName = "Arial", FontMatch = original.FontMatch,
            OriginalFontSize = original.FontSize, FontSize = original.FontSize,
            IsScannedBlock = true, OcrConfidence = 1, OriginalBaselineYFromTop = boxes[0].Y + boxes[0].Height * 0.8,
            OriginalInkLeftX = boxes[0].X, OcrCharBoundsDisplay = boxes
        };
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var output = Path.Combine(_workDir, "crop-edited.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [block] },
            removeUnderlyingText: false, output);
        AssertEffectivePageCrop(src, [cropLeft, cropBottom, cropRight, cropTop]);
        AssertEffectivePageCrop(output, [cropLeft, cropBottom, cropRight, cropTop]);

        var dim = PdfRenderService.GetPageDimensions(src, 0);
        AssertGlyphErased(src, output, boxes[1], dim.WidthPt, dim.HeightPt);
        AssertGlyphPixelsPreserved(src, output, [boxes[0], boxes[2], boxes[3]], dim.WidthPt, dim.HeightPt);
        AssertHiddenGlyphPositions(output, "ACD", [boxes[0], boxes[2], boxes[3]], dim.WidthPt, dim.HeightPt);
        var restored = Assert.Single(PdfTextEditService.ExtractEditableBlocks(output, 0), b => b.Id == block.Id);
        AssertRectsEqual([boxes[0], boxes[2], boxes[3]], restored.OcrCharBoundsDisplay);
        Assert.Empty(PdfRenderService.SearchText(output, "B"));
        using (var updater = new PdfIncrementalUpdater(output))
        {
            var page = updater.ResolvedDict(PdfVal.Ref(updater.PageReferences()[0].Number))!;
            using var metadata = JsonDocument.Parse(page["GerbeeScanEditsV1"].AsRawBytes!);
            var root = metadata.RootElement;
            Assert.Equal(rotation is 90 or 270 ? 792 : 612, root.GetProperty("pageWidth").GetDouble(), 4);
            Assert.Equal(rotation is 90 or 270 ? 612 : 792, root.GetProperty("pageHeight").GetDouble(), 4);
            var stored = Assert.Single(root.GetProperty("blocks").EnumerateArray(), b => b.GetProperty("id").GetString() == block.Id.ToString());
            var firstBox = stored.GetProperty("charBounds")[0];
            var offset = rotation switch
            {
                90 => (X: cropBottom - mediaOrigin, Y: cropLeft - mediaOrigin),
                180 => (X: 612 + mediaOrigin - cropRight, Y: cropBottom - mediaOrigin),
                270 => (X: 792 + mediaOrigin - cropTop, Y: 612 + mediaOrigin - cropRight),
                _ => (X: cropLeft - mediaOrigin, Y: 792 + mediaOrigin - cropTop)
            };
            Assert.Equal(boxes[0].X + offset.X, firstBox[0].GetDouble(), 4);
            Assert.Equal(boxes[0].Y + offset.Y, firstBox[1].GetDouble(), 4);
        }
        Assert.True(restored.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var second = Path.Combine(_workDir, "crop-second.pdf");
        PdfTextEditService.ApplyEdits(output, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [restored] },
            removeUnderlyingText: false, second);
        AssertEffectivePageCrop(second, [cropLeft, cropBottom, cropRight, cropTop]);
        AssertGlyphErased(src, second, boxes[1], dim.WidthPt, dim.HeightPt);
        AssertGlyphErased(src, second, boxes[2], dim.WidthPt, dim.HeightPt);
        AssertGlyphPixelsPreserved(src, second, [boxes[0], boxes[3]], dim.WidthPt, dim.HeightPt);
        AssertHiddenGlyphPositions(second, "AD", [boxes[0], boxes[3]], dim.WidthPt, dim.HeightPt);
        var finalBlock = Assert.Single(PdfTextEditService.ExtractEditableBlocks(second, 0), b => b.Id == block.Id);
        Assert.True(finalBlock.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var third = Path.Combine(_workDir, "crop-third.pdf");
        PdfTextEditService.ApplyEdits(second, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [finalBlock] },
            removeUnderlyingText: false, third);
        AssertEffectivePageCrop(third, [cropLeft, cropBottom, cropRight, cropTop]);
        AssertGlyphPixelsPreserved(src, third, [boxes[0]], dim.WidthPt, dim.HeightPt);
        foreach (var erased in boxes.Skip(1)) AssertGlyphErased(src, third, erased, dim.WidthPt, dim.HeightPt);
        AssertHiddenGlyphPositions(third, "A", [boxes[0]], dim.WidthPt, dim.HeightPt);
        Assert.Equal("A", Assert.Single(PdfTextEditService.ExtractEditableBlocks(third, 0), b => b.Id == block.Id).OriginalText);
        ExportVerification(src, $"cropped-{rotation}-media-{mediaOrigin}-source.pdf");
        ExportVerification(output, $"cropped-{rotation}-media-{mediaOrigin}-first.pdf");
        ExportVerification(second, $"cropped-{rotation}-media-{mediaOrigin}-second.pdf");
        ExportVerification(third, $"cropped-{rotation}-media-{mediaOrigin}-third.pdf");
    }

    [Theory]
    [InlineData("missing")]
    [InlineData("inherited")]
    public void ScanPageGeometry_ReadOnly_DoesNotMaterializeMissingOrInheritedCropBox(string kind)
    {
        using var document = new PdfDocument();
        var page = document.AddPage();
        page.Width = XUnit.FromPoint(612);
        page.Height = XUnit.FromPoint(792);
        page.Elements.Remove("/CropBox");
        var parent = new PdfDictionary(document);
        if (kind == "inherited")
            parent.Elements["/CropBox"] = new PdfArray(document, [new PdfInteger(40), new PdfInteger(50), new PdfInteger(572), new PdfInteger(742)]);
        document.Internals.AddObject(parent);
        page.Elements["/Parent"] = parent.Reference!;
        var pageKeys = page.Elements.Keys.OrderBy(x => x).ToArray();
        var parentKeys = parent.Elements.Keys.OrderBy(x => x).ToArray();
        var inheritedCrop = parent.Elements["/CropBox"];
        var media = page.Elements["/MediaBox"];
        var persistence = typeof(PdfTextEditService).Assembly.GetType("GerbeePDF.Core.ScannedTextEditPersistence", throwOnError: true)!;
        var method = persistence.GetMethod("Geometry", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic)!;

        var geometry = method.Invoke(null, [page])!;

        Assert.Equal(kind == "inherited" ? 532.0 : 612.0, (double)geometry.GetType().GetProperty("CropWidth")!.GetValue(geometry)!);
        Assert.Equal(kind == "inherited" ? 692.0 : 792.0, (double)geometry.GetType().GetProperty("CropHeight")!.GetValue(geometry)!);
        Assert.Equal(pageKeys, page.Elements.Keys.OrderBy(x => x).ToArray());
        Assert.Equal(parentKeys, parent.Elements.Keys.OrderBy(x => x).ToArray());
        Assert.Same(inheritedCrop, parent.Elements["/CropBox"]);
        Assert.Same(media, page.Elements["/MediaBox"]);
        Assert.False(page.Elements.ContainsKey("/CropBox"), "读取页面几何不得实例化本不存在的 CropBox。");
    }

    [Theory]
    [InlineData("missing")]
    [InlineData("inherited")]
    [InlineData("zero")]
    [InlineData("reversed")]
    [InlineData("outside")]
    public void ScanPageBoxes_RepeatedDeletionSave_PreservesEffectiveCropWithoutZeroBox(string kind)
    {
        var (basePath, original) = MakeMappedScannedPdf("page-box-base.pdf");
        var input = Path.Combine(_workDir, "page-box-" + kind + ".pdf");
        double[] expectedCrop = kind == "inherited" ? [40, 50, 572, 742] : [0, 0, 612, 792];
        using (var updater = new PdfIncrementalUpdater(basePath))
        {
            var pageReference = updater.PageReferences()[0];
            var dictionary = updater.ResolvedDict(PdfVal.Ref(pageReference.Number))!;
            PdfVal? crop = kind switch
            {
                "zero" => PdfVal.Arr([PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(0)]),
                "reversed" => PdfVal.Arr([PdfVal.Int(100), PdfVal.Int(100), PdfVal.Int(80), PdfVal.Int(80)]),
                "outside" => PdfVal.Arr([PdfVal.Int(800), PdfVal.Int(900), PdfVal.Int(900), PdfVal.Int(1000)]),
                _ => null
            };
            updater.UpdateDictionary(pageReference, new Dictionary<string, PdfVal?> { ["CropBox"] = crop });
            if (kind == "inherited")
                updater.UpdateDictionary(dictionary["Parent"].RefValue, new Dictionary<string, PdfVal?>
                {
                    ["CropBox"] = PdfVal.Arr(expectedCrop.Select(PdfVal.Real))
                });
            updater.WriteIncremental(input);
        }
        var hash = System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(input));
        double dx = kind == "inherited" ? -40 : 0, dy = kind == "inherited" ? -50 : 0;
        var boxes = original.OcrCharBoundsDisplay.Select(r => r with { X = r.X + dx, Y = r.Y + dy }).ToArray();
        var bounds = original.OriginalBoundsDisplay with { X = original.OriginalBoundsDisplay.X + dx, Y = original.OriginalBoundsDisplay.Y + dy };
        var block = new EditableTextBlock
        {
            Id = original.Id, PageIndex = 0, OriginalText = original.OriginalText, EditedText = original.EditedText,
            OriginalBoundsDisplay = bounds, EditedBoundsDisplay = bounds,
            OriginalPdfFontName = original.OriginalPdfFontName, SelectedFamilyName = original.SelectedFamilyName, FontMatch = original.FontMatch,
            OriginalFontSize = original.FontSize, FontSize = original.FontSize,
            OriginalColorRgba = original.OriginalColorRgba, ColorRgba = original.ColorRgba,
            OriginalBackgroundColorRgba = original.OriginalBackgroundColorRgba, BackgroundColorRgba = original.BackgroundColorRgba,
            IsScannedBlock = true, OcrConfidence = 1, OriginalBaselineYFromTop = original.OriginalBaselineYFromTop + dy,
            OriginalInkLeftX = original.OriginalInkLeftX + dx, OcrCharBoundsDisplay = boxes
        };
        // 用同协议初始状态避免额外 OCR，确保只检验扫描删除/保存的页面框边界。
        using (var updater = new PdfIncrementalUpdater(input))
        {
            double[] Rect(PdfRectPt r) => [r.X, r.Y, r.Width, r.Height];
            var state = JsonSerializer.SerializeToUtf8Bytes(new
            {
                version = 1, coordinateSpace = "display-top-left-points", pageWidth = 612, pageHeight = 792,
                blocks = new[] { new
                {
                    id = block.Id.ToString(), text = "ABCD", bounds = Rect(original.OriginalBoundsDisplay),
                    charBounds = original.OcrCharBoundsDisplay.Select(Rect).ToArray(), baseline = original.OriginalBaselineYFromTop,
                    inkLeft = original.OriginalInkLeftX, fontFamily = "Arial", fontSize = 20, bold = false, italic = false,
                    spacing = 0, color = new[] { 0.0, 0, 0, 1 }, skew = 0, confidence = 1,
                    backgroundColor = new[] { 247.0 / 255, 245.0 / 255, 240.0 / 255, 1 }
                } }
            });
            updater.UpdateDictionary(updater.PageReferences()[0], new Dictionary<string, PdfVal?> { ["GerbeeScanEditsV1"] = PdfVal.HexStr(state) });
            var metadataInput = Path.Combine(_workDir, "page-box-metadata-" + kind + ".pdf");
            updater.WriteIncremental(metadataInput);
            input = metadataInput;
        }
        hash = System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(input));
        if (kind is "missing" or "inherited") AssertEffectivePageCrop(input, expectedCrop);
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var first = Path.Combine(_workDir, "page-box-first.pdf");
        PdfTextEditService.ApplyEdits(input, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [block] }, false, first);
        AssertEffectivePageCrop(first, expectedCrop);
        var restored = Assert.Single(PdfTextEditService.ExtractEditableBlocks(first, 0), b => b.Id == block.Id);
        Assert.Equal("ACD", restored.OriginalText);
        AssertRectsEqual([boxes[0], boxes[2], boxes[3]], restored.OcrCharBoundsDisplay);
        Assert.True(restored.ReplaceTextInUtf16Range(1, 1, string.Empty));
        var second = Path.Combine(_workDir, "page-box-second.pdf");
        PdfTextEditService.ApplyEdits(first, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [restored] }, false, second);
        AssertEffectivePageCrop(second, expectedCrop);
        // 畸形输入被 PDFium 裁成 1×1 或局部小图，不能拿它的像素作完整页基准。
        // 使用同内容的有效 MediaBox 基线，仍严格验证存活原字零差异、已删原字零残墨。
        string visualBaseline = kind is "zero" or "reversed" or "outside" ? basePath : input;
        var dim = PdfRenderService.GetPageDimensions(visualBaseline, 0);
        ExportVerification(input, $"page-box-{kind}-source.pdf");
        ExportVerification(visualBaseline, $"page-box-{kind}-visual-baseline.pdf");
        ExportVerification(first, $"page-box-{kind}-first.pdf");
        ExportVerification(second, $"page-box-{kind}-second.pdf");
        AssertGlyphPixelsPreserved(visualBaseline, second, [boxes[0], boxes[3]], dim.WidthPt, dim.HeightPt);
        AssertGlyphErased(visualBaseline, second, boxes[1], dim.WidthPt, dim.HeightPt);
        AssertGlyphErased(visualBaseline, second, boxes[2], dim.WidthPt, dim.HeightPt);
        Assert.Equal(hash, System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(input)));
    }

    private static void AssertEffectivePageCrop(string path, IReadOnlyList<double> expected)
    {
        using var updater = new PdfIncrementalUpdater(path);
        var page = updater.PageReferences()[0];
        var crop = updater.ResolvedArray(updater.InheritedPageValue(page, "CropBox"))
            ?? updater.ResolvedArray(updater.InheritedPageValue(page, "MediaBox"));
        Assert.NotNull(crop);
        Assert.Equal(4, crop!.Count);
        var values = crop.Select(v => v.Kind == PdfVal.ValKind.Real ? v.RealValue : (double)v.IntValue).ToArray();
        Assert.True(values.All(double.IsFinite) && values[2] > values[0] && values[3] > values[1],
            $"保存后的有效 CropBox 必须非零且有效，实际 [{string.Join(", ", values)}]");
        for (int i = 0; i < 4; i++) Assert.Equal(expected[i], values[i], 7);
    }

    [Theory]
    [InlineData("/GerbeeScanLayerV1")]
    [InlineData("/GerbeeScanTextLayerV1")]
    public void NestedLegacyHiddenLayer_IsRemovedOnlyFromEditedPage_AndVisibleFormTextSurvives(string marker)
    {
        var (onePage, block) = MakeMappedScannedPdf("nested-base.pdf");
        string shared = Path.Combine(_workDir, "nested-shared.pdf");
        using (var src = PdfReader.Open(onePage, PdfDocumentOpenMode.Import))
        using (var doc = new PdfDocument())
        {
            doc.AddPage(src.Pages[0]);
            doc.AddPage(src.Pages[0]);
            doc.Save(shared);
        }
        string input = Path.Combine(_workDir, "nested-source.pdf");
        using (var updater = new PdfIncrementalUpdater(shared))
        {
            var font = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["Type"] = PdfVal.Name("Font"), ["Subtype"] = PdfVal.Name("Type1"), ["BaseFont"] = PdfVal.Name("Helvetica")
            }));
            var resources = PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["Font"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F1"] = PdfVal.Ref(font.Number, font.Generation) })
            });
            PdfVal Form(string content, string? ownedMarker = null, PdfVal? formResources = null)
            {
                var entries = new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("XObject"), ["Subtype"] = PdfVal.Name("Form"),
                    ["BBox"] = PdfVal.Arr([PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(612), PdfVal.Int(792)]),
                    ["Resources"] = formResources ?? resources
                };
                if (ownedMarker is not null) entries[ownedMarker.TrimStart('/')] = PdfVal.Bool(true);
                return PdfVal.Stream(entries, Encoding.ASCII.GetBytes(content), compress: false);
            }
            var inner = updater.AddObject(Form("q BT /F1 16 Tf 3 Tr 70 100 Td (NestedLegacyGone481) Tj ET Q\n"
                + "BT /F1 16 Tf 0 Tr 70 80 Td (NestedVisibleKeep752) Tj ET\n"));
            var owned = updater.AddObject(Form("BT /F1 16 Tf 3 Tr 70 120 Td (NestedOwnedGone963) Tj ET\n", marker));
            var outer = updater.AddObject(Form("q /Inner Do /Owned Do Q\n", formResources: PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["XObject"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Inner"] = PdfVal.Ref(inner.Number, inner.Generation), ["Owned"] = PdfVal.Ref(owned.Number, owned.Generation)
                })
            })));
            var invocation = updater.AddObject(PdfVal.Stream(new Dictionary<string, PdfVal>(), Encoding.ASCII.GetBytes("q /Outer Do Q\n"), compress: false));
            foreach (var pageRef in updater.PageReferences())
            {
                var pageDict = updater.ResolvedDict(PdfVal.Ref(pageRef.Number, pageRef.Generation))!;
                var pageResources = new Dictionary<string, PdfVal>(updater.ResolvedDict(pageDict["Resources"])!);
                var xobjects = new Dictionary<string, PdfVal>(updater.ResolvedDict(pageResources.GetValueOrDefault("XObject")) ?? []);
                xobjects["Outer"] = PdfVal.Ref(outer.Number, outer.Generation);
                pageResources["XObject"] = PdfVal.Dict(xobjects);
                var contents = updater.ResolvedArray(pageDict["Contents"])?.ToList() ?? [pageDict["Contents"]];
                contents.Add(PdfVal.Ref(invocation.Number, invocation.Generation));
                updater.UpdateDictionary(pageRef, new Dictionary<string, PdfVal?>
                {
                    ["Resources"] = PdfVal.Dict(pageResources), ["Contents"] = PdfVal.Arr(contents)
                });
            }
            updater.WriteIncremental(input);
        }
        Assert.Equal(2, PdfRenderService.SearchText(input, "NestedLegacyGone481").Count);
        Assert.True(block.ReplaceTextInUtf16Range(1, 1, string.Empty));
        string output = Path.Combine(_workDir, "nested-edited.pdf");
        PdfTextEditService.ApplyEdits(input, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = [block] },
            removeUnderlyingText: false, output);

        Assert.Equal(1, Assert.Single(PdfRenderService.SearchText(output, "NestedLegacyGone481")).PageIndex);
        Assert.Equal(1, Assert.Single(PdfRenderService.SearchText(output, "NestedOwnedGone963")).PageIndex);
        Assert.Equal(2, PdfRenderService.SearchText(output, "NestedVisibleKeep752").Count);
        AssertGlyphPixelsPreserved(input, output, [new PdfRectPt(65, 692, 240, 30)]);
        var originalSecond = PdfRenderService.RenderPageToBgra(input, 1, 96);
        var savedSecond = PdfRenderService.RenderPageToBgra(output, 1, 96);
        Assert.Equal(originalSecond.BgraPixels, savedSecond.BgraPixels);
    }

    private static void ExportVerification(string source, string fileName)
    {
        if (Environment.GetEnvironmentVariable("GERBEE_SCANNED_VERIFICATION_DIR") is not { Length: > 0 } directory) return;
        Directory.CreateDirectory(directory);
        File.Copy(source, Path.Combine(directory, fileName), overwrite: true);
    }

    private static void AssertSavedScanMetadata(string path, string expectedText, IReadOnlyList<PdfRectPt> expectedBounds)
    {
        using var doc = PdfReader.Open(path, PdfDocumentOpenMode.Import);
        var page = doc.Pages[0];
        string decoded = page.Elements.GetString("/GerbeeScanEditsV1");
        Assert.False(string.IsNullOrWhiteSpace(decoded), "扫描编辑页必须带可恢复来源的 /GerbeeScanEditsV1。");
        // PDFsharp 的 GetString 已经解开 PDF hex string；原文件同时校验协议确为 UTF8hex。
        string rawPdf = Encoding.Latin1.GetString(File.ReadAllBytes(path));
        var hexEntries = Regex.Matches(rawPdf, @"/GerbeeScanEditsV1\s*<([0-9A-Fa-f\s]+)>");
        Assert.NotEmpty(hexEntries.Cast<Match>());
        string hex = Regex.Replace(hexEntries[hexEntries.Count - 1].Groups[1].Value, @"\s+", string.Empty);
        using var metadata = JsonDocument.Parse(new UTF8Encoding(false, true).GetString(Convert.FromHexString(hex)));
        var root = metadata.RootElement;
        Assert.Equal(1, root.GetProperty("version").GetInt32());
        Assert.Equal("display-top-left-points", root.GetProperty("coordinateSpace").GetString());
        Assert.Equal(612, root.GetProperty("pageWidth").GetDouble(), 3);
        Assert.Equal(792, root.GetProperty("pageHeight").GetDouble(), 3);
        var block = Assert.Single(root.GetProperty("blocks").EnumerateArray(), b => b.GetProperty("text").GetString() == expectedText);
        var rect = block.GetProperty("bounds");
        Assert.Equal(4, rect.GetArrayLength());
        var charBounds = block.GetProperty("charBounds").EnumerateArray().Select(r =>
        {
            Assert.Equal(4, r.GetArrayLength());
            return new PdfRectPt(r[0].GetDouble(), r[1].GetDouble(), r[2].GetDouble(), r[3].GetDouble());
        }).ToArray();
        Assert.Equal(expectedText.Length, charBounds.Length);
        AssertRectsEqual(expectedBounds, charBounds);

        int hiddenStreams = 0, visibleStreams = 0;
        for (int i = 0; i < page.Contents.Elements.Count; i++)
        {
            var entry = page.Contents.Elements[i];
            var item = (entry is PdfReference reference ? reference.Value : entry) as PdfDictionary;
            Assert.NotNull(item);
            if (item!.Elements.GetBoolean("/GerbeeScanLayerV1")) hiddenStreams++;
            else visibleStreams++;
        }
        Assert.Equal(1, hiddenStreams); // 每次替换独立隐藏流，不能把上一轮旧字叠上去
        Assert.True(visibleStreams > 0, "扫描底图/补丁/可见原生文字流不得被标记为隐藏文字层。");
    }

    private static void AssertHiddenGlyphPositions(string path, string text, IReadOnlyList<PdfRectPt> expected,
        double pageWidth = 612, double pageHeight = 792)
    {
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(File.ReadAllBytes(path), 0);
        var glyphs = layout.Chars.Where(c => c.HasBox && !c.IsWhitespace && text.Contains(c.Text, StringComparison.Ordinal)).ToList();
        Assert.Equal(text.Length, glyphs.Count);
        for (int i = 0; i < text.Length; i++)
        {
            var glyph = Assert.Single(glyphs, c => c.Text == text[i].ToString());
            var b = expected[i];
            double centerX = (glyph.X + glyph.W / 2) * pageWidth;
            double centerY = (glyph.Y + glyph.H / 2) * pageHeight;
            Assert.InRange(centerX, b.X - 1.5, b.X + b.Width + 1.5);
            Assert.InRange(centerY, b.Y - 1.5, b.Y + b.Height + 1.5);
        }
    }

    private static void AssertRectsEqual(IReadOnlyList<PdfRectPt> expected, IReadOnlyList<PdfRectPt> actual)
    {
        Assert.Equal(expected.Count, actual.Count);
        for (int i = 0; i < expected.Count; i++)
        {
            Assert.Equal(expected[i].X, actual[i].X, 4);
            Assert.Equal(expected[i].Y, actual[i].Y, 4);
            Assert.Equal(expected[i].Width, actual[i].Width, 4);
            Assert.Equal(expected[i].Height, actual[i].Height, 4);
        }
    }

    private static void AssertGlyphPixelsPreserved(string source, string edited, IReadOnlyList<PdfRectPt> bounds,
        double pageWidth = 612, double pageHeight = 792)
    {
        foreach (int dpi in new[] { 144, 300 })
        {
            var before = PdfRenderService.RenderPageToBgra(source, 0, dpi, false, false, null, null);
            var after = PdfRenderService.RenderPageToBgra(edited, 0, dpi, false, false, null, null);
            Assert.Equal(before.Width, after.Width);
            Assert.Equal(before.Height, after.Height);
            foreach (var rect in bounds)
            {
                int changed = 0, total = 0;
                VisitPixels(before, rect, (x, y, o) =>
                {
                    int next = y * after.Stride + x * 4;
                    if (before.BgraPixels[o] != after.BgraPixels[next]
                        || before.BgraPixels[o + 1] != after.BgraPixels[next + 1]
                        || before.BgraPixels[o + 2] != after.BgraPixels[next + 2]) changed++;
                    total++;
                }, pageWidth, pageHeight);
                Assert.True(total > 0);
                Assert.True(changed == 0,
                    $"未删原字/原生文字像素必须零差异，{dpi} DPI 区域 {rect} 差异 {changed}/{total}px");
            }
        }
    }

    private static void AssertGlyphErased(string source, string edited, PdfRectPt rect,
        double pageWidth = 612, double pageHeight = 792)
    {
        foreach (int dpi in new[] { 144, 300 })
        {
            var before = PdfRenderService.RenderPageToBgra(source, 0, dpi, false, false, null, null);
            var after = PdfRenderService.RenderPageToBgra(edited, 0, dpi, false, false, null, null);
            Assert.Equal(before.Width, after.Width);
            Assert.Equal(before.Height, after.Height);
            int oldInk = 0, newInk = 0;
            VisitPixels(before, rect, (x, y, o) =>
            {
                if (Math.Min(before.BgraPixels[o], Math.Min(before.BgraPixels[o + 1], before.BgraPixels[o + 2])) < 160) oldInk++;
                int next = y * after.Stride + x * 4;
                if (Math.Min(after.BgraPixels[next], Math.Min(after.BgraPixels[next + 1], after.BgraPixels[next + 2])) < 160) newInk++;
            }, pageWidth, pageHeight);
            Assert.True(oldInk > 20, $"合成原字必须真实存在，{dpi} DPI 区域 {rect} 原墨迹 {oldInk}px");
            Assert.True(newInk == 0, $"选中字不得残留暗墨迹，{dpi} DPI 区域 {rect} 原 {oldInk}px / 后 {newInk}px");
        }
    }

    private static void VisitPixels(RenderedBitmapData bitmap, PdfRectPt rect, Action<int, int, int> visit,
        double pageWidth = 612, double pageHeight = 792)
    {
        double sx = bitmap.Width / pageWidth, sy = bitmap.Height / pageHeight;
        int x0 = Math.Max(0, (int)Math.Floor(rect.X * sx));
        int y0 = Math.Max(0, (int)Math.Floor(rect.Y * sy));
        int x1 = Math.Min(bitmap.Width, (int)Math.Ceiling((rect.X + rect.Width) * sx));
        int y1 = Math.Min(bitmap.Height, (int)Math.Ceiling((rect.Y + rect.Height) * sy));
        for (int y = y0; y < y1; y++)
            for (int x = x0; x < x1; x++) visit(x, y, y * bitmap.Stride + x * 4);
    }

    [Fact]
    public void ScannedBlock_CloneForDraftAndResetToOriginal_PreservesIndependentState()
    {
        var src = MakeScannedPdf("clone.pdf");
        var blocks = PdfTextEditService.ExtractEditableBlocks(src, 0);
        Assert.NotEmpty(blocks);

        var orig = blocks[0].CloneForDraft();
        blocks[0].EditedText = "Changed12345";
        blocks[0].FontSize = 33;
        blocks[0].EditedBoundsDisplay = blocks[0].EditedBoundsDisplay with { X = blocks[0].EditedBoundsDisplay.X + 40 };

        Assert.Equal(orig.OriginalText, orig.EditedText);
        Assert.NotEqual(orig.FontSize, blocks[0].FontSize);

        blocks[0].ResetToOriginal();
        Assert.False(blocks[0].IsModified);
        Assert.Equal(orig.OriginalText, blocks[0].EditedText);
        Assert.Equal(orig.FontSize, blocks[0].FontSize, 1);
    }

    [ScannedInvoiceFact]
    public void RealProformaInvoice_WindowsOcrEditAndSave_RetainsSearchabilityAndStamp()
    {
        // 缺少未分发的私有样张由 FactAttribute 显式 skip；已配置但路径错误绝不回退成假通过。
        var configured = Environment.GetEnvironmentVariable("GERBEE_TEST_INVOICE");
        var candidate = configured is null
            ? Path.Combine(AppContext.BaseDirectory, "sample_invoice.pdf")
            : configured;
        Assert.True(File.Exists(candidate), configured is null
            ? $"默认发票样张不存在：{candidate}。如需执行真实样张回归，请设置 GERBEE_TEST_INVOICE。"
            : $"GERBEE_TEST_INVOICE 已配置，但文件不存在或路径无效：{candidate}");

        var localCopy = Path.Combine(_workDir, "invoice_src.pdf");
        File.Copy(candidate, localCopy, overwrite: true);

        var (blocks, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(localCopy, 0);
        Assert.True(info.IsScannedPage);
        Assert.True(blocks.Count >= 20, $"真实发票应至少识别 20 行，实际 {blocks.Count}");

        int modifiedCount = 0;
        foreach (var b in blocks)
        {
            if (b.OriginalText.Contains("INVOICE") && b.OriginalText.Trim() == "INVOICE")
            {
                b.EditedText = "PROFORMA INVOICE";
                modifiedCount++;
            }
            else if (b.OriginalText.Contains("USD838") || b.OriginalText.Contains("USD 838"))
            {
                b.EditedText = b.OriginalText.Replace("USD838", "USD960").Replace("USD 838", "USD 960");
                modifiedCount++;
            }
        }
        Assert.True(modifiedCount >= 2, $"应修改到标题和金额行，实际修改 {modifiedCount} 处");

        var outPdf = Path.Combine(_workDir, "invoice_edited_win.pdf");
        PdfTextEditService.ApplyEdits(localCopy, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = blocks }, removeUnderlyingText: false, outPdf);

        Assert.NotEmpty(PdfRenderService.SearchText(outPdf, "PROFORMA INVOICE"));
        Assert.True(PdfRenderService.SearchText(outPdf, "960").Count >= 1, "新金额 960 必须可搜索到");

        // 未编辑印章区域像素保持不变（原样矢量保留）
        var origBmp = PdfRenderService.RenderPageToBgra(localCopy, 0, 144, false, false, null, null);
        var outBmp = PdfRenderService.RenderPageToBgra(outPdf, 0, 144, false, false, null, null);
        Assert.Equal(origBmp.Width, outBmp.Width);
        Assert.Equal(origBmp.Height, outBmp.Height);

        double sx = (double)origBmp.Width / 1234.45, sy = (double)origBmp.Height / 1778.55;
        int diff = 0, total = 0;
        for (int y = (int)(1470 * sy); y < (int)(1690 * sy); y += 2)
            for (int x = (int)(800 * sx); x < (int)(1100 * sx); x += 2)
            {
                int o = y * origBmp.Stride + x * 4;
                if (Math.Abs(origBmp.BgraPixels[o] - outBmp.BgraPixels[o]) > 20) diff++;
                total++;
            }
        double diffRatio = total > 0 ? (double)diff / total : 1;
        Assert.True(diffRatio < 0.01, $"未编辑印章区域差异率应 < 1%，实际 {diffRatio:P2}");

        var exported = Environment.GetEnvironmentVariable("GERBEE_WIN_SMOKE_OUT");
        if (!string.IsNullOrWhiteSpace(exported))
        {
            Directory.CreateDirectory(Path.GetDirectoryName(exported)!);
            File.Copy(outPdf, exported, overwrite: true);
        }
    }

    [Fact]
    public void PureDeletion_PreservesUntouchedScannedGlyphsAndRemainsSearchable()
    {
        var src = MakeScannedPdf("pure_del.pdf");
        var (blocks, info) = PdfTextEditService.ExtractEditableBlocksWithScanInfo(src, 0);
        Assert.True(info.IsScannedPage);

        var target = blocks.FirstOrDefault(b => b.OriginalText.Contains("AMOUNT") && b.OriginalText.Contains("DUE"));
        Assert.NotNull(target);

        var idx = target!.OriginalText.IndexOf("DUE", StringComparison.Ordinal);
        Assert.True(idx > 0);
        target.EditedText = target.OriginalText[..idx].TrimEnd();

        Assert.True(target.IsPureDeletionEdit, "仅删字且未改样式/位置时应命中纯删除模式");
        var patchRects = target.GetPureDeletionPatchRects(612, 792);
        Assert.NotNull(patchRects);
        Assert.NotEmpty(patchRects!);

        var origSize = target.FontSize;
        target.FontSize = origSize + 4;
        Assert.False(target.IsPureDeletionEdit, "调整字号后应走重绘模式而非纯删除");
        target.FontSize = origSize;
        Assert.True(target.IsPureDeletionEdit);

        var outPdf = Path.Combine(_workDir, "pure_del_out.pdf");
        PdfTextEditService.ApplyEdits(src, new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = blocks }, removeUnderlyingText: false, outPdf);

        Assert.NotEmpty(PdfRenderService.SearchText(outPdf, "AMOUNT"));
        Assert.Empty(PdfRenderService.SearchText(outPdf, "DUE"));

        var origBmp = PdfRenderService.RenderPageToBgra(src, 0, 144, false, false, null, null);
        var outBmp = PdfRenderService.RenderPageToBgra(outPdf, 0, 144, false, false, null, null);
        double sx = (double)origBmp.Width / 612.0, sy = (double)origBmp.Height / 792.0;

        var ob = target.OriginalBoundsDisplay;
        int untouchedDiff = 0, untouchedTotal = 0;
        int xStart = Math.Max(0, (int)(ob.X * sx));
        int xMid = Math.Min(origBmp.Width, (int)((ob.X + ob.Width * 0.48) * sx));
        int yStart = Math.Max(0, (int)(ob.Y * sy));
        int yEnd = Math.Min(origBmp.Height, (int)((ob.Y + ob.Height) * sy));
        for (int y = yStart; y < yEnd; y++)
        {
            for (int x = xStart; x < xMid; x++)
            {
                int o = y * origBmp.Stride + x * 4;
                if (Math.Abs(origBmp.BgraPixels[o] - outBmp.BgraPixels[o]) > 18) untouchedDiff++;
                untouchedTotal++;
            }
        }
        double untouchedRatio = untouchedTotal > 0 ? (double)untouchedDiff / untouchedTotal : 1.0;
        Assert.True(untouchedRatio < 0.02, $"未删原字像素应保持不变，实际差异率 {untouchedRatio:P2}");

        int origRightDark = 0, outRightDark = 0;
        int xRightStart = Math.Min(origBmp.Width, (int)((ob.X + ob.Width * 0.72) * sx));
        int xRightEnd = Math.Min(origBmp.Width, (int)((ob.X + ob.Width) * sx));
        for (int y = yStart; y < yEnd; y++)
        {
            for (int x = xRightStart; x < xRightEnd; x++)
            {
                int o = y * origBmp.Stride + x * 4;
                if (origBmp.BgraPixels[o] < 150) origRightDark++;
                if (outBmp.BgraPixels[o] < 150) outRightDark++;
            }
        }
        Assert.True(origRightDark > 30, $"原图右侧应有文字墨迹，实际 {origRightDark}");
        Assert.True(outRightDark < origRightDark * 0.15, $"被删文字应被擦除干净，原 {origRightDark} / 后 {outRightDark}");
    }

    [Theory]
    [InlineData(71)]
    [InlineData(120)]
    public void RepairBgraInPlace_SingleGlyphPatch_DoesNotProtectDHorizontalStrokes(int patchWidth)
    {
        const int originX = 40, originY = 24, patchHeight = 118;
        int width = patchWidth + originX * 2, height = patchHeight + originY * 2, stride = width * 4;
        var full = MakeWarmBackground(width, height);
        void Dark(int x, int y)
        {
            int offset = (originY + y) * stride + (originX + x) * 4;
            full[offset] = full[offset + 1] = full[offset + 2] = 25;
        }
        // 与实际 71px 宽 D 补丁相同：上下横笔都能超过旧的 max(45, width*55%) 阈值，
        // 但没有任何笔画连续延伸到补丁外，不能作为规则线保留下来。
        for (int x = 10; x < patchWidth - 10; x++)
            for (int dy = 0; dy < 3; dy++) { Dark(x, 33 + dy); Dark(x, 81 + dy); }
        for (int y = 33; y < 84; y++)
            for (int dx = 0; dx < 4; dx++) { Dark(10 + dx, y); Dark(patchWidth - 14 + dx, y); }
        var original = (byte[])full.Clone();
        var patch = CopyPatch(full, stride, originX, originY, patchWidth, patchHeight);
        Assert.True(Enumerable.Range(0, patchWidth * patchHeight).Count(i => patch[i * 4] < 160) > 300);

        ScannedTextEditSupport.RepairBgraInPlace(patch, patchWidth, patchHeight,
            full, width, height, stride, originX, originY);

        Assert.Equal(0, Enumerable.Range(0, patchWidth * patchHeight).Count(i => patch[i * 4] < 160));
        Assert.Equal(original, full);
    }

    [Theory]
    [InlineData(71, 0, false)]
    [InlineData(71, 0, true)]
    [InlineData(71, -3, false)]
    [InlineData(71, -3, true)]
    [InlineData(71, 3, false)]
    [InlineData(71, 3, true)]
    [InlineData(200, 0, false)]
    [InlineData(200, 0, true)]
    [InlineData(200, -3, false)]
    [InlineData(200, -3, true)]
    [InlineData(200, 3, false)]
    [InlineData(200, 3, true)]
    public void RepairBgraInPlace_HorizontalRule_RequiresConnectedOutsideExtension(
        int patchWidth, double degrees, bool connectedOutside)
    {
        const int originX = 40, originY = 24, patchHeight = 100;
        int width = patchWidth + originX * 2, height = patchHeight + originY * 2, stride = width * 4;
        var full = MakeWarmBackground(width, height);
        double slope = Math.Tan(degrees * Math.PI / 180);
        int Row(int x) => originY + 46 + (int)Math.Round((x - originX - patchWidth / 2.0) * slope);
        for (int x = 10; x < width - 10; x++)
        {
            // 假横笔两侧也放同轨迹暗线，但与框内横笔隔开 5px；附近有墨迹不等于框外连通。
            if (!connectedOutside && ((x >= originX && x < originX + 5)
                || (x >= originX + patchWidth - 5 && x < originX + patchWidth))) continue;
            for (int dy = 0; dy < 2; dy++)
            {
                int offset = (Row(x) + dy) * stride + x * 4;
                full[offset] = full[offset + 1] = full[offset + 2] = 25;
            }
        }
        var original = (byte[])full.Clone();
        var patch = CopyPatch(full, stride, originX, originY, patchWidth, patchHeight);
        int originalDark = Enumerable.Range(0, patchWidth * patchHeight).Count(i => patch[i * 4] < 160);
        Assert.True(originalDark > 100);

        ScannedTextEditSupport.RepairBgraInPlace(patch, patchWidth, patchHeight,
            full, width, height, stride, originX, originY);

        int darkAfter = Enumerable.Range(0, patchWidth * patchHeight).Count(i => patch[i * 4] < 160);
        Assert.Equal(connectedOutside ? originalDark : 0, darkAfter);
        if (connectedOutside)
            Assert.Equal(CopyPatch(original, stride, originX, originY, patchWidth, patchHeight), patch);
        Assert.Equal(original, full);
    }

    private static byte[] MakeWarmBackground(int width, int height)
    {
        var full = new byte[width * height * 4];
        for (int offset = 0; offset < full.Length; offset += 4)
        {
            full[offset] = 242; full[offset + 1] = 246; full[offset + 2] = 248; full[offset + 3] = 255;
        }
        return full;
    }

    private static byte[] CopyPatch(byte[] full, int stride, int x, int y, int width, int height)
    {
        var patch = new byte[width * height * 4];
        for (int row = 0; row < height; row++)
            Buffer.BlockCopy(full, (y + row) * stride + x * 4, patch, row * width * 4, width * 4);
        return patch;
    }

    [Fact]
    public void RepairBgraInPlace_DoesNotLeaveVerticalStripesAndProtectsTiltedRule()
    {
        int fw = 300, fh = 120, fstride = fw * 4;
        var full = new byte[fh * fstride];
        for (int i = 0; i < full.Length; i += 4)
        {
            full[i] = 242; full[i + 1] = 246; full[i + 2] = 248; full[i + 3] = 255;
        }
        void SetDark(int x, int y)
        {
            if (x < 0 || x >= fw || y < 0 || y >= fh) return;
            int o = y * fstride + x * 4;
            full[o] = 25; full[o + 1] = 25; full[o + 2] = 25; full[o + 3] = 255;
        }

        for (int x = 20; x < 280; x++) { SetDark(x, 14); SetDark(x, 15); }
        for (int y = 108; y <= 113; y++) for (int x = 50; x < 200; x++) SetDark(x, y);

        for (int y = 32; y <= 68; y++)
        {
            for (int x = 60; x <= 64; x++) SetDark(x, y);
            for (int x = 84; x <= 88; x++) SetDark(x, y);
        }

        for (int x = 20; x < 280; x++)
        {
            int y = 88 + (int)Math.Round(4.0 * (x - 20) / 260.0);
            SetDark(x, y);
            SetDark(x, y + 1);
        }

        int px0 = 40, py0 = 24, pw = 200, ph = 74;
        var patch = new byte[pw * ph * 4];
        for (int y = 0; y < ph; y++) Buffer.BlockCopy(full, (py0 + y) * fstride + px0 * 4, patch, y * pw * 4, pw * 4);

        ScannedTextEditSupport.RepairBgraInPlace(patch, pw, ph, full, fw, fh, fstride, px0, py0);

        int residue = 0;
        for (int y = 8; y <= 44; y++)
        {
            for (int x = 20; x <= 24; x++) if (patch[(y * pw + x) * 4] < 160) residue++;
            for (int x = 44; x <= 48; x++) if (patch[(y * pw + x) * 4] < 160) residue++;
        }
        Assert.True(residue < 10, $"字形竖笔画不应留下竖条残影，实际残留 {residue}px");

        int rulePreserved = 0;
        for (int lx = 10; lx < pw - 10; lx += 2)
        {
            int fx = px0 + lx;
            int fy = 88 + (int)Math.Round(4.0 * (fx - 20) / 260.0);
            int ly = fy - py0;
            bool hasDark = false;
            for (int dy = -1; dy <= 2; dy++)
            {
                if (ly + dy >= 0 && ly + dy < ph && patch[((ly + dy) * pw + lx) * 4] < 160)
                {
                    hasDark = true;
                    break;
                }
            }
            if (hasDark) rulePreserved++;
        }
        Assert.True(rulePreserved > 70, $"微倾表格横线应被保护，实际保留采样点 {rulePreserved}");
    }
}

/// <summary>
/// xUnit v2 原生发现阶段 skip：私有发票不随仓库分发，普通 CI 应显示 Skipped，不能 silent return。
/// 只要显式配置过 GERBEE_TEST_INVOICE 就执行方法，由其中的 Assert 报告无效路径。
/// </summary>
[AttributeUsage(AttributeTargets.Method, AllowMultiple = false)]
public sealed class ScannedInvoiceFactAttribute : FactAttribute
{
    public ScannedInvoiceFactAttribute()
    {
        var configured = Environment.GetEnvironmentVariable("GERBEE_TEST_INVOICE");
        if (configured is null
            && !File.Exists(Path.Combine(AppContext.BaseDirectory, "sample_invoice.pdf")))
        {
            Skip = "未配置 GERBEE_TEST_INVOICE，且测试输出目录没有未分发的私有 sample_invoice.pdf。";
        }
    }
}
