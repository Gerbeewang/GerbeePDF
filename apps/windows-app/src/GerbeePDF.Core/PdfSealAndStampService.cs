// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

public enum StraddleEdge
{
    Left,
    Right,
    Top
}

public enum StampPositionPreset
{
    TopLeft, TopCenter, TopRight,
    MiddleLeft, Center, MiddleRight,
    BottomLeft, BottomCenter, BottomRight
}

public enum KeywordSide
{
    Right,
    Below,
    Left,
    Overlay
}

public sealed record StraddleSealOptions(
    string SealImagePath,
    StraddleEdge Edge = StraddleEdge.Right,
    double WidthPt = 40 * PdfLengthUnitExtensions.PointsPerMm,
    double HeightPt = 40 * PdfLengthUnitExtensions.PointsPerMm,
    double OffsetPt = 5 * PdfLengthUnitExtensions.PointsPerMm,
    IReadOnlyList<int>? PageIndices = null);

public sealed record StampPlacement(
    string SealImagePath,
    StampPositionPreset Position = StampPositionPreset.BottomRight,
    double MarginPt = 15 * PdfLengthUnitExtensions.PointsPerMm,
    double SizePt = 40 * PdfLengthUnitExtensions.PointsPerMm,
    PdfRectPt? AbsoluteRect = null,
    string? Keyword = null,
    KeywordSide KeywordSide = KeywordSide.Right,
    double KeywordGapPt = 5 * PdfLengthUnitExtensions.PointsPerMm,
    double Opacity = 0.92);

public sealed record BatchStampItemResult(string InputPath, string? OutputPath, int StampedPages, string? Error);

/// <summary>
/// 骑缝章（#8）与批量盖章（#15）服务：透明 PNG 保持、九宫格/绝对坐标/关键词定位、多章与单文件失败不中断批量。
/// </summary>
public static class PdfSealAndStampService
{
    public static List<int> ResolvePageSelector(string? spec, int totalPages)
    {
        if (totalPages <= 0) return [];
        var s = (spec ?? "last").Trim().ToLowerInvariant();
        return s switch
        {
            "all" or "全部" => Enumerable.Range(0, totalPages).ToList(),
            "first" or "首页" => [0],
            "last" or "末页" => [totalPages - 1],
            "odd" or "奇数" => Enumerable.Range(0, totalPages).Where(i => i % 2 == 0).ToList(),
            "even" or "偶数" => Enumerable.Range(0, totalPages).Where(i => i % 2 == 1).ToList(),
            _ => PageRangeParser.ParseIndices(s).Where(i => i >= 0 && i < totalPages).Distinct().OrderBy(i => i).ToList()
        };
    }

    public static StampPositionPreset ParsePosition(string? raw) => (raw ?? "bottom-right").Trim().ToLowerInvariant() switch
    {
        "top-left" => StampPositionPreset.TopLeft,
        "top-center" => StampPositionPreset.TopCenter,
        "top-right" => StampPositionPreset.TopRight,
        "middle-left" or "left" => StampPositionPreset.MiddleLeft,
        "center" => StampPositionPreset.Center,
        "middle-right" or "right" => StampPositionPreset.MiddleRight,
        "bottom-left" => StampPositionPreset.BottomLeft,
        "bottom-center" => StampPositionPreset.BottomCenter,
        _ => StampPositionPreset.BottomRight
    };

    private static BitmapSource LoadSealBitmap(string path)
    {
        if (!File.Exists(path)) throw new FileNotFoundException("未找到章图文件。", path);
        var bytes = File.ReadAllBytes(path);
        using var ms = new MemoryStream(bytes);
        var dec = BitmapDecoder.Create(ms, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        BitmapSource src = dec.Frames[0];
        if (src.Format != PixelFormats.Pbgra32 && src.Format != PixelFormats.Bgra32)
        {
            src = new FormatConvertedBitmap(src, PixelFormats.Bgra32, null, 0);
        }
        src.Freeze();
        return src;
    }

    private static byte[] EncodePng(BitmapSource bmp)
    {
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(bmp));
        using var ms = new MemoryStream();
        enc.Save(ms);
        return ms.ToArray();
    }

