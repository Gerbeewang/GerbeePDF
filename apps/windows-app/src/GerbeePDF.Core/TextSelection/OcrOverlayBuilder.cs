// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Text;

namespace GerbeePDF.Core.TextSelection;

/// <summary>
/// OCR overlay：把 Windows.Media.Ocr 的像素词框（左上原点）归一化为 0..1 显示坐标，
/// 支持纠偏旋转后的逆映射，并把词框展开为近似字符框供统一选择模型使用。
/// 纯逻辑，无 WinRT 依赖，可单元测试。
/// </summary>
public static class OcrOverlayBuilder
{
    /// <summary>
    /// 把像素词框转为归一化词框；若 RotationAppliedDegrees 非 0，则按 RotateBgra 的旋转逆变换回原始页面。
    /// </summary>
    public static OcrOverlayPageResult FromPixelWords(
        int pageIndex,
        IReadOnlyList<(string Text, double X, double Y, double Width, double Height)> pixelWords,
        IReadOnlyList<int> lineIndexes,
        IReadOnlyList<int> wordIndexes,
        int bitmapWidth,
        int bitmapHeight,
        int rotationAppliedDegrees,
        double textAngleDegrees,
        string usedLanguage)
    {
        var words = new List<OcrOverlayWord>(pixelWords.Count);
        var w = Math.Max(1, bitmapWidth);
        var h = Math.Max(1, bitmapHeight);
        var rot = PdfDisplayTransform.NormalizeRotation(rotationAppliedDegrees);

        for (var i = 0; i < pixelWords.Count; i++)
        {
            var p = pixelWords[i];
            var text = (p.Text ?? string.Empty).Trim();
            if (text.Length == 0 || p.Width <= 0 || p.Height <= 0) continue;

            var u = p.X / w;
            var v = p.Y / h;
            var ww = p.Width / w;
            var hh = p.Height / h;

            double nu, nv, nw, nh;
            switch (rot)
            {
                case 90:
                    // RotateBgra 90: dx = sh - 1 - y, dy = x（旋转后图尺寸 sh×sw）
                    nu = v;
                    nv = 1 - (u + ww);
                    nw = hh;
                    nh = ww;
                    break;
                case 180:
                    nu = 1 - (u + ww);
                    nv = 1 - (v + hh);
                    nw = ww;
                    nh = hh;
                    break;
                case 270:
                    nu = 1 - (v + hh);
                    nv = u;
                    nw = hh;
                    nh = ww;
                    break;
                default:
                    nu = u;
                    nv = v;
                    nw = ww;
                    nh = hh;
                    break;
            }

            nu = Math.Clamp(nu, 0, 1);
            nv = Math.Clamp(nv, 0, 1);
            nw = Math.Min(nw, 1 - nu);
            nh = Math.Min(nh, 1 - nv);
            if (nw <= 0 || nh <= 0) continue;

            words.Add(new OcrOverlayWord(
                text, nu, nv, nw, nh,
                lineIndexes != null && i < lineIndexes.Count ? lineIndexes[i] : 0,
                wordIndexes != null && i < wordIndexes.Count ? wordIndexes[i] : 0));
        }

        var angleUsable = Math.Abs(textAngleDegrees) <= 5.0;
        return new OcrOverlayPageResult(pageIndex, words, usedLanguage ?? string.Empty, rot, angleUsable, textAngleDegrees);
    }

