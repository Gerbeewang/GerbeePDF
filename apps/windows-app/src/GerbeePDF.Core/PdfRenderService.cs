// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PDFiumCore;
using UglyToad.PdfPig.Content;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

public sealed record RenderedBitmapData(
    byte[] BgraPixels,
    int Width,
    int Height,
    int Stride);

/// <summary>
/// 线程安全的 PDFium 渲染、页面尺寸读取、图片导出与 PdfPig 文本搜索/提取服务。
/// 全部采用内存加载（FPDF_LoadMemDocument + PdfPig byte[]），彻底避免中文路径编码问题与 Windows 文件句柄锁死。
/// </summary>
public static class PdfRenderService
{
    private static readonly object PdfiumSync = new();
    private static bool _pdfiumInitialized;

    // PDFium render flags
    private const int FpdfAnnot = 0x01;
    private const int FpdfLcdText = 0x02;
    private const int FpdfGrayscale = 0x08;
    private const int FpdfErrPassword = 4;

    public static void EnsureInitialized()
    {
        lock (PdfiumSync)
        {
            if (_pdfiumInitialized)
            {
                return;
            }

            fpdfview.FPDF_InitLibrary();
            _pdfiumInitialized = true;
        }
    }

    /// <summary>在 PDFium 同步锁内打开内存文档并执行回调，自动释放非托管缓冲区与文档句柄。</summary>
    internal static T WithPdfiumDocument<T>(byte[] pdfBytes, string? password, Func<FpdfDocumentT, T> action)
    {
        EnsureInitialized();
        // 可重入锁（Monitor 支持同线程递归进入），供页级渲染器在已持有 PDFium 会话时安全调用。
        lock (PdfiumSync)
        {
            using var handle = PdfiumDocumentHandle.Open(pdfBytes, password);
            return action(handle.Document);
        }
    }

    /// <summary>已打开的非托管 PDFium 文档句柄（自持内存缓冲区，Dispose 时自动关闭并释放内存）。</summary>
    internal sealed class PdfiumDocumentHandle : IDisposable
    {
        private IntPtr _memory;
        public FpdfDocumentT Document { get; }
        private bool _disposed;

        private PdfiumDocumentHandle(IntPtr memory, FpdfDocumentT document)
        {
            _memory = memory;
            Document = document;
        }

        public static PdfiumDocumentHandle Open(byte[] pdfBytes, string? password)
        {
            EnsureInitialized();
            lock (PdfiumSync)
            {
                return OpenLocked(pdfBytes, password);
            }
        }

        private static PdfiumDocumentHandle OpenLocked(byte[] pdfBytes, string? password)
        {
            var ptr = Marshal.AllocHGlobal(pdfBytes.Length);
            try
            {
                Marshal.Copy(pdfBytes, 0, ptr, pdfBytes.Length);
                var doc = fpdfview.FPDF_LoadMemDocument(ptr, pdfBytes.Length, password);
                if (doc is null)
                {
                    var err = fpdfview.FPDF_GetLastError();
                    if (err == FpdfErrPassword)
                    {
                        if (string.IsNullOrEmpty(password)) throw new PdfPasswordRequiredException();
                        throw new PdfWrongPasswordException();
                    }
                    throw new PdfEngineException($"PDFium 无法打开文档（错误码：{err}）。");
                }
                return new PdfiumDocumentHandle(ptr, doc);
            }
            catch
            {
                Marshal.FreeHGlobal(ptr);
                throw;
            }
        }

        public void Dispose()
        {
            lock (PdfiumSync)
            {
                if (_disposed) return;
                _disposed = true;
                if (Document is not null) fpdfview.FPDF_CloseDocument(Document);
                if (_memory != IntPtr.Zero)
                {
                    Marshal.FreeHGlobal(_memory);
                    _memory = IntPtr.Zero;
                }
            }
        }
    }

    /// <summary>
    /// 在已打开的 PDFium 文档句柄上渲染单页（调用方负责持有句柄与线程同步，不重复打开文档）。
    /// 返回 BGRx/BGRA 像素缓冲区；非透明模式下直接请求 FPDFBitmap 的 BGRx 格式以省去逐像素 Alpha 覆写。
    /// </summary>
    internal static RenderedBitmapData RenderPageOnDocument(
        FpdfDocumentT doc, int pageIndex, double dpi, bool grayscale = false, bool renderAnnotations = true)
    {
        // PDFiumCore 原生库未开启多进程内并发锁，所有 PDFium 调用必须串行化，否则并行 LoadPage 会导致内存损坏。
        lock (PdfiumSync)
        {
            return RenderPageOnDocumentLocked(doc, pageIndex, dpi, grayscale, renderAnnotations);
        }
    }

