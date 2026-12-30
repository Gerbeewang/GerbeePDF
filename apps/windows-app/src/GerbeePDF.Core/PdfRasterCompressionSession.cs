// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.ExceptionServices;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

/// <summary>
/// Windows 栅格化压缩会话（性能优化核心）：
/// 1) 避免原实现「每渲染一页就 Marshal.Copy 整份 PDF + FPDF_LoadMemDocument + CloseDocument」的 O(N²) 开销——
///    每个并行 worker 只打开一次 PDFium 文档句柄，在其内部顺序/分片渲染分配给自己的页面；
/// 2) 缓存与 JPEG 质量无关的页面尺寸、隐藏文本层词条，以及当前 DPI 的渲染位图（有界缓存）；
/// 3) JPEG 编码按页并行（每线程独立 JpegBitmapEncoder），组装 PDF 在单线程用预编码 JPEG 流直接写入 DCTDecode；
/// 4) 文本层字体按字号缓存复用（避免每个单词重复构建 TrueType 字体对象）。
/// </summary>
internal sealed class PdfRasterCompressionSession : IDisposable
{
    private readonly byte[] _pdfBytes;
    private readonly string? _password;
    private readonly bool _keepTextLayer;
    private readonly int _workerCount;
    private readonly object _cacheLock = new();
    private readonly Dictionary<int, RenderedBitmapData[]> _levelCache = new();
    private readonly List<int> _levelOrder = new();
    private const long MaxCachedBitmapBytes = 512L * 1024 * 1024;

    public int PageCount { get; }
    public IReadOnlyList<PageDimensionInfo> Dimensions { get; }

    private readonly List<PdfDocumentOperations.InvisibleTextWord>[]? _textByPage;
    private bool _disposed;

    public PdfRasterCompressionSession(byte[] pdfBytes, string? password, bool keepTextLayer)
    {
        _pdfBytes = pdfBytes;
        _password = password;
        _keepTextLayer = keepTextLayer;
        _workerCount = Math.Max(1, Math.Min(Environment.ProcessorCount, 8));

        // 在调用线程先初始化 PDFium 与 WIC JPEG 编码器（避免工作线程首次初始化 COM/WIC 触发 SEHException）
        PdfRenderService.EnsureInitialized();
        WarmUpJpegEncoder();

        // 严格经 PdfRenderService.GetAllPageDimensions（内部持有 PdfiumSync 锁）读取全部页面尺寸
        var rawDims = PdfRenderService.GetAllPageDimensions(pdfBytes, password);
        PageCount = rawDims.Count;
        var dims = new List<PageDimensionInfo>(rawDims.Count);
        foreach (var d in rawDims)
        {
            dims.Add(new PageDimensionInfo(
                Math.Max(1.0, d.WidthPt),
                Math.Max(1.0, d.HeightPt)));
        }
        Dimensions = dims;

        if (keepTextLayer)
        {
            _textByPage = ExtractTextWords(pdfBytes, password, dims);
        }
    }

    private static List<PdfDocumentOperations.InvisibleTextWord>[] ExtractTextWords(
        byte[] pdfBytes, string? password, IReadOnlyList<PageDimensionInfo> dims)
    {
        try
        {
            return PdfRenderService.ExtractInvisibleTextWordsForCompression(pdfBytes, password, dims);
        }
        catch
        {
            return Array.Empty<List<PdfDocumentOperations.InvisibleTextWord>>();
        }
    }

    public long EstimatedBitmapBytes(double dpi)
    {
        double scale = dpi / 72.0;
        double total = 0;
        foreach (var d in Dimensions)
        {
            total += Math.Max(1, Math.Round(d.WidthPt * scale)) * Math.Max(1, Math.Round(d.HeightPt * scale)) * 4;
        }
        return (long)total;
    }

    public RenderedBitmapData[] GetRenderedLevel(double dpi, CancellationToken ct = default)
    {
        ThrowIfDisposed();
        // 超大数据集不缓存，避免高 DPI 位图撑爆内存（调用方应按需流式处理）
        if (EstimatedBitmapBytes(dpi) > MaxCachedBitmapBytes)
        {
            return RenderParallel(dpi, ct);
        }
        var key = (int)Math.Round(dpi * 100);
        lock (_cacheLock)
        {
            if (_levelCache.TryGetValue(key, out var cached)) return cached;
        }

        var rendered = RenderParallel(dpi, ct);
        long bytes = 0;
        foreach (var r in rendered) bytes += (long)r.BgraPixels.Length;

        lock (_cacheLock)
        {
            if (bytes <= MaxCachedBitmapBytes)
            {
                if (!_levelCache.TryGetValue(key, out var existing))
                {
                    _levelCache[key] = rendered;
                    _levelOrder.Add(key);
                    existing = rendered;
                }
                while (_levelOrder.Count > 3)
                {
                    var evict = _levelOrder[0];
                    _levelOrder.RemoveAt(0);
                    if (evict != key) _levelCache.Remove(evict);
                }
                return existing;
            }
        }
        return rendered;
    }

