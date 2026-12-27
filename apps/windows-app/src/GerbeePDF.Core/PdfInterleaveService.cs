// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

public enum UnevenPagePolicy
{
    PadBlank,
    Truncate,
    Error
}

public sealed record InterleaveOptions(
    bool FlipBack180 = false,
    UnevenPagePolicy UnevenPolicy = UnevenPagePolicy.PadBlank);

public sealed record InterleaveResult(
    string OutputPath,
    int TotalPages,
    int OddCount,
    int EvenCount,
    int BlankPagesAdded,
    IReadOnlyList<string> SizeWarnings);

/// <summary>
/// 奇偶页交错合并服务（#4）：双文件交错（支持图片输入）、单文件拆奇偶再交错、背面 180° 翻转、页数不等三策略与逐页尺寸警告。
/// </summary>
public static class PdfInterleaveService
{
    private static (string PdfPath, string? TempFile) EnsurePdfUnlocked(string path, string? password)
    {
        if (OutputNaming.IsSupportedImage(path))
        {
            var tmpImg = Path.Combine(Path.GetTempPath(), $"gerbee-il-img-{Guid.NewGuid():N}.pdf");
            PdfDocumentOperations.ConvertImageToPdf(path, tmpImg);
            return (tmpImg, tmpImg);
        }
        return PdfLayoutService.PrepareUnlockedSourceInternal(path, password);
    }

    public static InterleaveResult Interleave(
        string oddPath,
        string evenPath,
        string outputPath,
        InterleaveOptions options,
        string? oddPassword = null,
        string? evenPassword = null)
    {
        var (oddPdf, oddTmp) = EnsurePdfUnlocked(oddPath, oddPassword);
        var (evenPdf, evenTmp) = EnsurePdfUnlocked(evenPath, evenPassword);
        try
        {
            using var oddForm = XPdfForm.FromFile(oddPdf);
            using var evenForm = XPdfForm.FromFile(evenPdf);
            var oddCount = oddForm.PageCount;
            var evenCount = evenForm.PageCount;

            if (oddCount != evenCount && options.UnevenPolicy == UnevenPagePolicy.Error)
            {
                throw new PdfEngineException($"奇数页（{oddCount} 页）与偶数页（{evenCount} 页）页数不等。");
            }

            var pairs = options.UnevenPolicy == UnevenPagePolicy.Truncate
                ? Math.Min(oddCount, evenCount)
                : Math.Max(oddCount, evenCount);

            var warnings = new List<string>();
            for (var i = 0; i < Math.Min(oddCount, evenCount); i++)
            {
                oddForm.PageNumber = i + 1;
                evenForm.PageNumber = i + 1;
                var dw = Math.Abs(oddForm.PointWidth - evenForm.PointWidth);
                var dh = Math.Abs(oddForm.PointHeight - evenForm.PointHeight);
                if (dw > 2.0 || dh > 2.0)
                {
                    warnings.Add($"第 {i + 1} 对页面尺寸不一致：奇页 {oddForm.PointWidth:0}×{oddForm.PointHeight:0}pt vs 偶页 {evenForm.PointWidth:0}×{evenForm.PointHeight:0}pt");
                }
            }

            var blanks = 0;
            using var outDoc = new PdfDocument();
            for (var i = 0; i < pairs; i++)
            {
                double refW = 595.28, refH = 841.89;
                if (i < oddCount)
                {
                    oddForm.PageNumber = i + 1;
                    refW = oddForm.PointWidth; refH = oddForm.PointHeight;
                    AddFormPage(outDoc, oddForm, rotate180: false);
                }
                else
                {
                    if (i < evenCount) { evenForm.PageNumber = i + 1; refW = evenForm.PointWidth; refH = evenForm.PointHeight; }
                    AddBlankPage(outDoc, refW, refH);
                    blanks++;
                }

                if (i < evenCount)
                {
                    evenForm.PageNumber = i + 1;
                    AddFormPage(outDoc, evenForm, rotate180: options.FlipBack180);
                }
                else
                {
                    if (i < oddCount) { oddForm.PageNumber = i + 1; refW = oddForm.PointWidth; refH = oddForm.PointHeight; }
                    AddBlankPage(outDoc, refW, refH);
                    blanks++;
                }
            }

            var finalCount = outDoc.PageCount;
            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return new InterleaveResult(outputPath, finalCount, oddCount, evenCount, blanks, warnings);
        }
        finally
        {
            if (oddTmp is not null && File.Exists(oddTmp)) try { File.Delete(oddTmp); } catch { }
            if (evenTmp is not null && File.Exists(evenTmp)) try { File.Delete(evenTmp); } catch { }
        }
    }