    private static RenderedBitmapData RenderPageOnDocumentLocked(
        FpdfDocumentT doc, int pageIndex, double dpi, bool grayscale, bool renderAnnotations)
    {
        var count = fpdfview.FPDF_GetPageCount(doc);
        if (pageIndex < 0 || pageIndex >= count)
        {
            throw new ArgumentOutOfRangeException(nameof(pageIndex));
        }
        var page = fpdfview.FPDF_LoadPage(doc, pageIndex)
            ?? throw new PdfEngineException($"无法加载第 {pageIndex + 1} 页。");
        try
        {
            var wPt = Math.Max(1.0, fpdfview.FPDF_GetPageWidth(page));
            var hPt = Math.Max(1.0, fpdfview.FPDF_GetPageHeight(page));
            var scale = Math.Max(12.0, dpi) / 72.0;
            var pxW = Math.Max(1, (int)Math.Round(wPt * scale));
            var pxH = Math.Max(1, (int)Math.Round(hPt * scale));
            // 非透明输出：JpegBitmapEncoder 会忽略 Alpha 通道，因此无需逐像素把 Alpha 改写成 255。
            var bmp = fpdfview.FPDFBitmapCreate(pxW, pxH, 0)
                ?? throw new PdfEngineException("PDFium 位图分配失败。");
            try
            {
                fpdfview.FPDFBitmapFillRect(bmp, 0, 0, pxW, pxH, 0xFFFFFFFFu);
                var flags = FpdfLcdText;
                if (renderAnnotations) flags |= FpdfAnnot;
                if (grayscale) flags |= FpdfGrayscale;
                fpdfview.FPDF_RenderPageBitmap(bmp, page, 0, 0, pxW, pxH, 0, flags);

                var stride = fpdfview.FPDFBitmapGetStride(bmp);
                var buffer = new byte[stride * pxH];
                Marshal.Copy(fpdfview.FPDFBitmapGetBuffer(bmp), buffer, 0, buffer.Length);
                return new RenderedBitmapData(buffer, pxW, pxH, stride);
            }
            finally
            {
                fpdfview.FPDFBitmapDestroy(bmp);
            }
        }
        finally
        {
            fpdfview.FPDF_ClosePage(page);
        }
    }

    public static (bool IsEncrypted, bool NeedsPassword) CheckEncryptionStatus(string filePath)
    {
        if (!File.Exists(filePath))
        {
            return (false, false);
        }

        var bytes = File.ReadAllBytes(filePath);
        EnsureInitialized();
        lock (PdfiumSync)
        {
            var ptr = Marshal.AllocHGlobal(bytes.Length);
            try
            {
                Marshal.Copy(bytes, 0, ptr, bytes.Length);
                var doc = fpdfview.FPDF_LoadMemDocument(ptr, bytes.Length, null);
                if (doc is null)
                {
                    var err = fpdfview.FPDF_GetLastError();
                    if (err == FpdfErrPassword)
                    {
                        return (true, true);
                    }
                    return (false, false);
                }

                try
                {
                    var secRev = fpdfview.FPDF_GetSecurityHandlerRevision(doc);
                    return (secRev >= 0, false);
                }
                finally
                {
                    fpdfview.FPDF_CloseDocument(doc);
                }
            }
            finally
            {
                Marshal.FreeHGlobal(ptr);
            }
        }
    }

    public static int GetPageCount(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var bytes = File.ReadAllBytes(filePath);
        return GetPageCount(bytes, password);
    }

    public static int GetPageCount(byte[] pdfBytes, string? password = null)
        => WithPdfiumDocument(pdfBytes, password, fpdfview.FPDF_GetPageCount);

    public static PageDimensionInfo GetPageDimensions(string filePath, int pageIndex, string? password = null)
    {
        var bytes = File.ReadAllBytes(filePath);
        return GetPageDimensions(bytes, pageIndex, password);
    }