    private RenderedBitmapData[] RenderParallel(double dpi, CancellationToken ct)
    {
        // PDFium 原生库在单进程内不能并发访问（并发 LoadPage 会内存损坏），因此 PDFium 渲染走单句柄串行循环，
        // 但完全省去「每页重开文档 + 重新拷贝 PDF 字节」的巨大开销（原为 O(N²) 拷贝）。
        var n = PageCount;
        var output = new RenderedBitmapData[n];
        using var handle = PdfRenderService.PdfiumDocumentHandle.Open(_pdfBytes, _password);
        for (var i = 0; i < n; i++)
        {
            ct.ThrowIfCancellationRequested();
            output[i] = PdfRenderService.RenderPageOnDocument(handle.Document, i, dpi);
        }
        return output;
    }

    /// <summary>
    /// 流式流水线压缩：单句柄串行渲染 PDFium 页面（写入有界通道，背压控制最多积压 workers*2 张位图），
    /// 多线程并行消费做 JPEG 编码。内存峰值低、CPU 重叠充分，适合单档位压缩。
    /// </summary>
    public byte[][] RenderAndEncodeStream(double dpi, double jpegQuality, CancellationToken ct = default, Action<double>? progress = null)
    {
        ThrowIfDisposed();
        var n = PageCount;
        var output = new byte[n][];
        if (n == 0) return output;
        var qLevel = Math.Clamp((int)Math.Round(jpegQuality * 100), 5, 100);
        var workers = Math.Max(1, Math.Min(_workerCount, n));

        var channel = System.Threading.Channels.Channel.CreateBounded<(int Index, RenderedBitmapData Bitmap)>(
            new System.Threading.Channels.BoundedChannelOptions(workers * 2)
            {
                SingleReader = false,
                SingleWriter = true,
                FullMode = System.Threading.Channels.BoundedChannelFullMode.Wait
            });

        using var pipelineCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var pipelineToken = pipelineCts.Token;

        var consumers = Enumerable.Range(0, workers).Select(_ => Task.Run(async () =>
        {
            try
            {
                while (await channel.Reader.WaitToReadAsync(pipelineToken).ConfigureAwait(false))
                {
                    while (channel.Reader.TryRead(out var item))
                    {
                        pipelineToken.ThrowIfCancellationRequested();
                        output[item.Index] = EncodeJpegSingle(item.Bitmap, qLevel);
                    }
                }
            }
            catch
            {
                try { pipelineCts.Cancel(); } catch { }
                throw;
            }
        }, CancellationToken.None)).ToArray();

        Exception? producerError = null;
        try
        {
            using var renderHandle = PdfRenderService.PdfiumDocumentHandle.Open(_pdfBytes, _password);
            for (var i = 0; i < n; i++)
            {
                pipelineToken.ThrowIfCancellationRequested();
                var bmp = PdfRenderService.RenderPageOnDocument(renderHandle.Document, i, dpi);
                channel.Writer.WriteAsync((i, bmp), pipelineToken).AsTask().GetAwaiter().GetResult();
                progress?.Invoke(0.7 * (i + 1) / n);
            }
            channel.Writer.Complete();
        }
        catch (Exception ex)
        {
            producerError = ex;
            try { pipelineCts.Cancel(); } catch { }
            channel.Writer.TryComplete(ex);
        }

        var allConsumers = Task.WhenAll(consumers);
        try
        {
            allConsumers.GetAwaiter().GetResult();
        }
        catch
        {
            var nonCancelConsumer = allConsumers.Exception?.Flatten().InnerExceptions
                .FirstOrDefault(e => e is not OperationCanceledException);
            if (nonCancelConsumer is not null)
            {
                ExceptionDispatchInfo.Capture(nonCancelConsumer).Throw();
            }
            if (producerError is not null && producerError is not OperationCanceledException)
            {
                ExceptionDispatchInfo.Capture(producerError).Throw();
            }
            if (ct.IsCancellationRequested)
            {
                ct.ThrowIfCancellationRequested();
            }
            throw;
        }

        if (producerError is not null)
        {
            ExceptionDispatchInfo.Capture(producerError).Throw();
        }

        progress?.Invoke(0.92);
        return output;
    }

    public byte[][] EncodeJpegs(RenderedBitmapData[] level, double jpegQuality, CancellationToken ct = default)
    {
        var n = level.Length;
        var output = new byte[n][];
        var qLevel = Math.Clamp((int)Math.Round(jpegQuality * 100), 5, 100);
        Parallel.For(0, n, new ParallelOptions { MaxDegreeOfParallelism = _workerCount, CancellationToken = ct }, i =>
        {
            output[i] = EncodeJpegSingle(level[i], qLevel);
        });
        return output;
    }

