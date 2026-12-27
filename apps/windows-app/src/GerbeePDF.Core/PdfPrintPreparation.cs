// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

public enum PrintScaleMode
{
    Fit,
    FitWidth,
    Actual,
    Custom
}

public enum PrintOrientationMode
{
    Auto,
    Portrait,
    Landscape
}

public sealed record PrintConfiguration(
    string PageRangeSpec = "all",
    PrintScaleMode ScaleMode = PrintScaleMode.Fit,
    double CustomScalePercent = 100.0,
    string PaperSpec = "a4",
    PrintOrientationMode Orientation = PrintOrientationMode.Auto,
    double MarginTopPt = 0,
    double MarginBottomPt = 0,
    double MarginLeftPt = 0,
    double MarginRightPt = 0,
    int Copies = 1,
    bool AutoRotate = true,
    string? PrinterName = null);

/// <summary>
/// 打印排版与另存为 PDF 准备引擎（#1）：支持页范围、缩放三档/自定义、纸张、方向、四边距、自动旋转与份数。
/// </summary>
public static class PdfPrintPreparation
{
    public static List<int> ResolvePages(string? spec, int totalPages, int currentPage = 0, IReadOnlyList<int>? selectedPages = null)
    {
        if (totalPages <= 0) return [];
        var s = (spec ?? "all").Trim().ToLowerInvariant();
        if (s is "" or "all" or "全部")
        {
            return Enumerable.Range(0, totalPages).ToList();
        }
        if (s is "current" or "当前页")
        {
            return [Math.Clamp(currentPage, 0, totalPages - 1)];
        }
        if (s is "selected" or "选中页" && selectedPages is { Count: > 0 })
        {
            return selectedPages.Where(i => i >= 0 && i < totalPages).Distinct().OrderBy(i => i).ToList();
        }
        var parsed = PageRangeParser.ParseIndices(s).Where(i => i >= 0 && i < totalPages).Distinct().OrderBy(i => i).ToList();
        return parsed.Count > 0 ? parsed : throw new PdfEngineException($"页范围无效：「{spec}」");
    }