    public static PageDimensionInfo GetPageDimensions(byte[] pdfBytes, int pageIndex, string? password = null)
    {
        return WithPdfiumDocument(pdfBytes, password, doc =>
        {
            var count = fpdfview.FPDF_GetPageCount(doc);
            if (pageIndex < 0 || pageIndex >= count)
            {
                throw new ArgumentOutOfRangeException(nameof(pageIndex));
            }

            var page = fpdfview.FPDF_LoadPage(doc, pageIndex)
                ?? throw new PdfEngineException($"无法加载第 {pageIndex + 1} 页。");
            try
            {
                // PDFium FPDF_GetPageWidth / Height 已综合 CropBox 与页面 /Rotate 旋转角
                var w = fpdfview.FPDF_GetPageWidth(page);
                var h = fpdfview.FPDF_GetPageHeight(page);
                return new PageDimensionInfo(w, h);
            }
            finally
            {
                fpdfview.FPDF_ClosePage(page);
            }
        });
    }

    public static IReadOnlyList<PageDimensionInfo> GetAllPageDimensions(string filePath, string? password = null)
    {
        var bytes = File.ReadAllBytes(filePath);
        return GetAllPageDimensions(bytes, password);
    }

    public static IReadOnlyList<PageDimensionInfo> GetAllPageDimensions(byte[] pdfBytes, string? password = null)
    {
        return WithPdfiumDocument(pdfBytes, password, doc =>
        {
            var count = fpdfview.FPDF_GetPageCount(doc);
            var list = new List<PageDimensionInfo>(count);
            for (var i = 0; i < count; i++)
            {
                var page = fpdfview.FPDF_LoadPage(doc, i);
                if (page is null)
                {
                    list.Add(new PageDimensionInfo(595.28, 841.89));
                    continue;
                }

                try
                {
                    list.Add(new PageDimensionInfo(
                        fpdfview.FPDF_GetPageWidth(page),
                        fpdfview.FPDF_GetPageHeight(page)));
                }
                finally
                {
                    fpdfview.FPDF_ClosePage(page);
                }
            }
            return list;
        });
    }

    public static DocumentSummary GetDocumentSummary(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var fileInfo = new FileInfo(filePath);
        var bytes = File.ReadAllBytes(filePath);
        var (encrypted, _) = CheckEncryptionStatus(filePath);

        var (pageCount, firstDim) = WithPdfiumDocument(bytes, password, doc =>
        {
            var count = fpdfview.FPDF_GetPageCount(doc);
            PageDimensionInfo? dim = null;
            if (count > 0)
            {
                var p0 = fpdfview.FPDF_LoadPage(doc, 0);
                if (p0 is not null)
                {
                    try
                    {
                        dim = new PageDimensionInfo(fpdfview.FPDF_GetPageWidth(p0), fpdfview.FPDF_GetPageHeight(p0));
                    }
                    finally
                    {
                        fpdfview.FPDF_ClosePage(p0);
                    }
                }
            }
            return (count, dim);
        });

        string? title = null, author = null, subject = null, creator = null, producer = null;
        var keywords = new List<string>();
        try
        {
            var opt = string.IsNullOrEmpty(password)
                ? new PdfPigParsingOptions()
                : new PdfPigParsingOptions { Password = password };
            using var pig = PdfPigDocument.Open(bytes, opt);
            title = NullIfEmpty(pig.Information?.Title);
            author = NullIfEmpty(pig.Information?.Author);
            subject = NullIfEmpty(pig.Information?.Subject);
            creator = NullIfEmpty(pig.Information?.Creator);
            producer = NullIfEmpty(pig.Information?.Producer);
            var kwRaw = pig.Information?.Keywords;
            if (!string.IsNullOrWhiteSpace(kwRaw))
            {
                keywords.AddRange(kwRaw
                    .Split([',', ';', '，', '；'], StringSplitOptions.RemoveEmptyEntries)
                    .Select(s => s.Trim())
                    .Where(s => s.Length > 0));
            }
        }
        catch
        {
            // 部分特殊/损坏元数据的 PDF 允许仅凭 PDFium 摘要打开
        }

        return new DocumentSummary(
            FilePath: filePath,
            PageCount: pageCount,
            FirstPageDimensions: firstDim,
            FileSizeBytes: fileInfo.Length,
            IsEncrypted: encrypted,
            IsLocked: false,
            Title: title,
            Author: author,
            Subject: subject,
            Keywords: keywords,
            Creator: creator,
            Producer: producer);
    }

