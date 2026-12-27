// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

/// <summary>
/// 页面版面变换服务：裁剪（真裁剪 / 仅改框保书签）、改页面尺寸（contain/cover/stretch/none + 九宫格对齐 + 旋转）、
/// N 合 1、小册子（2页/张与4页/张不丢页）、海报分块、一页拆两半。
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

    internal static (string SourcePath, string? TempToDelete) PrepareUnlockedSourceInternal(string inputPath, string? password)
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

    private static void DrawFormFit(
        XGraphics gfx,
        XPdfForm form,
        XRect targetRect,
        ContentFitMode fit = ContentFitMode.Contain,
        ContentAlignment alignment = ContentAlignment.Center,
        bool autoRotate = false,
        int extraRotationDegrees = 0)
    {
        var srcW = Math.Max(1.0, form.PointWidth);
        var srcH = Math.Max(1.0, form.PointHeight);
        var rot = ((extraRotationDegrees % 360) + 360) % 360;
        if (autoRotate && ((srcW > srcH) != (targetRect.Width > targetRect.Height)))
        {
            rot = (rot + 90) % 360;
        }
        var swapped = rot is 90 or 270;
        var effW = swapped ? srcH : srcW;
        var effH = swapped ? srcW : srcH;

        double drawEffW, drawEffH;
        switch (fit)
        {
            case ContentFitMode.Cover:
            {
                var sc = Math.Max(targetRect.Width / effW, targetRect.Height / effH);
                drawEffW = effW * sc; drawEffH = effH * sc;
                break;
            }
            case ContentFitMode.Stretch:
                drawEffW = targetRect.Width; drawEffH = targetRect.Height;
                break;
            case ContentFitMode.None:
                drawEffW = effW; drawEffH = effH;
                break;
            default:
            {
                var sc = Math.Min(targetRect.Width / effW, targetRect.Height / effH);
                drawEffW = effW * sc; drawEffH = effH * sc;
                break;
            }
        }

        var (ax, ay) = alignment switch
        {
            ContentAlignment.TopLeft => (0.0, 0.0),
            ContentAlignment.TopCenter => (0.5, 0.0),
            ContentAlignment.TopRight => (1.0, 0.0),
            ContentAlignment.MiddleLeft => (0.0, 0.5),
            ContentAlignment.MiddleRight => (1.0, 0.5),
            ContentAlignment.BottomLeft => (0.0, 1.0),
            ContentAlignment.BottomCenter => (0.5, 1.0),
            ContentAlignment.BottomRight => (1.0, 1.0),
            _ => (0.5, 0.5)
        };

        var dx = targetRect.X + (targetRect.Width - drawEffW) * ax;
        var dy = targetRect.Y + (targetRect.Height - drawEffH) * ay;
        var drawW = swapped ? drawEffH : drawEffW;
        var drawH = swapped ? drawEffW : drawEffH;

        var st = gfx.Save();
        gfx.IntersectClip(targetRect);
        if (rot == 0)
        {
            gfx.DrawImage(form, new XRect(dx, dy, drawW, drawH));
        }
        else
        {
            gfx.TranslateTransform(dx + drawEffW / 2.0, dy + drawEffH / 2.0);
            gfx.RotateTransform(rot);
            gfx.DrawImage(form, new XRect(-drawW / 2.0, -drawH / 2.0, drawW, drawH));
        }
        gfx.Restore(st);
    }

    // MARK: - 裁剪

    public static void Crop(string inputPath, CropOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        if (options.Rect.Width <= 1 || options.Rect.Height <= 1)
        {
            throw new PdfEngineException("裁剪区域宽高必须大于 1pt。");
        }

        // 软裁剪（仅修改 CropBox/MediaBox，可恢复且完整保留书签、批注与旋转角）
        if (options.Mode == CropMode.Box)
        {
            using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
            var total = doc.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            HashSet<int> targets = options.PageIndices is null
                ? Enumerable.Range(0, total).ToHashSet()
                : options.PageIndices.Where(i => i >= 0 && i < total).ToHashSet();
            if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

            for (var i = 0; i < total; i++)
            {
                if (!targets.Contains(i)) continue;
                var p = doc.Pages[i];
                var mb = p.MediaBox;
                var rot = ((p.Rotate % 360) + 360) % 360;
                // 用户给定显示坐标系 (x, y, w, h) 映射回底层未旋转 PDF 页面坐标
                PdfRectangle cropPdf;
                var x = options.Rect.X;
                var y = options.Rect.Y;
                var w = options.Rect.Width;
                var h = options.Rect.Height;
                cropPdf = rot switch
                {
                    90 => new PdfRectangle(
                        new XPoint(mb.X1 + (mb.Width - (y + h)), mb.Y1 + x),
                        new XPoint(mb.X1 + (mb.Width - y), mb.Y1 + x + w)),
                    180 => new PdfRectangle(
                        new XPoint(mb.X1 + (mb.Width - (x + w)), mb.Y1 + (mb.Height - (y + h))),
                        new XPoint(mb.X1 + (mb.Width - x), mb.Y1 + (mb.Height - y))),
                    270 => new PdfRectangle(
                        new XPoint(mb.X1 + y, mb.Y1 + (mb.Height - (x + w))),
                        new XPoint(mb.X1 + y + h, mb.Y1 + (mb.Height - x))),
                    _ => new PdfRectangle(
                        new XPoint(mb.X1 + x, mb.Y1 + y),
                        new XPoint(mb.X1 + x + w, mb.Y1 + y + h))
                };
                p.CropBox = cropPdf;
                p.TrimBox = cropPdf;
                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(doc, outputPath);
            return;
        }

        // 硬裁剪：以 XPdfForm 裁切重建页面，文字仍保留矢量可搜索
        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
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

        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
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

                var inset = Math.Max(0, options.Margin);
                var targetRect = new XRect(inset, inset, Math.Max(1, targetW - inset * 2), Math.Max(1, targetH - inset * 2));
                var fit = options.ScaleContent ? options.Fit : ContentFitMode.None;
                DrawFormFit(gfx, form, targetRect, fit, options.Alignment, false, options.ExtraRotationDegrees);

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

        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var targets = (options.PageIndices is { Count: > 0 }
                ? options.PageIndices.Where(i => i >= 0 && i < total).ToList()
                : Enumerable.Range(0, total).ToList());
            if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

            var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
            var numFont = new XFont(WindowsCjkFontResolver.SansFamily, 8, XFontStyleEx.Regular, fontOpt);
            var borderPen = new XPen(XColor.FromGrayScale(0.75), 0.5);

            using var outDoc = new PdfDocument();
            for (var start = 0; start < targets.Count; start += perSheet)
            {
                var sheet = outDoc.AddPage();
                sheet.Width = XUnit.FromPoint(sheetW);
                sheet.Height = XUnit.FromPoint(sheetH);
                using var gfx = XGraphics.FromPdfPage(sheet);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheetW, sheetH);

                for (var slot = 0; slot < perSheet; slot++)
                {
                    var posIdx = start + slot;
                    if (posIdx >= targets.Count) break;
                    var idx = targets[posIdx];
                    form.PageNumber = idx + 1;
                    var col = slot % cols;
                    var row = slot / cols;
                    var cellX = margin + col * (cellW + gap);
                    var cellY = margin + row * (cellH + gap);
                    var rect = new XRect(cellX, cellY, cellW, cellH);

                    DrawFormFit(gfx, form, rect, ContentFitMode.Contain, ContentAlignment.Center, options.AutoRotate);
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

                var trimBox = new XRect(margin, margin, sheetW - margin * 2, sheetH - margin * 2);
                if (options.DrawCropMarks)
                    PdfMarkDrawer.DrawCropMarks(gfx, trimBox, offsetPt: 3, lengthPt: Math.Min(10, Math.Max(4, margin - 4)));
                if (options.DrawRegistration)
                    PdfMarkDrawer.DrawRegistrationMarks(gfx, trimBox, offsetPt: Math.Max(6, margin * 0.5));

                progress?.Invoke((double)Math.Min(start + perSheet, targets.Count) / targets.Count);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    // MARK: - 小册子（骑马钉：支持 2 页/张 与 4 页/张，每 8 页拆为正反 2 张不丢页）

    public static List<int?[]> BookletSheetSlots(int sourcePageCount, int pagesPerSheet = 2)
    {
        var per = pagesPerSheet == 4 ? 4 : 2;
        var sheets = new List<int?[]>();
        if (sourcePageCount <= 0) return sheets;

        if (per == 2)
        {
            var padded = ((sourcePageCount + 3) / 4) * 4;
            int low = 0, high = padded - 1;
            while (low < high)
            {
                sheets.Add([high < sourcePageCount ? high : null, low < sourcePageCount ? low : null]);
                low++; high--;
                sheets.Add([low < sourcePageCount ? low : null, high < sourcePageCount ? high : null]);
                low++; high--;
            }
        }
        else
        {
            var padded = ((sourcePageCount + 7) / 8) * 8;
            int lo = 0, hi = padded - 1;
            while (lo < hi)
            {
                // 每组 8 逻辑页拆分为正面 4 格 + 背面 4 格（绝不丢掉后 4 页）
                var front = new int?[4]
                {
                    hi < sourcePageCount ? hi : null,
                    lo < sourcePageCount ? lo : null,
                    (lo + 1) < sourcePageCount ? lo + 1 : null,
                    (hi - 1) < sourcePageCount ? hi - 1 : null
                };
                var back = new int?[4]
                {
                    (hi - 2) < sourcePageCount ? hi - 2 : null,
                    (lo + 2) < sourcePageCount ? lo + 2 : null,
                    (lo + 3) < sourcePageCount ? lo + 3 : null,
                    (hi - 3) < sourcePageCount ? hi - 3 : null
                };
                sheets.Add(front);
                sheets.Add(back);
                lo += 4;
                hi -= 4;
            }
        }

        return sheets;
    }

    public static int MakeBooklet(string inputPath, BookletOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        var per = options.PerSheet == 4 ? 4 : 2;
        var cols = 2;
        var rows = per == 4 ? 2 : 1;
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

        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var targets = (options.PageIndices is { Count: > 0 }
                ? options.PageIndices.Where(i => i >= 0 && i < total).ToList()
                : Enumerable.Range(0, total).ToList());
            if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

            var padded = per == 4 ? ((targets.Count + 7) / 8) * 8 : ((targets.Count + 3) / 4) * 4;
            var slotsList = BookletSheetSlots(targets.Count, per);
            var borderPen = new XPen(XColor.FromGrayScale(0.75), 0.5);

            using var outDoc = new PdfDocument();
            for (var si = 0; si < slotsList.Count; si++)
            {
                var slots = slotsList[si];
                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(sheetW);
                page.Height = XUnit.FromPoint(sheetH);
                using var gfx = XGraphics.FromPdfPage(page);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheetW, sheetH);

                for (var s = 0; s < Math.Min(per, slots.Length); s++)
                {
                    var localIdx = slots[s];
                    if (!localIdx.HasValue) continue;
                    var col = s % cols;
                    var row = s / cols;
                    var rect = new XRect(margin + col * (cellW + gap), margin + row * (cellH + gap), cellW, cellH);
                    form.PageNumber = targets[localIdx.Value] + 1;
                    DrawFormFit(gfx, form, rect, ContentFitMode.Contain, ContentAlignment.Center, options.AutoRotate);
                    if (options.DrawBorder) gfx.DrawRectangle(borderPen, rect);
                }

                var trimBox = new XRect(margin, margin, sheetW - margin * 2, sheetH - margin * 2);
                if (options.DrawFoldLine)
                    PdfMarkDrawer.DrawFoldLine(gfx, trimBox, trimBox.Width / 2.0);
                if (options.DrawCropMarks)
                    PdfMarkDrawer.DrawCropMarks(gfx, trimBox, offsetPt: 3, lengthPt: Math.Min(10, Math.Max(4, margin - 4)));
                if (options.DrawRegistration)
                    PdfMarkDrawer.DrawRegistrationMarks(gfx, trimBox, offsetPt: Math.Max(6, margin * 0.5));

                progress?.Invoke((double)(si + 1) / slotsList.Count);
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

        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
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
        var (srcPath, temp) = PrepareUnlockedSourceInternal(inputPath, password);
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
