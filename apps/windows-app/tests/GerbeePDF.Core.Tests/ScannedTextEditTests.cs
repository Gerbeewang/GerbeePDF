// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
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
    private string MakeScannedPdf(string fileName, bool withNativeFooter = false)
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

            DrawLineOnDc(dc, "INVOICE", 255, 46, 26, false, scale);
            DrawLineOnDc(dc, "AMOUNT DUE", 75, 154, 20, true, scale);
            DrawLineOnDc(dc, "USD 1280.50", 395, 154, 20, false, scale);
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

    [Fact]
    public void RealProformaInvoice_WindowsOcrEditAndSave_RetainsSearchabilityAndStamp()
    {
        // 优先取环境变量指定路径，或测试输出目录中的样张；不存在时跳过（CI 无此用户私有文件）
        var candidate = Environment.GetEnvironmentVariable("GERBEE_TEST_INVOICE");
        if (string.IsNullOrWhiteSpace(candidate) || !File.Exists(candidate))
        {
            candidate = Path.Combine(AppContext.BaseDirectory, "sample_invoice.pdf");
        }
        if (!File.Exists(candidate)) return;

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
