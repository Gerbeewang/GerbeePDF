// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// 压缩与精确目标体积性能回归测试（防止回退到「每页重开 PDFium」或「每轮二分重渲染整本」的慢实现）。
/// </summary>
public sealed class CompressionPerformanceTests : IDisposable
{
    private readonly string _dir;

    public CompressionPerformanceTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), $"gerbee-comp-perf-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    private string CreateLargeScanLikePdf(int pages = 16, int w = 1100, int h = 1500)
    {
        var path = Path.Combine(_dir, "scan.pdf");
        WindowsCjkFontResolver.EnsureRegistered();
        using var doc = new PdfDocument();
        var rng = new Random(12345);
        // 预生成几张高细节位图，循环嵌入以模拟扫描件
        var jpegs = new List<byte[]>();
        for (var k = 0; k < 3; k++)
        {
            var bgra = new byte[w * h * 4];
            for (var y = 0; y < h; y++)
            {
                for (var x = 0; x < w; x++)
                {
                    var o = y * w * 4 + x * 4;
                    var band = (y / 4 + x / 6 + k) % 7;
                    byte v = band < 2 ? (byte)rng.Next(20, 80) : (byte)rng.Next(170, 250);
                    bgra[o] = v;
                    bgra[o + 1] = v;
                    bgra[o + 2] = v;
                    bgra[o + 3] = 255;
                }
            }
            var bs = BitmapSource.Create(w, h, 96, 96, System.Windows.Media.PixelFormats.Bgra32, null, bgra, w * 4);
            bs.Freeze();
            var enc = new JpegBitmapEncoder { QualityLevel = 95 };
            enc.Frames.Add(BitmapFrame.Create(bs));
            using var ms = new MemoryStream();
            enc.Save(ms);
            jpegs.Add(ms.ToArray());
        }

        var streams = new List<MemoryStream>();
        for (var i = 0; i < pages; i++)
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(595);
            page.Height = XUnit.FromPoint(842);
            var s = new MemoryStream(jpegs[i % jpegs.Count]);
            streams.Add(s);
            using var gfx = XGraphics.FromPdfPage(page);
            using var img = XImage.FromStream(s);
            gfx.DrawImage(img, 0, 0, page.Width.Point, page.Height.Point);
        }
        doc.Save(path);
        foreach (var s in streams) s.Dispose();
        Assert.True(new FileInfo(path).Length > 500_000);
        return path;
    }

    [Fact]
    public void Compress_Presets_AreFastAndReachTargets()
    {
        var src = CreateLargeScanLikePdf(16);
        var sw = Stopwatch.StartNew();
        var balancedOut = Path.Combine(_dir, "balanced.pdf");
        var r = PdfDocumentOperations.Compress(new CompressionRequest(src, balancedOut, CompressionPreset.Balanced, KeepTextLayer: true));
        sw.Stop();

        Assert.Equal(16, r.PageCount);
        Assert.True(sw.Elapsed.TotalSeconds < 25, $"16 页预设压缩耗时 {sw.Elapsed.TotalSeconds:F1}s 过长");
        Assert.True(r.CompressedBytes > 0);

        var target = (long)(r.CompressedBytes * 0.7);
        var exactOut = Path.Combine(_dir, "exact.pdf");
        sw.Restart();
        var sr = PdfSizeTargetSolver.Solve(src, exactOut, new SizeTargetOptions(target, TolerancePercent: 2.0, StrictBelow: false, KeepTextLayer: true));
        sw.Stop();

        Assert.True(sw.Elapsed.TotalSeconds < 30, $"16 页精确压缩耗时 {sw.Elapsed.TotalSeconds:F1}s 过长");
        Assert.True(sr.ReachedTarget, $"精确压缩未命中 ±2%: final={sr.FinalBytes}, target={target}, msg={sr.Message}");
        Assert.Equal(16, PdfRenderService.GetPageCount(exactOut, null));
        Assert.InRange(sr.ErrorPercent, -2.2, 2.2);
    }

    [Fact]
    public void RasterizeCompress_KeepsSearchableTextAndPageOrder()
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var src = Path.Combine(_dir, "text.pdf");
        using (var doc = new PdfDocument())
        {
            for (var i = 1; i <= 8; i++)
            {
                var page = doc.AddPage();
                page.Width = XUnit.FromPoint(595);
                page.Height = XUnit.FromPoint(842);
                using var gfx = XGraphics.FromPdfPage(page);
                var font = new XFont(WindowsCjkFontResolver.SansFamily, 14, XFontStyleEx.Regular, new XPdfFontOptions(PdfFontEncoding.Unicode));
                gfx.DrawString($"CompressToken{i} verification line", font, XBrushes.Black, new XPoint(40, 120));
                gfx.DrawString("Second line of searchable text content for compression test", font, XBrushes.Black, new XPoint(40, 150));
            }
            doc.Save(src);
        }

        var outPath = Path.Combine(_dir, "raster_text.pdf");
        PdfDocumentOperations.RasterizeCompress(File.ReadAllBytes(src), 96, 0.65, outPath, keepTextLayer: true, password: null);

        Assert.Equal(8, PdfRenderService.GetPageCount(outPath, null));
        for (var i = 1; i <= 8; i++)
        {
            var hits = PdfRenderService.SearchText(outPath, $"CompressToken{i}");
            Assert.NotEmpty(hits);
            Assert.Equal(i - 1, hits[0].PageIndex);
        }
    }

    [Fact]
    public void SizeTargetSolver_StrictBelow_DoesNotExceedTarget()
    {
        var src = CreateLargeScanLikePdf(10, 900, 1200);
        var outPath = Path.Combine(_dir, "strict.pdf");
        var sr = PdfSizeTargetSolver.Solve(src, outPath, new SizeTargetOptions(900 * 1024, StrictBelow: true, KeepTextLayer: false));
        Assert.True(sr.FinalBytes > 0);
        if (!sr.KeptOriginal && sr.ReachedTarget)
        {
            Assert.True(sr.FinalBytes <= 900 * 1024, $"严格模式超限：{sr.FinalBytes} > 921600");
        }
    }
}
