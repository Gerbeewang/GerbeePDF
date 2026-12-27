// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;

namespace GerbeePDF.Core;

/// <summary>抽取后的整篇文档文本（含是否使用 OCR 的标记）。</summary>
public sealed record AiDocumentText(
    string FullText,
    int PageCount,
    IReadOnlyList<string> Pages,
    bool UsedOcr,
    IReadOnlyList<int> OcrPages,
    IReadOnlyList<int> EmptyPages)
{
    public int CharacterCount => FullText.Length;
}

/// <summary>AI 文档文本提取：优先 PDF 文本层，扫描页自动调用 Windows 原生 OCR（通过回调注入，Core 不依赖 Ocr 程序集）。</summary>
public static class AiDocumentTextExtractor
{
    /// <summary>
    /// - `ocrPageProvider`: 传入 (pdf 路径, 页码, 密码) 返回 OCR 文本（可为 null 表示不启用 OCR）；
    /// - 文本层有效字符少于 12 时视为扫描页，自动 OCR。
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
        var pageList = ordered.Select(i => textByIndex[i]).ToList();
        var full = string.Join("\n\n", ordered.Select(i => $"【第 {i + 1} 页】\n{textByIndex[i]}"));
        return new AiDocumentText(full, total, pageList, ocrPages.Count > 0, ocrPages, emptyPages);
    }

    public static bool NeedsOcr(string pageText)
    {
        if (string.IsNullOrWhiteSpace(pageText)) return true;
        var compact = pageText.Count(c => !char.IsWhiteSpace(c));
        return compact < 12;
    }
}