    public static int ApplyStraddleSeal(string inputPath, string outputPath, StraddleSealOptions options, string? password = null)
    {
        var seal = LoadSealBitmap(options.SealImagePath);
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        var total = doc.PageCount;
        var targets = options.PageIndices is { Count: > 0 }
            ? options.PageIndices.Where(i => i >= 0 && i < total).Distinct().OrderBy(i => i).ToList()
            : Enumerable.Range(0, total).ToList();
        if (targets.Count == 0) throw new PdfEngineException("未选择有效的骑缝章页面。");

        var n = targets.Count;
        var pxW = seal.PixelWidth;
        var pxH = seal.PixelHeight;
        var streams = new List<MemoryStream>();
        try
        {
            for (var k = 0; k < n; k++)
            {
                var pIdx = targets[k];
                var page = doc.Pages[pIdx];
                var pw = page.Width.Point;
                var ph = page.Height.Point;

                int cx, cy, cw, ch;
                XRect drawRect;
                if (options.Edge == StraddleEdge.Top)
                {
                    // 顶部装订边：按高方向切 n 段
                    var y0 = (int)Math.Floor((double)k * pxH / n);
                    var y1 = (int)Math.Ceiling((double)(k + 1) * pxH / n);
                    cx = 0; cw = pxW;
                    cy = Math.Clamp(y0, 0, pxH - 1);
                    ch = Math.Clamp(Math.Max(1, y1 - cy), 1, pxH - cy);
                    var sliceH = options.HeightPt / n;
                    drawRect = new XRect((pw - options.WidthPt) / 2.0, options.OffsetPt, options.WidthPt, sliceH);
                }
                else
                {
                    // 左/右装订边：按宽方向切 n 段
                    var x0 = (int)Math.Floor((double)k * pxW / n);
                    var x1 = (int)Math.Ceiling((double)(k + 1) * pxW / n);
                    cy = 0; ch = pxH;
                    cx = Math.Clamp(x0, 0, pxW - 1);
                    cw = Math.Clamp(Math.Max(1, x1 - cx), 1, pxW - cx);
                    var sliceW = options.WidthPt / n;
                    var dx = options.Edge == StraddleEdge.Left ? options.OffsetPt : (pw - options.OffsetPt - sliceW);
                    drawRect = new XRect(dx, (ph - options.HeightPt) / 2.0, sliceW, options.HeightPt);
                }

                var crop = new CroppedBitmap(seal, new System.Windows.Int32Rect(cx, cy, cw, ch));
                var pngBytes = EncodePng(crop);
                var ms = new MemoryStream(pngBytes);
                streams.Add(ms);

                using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
                using var ximg = XImage.FromStream(ms);
                gfx.DrawImage(ximg, drawRect);
            }

            PdfDocumentOperations.SaveAtomically(doc, outputPath);
            return n;
        }
        finally
        {
            foreach (var ms in streams) ms.Dispose();
        }
    }

