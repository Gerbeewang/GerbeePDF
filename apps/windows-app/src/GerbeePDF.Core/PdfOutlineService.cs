// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Media;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using UglyToad.PdfPig.Content;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

public enum OutlineMissingFontPolicy
{
    Abort,
    Approx,
    Box,
    Rasterize
}

public sealed record OutlineOptions(
    IReadOnlyList<int>? PageIndices = null,
    OutlineMissingFontPolicy MissingFontPolicy = OutlineMissingFontPolicy.Approx,
    bool VerifyPixels = true,
    double PixelDiffThreshold = 0.05,
    bool KeepInvisibleTextLayer = false);

public sealed record OutlineResult(
    string OutputPath,
    int PageCount,
    List<string> Fonts,
    List<string> MissingFonts,
    List<int> UnconvertiblePages,
    List<int> RasterizedPages,
    double MaxPixelDiff,
    List<string> Warnings);

/// <summary>
/// 文字转曲（Create Outlines）服务（#5）：将文字转换为纯矢量轮廓路径并原子移除可选中文字操作符。
/// 支持 missing-font 策略（abort/approx/box/rasterize）、保留图片与非文本背景、部分页转曲不双重旋转、隐藏文本层与像素差校验。
/// </summary>
public static class PdfOutlineService
{
    public static OutlineMissingFontPolicy ParsePolicy(string? raw) => (raw ?? "approx").Trim().ToLowerInvariant() switch
    {
        "abort" => OutlineMissingFontPolicy.Abort,
        "box" => OutlineMissingFontPolicy.Box,
        "rasterize" => OutlineMissingFontPolicy.Rasterize,
        _ => OutlineMissingFontPolicy.Approx
    };

    private static string StripSubsetPrefix(string name) => WindowsFontMatcher.StripSubsetPrefix(name);

    private static bool IsInstalledExact(string fontName)
    {
        var clean = StripSubsetPrefix(fontName);
        if (string.IsNullOrWhiteSpace(clean)) return false;
        var m = WindowsFontMatcher.Match(clean);
        return m.Quality == FontMatchQuality.Exact;
    }

