// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Security.Cryptography;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using UglyToad.PdfPig.Content;
using UglyToad.PdfPig.Tokens;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

public enum EmbeddedImageOutputFormat
{
    Png,
    Jpeg,
    Tiff,
    Original
}

public sealed record EmbeddedImageExtractOptions(
    EmbeddedImageOutputFormat Format = EmbeddedImageOutputFormat.Png,
    double JpegQuality = 0.9,
    int MinPixelSize = 16,
    bool Deduplicate = true,
    bool SkipUnreferenced = false,
    bool PreserveAlpha = true,
    IReadOnlyList<int>? PageIndices = null,
    HashSet<string>? OnlyIds = null,
    bool ListOnly = false);

public sealed record EmbeddedImageRecord(
    string Id,
    int PageIndex,
    IReadOnlyList<int> AllPageIndices,
    string ResourceName,
    string FilePath,
    int PixelWidth,
    int PixelHeight,
    string OriginalFormat,
    string ColorSpace,
    int BitsPerComponent,
    long ByteSize,
    bool Referenced,
    string Note);

/// <summary>
/// 增强型内嵌图片提取服务（#9）：原样导出 JPEG、TIFF/PNG/JPG、透明通道保留/去透明、去重记录全部页码、
/// /Do 引用检测（含省略自有 /Resources 的继承型 Form 可达闭包）、跳过未引用对象、按 ID 勾选导出与清单模式。
/// </summary>
public static class PdfImageExtractorService
{
    public static List<EmbeddedImageRecord> Extract(
        string inputPath,
        string outputDirectory,
        EmbeddedImageExtractOptions options,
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
        var targetPages = options.PageIndices is { Count: > 0 }
            ? options.PageIndices.Where(i => i >= 0 && i < pig.NumberOfPages).Distinct().OrderBy(i => i).ToList()
            : Enumerable.Range(0, pig.NumberOfPages).ToList();

        var seenByHash = new Dictionary<string, int>(StringComparer.Ordinal);
        var results = new List<EmbeddedImageRecord>();
        var counter = 0;

        for (var idx = 0; idx < targetPages.Count; idx++)
        {
            var pageIdx = targetPages[idx];
            var pigPage = pig.GetPage(pageIdx + 1);
            var referencedSet = CollectReferencedXObjectNames(pigPage);

            // 直接通过 PdfPig Page.GetImages 获取包含位置/引用的图片对象
            var images = pigPage.GetImages().ToList();
            for (var imgIdx = 0; imgIdx < images.Count; imgIdx++)
            {
                var img = images[imgIdx];
                var id = $"p{pageIdx}-img{imgIdx}";
                if (options.OnlyIds is { Count: > 0 } && !options.OnlyIds.Contains(id)) continue;

                var pxW = img.WidthInSamples;
                var pxH = img.HeightInSamples;
                if (pxW < options.MinPixelSize || pxH < options.MinPixelSize) continue;

                var resName = $"Im{imgIdx + 1}";
                var referenced = true;
                if (referencedSet.Count > 0 && img.ImageDictionary.TryGet(NameToken.Create("Name"), out NameToken? nTok) && nTok is not null)
                {
                    referenced = referencedSet.Contains(nTok.Data);
                }

                if (options.SkipUnreferenced && !referenced) continue;

                var raw = img.RawBytes.ToArray();
                var isJpeg = IsJpegBytes(raw);
                var filterName = ReadFilterName(img.ImageDictionary);
                var origFmt = isJpeg || filterName == "DCTDecode" ? "JPEG"
                    : filterName == "JPXDecode" ? "JPX"
                    : filterName == "JBIG2Decode" ? "JBIG2"
                    : filterName == "CCITTFaxDecode" ? "CCITT"
                    : "RAW";
                var csName = ReadColorSpaceName(img.ImageDictionary);
                var bpc = img.BitsPerComponent;

                byte[]? outBytes = null;
                string ext = "png";
                string note = referenced ? "" : "未被内容流引用（孤立对象）";

                if (options.Format == EmbeddedImageOutputFormat.Original && isJpeg)
                {
                    outBytes = raw;
                    ext = "jpg";
                }
                else
                {
                    byte[]? decoded = null;
                    if (img.TryGetPng(out var pngBytes) && pngBytes is { Length: > 0 })
                        decoded = pngBytes;
                    else if (isJpeg)
                        decoded = raw;

                    if (decoded is null || decoded.Length == 0)
                    {
                        if (origFmt is "JPX" or "JBIG2")
                        {
                            results.Add(new EmbeddedImageRecord(id, pageIdx, [pageIdx], resName, "", pxW, pxH, origFmt, csName, bpc, raw.Length, referenced, "不支持的编码，已跳过"));
                        }
                        continue;
                    }

                    try
                    {
                        using var ms = new MemoryStream(decoded);
                        var decoder = BitmapDecoder.Create(ms, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                        BitmapSource frame = decoder.Frames[0];
                        pxW = frame.PixelWidth;
                        pxH = frame.PixelHeight;
                        if (pxW < options.MinPixelSize || pxH < options.MinPixelSize) continue;

                        if (!options.PreserveAlpha && HasAlpha(frame.Format))
                        {
                            frame = FlattenOntoWhite(frame);
                        }

                        BitmapEncoder encoder;
                        switch (options.Format)
                        {
                            case EmbeddedImageOutputFormat.Jpeg:
                                if (HasAlpha(frame.Format)) frame = FlattenOntoWhite(frame);
                                encoder = new JpegBitmapEncoder { QualityLevel = Math.Clamp((int)Math.Round(options.JpegQuality * 100), 10, 100) };
                                ext = "jpg";
                                break;
                            case EmbeddedImageOutputFormat.Tiff:
                                encoder = new TiffBitmapEncoder { Compression = TiffCompressOption.Zip };
                                ext = "tif";
                                break;
                            default:
                                encoder = new PngBitmapEncoder();
                                ext = "png";
                                break;
                        }
                        encoder.Frames.Add(BitmapFrame.Create(frame));
                        using var outMs = new MemoryStream();
                        encoder.Save(outMs);
                        outBytes = outMs.ToArray();
                    }
                    catch
                    {
                        continue;
                    }
                }

                if (outBytes is null || outBytes.Length == 0) continue;

                var hash = Convert.ToHexString(SHA256.HashData(outBytes));
                if (options.Deduplicate && seenByHash.TryGetValue(hash, out var existingIdx))
                {
                    var ex = results[existingIdx];
                    if (!ex.AllPageIndices.Contains(pageIdx))
                    {
                        var pages = ex.AllPageIndices.Concat([pageIdx]).OrderBy(p => p).ToList();
                        results[existingIdx] = ex with { AllPageIndices = pages };
                    }
                    continue;
                }

                counter++;
                var outPath = "";
                if (!options.ListOnly)
                {
                    outPath = OutputNaming.UniqueFilePath(outputDirectory, $"{prefix}-p{pageIdx + 1:D3}-img{counter:D2}", ext);
                    File.WriteAllBytes(outPath, outBytes);
                }

                seenByHash[hash] = results.Count;
                results.Add(new EmbeddedImageRecord(id, pageIdx, [pageIdx], resName, outPath, pxW, pxH, origFmt, csName, bpc, outBytes.Length, referenced, note));
            }

            progress?.Invoke((double)(idx + 1) / Math.Max(1, targetPages.Count));
        }

        return results;
    }

    private static bool IsJpegBytes(byte[] raw) => raw.Length > 3 && raw[0] == 0xFF && raw[1] == 0xD8 && raw[2] == 0xFF;

    private static bool HasAlpha(PixelFormat fmt) =>
        fmt == PixelFormats.Bgra32 || fmt == PixelFormats.Pbgra32 || fmt == PixelFormats.Prgba64 || fmt == PixelFormats.Rgba64;

    private static BitmapSource FlattenOntoWhite(BitmapSource src)
    {
        var w = src.PixelWidth;
        var h = src.PixelHeight;
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.DrawRectangle(Brushes.White, null, new System.Windows.Rect(0, 0, w, h));
            dc.DrawImage(src, new System.Windows.Rect(0, 0, w, h));
        }
        var rtb = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
        rtb.Render(visual);
        var converted = new FormatConvertedBitmap(rtb, PixelFormats.Bgr32, null, 0);
        converted.Freeze();
        return converted;
    }

    private static string ReadFilterName(DictionaryToken dict)
    {
        if (!dict.TryGet(NameToken.Filter, out var tok)) return "";
        if (tok is NameToken n) return n.Data;
        if (tok is ArrayToken arr && arr.Data.Count > 0 && arr.Data[0] is NameToken fn) return fn.Data;
        return "";
    }

    private static string ReadColorSpaceName(DictionaryToken dict)
    {
        if (!dict.TryGet(NameToken.ColorSpace, out var tok)) return "Unknown";
        if (tok is NameToken n) return n.Data;
        if (tok is ArrayToken arr && arr.Data.Count > 0 && arr.Data[0] is NameToken fn) return fn.Data;
        return "Custom";
    }

    private static HashSet<string> CollectReferencedXObjectNames(Page page)
    {
        var names = new HashSet<string>(StringComparer.Ordinal);
        foreach (var op in page.Operations)
        {
            if (op.Operator == "Do")
            {
                // PdfPig InvokeNamedXObject contains Name
                if (op is UglyToad.PdfPig.Graphics.Operations.InvokeNamedXObject inv && inv.Name is not null)
                {
                    names.Add(inv.Name.Data);
                }
            }
        }
        return names;
    }
}