    public static RenderedBitmapData RenderPageToBgra(
        string filePath,
        int pageIndex,
        double dpi = 150,
        bool transparentBackground = false,
        bool grayscale = false,
        int? maxPixelDimension = null,
        string? password = null,
        bool renderAnnotations = true)
    {
        var bytes = File.ReadAllBytes(filePath);
        return RenderPageToBgra(bytes, pageIndex, dpi, transparentBackground, grayscale, maxPixelDimension, password, renderAnnotations);
    }

    public static RenderedBitmapData RenderPageToBgra(
        byte[] pdfBytes,
        int pageIndex,
        double dpi = 150,
        bool transparentBackground = false,
        bool grayscale = false,
        int? maxPixelDimension = null,
        string? password = null,
        bool renderAnnotations = true)
    {
        return WithPdfiumDocument(pdfBytes, password, doc =>
        {
            var count = fpdfview.FPDF_GetPageCount(doc);
            if (pageIndex < 0 || pageIndex >= count)
            {
                throw new ArgumentOutOfRangeException(nameof(pageIndex));
            }

            var page = fpdfview.FPDF_LoadPage(doc, pageIndex)
                ?? throw new PdfEngineException($"无法加载第 {pageIndex + 1} 页。");
            try
            {
                var wPt = Math.Max(1.0, fpdfview.FPDF_GetPageWidth(page));
                var hPt = Math.Max(1.0, fpdfview.FPDF_GetPageHeight(page));
                var scale = Math.Max(12.0, dpi) / 72.0;
                var pxW = Math.Max(1, (int)Math.Round(wPt * scale));
                var pxH = Math.Max(1, (int)Math.Round(hPt * scale));

                if (maxPixelDimension.HasValue && maxPixelDimension.Value > 0)
                {
                    var maxSide = Math.Max(pxW, pxH);
                    if (maxSide > maxPixelDimension.Value)
                    {
                        var ratio = (double)maxPixelDimension.Value / maxSide;
                        pxW = Math.Max(1, (int)Math.Round(pxW * ratio));
                        pxH = Math.Max(1, (int)Math.Round(pxH * ratio));
                    }
                }

                var bmp = fpdfview.FPDFBitmapCreate(pxW, pxH, transparentBackground ? 1 : 0)
                    ?? throw new PdfEngineException("PDFium 位图分配失败。");
                try
                {
                    var fillColor = transparentBackground ? 0x00000000u : 0xFFFFFFFFu;
                    fpdfview.FPDFBitmapFillRect(bmp, 0, 0, pxW, pxH, fillColor);
                    var flags = FpdfLcdText;
                    if (renderAnnotations) flags |= FpdfAnnot;
                    if (grayscale) flags |= FpdfGrayscale;
                    fpdfview.FPDF_RenderPageBitmap(bmp, page, 0, 0, pxW, pxH, 0, flags);

                    var bufPtr = fpdfview.FPDFBitmapGetBuffer(bmp);
                    var stride = fpdfview.FPDFBitmapGetStride(bmp);
                    var totalBytes = stride * pxH;
                    var buffer = new byte[totalBytes];
                    Marshal.Copy(bufPtr, buffer, 0, totalBytes);

                    if (!transparentBackground)
                    {
                        // 确保非透明模式下 Alpha 通道为 255，方便 WIC/WPF 直接处理
                        for (var y = 0; y < pxH; y++)
                        {
                            var row = y * stride;
                            for (var x = 0; x < pxW; x++)
                            {
                                buffer[row + x * 4 + 3] = 255;
                            }
                        }
                    }

                    return new RenderedBitmapData(buffer, pxW, pxH, stride);
                }
                finally
                {
                    fpdfview.FPDFBitmapDestroy(bmp);
                }
            }
            finally
            {
                fpdfview.FPDF_ClosePage(page);
            }
        });
    }

    public static BitmapSource ToFrozenBitmapSource(RenderedBitmapData data, double dpi = 96.0)
    {
        var bs = BitmapSource.Create(
            data.Width,
            data.Height,
            dpi,
            dpi,
            PixelFormats.Bgra32,
            null,
            data.BgraPixels,
            data.Stride);
        bs.Freeze();
        return bs;
    }

