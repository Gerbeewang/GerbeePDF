// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace GerbeePDF.Core;

/// <summary>抽取后的整篇文档文本（含是否使用 OCR 的标记）。</summary>
public sealed record AiDocumentText(
    string FullText,
    int PageCount,
    IReadOnlyList<string> Pages,
    bool UsedOcr,
    IReadOnlyList<int> OcrPages,
    IReadOnlyList<int> EmptyPages,
    bool SkippedOcr = false)
{
    public int CharacterCount => FullText.Length;
}

/// <summary>AI 文档文本提取：优先 PDF 文本层，扫描页自动调用 Windows 原生 OCR（通过回调注入，Core 不依赖 Ocr 程序集）。</summary>
public static class AiDocumentTextExtractor
{
    /// <summary>
    /// - `ocrPageProvider`: 传入页码返回 OCR 文本（null 表示跳过本地 OCR，如 API 模式下直传图片）；
    /// - 文本层有效字符少于 12 时视为扫描页。
    /// </summary>
    public static AiDocumentText Extract(string pdfPath, string? password = null,
        IReadOnlyList<int>? pageIndices = null,
        Func<int, string?>? ocrPageProvider = null,
        Action<double>? progress = null)
    {
        var total = PdfRenderService.GetPageCount(pdfPath, password);
        if (total <= 0) throw new PdfEngineException("文档没有页面");
        var indices = (pageIndices ?? Enumerable.Range(0, total).ToList()).Where(i => i >= 0 && i < total).ToList();
        if (indices.Count == 0) throw new PdfEngineException("未选择有效页面");

        var pages = new List<ExtractedPageText>();
        try
        {
            pages = PdfRenderService.ExtractText(pdfPath, indices, password).ToList();
        }
        catch
        {
            // 个别损坏页可能整体失败，逐页降级
            foreach (var idx in indices)
            {
                try { pages.AddRange(PdfRenderService.ExtractText(pdfPath, [idx], password)); }
                catch { pages.Add(new ExtractedPageText(idx, "")); }
            }
        }

        var textByIndex = new Dictionary<int, string>();
        var ocrPages = new List<int>();
        var emptyPages = new List<int>();
        for (var i = 0; i < indices.Count; i++)
        {
            var idx = indices[i];
            var text = pages.FirstOrDefault(p => p.PageIndex == idx)?.Text ?? "";
            text = text.Trim();
            if (ocrPageProvider is not null && NeedsOcr(text))
            {
                string? ocrText = null;
                try { ocrText = ocrPageProvider(idx); } catch { }
                ocrText = (ocrText ?? "").Trim();
                if (ocrText.Length > 0)
                {
                    if (text.Length == 0) text = ocrText;
                    else if (ocrText.Length > text.Length) text = ocrText + "\n" + text;
                    ocrPages.Add(idx);
                }
            }
            if (text.Length == 0) emptyPages.Add(idx);
            else textByIndex[idx] = text;
            progress?.Invoke((double)(i + 1) / indices.Count);
        }
        progress?.Invoke(1.0);

        var ordered = indices.Where(i => textByIndex.ContainsKey(i)).ToList();
        // 保持下标 = 页索引契约（空页用 "" 占位）
        var pageList = Enumerable.Range(0, total).Select(i => textByIndex.TryGetValue(i, out var t) ? t : "").ToList();
        var full = string.Join("\n\n", ordered.Select(i => $"【第 {i + 1} 页】\n{textByIndex[i]}"));
        return new AiDocumentText(full, total, pageList, ocrPages.Count > 0, ocrPages, emptyPages,
            SkippedOcr: ocrPageProvider is null && emptyPages.Count > 0);
    }

    public static bool NeedsOcr(string pageText)
    {
        if (string.IsNullOrWhiteSpace(pageText)) return true;
        var compact = pageText.Count(c => !char.IsWhiteSpace(c));
        return compact < 12;
    }

    /// <summary>将指定页渲染为 JPEG 字节数组，供在线多模态视觉 API 直接看图（免本地 OCR）。</summary>
    public static byte[]? RenderPageJpeg(string pdfPath, int pageIndex, string? password = null,
        double dpi = 144, int maxDimension = 1600, int quality = 80)
    {
        try
        {
            var bmp = PdfRenderService.RenderPageBitmapSource(pdfPath, pageIndex, dpi, maxDimension, password);
            if (bmp.PixelWidth <= 0 || bmp.PixelHeight <= 0) return null;
            var encoder = new JpegBitmapEncoder { QualityLevel = Math.Clamp(quality, 40, 95) };
            encoder.Frames.Add(BitmapFrame.Create(bmp));
            using var ms = new MemoryStream();
            encoder.Save(ms);
            return ms.ToArray();
        }
        catch { return null; }
    }
}
