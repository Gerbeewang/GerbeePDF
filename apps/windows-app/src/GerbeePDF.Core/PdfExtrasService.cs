// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;
using System.Xml.Linq;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

/// <summary>
/// 扩展工具集：提取内嵌图片、修复 PDF、拍平批注表单、颜色与色域转换、对比两个 PDF、文档导入转 PDF、导出 Word（RTF / 可选 LibreOffice）、批量工作流。
/// </summary>
public static class PdfExtrasService
{
    // MARK: - 提取内嵌图片

    public static IReadOnlyList<ExtractedEmbeddedImage> ExtractEmbeddedImages(
        string inputPath,
        string outputDirectory,
        ExtractEmbeddedImagesOptions options,
        string? password = null,
        Action<double>? progress = null)
    {
        var bytes = File.ReadAllBytes(inputPath);
        var parseOpt = string.IsNullOrEmpty(password)
            ? new PdfPigParsingOptions()
            : new PdfPigParsingOptions { Password = password };
        using var pig = PdfPigDocument.Open(bytes, parseOpt);
        Directory.CreateDirectory(outputDirectory);

        var prefix = Path.GetFileNameWithoutExtension(inputPath);
        var ext = options.Format == ExportImageFormat.Jpeg ? "jpg" : "png";
        var seenHashes = new HashSet<string>(StringComparer.Ordinal);
        var results = new List<ExtractedEmbeddedImage>();
        var counter = 0;

        for (var p = 1; p <= pig.NumberOfPages; p++)
        {
            var page = pig.GetPage(p);
            foreach (var img in page.GetImages())
            {
                if (img.WidthInSamples < options.MinPixelSize || img.HeightInSamples < options.MinPixelSize)
                {
                    continue;
                }

                byte[]? decodedBytes = null;
                if (img.TryGetPng(out var pngBytes) && pngBytes is { Length: > 0 })
                {
                    decodedBytes = pngBytes;
                }
                else
                {
                    var raw = img.RawBytes.ToArray();
                    if (raw.Length > 4 && raw[0] == 0xFF && raw[1] == 0xD8)
                    {
                        decodedBytes = raw;
                    }
                }

                if (decodedBytes is null || decodedBytes.Length == 0)
                {
                    continue;
                }

                byte[] reencoded;
                int pxW = img.WidthInSamples, pxH = img.HeightInSamples;
                try
                {
                    using var ms = new MemoryStream(decodedBytes);
                    var decoder = BitmapDecoder.Create(ms, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                    var frame = decoder.Frames[0];
                    pxW = frame.PixelWidth;
                    pxH = frame.PixelHeight;
                    if (pxW < options.MinPixelSize || pxH < options.MinPixelSize) continue;

                    BitmapEncoder encoder = options.Format == ExportImageFormat.Jpeg
                        ? new JpegBitmapEncoder { QualityLevel = Math.Clamp((int)Math.Round(options.JpegQuality * 100), 10, 100) }
                        : new PngBitmapEncoder();
                    encoder.Frames.Add(BitmapFrame.Create(frame));
                    using var outMs = new MemoryStream();
                    encoder.Save(outMs);
                    reencoded = outMs.ToArray();
                }
                catch
                {
                    continue;
                }

                if (options.Deduplicate)
                {
                    var hash = Convert.ToHexString(SHA256.HashData(reencoded));
                    if (!seenHashes.Add(hash)) continue;
                }

                counter++;
                var outPath = Path.Combine(outputDirectory, $"{prefix}-p{p:D3}-img{counter:D3}.{ext}");
                File.WriteAllBytes(outPath, reencoded);
                results.Add(new ExtractedEmbeddedImage(p - 1, outPath, pxW, pxH, reencoded.Length));
            }

            progress?.Invoke((double)p / pig.NumberOfPages);
        }

        return results;
    }

    // MARK: - 修复 PDF

    public static RepairResult Repair(string inputPath, string outputPath, string? password = null, Action<double>? progress = null)
    {
        if (!File.Exists(inputPath))
        {
            throw new FileNotFoundException("未找到需要修复的文件。", inputPath);
        }

        // 策略 1：PDFsharp 正常读取并干净重写
        try
        {
            using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
            if (src.PageCount > 0)
            {
                using var fresh = new PdfDocument();
                for (var i = 0; i < src.PageCount; i++)
                {
                    fresh.AddPage(src.Pages[i]);
                    progress?.Invoke((double)(i + 1) / src.PageCount);
                }
                var count = fresh.PageCount;
                PdfDocumentOperations.SaveAtomically(fresh, outputPath);
                return new RepairResult(outputPath, count, "重写文档结构", "原文件可读取，已重建为干净的标准 PDF");
            }
        }
        catch (PdfPasswordRequiredException) { throw; }
        catch (PdfWrongPasswordException) { throw; }
        catch
        {
            // 进入策略 2
        }

        // 策略 2：扫描字节对象重建经典 xref 表
        var raw = File.ReadAllBytes(inputPath);
        var rebuilt = RebuildClassicXRef(raw);
        if (rebuilt is not null)
        {
            var tmp = Path.Combine(Path.GetTempPath(), $"gerbee-repair-{Guid.NewGuid():N}.pdf");
            try
            {
                File.WriteAllBytes(tmp, rebuilt);
                try
                {
                    using var src = PdfDocumentOperations.OpenPdfSharp(tmp, PdfDocumentOpenMode.Import, password);
                    if (src.PageCount > 0)
                    {
                        using var fresh = new PdfDocument();
                        for (var i = 0; i < src.PageCount; i++)
                        {
                            fresh.AddPage(src.Pages[i]);
                            progress?.Invoke((double)(i + 1) / src.PageCount);
                        }
                        var count = fresh.PageCount;
                        PdfDocumentOperations.SaveAtomically(fresh, outputPath);
                        return new RepairResult(outputPath, count, "重建交叉引用表", $"已扫描对象重建 xref 表并恢复 {count} 页");
                    }
                }
                catch
                {
                    // 若 PDFsharp 仍无法导入，使用 PDFium 容错渲染兜底恢复
                    var count = PdfRenderService.GetPageCount(tmp, password);
                    if (count > 0)
                    {
                        PdfDocumentOperations.RasterizeCompress(rebuilt, 150, 0.9, outputPath, false, password, progress);
                        return new RepairResult(outputPath, count, "重建 xref + 页面容错渲染恢复", $"已恢复 {count} 页内容");
                    }
                }
            }
            finally
            {
                if (File.Exists(tmp)) try { File.Delete(tmp); } catch { }
            }
        }

        // 策略 3：PDFium 直接容错加载原文件恢复
        try
        {
            var count = PdfRenderService.GetPageCount(inputPath, password);
            if (count > 0)
            {
                PdfDocumentOperations.RasterizeCompress(raw, 150, 0.9, outputPath, false, password, progress);
                return new RepairResult(outputPath, count, "PDFium 容错重绘", $"结构受损，已通过容错渲染恢复 {count} 页");
            }
        }
        catch (PdfPasswordRequiredException) { throw; }
        catch (PdfWrongPasswordException) { throw; }
        catch { }

        throw new PdfEngineException($"{Path.GetFileName(inputPath)} 文件结构损坏严重，无法自动修复。");
    }

    /// <summary>纯字节扫描 `N G obj ... endobj` 并重建经典 xref 表和 trailer。</summary>
    public static byte[]? RebuildClassicXRef(byte[] bytes)
    {
        var n = bytes.Length;
        if (n < 16) return null;
        var latin1 = Encoding.Latin1.GetString(bytes);
        if (!latin1.Contains("%PDF-", StringComparison.Ordinal)) return null;

        var objRegex = new Regex(@"(?:^|[\r\n ])(\d+)\s+\d+\s+obj(?=[\s<\[\(]|$)", RegexOptions.Compiled);
        var offsets = new Dictionary<int, int>();
        foreach (Match m in objRegex.Matches(latin1))
        {
            var g1 = m.Groups[1];
            if (int.TryParse(g1.Value, out var num) && num > 0)
            {
                offsets[num] = g1.Index;
            }
        }

        if (offsets.Count == 0) return null;
        var maxObj = offsets.Keys.Max();
        if (maxObj <= 0 || maxObj >= 5_000_000) return null;

        int? catalogNum = null, infoNum = null;
        foreach (var kv in offsets.OrderBy(k => k.Value))
        {
            var endIdx = latin1.IndexOf("endobj", kv.Value, StringComparison.Ordinal);
            var bodyEnd = endIdx > kv.Value ? Math.Min(n, endIdx + 6) : Math.Min(n, kv.Value + 4000);
            var chunk = latin1.Substring(kv.Value, bodyEnd - kv.Value);
            if (catalogNum is null && (chunk.Contains("/Type /Catalog", StringComparison.Ordinal) || chunk.Contains("/Type/Catalog", StringComparison.Ordinal)))
                catalogNum = kv.Key;
            if (infoNum is null && (chunk.Contains("/Type /Info", StringComparison.Ordinal) || chunk.Contains("/Type/Info", StringComparison.Ordinal)))
                infoNum = kv.Key;
        }
        if (catalogNum is null) return null;

        using var outMs = new MemoryStream();
        outMs.Write(Encoding.ASCII.GetBytes("%PDF-1.4\n"));
        var newOffsets = new Dictionary<int, long>();

        for (var num = 1; num <= maxObj; num++)
        {
            if (!offsets.TryGetValue(num, out var oldOff)) continue;
            var firstEnd = latin1.IndexOf("endobj", oldOff, StringComparison.Ordinal);
            if (firstEnd < 0) continue;
            var end = firstEnd + 6;

            // 若对象含 stream，跳到 endstream 后的 endobj
            var streamIdx = latin1.IndexOf("stream", oldOff, end - oldOff, StringComparison.Ordinal);
            if (streamIdx >= oldOff && (streamIdx == oldOff || latin1[streamIdx - 1] != 'e'))
            {
                var endStreamIdx = latin1.IndexOf("endstream", streamIdx + 6, StringComparison.Ordinal);
                if (endStreamIdx > streamIdx)
                {
                    var afterEnd = latin1.IndexOf("endobj", endStreamIdx + 9, StringComparison.Ordinal);
                    if (afterEnd > endStreamIdx)
                    {
                        end = afterEnd + 6;
                    }
                }
            }

            newOffsets[num] = outMs.Position;
            outMs.Write(bytes, oldOff, end - oldOff);
            outMs.WriteByte((byte)'\n');
        }

        var xrefOffset = outMs.Position;
        var sb = new StringBuilder();
        sb.Append($"xref\n0 {maxObj + 1}\n");
        sb.Append("0000000000 65535 f \n");
        for (var num = 1; num <= maxObj; num++)
        {
            sb.Append(newOffsets.TryGetValue(num, out var off)
                ? $"{off:D10} 00000 n \n"
                : "0000000000 65535 f \n");
        }
        sb.Append($"trailer\n<< /Size {maxObj + 1} /Root {catalogNum.Value} 0 R");
        if (infoNum.HasValue) sb.Append($" /Info {infoNum.Value} 0 R");
        sb.Append($" >>\nstartxref\n{xrefOffset}\n%%EOF\n");
        outMs.Write(Encoding.ASCII.GetBytes(sb.ToString()));
        return outMs.ToArray();
    }

    // MARK: - 拍平批注与表单（Flatten）

    public static void Flatten(string inputPath, string outputPath, IReadOnlyList<int>? pageIndices = null, string? password = null, Action<double>? progress = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var pdfBytes = File.ReadAllBytes(inputPath);
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var total = src.PageCount;
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        var targets = (pageIndices ?? Enumerable.Range(0, total).ToList())
            .Where(i => i >= 0 && i < total)
            .ToHashSet();
        if (targets.Count == 0) throw new PdfEngineException("未选择有效页面。");

        PdfPigDocument? pigDoc = null;
        try
        {
            var opt = string.IsNullOrEmpty(password) ? new PdfPigParsingOptions() : new PdfPigParsingOptions { Password = password };
            pigDoc = PdfPigDocument.Open(pdfBytes, opt);
        }
        catch { }

        using var outDoc = new PdfDocument();
        var streams = new List<MemoryStream>();
        try
        {
            for (var i = 0; i < total; i++)
            {
                if (targets.Contains(i))
                {
                    var dim = PdfRenderService.GetPageDimensions(pdfBytes, i, password);
                    // PDFium FPDF_ANNOT 将全部批注与表单外观精确烘焙到页面像素中，同时叠加隐藏文本层保证可搜索
                    var rendered = PdfRenderService.RenderPageToBgra(pdfBytes, i, dpi: 180, false, false, null, password, renderAnnotations: true);
                    var png = PdfRenderService.EncodeImageBytes(rendered, ExportImageFormat.Png);
                    var ms = new MemoryStream(png);
                    streams.Add(ms);

                    var page = outDoc.AddPage();
                    page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
                    page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));
                    using var gfx = XGraphics.FromPdfPage(page);
                    using var ximg = XImage.FromStream(ms);
                    gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);
                    if (pigDoc is not null && i < pigDoc.NumberOfPages)
                    {
                        PdfDocumentOperations.OverlayInvisibleText(pigDoc.GetPage(i + 1), page.Width.Point, page.Height.Point, gfx);
                    }
                }
                else
                {
                    outDoc.AddPage(src.Pages[i]);
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            pigDoc?.Dispose();
            foreach (var s in streams) s.Dispose();
        }
    }

