// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using GerbeePDF.Core;
using GerbeePDF.Core.TextSelection;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace GerbeePDF.Ocr;

public sealed record OcrOptions(
    IReadOnlyList<string>? Languages = null,
    double Dpi = 200,
    bool CorrectOrientation = true,
    bool RemoveBackground = false);

public sealed record OcrWordBox(
    string Text,
    double X,
    double Y,
    double Width,
    double Height);

public sealed record OcrPageResult(
    int PageIndex,
    string Text,
    IReadOnlyList<OcrWordBox> Words,
    string UsedLanguage,
    int RotationAppliedDegrees);

/// <summary>
/// Windows 原生离线 OCR 引擎（基于 Windows.Media.Ocr）：
/// 支持文字提取、自动纠偏（0/90/180/270°）、去背景增强、生成带不可见可搜索文本层的双层 PDF。
/// 全程 100% 本地离线运行，零第三方模型依赖。
/// </summary>
public static class WindowsOcrService
{
    public static OcrEngine CreateEngine(IReadOnlyList<string>? preferredLanguages)
    {
        var available = OcrEngine.AvailableRecognizerLanguages;
        if (available is null || available.Count == 0)
        {
            throw new PdfEngineException(
                "当前 Windows 系统未安装离线 OCR 语言包。请打开「Windows 设置 → 时间和语言 → 语言和区域」，添加中文或英文语言包后重试。");
        }

        if (preferredLanguages is { Count: > 0 })
        {
            foreach (var raw in preferredLanguages)
            {
                var tag = raw.Trim();
                if (string.IsNullOrEmpty(tag)) continue;

                // 兼容 macOS 习惯写法 zh-Hans -> zh-Hans-CN / zh-CN
                var candidates = tag.Equals("zh-Hans", StringComparison.OrdinalIgnoreCase)
                    ? new[] { "zh-Hans-CN", "zh-CN", "zh-Hans" }
                    : new[] { tag };

                foreach (var c in candidates)
                {
                    var match = available.FirstOrDefault(l =>
                        l.LanguageTag.Equals(c, StringComparison.OrdinalIgnoreCase)
                        || l.LanguageTag.StartsWith(c + "-", StringComparison.OrdinalIgnoreCase));
                    if (match is not null)
                    {
                        var engine = OcrEngine.TryCreateFromLanguage(match);
                        if (engine is not null) return engine;
                    }
                }
            }
        }

        return OcrEngine.TryCreateFromUserProfileLanguages()
            ?? OcrEngine.TryCreateFromLanguage(available[0])
            ?? throw new PdfEngineException("无法初始化 Windows.Media.Ocr 引擎。");
    }

    public static async Task<IReadOnlyList<OcrPageResult>> RecognizeAsync(
        string pdfPath,
        IReadOnlyList<int>? pageIndices = null,
        OcrOptions? options = null,
        string? password = null,
        Action<double>? progress = null)
    {
        options ??= new OcrOptions();
        var engine = CreateEngine(options.Languages);
        var pdfBytes = File.ReadAllBytes(pdfPath);
        var total = PdfRenderService.GetPageCount(pdfPath, password);
        var indices = (pageIndices ?? Enumerable.Range(0, total).ToList())
            .Where(i => i >= 0 && i < total)
            .ToList();
        if (indices.Count == 0)
        {
            throw new PdfEngineException("未选择有效的 OCR 页面。");
        }

        var results = new List<OcrPageResult>(indices.Count);
        for (var i = 0; i < indices.Count; i++)
        {
            var pIdx = indices[i];
            var rendered = PdfRenderService.RenderPageToBgra(pdfBytes, pIdx, Math.Clamp(options.Dpi, 72, 400), false, false, null, password);
            var (pageRes, _) = await RecognizeBitmapAsync(engine, rendered, pIdx, options);
            results.Add(pageRes);
            progress?.Invoke((double)(i + 1) / indices.Count);
        }

        return results;
    }

