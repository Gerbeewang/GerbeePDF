// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

public enum InvoiceSortOrder
{
    Original,
    Amount,
    Date
}

public sealed record RecognizedInvoice(
    string FilePath,
    string Kind,
    string InvoiceNumber,
    string Date,
    double? Amount,
    double Confidence);

public sealed record InvoicePackOptions(
    int PerSheet = 4,
    double PaperWidthPt = 595.28,
    double PaperHeightPt = 841.89,
    bool Landscape = false,
    InvoiceSortOrder Sort = InvoiceSortOrder.Original,
    bool TrimWhitespace = true,
    bool ShowSummary = true,
    bool ShowLabel = true);

public sealed record InvoicePackResult(
    string OutputPath,
    int InvoiceCount,
    int SheetCount,
    double TotalAmount,
    List<RecognizedInvoice> Invoices);

/// <summary>
/// 发票智能识别与拼版服务（#16）：类型/号码/日期/金额提取、横向自动旋转、真实内容裁白边、排序汇总与标签页脚。
/// </summary>
public static class PdfInvoiceService
{
    public static RecognizedInvoice Recognize(string filePath, string? password = null, Func<string, string?>? ocrProvider = null)
    {
        var pages = PdfRenderService.ExtractText(filePath, [0], password);
        var text = pages.FirstOrDefault()?.Text ?? "";
        if (string.IsNullOrWhiteSpace(text) && ocrProvider is not null)
            text = ocrProvider(filePath) ?? "";

        string kind = text.Contains("专用发票") ? "增值税专用发票"
            : text.Contains("电子发票") || text.Contains("电子普通发票") ? "电子发票"
            : text.Contains("普通发票") ? "增值税普通发票"
            : text.Contains("行程单") || text.Contains("航空运输") ? "航空行程单"
            : text.Contains("铁路") || text.Contains("车票") ? "火车票"
            : "未知/其他单据";

        var fields = PdfContentFieldExtractor.ExtractFromPages([new ExtractedPageText(0, text)], "invoice");
        var number = fields.FirstOrDefault(f => f.Key == "发票号码")?.Value ?? "";
        var date = fields.FirstOrDefault(f => f.Key is "开票日期" or "日期")?.Value ?? "";
        // 优先取「价税合计」（与 macOS InvoiceService 一致），旧样本无该字段时回退「金额」
        var amtRaw = (fields.FirstOrDefault(f => f.Key == "价税合计")?.Value
            ?? fields.FirstOrDefault(f => f.Key == "金额")?.Value)?.Replace(",", "");
        double? amount = double.TryParse(amtRaw, out var a) ? a : null;
        var conf = (kind != "未知/其他单据" ? 0.35 : 0.15)
            + (!string.IsNullOrEmpty(number) ? 0.25 : 0.0)
            + (!string.IsNullOrEmpty(date) ? 0.20 : 0.0)
            + (amount.HasValue ? 0.20 : 0.0);

        return new RecognizedInvoice(filePath, kind, number, date, amount, Math.Min(1.0, conf));
    }

    public static PdfRectPt DetectContentBounds(string pdfPath, int pageIndex, string? password)
    {
        var bytes = File.ReadAllBytes(pdfPath);
        var dim = PdfRenderService.GetPageDimensions(bytes, pageIndex, password);
        var rendered = PdfRenderService.RenderPageToBgra(bytes, pageIndex, dpi: 72, false, false, 600, password);
        int w = rendered.Width, h = rendered.Height, stride = rendered.Stride;
        var data = rendered.BgraPixels;
        int minX = w, maxX = -1, minY = h, maxY = -1;
        for (var y = 0; y < h; y++)
        {
            var rowOff = y * stride;
            for (var x = 0; x < w; x++)
            {
                var idx = rowOff + x * 4;
                if (data[idx] < 245 || data[idx + 1] < 245 || data[idx + 2] < 245)
                {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                }
            }
        }
        if (maxX <= minX || maxY <= minY) return new PdfRectPt(0, 0, dim.WidthPt, dim.HeightPt);
        var pad = 6;
        minX = Math.Max(0, minX - pad); minY = Math.Max(0, minY - pad);
        maxX = Math.Min(w - 1, maxX + pad); maxY = Math.Min(h - 1, maxY + pad);
        var sx = dim.WidthPt / w; var sy = dim.HeightPt / h;
        return new PdfRectPt(minX * sx, minY * sy, (maxX - minX + 1) * sx, (maxY - minY + 1) * sy);
    }

