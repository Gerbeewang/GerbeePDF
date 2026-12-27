// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

public enum BleedMode
{
    Extend,
    MarksOnly
}

public enum BleedFillMode
{
    EdgeExtend,
    ScaleOverflow,
    White
}

[Flags]
public enum PrepressMarkFlags
{
    None = 0,
    Crop = 1,
    Fold = 2,
    Register = 4,
    ColorBar = 8,
    Info = 16
}

public sealed record BleedOptions(
    double BleedPt = 3.0 * PdfLengthUnitExtensions.PointsPerMm,
    BleedMode Mode = BleedMode.Extend,
    BleedFillMode Fill = BleedFillMode.EdgeExtend,
    PrepressMarkFlags Marks = PrepressMarkFlags.Crop | PrepressMarkFlags.Register,
    double MarkAreaPt = 5.0 * PdfLengthUnitExtensions.PointsPerMm,
    double? FoldAtPt = null);

public sealed record BleedResult(
    string OutputPath,
    int PageCount,
    double TrimWidthPt,
    double TrimHeightPt,
    double BleedWidthPt,
    double BleedHeightPt,
    double MediaWidthPt,
    double MediaHeightPt);

/// <summary>
/// 印前标记绘制器与出血服务（#6/#7）：裁切线、折线、套准十字、色标条、页面信息与 TrimBox/BleedBox。
/// </summary>
public static class PdfMarkDrawer
{
    public static void DrawCropMarks(XGraphics gfx, XRect trimBox, double offsetPt = 3.0, double lengthPt = 10.0, double lineWidth = 0.4)
    {
        var pen = new XPen(XColors.Black, lineWidth);
        double l = trimBox.Left, r = trimBox.Right, t = trimBox.Top, b = trimBox.Bottom;
        // 左上
        gfx.DrawLine(pen, l - offsetPt - lengthPt, t, l - offsetPt, t);
        gfx.DrawLine(pen, l, t - offsetPt - lengthPt, l, t - offsetPt);
        // 右上
        gfx.DrawLine(pen, r + offsetPt, t, r + offsetPt + lengthPt, t);
        gfx.DrawLine(pen, r, t - offsetPt - lengthPt, r, t - offsetPt);
        // 左下
        gfx.DrawLine(pen, l - offsetPt - lengthPt, b, l - offsetPt, b);
        gfx.DrawLine(pen, l, b + offsetPt, l, b + offsetPt + lengthPt);
        // 右下
        gfx.DrawLine(pen, r + offsetPt, b, r + offsetPt + lengthPt, b);
        gfx.DrawLine(pen, r, b + offsetPt, r, b + offsetPt + lengthPt);
    }

    public static void DrawRegistrationMarks(XGraphics gfx, XRect trimBox, double offsetPt = 8.0, double radius = 3.5)
    {
        var pen = new XPen(XColors.Black, 0.4);
        double cx = (trimBox.Left + trimBox.Right) / 2.0;
        double cy = (trimBox.Top + trimBox.Bottom) / 2.0;
        XPoint[] centers =
        [
            new(cx, trimBox.Top - offsetPt),
            new(cx, trimBox.Bottom + offsetPt),
            new(trimBox.Left - offsetPt, cy),
            new(trimBox.Right + offsetPt, cy)
        ];
        foreach (var p in centers)
        {
            gfx.DrawEllipse(pen, p.X - radius, p.Y - radius, radius * 2, radius * 2);
            gfx.DrawLine(pen, p.X - radius - 2.5, p.Y, p.X + radius + 2.5, p.Y);
            gfx.DrawLine(pen, p.X, p.Y - radius - 2.5, p.X, p.Y + radius + 2.5);
        }
    }

    public static void DrawFoldLine(XGraphics gfx, XRect trimBox, double foldXFromLeft, double overhang = 6.0)
    {
        var pen = new XPen(XColor.FromGrayScale(0.35), 0.5) { DashStyle = XDashStyle.Dash };
        double x = trimBox.Left + foldXFromLeft;
        gfx.DrawLine(pen, x, trimBox.Top - overhang, x, trimBox.Top - 1);
        gfx.DrawLine(pen, x, trimBox.Bottom + 1, x, trimBox.Bottom + overhang);
    }

