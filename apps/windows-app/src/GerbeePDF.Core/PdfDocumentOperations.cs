// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

/// <summary>
/// 页面组织与压缩服务：合并（PDF/图片混排）、拆分、删页、旋转、提取、重排、5 档压缩（含目标体积与不膨胀兜底）。
/// 严格使用 PDFsharp-WPF 6.2.4 (MIT) + PDFiumCore + PdfPig + Windows WIC。
/// </summary>
public static class PdfDocumentOperations
{
    internal static PdfDocument OpenPdfSharp(string filePath, PdfDocumentOpenMode mode, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        // 先读入 MemoryStream，避免 PDFsharp 持有磁盘文件锁
        var bytes = File.ReadAllBytes(filePath);
        var ms = new MemoryStream(bytes);
        try
        {
            return string.IsNullOrEmpty(password)
                ? PdfReader.Open(ms, mode)
                : PdfReader.Open(ms, password, mode);
        }
        catch (PdfReaderException ex) when (ex.Message.Contains("password", StringComparison.OrdinalIgnoreCase))
        {
            ms.Dispose();
            if (string.IsNullOrEmpty(password))
            {
                throw new PdfPasswordRequiredException();
            }
            throw new PdfWrongPasswordException();
        }
        catch
        {
            ms.Dispose();
            throw;
        }
    }

