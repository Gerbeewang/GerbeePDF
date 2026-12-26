// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

/// <summary>
/// 页面版面变换服务：裁剪、修改页面尺寸、N 合 1、小册子（骑马钉）、海报分块、一页拆两半。
/// 全部采用 PDFsharp XPdfForm 矢量 XObject 重排，文字与矢量图形 100% 保留可搜索。
/// </summary>
public static class PdfLayoutService
{
    public static (double Width, double Height)? PresetPortraitSize(PageSizePreset preset) => preset switch
    {
        PageSizePreset.A4 => (595.28, 841.89),
        PageSizePreset.A3 => (841.89, 1190.55),
        PageSizePreset.A5 => (419.53, 595.28),
        PageSizePreset.Letter => (612.0, 792.0),
        PageSizePreset.Legal => (612.0, 1008.0),
        _ => null
    };

    /// <summary>
    /// 为 XPdfForm 准备未加密的临时副本（若原文档加密，XPdfForm.FromFile 需要无密码文件）。
    /// </summary>
    private static (string SourcePath, string? TempToDelete) PrepareUnlockedSource(string inputPath, string? password)
    {
        var (encrypted, needsPw) = PdfRenderService.CheckEncryptionStatus(inputPath);
        if (!encrypted && !needsPw)
        {
            return (inputPath, null);
        }

        var tmp = Path.Combine(Path.GetTempPath(), $"gerbee-layout-src-{Guid.NewGuid():N}.pdf");
        PdfEnhancementService.Decrypt(inputPath, password ?? "", tmp);
        return (tmp, tmp);
    }

    private static void DrawFormFitCentered(XGraphics gfx, XPdfForm form, XRect targetRect)
    {
        var srcW = Math.Max(1.0, form.PointWidth);
        var srcH = Math.Max(1.0, form.PointHeight);
        var scale = Math.Min(targetRect.Width / srcW, targetRect.Height / srcH);
        var drawW = srcW * scale;
        var drawH = srcH * scale;
        var dx = targetRect.X + (targetRect.Width - drawW) / 2.0;
        var dy = targetRect.Y + (targetRect.Height - drawH) / 2.0;
        gfx.DrawImage(form, new XRect(dx, dy, drawW, drawH));
    }

    // MARK: - 裁剪