    public static IReadOnlyList<OcrPageResult> Recognize(
        string pdfPath,
        IReadOnlyList<int>? pageIndices = null,
        OcrOptions? options = null,
        string? password = null,
        Action<double>? progress = null) =>
        RecognizeAsync(pdfPath, pageIndices, options, password, progress).GetAwaiter().GetResult();

    public static async Task MakeSearchablePdfAsync(
        string pdfPath,
        string outputPath,
        IReadOnlyList<int>? pageIndices = null,
        OcrOptions? options = null,
        string? password = null,
        Action<double>? progress = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        options ??= new OcrOptions();
        var engine = CreateEngine(options.Languages);
        var pdfBytes = File.ReadAllBytes(pdfPath);
        var total = PdfRenderService.GetPageCount(pdfPath, password);
        if (total <= 0) throw new PdfEngineException("文档没有任何页面。");

        var targets = (pageIndices ?? Enumerable.Range(0, total).ToList())
            .Where(i => i >= 0 && i < total)
            .ToHashSet();

        using var outDoc = new PdfDocument();
        outDoc.Options.FlateEncodeMode = PdfFlateEncodeMode.BestCompression;
        outDoc.Options.CompressContentStreams = true;
        var streams = new List<MemoryStream>();
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var invisibleBrush = new XSolidBrush(XColor.FromArgb(1, 255, 255, 255));

        try
        {
            for (var pIdx = 0; pIdx < total; pIdx++)
            {
                var dim = PdfRenderService.GetPageDimensions(pdfBytes, pIdx, password);
                var rendered = PdfRenderService.RenderPageToBgra(pdfBytes, pIdx, Math.Clamp(options.Dpi, 72, 400), false, false, null, password);
                OcrPageResult? ocrResult = null;
                var displayBitmap = rendered;

                if (targets.Contains(pIdx))
                {
                    (ocrResult, displayBitmap) = await RecognizeBitmapAsync(engine, rendered, pIdx, options);
                }

                var jpg = PdfRenderService.EncodeImageBytes(displayBitmap, ExportImageFormat.Jpeg, 0.88);
                var ms = new MemoryStream(jpg);
                streams.Add(ms);

                var swapped = ocrResult is not null && (ocrResult.RotationAppliedDegrees is 90 or 270);
                var pageW = Math.Max(36, swapped ? dim.HeightPt : dim.WidthPt);
                var pageH = Math.Max(36, swapped ? dim.WidthPt : dim.HeightPt);

                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(pageW);
                page.Height = XUnit.FromPoint(pageH);

                using var gfx = XGraphics.FromPdfPage(page);
                using var ximg = XImage.FromStream(ms);
                gfx.DrawImage(ximg, 0, 0, pageW, pageH);

                if (ocrResult is not null && ocrResult.Words.Count > 0)
                {
                    var scaleX = pageW / Math.Max(1.0, displayBitmap.Width);
                    var scaleY = pageH / Math.Max(1.0, displayBitmap.Height);
                    foreach (var w in ocrResult.Words)
                    {
                        if (string.IsNullOrWhiteSpace(w.Text)) continue;
                        var fontSize = Math.Clamp(w.Height * scaleY * 0.88, 4.0, 72.0);
                        var font = new XFont(WindowsCjkFontResolver.SansFamily, fontSize, XFontStyleEx.Regular, fontOpt);
                        var x = Math.Clamp(w.X * scaleX, 0, pageW);
                        var y = Math.Clamp(w.Y * scaleY + fontSize * 0.85, fontSize, pageH);
                        gfx.DrawString(w.Text, font, invisibleBrush, new XPoint(x, y));
                    }
                }

                progress?.Invoke((double)(pIdx + 1) / total);
            }

            var dir = Path.GetDirectoryName(outputPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            outDoc.Save(outputPath);
        }
        finally
        {
            foreach (var s in streams) s.Dispose();
        }
    }

    public static void MakeSearchablePdf(
        string pdfPath,
        string outputPath,
        IReadOnlyList<int>? pageIndices = null,
        OcrOptions? options = null,
        string? password = null,
        Action<double>? progress = null) =>
        MakeSearchablePdfAsync(pdfPath, outputPath, pageIndices, options, password, progress).GetAwaiter().GetResult();

    // MARK: - 透明文本选择层专用：单页 OCR 词框（归一化显示坐标，默认不做 4 向纠偏）

    /// <summary>
    /// 为透明文本选择层识别单页：把页面按运行时 MaxImageDimension 限制渲染为显示方向位图，
    /// 单次 OCR（默认不做 4 向纠偏，避免耗时翻倍与词框错位），返回归一化词框。
    /// 语言包缺失/引擎创建失败时抛出 PdfEngineException，由调用方优雅降级。
    /// </summary>
    public static async Task<OcrOverlayPageResult> RecognizePageForOverlayAsync(
        byte[] pdfBytes,
        int pageIndex,
        string? password = null,
        IReadOnlyList<string>? preferredLanguages = null,
        double dpi = 200,
        OcrEngine? reuseEngine = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var engine = reuseEngine ?? CreateEngine(preferredLanguages);
        var maxDim = 0u;
        try { maxDim = OcrEngine.MaxImageDimension; } catch { maxDim = 0; }
        int? maxPixel = maxDim > 0 ? (int)Math.Min(int.MaxValue, maxDim) : null;

        var rendered = await Task.Run(() => PdfRenderService.RenderPageToBgra(
            pdfBytes,
            pageIndex,
            dpi: Math.Clamp(dpi, 150, 250),
            transparentBackground: false,
            grayscale: false,
            maxPixelDimension: maxPixel,
            password: password), cancellationToken).ConfigureAwait(false);

        cancellationToken.ThrowIfCancellationRequested();
        var result = await Task.Run(async () =>
        {
            var task = RunOcrOnceAsync(engine, rendered);
            // 取消令牌只能中断排队；已在执行的 WinRT OCR 让其自然完成，避免留下未观察异常
            var completed = await Task.WhenAny(task, Task.Delay(Timeout.Infinite, cancellationToken)).ConfigureAwait(false);
            if (completed != task)
            {
                _ = task.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
                cancellationToken.ThrowIfCancellationRequested();
            }
            return await task.ConfigureAwait(false);
        }, cancellationToken).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();

        var texts = new List<(string Text, double X, double Y, double Width, double Height)>();
        var lineIndexes = new List<int>();
        var wordIndexes = new List<int>();
        var lineNo = 0;
        foreach (var line in result.Lines)
        {
            var wordNo = 0;
            foreach (var w in line.Words)
            {
                var r = w.BoundingRect;
                texts.Add((w.Text, r.X, r.Y, r.Width, r.Height));
                lineIndexes.Add(lineNo);
                wordIndexes.Add(wordNo++);
            }
            lineNo++;
        }

        var textAngle = 0.0;
        try { textAngle = result.TextAngle ?? 0.0; } catch { textAngle = 0.0; }

        return OcrOverlayBuilder.FromPixelWords(
            pageIndex,
            texts,
            lineIndexes,
            wordIndexes,
            rendered.Width,
            rendered.Height,
            rotationAppliedDegrees: 0,
            textAngleDegrees: textAngle,
            usedLanguage: engine.RecognizerLanguage?.LanguageTag ?? string.Empty);
    }

    private static async Task<(OcrPageResult Result, RenderedBitmapData UsedBitmap)> RecognizeBitmapAsync(
        OcrEngine engine,
        RenderedBitmapData input,
        int pageIndex,
        OcrOptions options)
    {
        var working = options.RemoveBackground ? ApplyBackgroundRemoval(input) : input;
        var bestBmp = working;
        var bestRot = 0;
        var bestOcr = await RunOcrOnceAsync(engine, working);
        var bestScore = ScoreResult(bestOcr);

        if (options.CorrectOrientation && bestScore < 8)
        {
            foreach (var deg in new[] { 90, 180, 270 })
            {
                var rotated = RotateBgra(working, deg);
                var candidate = await RunOcrOnceAsync(engine, rotated);
                var score = ScoreResult(candidate);
                if (score > bestScore)
                {
                    bestScore = score;
                    bestOcr = candidate;
                    bestBmp = rotated;
                    bestRot = deg;
                }
            }
        }

        var words = new List<OcrWordBox>();
        var lines = new List<string>();
        foreach (var line in bestOcr.Lines)
        {
            lines.Add(line.Text);
            foreach (var w in line.Words)
            {
                var r = w.BoundingRect;
                words.Add(new OcrWordBox(w.Text, r.X, r.Y, r.Width, r.Height));
            }
        }

        var pageRes = new OcrPageResult(
            pageIndex,
            string.Join(Environment.NewLine, lines),
            words,
            engine.RecognizerLanguage.LanguageTag,
            bestRot);
        return (pageRes, bestBmp);
    }

    private static int ScoreResult(OcrResult res)
    {
        var count = 0;
        foreach (var line in res.Lines)
        {
            foreach (var ch in line.Text)
            {
                if (char.IsLetterOrDigit(ch) || (ch >= 0x4E00 && ch <= 0x9FFF))
                {
                    count++;
                }
            }
        }
        return count;
    }

    private static async Task<OcrResult> RunOcrOnceAsync(OcrEngine engine, RenderedBitmapData bmp)
    {
        // SoftwareBitmap 要求紧凑 BGRA 步幅
        var packed = PackTightBgra(bmp);
        using var sb = new SoftwareBitmap(BitmapPixelFormat.Bgra8, bmp.Width, bmp.Height, BitmapAlphaMode.Premultiplied);
        sb.CopyFromBuffer(packed.AsBuffer());
        return await engine.RecognizeAsync(sb);
    }

    private static byte[] PackTightBgra(RenderedBitmapData bmp)
    {
        var tightStride = bmp.Width * 4;
        if (bmp.Stride == tightStride) return bmp.BgraPixels;
        var outBuf = new byte[tightStride * bmp.Height];
        for (var y = 0; y < bmp.Height; y++)
        {
            Buffer.BlockCopy(bmp.BgraPixels, y * bmp.Stride, outBuf, y * tightStride, tightStride);
        }
        return outBuf;
    }

    private static RenderedBitmapData ApplyBackgroundRemoval(RenderedBitmapData src)
    {
        var dst = (byte[])src.BgraPixels.Clone();
        // 轻量去底色增强：高亮度底色推白、文字增强对比
        for (var p = 0; p < dst.Length; p += 4)
        {
            var luma = 0.114 * dst[p] + 0.587 * dst[p + 1] + 0.299 * dst[p + 2];
            byte v = luma > 188 ? (byte)255 : (byte)Math.Clamp((int)((luma - 30) * 1.35), 0, 255);
            dst[p] = dst[p + 1] = dst[p + 2] = v;
            dst[p + 3] = 255;
        }
        return new RenderedBitmapData(dst, src.Width, src.Height, src.Stride);
    }

    private static RenderedBitmapData RotateBgra(RenderedBitmapData src, int degrees)
    {
        var sw = src.Width;
        var sh = src.Height;
        int dw = degrees is 90 or 270 ? sh : sw;
        int dh = degrees is 90 or 270 ? sw : sh;
        var dstStride = dw * 4;
        var dst = new byte[dstStride * dh];

        for (var y = 0; y < sh; y++)
        {
            var sRow = y * src.Stride;
            for (var x = 0; x < sw; x++)
            {
                int dx, dy;
                switch (degrees)
                {
                    case 90:
                        dx = sh - 1 - y;
                        dy = x;
                        break;
                    case 180:
                        dx = sw - 1 - x;
                        dy = sh - 1 - y;
                        break;
                    case 270:
                        dx = y;
                        dy = sw - 1 - x;
                        break;
                    default:
                        dx = x;
                        dy = y;
                        break;
                }

                var sOff = sRow + x * 4;
                var dOff = dy * dstStride + dx * 4;
                dst[dOff] = src.BgraPixels[sOff];
                dst[dOff + 1] = src.BgraPixels[sOff + 1];
                dst[dOff + 2] = src.BgraPixels[sOff + 2];
                dst[dOff + 3] = src.BgraPixels[sOff + 3];
            }
        }

        return new RenderedBitmapData(dst, dw, dh, dstStride);
    }
}