    private static bool _jpegWarmedUp;
    private static readonly object JpegWarmupLock = new();

    private static void WarmUpJpegEncoder()
    {
        lock (JpegWarmupLock)
        {
            if (_jpegWarmedUp) return;
            var bs = System.Windows.Media.Imaging.BitmapSource.Create(
                2, 2, 96.0, 96.0, System.Windows.Media.PixelFormats.Bgra32, null, new byte[16], 8);
            bs.Freeze();
            var enc = new JpegBitmapEncoder { QualityLevel = 75 };
            enc.Frames.Add(BitmapFrame.Create(bs));
            using var ms = new MemoryStream();
            enc.Save(ms);
            _jpegWarmedUp = true;
        }
    }

    private static byte[] EncodeJpegSingle(RenderedBitmapData data, int qualityLevel)
    {
        // 不经过 ToFrozenBitmapSource 的额外 WPF 元素分配；直接以像素缓冲构建冻结 BitmapSource 后编码。
        var bs = System.Windows.Media.Imaging.BitmapSource.Create(
            data.Width, data.Height, 96.0, 96.0,
            System.Windows.Media.PixelFormats.Bgra32, null,
            data.BgraPixels, data.Stride);
        bs.Freeze();
        var encoder = new JpegBitmapEncoder { QualityLevel = qualityLevel };
        encoder.Frames.Add(BitmapFrame.Create(bs));
        using var ms = new MemoryStream(capacity: Math.Max(65536, data.Width * data.Height / 4));
        encoder.Save(ms);
        return ms.ToArray();
    }

    /// <summary>将已编码的 JPEG 组装为 PDF 字节（内存）。</summary>
    public byte[] BuildPdfBytes(IReadOnlyList<byte[]> jpegs, CancellationToken ct = default)
    {
        using var ms = new MemoryStream();
        WritePdf(jpegs, ms, ct);
        return ms.ToArray();
    }

    public void WritePdfFile(IReadOnlyList<byte[]> jpegs, string outputPath, CancellationToken ct = default)
    {
        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var temp = Path.Combine(
            string.IsNullOrEmpty(dir) ? Path.GetTempPath() : dir,
            $".gerbee-tmp-{Guid.NewGuid():N}.pdf");
        try
        {
            using (var fs = new FileStream(temp, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                WritePdf(jpegs, fs, ct);
            }
            File.Move(temp, outputPath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temp))
            {
                try { File.Delete(temp); } catch { }
            }
        }
    }

    private void WritePdf(IReadOnlyList<byte[]> jpegs, Stream destination, CancellationToken ct)
    {
        ThrowIfDisposed();
        if (jpegs.Count != PageCount || PageCount == 0)
        {
            throw new PdfEngineException("JPEG 页数与文档页数不一致。");
        }

        WindowsCjkFontResolver.EnsureRegistered();
        using var outDoc = new PdfDocument();
        outDoc.Options.FlateEncodeMode = PdfFlateEncodeMode.BestCompression;
        outDoc.Options.CompressContentStreams = true;

        var fontCache = new Dictionary<int, XFont>();
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        XSolidBrush? textBrush = null;

        for (var i = 0; i < PageCount; i++)
        {
            ct.ThrowIfCancellationRequested();
            var dim = Dimensions[i];
            var page = outDoc.AddPage();
            page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
            page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));

            using var imgStream = new MemoryStream(jpegs[i], writable: false);
            using var gfx = XGraphics.FromPdfPage(page);
            using var ximg = XImage.FromStream(imgStream);
            gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);

            if (_keepTextLayer && _textByPage is not null && i < _textByPage.Length)
            {
                var words = _textByPage[i];
                if (words.Count > 0)
                {
                    textBrush ??= new XSolidBrush(XColor.FromArgb(1, 255, 255, 255));
                    var pageH = page.Height.Point;
                    foreach (var w in words)
                    {
                        var key = (int)Math.Round(w.FontSize * 2);
                        if (!fontCache.TryGetValue(key, out var font))
                        {
                            font = new XFont(WindowsCjkFontResolver.SansFamily, key / 2.0, XFontStyleEx.Regular, fontOpt);
                            fontCache[key] = font;
                        }
                        var x = Math.Clamp(w.DispLeft, 0, page.Width.Point);
                        var yTop = Math.Clamp(w.DispTop, 0, pageH);
                        gfx.DrawString(w.Text, font, textBrush, new XPoint(x, yTop + w.FontSize * 0.85));
                    }
                }
            }
        }

        outDoc.Save(destination);
    }

    private void ThrowIfDisposed()
    {
        if (_disposed) throw new ObjectDisposedException(nameof(PdfRasterCompressionSession));
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        lock (_cacheLock)
        {
            _levelCache.Clear();
            _levelOrder.Clear();
        }
    }
}
