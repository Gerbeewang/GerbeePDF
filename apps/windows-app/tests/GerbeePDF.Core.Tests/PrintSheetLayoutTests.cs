// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using Xunit;

namespace GerbeePDF.Core.Tests;

public sealed class PrintSheetLayoutTests
{
    private static List<PageDimensionInfo> PortraitDims(int count)
        => Enumerable.Range(0, count).Select(_ => new PageDimensionInfo(595.28, 841.89)).ToList();

    [Fact]
    public void ResolveGridAndAutoOrientationMatchMacOSPanel()
    {
        var portrait = new PageDimensionInfo(595.28, 841.89);
        var landscape = new PageDimensionInfo(841.89, 595.28);

        // 1 页：保持源方向
        Assert.False(PrintSheetLayout.ResolveSheetLandscape(new PrintSheetOptions(PagesPerSheet: 1), portrait));
        Assert.True(PrintSheetLayout.ResolveSheetLandscape(new PrintSheetOptions(PagesPerSheet: 1), landscape));

        // 2 页 / 6 页：自动模式翻转纸张方向（竖版 2 页自动并排在横版纸上）
        Assert.True(PrintSheetLayout.ResolveSheetLandscape(new PrintSheetOptions(PagesPerSheet: 2), portrait));
        Assert.Equal((2, 1), PrintSheetLayout.ResolveGrid(2, true));
        Assert.False(PrintSheetLayout.ResolveSheetLandscape(new PrintSheetOptions(PagesPerSheet: 2), landscape));
        Assert.Equal((1, 2), PrintSheetLayout.ResolveGrid(2, false));

        Assert.True(PrintSheetLayout.ResolveSheetLandscape(new PrintSheetOptions(PagesPerSheet: 6), portrait));
        Assert.Equal((3, 2), PrintSheetLayout.ResolveGrid(6, true));
        Assert.Equal((2, 3), PrintSheetLayout.ResolveGrid(6, false));

        // 4 / 9 / 16 保持方阵
        Assert.Equal((2, 2), PrintSheetLayout.ResolveGrid(4, false));
        Assert.Equal((3, 3), PrintSheetLayout.ResolveGrid(9, true));
        Assert.Equal((4, 4), PrintSheetLayout.ResolveGrid(16, false));
    }

    [Fact]
    public void LayoutDirectionsPlacePagesInExpectedOrder()
    {
        var dims = PortraitDims(4);

        var ltr = PrintSheetLayout.BuildSheets(dims, new PrintSheetOptions(
            PagesPerSheet: 4, LayoutDirection: PrintLayoutDirection.LeftToRightTopToBottom))[0];
        Assert.Equal([(0, 0), (0, 1), (1, 0), (1, 1)], ltr.Cells.Select(c => (c.Row, c.Column)).ToList());

        var rtl = PrintSheetLayout.BuildSheets(dims, new PrintSheetOptions(
            PagesPerSheet: 4, LayoutDirection: PrintLayoutDirection.RightToLeftTopToBottom))[0];
        Assert.Equal([(0, 1), (0, 0), (1, 1), (1, 0)], rtl.Cells.Select(c => (c.Row, c.Column)).ToList());

        var ttbLtr = PrintSheetLayout.BuildSheets(dims, new PrintSheetOptions(
            PagesPerSheet: 4, LayoutDirection: PrintLayoutDirection.TopToBottomLeftToRight))[0];
        Assert.Equal([(0, 0), (1, 0), (0, 1), (1, 1)], ttbLtr.Cells.Select(c => (c.Row, c.Column)).ToList());

        var ttbRtl = PrintSheetLayout.BuildSheets(dims, new PrintSheetOptions(
            PagesPerSheet: 4, LayoutDirection: PrintLayoutDirection.TopToBottomRightToLeft))[0];
        Assert.Equal([(0, 1), (1, 1), (0, 0), (1, 0)], ttbRtl.Cells.Select(c => (c.Row, c.Column)).ToList());
    }