    public static InvoicePackResult Pack(
        IReadOnlyList<string> inputPaths,
        string outputPath,
        InvoicePackOptions options,
        string? password = null,
        IReadOnlyList<RecognizedInvoice>? preRecognized = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var invoices = preRecognized is { Count: > 0 }
            ? preRecognized.ToList()
            : inputPaths.Select(p => Recognize(p, password)).ToList();

        invoices = options.Sort switch
        {
            InvoiceSortOrder.Amount => invoices.OrderByDescending(i => i.Amount ?? 0).ToList(),
            InvoiceSortOrder.Date => invoices.OrderBy(i => i.Date).ToList(),
            _ => invoices
        };

        var perSheet = Math.Max(1, options.PerSheet);
        var (cols, rows) = perSheet switch
        {
            1 => (1, 1),
            2 => (1, 2),
            6 => (2, 3),
            8 => (2, 4),
            _ => (2, 2)
        };
        var sheetW = options.Landscape ? options.PaperHeightPt : options.PaperWidthPt;
        var sheetH = options.Landscape ? options.PaperWidthPt : options.PaperHeightPt;
        var margin = 20.0;
        var footerH = options.ShowSummary ? 22.0 : 0.0;
        var gap = 10.0;
        var cellW = (sheetW - margin * 2 - gap * (cols - 1)) / cols;
        var cellH = (sheetH - margin * 2 - footerH - gap * (rows - 1)) / rows;

        var font = new XFont(WindowsCjkFontResolver.SansFamily, 8, XFontStyleEx.Regular, new XPdfFontOptions(PdfFontEncoding.Unicode));
        var totalAmount = invoices.Sum(i => i.Amount ?? 0);
        var temps = new List<string>();
        try
        {
            using var outDoc = new PdfDocument();
            var sheetCount = (int)Math.Ceiling((double)invoices.Count / perSheet);
            for (var si = 0; si < sheetCount; si++)
            {
                var sheet = outDoc.AddPage();
                sheet.Width = XUnit.FromPoint(sheetW);
                sheet.Height = XUnit.FromPoint(sheetH);
                using var gfx = XGraphics.FromPdfPage(sheet);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheetW, sheetH);

                double pageTotal = 0;
                for (var slot = 0; slot < perSheet; slot++)
                {
                    var idx = si * perSheet + slot;
                    if (idx >= invoices.Count) break;
                    var inv = invoices[idx];
                    pageTotal += inv.Amount ?? 0;

                    var (srcPath, tmp) = PdfLayoutService.PrepareUnlockedSourceInternal(inv.FilePath, password);
                    if (tmp is not null) temps.Add(tmp);
                    using var form = XPdfForm.FromFile(srcPath);
                    form.PageNumber = 1;

                    var col = slot % cols;
                    var row = slot / cols;
                    var cx = margin + col * (cellW + gap);
                    var cy = margin + row * (cellH + gap);
                    var labelH = options.ShowLabel ? 12.0 : 0.0;
                    var rect = new XRect(cx, cy, cellW, Math.Max(10, cellH - labelH));

                    var srcRect = options.TrimWhitespace
                        ? DetectContentBounds(srcPath, 0, null)
                        : new PdfRectPt(0, 0, form.PointWidth, form.PointHeight);

                    var sc = Math.Min(rect.Width / Math.Max(1, srcRect.Width), rect.Height / Math.Max(1, srcRect.Height));
                    var dw = form.PointWidth * sc;
                    var dh = form.PointHeight * sc;
                    var dx = rect.X + (rect.Width - srcRect.Width * sc) / 2.0 - srcRect.X * sc;
                    var dy = rect.Y + (rect.Height - srcRect.Height * sc) / 2.0 - srcRect.Y * sc;
                    var st = gfx.Save();
                    gfx.IntersectClip(rect);
                    gfx.DrawImage(form, new XRect(dx, dy, dw, dh));
                    gfx.Restore(st);
                    gfx.DrawRectangle(new XPen(XColor.FromGrayScale(0.8), 0.5), rect);

                    if (options.ShowLabel)
                    {
                        var label = $"#{idx + 1} {inv.Kind} {inv.InvoiceNumber} {(inv.Amount.HasValue ? $"¥{inv.Amount:F2}" : "")}";
                        gfx.DrawString(label.Trim(), font, XBrushes.DarkSlateGray, new XRect(cx, rect.Bottom + 1, cellW, 11), XStringFormats.TopLeft);
                    }
                }

                if (options.ShowSummary)
                {
                    var sum = $"第 {si + 1}/{sheetCount} 张  本页合计：¥{pageTotal:F2}  总计（{invoices.Count} 张）：¥{totalAmount:F2}";
                    gfx.DrawString(sum, font, XBrushes.Black, new XRect(margin, sheetH - margin - footerH + 4, sheetW - margin * 2, footerH), XStringFormats.CenterLeft);
                }
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
            return new InvoicePackResult(outputPath, invoices.Count, sheetCount, totalAmount, invoices);
        }
        finally
        {
            foreach (var t in temps) if (File.Exists(t)) try { File.Delete(t); } catch { }
        }
    }

    public static void SaveJson(IReadOnlyList<RecognizedInvoice> invoices, string jsonPath)
    {
        File.WriteAllText(jsonPath, JsonSerializer.Serialize(invoices, new JsonSerializerOptions { WriteIndented = true }));
    }
}