    public static XRect ComputeStampRectX(double pageW, double pageH, StampPlacement p, int pageIndex, string inputPath, string? password)
    {
        var aspect = 1.0;
        if (File.Exists(p.SealImagePath))
        {
            try
            {
                var bmp = LoadSealBitmap(p.SealImagePath);
                if (bmp.PixelWidth > 0 && bmp.PixelHeight > 0) aspect = (double)bmp.PixelHeight / bmp.PixelWidth;
            }
            catch { }
        }
        var w = Math.Max(8, p.SizePt);
        var h = Math.Max(8, w * aspect);

        if (p.AbsoluteRect is not null)
        {
            // PDF 左下角原点转 XGraphics 左上角
            var r = p.AbsoluteRect;
            return new XRect(r.X, pageH - r.Y - r.Height, r.Width, r.Height);
        }

        if (!string.IsNullOrWhiteSpace(p.Keyword))
        {
            var hits = PdfRenderService.SearchText(inputPath, p.Keyword, password)
                .Where(hit => hit.PageIndex == pageIndex && hit.Bounds.Count > 0)
                .ToList();
            if (hits.Count > 0)
            {
                var b = hits[0].Bounds[0];
                // SearchText 返回 PDF 左下角原点 rect
                var topY = pageH - b.Y - b.Height;
                return p.KeywordSide switch
                {
                    KeywordSide.Left => new XRect(b.X - p.KeywordGapPt - w, topY + (b.Height - h) / 2.0, w, h),
                    KeywordSide.Below => new XRect(b.X, topY + b.Height + p.KeywordGapPt, w, h),
                    KeywordSide.Overlay => new XRect(b.X + (b.Width - w) / 2.0, topY + (b.Height - h) / 2.0, w, h),
                    _ => new XRect(b.X + b.Width + p.KeywordGapPt, topY + (b.Height - h) / 2.0, w, h)
                };
            }
        }

        var m = Math.Max(0, p.MarginPt);
        double x = p.Position switch
        {
            StampPositionPreset.TopLeft or StampPositionPreset.MiddleLeft or StampPositionPreset.BottomLeft => m,
            StampPositionPreset.TopCenter or StampPositionPreset.Center or StampPositionPreset.BottomCenter => (pageW - w) / 2.0,
            _ => pageW - m - w
        };
        double y = p.Position switch
        {
            StampPositionPreset.TopLeft or StampPositionPreset.TopCenter or StampPositionPreset.TopRight => m,
            StampPositionPreset.MiddleLeft or StampPositionPreset.Center or StampPositionPreset.MiddleRight => (pageH - h) / 2.0,
            _ => pageH - m - h
        };
        return new XRect(x, y, w, h);
    }

    public static int ApplyStamp(string inputPath, string outputPath, IReadOnlyList<StampPlacement> placements, IReadOnlyList<int> pageIndices, string? password = null)
    {
        if (placements.Count == 0) throw new PdfEngineException("未提供任何签章配置。");
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        var targets = pageIndices.Where(i => i >= 0 && i < doc.PageCount).Distinct().OrderBy(i => i).ToList();
        if (targets.Count == 0) throw new PdfEngineException("未匹配到需要盖章的页面。");

        var streams = new List<MemoryStream>();
        try
        {
            var cached = new List<(StampPlacement P, byte[] Png)>();
            foreach (var pl in placements)
            {
                cached.Add((pl, EncodePng(LoadSealBitmap(pl.SealImagePath))));
            }

            foreach (var pIdx in targets)
            {
                var page = doc.Pages[pIdx];
                var pw = page.Width.Point;
                var ph = page.Height.Point;
                using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
                foreach (var (pl, png) in cached)
                {
                    var rect = ComputeStampRectX(pw, ph, pl, pIdx, inputPath, password);
                    var ms = new MemoryStream(png);
                    streams.Add(ms);
                    using var ximg = XImage.FromStream(ms);
                    gfx.DrawImage(ximg, rect);
                }
            }

            PdfDocumentOperations.SaveAtomically(doc, outputPath);
            return targets.Count;
        }
        finally
        {
            foreach (var ms in streams) ms.Dispose();
        }
    }

    public static List<BatchStampItemResult> ApplyBatch(
        IReadOnlyList<string> inputPaths,
        string outputDirectory,
        IReadOnlyList<StampPlacement> placements,
        string pageSelector = "last",
        bool overwrite = false,
        string? password = null,
        Action<double>? progress = null)
    {
        Directory.CreateDirectory(outputDirectory);
        var results = new List<BatchStampItemResult>();
        for (var i = 0; i < inputPaths.Count; i++)
        {
            var src = inputPaths[i];
            try
            {
                var total = PdfRenderService.GetPageCount(src, password);
                var pages = ResolvePageSelector(pageSelector, total);
                var name = Path.GetFileNameWithoutExtension(src);
                var outPath = overwrite
                    ? Path.Combine(outputDirectory, Path.GetFileName(src))
                    : OutputNaming.UniqueFilePath(outputDirectory, $"{name}-盖章", "pdf");
                var stamped = ApplyStamp(src, outPath, placements, pages, password);
                results.Add(new BatchStampItemResult(src, outPath, stamped, null));
            }
            catch (Exception ex)
            {
                results.Add(new BatchStampItemResult(src, null, 0, ex.Message));
            }
            progress?.Invoke((double)(i + 1) / Math.Max(1, inputPaths.Count));
        }
        return results;
    }
}