    /// <summary>
    /// 把 OCR 词汇布局转成统一的 PageTextLayout：
    /// 每个词展开为近似字符框（CJK 1.0、拉丁/数字 0.55、空格/标点 0.35 权重），
    /// 行内词之间按中英文规则插入虚拟空格，行间插入虚拟换行（不参与高亮但进入复制文本）。
    /// </summary>
    public static PageTextLayout ToPageTextLayout(OcrOverlayPageResult ocr)
    {
        if (ocr.Words.Count == 0)
        {
            return PageTextLayout.Empty(ocr.PageIndex, PageTextSource.Ocr);
        }

        // 按 LineIndex 排序（稳定，保留引擎词序）
        var orderedWords = ocr.Words
            .Select((w, i) => (Word: w, Original: i))
            .OrderBy(t => t.Word.LineIndex)
            .ThenBy(t => t.Original)
            .Select(t => t.Word)
            .ToList();

        var chars = new List<PageTextChar>();
        var currentLine = -1;
        string? prevWordLastChar = null;
        var globalWordIndex = 0;

        foreach (var word in orderedWords)
        {
            if (word.Text.Length == 0) continue;

            if (currentLine >= 0 && word.LineIndex != currentLine)
            {
                // 换行：虚拟生成换行符（无面积），让行分组与复制换行统一
                chars.Add(new PageTextChar(chars.Count, "\n", 0, 0, 0, 0, true, true, 0, -1, HasBox: false));
                prevWordLastChar = null;
            }
            else if (currentLine >= 0 && prevWordLastChar is not null)
            {
                // 同一行相邻词：中文词之间不插空格，其余（拉丁/数字/标点边界）插入空格
                if (ShouldInsertSpace(prevWordLastChar[^1], word.Text[0]))
                {
                    chars.Add(new PageTextChar(chars.Count, " ", 0, 0, 0, 0, true, true, 0, -1, HasBox: false));
                }
            }

            currentLine = word.LineIndex;
            var thisWordIndex = globalWordIndex++;

            // 字符级近似拆分（OCR 只有词框）
            var weights = new double[word.Text.Length];
            var total = 0.0;
            for (var i = 0; i < word.Text.Length; i++)
            {
                weights[i] = Math.Max(0.15, CharWeight(word.Text[i]));
                total += weights[i];
            }
            if (total <= 0) total = 1;

            var cursor = word.X;
            for (var i = 0; i < word.Text.Length; i++)
            {
                var ww = word.Width * (weights[i] / total);
                var ch = word.Text[i];
                chars.Add(new PageTextChar(
                    chars.Count,
                    ch.ToString(),
                    cursor,
                    word.Y,
                    ww,
                    word.Height,
                    false,
                    char.IsWhiteSpace(ch),
                    0, thisWordIndex,
                    HasBox: true));
                cursor += ww;
            }
            prevWordLastChar = word.Text;
        }

        var layout = PageTextLayout.FromChars(
            ocr.PageIndex,
            PageTextSource.Ocr,
            chars,
            ocr.UsedLanguage,
            ocr.RotationAppliedDegrees,
            ocr.TextAngleDegrees,
            isLowQuality: !ocr.TextAngleUsable,
            preserveWordGroups: true);

        return layout;
    }

    /// <summary>同一行相邻 OCR 词之间是否补空格。</summary>
    public static bool ShouldInsertSpace(char prev, char next)
    {
        if (IsCjkChar(prev) && IsCjkChar(next)) return false;
        if (char.IsPunctuation(prev) || char.IsPunctuation(next)) return false;
        return true;
    }

    public static bool IsCjkChar(char c) =>
        (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) ||
        (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF) ||
        (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF);

    public static double CharWeight(char c)
    {
        if (char.IsWhiteSpace(c)) return 0.35;
        if (IsCjkChar(c)) return 1.0;
        if (char.IsPunctuation(c) || char.IsSymbol(c)) return 0.35;
        return 0.55;
    }

    /// <summary>OCR 文本按行拼接为整页文本（行间 \n，行内词间按规则补空格）。</summary>
    public static string BuildOcrText(IReadOnlyList<OcrOverlayWord> words)
    {
        var ordered = words
            .Select((w, i) => (Word: w, Original: i))
            .OrderBy(t => t.Word.LineIndex)
            .ThenBy(t => t.Original)
            .Select(t => t.Word)
            .ToList();

        var sb = new StringBuilder();
        var currentLine = -1;
        string? prev = null;
        foreach (var w in ordered)
        {
            if (w.Text.Length == 0) continue;
            if (currentLine >= 0 && w.LineIndex != currentLine)
            {
                sb.Append('\n');
                prev = null;
            }
            else if (prev is not null && ShouldInsertSpace(prev[^1], w.Text[0]))
            {
                sb.Append(' ');
            }
            sb.Append(w.Text);
            prev = w.Text;
            currentLine = w.LineIndex;
        }
        return sb.ToString();
    }
}
