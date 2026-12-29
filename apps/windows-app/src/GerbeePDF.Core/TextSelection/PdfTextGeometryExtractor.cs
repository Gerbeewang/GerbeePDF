// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Text;
using PDFiumCore;

namespace GerbeePDF.Core.TextSelection;

/// <summary>
/// 纯数学的 PDF 显示坐标归一化工具（与 PDFium CPDF_Page::UpdateDimensions /
/// GetDisplayMatrixForFloatRect 的矩阵语义一致，供单元测试与离线校验使用）。
/// 实际提取字符框时仍以 PDFium 的 FPDF_PageToDevice 为唯一权威来源。
/// </summary>
public static class PdfDisplayTransform
{
    /// <summary>
    /// 把 PDF 用户空间原始点（y 向上）映射为归一化显示坐标（u∈[0,1] 向右，v∈[0,1] 向下）；
    /// 支持任意 /Rotate（0/90/180/270）与非零 CropBox/MediaBox 原点。
    /// box 参数为 CropBox ∩ MediaBox（无 CropBox 时为 MediaBox）。
    /// </summary>
    public static (double U, double V) NormalizePoint(
        double rawX,
        double rawY,
        int rotationDegrees,
        double boxLeft,
        double boxBottom,
        double boxRight,
        double boxTop)
    {
        var rot = NormalizeRotation(rotationDegrees);
        var w = Math.Max(1e-9, boxRight - boxLeft);
        var h = Math.Max(1e-9, boxTop - boxBottom);

        // 1) page_matrix_：把原始用户空间移动到显示页面坐标（y 仍向上）
        double px, py;
        switch (rot)
        {
            case 90:
                px = rawY - boxBottom;
                py = boxRight - rawX;
                break;
            case 180:
                px = boxRight - rawX;
                py = boxTop - rawY;
                break;
            case 270:
                px = boxTop - rawY;
                py = rawX - boxLeft;
                break;
            default:
                px = rawX - boxLeft;
                py = rawY - boxBottom;
                break;
        }

        var displayW = rot is 90 or 270 ? h : w;
        var displayH = rot is 90 or 270 ? w : h;
        // 2) 显示矩阵：y 轴翻转为向下，再按显示页宽高归一化
        var u = px / displayW;
        var v = (displayH - py) / displayH;
        return (u, v);
    }

    public static int NormalizeRotation(int rotationDegrees)
    {
        var rot = rotationDegrees % 360;
        if (rot < 0) rot += 360;
        return rot switch
        {
            >= 45 and < 135 => 90,
            >= 135 and < 225 => 180,
            >= 225 and < 315 => 270,
            _ => 0
        };
    }

    /// <summary>页面显示尺寸（pt）：0/180 保持宽高，90/270 交换。</summary>
    public static (double WidthPt, double HeightPt) DisplaySize(
        double boxWidthPt, double boxHeightPt, int rotationDegrees)
    {
        var rot = NormalizeRotation(rotationDegrees);
        return rot is 90 or 270 ? (boxHeightPt, boxWidthPt) : (boxWidthPt, boxHeightPt);
    }
}

/// <summary>
/// 使用 PDFium FPDFText_* API 提取单页字符框，并通过与 FPDF_RenderPageBitmap
/// 完全相同的显示矩阵（FPDF_PageToDevice）映射到归一化显示坐标（0..1）。
/// </summary>
public static class PdfTextGeometryExtractor
{
    /// <summary>虚拟设备边长：仅用于把 PageToDevice 结果归一化，不影响纵横比（两轴各自归一化）。</summary>
    public const int NormalDeviceSize = 100000;

    /// <summary>有效可见字符数少于该值的页面判定为「无文本层/扫描页」，交由 OCR 处理。</summary>
    public const int MinTextPageEffectiveChars = 20;