    public static InterleaveResult InterleaveSingle(
        string inputPath,
        string outputPath,
        InterleaveOptions options,
        IReadOnlyList<int>? oddPageIndices = null,
        IReadOnlyList<int>? evenPageIndices = null,
        string? password = null)
    {
        var (pdfPath, tmp) = EnsurePdfUnlocked(inputPath, password);
        try
        {
            using var form = XPdfForm.FromFile(pdfPath);
            var total = form.PageCount;
            if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

            List<int> odds, evens;
            if (oddPageIndices is { Count: > 0 } || evenPageIndices is { Count: > 0 })
            {
                odds = (oddPageIndices ?? []).Where(i => i >= 0 && i < total).ToList();
                evens = (evenPageIndices ?? []).Where(i => i >= 0 && i < total).ToList();
            }
            else
            {
                var half = (total + 1) / 2;
                odds = Enumerable.Range(0, half).ToList();
                evens = Enumerable.Range(half, total - half).ToList();
            }

            if (odds.Count != evens.Count && options.UnevenPolicy == UnevenPagePolicy.Error)
            {
                throw new PdfEngineException($"奇数页（{odds.Count}）与偶数页（{evens.Count}）数量不等。");
            }

            var pairs = options.UnevenPolicy == UnevenPagePolicy.Truncate
                ? Math.Min(odds.Count, evens.Count)
                : Math.Max(odds.Count, evens.Count);

            var warnings = new List<string>();
            for (var i = 0; i < Math.Min(odds.Count, evens.Count); i++)
            {
                form.PageNumber = odds[i] + 1;
                double ow = form.PointWidth, oh = form.PointHeight;
                form.PageNumber = evens[i] + 1;
                double ew = form.PointWidth, eh = form.PointHeight;
                if (Math.Abs(ow - ew) > 2 || Math.Abs(oh - eh) > 2)
                {
                    warnings.Add($"第 {i + 1} 对页面尺寸不一致：{ow:0}×{oh:0}pt vs {ew:0}×{eh:0}pt");
                }
            }

            int blanks = 0;
            using var outDoc = new PdfDocument();
            for (var i = 0; i < pairs; i++)
            {
                double refW = 595.28, refH = 841.89;
                if (i < odds.Count)
                {
                    form.PageNumber = odds[i] + 1;
                    refW = form.PointWidth; refH = form.PointHeight;
                    AddFormPage(outDoc, form, false);
                }
                else
                {
                    if (i < evens.Count) { form.PageNumber = evens[i] + 1; refW = form.PointWidth; refH = form.PointHeight; }
                    AddBlankPage(outDoc, refW, refH);
                    blanks++;
                }

                if (i < evens.Count)
                {
                    form.PageNumber = evens[i] + 1;
                    AddFormPage(outDoc, form, options.FlipBack180);
                }
                else
                {
                    if (i < odds.Count) { form.PageNumber = odds[i] + 1; refW = form.PointWidth; refH = form.PointHeight; }
                    AddBlankPage(outDoc, refW, refH);
                    blanks++;
                }
            }

            var finalCount = outDoc.PageCount;
            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return new InterleaveResult(outputPath, finalCount, odds.Count, evens.Count, blanks, warnings);
        }
        finally
        {
            if (tmp is not null && File.Exists(tmp)) try { File.Delete(tmp); } catch { }
        }
    }

    private static void AddFormPage(PdfDocument doc, XPdfForm form, bool rotate180)
    {
        var w = Math.Max(1.0, form.PointWidth);
        var h = Math.Max(1.0, form.PointHeight);
        var p = doc.AddPage();
        p.Width = XUnit.FromPoint(w);
        p.Height = XUnit.FromPoint(h);
        using var gfx = XGraphics.FromPdfPage(p);
        gfx.DrawRectangle(XBrushes.White, 0, 0, w, h);
        if (rotate180)
        {
            var s = gfx.Save();
            gfx.TranslateTransform(w / 2.0, h / 2.0);
            gfx.RotateTransform(180);
            gfx.DrawImage(form, new XRect(-w / 2.0, -h / 2.0, w, h));
            gfx.Restore(s);
        }
        else
        {
            gfx.DrawImage(form, new XRect(0, 0, w, h));
        }
    }

    private static void AddBlankPage(PdfDocument doc, double w, double h)
    {
        var p = doc.AddPage();
        p.Width = XUnit.FromPoint(Math.Max(1.0, w));
        p.Height = XUnit.FromPoint(Math.Max(1.0, h));
        using var gfx = XGraphics.FromPdfPage(p);
        gfx.DrawRectangle(XBrushes.White, 0, 0, w, h);
    }
}