    [Fact]
    public void RangeSelectionParityOrderExcludedAndCopiesWorkTogether()
    {
        var dims = PortraitDims(10);
        var opts = new PrintSheetOptions(
            SelectionMode: PrintPageSelectionMode.Range,
            RangeFrom: 1,
            RangeTo: 8,
            PagesPerSheet: 2,
            ParityFilter: PrintParityFilter.OddOnly,
            PageOrder: PrintPageOrder.Reverse);

        // 1..8 -> 4 张纸（索引 0,1,2,3），仅奇数张 -> [0, 2]，逆序 -> [2, 0]
        var preview = PrintSheetLayout.BuildSheets(dims, opts, includeExcluded: true);
        Assert.Equal([2, 0], preview.Select(s => s.SheetIndex).ToList());

        // 跳过 sheetIndex 2 -> 仅剩 [0]
        var printable = PrintSheetLayout.BuildSheets(dims, opts, excludedSheetIndices: new HashSet<int> { 2 }, includeExcluded: false);
        Assert.Single(printable);
        Assert.Equal(0, printable[0].SheetIndex);

        // 逐份与非逐份展开
        var twoSheets = PrintSheetLayout.BuildSheets(PortraitDims(2), new PrintSheetOptions(PagesPerSheet: 1));
        Assert.Equal([0, 1, 0, 1], PrintSheetLayout.ExpandCopies(twoSheets, 2, collate: true).Select(s => s.SheetIndex).ToList());
        Assert.Equal([0, 0, 1, 1], PrintSheetLayout.ExpandCopies(twoSheets, 2, collate: false).Select(s => s.SheetIndex).ToList());
    }

    [Fact]
    public void BorderStrokesAndSummaryTextMatchOptions()
    {
        Assert.Empty(PrintSheetLayout.GetBorderStrokes(PrintBorderStyle.None));
        Assert.Single(PrintSheetLayout.GetBorderStrokes(PrintBorderStyle.SingleHairline));
        Assert.Single(PrintSheetLayout.GetBorderStrokes(PrintBorderStyle.SingleThick));
        Assert.Equal(2, PrintSheetLayout.GetBorderStrokes(PrintBorderStyle.DoubleHairline).Count);
        Assert.Equal(2, PrintSheetLayout.GetBorderStrokes(PrintBorderStyle.DoubleThick).Count);

        var opts = new PrintSheetOptions(
            PagesPerSheet: 4,
            BorderStyle: PrintBorderStyle.DoubleHairline,
            ReverseOrientation: true,
            FlipHorizontally: true);
        var summary = PrintSheetLayout.BuildLayoutSummary(opts);
        Assert.Contains("每张 4 页", summary);
        Assert.Contains("双细线", summary);
        Assert.Contains("颠倒方向", summary);
        Assert.Contains("水平翻转", summary);
    }

    [Fact]
    public void ExportToPdfProducesExpectedSheetsAndTransforms()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"gerbee-printlayout-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var src = Path.Combine(dir, "src.pdf");
            var outPdf = Path.Combine(dir, "out.pdf");
            using (var doc = new PdfDocument())
            {
                for (var i = 0; i < 6; i++)
                {
                    var p = doc.AddPage();
                    p.Width = XUnit.FromPoint(595.28);
                    p.Height = XUnit.FromPoint(841.89);
                    using var gfx = XGraphics.FromPdfPage(p);
                    gfx.DrawRectangle(i % 2 == 0 ? XBrushes.RoyalBlue : XBrushes.OrangeRed, 20, 20, 200, 120);
                }
                doc.Save(src);
            }

            var opts = new PrintSheetOptions(
                PaperSpec: "a4",
                Orientation: PrintOrientationMode.Auto,
                PagesPerSheet: 4,
                LayoutDirection: PrintLayoutDirection.TopToBottomRightToLeft,
                BorderStyle: PrintBorderStyle.SingleThick,
                ReverseOrientation: true,
                FlipHorizontally: true,
                Copies: 2,
                Collate: true);

            PrintSheetLayout.ExportToPdf(src, outPdf, opts);
            Assert.True(File.Exists(outPdf));
            // 6 页 / 4 = 2 张纸，2 份 = 4 页
            Assert.Equal(4, PdfRenderService.GetPageCount(outPdf));
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void GetAllPageDimensionsFromBytesMatchesPerPageDimensions()
    {
        using var ms = new MemoryStream();
        using (var doc = new PdfDocument())
        {
            var p1 = doc.AddPage();
            p1.Width = XUnit.FromPoint(595.28);
            p1.Height = XUnit.FromPoint(841.89);
            var p2 = doc.AddPage();
            p2.Width = XUnit.FromPoint(841.89);
            p2.Height = XUnit.FromPoint(595.28);
            doc.Save(ms, closeStream: false);
        }

        var bytes = ms.ToArray();
        var all = PdfRenderService.GetAllPageDimensions(bytes);
        Assert.Equal(2, all.Count);
        for (var i = 0; i < all.Count; i++)
        {
            var single = PdfRenderService.GetPageDimensions(bytes, i);
            Assert.Equal(single.WidthPt, all[i].WidthPt, precision: 2);
            Assert.Equal(single.HeightPt, all[i].HeightPt, precision: 2);
        }
    }
}