    public static void Crop(string inputPath, CropOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        if (options.Rect.Width <= 1 || options.Rect.Height <= 1)
        {
            throw new PdfEngineException("裁剪区域宽高必须大于 1pt。");
        }

        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            HashSet<int> targets = options.PageIndices is null
                ? Enumerable.Range(0, total).ToHashSet()
                : options.PageIndices.Where(i => i >= 0 && i < total).ToHashSet();
            if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

            using var outDoc = new PdfDocument();
            for (var i = 0; i < total; i++)
            {
                form.PageNumber = i + 1;
                var srcW = form.PointWidth;
                var srcH = form.PointHeight;
                var page = outDoc.AddPage();

                if (targets.Contains(i))
                {
                    page.Width = XUnit.FromPoint(options.Rect.Width);
                    page.Height = XUnit.FromPoint(options.Rect.Height);
                    using var gfx = XGraphics.FromPdfPage(page);
                    // PDF 裁剪坐标以左下角为原点 -> XGraphics 以左上角为原点
                    var topOffsetY = srcH - (options.Rect.Y + options.Rect.Height);
                    gfx.IntersectClip(new XRect(0, 0, options.Rect.Width, options.Rect.Height));
                    gfx.DrawImage(form, new XRect(-options.Rect.X, -topOffsetY, srcW, srcH));
                }
                else
                {
                    page.Width = XUnit.FromPoint(srcW);
                    page.Height = XUnit.FromPoint(srcH);
                    using var gfx = XGraphics.FromPdfPage(page);
                    gfx.DrawImage(form, new XRect(0, 0, srcW, srcH));
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - 修改页面尺寸

    public static void ChangePageSize(string inputPath, ResizeOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        (double W, double H)? fixedBase = options.TargetPreset switch
        {
            PageSizePreset.Original => null,
            PageSizePreset.Custom when options.CustomWidthPt > 1 && options.CustomHeightPt > 1
                => (options.CustomWidthPt.Value, options.CustomHeightPt.Value),
            _ => PresetPortraitSize(options.TargetPreset)
                ?? throw new PdfEngineException("请选择有效的目标页面尺寸。")
        };

        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            form.PageNumber = 1;
            var defaultLandscape = form.PointWidth > form.PointHeight;

            using var outDoc = new PdfDocument();
            for (var i = 0; i < total; i++)
            {
                form.PageNumber = i + 1;
                var srcW = form.PointWidth;
                var srcH = form.PointHeight;
                var baseSize = fixedBase ?? (srcW, srcH);
                var shortSide = Math.Min(baseSize.W, baseSize.H);
                var longSide = Math.Max(baseSize.W, baseSize.H);

                double targetW, targetH;
                if (options.Orientation.HasValue)
                {
                    (targetW, targetH) = options.Orientation.Value == PageOrientationOverride.Landscape
                        ? (longSide, shortSide)
                        : (shortSide, longSide);
                }
                else if (options.TargetPreset == PageSizePreset.Original)
                {
                    (targetW, targetH) = (srcW, srcH);
                }
                else if (options.KeepOrientation)
                {
                    var isLand = srcW > srcH;
                    (targetW, targetH) = isLand ? (longSide, shortSide) : (shortSide, longSide);
                }
                else if (options.TargetPreset == PageSizePreset.Custom)
                {
                    (targetW, targetH) = baseSize;
                }
                else
                {
                    (targetW, targetH) = defaultLandscape ? (longSide, shortSide) : (shortSide, longSide);
                }

                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(targetW);
                page.Height = XUnit.FromPoint(targetH);
                using var gfx = XGraphics.FromPdfPage(page);
                gfx.DrawRectangle(XBrushes.White, 0, 0, targetW, targetH);

                if (options.ScaleContent)
                {
                    var inset = Math.Max(0, options.Margin);
                    var targetRect = new XRect(inset, inset, Math.Max(1, targetW - inset * 2), Math.Max(1, targetH - inset * 2));
                    DrawFormFitCentered(gfx, form, targetRect);
                }
                else
                {
                    var ox = (targetW - srcW) / 2.0;
                    var oy = (targetH - srcH) / 2.0;
                    gfx.IntersectClip(new XRect(0, 0, targetW, targetH));
                    gfx.DrawImage(form, new XRect(ox, oy, srcW, srcH));
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - N 合 1

    public static void NUp(string inputPath, NUpOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var cols = Math.Max(1, options.Columns);
        var rows = Math.Max(1, options.Rows);
        var perSheet = cols * rows;
        var sheetW = options.Landscape ? options.PaperHeightPt : options.PaperWidthPt;
        var sheetH = options.Landscape ? options.PaperWidthPt : options.PaperHeightPt;
        var margin = Math.Max(0, options.Margin);
        var gap = Math.Max(0, options.Gap);
        var cellW = (sheetW - margin * 2 - gap * (cols - 1)) / cols;
        var cellH = (sheetH - margin * 2 - gap * (rows - 1)) / rows;
        if (cellW <= 10 || cellH <= 10)
        {
            throw new PdfEngineException("纸张过小或页边距/间距过大。");
        }

        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
            var numFont = new XFont(WindowsCjkFontResolver.SansFamily, 8, XFontStyleEx.Regular, fontOpt);
            var borderPen = new XPen(XColor.FromGrayScale(0.75), 0.5);

            using var outDoc = new PdfDocument();
            for (var start = 0; start < total; start += perSheet)
            {
                var sheet = outDoc.AddPage();
                sheet.Width = XUnit.FromPoint(sheetW);
                sheet.Height = XUnit.FromPoint(sheetH);
                using var gfx = XGraphics.FromPdfPage(sheet);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheetW, sheetH);

                for (var slot = 0; slot < perSheet; slot++)
                {
                    var idx = start + slot;
                    if (idx >= total) break;
                    form.PageNumber = idx + 1;
                    var col = slot % cols;
                    var row = slot / cols;
                    var cellX = margin + col * (cellW + gap);
                    var cellY = margin + row * (cellH + gap);
                    var rect = new XRect(cellX, cellY, cellW, cellH);

                    DrawFormFitCentered(gfx, form, rect);
                    if (options.DrawBorder)
                    {
                        gfx.DrawRectangle(borderPen, rect);
                    }
                    if (options.ShowPageNumbers)
                    {
                        gfx.DrawString((idx + 1).ToString(), numFont, XBrushes.Gray,
                            new XRect(cellX, Math.Min(sheetH - 12, cellY + cellH + 1), cellW, 11),
                            XStringFormats.TopCenter);
                    }
                }

                progress?.Invoke((double)Math.Min(start + perSheet, total) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - 小册子（骑马钉对折装订）

    public static int MakeBooklet(string inputPath, BookletOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        var sheetW = options.Landscape ? options.PaperHeightPt : options.PaperWidthPt;
        var sheetH = options.Landscape ? options.PaperWidthPt : options.PaperHeightPt;
        var margin = Math.Max(0, options.Margin);
        var gap = Math.Max(0, options.Gap);
        var halfW = (sheetW - margin * 2 - gap) / 2.0;
        var fullH = sheetH - margin * 2;
        if (halfW <= 10 || fullH <= 10)
        {
            throw new PdfEngineException("纸张过小或页边距/间距过大。");
        }

        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var padded = ((total + 3) / 4) * 4;
            var sheets = new List<(int? Left, int? Right)>();
            int low = 0, high = padded - 1;
            while (low < high)
            {
                sheets.Add((high < total ? high : null, low < total ? low : null));
                low++; high--;
                sheets.Add((low < total ? low : null, high < total ? high : null));
                low++; high--;
            }

            var borderPen = new XPen(XColor.FromGrayScale(0.75), 0.5);
            using var outDoc = new PdfDocument();
            for (var si = 0; si < sheets.Count; si++)
            {
                var (left, right) = sheets[si];
                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(sheetW);
                page.Height = XUnit.FromPoint(sheetH);
                using var gfx = XGraphics.FromPdfPage(page);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheetW, sheetH);

                var leftRect = new XRect(margin, margin, halfW, fullH);
                var rightRect = new XRect(margin + halfW + gap, margin, halfW, fullH);

                if (left.HasValue)
                {
                    form.PageNumber = left.Value + 1;
                    DrawFormFitCentered(gfx, form, leftRect);
                    if (options.DrawBorder) gfx.DrawRectangle(borderPen, leftRect);
                }
                if (right.HasValue)
                {
                    form.PageNumber = right.Value + 1;
                    DrawFormFitCentered(gfx, form, rightRect);
                    if (options.DrawBorder) gfx.DrawRectangle(borderPen, rightRect);
                }

                progress?.Invoke((double)(si + 1) / sheets.Count);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return padded;
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - 海报分块

    public static PosterResult MakePoster(
        string inputPath,
        PosterOptions options,
        string outputPath,
        IReadOnlyList<int>? pageIndices = null,
        string? password = null,
        Action<double>? progress = null)
    {
        var scale = Math.Max(0.1, options.Scale);
        var overlap = Math.Max(0, options.Overlap);

        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var indices = (pageIndices ?? Enumerable.Range(0, total).ToList())
                .Where(i => i >= 0 && i < total)
                .ToList();
            if (indices.Count == 0) throw new PdfEngineException("未选择有效页面。");

            form.PageNumber = indices[0] + 1;
            var tileW = options.TileWidthPt is > 1 ? options.TileWidthPt.Value : form.PointWidth;
            var tileH = options.TileHeightPt is > 1 ? options.TileHeightPt.Value : form.PointHeight;
            var borderPen = new XPen(XColor.FromGrayScale(0.6), 0.5);

            int lastCols = 1, lastRows = 1, produced = 0;
            using var outDoc = new PdfDocument();

            for (var pi = 0; pi < indices.Count; pi++)
            {
                form.PageNumber = indices[pi] + 1;
                var scaledW = form.PointWidth * scale;
                var scaledH = form.PointHeight * scale;
                var stepX = Math.Max(1.0, tileW - overlap);
                var stepY = Math.Max(1.0, tileH - overlap);
                var cols = options.Columns ?? Math.Max(1, (int)Math.Ceiling(Math.Max(0, scaledW - overlap) / stepX));
                var rows = options.Rows ?? Math.Max(1, (int)Math.Ceiling(Math.Max(0, scaledH - overlap) / stepY));
                lastCols = cols;
                lastRows = rows;

                for (var r = 0; r < rows; r++)
                {
                    for (var c = 0; c < cols; c++)
                    {
                        var tile = outDoc.AddPage();
                        tile.Width = XUnit.FromPoint(tileW);
                        tile.Height = XUnit.FromPoint(tileH);
                        using var gfx = XGraphics.FromPdfPage(tile);
                        gfx.DrawRectangle(XBrushes.White, 0, 0, tileW, tileH);
                        var vx = c * stepX;
                        var vy = r * stepY;
                        gfx.IntersectClip(new XRect(0, 0, tileW, tileH));
                        gfx.DrawImage(form, new XRect(-vx, -vy, scaledW, scaledH));
                        if (options.DrawBorder)
                        {
                            gfx.DrawRectangle(borderPen, new XRect(0.25, 0.25, tileW - 0.5, tileH - 0.5));
                        }
                        produced++;
                    }
                }

                progress?.Invoke((double)(pi + 1) / indices.Count);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return new PosterResult(lastCols, lastRows, produced);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - 一页拆两半

    public static void HalvePages(string inputPath, bool vertical, string outputPath, string? password = null, Action<double>? progress = null)
    {
        var (srcPath, temp) = PrepareUnlockedSource(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            using var outDoc = new PdfDocument();
            for (var i = 0; i < total; i++)
            {
                form.PageNumber = i + 1;
                var w = form.PointWidth;
                var h = form.PointHeight;

                XRect[] slices = vertical
                    ? [new XRect(0, 0, w / 2.0, h), new XRect(w / 2.0, 0, w / 2.0, h)]
                    : [new XRect(0, 0, w, h / 2.0), new XRect(0, h / 2.0, w, h / 2.0)];

                foreach (var slice in slices)
                {
                    var page = outDoc.AddPage();
                    page.Width = XUnit.FromPoint(slice.Width);
                    page.Height = XUnit.FromPoint(slice.Height);
                    using var gfx = XGraphics.FromPdfPage(page);
                    gfx.IntersectClip(new XRect(0, 0, slice.Width, slice.Height));
                    gfx.DrawImage(form, new XRect(-slice.X, -slice.Y, w, h));
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }
}