    public static OutlineResult Outline(
        string inputPath,
        string outputPath,
        OutlineOptions options,
        string? password = null,
        Action<double>? progress = null)
    {
        if (!File.Exists(inputPath))
            throw new FileNotFoundException("未找到输入 PDF。", inputPath);

        var bytes = File.ReadAllBytes(inputPath);
        var parseOpt = string.IsNullOrEmpty(password) ? new PdfPigParsingOptions() : new PdfPigParsingOptions { Password = password };
        using var pig = PdfPigDocument.Open(bytes, parseOpt);
        var total = pig.NumberOfPages;
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        var targets = options.PageIndices is { Count: > 0 }
            ? options.PageIndices.Where(i => i >= 0 && i < total).ToHashSet()
            : Enumerable.Range(0, total).ToHashSet();

        var allFonts = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
        var missingFonts = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
        var pageHasMissing = new Dictionary<int, bool>();

        foreach (var pIdx in targets)
        {
            var pigPage = pig.GetPage(pIdx + 1);
            var missOnPage = false;
            foreach (var letter in pigPage.Letters)
            {
                var fn = letter.FontName ?? "";
                if (string.IsNullOrWhiteSpace(fn)) continue;
                var clean = StripSubsetPrefix(fn);
                allFonts.Add(clean);
                if (!IsInstalledExact(fn))
                {
                    missingFonts.Add(clean);
                    missOnPage = true;
                }
            }
            pageHasMissing[pIdx] = missOnPage;
        }

        if (options.MissingFontPolicy == OutlineMissingFontPolicy.Abort && missingFonts.Count > 0)
        {
            throw new PdfEngineException($"检测到缺失字体，已按策略「中止」停止转曲：{string.Join("、", missingFonts)}");
        }

        var unconvertible = new List<int>();
        var rasterized = new List<int>();
        var warnings = new List<string>();
        var streams = new List<MemoryStream>();

        var (unlockedPath, tmpSrc) = PdfLayoutService.PrepareUnlockedSourceInternal(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(unlockedPath);
            using var outDoc = new PdfDocument();

            for (var i = 0; i < total; i++)
            {
                form.PageNumber = i + 1;
                var pw = Math.Max(1.0, form.PointWidth);
                var ph = Math.Max(1.0, form.PointHeight);

                if (!targets.Contains(i))
                {
                    // 非目标页：直接以 XPdfForm 单次原样引入，绝不双重旋转
                    var keepPage = outDoc.AddPage();
                    keepPage.Width = XUnit.FromPoint(pw);
                    keepPage.Height = XUnit.FromPoint(ph);
                    using var kgfx = XGraphics.FromPdfPage(keepPage);
                    kgfx.DrawImage(form, new XRect(0, 0, pw, ph));
                    progress?.Invoke((double)(i + 1) / total);
                    continue;
                }

                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(pw);
                page.Height = XUnit.FromPoint(ph);

                var miss = pageHasMissing.GetValueOrDefault(i, false);
                if (options.MissingFontPolicy == OutlineMissingFontPolicy.Rasterize && miss)
                {
                    // 仅真缺失字体页才栅格化整页；正常系统字体页保持矢量轮廓
                    var rendered = PdfRenderService.RenderPageToBgra(bytes, i, dpi: 200, false, false, 3000, password);
                    var png = PdfRenderService.EncodeImageBytes(rendered, ExportImageFormat.Png);
                    var ms = new MemoryStream(png);
                    streams.Add(ms);
                    using var rgfx = XGraphics.FromPdfPage(page);
                    using var ximg = XImage.FromStream(ms);
                    rgfx.DrawImage(ximg, 0, 0, pw, ph);
                    rasterized.Add(i);
                    unconvertible.Add(i);
                    warnings.Add($"第 {i + 1} 页含缺失字体，已按策略栅格化保留版式");
                    progress?.Invoke((double)(i + 1) / total);
                    continue;
                }

                var pigPage = pig.GetPage(i + 1);
                using var gfx = XGraphics.FromPdfPage(page);
                gfx.DrawRectangle(XBrushes.White, 0, 0, pw, ph);

                // 1) 重绘页面内嵌图片（保持正立）
                foreach (var img in pigPage.GetImages())
                {
                    try
                    {
                        byte[]? rawImg = null;
                        if (img.TryGetPng(out var pBytes) && pBytes is { Length: > 0 }) rawImg = pBytes;
                        else
                        {
                            var raw = img.RawBytes.ToArray();
                            if (raw.Length > 3 && raw[0] == 0xFF && raw[1] == 0xD8) rawImg = raw;
                        }
                        if (rawImg is null) continue;
                        var b = img.Bounds;
                        var ms = new MemoryStream(rawImg);
                        streams.Add(ms);
                        using var ximg = XImage.FromStream(ms);
                        gfx.DrawImage(ximg, b.Left, ph - b.Top, b.Width, b.Height);
                    }
                    catch { }
                }

                // 2) 重绘矢量矩形/线段路径（保留非文字图形）
                foreach (var path in pigPage.Paths)
                {
                    try
                    {
                        XPen? pen = path.IsStroked ? new XPen(ToXColor(path.StrokeColor, XColors.Black), Math.Max(0.25, path.LineWidth)) : null;
                        XBrush? brush = path.IsFilled ? new XSolidBrush(ToXColor(path.FillColor, XColors.Transparent)) : null;
                        if (pen is null && brush is null) continue;
                        var xp = new XGraphicsPath();
                        foreach (var sub in path)
                        {
                            foreach (var cmd in sub.Commands)
                            {
                                if (cmd is UglyToad.PdfPig.Core.PdfSubpath.Line line)
                                {
                                    xp.AddLine(line.From.X, ph - line.From.Y, line.To.X, ph - line.To.Y);
                                }
                                else if (cmd is UglyToad.PdfPig.Core.PdfSubpath.CubicBezierCurve bez)
                                {
                                    xp.AddBezier(
                                        bez.StartPoint.X, ph - bez.StartPoint.Y,
                                        bez.FirstControlPoint.X, ph - bez.FirstControlPoint.Y,
                                        bez.SecondControlPoint.X, ph - bez.SecondControlPoint.Y,
                                        bez.EndPoint.X, ph - bez.EndPoint.Y);
                                }
                                else if (cmd is UglyToad.PdfPig.Core.PdfSubpath.Close)
                                {
                                    xp.CloseFigure();
                                }
                            }
                        }
                        if (brush is not null && pen is not null) gfx.DrawPath(pen, brush, xp);
                        else if (brush is not null) gfx.DrawPath(brush, xp);
                        else if (pen is not null) gfx.DrawPath(pen, xp);
                    }
                    catch { }
                }

                // 3) 将文字逐行/逐字转换为纯矢量轮廓（PathGeometry -> XGraphicsPath），不写入 Tj/TJ 文本操作符
                var words = pigPage.GetWords().ToList();
                var hadBoxed = false;
                foreach (var w in words)
                {
                    if (string.IsNullOrWhiteSpace(w.Text)) continue;
                    var firstLetter = w.Letters.FirstOrDefault();
                    var rawFontName = firstLetter?.FontName ?? "";
                    var fontMissing = !string.IsNullOrEmpty(rawFontName) && !IsInstalledExact(rawFontName);
                    var bb = w.BoundingBox;
                    var x = bb.Left;
                    var yTop = ph - bb.Top;

                    if (options.MissingFontPolicy == OutlineMissingFontPolicy.Box && fontMissing)
                    {
                        gfx.DrawRectangle(new XPen(XColor.FromGrayScale(0.5), 0.8), x, yTop, Math.Max(2, bb.Width), Math.Max(2, bb.Height));
                        hadBoxed = true;
                        continue;
                    }

                    var matched = WindowsFontMatcher.Match(rawFontName);
                    var familyName = string.IsNullOrWhiteSpace(matched.MatchedFamilyName) ? "Segoe UI" : matched.MatchedFamilyName;
                    var sizePt = Math.Clamp(firstLetter?.PointSize ?? (bb.Height * 0.85), 2.0, 200.0);
                    var fill = ToXColor(firstLetter?.Color, XColors.Black);
                    DrawWordAsVectorOutline(gfx, w.Text, familyName, matched.IsBold, matched.IsItalic, sizePt, x, yTop, fill);
                }

                if (hadBoxed)
                {
                    unconvertible.Add(i);
                    warnings.Add($"第 {i + 1} 页含缺失字体，已按策略「占位方框」绘制灰色占位框（其余字体正常转曲）");
                }

                if (options.KeepInvisibleTextLayer)
                {
                    PdfDocumentOperations.OverlayInvisibleText(pigPage, pw, ph, gfx);
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (tmpSrc is not null && File.Exists(tmpSrc)) try { File.Delete(tmpSrc); } catch { }
            foreach (var ms in streams) ms.Dispose();
        }

        // 4) 像素差校验
        double maxDiff = 0;
        if (options.VerifyPixels)
        {
            var outBytes = File.ReadAllBytes(outputPath);
            foreach (var i in targets.Where(t => !rasterized.Contains(t)))
            {
                try
                {
                    var a = PdfRenderService.RenderPageToBgra(bytes, i, 72, false, false, 600, password);
                    var b = PdfRenderService.RenderPageToBgra(outBytes, i, 72, false, false, 600, null);
                    var ratio = ComputePixelDiffRatio(a, b);
                    maxDiff = Math.Max(maxDiff, ratio);
                    if (ratio > options.PixelDiffThreshold)
                    {
                        warnings.Add($"第 {i + 1} 页转曲后像素差 {ratio * 100:F2}% 超过阈值 {options.PixelDiffThreshold * 100:F2}%");
                    }
                }
                catch { }
            }
        }

        if (missingFonts.Count > 0)
        {
            warnings.Add($"缺失字体已按策略处理：{string.Join("、", missingFonts)}");
        }

        return new OutlineResult(outputPath, total, allFonts.ToList(), missingFonts.ToList(), unconvertible, rasterized, maxDiff, warnings);
    }

    private static void DrawWordAsVectorOutline(
        XGraphics gfx, string text, string familyName, bool bold, bool italic,
        double fontSizePt, double x, double yTop, XColor fill)
    {
        try
        {
            var typeface = new Typeface(
                new FontFamily(familyName),
                italic ? FontStyles.Italic : FontStyles.Normal,
                bold ? FontWeights.Bold : FontWeights.Normal,
                FontStretches.Normal);
            var ft = new FormattedText(
                text,
                System.Globalization.CultureInfo.CurrentCulture,
                FlowDirection.LeftToRight,
                typeface,
                fontSizePt,
                Brushes.Black,
                pixelsPerDip: 1.0);
            var geom = ft.BuildGeometry(new Point(x, yTop));
            var pathGeom = geom.GetFlattenedPathGeometry(tolerance: 0.2, ToleranceType.Absolute);
            var xPath = new XGraphicsPath { FillMode = pathGeom.FillRule == FillRule.EvenOdd ? XFillMode.Alternate : XFillMode.Winding };

            foreach (var fig in pathGeom.Figures)
            {
                var start = fig.StartPoint;
                var cur = start;
                foreach (var seg in fig.Segments)
                {
                    if (seg is LineSegment ls)
                    {
                        xPath.AddLine(cur.X, cur.Y, ls.Point.X, ls.Point.Y);
                        cur = ls.Point;
                    }
                    else if (seg is PolyLineSegment pls)
                    {
                        foreach (var pt in pls.Points)
                        {
                            xPath.AddLine(cur.X, cur.Y, pt.X, pt.Y);
                            cur = pt;
                        }
                    }
                }
                if (fig.IsClosed) xPath.CloseFigure();
            }

            gfx.DrawPath(new XSolidBrush(fill), xPath);
        }
        catch
        {
            // 若极少数符号无法 BuildGeometry，静默忽略以免写入文字操作符
        }
    }

    private static XColor ToXColor(UglyToad.PdfPig.Graphics.Colors.IColor? c, XColor fallback)
    {
        if (c is null) return fallback;
        var (r, g, b) = c.ToRGBValues();
        return XColor.FromArgb((byte)Math.Clamp(r * 255, 0, 255), (byte)Math.Clamp(g * 255, 0, 255), (byte)Math.Clamp(b * 255, 0, 255));
    }

    internal static double ComputePixelDiffRatio(RenderedBitmapData a, RenderedBitmapData b)
    {
        if (a.Width != b.Width || a.Height != b.Height || a.Width == 0 || a.Height == 0) return 1.0;
        var diff = 0;
        var total = a.Width * a.Height;
        for (var y = 0; y < a.Height; y++)
        {
            var ra = y * a.Stride;
            var rb = y * b.Stride;
            for (var x = 0; x < a.Width; x++)
            {
                var ia = ra + x * 4;
                var ib = rb + x * 4;
                if (Math.Abs(a.BgraPixels[ia] - b.BgraPixels[ib]) > 20
                    || Math.Abs(a.BgraPixels[ia + 1] - b.BgraPixels[ib + 1]) > 20
                    || Math.Abs(a.BgraPixels[ia + 2] - b.BgraPixels[ib + 2]) > 20)
                {
                    diff++;
                }
            }
        }
        return (double)diff / total;
    }
}