    /// <summary>
    /// 提取指定页的 PDF 文本布局（归一化字符框 + 行/词分组）。
    /// 该调用会占用 PDFium 全局锁（WithPdfiumDocument 内部串行化），请勿在 UI 线程调用。
    /// </summary>
    public static PageTextLayout ExtractPdfTextLayout(byte[] pdfBytes, int pageIndex, string? password = null)
    {
        return PdfRenderService.WithPdfiumDocument(pdfBytes, password, doc =>
        {
            var count = fpdfview.FPDF_GetPageCount(doc);
            if (pageIndex < 0 || pageIndex >= count)
            {
                return PageTextLayout.Empty(pageIndex, PageTextSource.None, "页码越界");
            }

            var page = fpdfview.FPDF_LoadPage(doc, pageIndex);
            if (page is null)
            {
                return PageTextLayout.Empty(pageIndex, PageTextSource.Failed, "无法加载页面");
            }

            try
            {
                var tp = fpdf_text.FPDFTextLoadPage(page);
                if (tp is null)
                {
                    return PageTextLayout.Empty(pageIndex, PageTextSource.None);
                }

                try
                {
                    var charCount = fpdf_text.FPDFTextCountChars(tp);
                    if (charCount <= 0)
                    {
                        return PageTextLayout.Empty(pageIndex, PageTextSource.None);
                    }

                    var chars = new List<PageTextChar>(charCount);
                    var builder = new StringBuilder(charCount);
                    var i = 0;
                    while (i < charCount)
                    {
                        var code = fpdf_text.FPDFTextGetUnicode(tp, i);
                        var generated = fpdf_text.FPDFTextIsGenerated(tp, i) == 1;
                        string text;

                        // UTF-16 代理对：把高位+低位合并为一个字符（选区内部索引仍保持连续）
                        var step = 1;
                        var isBreak = false;
                        // 合并 Windows/PDFium 常见的 \r\n 断行对，避免双换行（W-09）
                        if (code == '\r')
                        {
                            if (i + 1 < charCount && fpdf_text.FPDFTextGetUnicode(tp, i + 1) == '\n')
                            {
                                step = 2;
                            }
                            text = "\n";
                            isBreak = true;
                        }
                        else if (code == '\n')
                        {
                            text = "\n";
                            isBreak = true;
                        }
                        else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < charCount)
                        {
                            var low = fpdf_text.FPDFTextGetUnicode(tp, i + 1);
                            if (low >= 0xDC00 && low <= 0xDFFF)
                            {
                                text = char.ConvertFromUtf32(char.ConvertToUtf32((char)code, (char)low));
                                step = 2;
                            }
                            else
                            {
                                text = "\uFFFD";
                            }
                        }
                        else if (code >= 0xDC00 && code <= 0xDFFF)
                        {
                            // 孤立低位代理：丢弃映射错误字符
                            i++;
                            continue;
                        }
                        else
                        {
                            text = code == 0 ? "\uFFFD" : ((char)code).ToString();
                        }

                        var ch = text[0];
                        var isWhitespace = char.IsWhiteSpace(ch) || (text == "\uFFFD" && code == 0);
                        isBreak = isBreak || (generated && (ch == '\n' || ch == '\r'));

                        double l = 0, r = 0, b = 0, t = 0;
                        var ok = fpdf_text.FPDFTextGetCharBox(tp, i, ref l, ref r, ref b, ref t) != 0;
                        var hasBox = ok && r > l && t > b;

                        if (!hasBox)
                        {
                            double ox = 0, oy = 0;
                            var originOk = fpdf_text.FPDFTextGetCharOrigin(tp, i, ref ox, ref oy) != 0;
                            if (originOk)
                            {
                                var (nu, nv) = ToNormalized(page, ox, oy);
                                // 零面积定位点：生成的空格/换行不参与高亮，但仍保留文本流
                                chars.Add(new PageTextChar(
                                    chars.Count, isBreak ? "\n" : text,
                                    Math.Clamp(nu, 0, 1), Math.Clamp(nv, 0, 1), 0, 0,
                                    generated, isWhitespace || isBreak, 0, -1, HasBox: false));
                                builder.Append(isBreak ? "\n" : text);
                            }
                            else
                            {
                                var normalizedText = isBreak ? "\n" : text;
                                chars.Add(new PageTextChar(
                                    chars.Count, normalizedText, 0, 0, 0, 0,
                                    generated, isWhitespace || isBreak, 0, -1, HasBox: false));
                                builder.Append(normalizedText);
                            }
                            i += step;
                            continue;
                        }

                        // 四角映射，兼容 /Rotate 与任意文本旋转
                        double minX = double.MaxValue, minY = double.MaxValue;
                        double maxX = double.MinValue, maxY = double.MinValue;
                        MapCorner(page, l, b, ref minX, ref minY, ref maxX, ref maxY);
                        MapCorner(page, l, t, ref minX, ref minY, ref maxX, ref maxY);
                        MapCorner(page, r, b, ref minX, ref minY, ref maxX, ref maxY);
                        MapCorner(page, r, t, ref minX, ref minY, ref maxX, ref maxY);

                        // 完全在 CropBox 之外的字符跳过
                        if (maxX <= 0 || maxY <= 0 || minX >= 1 || minY >= 1)
                        {
                            i += step;
                            continue;
                        }

                        minX = Math.Clamp(minX, 0, 1);
                        maxX = Math.Clamp(maxX, 0, 1);
                        minY = Math.Clamp(minY, 0, 1);
                        maxY = Math.Clamp(maxY, 0, 1);

                        chars.Add(new PageTextChar(
                            chars.Count,
                            text,
                            minX, minY, Math.Max(0, maxX - minX), Math.Max(0, maxY - minY),
                            generated,
                            isWhitespace,
                            0, -1,
                            HasBox: true));
                        builder.Append(text);
                        i += step;
                    }

                    var layout = PageTextLayout.FromChars(pageIndex, PageTextSource.PdfText, chars);
                    return layout with { RawText = builder.ToString() };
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
        });
    }

    /// <summary>
    /// 提取 PDF 文本布局，但如果有效字符不足「有文本层」阈值，则返回仅含少量文本的布局（Source 仍为 PdfText，由调用方决定是否 OCR）。
    /// </summary>
    public static bool HasUsableTextLayer(PageTextLayout layout) =>
        layout.Source == PageTextSource.PdfText && layout.EffectiveCharCount >= MinTextPageEffectiveChars;

    private static void MapCorner(FpdfPageT page, double rawX, double rawY,
        ref double minX, ref double minY, ref double maxX, ref double maxY)
    {
        var (u, v) = ToNormalized(page, rawX, rawY);
        if (u < minX) minX = u;
        if (v < minY) minY = v;
        if (u > maxX) maxX = u;
        if (v > maxY) maxY = v;
    }

    /// <summary>
    /// 使用与 FPDF_RenderPageBitmap(page, 0, 0, pxW, pxH, 0, flags) 相同的显示矩阵，
    /// 把原始 PDF 用户空间坐标映射为 0..1 归一化显示坐标。
    /// </summary>
    public static (double U, double V) ToNormalized(FpdfPageT page, double rawX, double rawY)
    {
        var dx = 0;
        var dy = 0;
        fpdfview.FPDF_PageToDevice(
            page,
            start_x: 0, start_y: 0,
            size_x: NormalDeviceSize, size_y: NormalDeviceSize,
            rotate: 0,
            page_x: rawX, page_y: rawY,
            ref dx, ref dy);
        return (dx / (double)NormalDeviceSize, dy / (double)NormalDeviceSize);
    }
}