    internal static void SaveAtomically(PdfDocument doc, string outputPath)
    {
        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var temp = Path.Combine(
            string.IsNullOrEmpty(dir) ? Path.GetTempPath() : dir,
            $".gerbee-tmp-{Guid.NewGuid():N}.pdf");
        try
        {
            doc.Save(temp);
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

    /// <summary>合并多个 PDF / 图片（JPG/PNG/BMP/GIF/TIFF/WebP）为一个 PDF。</summary>
    public static void Merge(
        IReadOnlyList<string> inputPaths,
        string outputPath,
        string? password = null,
        Action<double>? progress = null)
    {
        var inputs = inputPaths.Select(p => (InputPath: p, Password: password)).ToList();
        Merge(inputs, outputPath, progress);
    }

    /// <summary>
    /// 按文件密码合并多个 PDF / 图片（#31 批量打印用）：每个 PDF 可携带各自的打开密码，
    /// 支持同一批次混合加密与未加密文档；图片忽略密码。图片按页嵌入规则与旧版 Merge 一致。
    /// </summary>
    public static void Merge(
        IReadOnlyList<(string InputPath, string? Password)> inputs,
        string outputPath,
        Action<double>? progress = null,
        bool allowRasterFallback = false)
    {
        if (inputs.Count == 0)
        {
            throw new PdfEngineException("至少需要提供一个输入文件。");
        }

        WindowsCjkFontResolver.EnsureRegistered();
        using var output = new PdfDocument();
        var streamsToDispose = new List<MemoryStream>();

        try
        {
            for (var i = 0; i < inputs.Count; i++)
            {
                var path = inputs[i].InputPath;
                var password = inputs[i].Password;
                if (!File.Exists(path))
                {
                    throw new FileNotFoundException($"找不到输入文件：{path}", path);
                }

                if (OutputNaming.IsSupportedImage(path))
                {
                    AddImagePages(output, path, streamsToDispose);
                }
                else
                {
                    try
                    {
                        using var src = OpenPdfSharp(path, PdfDocumentOpenMode.Import, password);
                        for (var p = 0; p < src.PageCount; p++)
                        {
                            output.AddPage(src.Pages[p]);
                        }
                    }
                    catch (Exception) when (allowRasterFallback)
                    {
                        // W-15：PDFsharp 6.2.4 不支持 AES-256 或带权限锁的 PDF 导入；批量打印回退 PDFium 200 DPI 栅格化嵌入
                        AddPdfPagesViaPdfiumFallback(output, path, password, streamsToDispose);
                    }
                }

                progress?.Invoke((double)(i + 1) / inputs.Count);
            }

            if (output.PageCount == 0)
            {
                throw new PdfEngineException("合并结果没有任何页面。");
            }

            SaveAtomically(output, outputPath);
        }
        finally
        {
            foreach (var s in streamsToDispose)
            {
                s.Dispose();
            }
        }
    }

    private static void AddPdfPagesViaPdfiumFallback(
        PdfDocument doc,
        string pdfPath,
        string? password,
        List<MemoryStream> streams)
    {
        var bytes = File.ReadAllBytes(pdfPath);
        var dims = PdfRenderService.GetAllPageDimensions(bytes, password);
        using var handle = PdfRenderService.PdfiumDocumentHandle.Open(bytes, password);
        for (var p = 0; p < dims.Count; p++)
        {
            var dim = dims[p];
            var rendered = PdfRenderService.RenderPageOnDocument(
                handle.Document, p, dpi: 200, grayscale: false, renderAnnotations: true, maxPixelDimension: 3200);
            var bs = PdfRenderService.ToFrozenBitmapSource(rendered, 96.0);
            var embedStream = new MemoryStream();
            var encoder = new JpegBitmapEncoder { QualityLevel = 90 };
            encoder.Frames.Add(BitmapFrame.Create(bs));
            encoder.Save(embedStream);
            embedStream.Position = 0;
            streams.Add(embedStream);

            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
            page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));
            using var gfx = XGraphics.FromPdfPage(page);
            using var ximg = XImage.FromStream(embedStream);
            gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);
        }
    }

    public static void ConvertImageToPdf(string imagePath, string outputPath) =>
        Merge([imagePath], outputPath);

    private static void AddImagePages(PdfDocument doc, string imagePath, List<MemoryStream> streams)
    {
        var raw = File.ReadAllBytes(imagePath);
        var ext = Path.GetExtension(imagePath).ToLowerInvariant();
        var fileName = Path.GetFileName(imagePath);

        BitmapDecoder decoder;
        var decodeStream = new MemoryStream(raw);
        try
        {
            decoder = BitmapDecoder.Create(decodeStream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        }
        catch (Exception ex) when (ex is NotSupportedException or FileFormatException or IOException or System.Runtime.InteropServices.COMException)
        {
            decodeStream.Dispose();
            if (ext is ".heic" or ".heif" or ".avif")
            {
                throw new PdfEngineException(
                    $"当前 Windows 系统缺少 {ext.ToUpperInvariant()} 解码器（可在 Microsoft Store 安装免费的「HEIF 图像扩展」或「AV1 视频扩展」后重试）：{fileName}", ex);
            }
            throw new PdfEngineException($"无法解码图片（文件可能已损坏或格式不受当前系统支持）：{fileName}", ex);
        }

        using (decodeStream)
        {
            if (decoder.Frames.Count == 0)
            {
                throw new PdfEngineException($"图片不包含有效帧：{fileName}");
            }

            // 多页 TIFF 展开全部页；ICO 取分辨率最大帧；GIF 取首帧；其他取首帧
            IReadOnlyList<BitmapFrame> framesToAdd;
            if (ext is ".tif" or ".tiff" && decoder.Frames.Count > 1)
            {
                framesToAdd = decoder.Frames.ToList();
            }
            else if (ext == ".ico" && decoder.Frames.Count > 1)
            {
                var largest = decoder.Frames.OrderByDescending(f => (long)f.PixelWidth * f.PixelHeight).First();
                framesToAdd = [largest];
            }
            else
            {
                framesToAdd = [decoder.Frames[0]];
            }

            var isSingleJpeg = ext is ".jpg" or ".jpeg" && framesToAdd.Count == 1;
            foreach (var frame in framesToAdd)
            {
                var dpiX = frame.DpiX > 10 ? frame.DpiX : 96.0;
                var dpiY = frame.DpiY > 10 ? frame.DpiY : 96.0;
                var widthPt = frame.PixelWidth * 72.0 / dpiX;
                var heightPt = frame.PixelHeight * 72.0 / dpiY;

                // 统一转为标准 PNG/JPEG 内存流供 PDFsharp 嵌入（兼容 HEIC/HEIF/WebP/TIFF/BMP/GIF/ICO/AVIF 等 WIC 格式）
                MemoryStream embedStream;
                if (isSingleJpeg)
                {
                    embedStream = new MemoryStream(raw);
                }
                else
                {
                    embedStream = new MemoryStream();
                    var png = new PngBitmapEncoder();
                    png.Frames.Add(BitmapFrame.Create(frame));
                    png.Save(embedStream);
                    embedStream.Position = 0;
                }
                streams.Add(embedStream);

                var page = doc.AddPage();
                page.Width = XUnit.FromPoint(Math.Max(36, widthPt));
                page.Height = XUnit.FromPoint(Math.Max(36, heightPt));
                using var gfx = XGraphics.FromPdfPage(page);
                using var ximg = XImage.FromStream(embedStream);
                gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);
            }
        }
    }

    /// <summary>拆分 PDF（每页 / 每 N 页 / 自定义页范围分组），支持新建独立子文件夹。</summary>
    public static IReadOnlyList<string> Split(
        string inputPath,
        SplitOptions options,
        string? password = null,
        Action<double>? progress = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var total = src.PageCount;
        if (total <= 0)
        {
            throw new PdfEngineException("文档没有任何页面。");
        }

        List<IReadOnlyList<int>> groups = options.Mode switch
        {
            SplitMode.EachPage => Enumerable.Range(0, total).Select(i => (IReadOnlyList<int>)[i]).ToList(),
            SplitMode.EveryN => BuildChunkGroups(total, Math.Max(1, options.EveryN)),
            SplitMode.Ranges => options.Ranges is { Count: > 0 }
                ? options.Ranges.ToList()
                : throw new PdfEngineException("请提供有效的页码范围分组。"),
            _ => throw new PdfEngineException("不支持的拆分模式。")
        };

        var targetDir = options.CreateSubfolder
            ? OutputNaming.UniqueDirectory(
                options.OutputDirectory,
                string.IsNullOrWhiteSpace(options.SubfolderName)
                    ? Path.GetFileNameWithoutExtension(inputPath) + "-拆分"
                    : options.SubfolderName!)
            : options.OutputDirectory;
        Directory.CreateDirectory(targetDir);

        var prefix = string.IsNullOrWhiteSpace(options.FileNamePrefix)
            ? Path.GetFileNameWithoutExtension(inputPath) + "-split"
            : options.FileNamePrefix!;
        var digits = Math.Max(3, groups.Count.ToString().Length);

        var outputs = new List<string>(groups.Count);
        for (var gi = 0; gi < groups.Count; gi++)
        {
            var group = groups[gi].Where(p => p >= 0 && p < total).ToList();
            if (group.Count == 0) continue;

            using var outDoc = new PdfDocument();
            foreach (var p in group)
            {
                outDoc.AddPage(src.Pages[p]);
            }

            var outPath = Path.Combine(targetDir, $"{prefix}-{(gi + 1).ToString().PadLeft(digits, '0')}.pdf");
            SaveAtomically(outDoc, outPath);
            outputs.Add(outPath);
            progress?.Invoke((double)(gi + 1) / groups.Count);
        }

        if (outputs.Count == 0)
        {
            throw new PdfEngineException("拆分未产生任何有效文件。");
        }

        return outputs;
    }

    private static List<IReadOnlyList<int>> BuildChunkGroups(int total, int n)
    {
        var groups = new List<IReadOnlyList<int>>();
        for (var start = 0; start < total; start += n)
        {
            var g = new List<int>();
            for (var p = start; p < Math.Min(total, start + n); p++)
            {
                g.Add(p);
            }
            groups.Add(g);
        }
        return groups;
    }

    public static void DeletePages(string inputPath, IReadOnlyList<int> pageIndices, string outputPath, string? password = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var removeSet = new HashSet<int>(pageIndices);
        using var outDoc = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            if (!removeSet.Contains(i))
            {
                outDoc.AddPage(src.Pages[i]);
            }
        }

        if (outDoc.PageCount == 0)
        {
            throw new PdfEngineException("不能删除所有页面，文档至少需保留 1 页。");
        }

        SaveAtomically(outDoc, outputPath);
    }

    public static void RotatePages(string inputPath, IReadOnlyList<int> pageIndices, int deltaDegrees, string outputPath, string? password = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var targetSet = new HashSet<int>(pageIndices);
        if (targetSet.Count == 0)
        {
            throw new PdfEngineException("未选择要旋转的页面。");
        }

        using var outDoc = new PdfDocument();
        for (var i = 0; i < src.PageCount; i++)
        {
            var added = outDoc.AddPage(src.Pages[i]);
            if (targetSet.Contains(i))
            {
                added.Rotate = ((added.Rotate + deltaDegrees) % 360 + 360) % 360;
            }
        }

        SaveAtomically(outDoc, outputPath);
    }

    public static void ExtractPages(string inputPath, IReadOnlyList<int> pageIndices, string outputPath, string? password = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var valid = pageIndices.Where(i => i >= 0 && i < src.PageCount).ToList();
        if (valid.Count == 0)
        {
            throw new PdfEngineException("未选择有效的提取页面。");
        }

        using var outDoc = new PdfDocument();
        foreach (var i in valid)
        {
            outDoc.AddPage(src.Pages[i]);
        }

        SaveAtomically(outDoc, outputPath);
    }

    public static void ReorderPages(string inputPath, IReadOnlyList<int> newOrder, string outputPath, string? password = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var valid = newOrder.Where(i => i >= 0 && i < src.PageCount).ToList();
        if (valid.Count == 0)
        {
            throw new PdfEngineException("新的页码顺序为空或无效。");
        }

        using var outDoc = new PdfDocument();
        foreach (var i in valid)
        {
            outDoc.AddPage(src.Pages[i]);
        }

        SaveAtomically(outDoc, outputPath);
    }

    /// <summary>
    /// 计算把多页（支持不连续选中）拖到目标插入槽位（0..pageCount）后的新页码顺序。
    /// </summary>
    public static List<int> ReorderedOrder(int pageCount, IReadOnlyList<int> movingPages, int destinationSlot)
    {
        if (pageCount <= 0)
        {
            return [];
        }

        var moving = movingPages
            .Where(i => i >= 0 && i < pageCount)
            .Distinct()
            .OrderBy(i => i)
            .ToList();
        if (moving.Count == 0)
        {
            return Enumerable.Range(0, pageCount).ToList();
        }

        var clampedSlot = Math.Clamp(destinationSlot, 0, pageCount);
        var movingSet = moving.ToHashSet();
        var remaining = Enumerable.Range(0, pageCount).Where(i => !movingSet.Contains(i)).ToList();
        var removedBefore = moving.Count(i => i < clampedSlot);
        var insertAt = Math.Clamp(clampedSlot - removedBefore, 0, remaining.Count);
        remaining.InsertRange(insertAt, moving);
        return remaining;
    }

    /// <summary>批量重排多页（保持多选页内部相对顺序并整体插入到目标槽位）。</summary>
    public static void ReorderMultiplePages(
        string inputPath,
        IReadOnlyList<int> movingPages,
        int destinationSlot,
        string outputPath,
        string? password = null)
    {
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var order = ReorderedOrder(src.PageCount, movingPages, destinationSlot);
        if (order.Count == 0)
        {
            throw new PdfEngineException("新的页码顺序为空或无效。");
        }

        using var outDoc = new PdfDocument();
        foreach (var i in order)
        {
            outDoc.AddPage(src.Pages[i]);
        }

        SaveAtomically(outDoc, outputPath);
    }

    /// <summary>
    /// 将外部 PDF 或图片文件在指定页码位置（0..pageCount）直接插入当前文档。返回新增页数。
    /// </summary>
    public static int InsertExternalFiles(
        string inputPath,
        IReadOnlyList<string> externalPaths,
        int insertAtIndex,
        string outputPath,
        string? password = null)
    {
        var validInputs = externalPaths
            .Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p) && (OutputNaming.IsPdf(p) || OutputNaming.IsSupportedImage(p)))
            .ToList();
        if (validInputs.Count == 0)
        {
            throw new PdfEngineException("未检测到可插入的 PDF 或图片文件。");
        }

        WindowsCjkFontResolver.EnsureRegistered();
        using var src = OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var safeInsert = Math.Clamp(insertAtIndex, 0, src.PageCount);

        using var outDoc = new PdfDocument();
        var streams = new List<MemoryStream>();
        var insertedCount = 0;

        try
        {
            for (var i = 0; i < safeInsert; i++)
            {
                outDoc.AddPage(src.Pages[i]);
            }

            foreach (var extPath in validInputs)
            {
                var before = outDoc.PageCount;
                if (OutputNaming.IsSupportedImage(extPath))
                {
                    AddImagePages(outDoc, extPath, streams);
                }
                else
                {
                    try
                    {
                        using var extDoc = OpenPdfSharp(extPath, PdfDocumentOpenMode.Import, null);
                        for (var p = 0; p < extDoc.PageCount; p++)
                        {
                            outDoc.AddPage(extDoc.Pages[p]);
                        }
                    }
                    catch (PdfPasswordRequiredException)
                    {
                        throw new PdfEngineException($"无法插入已加密的 PDF「{Path.GetFileName(extPath)}」，请先解密后再拖入。");
                    }
                }
                insertedCount += outDoc.PageCount - before;
            }

            for (var i = safeInsert; i < src.PageCount; i++)
            {
                outDoc.AddPage(src.Pages[i]);
            }

            if (outDoc.PageCount == 0)
            {
                throw new PdfEngineException("插入后文档没有任何页面。");
            }

            SaveAtomically(outDoc, outputPath);
            return insertedCount;
        }
        finally
        {
            foreach (var s in streams)
            {
                s.Dispose();
            }
        }
    }

    /// <summary>生成友好的拖出提取文件名（单页：`原名-第2页.pdf`；多页：`原名-第1-3,5页.pdf`）。</summary>
    public static string SuggestedExtractFileName(string? sourceName, IReadOnlyList<int> pageIndices)
    {
        var rawBase = string.IsNullOrWhiteSpace(sourceName) ? "document" : Path.GetFileNameWithoutExtension(sourceName);
        var cleanBase = string.Concat(rawBase.Select(ch => Path.GetInvalidFileNameChars().Contains(ch) ? '_' : ch)).Trim();
        if (string.IsNullOrEmpty(cleanBase))
        {
            cleanBase = "document";
        }

        var sorted = pageIndices.Where(i => i >= 0).Distinct().OrderBy(i => i).ToList();
        if (sorted.Count == 0)
        {
            return $"{cleanBase}-提取.pdf";
        }

        if (sorted.Count == 1)
        {
            return $"{cleanBase}-第{sorted[0] + 1}页.pdf";
        }

        var parts = new List<string>();
        var start = sorted[0];
        var prev = sorted[0];
        for (var i = 1; i < sorted.Count; i++)
        {
            var cur = sorted[i];
            if (cur == prev + 1)
            {
                prev = cur;
            }
            else
            {
                parts.Add(start == prev ? $"{start + 1}" : $"{start + 1}-{prev + 1}");
                start = cur;
                prev = cur;
            }
        }
        parts.Add(start == prev ? $"{start + 1}" : $"{start + 1}-{prev + 1}");

        var rangeDesc = parts.Count <= 3
            ? string.Join(",", parts)
            : $"{string.Join(",", parts.Take(3))}等{sorted.Count}页";
        return $"{cleanBase}-第{rangeDesc}页.pdf";
    }

    /// <summary>
    /// 压缩 PDF：支持 5 档位 + 目标体积自动降档 + 保留可搜索隐藏文本层 + 体积不膨胀保护。
    /// </summary>
    public static CompressionResult Compress(CompressionRequest request, Action<double>? progress = null)
    {
        if (!File.Exists(request.InputPath))
        {
            throw new FileNotFoundException("未找到输入 PDF 文件。", request.InputPath);
        }

        var originalBytes = new FileInfo(request.InputPath).Length;
        var pdfBytes = File.ReadAllBytes(request.InputPath);
        var pageCount = PdfRenderService.WithPdfiumDocument(pdfBytes, request.Password, PDFiumCore.fpdfview.FPDF_GetPageCount);
        if (pageCount <= 0)
        {
            throw new PdfEngineException("文档没有任何页面。");
        }

        var outDir = Path.GetDirectoryName(request.OutputPath);
        if (!string.IsNullOrEmpty(outDir))
        {
            Directory.CreateDirectory(outDir);
        }

        var tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-compress-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);

        try
        {
            var candidates = new List<CompressionPreset> { request.Preset };
            if (request.TargetBytes.HasValue)
            {
                CompressionPreset[] order =
                [
                    CompressionPreset.Lossless,
                    CompressionPreset.Light,
                    CompressionPreset.Balanced,
                    CompressionPreset.Strong,
                    CompressionPreset.Extreme
                ];
                var startIdx = Array.IndexOf(order, request.Preset);
                if (startIdx >= 0)
                {
                    candidates = order[startIdx..].ToList();
                }
            }

            if (!request.AllowRasterize)
            {
                candidates = [CompressionPreset.Lossless];
            }

            string? bestPath = null;
            var bestBytes = long.MaxValue;
            var bestPreset = request.Preset;
            var reached = true;
            var note = string.Empty;

            PdfRasterCompressionSession? session = null;
            try
            {
                for (var ci = 0; ci < candidates.Count; ci++)
                {
                    var preset = candidates[ci];
                    var attemptPath = Path.Combine(tmpDir, $"attempt-{preset}.pdf");
                    var seg = 1.0 / candidates.Count;
                    var segBase = ci * seg;

                    long bytes;
                    if (preset == CompressionPreset.Lossless)
                    {
                        try
                        {
                            bytes = CompressLossless(pdfBytes, request, attemptPath, p => progress?.Invoke(segBase + p * seg));
                        }
                        catch (Exception) when (ci + 1 < candidates.Count)
                        {
                            // 无损结构重写失败且后续仍有栅格化候选档位时，跳过无损继续后续档位
                            continue;
                        }
                    }
                    else
                    {
                        session ??= new PdfRasterCompressionSession(pdfBytes, request.Password, request.KeepTextLayer);
                        bytes = CompressRaster(session, preset, attemptPath, p => progress?.Invoke(segBase + p * seg));
                    }

                    if (bytes < bestBytes)
                    {
                        bestBytes = bytes;
                        bestPreset = preset;
                        bestPath = attemptPath;
                    }

                    if (request.TargetBytes.HasValue && bytes <= request.TargetBytes.Value)
                    {
                        bestPath = attemptPath;
                        bestBytes = bytes;
                        bestPreset = preset;
                        reached = true;
                        break;
                    }

                    if (!request.TargetBytes.HasValue)
                    {
                        break;
                    }
                }
            }
            finally
            {
                session?.Dispose();
            }

            if (request.TargetBytes.HasValue && bestBytes > request.TargetBytes.Value)
            {
                reached = false;
                note = $"已用最小体积档位，仍无法达到目标（当前 {ByteSizeFormatter.Format(bestBytes)}，目标 {ByteSizeFormatter.Format(request.TargetBytes.Value)}）";
            }

            if (bestPath is null || !File.Exists(bestPath))
            {
                throw new PdfEngineException("压缩未产出文件。");
            }

            // 不膨胀保护：如果压缩结果不小于原文件，保留原文件并给出提示
            var finalBytes = bestBytes;
            if (bestBytes >= originalBytes && originalBytes > 0)
            {
                if (!Path.GetFullPath(request.InputPath).Equals(Path.GetFullPath(request.OutputPath), StringComparison.OrdinalIgnoreCase))
                {
                    File.Copy(request.InputPath, request.OutputPath, overwrite: true);
                }
                finalBytes = originalBytes;
                bestPreset = request.Preset;
                if (string.IsNullOrEmpty(note))
                {
                    note = "原文件已是较小的矢量/压缩形态，栅格化无法进一步减小体积，已保留原文件";
                }
            }
            else
            {
                File.Copy(bestPath, request.OutputPath, overwrite: true);
            }

            progress?.Invoke(1.0);
            return new CompressionResult(request.OutputPath, originalBytes, finalBytes, bestPreset, pageCount, reached, note);
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    private static long CompressLossless(
        byte[] pdfBytes,
        CompressionRequest request,
        string attemptPath,
        Action<double> progress)
    {
        using var ms = new MemoryStream(pdfBytes);
        using var src = string.IsNullOrEmpty(request.Password)
            ? PdfReader.Open(ms, PdfDocumentOpenMode.Import)
            : PdfReader.Open(ms, request.Password, PdfDocumentOpenMode.Import);
        using var outDoc = new PdfDocument();
        outDoc.Options.FlateEncodeMode = PdfFlateEncodeMode.BestCompression;
        outDoc.Options.CompressContentStreams = true;
        outDoc.Options.EnableCcittCompressionForBilevelImages = true;
        outDoc.Options.NoCompression = false;
        for (var i = 0; i < src.PageCount; i++)
        {
            outDoc.AddPage(src.Pages[i]);
        }
        outDoc.Save(attemptPath);
        progress(1.0);
        return new FileInfo(attemptPath).Length;
    }

    private static long CompressRaster(
        PdfRasterCompressionSession session,
        CompressionPreset preset,
        string attemptPath,
        Action<double> progress)
    {
        var dpi = preset.RasterDpi() ?? 120.0;
        var quality = preset.JpegQuality();
        progress(0.05);
        var jpegs = session.RenderAndEncodeStream(dpi, quality, progress: p => progress(0.05 + p * 0.85));
        session.WritePdfFile(jpegs, attemptPath);
        progress(1.0);
        return new FileInfo(attemptPath).Length;
    }

    public static void RasterizeCompress(
        byte[] pdfBytes,
        double dpi,
        double jpegQuality,
        string outputPath,
        bool keepTextLayer,
        string? password,
        Action<double>? progress = null)
    {
        using var session = new PdfRasterCompressionSession(pdfBytes, password, keepTextLayer);
        progress?.Invoke(0.05);
        var jpegs = session.RenderAndEncodeStream(dpi, jpegQuality, progress: p => progress?.Invoke(0.05 + p * 0.85));
        session.WritePdfFile(jpegs, outputPath);
        progress?.Invoke(1.0);
    }

    internal readonly record struct InvisibleTextWord(string Text, double DispLeft, double DispTop, double FontSize);

    internal static List<InvisibleTextWord> ExtractInvisibleTextWords(
        UglyToad.PdfPig.Content.Page pigPage, double pageWidthPt, double pageHeightPt)
    {
        var list = new List<InvisibleTextWord>();
        // PdfPig 已将 Letters/Words、CropBox.Bounds 与 MediaBox.Bounds 统一变换到应用 /Rotate 后的显示坐标系（左下原点、Y 向上），
        // 因此只需按 CropBox ∩ MediaBox 裁剪并平移原点，避免再次旋转导致双重旋转。
        var mb = pigPage.MediaBox.Bounds;
        var cb = pigPage.CropBox.Bounds;
        var boxLeft = Math.Max(mb.Left, cb.Left);
        var boxBottom = Math.Max(mb.Bottom, cb.Bottom);
        var boxRight = Math.Min(mb.Right, cb.Right);
        var boxTop = Math.Min(mb.Top, cb.Top);
        if (boxRight <= boxLeft || boxTop <= boxBottom)
        {
            boxLeft = cb.Width > 0 ? cb.Left : mb.Left;
            boxBottom = cb.Height > 0 ? cb.Bottom : mb.Bottom;
            boxRight = cb.Width > 0 ? cb.Right : mb.Right;
            boxTop = cb.Height > 0 ? cb.Top : mb.Top;
        }
        if (boxRight <= boxLeft || boxTop <= boxBottom)
        {
            boxLeft = 0;
            boxBottom = 0;
            boxRight = Math.Max(1.0, pageWidthPt);
            boxTop = Math.Max(1.0, pageHeightPt);
        }

        var boxW = Math.Max(1e-6, boxRight - boxLeft);
        var boxH = Math.Max(1e-6, boxTop - boxBottom);

        foreach (var word in pigPage.GetWords())
        {
            if (string.IsNullOrWhiteSpace(word.Text)) continue;
            var bb = word.BoundingBox;
            if (bb.Width <= 0.5 || bb.Height <= 0.5) continue;

            var minU = (bb.Left - boxLeft) / boxW;
            var maxU = (bb.Right - boxLeft) / boxW;
            var minV = (boxTop - bb.Top) / boxH;
            var maxV = (boxTop - bb.Bottom) / boxH;

            // 完全位于裁剪区之外的词跳过
            if (maxU <= 0 || minU >= 1 || maxV <= 0 || minV >= 1) continue;

            var dispLeft = Math.Clamp(minU, 0, 1) * pageWidthPt;
            var dispTop = Math.Clamp(minV, 0, 1) * pageHeightPt;
            var dispW = Math.Max(1.0, (Math.Clamp(maxU, 0, 1) - Math.Clamp(minU, 0, 1)) * pageWidthPt);
            var dispH = Math.Max(1.0, (Math.Clamp(maxV, 0, 1) - Math.Clamp(minV, 0, 1)) * pageHeightPt);
            // 竖排/旋转词（高度远大于宽度）取宽度近似字号，横排词取高度
            var glyphSize = dispH > dispW * 2.5 ? dispW : dispH;
            var fontSize = Math.Clamp(glyphSize * 0.85, 4.0, 72.0);
            list.Add(new InvisibleTextWord(word.Text, dispLeft, dispTop, fontSize));
        }

        return list;
    }

    internal static void OverlayInvisibleText(UglyToad.PdfPig.Content.Page pigPage, double pageWidthPt, double pageHeightPt, XGraphics gfx)
    {
        var words = ExtractInvisibleTextWords(pigPage, pageWidthPt, pageHeightPt);
        if (words.Count == 0) return;

        // 使用近乎完全透明的文字画刷写入标准 PDF 文本操作符，保证 PdfPig / PDFium 均可检索提取且视觉完全不可见
        var brush = new XSolidBrush(XColor.FromArgb(1, 255, 255, 255));
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var fontCache = new Dictionary<int, XFont>();
        foreach (var w in words)
        {
            var key = (int)Math.Round(w.FontSize * 2);
            if (!fontCache.TryGetValue(key, out var font))
            {
                font = new XFont(WindowsCjkFontResolver.SansFamily, key / 2.0, XFontStyleEx.Regular, fontOpt);
                fontCache[key] = font;
            }
            var x = Math.Clamp(w.DispLeft, 0, pageWidthPt);
            var y = Math.Clamp(w.DispTop, 0, pageHeightPt);
            gfx.DrawString(w.Text, font, brush, new XPoint(x, y + w.FontSize * 0.85));
        }
    }
}
