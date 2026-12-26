// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.AcroForms;
using PdfSharp.Pdf.Annotations;
using PdfSharp.Pdf.IO;
using PdfSharp.Pdf.Security;

namespace GerbeePDF.Core;

/// <summary>
/// 文档增强、批注、书签、加密解密、元数据、真涂黑、表单签章、元素体积分析服务。
/// </summary>
public static class PdfEnhancementService
{
    private static XColor ToXColor(AnnotationColor c, byte alpha = 255) => c switch
    {
        AnnotationColor.Yellow => XColor.FromArgb(alpha, 255, 235, 59),
        AnnotationColor.Green => XColor.FromArgb(alpha, 115, 217, 115),
        AnnotationColor.Blue => XColor.FromArgb(alpha, 89, 166, 255),
        AnnotationColor.Pink => XColor.FromArgb(alpha, 255, 140, 191),
        AnnotationColor.Purple => XColor.FromArgb(alpha, 179, 128, 255),
        AnnotationColor.Orange => XColor.FromArgb(alpha, 255, 166, 51),
        _ => XColor.FromArgb(alpha, 255, 235, 59)
    };

    private sealed class CustomPdfAnnotation : PdfAnnotation
    {
        public CustomPdfAnnotation(PdfDocument doc) : base(doc) { }
    }

    // MARK: - 批注（高亮 / 便签 / 自由文本）

    public static void AddAnnotation(string inputPath, AnnotationSpec spec, string outputPath, string? password = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        if (spec.PageIndex < 0 || spec.PageIndex >= doc.PageCount)
        {
            throw new PdfEngineException($"页码越界：第 {spec.PageIndex + 1} 页不存在。");
        }

        var page = doc.Pages[spec.PageIndex];
        var pageH = page.Height.Point;
        var rectPdf = new PdfRectangle(
            new XPoint(spec.Rect.X, spec.Rect.Y),
            new XPoint(spec.Rect.X + spec.Rect.Width, spec.Rect.Y + spec.Rect.Height));

        // 同步写入标准 PDF Annotation 对象 + 可见外观绘制（保证 PDFium/Edge/Adobe 100% 一致展示）
        var topY = pageH - spec.Rect.Y - spec.Rect.Height;
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);