    public static BitmapSource RenderPageBitmapSource(
        string filePath,
        int pageIndex,
        double dpi = 120,
        int? maxPixelDimension = null,
        string? password = null)
    {
        var data = RenderPageToBgra(filePath, pageIndex, dpi, false, false, maxPixelDimension, password);
        return ToFrozenBitmapSource(data, 96.0);
    }

    public static BitmapSource RenderThumbnail(string filePath, int pageIndex, int maxEdgePx = 220, string? password = null)
    {
        var data = RenderPageToBgra(filePath, pageIndex, 72, false, false, maxEdgePx, password);
        return ToFrozenBitmapSource(data, 96.0);
    }

    public static byte[] EncodeImageBytes(RenderedBitmapData data, ExportImageFormat format, double jpegQuality = 0.85)
    {
        var bitmap = ToFrozenBitmapSource(data, 96.0);
        BitmapEncoder encoder = format == ExportImageFormat.Jpeg
            ? new JpegBitmapEncoder { QualityLevel = Math.Clamp((int)Math.Round(jpegQuality * 100), 10, 100) }
            : new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var ms = new MemoryStream();
        encoder.Save(ms);
        return ms.ToArray();
    }

    public static IReadOnlyList<ExportedImageResult> ExportImages(
        string filePath,
        ExportImageOptions options,
        string? password = null,
        Action<double>? progress = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var pdfBytes = File.ReadAllBytes(filePath);
        var total = WithPdfiumDocument(pdfBytes, password, fpdfview.FPDF_GetPageCount);
        if (total <= 0)
        {
            throw new PdfEngineException("文档没有任何页面。");
        }

        var indices = (options.PageIndices ?? Enumerable.Range(0, total).ToList())
            .Where(i => i >= 0 && i < total)
            .Distinct()
            .ToList();
        if (indices.Count == 0)
        {
            throw new PdfEngineException("未选择有效的导出页面。");
        }

        Directory.CreateDirectory(options.OutputDirectory);
        var prefix = string.IsNullOrWhiteSpace(options.FileNamePrefix)
            ? Path.GetFileNameWithoutExtension(filePath)
            : options.FileNamePrefix!;
        var ext = options.Format == ExportImageFormat.Jpeg ? "jpg" : "png";
        var digits = Math.Max(3, total.ToString().Length);

        var results = new List<ExportedImageResult>(indices.Count);
        for (var idx = 0; idx < indices.Count; idx++)
        {
            var pageIdx = indices[idx];
            var rendered = RenderPageToBgra(
                pdfBytes,
                pageIdx,
                dpi: options.Dpi,
                transparentBackground: options.TransparentBackground && options.Format == ExportImageFormat.Png,
                grayscale: options.Grayscale,
                maxPixelDimension: null,
                password: password);
            var encoded = EncodeImageBytes(rendered, options.Format, options.JpegQuality);
            var fileName = $"{prefix}-{(pageIdx + 1).ToString().PadLeft(digits, '0')}.{ext}";
            var outPath = Path.Combine(options.OutputDirectory, fileName);
            File.WriteAllBytes(outPath, encoded);
            results.Add(new ExportedImageResult(pageIdx, outPath, rendered.Width, rendered.Height, encoded.Length));
            progress?.Invoke((double)(idx + 1) / indices.Count);
        }

        return results;
    }

    public static IReadOnlyList<ExtractedPageText> ExtractText(
        string filePath,
        IReadOnlyList<int>? pageIndices = null,
        string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var bytes = File.ReadAllBytes(filePath);
        var opt = string.IsNullOrEmpty(password)
            ? new PdfPigParsingOptions()
            : new PdfPigParsingOptions { Password = password };
        using var doc = PdfPigDocument.Open(bytes, opt);
        var total = doc.NumberOfPages;
        var indices = (pageIndices ?? Enumerable.Range(0, total).ToList())
            .Where(i => i >= 0 && i < total)
            .ToList();

        var results = new List<ExtractedPageText>(indices.Count);
        foreach (var i in indices)
        {
            var page = doc.GetPage(i + 1);
            var text = ExtractOrderedPageText(page);
            results.Add(new ExtractedPageText(i, text));
        }
        return results;
    }

