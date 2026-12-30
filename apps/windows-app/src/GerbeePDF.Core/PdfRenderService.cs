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

    // 防止超大页面或超高 DPI 触发 32 位整型溢出或单页位图耗尽内存
    internal const int MaxRenderPixelDimension = 16384;
    private const long MaxRenderBufferBytes = 512L * 1024 * 1024;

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

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetShortPathNameW(string lpszLongPath, System.Text.StringBuilder lpszShortPath, uint cchBuffer);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateHardLinkW(string lpFileName, string lpExistingFileName, IntPtr lpSecurityAttributes);

        private static string TryGetAsciiPath(string path)
        {
            if (path.All(c => c <= 127)) return path;
            try
            {
                var sb = new System.Text.StringBuilder(1024);
                var len = GetShortPathNameW(path, sb, (uint)sb.Capacity);
                if (len > 0 && len < sb.Capacity)
                {
                    var shortPath = sb.ToString();
                    if (shortPath.All(c => c <= 127)) return shortPath;
                }
            }
            catch { }
            return path;
        }

        /// <summary>优先通过 FPDF_LoadDocument 流式直读磁盘（支持多 GB 视频 PDF，零内存峰值）；失败且 <=1.5GB 时回退内存加载。</summary>
        public static PdfiumDocumentHandle OpenFile(string filePath, string? password)
        {
            EnsureInitialized();
            lock (PdfiumSync)
            {
                var candidate = TryGetAsciiPath(filePath);
                if (candidate.All(c => c <= 127))
                {
                    var doc = fpdfview.FPDF_LoadDocument(candidate, password);
                    if (doc is not null)
                    {
                        return new PdfiumDocumentHandle(IntPtr.Zero, doc);
                    }
                    var err = fpdfview.FPDF_GetLastError();
                    if (err == FpdfErrPassword)
                    {
                        if (string.IsNullOrEmpty(password)) throw new PdfPasswordRequiredException();
                        throw new PdfWrongPasswordException();
                    }
                }
                var fi = new FileInfo(filePath);
                if (!fi.Exists) throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
                if (fi.Length > 1536L * 1024L * 1024L)
                {
                    // 为含中文路径的超大 PDF (>1.5GB) 优先在同盘创建 ASCII 硬链接（免管理员权限，瞬时完成）
                    var rootDir = Path.GetPathRoot(filePath) ?? @"C:\";
                    var linkDir = Path.Combine(rootDir, "GerbeePDF-tmp-view");
                    try
                    {
                        Directory.CreateDirectory(linkDir);
                        var linkPath = Path.Combine(linkDir, $"v-{Guid.NewGuid():N}.pdf");
                        var linked = CreateHardLinkW(linkPath, filePath, IntPtr.Zero);
                        if (!linked)
                        {
                            File.CreateSymbolicLink(linkPath, filePath);
                        }
                        var docLink = fpdfview.FPDF_LoadDocument(linkPath, password);
                        if (docLink is not null)
                        {
                            return new PdfiumDocumentHandle(IntPtr.Zero, docLink, linkPath);
                        }
                        try { File.Delete(linkPath); } catch { }
                    }
                    catch { }
                    throw new PdfEngineException("无法直接流式打开含非 ASCII 路径的超大 PDF（超过 1.5 GB），请将文件移至纯英文路径后重试。");
                }
                var bytes = File.ReadAllBytes(filePath);
                return OpenLocked(bytes, password);
            }
        }

        private string? _tempLinkToDelete;

        private PdfiumDocumentHandle(IntPtr memory, FpdfDocumentT document, string? tempLinkToDelete = null)
        {
            _memory = memory;
            Document = document;
            _tempLinkToDelete = tempLinkToDelete;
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
                if (_tempLinkToDelete is not null)
                {
                    try { File.Delete(_tempLinkToDelete); } catch { }
                    _tempLinkToDelete = null;
                }
            }
        }
    }

    /// <summary>
    /// 在已打开的 PDFium 文档句柄上渲染单页（调用方负责持有句柄与线程同步，不重复打开文档）。
    /// 返回 BGRx/BGRA 像素缓冲区；非透明模式下默认无需逐像素覆写 Alpha（ensureOpaqueAlpha=true 时补齐 255）。
    /// </summary>
    internal static RenderedBitmapData RenderPageOnDocument(
        FpdfDocumentT doc,
        int pageIndex,
        double dpi,
        bool grayscale = false,
        bool renderAnnotations = true,
        int? maxPixelDimension = null,
        bool transparentBackground = false,
        bool ensureOpaqueAlpha = false)
    {
        // PDFiumCore 原生库未开启多进程内并发锁，所有 PDFium 调用必须串行化，否则并行 LoadPage 会导致内存损坏。
        lock (PdfiumSync)
        {
            return RenderPageOnDocumentLocked(
                doc, pageIndex, dpi, grayscale, renderAnnotations,
                maxPixelDimension, transparentBackground, ensureOpaqueAlpha);
        }
    }

    private static RenderedBitmapData RenderPageOnDocumentLocked(
        FpdfDocumentT doc,
        int pageIndex,
        double dpi,
        bool grayscale,
        bool renderAnnotations,
        int? maxPixelDimension = null,
        bool transparentBackground = false,
        bool ensureOpaqueAlpha = false)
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

            var rawW = Math.Max(1.0, Math.Round(wPt * scale));
            var rawH = Math.Max(1.0, Math.Round(hPt * scale));
            var capDim = maxPixelDimension.HasValue && maxPixelDimension.Value > 0
                ? Math.Min(maxPixelDimension.Value, MaxRenderPixelDimension)
                : MaxRenderPixelDimension;
            var maxSide = Math.Max(rawW, rawH);
            if (maxSide > capDim)
            {
                var ratio = capDim / maxSide;
                rawW = Math.Max(1.0, Math.Round(rawW * ratio));
                rawH = Math.Max(1.0, Math.Round(rawH * ratio));
            }

            // 二次像素总量上限保护（避免超大正方形触发 int 溢出或 OOM）
            var estBytes = rawW * rawH * 4.0;
            if (estBytes > MaxRenderBufferBytes)
            {
                var ratio = Math.Sqrt(MaxRenderBufferBytes / estBytes);
                rawW = Math.Max(1.0, Math.Floor(rawW * ratio));
                rawH = Math.Max(1.0, Math.Floor(rawH * ratio));
            }

            var pxW = Math.Max(1, (int)rawW);
            var pxH = Math.Max(1, (int)rawH);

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

                var stride = fpdfview.FPDFBitmapGetStride(bmp);
                long totalBytesLong;
                try
                {
                    totalBytesLong = checked((long)stride * pxH);
                }
                catch (OverflowException ex)
                {
                    throw new PdfEngineException("渲染位图尺寸超出安全范围。", ex);
                }
                if (stride <= 0 || totalBytesLong <= 0 || totalBytesLong > int.MaxValue || totalBytesLong > MaxRenderBufferBytes)
                {
                    throw new PdfEngineException($"渲染位图缓冲区大小异常（{pxW}x{pxH}, stride={stride}）。");
                }

                var totalBytes = (int)totalBytesLong;
                var buffer = new byte[totalBytes];
                Marshal.Copy(fpdfview.FPDFBitmapGetBuffer(bmp), buffer, 0, totalBytes);

                if (ensureOpaqueAlpha && !transparentBackground)
                {
                    // 确保非透明模式下 Alpha 通道为 255，方便 WIC/WPF 直接处理（尤其是 PNG 导出）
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
    }

    public static (bool IsEncrypted, bool NeedsPassword) CheckEncryptionStatus(string filePath)
    {
        if (!File.Exists(filePath))
        {
            return (false, false);
        }

        // 先用流式 PdfIncrementalUpdater 快速检测 /Encrypt（零内存峰值，兼容任意中文路径与多 GB 文件）
        bool? updaterSawEncrypt = null;
        try
        {
            using var up = new PdfIncrementalUpdater(filePath);
            updaterSawEncrypt = false;
        }
        catch (InvalidDataException ex) when (ex.Message.Contains("已加密", StringComparison.Ordinal))
        {
            updaterSawEncrypt = true;
        }
        catch
        {
            updaterSawEncrypt = null;
        }

        if (updaterSawEncrypt == false) return (false, false);

        // 若已加密或快速扫描不确定，则经由 PDFium 流式打开判定是否需要密码
        try
        {
            using var handle = PdfiumDocumentHandle.OpenFile(filePath, null);
            var secRev = fpdfview.FPDF_GetSecurityHandlerRevision(handle.Document);
            return (secRev >= 0 || updaterSawEncrypt == true, false);
        }
        catch (PdfPasswordRequiredException)
        {
            return (true, true);
        }
        catch (PdfWrongPasswordException)
        {
            return (true, true);
        }
        catch
        {
            return (updaterSawEncrypt == true, false);
        }
    }

    public static int GetPageCount(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        EnsureInitialized();
        lock (PdfiumSync)
        {
            using var handle = PdfiumDocumentHandle.OpenFile(filePath, password);
            return fpdfview.FPDF_GetPageCount(handle.Document);
        }
    }

    public static int GetPageCount(byte[] pdfBytes, string? password = null)
        => WithPdfiumDocument(pdfBytes, password, fpdfview.FPDF_GetPageCount);

    public static PageDimensionInfo GetPageDimensions(string filePath, int pageIndex, string? password = null)
    {
        EnsureInitialized();
        lock (PdfiumSync)
        {
            using var handle = PdfiumDocumentHandle.OpenFile(filePath, password);
            var count = fpdfview.FPDF_GetPageCount(handle.Document);
            if (pageIndex < 0 || pageIndex >= count) throw new ArgumentOutOfRangeException(nameof(pageIndex));
            var page = fpdfview.FPDF_LoadPage(handle.Document, pageIndex)
                ?? throw new PdfEngineException($"无法加载第 {pageIndex + 1} 页。");
            try
            {
                return new PageDimensionInfo(fpdfview.FPDF_GetPageWidth(page), fpdfview.FPDF_GetPageHeight(page));
            }
            finally
            {
                fpdfview.FPDF_ClosePage(page);
            }
        }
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
        EnsureInitialized();
        lock (PdfiumSync)
        {
            using var handle = PdfiumDocumentHandle.OpenFile(filePath, password);
            var count = fpdfview.FPDF_GetPageCount(handle.Document);
            var list = new List<PageDimensionInfo>(count);
            for (var i = 0; i < count; i++)
            {
                var page = fpdfview.FPDF_LoadPage(handle.Document, i);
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
        }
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
        EnsureInitialized();
        lock (PdfiumSync)
        {
            using var handle = PdfiumDocumentHandle.OpenFile(filePath, password);
            return RenderPageOnDocumentLocked(
                handle.Document,
                pageIndex,
                dpi,
                grayscale,
                renderAnnotations,
                maxPixelDimension,
                transparentBackground,
                ensureOpaqueAlpha: !transparentBackground);
        }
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
            RenderPageOnDocumentLocked(
                doc,
                pageIndex,
                dpi,
                grayscale,
                renderAnnotations,
                maxPixelDimension,
                transparentBackground,
                ensureOpaqueAlpha: !transparentBackground));
    }

    /// <summary>按文件路径流式顺序渲染所有页（支持任意 GB 级视频 PDF，零整文件内存拷贝）。</summary>
    public static void RenderPagesSequentiallyFromFile(
        string filePath,
        int pageCount,
        double dpi,
        int? maxPixelDimension,
        string? password,
        bool renderAnnotations,
        Action<int, BitmapSource> onPageRendered,
        CancellationToken ct = default)
    {
        using var handle = PdfiumDocumentHandle.OpenFile(filePath, password);
        for (int p = 0; p < pageCount; p++)
        {
            if (ct.IsCancellationRequested) return;
            RenderedBitmapData data;
            try
            {
                data = RenderPageOnDocument(
                    handle.Document,
                    p,
                    dpi,
                    grayscale: false,
                    renderAnnotations: renderAnnotations,
                    maxPixelDimension: maxPixelDimension,
                    transparentBackground: false,
                    ensureOpaqueAlpha: true);
            }
            catch (OperationCanceledException) { return; }
            catch { continue; }
            if (ct.IsCancellationRequested) return;
            var bmp = ToFrozenBitmapSource(data, 96.0);
            onPageRendered(p, bmp);
        }
    }

    /// <summary>
    /// 使用单个 PDFium 文档句柄顺序渲染所有页（消除逐页重复 FPDF_LoadMemDocument 的 O(N²) 开销），
    /// 且逐页加锁渲染并在每页间隙释放 PdfiumSync，避免阻塞其他页面渲染。
    /// </summary>
    public static void RenderPagesSequentially(
        byte[] pdfBytes,
        int pageCount,
        double dpi,
        int? maxPixelDimension,
        string? password,
        bool renderAnnotations,
        Action<int, BitmapSource> onPageRendered,
        CancellationToken ct = default)
    {
        using var handle = PdfiumDocumentHandle.Open(pdfBytes, password);
        for (int p = 0; p < pageCount; p++)
        {
            if (ct.IsCancellationRequested) return;
            RenderedBitmapData data;
            try
            {
                data = RenderPageOnDocument(
                    handle.Document,
                    p,
                    dpi,
                    grayscale: false,
                    renderAnnotations: renderAnnotations,
                    maxPixelDimension: maxPixelDimension,
                    transparentBackground: false,
                    ensureOpaqueAlpha: true);
            }
            catch (OperationCanceledException) { return; }
            catch { continue; }
            if (ct.IsCancellationRequested) return;
            var bmp = ToFrozenBitmapSource(data, 96.0);
            onPageRendered(p, bmp);
        }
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
        using var handle = PdfiumDocumentHandle.Open(pdfBytes, password);
        int total;
        lock (PdfiumSync)
        {
            total = fpdfview.FPDF_GetPageCount(handle.Document);
        }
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
        var transparent = options.TransparentBackground && options.Format == ExportImageFormat.Png;
        var ensureOpaque = !transparent && options.Format == ExportImageFormat.Png;

        var results = new List<ExportedImageResult>(indices.Count);
        for (var idx = 0; idx < indices.Count; idx++)
        {
            var pageIdx = indices[idx];
            var rendered = RenderPageOnDocument(
                handle.Document,
                pageIdx,
                dpi: options.Dpi,
                grayscale: options.Grayscale,
                renderAnnotations: true,
                maxPixelDimension: null,
                transparentBackground: transparent,
                ensureOpaqueAlpha: ensureOpaque);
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

    /// <summary>
    /// 在单次 PDFium 文档句柄内提取全部页面的可见词及其显示坐标（已由 FPDF_PageToDevice 自动应用 CropBox 与 /Rotate），
    /// 供栅格化压缩保留隐藏可搜索文本层使用（O(N) 单次开文档，严格在 PdfiumSync 锁内执行）。
    /// </summary>
    internal static List<PdfDocumentOperations.InvisibleTextWord>[] ExtractInvisibleTextWordsForCompression(
        byte[] pdfBytes,
        string? password,
        IReadOnlyList<PageDimensionInfo> dims)
    {
        return WithPdfiumDocument(pdfBytes, password, doc =>
        {
            const int normSize = 100000;
            var count = Math.Min(fpdfview.FPDF_GetPageCount(doc), dims.Count);
            var result = new List<PdfDocumentOperations.InvisibleTextWord>[count];

            static (double U, double V) PageToNorm(FpdfPageT page, double x, double y)
            {
                int dx = 0, dy = 0;
                fpdfview.FPDF_PageToDevice(page, 0, 0, normSize, normSize, 0, x, y, ref dx, ref dy);
                return (dx / (double)normSize, dy / (double)normSize);
            }

            for (var p = 0; p < count; p++)
            {
                var words = new List<PdfDocumentOperations.InvisibleTextWord>();
                result[p] = words;

                var page = fpdfview.FPDF_LoadPage(doc, p);
                if (page is null) continue;
                try
                {
                    var tp = fpdf_text.FPDFTextLoadPage(page);
                    if (tp is null) continue;
                    try
                    {
                        var charCount = fpdf_text.FPDFTextCountChars(tp);
                        if (charCount <= 0) continue;

                        var pageW = Math.Max(36.0, dims[p].WidthPt);
                        var pageH = Math.Max(36.0, dims[p].HeightPt);

                        var sb = new System.Text.StringBuilder();
                        double minU = double.MaxValue, minV = double.MaxValue;
                        double maxU = double.MinValue, maxV = double.MinValue;
                        bool hasBox = false;

                        void FlushWord()
                        {
                            if (sb.Length > 0 && hasBox)
                            {
                                var text = sb.ToString().Trim();
                                if (text.Length > 0 && maxU > 0 && minU < 1 && maxV > 0 && minV < 1)
                                {
                                    var dispLeft = Math.Clamp(minU, 0, 1) * pageW;
                                    var dispTop = Math.Clamp(minV, 0, 1) * pageH;
                                    var dispW = Math.Max(1.0, (Math.Clamp(maxU, 0, 1) - Math.Clamp(minU, 0, 1)) * pageW);
                                    var dispH = Math.Max(1.0, (Math.Clamp(maxV, 0, 1) - Math.Clamp(minV, 0, 1)) * pageH);
                                    var glyphSize = dispH > dispW * 2.5 ? dispW : dispH;
                                    var fs = Math.Clamp(glyphSize * 0.85, 4.0, 72.0);
                                    words.Add(new PdfDocumentOperations.InvisibleTextWord(text, dispLeft, dispTop, fs));
                                }
                            }
                            sb.Clear();
                            minU = double.MaxValue; minV = double.MaxValue;
                            maxU = double.MinValue; maxV = double.MinValue;
                            hasBox = false;
                        }

                        var i = 0;
                        while (i < charCount)
                        {
                            var code = fpdf_text.FPDFTextGetUnicode(tp, i);
                            var step = 1;
                            if (code == 0 || code == '\r' || code == '\n' || char.IsWhiteSpace((char)code))
                            {
                                FlushWord();
                                i++;
                                continue;
                            }

                            string chText;
                            if (code >= 0xD800 && code <= 0xDBFF && i + 1 < charCount)
                            {
                                var low = fpdf_text.FPDFTextGetUnicode(tp, i + 1);
                                if (low >= 0xDC00 && low <= 0xDFFF)
                                {
                                    chText = char.ConvertFromUtf32(char.ConvertToUtf32((char)code, (char)low));
                                    step = 2;
                                }
                                else { i++; continue; }
                            }
                            else if (code >= 0xDC00 && code <= 0xDFFF)
                            {
                                i++;
                                continue;
                            }
                            else
                            {
                                chText = ((char)code).ToString();
                            }

                            double l = 0, r = 0, b = 0, t = 0;
                            if (fpdf_text.FPDFTextGetCharBox(tp, i, ref l, ref r, ref b, ref t) != 0 && r > l && t > b)
                            {
                                double cMinU = double.MaxValue, cMinV = double.MaxValue;
                                double cMaxU = double.MinValue, cMaxV = double.MinValue;
                                void Acc(double cx, double cy)
                                {
                                    var (u, v) = PageToNorm(page, cx, cy);
                                    if (u < cMinU) cMinU = u;
                                    if (v < cMinV) cMinV = v;
                                    if (u > cMaxU) cMaxU = u;
                                    if (v > cMaxV) cMaxV = v;
                                }
                                Acc(l, b); Acc(l, t); Acc(r, b); Acc(r, t);

                                // 若相邻字符跳跃过大（跨行或跨列），切分新词
                                if (hasBox)
                                {
                                    var prevW = Math.Max(0.01, maxU - minU);
                                    var prevH = Math.Max(0.01, maxV - minV);
                                    var gapU = Math.Max(0, Math.Max(cMinU - maxU, minU - cMaxU));
                                    var gapV = Math.Max(0, Math.Max(cMinV - maxV, minV - cMaxV));
                                    if (gapU > Math.Max(0.08, prevW * 1.5) || gapV > Math.Max(0.05, prevH * 1.5))
                                    {
                                        FlushWord();
                                    }
                                }

                                if (cMinU < minU) minU = cMinU;
                                if (cMinV < minV) minV = cMinV;
                                if (cMaxU > maxU) maxU = cMaxU;
                                if (cMaxV > maxV) maxV = cMaxV;
                                hasBox = true;
                                sb.Append(chText);
                            }
                            i += step;
                        }
                        FlushWord();
                    }
                    finally
                    {
                        fpdf_text.FPDFTextClosePage(tp);
                    }
                }
                finally
                {
                    fpdfview.FPDF_ClosePage(page);
                }
            }
            return result;
        });
    }

    private static string? NullIfEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
}