        switch (spec.Kind)
        {
            case AnnotationKind.Highlight:
            {
                var ann = new CustomPdfAnnotation(doc);
                ann.Elements.SetName("/Subtype", "/Highlight");
                ann.Rectangle = rectPdf;
                ann.Color = ToXColor(spec.Color);
                ann.Contents = spec.Text ?? string.Empty;
                var q = new PdfArray(doc);
                double x1 = spec.Rect.X, y1 = spec.Rect.Y;
                double x2 = spec.Rect.X + spec.Rect.Width, y2 = spec.Rect.Y + spec.Rect.Height;
                q.Elements.Add(new PdfReal(x1)); q.Elements.Add(new PdfReal(y2));
                q.Elements.Add(new PdfReal(x2)); q.Elements.Add(new PdfReal(y2));
                q.Elements.Add(new PdfReal(x1)); q.Elements.Add(new PdfReal(y1));
                q.Elements.Add(new PdfReal(x2)); q.Elements.Add(new PdfReal(y1));
                ann.Elements.SetObject("/QuadPoints", q);
                page.Annotations.Add(ann);

                using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
                gfx.DrawRectangle(new XSolidBrush(ToXColor(spec.Color, 110)), spec.Rect.X, topY, spec.Rect.Width, spec.Rect.Height);
                break;
            }
            case AnnotationKind.StickyNote:
            {
                var noteAnn = new PdfTextAnnotation
                {
                    Title = "GerbeePDF",
                    Contents = spec.Text ?? string.Empty,
                    Icon = PdfTextAnnotationIcon.Note,
                    Color = ToXColor(spec.Color),
                    Rectangle = new PdfRectangle(new XPoint(spec.Rect.X, spec.Rect.Y), new XPoint(spec.Rect.X + 26, spec.Rect.Y + 26))
                };
                page.Annotations.Add(noteAnn);

                using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
                var noteTop = pageH - spec.Rect.Y - 26;
                gfx.DrawRoundedRectangle(
                    new XPen(XColor.FromArgb(200, 120, 95, 0), 1),
                    new XSolidBrush(ToXColor(spec.Color, 235)),
                    spec.Rect.X, noteTop, 26, 26, 4, 4);
                var iconFont = new XFont(WindowsCjkFontResolver.SansFamily, 11, XFontStyleEx.Bold, fontOpt);
                gfx.DrawString("注", iconFont, XBrushes.Black, new XRect(spec.Rect.X, noteTop, 26, 26), XStringFormats.Center);
                break;
            }
            case AnnotationKind.FreeText:
            {
                var ann = new CustomPdfAnnotation(doc);
                ann.Elements.SetName("/Subtype", "/FreeText");
                ann.Rectangle = rectPdf;
                ann.Contents = spec.Text ?? string.Empty;
                ann.Color = XColors.Transparent;
                page.Annotations.Add(ann);

                using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
                var font = new XFont(WindowsCjkFontResolver.SansFamily, Math.Clamp(spec.FontSize, 6, 72), XFontStyleEx.Regular, fontOpt);
                gfx.DrawString(spec.Text ?? string.Empty, font, XBrushes.Black,
                    new XRect(spec.Rect.X, topY, Math.Max(20, spec.Rect.Width), Math.Max(20, spec.Rect.Height)),
                    XStringFormats.TopLeft);
                break;
            }
        }

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    public static IReadOnlyList<AnnotationInfo> ListAnnotations(string inputPath, int pageIndex, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        if (pageIndex < 0 || pageIndex >= doc.PageCount)
        {
            return Array.Empty<AnnotationInfo>();
        }

        var page = doc.Pages[pageIndex];
        var list = new List<AnnotationInfo>();
        for (var i = 0; i < page.Annotations.Count; i++)
        {
            var ann = page.Annotations[i];
            var sub = ann.Elements.GetName("/Subtype")?.TrimStart('/') ?? "Annotation";
            var r = ann.Rectangle;
            list.Add(new AnnotationInfo(
                i,
                pageIndex,
                sub,
                ann.Contents ?? string.Empty,
                new PdfRectPt(r.X1, r.Y1, r.Width, r.Height)));
        }
        return list;
    }