    public static string ExtractOrderedPageText(Page page)
    {
        var words = page.GetWords().ToList();
        if (words.Count == 0)
        {
            return page.Text ?? string.Empty;
        }

        // 按视觉行聚类（从上到下、从左到右），避免原生 page.Text 缺少空格或换行
        var lines = new List<List<Word>>();
        foreach (var w in words.OrderByDescending(w => w.BoundingBox.Bottom).ThenBy(w => w.BoundingBox.Left))
        {
            var placed = false;
            var tol = Math.Max(3.0, w.BoundingBox.Height * 0.55);
            foreach (var line in lines)
            {
                var refY = line[0].BoundingBox.Bottom;
                if (Math.Abs(w.BoundingBox.Bottom - refY) <= tol)
                {
                    line.Add(w);
                    placed = true;
                    break;
                }
            }
            if (!placed)
            {
                lines.Add([w]);
            }
        }

        var orderedLines = lines
            .OrderByDescending(l => l.Average(w => w.BoundingBox.Bottom))
            .Select(l => string.Join(" ", l.OrderBy(w => w.BoundingBox.Left).Select(w => w.Text)));
        return string.Join(Environment.NewLine, orderedLines);
    }

    public static IReadOnlyList<SearchHit> SearchText(string filePath, string query, string? password = null)
    {
        var hits = new List<SearchHit>();
        if (string.IsNullOrWhiteSpace(query) || !File.Exists(filePath))
        {
            return hits;
        }

        var bytes = File.ReadAllBytes(filePath);
        var opt = string.IsNullOrEmpty(password)
            ? new PdfPigParsingOptions()
            : new PdfPigParsingOptions { Password = password };
        using var doc = PdfPigDocument.Open(bytes, opt);

        var needle = query.Trim();
        for (var p = 1; p <= doc.NumberOfPages; p++)
        {
            var page = doc.GetPage(p);
            var pageText = page.Text ?? string.Empty;
            if (pageText.Length == 0) continue;

            var words = page.GetWords().ToList();
            var idx = 0;
            var occ = 0;
            while (idx < pageText.Length)
            {
                var found = pageText.IndexOf(needle, idx, StringComparison.OrdinalIgnoreCase);
                if (found < 0) break;

                var snipStart = Math.Max(0, found - 20);
                var snipEnd = Math.Min(pageText.Length, found + needle.Length + 24);
                var snippet = pageText[snipStart..snipEnd].Replace('\r', ' ').Replace('\n', ' ').Trim();
                if (snipStart > 0) snippet = "…" + snippet;
                if (snipEnd < pageText.Length) snippet += "…";

                var rects = FindWordRects(words, needle, occ, page.Height);
                hits.Add(new SearchHit(
                    PageIndex: p - 1,
                    CharacterOffset: found,
                    Length: needle.Length,
                    MatchedText: pageText.Substring(found, needle.Length),
                    Snippet: snippet,
                    Bounds: rects,
                    OccurrenceIndex: occ));
                occ++;
                idx = found + Math.Max(1, needle.Length);
            }
        }

        return hits;
    }

    private static IReadOnlyList<PdfRectPt> FindWordRects(List<Word> words, string needle, int occurrence, double pageHeight)
    {
        var matching = new List<PdfRectPt>();
        var matchedCount = 0;
        var tokens = needle.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var firstToken = tokens.Length > 0 ? tokens[0] : needle;

        for (var i = 0; i < words.Count; i++)
        {
            if (words[i].Text.Contains(firstToken, StringComparison.OrdinalIgnoreCase))
            {
                if (matchedCount == occurrence)
                {
                    var bb = words[i].BoundingBox;
                    // 转为左上角原点坐标（WPF Overlay 直接按页宽高比例绘制）
                    matching.Add(new PdfRectPt(bb.Left, pageHeight - bb.Top, bb.Width, bb.Height));
                    for (var t = 1; t < tokens.Length && i + t < words.Count; t++)
                    {
                        var nb = words[i + t].BoundingBox;
                        matching.Add(new PdfRectPt(nb.Left, pageHeight - nb.Top, nb.Width, nb.Height));
                    }
                    break;
                }
                matchedCount++;
            }
        }
        return matching;
    }

    private static string? NullIfEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
}