    public static void PrepareToPdf(
        string inputPath,
        string outputPath,
        PrintConfiguration config,
        string? password = null,
        int currentPage = 0,
        IReadOnlyList<int>? selectedPages = null)
    {
        if (!File.Exists(inputPath))
            throw new FileNotFoundException("未找到输入 PDF。", inputPath);

        var (srcPath, temp) = PdfLayoutService.PrepareUnlockedSourceInternal(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(srcPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            var pages = ResolvePages(config.PageRangeSpec, total, currentPage, selectedPages);
            var paperBase = string.Equals(config.PaperSpec, "original", StringComparison.OrdinalIgnoreCase)
                ? ((double WidthPt, double HeightPt)?)null
                : (PdfLengthUnitExtensions.ParsePaperSize(config.PaperSpec) ?? (595.28, 841.89));

            double mT = Math.Max(0, config.MarginTopPt);
            double mB = Math.Max(0, config.MarginBottomPt);
            double mL = Math.Max(0, config.MarginLeftPt);
            double mR = Math.Max(0, config.MarginRightPt);

            using var outDoc = new PdfDocument();
            var copies = Math.Max(1, Math.Min(100, config.Copies));

            for (var copy = 0; copy < copies; copy++)
            {
                foreach (var pIdx in pages)
                {
                    form.PageNumber = pIdx + 1;
                    var srcW = Math.Max(1.0, form.PointWidth);
                    var srcH = Math.Max(1.0, form.PointHeight);

                    var rawPaper = paperBase ?? (srcW, srcH);
                    var shortSide = Math.Min(rawPaper.WidthPt, rawPaper.HeightPt);
                    var longSide = Math.Max(rawPaper.WidthPt, rawPaper.HeightPt);

                    bool targetLandscape = config.Orientation switch
                    {
                        PrintOrientationMode.Portrait => false,
                        PrintOrientationMode.Landscape => true,
                        _ => srcW > srcH
                    };
                    var pageW = targetLandscape ? longSide : shortSide;
                    var pageH = targetLandscape ? shortSide : longSide;

                    var availW = Math.Max(1.0, pageW - mL - mR);
                    var availH = Math.Max(1.0, pageH - mT - mB);

                    bool rotate90 = config.AutoRotate && ((srcW > srcH) != (availW > availH));
                    var effW = rotate90 ? srcH : srcW;
                    var effH = rotate90 ? srcW : srcH;

                    double scale = config.ScaleMode switch
                    {
                        PrintScaleMode.Fit => Math.Min(availW / effW, availH / effH),
                        PrintScaleMode.FitWidth => availW / effW,
                        PrintScaleMode.Actual => 1.0,
                        PrintScaleMode.Custom => Math.Clamp(config.CustomScalePercent / 100.0, 0.05, 10.0),
                        _ => 1.0
                    };

                    var drawW = srcW * scale;
                    var drawH = srcH * scale;

                    var outPage = outDoc.AddPage();
                    outPage.Width = XUnit.FromPoint(pageW);
                    outPage.Height = XUnit.FromPoint(pageH);
                    using var gfx = XGraphics.FromPdfPage(outPage);
                    gfx.DrawRectangle(XBrushes.White, 0, 0, pageW, pageH);
                    gfx.IntersectClip(new XRect(mL, mT, availW, availH));

                    var cx = mL + availW / 2.0;
                    var cy = mT + availH / 2.0;
                    var state = gfx.Save();
                    gfx.TranslateTransform(cx, cy);
                    if (rotate90) gfx.RotateTransform(90);
                    gfx.DrawImage(form, new XRect(-drawW / 2.0, -drawH / 2.0, drawW, drawH));
                    gfx.Restore(state);
                }
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            if (temp is not null && File.Exists(temp)) try { File.Delete(temp); } catch { }
        }
    }

    public static PrintConfiguration ParseCli(Dictionary<string, string> flags, HashSet<string> switches)
    {
        var scaleMode = (flags.GetValueOrDefault("fit") ?? "fit").ToLowerInvariant() switch
        {
            "width" => PrintScaleMode.FitWidth,
            "actual" => PrintScaleMode.Actual,
            "custom" => PrintScaleMode.Custom,
            _ => PrintScaleMode.Fit
        };
        var orient = switches.Contains("landscape") ? PrintOrientationMode.Landscape
            : switches.Contains("portrait") ? PrintOrientationMode.Portrait
            : PrintOrientationMode.Auto;

        double mT = 0, mB = 0, mL = 0, mR = 0;
        if (flags.TryGetValue("margins", out var mStr))
        {
            var parts = mStr.Split([',', '，'], StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 4)
            {
                mT = PdfLengthUnitExtensions.ParseToPoints(parts[0]) ?? 0;
                mB = PdfLengthUnitExtensions.ParseToPoints(parts[1]) ?? 0;
                mL = PdfLengthUnitExtensions.ParseToPoints(parts[2]) ?? 0;
                mR = PdfLengthUnitExtensions.ParseToPoints(parts[3]) ?? 0;
            }
            else if (parts.Length == 1)
            {
                var v = PdfLengthUnitExtensions.ParseToPoints(parts[0]) ?? 0;
                mT = mB = mL = mR = v;
            }
        }

        return new PrintConfiguration(
            PageRangeSpec: flags.GetValueOrDefault("pages") ?? "all",
            ScaleMode: scaleMode,
            CustomScalePercent: double.TryParse(flags.GetValueOrDefault("scale"), out var sc) ? sc : 100.0,
            PaperSpec: flags.GetValueOrDefault("paper") ?? "a4",
            Orientation: orient,
            MarginTopPt: mT,
            MarginBottomPt: mB,
            MarginLeftPt: mL,
            MarginRightPt: mR,
            Copies: Math.Max(1, int.TryParse(flags.GetValueOrDefault("copies"), out var cp) ? cp : 1),
            AutoRotate: !switches.Contains("no-rotate"),
            PrinterName: flags.GetValueOrDefault("printer"));
    }
}