    public static void ClearAnnotations(string inputPath, int pageIndex, string outputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        if (pageIndex >= 0 && pageIndex < doc.PageCount)
        {
            doc.Pages[pageIndex].Annotations.Clear();
        }
        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    // MARK: - 水印

    public static void AddWatermark(
        string inputPath,
        WatermarkOptions options,
        IReadOnlyList<int>? pageIndices,
        string outputPath,
        string? password = null)
    {
        if (string.IsNullOrWhiteSpace(options.Text))
        {
            throw new PdfEngineException("水印文字不能为空。");
        }

        WindowsCjkFontResolver.EnsureRegistered();
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        var total = doc.PageCount;
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        HashSet<int> targets = pageIndices is null
            ? Enumerable.Range(0, total).ToHashSet()
            : pageIndices.Where(i => i >= 0 && i < total).ToHashSet();
        if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

        var alpha = (byte)Math.Clamp((int)Math.Round(options.Opacity * 255), 5, 255);
        var brush = new XSolidBrush(XColor.FromArgb(alpha, options.ColorR, options.ColorG, options.ColorB));
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var font = new XFont(WindowsCjkFontResolver.SansFamily, Math.Clamp(options.FontSize, 8, 200), XFontStyleEx.Bold, fontOpt);

        foreach (var idx in targets)
        {
            var page = doc.Pages[idx];
            var w = page.Width.Point;
            var h = page.Height.Point;
            using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
            var size = gfx.MeasureString(options.Text, font);

            switch (options.Layout)
            {
                case WatermarkLayout.Center:
                    DrawRotatedCentered(gfx, options.Text, font, brush, w / 2.0, h / 2.0, options.RotationDegrees);
                    break;
                case WatermarkLayout.TopLeft:
                    gfx.DrawString(options.Text, font, brush, new XPoint(24, 24 + size.Height * 0.8));
                    break;
                case WatermarkLayout.TopRight:
                    gfx.DrawString(options.Text, font, brush, new XPoint(Math.Max(24, w - 24 - size.Width), 24 + size.Height * 0.8));
                    break;
                case WatermarkLayout.BottomLeft:
                    gfx.DrawString(options.Text, font, brush, new XPoint(24, Math.Max(24, h - 24)));
                    break;
                case WatermarkLayout.BottomRight:
                    gfx.DrawString(options.Text, font, brush, new XPoint(Math.Max(24, w - 24 - size.Width), Math.Max(24, h - 24)));
                    break;
                case WatermarkLayout.Tiled:
                    var stepX = Math.Max(80, size.Width * 1.8 + 40);
                    var stepY = Math.Max(80, size.Height * 4.0 + 40);
                    for (var y = size.Height; y < h + stepY; y += stepY)
                    {
                        for (var x = size.Width / 2; x < w + stepX; x += stepX)
                        {
                            DrawRotatedCentered(gfx, options.Text, font, brush, x, y, options.RotationDegrees);
                        }
                    }
                    break;
            }
        }

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    private static void DrawRotatedCentered(XGraphics gfx, string text, XFont font, XBrush brush, double cx, double cy, double angleDeg)
    {
        var state = gfx.Save();
        gfx.TranslateTransform(cx, cy);
        if (Math.Abs(angleDeg) > 0.01)
        {
            gfx.RotateTransform(angleDeg);
        }
        gfx.DrawString(text, font, brush, new XPoint(0, 0), XStringFormats.Center);
        gfx.Restore(state);
    }

    // MARK: - 页眉页脚

    public static void AddHeaderFooter(
        string inputPath,
        HeaderFooterOptions options,
        IReadOnlyList<int>? pageIndices,
        string outputPath,
        string? password = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        var total = doc.PageCount;
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        var title = doc.Info.Title ?? string.Empty;
        var dateStr = DateTime.Now.ToString("yyyy-MM-dd");
        HashSet<int> targets = pageIndices is null
            ? Enumerable.Range(0, total).ToHashSet()
            : pageIndices.Where(i => i >= 0 && i < total).ToHashSet();
        if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var font = new XFont(WindowsCjkFontResolver.SansFamily, Math.Clamp(options.FontSize, 6, 48), XFontStyleEx.Regular, fontOpt);
        var brush = new XSolidBrush(XColor.FromArgb(255, options.ColorR, options.ColorG, options.ColorB));

        foreach (var idx in targets)
        {
            var page = doc.Pages[idx];
            var w = page.Width.Point;
            var h = page.Height.Point;
            string Resolve(string s) => (s ?? "")
                .Replace("{page}", (idx + 1).ToString())
                .Replace("{pages}", total.ToString())
                .Replace("{title}", title)
                .Replace("{date}", dateStr);

            using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
            var marginX = 24.0;
            var headerY = 12.0;
            var footerY = Math.Max(20.0, h - options.FontSize - 12.0);
            var bandH = options.FontSize + 8.0;

            void DrawBand(string text, XStringFormat fmt, double y)
            {
                if (string.IsNullOrEmpty(text)) return;
                gfx.DrawString(text, font, brush, new XRect(marginX, y, Math.Max(40, w - marginX * 2), bandH), fmt);
            }

            DrawBand(Resolve(options.HeaderLeft), XStringFormats.TopLeft, headerY);
            DrawBand(Resolve(options.HeaderCenter), XStringFormats.TopCenter, headerY);
            DrawBand(Resolve(options.HeaderRight), XStringFormats.TopRight, headerY);

            DrawBand(Resolve(options.FooterLeft), XStringFormats.BottomLeft, footerY);
            DrawBand(Resolve(options.FooterCenter), XStringFormats.BottomCenter, footerY);
            DrawBand(Resolve(options.FooterRight), XStringFormats.BottomRight, footerY);
        }

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    // MARK: - 书签

    public static List<BookmarkItem> ReadBookmarks(string inputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var pageMap = new Dictionary<PdfPage, int>();
        for (var i = 0; i < doc.PageCount; i++)
        {
            pageMap[doc.Pages[i]] = i;
        }

        List<BookmarkItem> Collect(PdfOutlineCollection outlines)
        {
            var list = new List<BookmarkItem>();
            foreach (var o in outlines)
            {
                var pageIndex = 0;
                if (o.DestinationPage is not null && pageMap.TryGetValue(o.DestinationPage, out var found))
                {
                    pageIndex = found;
                }
                list.Add(new BookmarkItem
                {
                    Title = string.IsNullOrWhiteSpace(o.Title) ? "未命名" : o.Title,
                    PageIndex = pageIndex,
                    Children = Collect(o.Outlines)
                });
            }
            return list;
        }

        return Collect(doc.Outlines);
    }

    public static void WriteBookmarks(IReadOnlyList<BookmarkItem> bookmarks, string inputPath, string outputPath, string? password = null)
    {
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        using var outDoc = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            outDoc.AddPage(src.Pages[i]);
        }

        void AddItems(PdfOutlineCollection target, IReadOnlyList<BookmarkItem> items)
        {
            foreach (var item in items)
            {
                var pIdx = Math.Clamp(item.PageIndex, 0, Math.Max(0, outDoc.PageCount - 1));
                var outline = target.Add(
                    string.IsNullOrWhiteSpace(item.Title) ? "未命名" : item.Title,
                    outDoc.Pages[pIdx],
                    true);
                if (item.Children.Count > 0)
                {
                    AddItems(outline.Outlines, item.Children);
                }
            }
        }

        if (outDoc.PageCount > 0)
        {
            AddItems(outDoc.Outlines, bookmarks);
        }

        PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
    }

    // MARK: - 加密 / 解密

    public static void Encrypt(
        string inputPath,
        string userPassword,
        string? ownerPassword,
        string outputPath,
        string? currentPassword = null)
    {
        if (string.IsNullOrEmpty(userPassword))
        {
            throw new PdfEngineException("打开密码不能为空。");
        }

        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, currentPassword);
        using var outDoc = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            outDoc.AddPage(src.Pages[i]);
        }

        var sec = outDoc.SecuritySettings;
        sec.UserPassword = userPassword;
        sec.OwnerPassword = string.IsNullOrEmpty(ownerPassword) ? userPassword : ownerPassword;
        sec.PermitAnnotations = true;
        sec.PermitAssembleDocument = false;
        sec.PermitExtractContent = false;
        sec.PermitFormsFill = true;
        sec.PermitFullQualityPrint = true;
        sec.PermitModifyDocument = false;
        sec.PermitPrint = true;

        PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
    }