    public static void DrawColorBar(XGraphics gfx, XRect trimBox, double offsetPt = 6.0)
    {
        XColor[] swatches =
        [
            XColor.FromCmyk(1, 0, 0, 0),
            XColor.FromCmyk(0, 1, 0, 0),
            XColor.FromCmyk(0, 0, 1, 0),
            XColor.FromCmyk(0, 0, 0, 1),
            XColor.FromCmyk(0.5, 0.4, 0.4, 0),
            XColor.FromCmyk(0, 0.5, 0.5, 0)
        ];
        double sw = 10, sh = 5;
        double startX = trimBox.Left + 8;
        double y = trimBox.Top - offsetPt - sh;
        for (var i = 0; i < swatches.Length; i++)
        {
            gfx.DrawRectangle(new XSolidBrush(swatches[i]), startX + i * (sw + 1.5), y, sw, sh);
        }
    }

    public static void DrawPageInfo(XGraphics gfx, XRect trimBox, string text)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var font = new XFont(WindowsCjkFontResolver.SansFamily, 5.5, XFontStyleEx.Regular, new XPdfFontOptions(PdfFontEncoding.Unicode));
        gfx.DrawString(text, font, XBrushes.Black, new XPoint(trimBox.Left + 4, trimBox.Bottom + 10));
    }

    public static BleedResult ApplyBleed(string inputPath, string outputPath, BleedOptions options, string? password = null)
    {
        var bleed = Math.Max(0, options.BleedPt);
        var markArea = options.Marks != PrepressMarkFlags.None ? Math.Max(0, options.MarkAreaPt) : 0;
        var (srcPath, temp) = PdfLayoutService.PrepareUnlockedSourceInternal(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            double lastTrimW = 0, lastTrimH = 0, lastBleedW = 0, lastBleedH = 0, lastMediaW = 0, lastMediaH = 0;
            using var outDoc = new PdfDocument();

            for (var i = 0; i < total; i++)
            {
                form.PageNumber = i + 1;
                double trimW = Math.Max(1.0, form.PointWidth);
                double trimH = Math.Max(1.0, form.PointHeight);
                double bleedW = trimW + bleed * 2;
                double bleedH = trimH + bleed * 2;
                double mediaW = bleedW + markArea * 2;
                double mediaH = bleedH + markArea * 2;

                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(mediaW);
                page.Height = XUnit.FromPoint(mediaH);

                // XGraphics 原点左上角；PDF Box 原点左下角
                var trimX = markArea + bleed;
                var trimY = markArea + bleed;
                var trimRectX = new XRect(trimX, trimY, trimW, trimH);
                var bleedRectX = new XRect(markArea, markArea, bleedW, bleedH);

                using (var gfx = XGraphics.FromPdfPage(page))
                {
                    gfx.DrawRectangle(XBrushes.White, 0, 0, mediaW, mediaH);

                    if (options.Mode == BleedMode.Extend && bleed > 0)
                    {
                        switch (options.Fill)
                        {
                            case BleedFillMode.ScaleOverflow:
                            {
                                var sx = bleedW / trimW;
                                var sy = bleedH / trimH;
                                var sc = Math.Max(sx, sy);
                                var dw = trimW * sc;
                                var dh = trimH * sc;
                                var dx = bleedRectX.Left + (bleedW - dw) / 2.0;
                                var dy = bleedRectX.Top + (bleedH - dh) / 2.0;
                                var st = gfx.Save();
                                gfx.IntersectClip(bleedRectX);
                                gfx.DrawImage(form, new XRect(dx, dy, dw, dh));
                                gfx.Restore(st);
                                break;
                            }
                            case BleedFillMode.EdgeExtend:
                            {
                                // 边缘镜像/延展填充到 bleedRectX（绝不绘到标记区 markArea 外侧）
                                var st = gfx.Save();
                                gfx.IntersectClip(bleedRectX);
                                // 上/下/左/右 4 条边缘延展
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(trimX, markArea, trimW, bleed), 0, -1);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(trimX, trimY + trimH, trimW, bleed), 0, 1);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(markArea, trimY, bleed, trimH), -1, 0);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(trimX + trimW, trimY, bleed, trimH), 1, 0);
                                // 4 个角落
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(markArea, markArea, bleed, bleed), -1, -1);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(trimX + trimW, markArea, bleed, bleed), 1, -1);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(markArea, trimY + trimH, bleed, bleed), -1, 1);
                                DrawEdgeStrip(gfx, form, trimRectX, new XRect(trimX + trimW, trimY + trimH, bleed, bleed), 1, 1);
                                gfx.Restore(st);
                                break;
                            }
                            case BleedFillMode.White:
                                break;
                        }
                    }

                    // 成品区保持原始矢量内容不变
                    var bodyState = gfx.Save();
                    gfx.IntersectClip(trimRectX);
                    gfx.DrawImage(form, trimRectX);
                    gfx.Restore(bodyState);

                    // 印前标记绘制在 bleedRect 外侧的 markArea 内
                    if (options.Marks.HasFlag(PrepressMarkFlags.Crop))
                        DrawCropMarks(gfx, trimRectX, offsetPt: Math.Max(2.0, bleed + 1.5), lengthPt: Math.Min(12.0, Math.Max(6.0, markArea - 2)));
                    if (options.Marks.HasFlag(PrepressMarkFlags.Register))
                        DrawRegistrationMarks(gfx, trimRectX, offsetPt: bleed + Math.Max(4.0, markArea * 0.55));
                    if (options.Marks.HasFlag(PrepressMarkFlags.Fold))
                        DrawFoldLine(gfx, trimRectX, options.FoldAtPt ?? (trimW / 2.0));
                    if (options.Marks.HasFlag(PrepressMarkFlags.ColorBar))
                        DrawColorBar(gfx, trimRectX, offsetPt: bleed + 2.0);
                    if (options.Marks.HasFlag(PrepressMarkFlags.Info))
                        DrawPageInfo(gfx, trimRectX, $"{Path.GetFileName(inputPath)}  P{i + 1}/{total}  {trimW * 25.4 / 72.0:F1}×{trimH * 25.4 / 72.0:F1}mm");
                }

                // 写入标准 PDF TrimBox / BleedBox（左下角原点）
                page.TrimBox = new PdfRectangle(
                    new XPoint(markArea + bleed, markArea + bleed),
                    new XPoint(markArea + bleed + trimW, markArea + bleed + trimH));
                page.BleedBox = new PdfRectangle(
                    new XPoint(markArea, markArea),
                    new XPoint(markArea + bleedW, markArea + bleedH));

                lastTrimW = trimW; lastTrimH = trimH;
                lastBleedW = bleedW; lastBleedH = bleedH;
                lastMediaW = mediaW; lastMediaH = mediaH;
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return new BleedResult(outputPath, total, lastTrimW, lastTrimH, lastBleedW, lastBleedH, lastMediaW, lastMediaH);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    private static void DrawEdgeStrip(XGraphics gfx, XPdfForm form, XRect trimRect, XRect strip, int dx, int dy)
    {
        var st = gfx.Save();
        gfx.IntersectClip(strip);
        var ox = dx < 0 ? strip.Left - trimRect.Left : (dx > 0 ? strip.Right - trimRect.Right : 0);
        var oy = dy < 0 ? strip.Top - trimRect.Top : (dy > 0 ? strip.Bottom - trimRect.Bottom : 0);
        gfx.DrawImage(form, new XRect(trimRect.Left + ox, trimRect.Top + oy, trimRect.Width, trimRect.Height));
        gfx.Restore(st);
    }

    public static BleedOptions ParseCli(Dictionary<string, string> flags)
    {
        var bleed = PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("bleed") ?? "3mm") ?? (3.0 * PdfLengthUnitExtensions.PointsPerMm);
        var mode = string.Equals(flags.GetValueOrDefault("mode"), "marks", StringComparison.OrdinalIgnoreCase)
            ? BleedMode.MarksOnly : BleedMode.Extend;
        var fill = (flags.GetValueOrDefault("fill") ?? "edge").ToLowerInvariant() switch
        {
            "scale" => BleedFillMode.ScaleOverflow,
            "white" => BleedFillMode.White,
            _ => BleedFillMode.EdgeExtend
        };
        var marksStr = (flags.GetValueOrDefault("marks") ?? "crop,register").ToLowerInvariant();
        PrepressMarkFlags marks = PrepressMarkFlags.None;
        foreach (var tok in marksStr.Split([',', '，', ';'], StringSplitOptions.RemoveEmptyEntries))
        {
            switch (tok.Trim())
            {
                case "crop": marks |= PrepressMarkFlags.Crop; break;
                case "fold": marks |= PrepressMarkFlags.Fold; break;
                case "register": marks |= PrepressMarkFlags.Register; break;
                case "colorbar": marks |= PrepressMarkFlags.ColorBar; break;
                case "info": marks |= PrepressMarkFlags.Info; break;
            }
        }
        var markArea = PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("mark-area") ?? "5mm") ?? (5.0 * PdfLengthUnitExtensions.PointsPerMm);
        var foldAt = PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("fold-at"));
        return new BleedOptions(bleed, mode, fill, marks, markArea, foldAt);
    }
}