    // MARK: - 颜色与色域转换（灰度 / 反色 / 调色 / CMYK）

    public static void ConvertColor(string inputPath, ColorConvertOptions options, string outputPath, string? password = null, Action<double>? progress = null)
    {
        var pdfBytes = File.ReadAllBytes(inputPath);
        var total = PdfRenderService.WithPdfiumDocument(pdfBytes, password, PDFiumCore.fpdfview.FPDF_GetPageCount);
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        var dpi = Math.Clamp(options.Dpi, 36, 600);
        using var outDoc = new PdfDocument();
        var streams = new List<MemoryStream>();

        try
        {
            for (var i = 0; i < total; i++)
            {
                var dim = PdfRenderService.GetPageDimensions(pdfBytes, i, password);
                var rendered = PdfRenderService.RenderPageToBgra(
                    pdfBytes,
                    i,
                    dpi: dpi,
                    transparentBackground: false,
                    grayscale: options.Mode == ColorConvertMode.Grayscale,
                    maxPixelDimension: null,
                    password: password);

                ApplyColorFilterInPlace(rendered.BgraPixels, options);
                var jpg = PdfRenderService.EncodeImageBytes(rendered, ExportImageFormat.Jpeg, 0.92);
                var ms = new MemoryStream(jpg);
                streams.Add(ms);

                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
                page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));
                using var gfx = XGraphics.FromPdfPage(page);
                using var ximg = XImage.FromStream(ms);
                gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        }
        finally
        {
            foreach (var s in streams) s.Dispose();
        }
    }

    private static void ApplyColorFilterInPlace(byte[] bgra, ColorConvertOptions options)
    {
        switch (options.Mode)
        {
            case ColorConvertMode.Grayscale:
                // 再次确保严格灰度
                for (var p = 0; p < bgra.Length; p += 4)
                {
                    var y = (byte)Math.Clamp((int)(0.114 * bgra[p] + 0.587 * bgra[p + 1] + 0.299 * bgra[p + 2]), 0, 255);
                    bgra[p] = bgra[p + 1] = bgra[p + 2] = y;
                }
                break;

            case ColorConvertMode.Invert:
                for (var p = 0; p < bgra.Length; p += 4)
                {
                    bgra[p] = (byte)(255 - bgra[p]);
                    bgra[p + 1] = (byte)(255 - bgra[p + 1]);
                    bgra[p + 2] = (byte)(255 - bgra[p + 2]);
                }
                break;

            case ColorConvertMode.Adjust:
                var brightness = options.Brightness; // -1..1
                var contrast = Math.Clamp(options.Contrast, 0.05, 4.0);
                var sat = Math.Clamp(options.Saturation, 0.0, 4.0);
                for (var p = 0; p < bgra.Length; p += 4)
                {
                    double b = bgra[p] / 255.0;
                    double g = bgra[p + 1] / 255.0;
                    double r = bgra[p + 2] / 255.0;

                    var luma = 0.299 * r + 0.587 * g + 0.114 * b;
                    r = luma + (r - luma) * sat;
                    g = luma + (g - luma) * sat;
                    b = luma + (b - luma) * sat;

                    r = (r - 0.5) * contrast + 0.5 + brightness;
                    g = (g - 0.5) * contrast + 0.5 + brightness;
                    b = (b - 0.5) * contrast + 0.5 + brightness;

                    bgra[p] = (byte)Math.Clamp((int)Math.Round(b * 255.0), 0, 255);
                    bgra[p + 1] = (byte)Math.Clamp((int)Math.Round(g * 255.0), 0, 255);
                    bgra[p + 2] = (byte)Math.Clamp((int)Math.Round(r * 255.0), 0, 255);
                }
                break;

            case ColorConvertMode.Cmyk:
                // 模拟 CMYK 印刷色域软打样（去除超印刷色域的高饱和荧光色并做黑版 UCR 映射）
                for (var p = 0; p < bgra.Length; p += 4)
                {
                    double b = bgra[p] / 255.0;
                    double g = bgra[p + 1] / 255.0;
                    double r = bgra[p + 2] / 255.0;
                    double k = 1.0 - Math.Max(r, Math.Max(g, b));
                    double denom = 1.0 - k;
                    double c = denom > 1e-6 ? (1.0 - r - k) / denom : 0;
                    double m = denom > 1e-6 ? (1.0 - g - k) / denom : 0;
                    double y = denom > 1e-6 ? (1.0 - b - k) / denom : 0;

                    // 典型印刷墨量限制与柔化
                    c = Math.Min(1.0, c * 0.96);
                    m = Math.Min(1.0, m * 0.96);
                    y = Math.Min(1.0, y * 0.96);
                    double r2 = (1.0 - c) * (1.0 - k);
                    double g2 = (1.0 - m) * (1.0 - k);
                    double b2 = (1.0 - y) * (1.0 - k);

                    bgra[p] = (byte)Math.Clamp((int)Math.Round(b2 * 255.0), 0, 255);
                    bgra[p + 1] = (byte)Math.Clamp((int)Math.Round(g2 * 255.0), 0, 255);
                    bgra[p + 2] = (byte)Math.Clamp((int)Math.Round(r2 * 255.0), 0, 255);
                }
                break;
        }
    }

    // MARK: - 对比两个 PDF

    public static CompareResult Compare(
        string leftPath,
        string rightPath,
        double dpi = 72,
        double threshold = 0.01,
        string? password = null,
        string? rightPassword = null,
        Action<double>? progress = null)
    {
        var leftBytes = File.ReadAllBytes(leftPath);
        var rightBytes = File.ReadAllBytes(rightPath);
        var rPw = rightPassword ?? password;
        var leftCount = PdfRenderService.WithPdfiumDocument(leftBytes, password, PDFiumCore.fpdfview.FPDF_GetPageCount);
        var rightCount = PdfRenderService.WithPdfiumDocument(rightBytes, rPw, PDFiumCore.fpdfview.FPDF_GetPageCount);
        var maxPages = Math.Max(leftCount, rightCount);
        if (maxPages <= 0) throw new PdfEngineException("两个文档均为空。");

        var leftTexts = PdfRenderService.ExtractText(leftPath, null, password).ToDictionary(t => t.PageIndex, t => t.Text.Trim());
        var rightTexts = PdfRenderService.ExtractText(rightPath, null, rPw).ToDictionary(t => t.PageIndex, t => t.Text.Trim());

        var diffs = new List<PageDifference>();
        int identical = 0, changed = 0;

        for (var i = 0; i < maxPages; i++)
        {
            if (i >= leftCount || i >= rightCount)
            {
                changed++;
                diffs.Add(new PageDifference(
                    i,
                    1.0,
                    i >= leftCount ? "仅右侧文档有这一页" : "仅左侧文档有这一页",
                    i >= leftCount ? $"右侧第 {i + 1} 页" : $"左侧第 {i + 1} 页",
                    0, 0, 0, 0));
                progress?.Invoke((double)(i + 1) / maxPages);
                continue;
            }

            var li = PdfRenderService.RenderPageToBgra(leftBytes, i, dpi, false, false, 1400, password);
            var ri = PdfRenderService.RenderPageToBgra(rightBytes, i, dpi, false, false, 1400, rPw);
            var ratio = ComputePixelDifference(li, ri);

            var lText = leftTexts.GetValueOrDefault(i, "");
            var rText = rightTexts.GetValueOrDefault(i, "");
            string textSummary;
            if (lText == rText) textSummary = "文本一致";
            else if (lText.Length == 0 || rText.Length == 0) textSummary = "一侧无文本";
            else textSummary = $"文本不同（左 {lText.Length} 字 / 右 {rText.Length} 字）";

            if (ratio < threshold && lText == rText)
            {
                identical++;
            }
            else
            {
                changed++;
                diffs.Add(new PageDifference(i, ratio, "有差异", textSummary, li.Width, li.Height, ri.Width, ri.Height));
            }

            progress?.Invoke((double)(i + 1) / maxPages);
        }

        return new CompareResult(leftCount, rightCount, diffs, identical, changed, maxPages);
    }

    private static double ComputePixelDifference(RenderedBitmapData a, RenderedBitmapData b)
    {
        var w = Math.Max(a.Width, b.Width);
        var h = Math.Max(a.Height, b.Height);
        if (w <= 0 || h <= 0) return 1.0;

        var step = Math.Max(1, (int)Math.Sqrt((w * (double)h) / 40000.0));
        int different = 0, total = 0;

        for (var y = 0; y < h; y += step)
        {
            for (var x = 0; x < w; x += step)
            {
                if (x >= a.Width || y >= a.Height || x >= b.Width || y >= b.Height)
                {
                    different++;
                }
                else
                {
                    var ai = y * a.Stride + x * 4;
                    var bi = y * b.Stride + x * 4;
                    if (Math.Abs(a.BgraPixels[ai] - b.BgraPixels[bi]) > 24
                        || Math.Abs(a.BgraPixels[ai + 1] - b.BgraPixels[bi + 1]) > 24
                        || Math.Abs(a.BgraPixels[ai + 2] - b.BgraPixels[bi + 2]) > 24)
                    {
                        different++;
                    }
                }
                total++;
            }
        }

        return total == 0 ? 0.0 : (double)different / total;
    }

    // MARK: - 文档导入转 PDF（TXT / Markdown / HTML / RTF / DOCX / DOC / ODT / PPT / PPTX / XLS / XLSX / CSV / SVG）

    private static readonly HashSet<string> SupportedImportExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".text", ".md", ".markdown", ".html", ".htm", ".xhtml",
        ".rtf", ".docx", ".doc", ".odt",
        ".ppt", ".pptx", ".xls", ".xlsx", ".csv", ".svg"
    };

    public static bool IsSupportedImportDocument(string path) =>
        SupportedImportExts.Contains(Path.GetExtension(path));

    private sealed record TextBlock(string Text, double FontScale, bool Bold, bool Italic, bool IsCode, double LeftIndent, double SpaceAfter);

    public static int ImportToPdf(string inputPath, string outputPath, ImportDocumentOptions? options = null, Action<double>? progress = null)
    {
        if (!File.Exists(inputPath))
        {
            throw new FileNotFoundException("未找到要导入的文档。", inputPath);
        }

        options ??= new ImportDocumentOptions();
        var ext = Path.GetExtension(inputPath).ToLowerInvariant();

        // 若本机装有 LibreOffice 且导入 Office 文档或 SVG，优先走高保真无头转换
        if (ext is ".doc" or ".docx" or ".odt" or ".ppt" or ".pptx" or ".xls" or ".xlsx" or ".svg")
        {
            var soffice = FindLibreOfficeExecutable();
            if (soffice is not null && TryConvertWithLibreOffice(soffice, inputPath, outputPath, "pdf"))
            {
                progress?.Invoke(1.0);
                return PdfRenderService.GetPageCount(outputPath);
            }
            if (ext is ".doc" or ".ppt" or ".pptx" or ".xls" or ".xlsx" or ".svg")
            {
                var hint = soffice is null
                    ? $"转换 {ext} 文件需要本机安装免费开源的 LibreOffice（https://www.libreoffice.org）。安装后直接拖入即可自动转 PDF。"
                    : $"LibreOffice 转换 {Path.GetFileName(inputPath)} 失败，请确认文件未损坏且未加密。";
                throw new PdfEngineException(hint);
            }
        }

        List<TextBlock> blocks = ext switch
        {
            ".md" or ".markdown" => ParseMarkdownBlocks(ReadTextAutoEncoding(inputPath)),
            ".html" or ".htm" or ".xhtml" => ParseHtmlBlocks(ReadTextAutoEncoding(inputPath)),
            ".rtf" => ParsePlainBlocks(StripRtfToText(ReadTextAutoEncoding(inputPath))),
            ".docx" => ParseDocxBlocks(inputPath),
            ".odt" => ParseOdtBlocks(inputPath),
            ".csv" => ParseCsvBlocks(ReadTextAutoEncoding(inputPath)),
            _ => ParsePlainBlocks(ReadTextAutoEncoding(inputPath))
        };

        if (blocks.Count == 0)
        {
            blocks.Add(new TextBlock(" ", 1.0, false, false, false, 0, 4));
        }

        return RenderBlocksToPdf(blocks, outputPath, options, progress);
    }

    private static List<TextBlock> ParseCsvBlocks(string raw)
    {
        if (raw.Length > 0 && raw[0] == '\uFEFF') raw = raw[1..];
        var list = new List<TextBlock>();
        foreach (var line in raw.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'))
        {
            var cols = ParseCsvLine(line);
            list.Add(new TextBlock(string.Join("  |  ", cols), 0.92, list.Count == 0, false, true, 0, 4));
        }
        return list;
    }

    private static List<string> ParseCsvLine(string line)
    {
        var result = new List<string>();
        var current = new StringBuilder();
        var inQuotes = false;
        for (var i = 0; i < line.Length; i++)
        {
            var ch = line[i];
            if (inQuotes)
            {
                if (ch == '"')
                {
                    if (i + 1 < line.Length && line[i + 1] == '"')
                    {
                        current.Append('"');
                        i++;
                    }
                    else
                    {
                        inQuotes = false;
                    }
                }
                else
                {
                    current.Append(ch);
                }
            }
            else if (ch == '"')
            {
                inQuotes = true;
            }
            else if (ch == ',')
            {
                result.Add(current.ToString());
                current.Clear();
            }
            else
            {
                current.Append(ch);
            }
        }
        result.Add(current.ToString());
        return result;
    }

    private static string ReadTextAutoEncoding(string path)
    {
        var bytes = File.ReadAllBytes(path);
        try
        {
            var utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);
            return utf8.GetString(bytes).TrimStart('\uFEFF');
        }
        catch
        {
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
            try { return Encoding.GetEncoding("GB18030").GetString(bytes); }
            catch { return Encoding.UTF8.GetString(bytes); }
        }
    }

    private static List<TextBlock> ParsePlainBlocks(string raw)
    {
        var list = new List<TextBlock>();
        foreach (var line in raw.Replace("\r\n", "\n").Split('\n'))
        {
            list.Add(new TextBlock(line, 1.0, false, false, false, 0, 4));
        }
        return list;
    }

    private static List<TextBlock> ParseMarkdownBlocks(string md)
    {
        var list = new List<TextBlock>();
        var inCode = false;
        double[] headingScale = [2.0, 1.6, 1.35, 1.2, 1.1, 1.05];

        foreach (var raw in md.Replace("\r\n", "\n").Split('\n'))
        {
            var trimmed = raw.Trim();
            if (trimmed.StartsWith("```", StringComparison.Ordinal))
            {
                inCode = !inCode;
                continue;
            }
            if (inCode)
            {
                list.Add(new TextBlock(raw, 0.88, false, false, true, 12, 2));
                continue;
            }
            if (trimmed.Length == 0)
            {
                list.Add(new TextBlock("", 0.6, false, false, false, 0, 4));
                continue;
            }
            if (trimmed is "---" or "***" or "___")
            {
                list.Add(new TextBlock(new string('─', 44), 0.9, false, false, false, 0, 6));
                continue;
            }

            var hashes = 0;
            while (hashes < trimmed.Length && hashes < 6 && trimmed[hashes] == '#') hashes++;
            if (hashes > 0 && trimmed.Length > hashes + 1 && trimmed[hashes] == ' ')
            {
                var body = CleanInlineMarkdown(trimmed[(hashes + 1)..]);
                list.Add(new TextBlock(body, headingScale[hashes - 1], true, false, false, 0, 8));
                continue;
            }

            if (trimmed.StartsWith("> ", StringComparison.Ordinal))
            {
                list.Add(new TextBlock(CleanInlineMarkdown(trimmed[2..]), 1.0, false, true, false, 18, 6));
                continue;
            }

            if (trimmed.StartsWith("- ", StringComparison.Ordinal) || trimmed.StartsWith("* ", StringComparison.Ordinal) || trimmed.StartsWith("+ ", StringComparison.Ordinal))
            {
                list.Add(new TextBlock("• " + CleanInlineMarkdown(trimmed[2..]), 1.0, false, false, false, 10, 5));
                continue;
            }

            list.Add(new TextBlock(CleanInlineMarkdown(trimmed), 1.0, false, false, false, 0, 6));
        }

        return list;
    }

    private static string CleanInlineMarkdown(string s)
    {
        s = Regex.Replace(s, @"`([^`]+)`", "$1");
        s = Regex.Replace(s, @"\*\*([^*]+)\*\*", "$1");
        s = Regex.Replace(s, @"\*([^*]+)\*", "$1");
        s = Regex.Replace(s, @"\[([^\]]+)\]\([^\)]+\)", "$1");
        return s;
    }

    private static List<TextBlock> ParseHtmlBlocks(string html)
    {
        var cleaned = Regex.Replace(html, @"<(script|style)[^>]*>[\s\S]*?</\1>", "", RegexOptions.IgnoreCase);
        var list = new List<TextBlock>();

        // 按标题与段落块切分
        cleaned = Regex.Replace(cleaned, @"<h([1-6])[^>]*>([\s\S]*?)</h\1>", m =>
            $"\n__H{m.Groups[1].Value}__{WebUtility.HtmlDecode(Regex.Replace(m.Groups[2].Value, "<[^>]+>", "")).Trim()}\n", RegexOptions.IgnoreCase);
        cleaned = Regex.Replace(cleaned, @"<(br|p|div|li|tr)[^>]*>", "\n", RegexOptions.IgnoreCase);
        cleaned = Regex.Replace(cleaned, @"<[^>]+>", "");
        cleaned = WebUtility.HtmlDecode(cleaned);

        double[] headingScale = [1.9, 1.55, 1.35, 1.2, 1.1, 1.05];
        foreach (var line in cleaned.Replace("\r\n", "\n").Split('\n'))
        {
            var t = line.Trim();
            if (t.Length == 0) continue;
            var hm = Regex.Match(t, @"^__H([1-6])__(.*)$");
            if (hm.Success)
            {
                var lvl = int.Parse(hm.Groups[1].Value);
                list.Add(new TextBlock(hm.Groups[2].Value.Trim(), headingScale[lvl - 1], true, false, false, 0, 8));
            }
            else
            {
                list.Add(new TextBlock(t, 1.0, false, false, false, 0, 6));
            }
        }
        return list;
    }

    private static string StripRtfToText(string rtf)
    {
        var s = Regex.Replace(rtf, @"\\u(-?\d+)\??", m =>
        {
            var code = int.Parse(m.Groups[1].Value);
            if (code < 0) code += 65536;
            return ((char)code).ToString();
        });
        s = Regex.Replace(s, @"\\par\b", "\n");
        s = Regex.Replace(s, @"\\line\b", "\n");
        s = Regex.Replace(s, @"\\tab\b", "\t");
        s = Regex.Replace(s, @"\{\\\*?[^{}]*\}", "");
        s = Regex.Replace(s, @"\\[a-zA-Z]+-?\d* ?", "");
        s = s.Replace("{", "").Replace("}", "");
        return s.Trim();
    }

    private static List<TextBlock> ParseDocxBlocks(string docxPath)
    {
        var list = new List<TextBlock>();
        using var zip = ZipFile.OpenRead(docxPath);
        var entry = zip.GetEntry("word/document.xml")
            ?? throw new PdfEngineException("无效的 DOCX 文档（缺少 word/document.xml）。");
        using var stream = entry.Open();
        var xdoc = XDocument.Load(stream);
        XNamespace w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
        var body = xdoc.Root?.Element(w + "body");
        if (body is null) return list;

        static string ExtractParagraphText(XElement p, XNamespace wNs)
        {
            var sb = new StringBuilder();
            foreach (var node in p.Descendants())
            {
                if (node.Name == wNs + "t") sb.Append(node.Value);
                else if (node.Name == wNs + "tab") sb.Append("    ");
                else if (node.Name == wNs + "br" || node.Name == wNs + "cr") sb.Append('\n');
            }
            return sb.ToString();
        }

        foreach (var child in body.Elements())
        {
            if (child.Name == w + "p")
            {
                var raw = ExtractParagraphText(child, w);
                var styleVal = child.Element(w + "pPr")?.Element(w + "pStyle")?.Attribute(w + "val")?.Value ?? "";
                var isHeading = styleVal.StartsWith("Heading", StringComparison.OrdinalIgnoreCase)
                    || styleVal.Contains("标题", StringComparison.Ordinal);
                foreach (var subLine in raw.Split('\n'))
                {
                    list.Add(new TextBlock(subLine, isHeading ? 1.45 : 1.0, isHeading, false, false, 0, isHeading ? 8 : 5));
                }
            }
            else if (child.Name == w + "tbl")
            {
                var rowIdx = 0;
                foreach (var tr in child.Elements(w + "tr"))
                {
                    var cells = new List<string>();
                    foreach (var tc in tr.Elements(w + "tc"))
                    {
                        var cellText = string.Join(" ", tc.Elements(w + "p")
                            .Select(p => ExtractParagraphText(p, w).Replace('\n', ' ').Trim())
                            .Where(s => s.Length > 0));
                        cells.Add(cellText);
                    }
                    if (cells.Count > 0)
                    {
                        list.Add(new TextBlock(string.Join("  |  ", cells), 0.94, rowIdx == 0, false, false, 0, 4));
                        rowIdx++;
                    }
                }
            }
        }
        return list;
    }

    private static List<TextBlock> ParseOdtBlocks(string odtPath)
    {
        var list = new List<TextBlock>();
        using var zip = ZipFile.OpenRead(odtPath);
        var entry = zip.GetEntry("content.xml")
            ?? throw new PdfEngineException("无效的 ODT 文档（缺少 content.xml）。");
        using var stream = entry.Open();
        var xdoc = XDocument.Load(stream);
        XNamespace textNs = "urn:oasis:names:tc:opendocument:xmlns:text:1.0";
        foreach (var el in xdoc.Descendants().Where(e => e.Name == textNs + "p" || e.Name == textNs + "h"))
        {
            var isHeading = el.Name == textNs + "h";
            list.Add(new TextBlock(el.Value, isHeading ? 1.45 : 1.0, isHeading, false, false, 0, isHeading ? 8 : 5));
        }
        return list;
    }

    private static int RenderBlocksToPdf(List<TextBlock> blocks, string outputPath, ImportDocumentOptions options, Action<double>? progress)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var pageW = options.Landscape ? options.PageHeightPt : options.PageWidthPt;
        var pageH = options.Landscape ? options.PageWidthPt : options.PageHeightPt;
        var margin = Math.Max(12, options.Margin);
        var footerH = options.ShowPageNumbers ? 22.0 : 0.0;
        var maxContentW = Math.Max(40, pageW - margin * 2);
        var bottomLimit = pageH - margin - footerH;
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var footerFont = new XFont(WindowsCjkFontResolver.SansFamily, 9, XFontStyleEx.Regular, fontOpt);

        using var outDoc = new PdfDocument();
        PdfPage? currentPage = null;
        XGraphics? gfx = null;
        var cursorY = margin;

        void StartNewPage()
        {
            gfx?.Dispose();
            currentPage = outDoc.AddPage();
            currentPage.Width = XUnit.FromPoint(pageW);
            currentPage.Height = XUnit.FromPoint(pageH);
            gfx = XGraphics.FromPdfPage(currentPage);
            gfx.DrawRectangle(XBrushes.White, 0, 0, pageW, pageH);
            cursorY = margin;
        }

        void DrawPageFooter(XGraphics g, int pageNum)
        {
            if (!options.ShowPageNumbers) return;
            g.DrawString(pageNum.ToString(), footerFont, XBrushes.Gray,
                new XRect(margin, pageH - margin / 2.0 - 10, maxContentW, 14),
                XStringFormats.TopCenter);
        }

        StartNewPage();
        try
        {
            for (var bi = 0; bi < blocks.Count; bi++)
            {
                var block = blocks[bi];
                var fontSize = Math.Max(6.0, options.FontSize * block.FontScale);
                var style = block.Bold ? XFontStyleEx.Bold : (block.Italic ? XFontStyleEx.Italic : XFontStyleEx.Regular);
                // Consolas 等纯西文等宽字体不含中文字形：只要代码块或 CSV 行包含非 ASCII 字符，就切到全字集 CJK 字体避免豆腐块
                var useMono = block.IsCode && !ContainsNonAscii(block.Text);
                var family = useMono ? WindowsCjkFontResolver.MonoFamily : WindowsCjkFontResolver.SansFamily;
                var font = new XFont(family, fontSize, style, fontOpt);
                var lineH = fontSize * 1.4;
                var availW = Math.Max(24, maxContentW - block.LeftIndent);

                var wrapped = WrapLineForGraphics(gfx!, block.Text, font, availW);
                var brush = block.Italic ? XBrushes.DimGray : XBrushes.Black;

                foreach (var line in wrapped)
                {
                    if (cursorY + lineH > bottomLimit)
                    {
                        DrawPageFooter(gfx!, outDoc.PageCount);
                        StartNewPage();
                    }

                    if (block.IsCode)
                    {
                        gfx!.DrawRectangle(new XSolidBrush(XColor.FromGrayScale(0.94)),
                            margin + block.LeftIndent - 4, cursorY, availW + 8, lineH);
                    }

                    if (!string.IsNullOrEmpty(line))
                    {
                        gfx!.DrawString(line, font, brush,
                            new XPoint(margin + block.LeftIndent, cursorY + fontSize));
                    }

                    cursorY += lineH;
                }

                cursorY += block.SpaceAfter;
                progress?.Invoke((double)(bi + 1) / blocks.Count);
            }

            if (gfx is not null)
            {
                DrawPageFooter(gfx, outDoc.PageCount);
            }
        }
        finally
        {
            gfx?.Dispose();
        }

        var totalPages = outDoc.PageCount;
        PdfDocumentOperations.SaveAtomically(outDoc, outputPath);
        return totalPages;
    }

    private static List<string> WrapLineForGraphics(XGraphics gfx, string text, XFont font, double maxWidth)
    {
        if (string.IsNullOrEmpty(text)) return [""];
        if (gfx.MeasureString(text, font).Width <= maxWidth) return [text];

        var lines = new List<string>();
        var current = new StringBuilder();
        foreach (var ch in text)
        {
            var candidate = current.ToString() + ch;
            if (current.Length > 0 && gfx.MeasureString(candidate, font).Width > maxWidth)
            {
                lines.Add(current.ToString());
                current.Clear();
            }
            current.Append(ch);
        }
        if (current.Length > 0) lines.Add(current.ToString());
        return lines;
    }

    // MARK: - 导出 Word（可编辑 RTF / 可选 LibreOffice 保版面）

    public static void ExportWord(
        string inputPath,
        string outputPath,
        WordExportStrategy strategy = WordExportStrategy.Editable,
        string? password = null,
        Action<double>? progress = null)
    {
        if (strategy == WordExportStrategy.LayoutPreserving)
        {
            var soffice = FindLibreOfficeExecutable()
                ?? throw new PdfEngineException("未检测到 LibreOffice（soffice.exe）。请先安装 LibreOffice，或切换为「可编辑 RTF（内置离线）」模式。");
            var ext = Path.GetExtension(outputPath).TrimStart('.').ToLowerInvariant();
            if (ext != "docx" && ext != "rtf" && ext != "doc") ext = "docx";
            if (!TryConvertWithLibreOffice(soffice, inputPath, outputPath, ext))
            {
                throw new PdfEngineException("LibreOffice 转换失败，请改用「可编辑 RTF」策略导出。");
            }
            progress?.Invoke(1.0);
            return;
        }

        var pages = PdfRenderService.ExtractText(inputPath, null, password);
        var sb = new StringBuilder();
        sb.Append(@"{\rtf1\ansi\ansicpg936\deff0{\fonttbl{\f0 Microsoft YaHei;}{\f1 Arial;}}\fs22 ");
        for (var i = 0; i < pages.Count; i++)
        {
            if (i > 0) sb.Append(@"\page ");
            foreach (var line in pages[i].Text.Replace("\r\n", "\n").Split('\n'))
            {
                AppendRtfEscaped(sb, line);
                sb.Append(@"\par ");
            }
            progress?.Invoke((double)(i + 1) / Math.Max(1, pages.Count));
        }
        sb.Append('}');

        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        File.WriteAllText(outputPath, sb.ToString(), Encoding.ASCII);
    }

    private static void AppendRtfEscaped(StringBuilder sb, string text)
    {
        foreach (var ch in text)
        {
            if (ch == '\\' || ch == '{' || ch == '}')
            {
                sb.Append('\\').Append(ch);
            }
            else if (ch >= 32 && ch <= 126)
            {
                sb.Append(ch);
            }
            else if (ch == '\t')
            {
                sb.Append(@"\tab ");
            }
            else
            {
                sb.Append(@"\u").Append((short)ch).Append('?');
            }
        }
    }

    public static string? FindLibreOfficeExecutable()
    {
        string[] candidates =
        [
            @"C:\Program Files\LibreOffice\program\soffice.exe",
            @"C:\Program Files (x86)\LibreOffice\program\soffice.exe"
        ];
        foreach (var c in candidates)
        {
            if (File.Exists(c)) return c;
        }
        var pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (!string.IsNullOrEmpty(pathEnv))
        {
            foreach (var dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                try
                {
                    var candidate = Path.Combine(dir.Trim(), "soffice.exe");
                    if (File.Exists(candidate)) return candidate;
                }
                catch { }
            }
        }
        return null;
    }

    private static bool ContainsNonAscii(string s)
    {
        foreach (var ch in s)
        {
            if (ch > 0x7F) return true;
        }
        return false;
    }

    private static bool ContainsCjk(string s)
    {
        foreach (var ch in s)
        {
            if ((ch >= 0x3000 && ch <= 0x9FFF) || (ch >= 0xF900 && ch <= 0xFAFF) || (ch >= 0xFF00 && ch <= 0xFFEF))
            {
                return true;
            }
        }
        return false;
    }

    private static readonly HashSet<string> WesternOnlyFontNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Times New Roman", "Times", "Cambria", "Calibri", "Calibri Light",
        "Arial", "Helvetica", "Helvetica Neue", "Georgia", "Verdana",
        "Tahoma", "Segoe UI", "Aptos", "Aptos Display", "Courier New",
        "Courier", "Consolas", "Liberation Serif", "Liberation Sans",
        "DejaVu Serif", "DejaVu Sans", "Carlito", "Caladea"
    };

    private static string XmlEscape(string s) =>
        s.Replace("&", "&amp;", StringComparison.Ordinal)
         .Replace("<", "&lt;", StringComparison.Ordinal)
         .Replace(">", "&gt;", StringComparison.Ordinal)
         .Replace("\"", "&quot;", StringComparison.Ordinal)
         .Replace("'", "&apos;", StringComparison.Ordinal);

    public static (string Sans, string Serif) ResolveWindowsCjkFontTargets()
    {
        var fontsDir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
        if (string.IsNullOrWhiteSpace(fontsDir) || !Directory.Exists(fontsDir))
        {
            fontsDir = @"C:\Windows\Fonts";
        }
        string sans = File.Exists(Path.Combine(fontsDir, "msyh.ttc")) ? "Microsoft YaHei"
            : File.Exists(Path.Combine(fontsDir, "Deng.ttf")) ? "DengXian"
            : File.Exists(Path.Combine(fontsDir, "simhei.ttf")) ? "SimHei"
            : File.Exists(Path.Combine(fontsDir, "simsun.ttc")) ? "SimSun"
            : "Microsoft YaHei";
        string serif = File.Exists(Path.Combine(fontsDir, "simsun.ttc")) ? "SimSun" : sans;
        return (sans, serif);
    }

    /// <summary>生成 Windows 端 LibreOffice 隔离 profile 的 CJK 字体替换与语言配置。</summary>
    public static string BuildLibreOfficeRegistryXcu(string sansTarget, string serifTarget)
    {
        var sans = XmlEscape(sansTarget);
        var serif = XmlEscape(serifTarget);
        (string Src, string Dst)[] substPairs =
        [
            ("PingFang SC", sans), ("苹方-简", sans), ("PingFang TC", sans), ("苹方-繁", sans),
            ("Hiragino Sans GB", sans), ("冬青黑体简体中文", sans), ("Heiti SC", sans), ("黑体-简", sans),
            ("Heiti TC", sans), ("STHeiti", sans), ("Microsoft YaHei", sans), ("微软雅黑", sans),
            ("Microsoft YaHei UI", sans), ("DengXian", sans), ("等线", sans), ("SimHei", sans), ("黑体", sans),
            ("Noto Sans CJK SC", sans), ("Noto Sans SC", sans), ("Source Han Sans SC", sans), ("思源黑体", sans),
            ("Songti SC", serif), ("宋体-简", serif), ("Songti TC", serif), ("STSong", serif),
            ("SimSun", serif), ("宋体", serif), ("NSimSun", serif), ("新宋体", serif),
            ("FangSong", serif), ("仿宋", serif), ("STFangsong", serif), ("KaiTi", serif), ("楷体", serif), ("STKaiti", serif),
            ("Noto Serif CJK SC", serif), ("Noto Serif SC", serif), ("Source Han Serif SC", serif), ("思源宋体", serif)
        ];

        var pairs = new StringBuilder();
        for (var i = 0; i < substPairs.Length; i++)
        {
            var (sf, df) = substPairs[i];
            if (string.Equals(sf, df, StringComparison.OrdinalIgnoreCase)) continue;
            pairs.Append($"""
              <item oor:path="/org.openoffice.Office.Common/Font/Substitution/FontPairs">
                <node oor:name="GerbeeSub{i}" oor:op="replace">
                  <prop oor:name="Always" oor:op="fuse"><value>true</value></prop>
                  <prop oor:name="OnScreenOnly" oor:op="fuse"><value>false</value></prop>
                  <prop oor:name="ReplaceFont" oor:op="fuse"><value>{XmlEscape(sf)}</value></prop>
                  <prop oor:name="SubstituteFont" oor:op="fuse"><value>{df}</value></prop>
                </node>
              </item>

            """);
        }

        return $"""
        <?xml version="1.0" encoding="UTF-8"?>
        <oor:items xmlns:oor="http://openoffice.org/2001/registry" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <item oor:path="/org.openoffice.Office.Common/VCL"><prop oor:name="UseSkia" oor:op="fuse"><value>false</value></prop></item>
          <item oor:path="/org.openoffice.Office.Common/I18N/CJK"><prop oor:name="CJKFont" oor:op="fuse"><value>true</value></prop></item>
          <item oor:path="/org.openoffice.Setup/L10N"><prop oor:name="ooSetupSystemLocale" oor:op="fuse"><value>zh-CN</value></prop></item>
          <item oor:path="/org.openoffice.Office.Linguistic/General"><prop oor:name="DefaultLocale_CJK" oor:op="fuse"><value>zh-CN</value></prop></item>
          <item oor:path="/org.openoffice.Office.Common/Font/Substitution"><prop oor:name="Replacement" oor:op="fuse"><value>true</value></prop></item>
          <item oor:path="/org.openoffice.Office.Writer/DefaultFontCJK"><prop oor:name="Standard" oor:op="fuse"><value>{sans}</value></prop></item>
          <item oor:path="/org.openoffice.Office.Writer/DefaultFontCJK"><prop oor:name="Heading" oor:op="fuse"><value>{sans}</value></prop></item>
          <item oor:path="/org.openoffice.Office.Writer/DefaultFontCJK"><prop oor:name="List" oor:op="fuse"><value>{sans}</value></prop></item>
          <item oor:path="/org.openoffice.Office.Writer/DefaultFontCJK"><prop oor:name="Caption" oor:op="fuse"><value>{sans}</value></prop></item>
          <item oor:path="/org.openoffice.Office.Writer/DefaultFontCJK"><prop oor:name="Index" oor:op="fuse"><value>{sans}</value></prop></item>
        {pairs}</oor:items>
        """;
    }

    public static string NormalizeOoxmlXml(string xml, string ext, string relPath, string sansTarget, string serifTarget)
    {
        var safeSans = XmlEscape(sansTarget);
        var safeSerif = XmlEscape(serifTarget);
        var txt = xml;
        if (ext == ".docx")
        {
            // 不改写 <w:lang w:eastAsia="en-US"/>，避免触发 LibreOffice Writer 东亚字符网格扩大行高导致原 1 页文档溢页
            if (relPath.Contains("theme", StringComparison.OrdinalIgnoreCase))
            {
                txt = txt.Replace(@"<a:ea typeface=""""/>", $@"<a:ea typeface=""{safeSans}""/>", StringComparison.Ordinal);
                txt = Regex.Replace(txt, @"(<a:font\s+script=""Hans""\s+typeface="")[^""]*("")", m => $"{m.Groups[1].Value}{safeSerif}{m.Groups[2].Value}");
            }
            txt = Regex.Replace(txt, @"<w:rFonts\b[^>]*/?>", m =>
            {
                var tag = m.Value;
                var ea = Regex.Match(tag, @"w:eastAsia=""([^""]*)""");
                if (ea.Success)
                {
                    var val = ea.Groups[1].Value.Trim();
                    if (val.Length == 0 || WesternOnlyFontNames.Contains(val))
                    {
                        return tag[..ea.Index] + $@"w:eastAsia=""{safeSans}""" + tag[(ea.Index + ea.Length)..];
                    }
                    return tag;
                }
                if (!tag.Contains("w:eastAsiaTheme=", StringComparison.Ordinal))
                {
                    if (tag.EndsWith("/>", StringComparison.Ordinal))
                        return tag[..^2] + $@" w:eastAsia=""{safeSans}""/>";
                    if (tag.EndsWith(">", StringComparison.Ordinal))
                        return tag[..^1] + $@" w:eastAsia=""{safeSans}"">";
                }
                return tag;
            });
        }
        else if (ext == ".xlsx")
        {
            if (string.Equals(relPath, "xl/styles.xml", StringComparison.OrdinalIgnoreCase))
            {
                txt = Regex.Replace(txt, @"(<name\s+val="")([^""]+)("")", m =>
                    WesternOnlyFontNames.Contains(m.Groups[2].Value.Trim())
                        ? $"{m.Groups[1].Value}{safeSans}{m.Groups[3].Value}"
                        : m.Value);
            }
            else if (string.Equals(relPath, "xl/sharedStrings.xml", StringComparison.OrdinalIgnoreCase))
            {
                txt = Regex.Replace(txt, @"(<rFont\s+val="")([^""]+)("")", m =>
                    WesternOnlyFontNames.Contains(m.Groups[2].Value.Trim())
                        ? $"{m.Groups[1].Value}{safeSans}{m.Groups[3].Value}"
                        : m.Value);
            }
            else if (relPath.Contains("theme", StringComparison.OrdinalIgnoreCase))
            {
                txt = txt.Replace(@"<a:ea typeface=""""/>", $@"<a:ea typeface=""{safeSans}""/>", StringComparison.Ordinal);
                txt = Regex.Replace(txt, @"(<a:font\s+script=""Hans""\s+typeface="")[^""]*("")", m => $"{m.Groups[1].Value}{safeSerif}{m.Groups[2].Value}");
            }
        }
        else if (ext == ".pptx")
        {
            txt = txt.Replace(@"<a:ea typeface=""""/>", $@"<a:ea typeface=""{safeSans}""/>", StringComparison.Ordinal);
            txt = Regex.Replace(txt, @"(<a:ea\s+typeface="")([^""]+)("")", m =>
                WesternOnlyFontNames.Contains(m.Groups[2].Value.Trim())
                    ? $"{m.Groups[1].Value}{safeSans}{m.Groups[3].Value}"
                    : m.Value);
            if (relPath.Contains("theme", StringComparison.OrdinalIgnoreCase))
            {
                txt = Regex.Replace(txt, @"(<a:font\s+script=""Hans""\s+typeface="")[^""]*("")", m => $"{m.Groups[1].Value}{safeSerif}{m.Groups[2].Value}");
            }
        }
        return txt;
    }

    public static string PrepareOoxmlForLibreOffice(string inputPath, string workDir, string sansTarget, string serifTarget)
    {
        var ext = Path.GetExtension(inputPath).ToLowerInvariant();
        if (ext is not (".docx" or ".xlsx" or ".pptx")) return inputPath;

        var rootPrefix = ext switch { ".docx" => "word/", ".xlsx" => "xl/", _ => "ppt/" };
        try
        {
            using var srcZip = ZipFile.OpenRead(inputPath);
            var hasAnyCjk = false;
            foreach (var entry in srcZip.Entries)
            {
                if (!entry.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase)
                    || !entry.FullName.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase))
                    continue;
                using var reader = new StreamReader(entry.Open(), Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                if (ContainsCjk(reader.ReadToEnd()))
                {
                    hasAnyCjk = true;
                    break;
                }
            }
            if (!hasAnyCjk) return inputPath;

            var normalizedPath = Path.Combine(workDir, "normalized-" + Path.GetFileName(inputPath));
            var modified = false;
            using (var outZip = ZipFile.Open(normalizedPath, ZipArchiveMode.Create))
            {
                foreach (var entry in srcZip.Entries)
                {
                    var outEntry = outZip.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                    using var inStream = entry.Open();
                    using var outStream = outEntry.Open();
                    if (entry.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase)
                        && entry.FullName.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase))
                    {
                        using var reader = new StreamReader(inStream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                        var original = reader.ReadToEnd();
                        var updated = NormalizeOoxmlXml(original, ext, entry.FullName, sansTarget, serifTarget);
                        if (!string.Equals(updated, original, StringComparison.Ordinal)) modified = true;
                        var bytes = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(updated);
                        outStream.Write(bytes, 0, bytes.Length);
                    }
                    else
                    {
                        inStream.CopyTo(outStream);
                    }
                }
            }
            return modified && File.Exists(normalizedPath) ? normalizedPath : inputPath;
        }
        catch
        {
            return inputPath;
        }
    }

    private static bool TryConvertWithLibreOffice(string sofficePath, string inputPath, string outputPath, string targetExt)
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-lo-{Guid.NewGuid():N}");
        var profileDir = Path.Combine(tmpDir, "lo-profile");
        var profileUserDir = Path.Combine(profileDir, "user");
        Directory.CreateDirectory(profileUserDir);
        try
        {
            var (sansTarget, serifTarget) = ResolveWindowsCjkFontTargets();
            var xcu = BuildLibreOfficeRegistryXcu(sansTarget, serifTarget);
            File.WriteAllText(Path.Combine(profileUserDir, "registrymodifications.xcu"), xcu, new UTF8Encoding(false));

            var effectiveInput = string.Equals(targetExt, "pdf", StringComparison.OrdinalIgnoreCase)
                ? PrepareOoxmlForLibreOffice(inputPath, tmpDir, sansTarget, serifTarget)
                : inputPath;

            var profileUri = new Uri(profileDir + Path.DirectorySeparatorChar).AbsoluteUri;
            var isPdfToWord = string.Equals(Path.GetExtension(effectiveInput), ".pdf", StringComparison.OrdinalIgnoreCase)
                && targetExt.ToLowerInvariant() is "docx" or "doc" or "rtf" or "odt";
            var inFilterArg = isPdfToWord ? " --infilter=writer_pdf_import" : "";
            var psi = new ProcessStartInfo
            {
                FileName = sofficePath,
                Arguments = $"-env:UserInstallation={profileUri} --headless --norestore{inFilterArg} --convert-to {targetExt} --outdir \"{tmpDir}\" \"{effectiveInput}\"",
                CreateNoWindow = true,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using var proc = Process.Start(psi);
            if (proc is null) return false;
            var stdoutTask = proc.StandardOutput.ReadToEndAsync();
            var stderrTask = proc.StandardError.ReadToEndAsync();
            if (!proc.WaitForExit(120_000))
            {
                try { proc.Kill(entireProcessTree: true); } catch { }
                return false;
            }
            Task.WaitAll([stdoutTask, stderrTask], 2000);
            if (proc.ExitCode != 0) return false;
            var produced = Directory.EnumerateFiles(tmpDir, $"*.{targetExt}").FirstOrDefault();
            if (produced is null) return false;
            var dir = Path.GetDirectoryName(outputPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.Copy(produced, outputPath, overwrite: true);
            return true;
        }
        catch
        {
            return false;
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    // MARK: - 批量工作流

    public static WorkflowResult RunWorkflow(
        string inputPath,
        string outputPath,
        IReadOnlyList<WorkflowStep> steps,
        string? password = null,
        Action<string, string, string?, Action<double>?>? ocrSearchablePdfRunner = null,
        Action<double>? progress = null)
    {
        if (!File.Exists(inputPath))
        {
            throw new FileNotFoundException("未找到输入 PDF 文件。", inputPath);
        }
        if (steps.Count == 0)
        {
            throw new PdfEngineException("工作流至少需要一个步骤。");
        }

        var outDir = Path.GetDirectoryName(outputPath) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        Directory.CreateDirectory(outDir);
        var workDir = Path.Combine(Path.GetTempPath(), $"gerbee-workflow-{Guid.NewGuid():N}");
        Directory.CreateDirectory(workDir);

        var current = inputPath;
        var currentPw = password;
        var log = new List<string>();
        var produced = new List<string>();
        var baseName = Path.GetFileNameWithoutExtension(inputPath);
        DocumentMetadata? pendingMeta = null;
        var metaAppliedIndex = -1;

        try
        {
            for (var i = 0; i < steps.Count; i++)
            {
                var step = steps[i];
                var stepBase = (double)i / steps.Count;
                var stepSpan = 1.0 / steps.Count;
                Action<double> stepProg = p => progress?.Invoke(stepBase + p * stepSpan);

                var intermediate = Path.Combine(workDir, $"step-{i + 1:D2}.pdf");
                var isLast = i == steps.Count - 1;
                var nextOut = isLast ? outputPath : intermediate;

                switch (step.Kind)
                {
                    case WorkflowStepKind.Compress:
                    {
                        var r = PdfDocumentOperations.Compress(
                            new CompressionRequest(current, nextOut, step.CompressPreset, step.TargetBytes, true, true, currentPw),
                            stepProg);
                        current = nextOut;
                        currentPw = null;
                        log.Add($"压缩：{ByteSizeFormatter.Format(r.OriginalBytes)} → {ByteSizeFormatter.Format(r.CompressedBytes)}");
                        if (!string.IsNullOrEmpty(r.Note)) log.Add("  " + r.Note);
                        break;
                    }
                    case WorkflowStepKind.Watermark:
                        PdfEnhancementService.AddWatermark(current,
                            new WatermarkOptions(step.WatermarkText, Opacity: step.WatermarkOpacity, Layout: step.WatermarkLayout),
                            null, nextOut, currentPw);
                        current = nextOut;
                        currentPw = null;
                        log.Add($"水印：{step.WatermarkText}");
                        break;

                    case WorkflowStepKind.HeaderFooter:
                    {
                        var h = (step.Header ?? "").Split('|');
                        var f = (step.Footer ?? "").Split('|');
                        static string At(string[] a, int idx) => idx < a.Length ? a[idx] : "";
                        PdfEnhancementService.AddHeaderFooter(current,
                            new HeaderFooterOptions(At(h, 0), At(h, 1), At(h, 2), At(f, 0), At(f, 1), At(f, 2)),
                            null, nextOut, currentPw);
                        current = nextOut;
                        currentPw = null;
                        log.Add("页眉页脚已添加");
                        break;
                    }
                    case WorkflowStepKind.SetMetadata:
                    {
                        var kw = (step.MetaKeywords ?? "")
                            .Split([',', ';', '，', '；'], StringSplitOptions.RemoveEmptyEntries)
                            .Select(s => s.Trim())
                            .Where(s => s.Length > 0)
                            .ToList();
                        var meta = new DocumentMetadata(step.MetaTitle, step.MetaAuthor, step.MetaSubject, kw);
                        PdfEnhancementService.WriteMetadata(meta, current, nextOut, currentPw);
                        pendingMeta = meta;
                        metaAppliedIndex = i;
                        current = nextOut;
                        currentPw = null;
                        log.Add("文档属性已更新");
                        break;
                    }
                    case WorkflowStepKind.Grayscale:
                        ConvertColor(current, new ColorConvertOptions(ColorConvertMode.Grayscale), nextOut, currentPw, stepProg);
                        current = nextOut;
                        currentPw = null;
                        log.Add("已转为灰度");
                        break;

                    case WorkflowStepKind.Invert:
                        ConvertColor(current, new ColorConvertOptions(ColorConvertMode.Invert), nextOut, currentPw, stepProg);
                        current = nextOut;
                        currentPw = null;
                        log.Add("已反色");
                        break;

                    case WorkflowStepKind.Flatten:
                        Flatten(current, nextOut, null, currentPw, stepProg);
                        current = nextOut;
                        currentPw = null;
                        log.Add("已拍平批注与表单");
                        break;

                    case WorkflowStepKind.Ocr:
                        if (ocrSearchablePdfRunner is null)
                        {
                            throw new PdfEngineException("未注入 OCR 引擎。");
                        }
                        ocrSearchablePdfRunner(current, nextOut, currentPw, stepProg);
                        current = nextOut;
                        currentPw = null;
                        log.Add("已生成可搜索文本层（OCR）");
                        break;

                    case WorkflowStepKind.ExportImages:
                    {
                        var imgDir = Path.Combine(outDir, baseName + "-图片");
                        var imgs = PdfRenderService.ExportImages(current,
                            new ExportImageOptions(imgDir, step.ImageDpi, step.ImageFormat, 0.85, null, baseName),
                            currentPw, stepProg);
                        produced.AddRange(imgs.Select(x => x.FilePath));
                        log.Add($"导出 {imgs.Count} 张图片到 {Path.GetFileName(imgDir)}");
                        break;
                    }
                    case WorkflowStepKind.ExportWordEditable:
                    {
                        var rtfPath = OutputNaming.UniqueFilePath(outDir, baseName, "rtf");
                        ExportWord(current, rtfPath, WordExportStrategy.Editable, currentPw, stepProg);
                        produced.Add(rtfPath);
                        log.Add($"导出可编辑 Word（RTF）：{Path.GetFileName(rtfPath)}");
                        break;
                    }
                }
            }

            if (!File.Exists(outputPath) && File.Exists(current))
            {
                File.Copy(current, outputPath, overwrite: true);
            }

            // 若中途设置了属性而后续步骤重写了 PDF，结束前重新写回属性
            if (pendingMeta is not null && metaAppliedIndex >= 0 && metaAppliedIndex < steps.Count - 1 && File.Exists(outputPath))
            {
                var tmpMeta = Path.Combine(workDir, "reapply-meta.pdf");
                PdfEnhancementService.WriteMetadata(pendingMeta, outputPath, tmpMeta, null);
                File.Copy(tmpMeta, outputPath, overwrite: true);
            }

            if (File.Exists(outputPath))
            {
                produced.Insert(0, outputPath);
            }

            progress?.Invoke(1.0);
            return new WorkflowResult(outputPath, produced, log);
        }
        finally
        {
            try { Directory.Delete(workDir, recursive: true); } catch { }
        }
    }
}