    public static void Decrypt(string inputPath, string password, string outputPath)
    {
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        using var fresh = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            fresh.AddPage(src.Pages[i]);
        }

        PdfDocumentOperations.SaveAtomically(fresh, outputPath);
    }

    // MARK: - 元数据读写与清理

    public static DocumentMetadata ReadMetadata(string inputPath, string? password = null)
    {
        var summary = PdfRenderService.GetDocumentSummary(inputPath, password);
        return new DocumentMetadata(
            Title: summary.Title ?? "",
            Author: summary.Author ?? "",
            Subject: summary.Subject ?? "",
            Keywords: summary.Keywords,
            Creator: summary.Creator ?? "",
            Producer: summary.Producer ?? "");
    }

    public static void WriteMetadata(DocumentMetadata metadata, string inputPath, string outputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        SetOrRemoveInfo(doc, "/Title", metadata.Title);
        SetOrRemoveInfo(doc, "/Author", metadata.Author);
        SetOrRemoveInfo(doc, "/Subject", metadata.Subject);
        SetOrRemoveInfo(doc, "/Creator", metadata.Creator);
        SetOrRemoveInfo(doc, "/Producer", metadata.Producer);
        var kw = metadata.Keywords is { Count: > 0 } ? string.Join(", ", metadata.Keywords) : "";
        SetOrRemoveInfo(doc, "/Keywords", kw);
        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    public static void ClearMetadata(string inputPath, string outputPath, string? password = null)
    {
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        using var fresh = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            fresh.AddPage(src.Pages[i]);
        }
        fresh.Info.Elements.Clear();
        PdfDocumentOperations.SaveAtomically(fresh, outputPath);
    }

    private static void SetOrRemoveInfo(PdfDocument doc, string key, string? value)
    {
        var trimmed = (value ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            doc.Info.Elements.Remove(key);
        }
        else
        {
            doc.Info.Elements.SetString(key, trimmed);
        }
    }

    // MARK: - 真涂黑脱敏（Redaction）

    /// <summary>
    /// 真涂黑脱敏：将包含涂黑区域的页面栅格化并覆盖实心黑块，底层文本/矢量永久不可再提取；未涂黑页保持矢量。
    /// rectsByPage 使用页面显示坐标 pt（原点在左下角，与 macOS 保持一致）。
    /// </summary>
    public static void Redact(
        string inputPath,
        IReadOnlyDictionary<int, IReadOnlyList<PdfRectPt>> rectsByPage,
        string outputPath,
        string? password = null)
    {
        var pdfBytes = File.ReadAllBytes(inputPath);
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        using var outDoc = new PdfDocument();
        var streams = new List<MemoryStream>();

        try
        {
            for (var i = 0; i < src.PageCount; i++)
            {
                if (rectsByPage.TryGetValue(i, out var rects) && rects.Count > 0)
                {
                    var dim = PdfRenderService.GetPageDimensions(pdfBytes, i, password);
                    var rendered = PdfRenderService.RenderPageToBgra(pdfBytes, i, dpi: 144, false, false, null, password);
                    var scaleX = rendered.Width / Math.Max(1.0, dim.WidthPt);
                    var scaleY = rendered.Height / Math.Max(1.0, dim.HeightPt);

                    // 直接在 BGRA 像素缓冲区涂黑，彻底清除底层文字与像素
                    foreach (var r in rects)
                    {
                        var x0 = Math.Clamp((int)Math.Floor(r.X * scaleX), 0, rendered.Width);
                        var x1 = Math.Clamp((int)Math.Ceiling((r.X + r.Width) * scaleX), 0, rendered.Width);
                        // PDF 左下角原点 -> 位图左上角原点
                        var yTopPt = dim.HeightPt - (r.Y + r.Height);
                        var yBotPt = dim.HeightPt - r.Y;
                        var y0 = Math.Clamp((int)Math.Floor(yTopPt * scaleY), 0, rendered.Height);
                        var y1 = Math.Clamp((int)Math.Ceiling(yBotPt * scaleY), 0, rendered.Height);

                        for (var py = y0; py < y1; py++)
                        {
                            var row = py * rendered.Stride;
                            for (var px = x0; px < x1; px++)
                            {
                                var off = row + px * 4;
                                rendered.BgraPixels[off] = 0;
                                rendered.BgraPixels[off + 1] = 0;
                                rendered.BgraPixels[off + 2] = 0;
                                rendered.BgraPixels[off + 3] = 255;
                            }
                        }
                    }

                    var png = PdfRenderService.EncodeImageBytes(rendered, ExportImageFormat.Png);
                    var ms = new MemoryStream(png);
                    streams.Add(ms);

                    var page = outDoc.AddPage();
                    page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
                    page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));
                    using var gfx = XGraphics.FromPdfPage(page);
                    using var ximg = XImage.FromStream(ms);
                    gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);
                }
                else
                {
                    outDoc.AddPage(src.Pages[i]);
                }
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            foreach (var s in streams) s.Dispose();
        }
    }

    // MARK: - 表单与本地签章

    public static List<FormFieldInfo> ReadFormFields(string inputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var result = new List<FormFieldInfo>();
        if (doc.AcroForm?.Fields is null)
        {
            return result;
        }

        var idx = 0;
        foreach (var name in doc.AcroForm.Fields.Names)
        {
            var field = doc.AcroForm.Fields[name];
            if (field is null) continue;
            var type = field switch
            {
                PdfTextField => "Text",
                PdfCheckBoxField => "Button",
                PdfRadioButtonField => "Radio",
                PdfComboBoxField => "Choice",
                PdfListBoxField => "Choice",
                _ => field.GetType().Name
            };
            var value = field switch
            {
                PdfCheckBoxField cb => cb.Checked ? "true" : "false",
                PdfTextField tf => tf.Text ?? "",
                _ => field.Value?.ToString()?.Trim('(', ')') ?? ""
            };
            result.Add(new FormFieldInfo($"f-{idx++}", name, type, value, 0, !string.IsNullOrWhiteSpace(name)));
        }

        return result;
    }

    public static void FillFormFields(string inputPath, IReadOnlyDictionary<string, string> values, string outputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        if (doc.AcroForm?.Fields is not null)
        {
            doc.AcroForm.Elements.SetBoolean("/NeedAppearances", true);
            foreach (var kv in values)
            {
                var field = doc.AcroForm.Fields[kv.Key];
                if (field is null) continue;
                switch (field)
                {
                    case PdfTextField tf:
                        tf.ReadOnly = false;
                        tf.Value = new PdfString(kv.Value);
                        break;
                    case PdfCheckBoxField cb:
                        var on = kv.Value is "1" or "true" or "True" or "on" or "Yes";
                        cb.Checked = on;
                        break;
                    case PdfComboBoxField combo:
                        combo.Value = new PdfString(kv.Value);
                        break;
                    default:
                        field.Value = new PdfString(kv.Value);
                        break;
                }
            }
        }

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    public static void StampImage(string inputPath, string imagePath, int pageIndex, PdfRectPt rectPdfPt, string outputPath, string? password = null)
    {
        if (!File.Exists(imagePath))
        {
            throw new FileNotFoundException("未找到签章图片文件。", imagePath);
        }
        if (rectPdfPt.Width <= 0 || rectPdfPt.Height <= 0)
        {
            throw new PdfEngineException("签章区域宽高必须大于 0。");
        }

        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        if (pageIndex < 0 || pageIndex >= doc.PageCount)
        {
            throw new PdfEngineException($"页码越界：第 {pageIndex + 1} 页不存在。");
        }

        // 用 WIC 解码再重新编码为标准 PNG（保留 Alpha 透明通道，兼容 JPG/PNG/WebP/BMP）
        var raw = File.ReadAllBytes(imagePath);
        using var decMs = new MemoryStream(raw);
        var decoder = BitmapDecoder.Create(decMs, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        using var pngMs = new MemoryStream();
        var png = new PngBitmapEncoder();
        png.Frames.Add(BitmapFrame.Create(decoder.Frames[0]));
        png.Save(pngMs);
        pngMs.Position = 0;

        var page = doc.Pages[pageIndex];
        var topY = page.Height.Point - rectPdfPt.Y - rectPdfPt.Height;
        using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
        using var ximg = XImage.FromStream(pngMs);
        gfx.DrawImage(ximg, rectPdfPt.X, topY, rectPdfPt.Width, rectPdfPt.Height);

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    // MARK: - 元素体积分析

    private static readonly Regex ObjHeaderRegex = new(@"(\d+)\s+\d+\s+obj\b", RegexOptions.Compiled);

    public static List<ElementSizeItem> AnalyzeElements(string inputPath)
    {
        if (!File.Exists(inputPath))
        {
            return new List<ElementSizeItem>();
        }

        var bytes = File.ReadAllBytes(inputPath);
        // ISO-8859-1 单字节无损映射，1 char == 1 byte，体积统计精准不膨胀
        var latin1 = Encoding.Latin1.GetString(bytes);
        var matches = ObjHeaderRegex.Matches(latin1);
        var results = new List<ElementSizeItem>(matches.Count);

        for (var i = 0; i < matches.Count; i++)
        {
            var start = matches[i].Index;
            var end = i + 1 < matches.Count ? matches[i + 1].Index : latin1.Length;
            var size = (long)(end - start);
            var chunk = latin1.Substring(start, Math.Min(end - start, 4096));

            string kind;
            if (chunk.Contains("/Subtype /Image", StringComparison.Ordinal) || chunk.Contains("/Subtype/Image", StringComparison.Ordinal))
                kind = "图片";
            else if (chunk.Contains("/FontFile", StringComparison.Ordinal) || chunk.Contains("/Type /Font", StringComparison.Ordinal) || chunk.Contains("/Type/Font", StringComparison.Ordinal))
                kind = "字体";
            else if (chunk.Contains("/Type /Page", StringComparison.Ordinal) || chunk.Contains("/Type/Page", StringComparison.Ordinal))
                kind = "页面结构";
            else if (chunk.Contains("/FlateDecode", StringComparison.Ordinal) || chunk.Contains("/Length", StringComparison.Ordinal))
                kind = "内容流";
            else
                kind = "其他";

            var objNum = matches[i].Groups[1].Value;
            results.Add(new ElementSizeItem(i.ToString(), $"对象 {objNum}（{kind}）", kind, size));
        }

        return results.OrderByDescending(r => r.Bytes).Take(50).ToList();
    }
}
