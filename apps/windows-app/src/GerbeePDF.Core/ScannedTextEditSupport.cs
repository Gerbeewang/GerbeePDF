// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.Concurrent;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace GerbeePDF.Core;

/// <summary>Issue #36 扫描页 OCR 提取附加信息（扫描/混合页标记、低置信度与复杂背景提醒、失败说明）。</summary>
public sealed record ScannedPageEditInfo(
    bool IsScannedPage,
    bool IsMixedPage,
    int OcrLineCount,
    int LowConfidenceCount,
    int ComplexBackgroundCount,
    string? FailureMessage)
{
    public static readonly ScannedPageEditInfo None = new(false, false, 0, 0, 0, null);
}

internal sealed record OcrWordBox(string Text, double X, double Y, double Width, double Height);

internal sealed record OcrTextLine(string Text, double X, double Y, double Width, double Height, double QualityScore, IReadOnlyList<OcrWordBox> Words);

internal sealed record TemplateMask(int W, int H, float[] Pixels, double CapHeightAt100, double NaturalWidthAt100);

internal sealed class StyleEstimate
{
    public string Family = "Arial";
    public bool IsBold;
    public double FontSize = 16;
    public double Kern;
    public double SkewAngleRadians;
    public double[] ColorRgba = [0.15, 0.15, 0.15, 1];
    /// <summary>基线到页面顶部的距离（显示坐标 pt，左上角原点）。</summary>
    public double BaselineYFromTop;
    /// <summary>原墨迹左边缘 X（显示坐标 pt）。</summary>
    public double InkLeftX;
    public double BackgroundComplexity;
}

/// <summary>
/// Windows 扫描件文字编辑引擎（Issue #36）：
/// PDFium 串行渲染（内部持 PdfiumSync 锁）+ Windows 原生 WinRT OCR（中英双语择优合并）+ 字体/字重/字号/字距/颜色/基线估计
/// + 保护表格线的局部纯背景 IDW 字形修复。全程本地离线，不引入任何第三方 OCR/GPL 依赖。
/// </summary>
public static class ScannedTextEditSupport
{
    public const double AnalysisDpi = 300.0;
    public const double PatchDpi = 300.0;

    private static readonly Lazy<bool> OcrAvailableLazy = new(() =>
    {
        try { return OcrEngine.AvailableRecognizerLanguages.Count > 0; }
        catch { return false; }
    });

    public static bool IsOcrAvailable => OcrAvailableLazy.Value;

    private static readonly ConcurrentDictionary<string, TemplateMask?> TemplateCache = new(StringComparer.Ordinal);

    /// <summary>从 PDF 页判断是否存在内嵌图像资源（避免在纯原生文本 PDF 上浪费时间跑 OCR）。</summary>
    public static bool PageContainsRasterImages(string filePath, int pageIndex, string? password)
    {
        try
        {
            using var doc = PdfDocumentOperations.OpenPdfSharp(filePath, PdfDocumentOpenMode.Import, password);
            if (pageIndex < 0 || pageIndex >= doc.PageCount) return false;
            var page = doc.Pages[pageIndex];
            if (page.Elements.GetDictionary("/Resources") is { } res &&
                res.Elements.GetDictionary("/XObject") is { } xobj &&
                xobj.Elements.Keys.Count > 0)
            {
                return true;
            }
        }
        catch
        {
            // 读取资源字典失败时若文本极少仍允许走 OCR
        }
        return false;
    }

    // MARK: WinRT OCR（en-US 与 zh-Hans 并行识别后按行框合并择优）

    internal static async Task<List<OcrTextLine>> RunOcrLinesAsync(RenderedBitmapData bmp, CancellationToken ct = default)
    {
        if (!IsOcrAvailable) return [];

        var languages = new List<string>();
        foreach (var preferred in new[] { "en-US", "zh-Hans" })
        {
            foreach (var l in OcrEngine.AvailableRecognizerLanguages)
            {
                if (l.LanguageTag.StartsWith(preferred, StringComparison.OrdinalIgnoreCase) ||
                    (preferred == "zh-Hans" && l.LanguageTag.StartsWith("zh", StringComparison.OrdinalIgnoreCase)))
                {
                    if (!languages.Contains(l.LanguageTag)) languages.Add(l.LanguageTag);
                    break;
                }
            }
        }
        if (languages.Count == 0 && OcrEngine.AvailableRecognizerLanguages.Count > 0)
        {
            languages.Add(OcrEngine.AvailableRecognizerLanguages[0].LanguageTag);
        }
        if (languages.Count == 0) return [];

        var tightBgra = PackTightBgra(bmp);
        using var softwareBitmap = new SoftwareBitmap(BitmapPixelFormat.Bgra8, bmp.Width, bmp.Height, BitmapAlphaMode.Premultiplied);
        softwareBitmap.CopyFromBuffer(tightBgra.AsBuffer());

        var tasks = languages.Select(async langTag =>
        {
            try
            {
                var engine = OcrEngine.TryCreateFromLanguage(new Language(langTag));
                if (engine == null) return new List<OcrTextLine>();
                var result = await engine.RecognizeAsync(softwareBitmap);
                ct.ThrowIfCancellationRequested();
                var list = new List<OcrTextLine>();
                foreach (var line in result.Lines)
                {
                    var words = line.Words.ToList();
                    if (words.Count == 0 || string.IsNullOrWhiteSpace(line.Text)) continue;
                    double minX = words.Min(w => w.BoundingRect.X);
                    double minY = words.Min(w => w.BoundingRect.Y);
                    double maxX = words.Max(w => w.BoundingRect.X + w.BoundingRect.Width);
                    double maxY = words.Max(w => w.BoundingRect.Y + w.BoundingRect.Height);
                    var cleanText = line.Text.Trim();
                    var wordBoxes = words.Select(w => new OcrWordBox(
                        w.Text,
                        w.BoundingRect.X,
                        w.BoundingRect.Y,
                        Math.Max(1, w.BoundingRect.Width),
                        Math.Max(1, w.BoundingRect.Height))).ToList();
                    list.Add(new OcrTextLine(cleanText, minX, minY, Math.Max(1, maxX - minX), Math.Max(1, maxY - minY), ScoreLineText(cleanText), wordBoxes));
                }
                return list;
            }
            catch
            {
                return new List<OcrTextLine>();
            }
        }).ToList();

        var results = await Task.WhenAll(tasks);
        return MergeOcrResults(results.ToList());
    }

    internal static List<OcrTextLine> RunOcrLines(RenderedBitmapData bmp)
    {
        return RunOcrLinesAsync(bmp).GetAwaiter().GetResult();
    }

    private static byte[] PackTightBgra(RenderedBitmapData bmp)
    {
        int tightStride = bmp.Width * 4;
        if (bmp.Stride == tightStride) return bmp.BgraPixels;
        var outBuf = new byte[tightStride * bmp.Height];
        for (int y = 0; y < bmp.Height; y++)
        {
            Buffer.BlockCopy(bmp.BgraPixels, y * bmp.Stride, outBuf, y * tightStride, tightStride);
        }
        return outBuf;
    }

    /// <summary>识别文本质量评分：奖励清晰字母数字与合理汉字，惩罚中英文混杂产生的乱码符号（如 〕 × ℃ ．）。</summary>
    private static double ScoreLineText(string s)
    {
        int cjk = 0, asciiAlnum = 0, badSymbols = 0, asciiSpaces = 0, fullWidthPunct = 0;
        foreach (var ch in s)
        {
            if (char.IsLetterOrDigit(ch) && ch < 128) asciiAlnum++;
            else if (ch >= 0x4E00 && ch <= 0x9FFF) cjk++;
            else if (ch is '〕' or '×' or '℃' or '．' or '乙' or '⑤') badSymbols++;
            else if (ch == ' ') asciiSpaces++;
            else if (ch is '：' or '，' or '（' or '）' or '＠' || ch == 0xFF0E) fullWidthPunct += 1; // 中文标点允许但轻微降权
        }
        // 半角单词被拆开（如 "TO P"、"Shan hai"）惩罚：空格紧邻单字母
        int splitSingleLetters = 0;
        var tokens = s.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (tokens.Length >= 2)
        {
            for (int i = 0; i < tokens.Length - 1; i++)
            {
                if (tokens[i].Length == 1 && char.IsLetter(tokens[i][0]) && tokens[i + 1].Length >= 1 && char.IsLetter(tokens[i + 1][0]))
                    splitSingleLetters++;
            }
        }

        double score = 100.0 - badSymbols * 25.0 - fullWidthPunct * 8.0 - splitSingleLetters * 12.0;
        // 若存在较多汉字（真实中文行），奖励含汉字的候选
        if (cjk >= 2) score += cjk * 4.0;
        else score += asciiAlnum * 0.4;
        return score;
    }

    private static List<OcrTextLine> MergeOcrResults(List<List<OcrTextLine>> perLang)
    {
        var all = perLang.SelectMany(x => x).OrderByDescending(l => l.QualityScore).ToList();
        var chosen = new List<OcrTextLine>();
        foreach (var cand in all)
        {
            int matchIdx = -1;
            for (int i = 0; i < chosen.Count; i++)
            {
                var c = chosen[i];
                double ix = Math.Max(0, Math.Min(cand.X + cand.Width, c.X + c.Width) - Math.Max(cand.X, c.X));
                double iy = Math.Max(0, Math.Min(cand.Y + cand.Height, c.Y + c.Height) - Math.Max(cand.Y, c.Y));
                double minH = Math.Max(1, Math.Min(cand.Height, c.Height));
                double minW = Math.Max(1, Math.Min(cand.Width, c.Width));
                // 同行判定：垂直重叠 >= 55% 且水平重叠 >= 30%（比 IoU 更稳，不怕框高外扩差异）
                if (iy / minH >= 0.55 && ix / minW >= 0.30)
                {
                    matchIdx = i;
                    break;
                }
            }
            if (matchIdx >= 0)
            {
                var cur = chosen[matchIdx];
                // 文字取质量更高的候选，框取该候选的原生框（避免取并集把相邻细线放大进框高）
                chosen[matchIdx] = cand.QualityScore >= cur.QualityScore ? cand : cur;
            }
            else
            {
                chosen.Add(cand);
            }
        }
        return chosen.OrderBy(l => l.Y).ThenBy(l => l.X).ToList();
    }

    // MARK: 提取与样式估计

    public static List<EditableTextBlock> ExtractScannedBlocks(
        string filePath, int pageIndex, IReadOnlyList<EditableTextBlock> nativeBlocks,
        out ScannedPageEditInfo scanInfo, string? password = null, bool forceOcr = false)
    {
        var pdfBytes = File.ReadAllBytes(filePath);
        var dim = PdfRenderService.GetPageDimensions(pdfBytes, pageIndex, password);
        int nativeChars = nativeBlocks.Sum(b => b.OriginalText.Count(c => !char.IsWhiteSpace(c)));
        bool hasImages = forceOcr || nativeChars < 8 || PageContainsRasterImages(filePath, pageIndex, password);
        if (!hasImages)
        {
            scanInfo = ScannedPageEditInfo.None;
            return [];
        }

        if (!IsOcrAvailable)
        {
            if (nativeChars < 8)
            {
                scanInfo = new ScannedPageEditInfo(true, false, 0, 0, 0,
                    "当前系统未安装可用的离线 OCR 语言包（Windows 设置 → 时间和语言 → 语言和区域 → 添加语言包），无法自动识别扫描文字；仍可使用「添加文字」手动输入。");
                return [];
            }
            scanInfo = ScannedPageEditInfo.None;
            return [];
        }

        // 1. OCR 用 220 DPI 位图（最大边限制 ~2600px，兼顾精度与 WinRT 速度）
        var ocrBmp = PdfRenderService.RenderPageToBgra(pdfBytes, pageIndex, dpi: 200, false, false, 3000, password);
        var ocrLines = RunOcrLines(ocrBmp);
        double scaleX = dim.WidthPt / Math.Max(1, ocrBmp.Width);
        double scaleY = dim.HeightPt / Math.Max(1, ocrBmp.Height);

        // 2. 样式测量用 300 DPI 高清位图
        var styleBmp = PdfRenderService.RenderPageToBgra(pdfBytes, pageIndex, dpi: AnalysisDpi, false, false, 12000, password);
        double sScale = AnalysisDpi / 72.0;

        var blocks = new List<EditableTextBlock>();
        int lowConf = 0, complexBg = 0;

        foreach (var line in ocrLines)
        {
            var dispX = Math.Clamp(line.X * scaleX, 0, Math.Max(0, dim.WidthPt - 2));
            var dispY = Math.Clamp(line.Y * scaleY, 0, Math.Max(0, dim.HeightPt - 2));
            var dispW = Math.Clamp(line.Width * scaleX, 3, dim.WidthPt - dispX);
            var dispH = Math.Clamp(line.Height * scaleY, 3, dim.HeightPt - dispY);
            var rect = new PdfRectPt(dispX, dispY, dispW, dispH);

            if (OverlapsNative(rect, nativeBlocks)) continue;

            var (st, bg, patchRect) = EstimateStyle(line.Text, rect, styleBmp, sScale, dim.HeightPt);
            var charBounds = BuildCharBoundsDisplay(line, rect, scaleX, scaleY, styleBmp, sScale, dim.WidthPt, dim.HeightPt);

            // 用系统已安装字体匹配结果（优先使用模板匹配到的精确族名 + 粗体属性）
            var match = WindowsFontMatcher.Match(st.Family, new PdfFontDescriptorHint(st.Family, st.IsBold ? 262144 : null, null, st.IsBold ? 700 : 400), line.Text);
            var fam = st.Family;
            bool famInstalled = WindowsFontMatcher.AvailableSystemFontFamilies()
                .Any(f => string.Equals(f.FamilyName, fam, StringComparison.OrdinalIgnoreCase));
            if (!famInstalled)
            {
                fam = match.MatchedFamilyName;
            }
            // 选中匹配到的字重（用于 IsModified 判断）
            var effectiveMatch = match with { MatchedFamilyName = fam, IsBold = st.IsBold };

            double pseudoConfidence = Math.Clamp(0.94 - Math.Max(0, (65.0 - line.QualityScore) * 0.01), 0.35, 0.99);
            if (pseudoConfidence < 0.65) lowConf++;
            if (st.BackgroundComplexity > 0.35) complexBg++;

            blocks.Add(new EditableTextBlock
            {
                PageIndex = pageIndex,
                OriginalText = line.Text,
                EditedText = line.Text,
                OriginalBoundsDisplay = rect,
                EditedBoundsDisplay = rect,
                OriginalPdfFontName = fam,
                FontMatch = effectiveMatch,
                SelectedFamilyName = fam,
                IsBold = st.IsBold,
                IsItalic = false,
                OriginalFontSize = st.FontSize,
                FontSize = st.FontSize,
                OriginalColorRgba = st.ColorRgba,
                ColorRgba = [.. st.ColorRgba],
                OriginalBackgroundColorRgba = bg,
                BackgroundColorRgba = [.. bg],
                IsNewBlock = false,
                IsDeleted = false,
                IsScannedBlock = true,
                OcrConfidence = pseudoConfidence,
                OriginalBaselineYFromTop = st.BaselineYFromTop,
                OriginalInkLeftX = st.InkLeftX,
                CharacterSpacing = st.Kern,
                OriginalCharacterSpacing = st.Kern,
                SkewAngleRadians = st.SkewAngleRadians,
                BackgroundComplexity = st.BackgroundComplexity,
                ErasePatchRect = patchRect,
                OcrCharBoundsDisplay = charBounds
            });
        }

        blocks.Sort((a, b) =>
        {
            double yDiff = a.OriginalBoundsDisplay.Y - b.OriginalBoundsDisplay.Y;
            if (Math.Abs(yDiff) > Math.Max(6, a.FontSize * 0.6)) return yDiff.CompareTo(0);
            return a.OriginalBoundsDisplay.X.CompareTo(b.OriginalBoundsDisplay.X);
        });

        bool isScanned = nativeChars < 8;
        bool isMixed = !isScanned && blocks.Count > 0;
        scanInfo = new ScannedPageEditInfo(
            isScanned,
            isMixed,
            blocks.Count,
            lowConf,
            complexBg,
            blocks.Count == 0 && nativeChars < 8
                ? "未在当前页识别到可编辑文字（可能是纯图形/空白页或扫描分辨率过低）。可使用上方「添加文字」手动插入。"
                : null);
        return blocks;
    }

    private static bool OverlapsNative(PdfRectPt r, IReadOnlyList<EditableTextBlock> nativeBlocks)
    {
        foreach (var b in nativeBlocks)
        {
            var nb = b.OriginalBoundsDisplay;
            double ix = Math.Max(0, Math.Min(r.X + r.Width, nb.X + nb.Width) - Math.Max(r.X, nb.X));
            double iy = Math.Max(0, Math.Min(r.Y + r.Height, nb.Y + nb.Height) - Math.Max(r.Y, nb.Y));
            double inter = ix * iy;
            double smaller = Math.Min(r.Width * r.Height, nb.Width * nb.Height);
            if (smaller > 0 && inter / smaller > 0.2) return true;
            if (r.X + r.Width / 2 >= nb.X - 3 && r.X + r.Width / 2 <= nb.X + nb.Width + 3 &&
                r.Y + r.Height / 2 >= nb.Y - 3 && r.Y + r.Height / 2 <= nb.Y + nb.Height + 3)
            {
                return true;
            }
        }
        return false;
    }

    // MARK: 纯删除字符级定位与局部修复范围计算（任务 2：仅删字不改其余原字）

    /// <summary>兼容程序化直接赋值：仅在子序列映射唯一时接受，AAA → AA 不猜删首还是删尾。</summary>
    internal static List<int>? TryMapUnambiguousDeletion(string original, string edited)
    {
        if (edited.Length > original.Length) return null;
        var left = new int[edited.Length];
        var right = new int[edited.Length];
        int oi = 0;
        for (int i = 0; i < edited.Length; i++)
        {
            while (oi < original.Length && original[oi] != edited[i]) oi++;
            if (oi >= original.Length) return null;
            left[i] = oi++;
        }
        oi = original.Length - 1;
        for (int i = edited.Length - 1; i >= 0; i--)
        {
            while (oi >= 0 && original[oi] != edited[i]) oi--;
            if (oi < 0) return null;
            right[i] = oi--;
        }
        if (!left.SequenceEqual(right)) return null;
        var retained = left.ToHashSet();
        var starts = StringInfo.ParseCombiningCharacters(original);
        for (int n = 0; n < starts.Length; n++)
        {
            int start = starts[n], end = n + 1 < starts.Length ? starts[n + 1] : original.Length;
            int kept = Enumerable.Range(start, end - start).Count(retained.Contains);
            if (kept != 0 && kept != end - start) return null;
        }
        return left.ToList();
    }

    /// <summary>非交互兼容接口；歧义重复字必须由 ReplaceTextInUtf16Range 提供真实范围。</summary>
    public static List<(int Start, int End)>? ComputePureDeletionRanges(string original, string edited)
    {
        if (original.Length == 0 || edited.Length >= original.Length) return null;
        var map = TryMapUnambiguousDeletion(original, edited);
        if (map is null) return null;
        var kept = map.ToHashSet();
        var deleted = new List<(int, int)>();
        int start = -1;
        for (int i = 0; i <= original.Length; i++)
        {
            if (i < original.Length && !kept.Contains(i)) { if (start < 0) start = i; }
            else if (start >= 0) { deleted.Add((start, i)); start = -1; }
        }
        return deleted;
    }

    /// <summary>重绘字的统一几何；每个 grapheme 的框重复到所有 UTF16 单元，预览/metadata/隐藏层共用。</summary>
    public static IReadOnlyList<PdfRectPt> LayoutCurrentCharacterBounds(EditableTextBlock block)
    {
        var boxes = new List<PdfRectPt>(block.EditedText.Length);
        double size = Math.Clamp(block.FontSize, 4, 240);
        double x = block.OriginalInkLeftX + block.EditedBoundsDisplay.X - block.OriginalBoundsDisplay.X - size * 0.04;
        double baseline = block.OriginalBaselineYFromTop + block.EditedBoundsDisplay.Y - block.OriginalBoundsDisplay.Y;
        if (baseline <= 0) baseline = block.EditedBoundsDisplay.Y + size;
        var tf = new Typeface(new FontFamily(block.SelectedFamilyName), block.IsItalic ? FontStyles.Italic : FontStyles.Normal,
            block.IsBold ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
        var e = StringInfo.GetTextElementEnumerator(block.EditedText);
        while (e.MoveNext())
        {
            string text = e.GetTextElement();
            if (text is "\r" or "\n" or "\r\n") { x = block.EditedBoundsDisplay.X; baseline += size * 1.2; }
            var ft = new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, size, Brushes.Black, 1.0);
            double width = Math.Max(0.1, ft.WidthIncludingTrailingWhitespace);
            double skewY = Math.Tan(block.SkewAngleRadians) * (x - block.OriginalInkLeftX);
            var rect = new PdfRectPt(x, baseline - ft.Baseline + skewY, width, Math.Max(1, ft.Height));
            for (int i = 0; i < text.Length; i++) boxes.Add(rect);
            x += width + block.CharacterSpacing;
        }
        return boxes;
    }

    /// <summary>计算纯删除编辑需要局部背景修复的矩形列表（严格避让邻近未删字符像素）。</summary>
    public static List<PdfRectPt> ComputePureDeletionPatchRects(EditableTextBlock block, double pageWidthPt, double pageHeightPt)
    {
        var ranges = block.GetDeletedOriginalUtf16Ranges();
        if (ranges.Count == 0) return [];
        if (!block.HasValidOriginalCharacterBounds)
            throw new PdfEngineException("扫描文字缺少可靠的字符位置，不能安全地只擦除选中字。请重新识别此页后再试。");

        var charBoxes = block.OcrCharBoundsDisplay;
        int n = block.OriginalText.Length;
        var result = new List<PdfRectPt>();
        var deletedUnits = ranges.SelectMany(r => Enumerable.Range(r.Start, r.End - r.Start)).ToHashSet();
        foreach (var (start, end) in ranges)
        {
            // 删空格只更新文字映射，不生成会伤到两侧字形的视觉补丁。
            if (Enumerable.Range(start, end - start).All(i => char.IsWhiteSpace(block.OriginalText[i]))) continue;
            double minX = double.MaxValue, minY = double.MaxValue, maxX = double.MinValue, maxY = double.MinValue;
            for (int i = start; i < end && i < charBoxes.Count; i++)
            {
                var b = charBoxes[i];
                if (b.Width <= 0 || b.Height <= 0) continue;
                minX = Math.Min(minX, b.X);
                minY = Math.Min(minY, b.Y);
                maxX = Math.Max(maxX, b.X + b.Width);
                maxY = Math.Max(maxY, b.Y + b.Height);
            }
            if (maxX <= minX || maxY <= minY) continue;

            // 显示坐标上的文字方向不一定左到右（/Rotate 90/180/270 后可竖排或反向）；按几何避让所有存活字。
            var first = charBoxes[0];
            var last = charBoxes[^1];
            bool vertical = Math.Abs(last.Y + last.Height / 2 - first.Y - first.Height / 2)
                > Math.Abs(last.X + last.Width / 2 - first.X - first.Width / 2);
            double x0 = Math.Max(0, vertical ? Math.Min(minX, block.OriginalBoundsDisplay.X) - 2.5 : minX - 1.2);
            double x1 = Math.Min(pageWidthPt, vertical ? Math.Max(maxX, block.OriginalBoundsDisplay.X + block.OriginalBoundsDisplay.Width) + 2.5 : maxX + 1.2);
            double y0 = Math.Max(0, vertical ? minY - 1.2 : Math.Min(minY, block.OriginalBoundsDisplay.Y) - 2.5);
            double y1 = Math.Min(pageHeightPt, vertical ? maxY + 1.2 : Math.Max(maxY, block.OriginalBoundsDisplay.Y + block.OriginalBoundsDisplay.Height) + 2.5);
            for (int i = 0; i < n; i++)
            {
                if (deletedUnits.Contains(i) || char.IsWhiteSpace(block.OriginalText[i])) continue;
                var kept = charBoxes[i];
                if (vertical)
                {
                    if (kept.X >= x1 || kept.X + kept.Width <= x0) continue;
                    if (kept.Y + kept.Height <= minY + 0.1) y0 = Math.Max(y0, kept.Y + kept.Height + 0.35);
                    else if (kept.Y >= maxY - 0.1) y1 = Math.Min(y1, kept.Y - 0.35);
                    else throw new PdfEngineException("扫描字符框与存活文字重叠，无法保证仅擦除选中字；请重新识别此页后再试。");
                }
                else
                {
                    if (kept.Y >= y1 || kept.Y + kept.Height <= y0) continue;
                    if (kept.X + kept.Width <= minX + 0.1) x0 = Math.Max(x0, kept.X + kept.Width + 0.35);
                    else if (kept.X >= maxX - 0.1) x1 = Math.Min(x1, kept.X - 0.35);
                    else throw new PdfEngineException("扫描字符框与存活文字重叠，无法保证仅擦除选中字；请重新识别此页后再试。");
                }
            }
            if (x1 <= x0 + 0.1 || y1 <= y0 + 0.1)
                throw new PdfEngineException("扫描字符框与存活文字重叠，无法保证仅擦除选中字；请重新识别此页后再试。");
            result.Add(new PdfRectPt(x0, y0, x1 - x0, y1 - y0));
        }
        return result;
    }

    /// <summary>结合 WinRT OcrWord 词框与 300 DPI 列墨迹投影，生成与 line.Text 逐字符对齐的显示坐标框。</summary>
    private static List<PdfRectPt> BuildCharBoundsDisplay(
        OcrTextLine line, PdfRectPt lineRect, double scaleX, double scaleY,
        RenderedBitmapData styleBmp, double sScale, double pageWidthPt, double pageHeightPt)
    {
        string text = line.Text;
        int n = text.Length;
        if (n == 0) return [];
        var boxes = new PdfRectPt?[n];

        int cursor = 0;
        foreach (var word in line.Words)
        {
            if (string.IsNullOrEmpty(word.Text)) continue;
            int idx = text.IndexOf(word.Text, cursor, StringComparison.Ordinal);
            if (idx < 0) idx = text.IndexOf(word.Text.Trim(), cursor, StringComparison.Ordinal);
            if (idx < 0) continue;

            double wx = Math.Clamp(word.X * scaleX, 0, Math.Max(0, pageWidthPt - 1));
            double wy = Math.Clamp(word.Y * scaleY, 0, Math.Max(0, pageHeightPt - 1));
            double ww = Math.Clamp(word.Width * scaleX, 1, pageWidthPt - wx);
            double wh = Math.Clamp(word.Height * scaleY, 1, pageHeightPt - wy);
            var wordRect = new PdfRectPt(wx, wy, ww, wh);
            var slices = SliceWordIntoCharBoxes(word.Text, wordRect, styleBmp, sScale);
            for (int k = 0; k < slices.Count && idx + k < n; k++)
            {
                boxes[idx + k] = slices[k];
            }
            cursor = idx + word.Text.Length;
        }

        // 填补空格或未对齐字符框（按左右邻近字符插值）
        var result = new List<PdfRectPt>(n);
        double avgW = lineRect.Width / Math.Max(1, n);
        for (int i = 0; i < n; i++)
        {
            if (boxes[i] is { } b) { result.Add(b); continue; }
            double leftX = lineRect.X + i * avgW;
            double rightX = Math.Min(lineRect.X + lineRect.Width, leftX + avgW);
            for (int l = i - 1; l >= 0; l--) if (boxes[l] is { } lb) { leftX = lb.X + lb.Width; break; }
            for (int r = i + 1; r < n; r++) if (boxes[r] is { } rb) { rightX = rb.X; break; }
            if (rightX <= leftX) rightX = leftX + Math.Max(1.0, avgW * 0.5);
            result.Add(new PdfRectPt(leftX, lineRect.Y, Math.Max(0.5, rightX - leftX), lineRect.Height));
        }
        // surrogate / 组合字符 / ZWJ 簇共享一个框，禁止后续选区或补丁拆开同一个字形。
        var elementStarts = StringInfo.ParseCombiningCharacters(text);
        for (int i = 0; i < elementStarts.Length; i++)
        {
            int start = elementStarts[i], end = i + 1 < elementStarts.Length ? elementStarts[i + 1] : n;
            if (end - start <= 1) continue;
            double x0 = result.Skip(start).Take(end - start).Min(r => r.X);
            double y0 = result.Skip(start).Take(end - start).Min(r => r.Y);
            double x1 = result.Skip(start).Take(end - start).Max(r => r.X + r.Width);
            double y1 = result.Skip(start).Take(end - start).Max(r => r.Y + r.Height);
            var union = new PdfRectPt(x0, y0, x1 - x0, y1 - y0);
            for (int j = start; j < end; j++) result[j] = union;
        }
        return result;
    }

    private static List<PdfRectPt> SliceWordIntoCharBoxes(string wordText, PdfRectPt wordRect, RenderedBitmapData styleBmp, double sScale)
    {
        int m = wordText.Length;
        if (m <= 1) return [wordRect];

        var weights = new double[m];
        double totalW = 0;
        for (int i = 0; i < m; i++)
        {
            char ch = wordText[i];
            weights[i] = ch is 'i' or 'l' or 'I' or '.' or ',' or ':' or ';' or '!' or '\'' ? 0.45
                : (ch is 'W' or 'M' or 'w' or 'm' ? 1.35 : (ch >= 0x4E00 ? 1.45 : 1.0));
            totalW += weights[i];
        }

        // 在 300 DPI 位图上计算单词区域内的列墨迹投影，微调切分边界到墨迹谷底，避免切在字形正中
        int pxX0 = Math.Clamp((int)Math.Floor(wordRect.X * sScale), 0, Math.Max(0, styleBmp.Width - 1));
        int pxY0 = Math.Clamp((int)Math.Floor(wordRect.Y * sScale), 0, Math.Max(0, styleBmp.Height - 1));
        int pxW = Math.Clamp((int)Math.Ceiling(wordRect.Width * sScale), 1, styleBmp.Width - pxX0);
        int pxH = Math.Clamp((int)Math.Ceiling(wordRect.Height * sScale), 1, styleBmp.Height - pxY0);
        var colInk = new int[pxW];
        var px = styleBmp.BgraPixels;
        for (int x = 0; x < pxW; x++)
        {
            int cnt = 0;
            for (int y = 0; y < pxH; y++)
            {
                int o = (pxY0 + y) * styleBmp.Stride + (pxX0 + x) * 4;
                int lum = (px[o + 2] * 299 + px[o + 1] * 587 + px[o] * 114) / 1000;
                if (lum < 185) cnt++;
            }
            colInk[x] = cnt;
        }

        var cuts = new double[m + 1];
        cuts[0] = 0;
        cuts[m] = pxW;
        double acc = 0;
        for (int i = 1; i < m; i++)
        {
            acc += weights[i - 1];
            int expected = (int)Math.Round(pxW * (acc / totalW));
            int searchRad = Math.Max(2, (int)Math.Round(pxW * 0.25 / m));
            int lo = Math.Clamp(expected - searchRad, (int)cuts[i - 1] + 1, Math.Max((int)cuts[i - 1] + 1, pxW - (m - i)));
            int hi = Math.Clamp(expected + searchRad, lo, Math.Max(lo, pxW - (m - i)));
            int bestX = expected;
            int bestVal = int.MaxValue;
            for (int cx = lo; cx <= hi; cx++)
            {
                int v = colInk[Math.Clamp(cx, 0, pxW - 1)];
                if (v < bestVal || (v == bestVal && Math.Abs(cx - expected) < Math.Abs(bestX - expected)))
                {
                    bestVal = v;
                    bestX = cx;
                }
            }
            cuts[i] = bestX;
        }

        var list = new List<PdfRectPt>(m);
        for (int i = 0; i < m; i++)
        {
            double x0 = wordRect.X + cuts[i] / Math.Max(1.0, pxW) * wordRect.Width;
            double x1 = wordRect.X + cuts[i + 1] / Math.Max(1.0, pxW) * wordRect.Width;
            list.Add(new PdfRectPt(x0, wordRect.Y, Math.Max(0.5, x1 - x0), wordRect.Height));
        }
        return list;
    }

    /// <summary>识别 8-连通域中的细长微倾横线；擦除补丁还须以端点检查框外连续延伸，样式估计仍仅按跨度/厚度过滤。</summary>
    private static bool[] DetectTiltedHorizontalRules(bool[] cand, int w, int h,
        Func<int, int, int, int, bool>? extendsOutside = null)
    {
        var ruleMask = new bool[w * h];
        var visited = new bool[w * h];
        int minSpan = Math.Max(90, (int)(w * 0.30));
        if (extendsOutside is not null) minSpan = Math.Min(w, minSpan); // 单字宽补丁也必须保留贯穿且框外连通的微倾真线。
        var stack = new Stack<int>();
        var comp = new List<int>();
        var colMinY = new Dictionary<int, int>();
        var colMaxY = new Dictionary<int, int>();

        for (int start = 0; start < w * h; start++)
        {
            if (!cand[start] || visited[start]) continue;
            visited[start] = true;
            comp.Clear();
            colMinY.Clear();
            colMaxY.Clear();
            stack.Push(start);
            int minX = w, maxX = -1;
            while (stack.Count > 0)
            {
                int cur = stack.Pop();
                comp.Add(cur);
                int cx = cur % w, cy = cur / w;
                if (cx < minX) minX = cx;
                if (cx > maxX) maxX = cx;
                if (!colMinY.TryGetValue(cx, out int ly) || cy < ly) colMinY[cx] = cy;
                if (!colMaxY.TryGetValue(cx, out int hy) || cy > hy) colMaxY[cx] = cy;
                for (int dy = -1; dy <= 1; dy++)
                {
                    int ny = cy + dy;
                    if (ny < 0 || ny >= h) continue;
                    for (int dx = -1; dx <= 1; dx++)
                    {
                        if (dx == 0 && dy == 0) continue;
                        int nx = cx + dx;
                        if (nx < 0 || nx >= w) continue;
                        int ni = ny * w + nx;
                        if (cand[ni] && !visited[ni]) { visited[ni] = true; stack.Push(ni); }
                    }
                }
            }
            int spanX = maxX - minX + 1;
            if (spanX < minSpan || colMinY.Count == 0) continue;
            var thicks = new List<int>(colMinY.Count);
            foreach (var kv in colMinY) thicks.Add(colMaxY[kv.Key] - kv.Value + 1);
            thicks.Sort();
            int medThick = thicks[thicks.Count / 2];
            int leftY = (colMinY[minX] + colMaxY[minX]) / 2;
            int rightY = (colMinY[maxX] + colMaxY[maxX]) / 2;
            if (medThick <= 14 && (extendsOutside is null || extendsOutside(minX, leftY, maxX, rightY)))
            {
                foreach (int idx in comp)
                {
                    int cx = idx % w;
                    if (colMaxY[cx] - colMinY[cx] + 1 <= 16) ruleMask[idx] = true;
                }
            }
        }
        return ruleMask;
    }

    private static (StyleEstimate style, double[] bgRgba, PdfRectPt patchRect) EstimateStyle(
        string text, PdfRectPt rect, RenderedBitmapData canvas, double scale, double pageHeightPt)
    {
        int pitch = canvas.Stride;
        var px = canvas.BgraPixels;
        int padXPx = 12, padYPx = 10;
        int pxX0 = Math.Max(0, (int)Math.Round(rect.X * scale) - padXPx);
        int pxY0 = Math.Max(0, (int)Math.Round(rect.Y * scale) - padYPx);
        int pxW = Math.Max(2, Math.Min(canvas.Width - pxX0, (int)Math.Round(rect.Width * scale) + padXPx * 2));
        int pxH = Math.Max(2, Math.Min(canvas.Height - pxY0, (int)Math.Round(rect.Height * scale) + padYPx * 2));

        var lums = new int[pxW * pxH];
        for (int y = 0; y < pxH; y++)
        {
            int row = (pxY0 + y) * pitch + pxX0 * 4;
            for (int x = 0; x < pxW; x++)
            {
                int o = row + x * 4;
                lums[y * pxW + x] = (px[o + 2] * 299 + px[o + 1] * 587 + px[o] * 114) / 1000;
            }
        }
        var sorted = (int[])lums.Clone();
        Array.Sort(sorted);
        int bgL = sorted[Math.Min(sorted.Length - 1, (int)(sorted.Length * 0.8))];
        int inkTh = Math.Max(35, bgL - 55);
        var m = new bool[pxW * pxH];
        for (int i = 0; i < m.Length; i++) m[i] = lums[i] < inkTh;

        // 去水平与微倾表格横线
        var cleaned = (bool[])m.Clone();
        for (int y = 0; y < pxH; y++)
        {
            int x = 0;
            while (x < pxW)
            {
                if (m[y * pxW + x])
                {
                    int e = x;
                    while (e < pxW && m[y * pxW + e]) e++;
                    if (e - x >= Math.Max(40, pxW * 38 / 100))
                    {
                        for (int xx = x; xx < e; xx++) cleaned[y * pxW + xx] = false;
                    }
                    x = e;
                }
                else x++;
            }
        }
        var tiltedRules = DetectTiltedHorizontalRules(cleaned, pxW, pxH);
        for (int i = 0; i < cleaned.Length; i++) if (tiltedRules[i]) cleaned[i] = false;

        // 8-连通域：剔除噪点、整高竖表格线与贴边邻行碎片，同时收集字形连通域用于线性回归行倾斜角
        var visited = new bool[pxW * pxH];
        var comps = new List<(List<int> pixels, int minX, int maxX, int minY, int maxY)>();
        for (int start = 0; start < pxW * pxH; start++)
        {
            if (!cleaned[start] || visited[start]) continue;
            visited[start] = true;
            var stack = new Stack<int>();
            stack.Push(start);
            var pix = new List<int>();
            int lX = pxW, rX = -1, tY = pxH, bY = -1;
            while (stack.Count > 0)
            {
                int cur = stack.Pop();
                pix.Add(cur);
                int cx = cur % pxW, cy = cur / pxW;
                if (cx < lX) lX = cx; if (cx > rX) rX = cx;
                if (cy < tY) tY = cy; if (cy > bY) bY = cy;
                for (int dy = -1; dy <= 1; dy++)
                {
                    int ny = cy + dy;
                    if (ny < 0 || ny >= pxH) continue;
                    for (int dx = -1; dx <= 1; dx++)
                    {
                        if (dx == 0 && dy == 0) continue;
                        int nx = cx + dx;
                        if (nx < 0 || nx >= pxW) continue;
                        int ni = ny * pxW + nx;
                        if (cleaned[ni] && !visited[ni]) { visited[ni] = true; stack.Push(ni); }
                    }
                }
            }
            comps.Add((pix, lX, rX, tY, bY));
        }

        var filtered = new bool[pxW * pxH];
        var keptGlyphComps = new List<(double cx, double botY, int h)>();
        int maxArea = comps.Count > 0 ? comps.Max(c => c.pixels.Count) : 10;
        foreach (var c in comps)
        {
            if (c.pixels.Count < Math.Max(3, maxArea / 150)) continue;
            bool fullBar = (c.maxY - c.minY) >= (int)(pxH * 0.88) && (c.minY <= 2 || c.maxY >= pxH - 3);
            if (fullBar) continue;
            // 剔除贴顶/贴底的相邻行文字碎片，避免拉偏倾斜角与基线
            bool edgeNeighbor = (c.minY == 0 && c.maxY < pxH * 0.35) || (c.maxY == pxH - 1 && c.minY > pxH * 0.65);
            if (edgeNeighbor) continue;
            foreach (var p in c.pixels) filtered[p] = true;
            int gh = c.maxY - c.minY + 1;
            if (gh >= 6 && c.maxX - c.minX + 1 >= 2)
            {
                keptGlyphComps.Add(((c.minX + c.maxX) * 0.5, c.maxY, gh));
            }
        }
        if (!filtered.Any(x => x)) filtered = cleaned;

        // 字形连通域线性回归行倾斜角（限制在 ±3.5° 以内）
        double skewAngleRadians = 0;
        if (keptGlyphComps.Count >= 3)
        {
            double spanX = keptGlyphComps.Max(g => g.cx) - keptGlyphComps.Min(g => g.cx);
            if (spanX >= pxW * 0.30)
            {
                double meanX = keptGlyphComps.Average(g => g.cx);
                double meanY = keptGlyphComps.Average(g => g.botY);
                double num = 0, den = 0;
                foreach (var g in keptGlyphComps)
                {
                    double dx = g.cx - meanX;
                    num += dx * (g.botY - meanY);
                    den += dx * dx;
                }
                if (den > 1.0)
                {
                    double slope = num / den;
                    double angle = Math.Atan(slope);
                    const double maxSkew = 3.5 * Math.PI / 180.0;
                    if (Math.Abs(angle) > 0.002)
                    {
                        skewAngleRadians = Math.Clamp(angle, -maxSkew, maxSkew);
                    }
                }
            }
        }

        // 逐像素去倾斜拉平后再测精确基线与字身高度（修复长行轻微倾斜导致的字号塌缩）
        bool[] measureMask = filtered;
        if (Math.Abs(skewAngleRadians) > 0.002)
        {
            var deskewed = new bool[pxW * pxH];
            double tanA = Math.Tan(skewAngleRadians);
            double midX = pxW * 0.5;
            for (int y = 0; y < pxH; y++)
            {
                for (int x = 0; x < pxW; x++)
                {
                    if (!filtered[y * pxW + x]) continue;
                    int ny = (int)Math.Round(y - tanA * (x - midX));
                    if (ny >= 0 && ny < pxH) deskewed[ny * pxW + x] = true;
                }
            }
            if (deskewed.Any(v => v)) measureMask = deskewed;
        }

        int minX = pxW, maxX = -1, minY = pxH, maxY = -1;
        for (int y = 0; y < pxH; y++)
            for (int x = 0; x < pxW; x++)
                if (measureMask[y * pxW + x])
                {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                }

        if (maxX < minX)
        {
            var fallback = new StyleEstimate
            {
                FontSize = Math.Max(8, rect.Height * 0.72),
                BaselineYFromTop = rect.Y + rect.Height * 0.78,
                InkLeftX = rect.X,
                SkewAngleRadians = skewAngleRadians,
                BackgroundComplexity = 0.1
            };
            return (fallback, SampleBg(canvas, rect, scale), MakePatchRect(rect, pageHeightPt, rect.X + Math.Max(1.0, rect.Width + 10000)));
        }

        // 基线：去倾斜后每列自上而下第一段连续墨迹（容许 <= 2px 抗锯齿断点）的底部 72% 分位
        int r1 = minY;
        for (int y = minY; y <= maxY; y++)
        {
            int c = 0;
            for (int x = minX; x <= maxX; x++) if (measureMask[y * pxW + x]) c++;
            if (c >= 2) r1 = y;
        }
        var bottoms = new List<int>();
        for (int x = minX; x <= maxX; x++)
        {
            int y = minY;
            while (y <= r1 && !measureMask[y * pxW + x]) y++;
            if (y > r1) continue;
            int lastInkY = y, gap = 0;
            for (int yy = y + 1; yy <= r1; yy++)
            {
                if (measureMask[yy * pxW + x]) { lastInkY = yy; gap = 0; }
                else { gap++; if (gap > 2) break; }
            }
            bottoms.Add(lastInkY);
        }
        bottoms.Sort();
        int baselinePx = bottoms.Count > 0 ? bottoms[Math.Min(bottoms.Count - 1, (int)(bottoms.Count * 0.72))] : maxY;

        // 字身带顶：从基线向上扫描行投影，连续 4 行墨迹数低于峰值 12% 处为字身带上沿
        int rowSpan = Math.Max(1, baselinePx - minY + 1);
        var rowInk = new int[rowSpan];
        for (int y = 0; y < rowSpan; y++)
        {
            int c = 0;
            for (int x = minX; x <= maxX; x++) if (measureMask[(minY + y) * pxW + x]) c++;
            rowInk[y] = c;
        }
        int peakRow = rowInk.Length > 0 ? rowInk.Max() : 1;
        int inkCut = Math.Max(2, (int)(peakRow * 0.12));
        int topOffset = 0, gapRows = 0;
        for (int idx = rowInk.Length - 1; idx >= 0; idx--)
        {
            if (rowInk[idx] < inkCut)
            {
                gapRows++;
                if (gapRows >= 4) break;
            }
            else { gapRows = 0; topOffset = (rowInk.Length - 1) - idx; }
        }
        int firstRowY = Math.Max(minY, baselinePx - Math.Max(2, topOffset));
        int capPx = Math.Max(2, baselinePx - firstRowY + 1);
        int tw = Math.Max(1, maxX - minX + 1);
        int th = capPx;

        // 字色取 20%~55% 分位暗像素均值（避免扫描噪点过黑或边缘泛白）
        int inkCount = 0;
        var darkPix = new List<(int lum, byte r, byte g, byte b)>();
        for (int y = 0; y < pxH; y++)
        {
            for (int x = minX; x <= maxX; x++)
            {
                if (!filtered[y * pxW + x]) continue;
                inkCount++;
                int o = (pxY0 + y) * pitch + (pxX0 + x) * 4;
                int r = px[o + 2], g = px[o + 1], b = px[o];
                darkPix.Add(((r * 299 + g * 587 + b * 114) / 1000, (byte)r, (byte)g, (byte)b));
            }
        }
        darkPix.Sort((a, b) => a.lum.CompareTo(b.lum));
        int iStart = Math.Min(darkPix.Count - 1, Math.Max(0, (int)(darkPix.Count * 0.20)));
        int iEnd = Math.Min(darkPix.Count, Math.Max(iStart + 1, (int)(darkPix.Count * 0.55)));
        double sr = 0, sg = 0, sb = 0;
        int sampleN = Math.Max(1, iEnd - iStart);
        for (int i = iStart; i < iEnd; i++) { sr += darkPix[i].r; sg += darkPix[i].g; sb += darkPix[i].b; }
        var colorRgba = darkPix.Count > 0
            ? new[] { sr / sampleN / 255.0, sg / sampleN / 255.0, sb / sampleN / 255.0, 1.0 }
            : new[] { 0.15, 0.15, 0.15, 1.0 };

        // 背景复杂度（彩色像素 + 局部杂色）
        int chromatic = 0, sampled = 0;
        for (int i = 0; i < pxW * pxH; i += 3)
        {
            if (filtered[i] || lums[i] > bgL - 25) continue;
            int x = i % pxW, y = i / pxW;
            int o = (pxY0 + y) * pitch + (pxX0 + x) * 4;
            int r = px[o + 2], g = px[o + 1], b = px[o];
            if (Math.Max(r, Math.Max(g, b)) - Math.Min(r, Math.Min(g, b)) > 22 && Math.Max(r, Math.Max(g, b)) > 60) chromatic++;
            sampled++;
        }
        double colorRatio = sampled > 20 ? (double)chromatic / sampled : 0;
        int noisy = 0;
        for (int i = 0; i < sorted.Length; i++) if (sorted[i] >= inkTh && sorted[i] < bgL - 18) noisy++;
        double noiseRatio = (double)noisy / Math.Max(1, sorted.Length);
        double complexity = Math.Clamp(Math.Max(0, colorRatio * 1.5 + noiseRatio * 1.2), 0, 1);

        bool hasCjk = text.Any(c => c >= 0x4E00 && c <= 0x9FFF);
        var candFamilies = hasCjk
            ? new[] { "Microsoft YaHei", "DengXian", "SimHei", "SimSun", "Arial" }
            : new[] { "Arial", "Segoe UI", "Calibri", "Tahoma", "Times New Roman", "Georgia" };

        var targetMask = ExtractSubMask(measureMask, pxW, minX, firstRowY, tw, th);
        var targetNorm = ResizeMask(targetMask, tw, th, Math.Clamp((int)Math.Round((double)tw * 32 / th), 4, 900), 32);

        // 若存在倾斜角，将去倾斜中心基线换算回左端 minX 处的实际基线 Y
        double leftBaselinePx = baselinePx + Math.Tan(skewAngleRadians) * (minX - pxW * 0.5);
        double capHApprox = capPx / scale; // pt
        double bestScore = -10;
        var best = new StyleEstimate
        {
            Family = "Arial",
            IsBold = false,
            FontSize = Math.Max(6, Math.Min(120, capHApprox / 0.72 * 0.95)),
            Kern = 0,
            SkewAngleRadians = skewAngleRadians,
            ColorRgba = colorRgba,
            BaselineYFromTop = (pxY0 + leftBaselinePx + 1) / scale,
            InkLeftX = (pxX0 + minX) / scale,
            BackgroundComplexity = complexity
        };

        foreach (var family in candFamilies)
        {
            // 预检系统是否有该字体
            var famCheck = WindowsFontMatcher.AvailableSystemFontFamilies()
                .FirstOrDefault(f => string.Equals(f.FamilyName, family, StringComparison.OrdinalIgnoreCase));
            if (famCheck == null) continue;

            foreach (var isBold in new[] { false, true })
            {
                var tpl = GetTemplate(text, family, isBold);
                if (tpl == null) continue;
                double tplScalePx = capPx / Math.Max(1.0, tpl.H);
                double tplExpectedPxW = tpl.W * tplScalePx;
                double widthRatio = tw / Math.Max(1.0, tplExpectedPxW);
                double widthDev = Math.Abs(Math.Log(Math.Max(0.2, widthRatio)));
                double widthPenalty = Math.Min(1.2, widthDev) * 0.42;

                var (iou, td) = CompareMasks(targetNorm, targetNorm.Length / 32, 32, tpl, capPx);
                double thicknessPenalty = td > 0.012 ? td * 6.5 : -td * 2.2;
                double sansPrior = family is "Times New Roman" or "Georgia" ? -0.16 : (family is "Arial" or "Segoe UI" ? 0.03 : 0);
                double score = iou - widthPenalty - thicknessPenalty + sansPrior;
                if (score > bestScore)
                {
                    bestScore = score;
                    double fs = Math.Min(capPx / scale * (100.0 / Math.Max(8.0, tpl.H)) * 0.96, rect.Height * 1.15);
                    fs = Math.Clamp(fs, 5, 180);
                    // 字宽交叉校验字距
                    double kern = ComputeKern(text, family, isBold, fs, tw / scale);
                    kern = Math.Clamp(kern, -fs * 0.025, fs * 0.06);

                    best = new StyleEstimate
                    {
                        Family = family,
                        IsBold = isBold,
                        FontSize = fs,
                        Kern = kern,
                        SkewAngleRadians = skewAngleRadians,
                        ColorRgba = colorRgba,
                        BaselineYFromTop = (pxY0 + leftBaselinePx + 1) / scale,
                        InkLeftX = (pxX0 + minX) / scale,
                        BackgroundComplexity = complexity
                    };
                }
            }
        }
        _ = inkCount;
        return (best, SampleBg(canvas, rect, scale), MakePatchRect(rect, pageHeightPt, rect.X + Math.Max(1.0, rect.Width + 10000)));
    }

    private static float[] ExtractSubMask(bool[] src, int srcW, int x0, int y0, int w, int h)
    {
        var outF = new float[w * h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
                outF[y * w + x] = src[(y0 + y) * srcW + (x0 + x)] ? 1f : 0f;
        return outF;
    }

    private static double ComputeKern(string text, string family, bool bold, double size, double inkWidthPt)
    {
        // 用平均字宽近似（Arial 拉丁字符平均 advance 约为 0.52*size，空格 0.28*size）
        double naturalApprox = 0;
        foreach (var ch in text)
        {
            naturalApprox += ch == ' ' ? size * 0.28 : (ch >= 0x4E00 ? size : size * (bold ? 0.56 : 0.52));
        }
        return (inkWidthPt - naturalApprox) / Math.Max(1, text.Count(ch => ch != ' '));
    }

    // MARK: WPF 模板渲染（专用 STA 后台线程缓存渲染一次）

    private static readonly BlockingCollection<(string Key, string Text, string Family, bool Bold, TaskCompletionSource<TemplateMask?> Completion)> TemplateQueue = new();
    private static readonly ConcurrentDictionary<string, TaskCompletionSource<TemplateMask?>> TemplatePending = new(StringComparer.Ordinal);
    // 仅由专用 STA worker 访问；固定 100pt 的 H 测量与具体文字无关。
    private static readonly Dictionary<(string Family, bool Bold), double> TemplateCapHeightCache = new();
    private static Thread? _templateWorkerThread;
    private static readonly object WorkerSync = new();

    private static void EnsureTemplateWorker()
    {
        lock (WorkerSync)
        {
            if (_templateWorkerThread != null) return;
            _templateWorkerThread = new Thread(() =>
            {
                foreach (var job in TemplateQueue.GetConsumingEnumerable())
                {
                    TemplateMask? result = null;
                    try { result = RenderTemplateOnSta(job.Text, job.Family, job.Bold); } catch { result = null; }
                    TemplateCache[job.Key] = result;
                    job.Completion.TrySetResult(result);
                    ((ICollection<KeyValuePair<string, TaskCompletionSource<TemplateMask?>>>)TemplatePending)
                        .Remove(new(job.Key, job.Completion));
                }
            }) { IsBackground = true, Name = "GerbeeTemplateRenderer" };
            _templateWorkerThread.SetApartmentState(ApartmentState.STA);
            _templateWorkerThread.Start();
        }
    }

    internal static TemplateMask? GetTemplate(string text, string family, bool bold)
    {
        string key = $"{family.ToUpperInvariant()}|{bold}|{text}";
        if (TemplateCache.TryGetValue(key, out var cached)) return cached;
        var completion = new TaskCompletionSource<TemplateMask?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var pending = TemplatePending.GetOrAdd(key, completion);
        if (ReferenceEquals(pending, completion))
        {
            // 初次查缓存后，前一任务可能已完成并移除 pending；此时不要重复渲染。
            if (TemplateCache.TryGetValue(key, out cached))
            {
                completion.TrySetResult(cached);
                ((ICollection<KeyValuePair<string, TaskCompletionSource<TemplateMask?>>>)TemplatePending)
                    .Remove(new(key, completion));
            }
            else
            {
                EnsureTemplateWorker();
                TemplateQueue.Add((key, text, family, bold, completion));
            }
        }
        return pending.Task.GetAwaiter().GetResult();
    }

    private static TemplateMask? RenderTemplateOnSta(string text, string family, bool bold)
    {
        const double fontSize = 100;
        var typeface = new Typeface(new FontFamily(family), FontStyles.Normal, bold ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
        if (!typeface.TryGetGlyphTypeface(out var gtf)) return null;

        var culture = CultureInfo.InvariantCulture;
        var flow = System.Windows.FlowDirection.LeftToRight;

        // 测量 H 的 capHeight（在 100pt 下绘制并扫描墨迹）
        double MeasureInkHeight(string s, out double leftOff)
        {
            var ft = new FormattedText(s, culture, flow, typeface, fontSize, Brushes.Black, 1.0);
            int cw = Math.Max(8, (int)Math.Ceiling(ft.WidthIncludingTrailingWhitespace)) + 40;
            int ch = (int)(fontSize * 2.2);
            double baseline = fontSize * 1.5;
            var dv = new DrawingVisual();
            using (var dc = dv.RenderOpen())
            {
                dc.DrawText(ft, new Point(20, baseline));
            }
            var rtb = new RenderTargetBitmap(cw, ch, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(dv);
            int stride = cw * 4;
            var buf = new byte[stride * ch];
            rtb.CopyPixels(buf, stride, 0);
            // 注意 RenderTargetBitmap 的像素行 0 是画布顶部，基线 y=baseline 对应的行就是 baseline（视觉向下为 +）
            int baseRow = (int)Math.Round(baseline);
            int topRow = -1, bottomRow = -1, minInkX = cw, maxInkX = -1;
            for (int y = 0; y < baseRow && y < ch; y++)
            {
                bool rowHas = false;
                for (int x = 0; x < cw; x++)
                {
                    if (buf[y * stride + x * 4 + 3] > 50)
                    {
                        rowHas = true;
                        if (x < minInkX) minInkX = x;
                        if (x > maxInkX) maxInkX = x;
                    }
                }
                if (rowHas)
                {
                    if (topRow < 0) topRow = y;
                    bottomRow = y;
                }
            }
            leftOff = minInkX >= 0 ? minInkX - 20 : 0;
            return (topRow >= 0 && bottomRow >= topRow) ? (bottomRow - topRow + 1) : fontSize * 0.7;
        }

        var capHeightKey = (family.ToUpperInvariant(), bold);
        if (!TemplateCapHeightCache.TryGetValue(capHeightKey, out double hHeight))
        {
            hHeight = MeasureInkHeight("H", out _);
            TemplateCapHeightCache[capHeightKey] = hHeight;
        }
        double capH = Math.Max(20, hHeight);
        var ftText = new FormattedText(text, culture, flow, typeface, fontSize, Brushes.Black, 1.0);
        double natW = ftText.WidthIncludingTrailingWhitespace;
        int w = Math.Max(16, (int)Math.Ceiling(natW)) + 60;
        int baseline = (int)(fontSize * 1.6);
        int canvasH = (int)(fontSize * 2.4);

        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen()) dc.DrawText(ftText, new Point(20, baseline));
        var bmp = new RenderTargetBitmap(w, canvasH, 96, 96, PixelFormats.Pbgra32);
        bmp.Render(visual);
        int bpr = w * 4;
        var px = new byte[bpr * canvasH];
        bmp.CopyPixels(px, bpr, 0);

        // 基线以上 capH 像素带（行号从 baseline - capH 到 baseline-1）
        int rowStart = Math.Max(0, baseline - (int)Math.Ceiling(capH));
        int rowEnd = Math.Min(canvasH - 1, baseline);
        int minX = w, maxX = -1;
        for (int y = rowStart; y <= rowEnd; y++)
            for (int x = 0; x < w; x++)
                if (px[y * bpr + x * 4 + 3] > 50)
                {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                }
        if (maxX < minX) return null;
        int tw = maxX - minX + 1, th = rowEnd - rowStart + 1;
        var mask = new float[tw * th];
        for (int y = 0; y < th; y++)
            for (int x = 0; x < tw; x++)
                mask[y * tw + x] = px[(rowStart + y) * bpr + (minX + x) * 4 + 3] / 255f;
        return new TemplateMask(tw, th, mask, capH, natW);
    }

    private static float[] ResizeMask(float[] src, int w, int h, int tw, int th)
    {
        var dst = new float[tw * th];
        for (int y = 0; y < th; y++)
        {
            float fy = (y + 0.5f) * h / th - 0.5f;
            int y0 = Math.Clamp((int)MathF.Floor(fy), 0, h - 1), y1 = Math.Min(h - 1, y0 + 1);
            float dy = Math.Clamp(fy - y0, 0, 1);
            for (int x = 0; x < tw; x++)
            {
                float fx = (x + 0.5f) * w / tw - 0.5f;
                int x0 = Math.Clamp((int)MathF.Floor(fx), 0, w - 1), x1 = Math.Min(w - 1, x0 + 1);
                float dx = Math.Clamp(fx - x0, 0, 1);
                dst[y * tw + x] = (src[y0 * w + x0] * (1 - dx) + src[y0 * w + x1] * dx) * (1 - dy)
                    + (src[y1 * w + x0] * (1 - dx) + src[y1 * w + x1] * dx) * dy;
            }
        }
        return dst;
    }

    private static (double iou, double thicknessDiff) CompareMasks(float[] target, int tw, int th, TemplateMask tpl, double capPx)
    {
        // 模板高度缩放到 th，保持宽度比 tw/tplCapRatio 不做拉伸，中心对齐比较
        int targetCapEquivalent = th;
        double scaleF = (double)targetCapEquivalent / tpl.H;
        int sw = Math.Clamp((int)Math.Round(tpl.W * scaleF), 4, 1200);
        var scaled = ResizeMask(tpl.Pixels, tpl.W, tpl.H, sw, th);
        int cw = Math.Max(tw, sw) + 16;
        int tOff = (cw - tw) / 2, sOff = (cw - sw) / 2;
        double inter = 0, union = 0, tArea = 0, sArea = 0;
        for (int y = 0; y < th; y++)
        {
            for (int x = 0; x < cw; x++)
            {
                int tx = x - tOff, sx = x - sOff;
                float av = (tx >= 0 && tx < tw) ? target[y * tw + tx] : 0;
                float bv = (sx >= 0 && sx < sw) ? scaled[y * sw + sx] : 0;
                bool a = av > 0.45f, b = bv > 0.45f;
                if (a) tArea++;
                if (b) sArea++;
                if (a || b) union++;
                if (a && b) inter++;
            }
        }
        double iou = union > 0 ? inter / union : 0;
        double td = (tArea > 0 && sArea > 0) ? (sArea - tArea) / Math.Max(1, cw * th) : 0;
        return (iou, td);
    }

    private static double[] SampleBg(RenderedBitmapData bmp, PdfRectPt rect, double pxPerPt)
    {
        var rs = new List<int>(); var gs = new List<int>(); var bs = new List<int>();
        int SampleY(double yFromTopPt) => Math.Clamp((int)Math.Round(yFromTopPt * pxPerPt), 0, bmp.Height - 1);
        foreach (double yPt in new[] { rect.Y - 3.0, rect.Y - 5.0, rect.Y + rect.Height + 3.0, rect.Y + rect.Height + 5.0 })
        {
            if (yPt < 0 || yPt * pxPerPt >= bmp.Height) continue;
            int py = SampleY(yPt);
            int xStart = (int)Math.Round((rect.X + Math.Min(12, rect.Width * 0.1)) * pxPerPt);
            int xEnd = (int)Math.Round((rect.X + rect.Width - Math.Min(12, rect.Width * 0.1)) * pxPerPt);
            for (int x = Math.Max(0, xStart); x <= Math.Min(bmp.Width - 1, xEnd); x += Math.Max(1, (xEnd - xStart) / 20))
            {
                int o = py * bmp.Stride + x * 4;
                int b = bmp.BgraPixels[o], g = bmp.BgraPixels[o + 1], r = bmp.BgraPixels[o + 2];
                if ((r * 299 + g * 587 + b * 114) / 1000 < 205) continue;
                rs.Add(r); gs.Add(g); bs.Add(b);
            }
        }
        if (rs.Count == 0) return [0.96, 0.96, 0.96, 1];
        rs.Sort(); gs.Sort(); bs.Sort();
        int m = rs.Count / 2;
        return [rs[m] / 255.0, gs[m] / 255.0, bs[m] / 255.0, 1.0];
    }

    private static PdfRectPt MakePatchRect(PdfRectPt rect, double pageHeightPt, double maxPageWidth)
    {
        _ = pageHeightPt;
        const double pad = 2.5;
        double x = Math.Max(0, rect.X - pad);
        double y = Math.Max(0, rect.Y - pad);
        double w = Math.Max(1, rect.Width + pad * 2);
        double h = Math.Max(1, rect.Height + pad * 2);
        w = Math.Min(w, Math.Max(1, maxPageWidth - x));
        return new PdfRectPt(x, y, w, h);
    }

    // MARK: 局部背景修复补丁（与 macOS 同源：保表格线、纯背景 IDW 采样、无白块）

    public static (byte[] JpegBytes, PdfRectPt DisplayRect)? MakeRepairedPatch(
        RenderedBitmapData fullPageBgra, PdfRectPt patchDisplayRect, double pageWidthPt, double pageHeightPt)
    {
        double scaleX = (double)fullPageBgra.Width / Math.Max(1.0, pageWidthPt);
        double scaleY = (double)fullPageBgra.Height / Math.Max(1.0, pageHeightPt);
        int x0 = Math.Clamp((int)Math.Floor(patchDisplayRect.X * scaleX), 0, fullPageBgra.Width - 1);
        int y0 = Math.Clamp((int)Math.Floor(patchDisplayRect.Y * scaleY), 0, fullPageBgra.Height - 1);
        int x1 = Math.Clamp((int)Math.Ceiling((patchDisplayRect.X + patchDisplayRect.Width) * scaleX), x0 + 1, fullPageBgra.Width);
        int y1 = Math.Clamp((int)Math.Ceiling((patchDisplayRect.Y + patchDisplayRect.Height) * scaleY), y0 + 1, fullPageBgra.Height);
        int w = x1 - x0, h = y1 - y0;
        if (w < 4 || h < 4) return null;

        var local = new byte[w * h * 4];
        for (int y = 0; y < h; y++)
        {
            Buffer.BlockCopy(fullPageBgra.BgraPixels, (y0 + y) * fullPageBgra.Stride + x0 * 4, local, y * w * 4, w * 4);
        }

        RepairBgraInPlace(local, w, h, fullPageBgra.BgraPixels, fullPageBgra.Width, fullPageBgra.Height, fullPageBgra.Stride, x0, y0);

        var repairedData = new RenderedBitmapData(local, w, h, w * 4);
        var jpeg = PdfRenderService.EncodeImageBytes(repairedData, ExportImageFormat.Jpeg, 0.94);
        var exactRect = new PdfRectPt(x0 / scaleX, y0 / scaleY, w / scaleX, h / scaleY);
        return (jpeg, exactRect);
    }

    /// <summary>对 RGBA 小图做与引擎一致的字形背景修复（供 WPF 编辑画布实时预览复用，像素格式 RGBA 或 BGRA 通用因为只按亮度与顺序采样）。</summary>
    public static void RepairBgraInPlace(
        byte[] buf, int w, int h,
        byte[] globalBuf, int globalW, int globalH, int globalStride,
        int originX, int originY)
    {
        int pitch = w * 4;
        int LumLocal(int x, int y)
        {
            int o = y * pitch + x * 4;
            return (buf[o + 2] * 299 + buf[o + 1] * 587 + buf[o] * 114) / 1000;
        }
        int LumGlobal(int gx, int gy)
        {
            if (gx < 0 || gy < 0 || gx >= globalW || gy >= globalH) return 255;
            int o = gy * globalStride + gx * 4;
            return (globalBuf[o + 2] * 299 + globalBuf[o + 1] * 587 + globalBuf[o] * 114) / 1000;
        }

        var ring = new List<int>();
        for (int x = 0; x < w; x++) { ring.Add(LumLocal(x, 0)); ring.Add(LumLocal(x, h - 1)); }
        for (int y = 0; y < h; y++) { ring.Add(LumLocal(0, y)); ring.Add(LumLocal(w - 1, y)); }
        ring.Sort();
        int bgL = ring[ring.Count * 3 / 4];
        int hardTh = Math.Max(30, bgL - 45);
        int lineTh = Math.Max(35, bgL - 20);

        var lineCand = new bool[w * h];
        var ink = new bool[w * h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                int l = LumLocal(x, y);
                if (l < hardTh) ink[y * w + x] = true;
                if (l < lineTh) lineCand[y * w + x] = true;
            }

        var protect = new bool[w * h];
        // 逐字补丁只有数十像素宽，D/E/C 的横笔也能超过长度阈值；必须从端点连续追到框外，
        // 不能只因框内够长或框外附近另有文字就当表格线。按端点斜率允许 ±3° 微倾与 1px 抗锯齿偏移。
        bool HorizontalLineExtendsOutside(int leftX, int leftY, int rightX, int rightY)
        {
            double slope = Math.Clamp((double)(rightY - leftY) / Math.Max(1, rightX - leftX), -0.06, 0.06);
            int ExtensionLength(int startX, int startY, int direction)
            {
                if (direction < 0 && startX > 3) return 0;
                if (direction > 0 && startX < w - 4) return 0;
                int outside = 0;
                for (int distance = 1; distance <= 28; distance++)
                {
                    int x = startX + distance * direction, gx = originX + x;
                    if (gx < 0 || gx >= globalW) break;
                    int gy = originY + startY + (int)Math.Round(slope * distance * direction);
                    if (LumGlobal(gx, gy - 1) >= lineTh && LumGlobal(gx, gy) >= lineTh && LumGlobal(gx, gy + 1) >= lineTh) break;
                    if (x < 0 || x >= w) outside++;
                }
                return outside;
            }
            int left = ExtensionLength(leftX, leftY, -1), right = ExtensionLength(rightX, rightY, 1);
            return left >= 12 || right >= 12 || (left >= 6 && right >= 6);
        }

        // 横向规则线保护（水平连续 >= 55% patch 宽，且框外仍连通）。
        for (int y = 0; y < h; y++)
        {
            int x = 0;
            while (x < w)
            {
                if (lineCand[y * w + x])
                {
                    int e = x; while (e < w && lineCand[y * w + e]) e++;
                    if (e - x >= Math.Max(45, (int)(w * 0.55))
                        && HorizontalLineExtendsOutside(x, y, e - 1, y))
                    {
                        for (int xx = x; xx < e; xx++)
                        {
                            protect[y * w + xx] = true;
                            if (y > 0 && lineCand[(y - 1) * w + xx]) protect[(y - 1) * w + xx] = true;
                            if (y < h - 1 && lineCand[(y + 1) * w + xx]) protect[(y + 1) * w + xx] = true;
                        }
                    }
                    x = e;
                }
                else x++;
            }
        }
        // 微倾表格横线保护：8-连通域跨度/厚度合格后，仍须按两端真实行号检查框外延伸。
        var tiltedProtect = DetectTiltedHorizontalRules(lineCand, w, h, HorizontalLineExtendsOutside);
        for (int i = 0; i < protect.Length; i++) if (tiltedProtect[i]) protect[i] = true;

        // 纵向规则线保护：补丁内必须 >=82% 垂直连续暗像素（最大断点 <=3px）且紧贴边界连续延伸 >=12px（或上下各 >=6px），
        // 彻底消除上方横线 + 下方下一行字将字母竖笔画误判为竖表格线产生的竖条残影。
        const int maxExt = 24;
        for (int x = 0; x < w; x++)
        {
            int darkRows = 0, curGap = 0, maxGap = 0;
            for (int y = 0; y < h; y++)
            {
                if (lineCand[y * w + x]) { darkRows++; curGap = 0; }
                else { curGap++; if (curGap > maxGap) maxGap = curGap; }
            }
            if (h <= 0 || (double)darkRows / h < 0.82 || maxGap > 3) continue;

            int extUp = 0, gapUp = 0;
            for (int d = 1; d <= maxExt; d++)
            {
                int gy = originY - d;
                if (gy < 0) break;
                bool dark = LumGlobal(originX + x, gy) < lineTh
                    || (originX + x > 0 && LumGlobal(originX + x - 1, gy) < lineTh)
                    || (originX + x + 1 < globalW && LumGlobal(originX + x + 1, gy) < lineTh);
                if (dark) { extUp = d; gapUp = 0; }
                else { gapUp++; if (gapUp > 1) break; }
            }
            int extDown = 0, gapDown = 0;
            for (int d = 0; d < maxExt; d++)
            {
                int gy = originY + h + d;
                if (gy >= globalH) break;
                bool dark = LumGlobal(originX + x, gy) < lineTh
                    || (originX + x > 0 && LumGlobal(originX + x - 1, gy) < lineTh)
                    || (originX + x + 1 < globalW && LumGlobal(originX + x + 1, gy) < lineTh);
                if (dark) { extDown = d + 1; gapDown = 0; }
                else { gapDown++; if (gapDown > 1) break; }
            }

            if (extUp >= 12 || extDown >= 12 || (extUp >= 6 && extDown >= 6))
            {
                for (int y = 0; y < h; y++)
                    if (lineCand[y * w + x])
                    {
                        protect[y * w + x] = true;
                        if (x > 0 && lineCand[y * w + x - 1]) protect[y * w + x - 1] = true;
                        if (x < w - 1 && lineCand[y * w + x + 1]) protect[y * w + x + 1] = true;
                    }
            }
        }

        var mask = new bool[w * h];
        for (int i = 0; i < w * h; i++) mask[i] = ink[i] && !protect[i];
        const int rad = 4;
        var fringe = (bool[])mask.Clone();
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
                if (mask[y * w + x])
                    for (int dy = -rad; dy <= rad; dy++)
                        for (int dx = -rad; dx <= rad; dx++)
                        {
                            if (dx * dx + dy * dy > rad * rad + 2) continue;
                            int nx = x + dx, ny = y + dy;
                            if (nx >= 0 && nx < w && ny >= 0 && ny < h && !protect[ny * w + nx] && LumLocal(nx, ny) < bgL - 4)
                                fringe[ny * w + nx] = true;
                        }

        var dil = fringe;
        var src = new bool[w * h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                int i = y * w + x;
                src[i] = !dil[i] && !protect[i] && LumLocal(x, y) >= bgL - 10;
            }

        const float inf = 1e9f;
        var lxArr = new float[w * h]; var rxArr = new float[w * h];
        var uyArr = new float[w * h]; var dyArr = new float[w * h];
        for (int y = 0; y < h; y++)
        {
            int last = -1;
            for (int x = 0; x < w; x++) { if (src[y * w + x]) last = x; lxArr[y * w + x] = last >= 0 ? x - last : inf; }
            last = -1;
            for (int x = w - 1; x >= 0; x--) { if (src[y * w + x]) last = x; rxArr[y * w + x] = last >= 0 ? last - x : inf; }
        }
        for (int x = 0; x < w; x++)
        {
            int last = -1;
            for (int y = 0; y < h; y++) { if (src[y * w + x]) last = y; uyArr[y * w + x] = last >= 0 ? y - last : inf; }
            last = -1;
            for (int y = h - 1; y >= 0; y--) { if (src[y * w + x]) last = y; dyArr[y * w + x] = last >= 0 ? last - y : inf; }
        }

        float meanR = 248, meanG = 248, meanB = 248;
        double sr = 0, sg = 0, sb = 0; int srcN = 0;
        for (int i = 0; i < w * h; i++)
            if (src[i]) { sr += buf[i * 4 + 2]; sg += buf[i * 4 + 1]; sb += buf[i * 4]; srcN++; }
        if (srcN > 0) { meanR = (float)(sr / srcN); meanG = (float)(sg / srcN); meanB = (float)(sb / srcN); }

        for (int y = 0; y < h; y++)
        {
            for (int x = 0; x < w; x++)
            {
                int i = y * w + x;
                if (!dil[i]) continue;
                float wr = 0, wg = 0, wb = 0, wsum = 0;
                void Accum(float d, int ox, int oy)
                {
                    if (d >= inf) return;
                    float wt = 1f / (d * d + 1f);
                    int o = ((y + oy) * w + (x + ox)) * 4;
                    wr += buf[o + 2] * wt; wg += buf[o + 1] * wt; wb += buf[o] * wt; wsum += wt;
                }
                Accum(lxArr[i], -(int)(lxArr[i] < inf ? lxArr[i] : 0), 0);
                Accum(rxArr[i], (int)(rxArr[i] < inf ? rxArr[i] : 0), 0);
                Accum(uyArr[i], 0, -(int)(uyArr[i] < inf ? uyArr[i] : 0));
                Accum(dyArr[i], 0, (int)(dyArr[i] < inf ? dyArr[i] : 0));

                int oDst = i * 4;
                buf[oDst + 2] = (byte)Math.Clamp((int)Math.Round(wsum > 0 ? wr / wsum : meanR), 0, 255);
                buf[oDst + 1] = (byte)Math.Clamp((int)Math.Round(wsum > 0 ? wg / wsum : meanG), 0, 255);
                buf[oDst] = (byte)Math.Clamp((int)Math.Round(wsum > 0 ? wb / wsum : meanB), 0, 255);
                buf[oDst + 3] = 255;
            }
        }
    }

    // MARK: 扫描字形路径与按存活字符原框定位的独立隐藏层

    internal static void DrawScannedVisibleGlyphPaths(XGraphics gfx, EditableTextBlock block)
    {
        var boxes = LayoutCurrentCharacterBounds(block);
        var tf = new Typeface(new FontFamily(block.SelectedFamilyName), block.IsItalic ? FontStyles.Italic : FontStyles.Normal,
            block.IsBold ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
        var rgba = block.ColorRgba;
        var brush = new XSolidBrush(XColor.FromArgb(
            (byte)Math.Clamp((int)Math.Round((rgba.Length > 3 ? rgba[3] : 1) * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[0] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[1] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[2] * 255), 0, 255)));
        var e = StringInfo.GetTextElementEnumerator(block.EditedText);
        while (e.MoveNext())
        {
            string text = e.GetTextElement();
            if (string.IsNullOrWhiteSpace(text)) continue;
            var box = boxes[e.ElementIndex];
            var ft = new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf,
                Math.Clamp(block.FontSize, 4, 240), Brushes.Black, 1.0);
            var geometry = ft.BuildGeometry(new Point(box.X, box.Y));
            if (Math.Abs(block.SkewAngleRadians) > 0.001)
                geometry.Transform = new RotateTransform(block.SkewAngleRadians * 180 / Math.PI, box.X, box.Y + ft.Baseline);
            var flat = geometry.GetFlattenedPathGeometry(0.1, ToleranceType.Absolute);
            var path = new XGraphicsPath { FillMode = flat.FillRule == FillRule.EvenOdd ? XFillMode.Alternate : XFillMode.Winding };
            foreach (var figure in flat.Figures)
            {
                path.StartFigure();
                var current = figure.StartPoint;
                foreach (var segment in figure.Segments)
                {
                    if (segment is LineSegment line)
                    {
                        path.AddLine(current.X, current.Y, line.Point.X, line.Point.Y);
                        current = line.Point;
                    }
                    else if (segment is PolyLineSegment poly)
                    {
                        foreach (var point in poly.Points)
                        {
                            path.AddLine(current.X, current.Y, point.X, point.Y);
                            current = point;
                        }
                    }
                }
                if (figure.IsClosed) path.CloseFigure();
            }
            if (flat.Figures.Count > 0) gfx.DrawPath(brush, path);
        }
    }

    internal static void DrawScannedHiddenTextAtCurrentBounds(XGraphics gfx, EditableTextBlock block)
    {
        if (block.IsDeleted || block.EditedText.Length == 0) return;
        var boxes = block.CurrentCharacterBoundsDisplay;
        if (boxes.Count != block.EditedText.Length)
            throw new PdfEngineException("扫描字符框长度无效，不能安全生成可搜索文字层。");
        var style = (block.IsBold, block.IsItalic) switch
        {
            (true, true) => XFontStyleEx.BoldItalic,
            (true, false) => XFontStyleEx.Bold,
            (false, true) => XFontStyleEx.Italic,
            _ => XFontStyleEx.Regular
        };
        double size = Math.Clamp(block.FontSize, 4, 240);
        var font = new XFont(block.SelectedFamilyName, size, style, new XPdfFontOptions(PdfFontEncoding.Unicode));
        var tf = new Typeface(new FontFamily(block.SelectedFamilyName), block.IsItalic ? FontStyles.Italic : FontStyles.Normal,
            block.IsBold ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
        var e = StringInfo.GetTextElementEnumerator(block.EditedText);
        while (e.MoveNext())
        {
            string text = e.GetTextElement();
            if (text.Contains('\r') || text.Contains('\n')) continue;
            var box = boxes[e.ElementIndex];
            var ft = new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, size, Brushes.Black, 1.0);
            double baseline = block.PreservesScannedPixels
                ? block.OriginalBaselineYFromTop + Math.Tan(block.SkewAngleRadians) * (box.X - block.OriginalInkLeftX)
                : box.Y + ft.Baseline;
            // 旋转页旧 metadata 可保留竖向分布的字符框；单个行基线不能把所有字符压到首字的 Y。
            if (baseline <= box.Y || baseline > box.Y + box.Height + 1)
                baseline = box.Y + Math.Min(ft.Baseline, box.Height * 0.85);
            double natural = Math.Max(0.01, gfx.MeasureString(text, font).Width);
            double tz = Math.Clamp(box.Width / natural * 100, 1, 1000);
            var sb = gfx.Internals.ContentStringBuilder
                ?? throw new PdfEngineException("当前 PDF 绘制器不支持独立隐藏文字层。");
            var state = gfx.Save();
            int start = sb.Length;
            gfx.DrawString(text, font, XBrushes.Black, box.X, baseline);
            string segment = sb.ToString(start, sb.Length - start);
            int tj = segment.LastIndexOf(" Tj", StringComparison.Ordinal);
            if (tj < 0) throw new PdfEngineException("无法定位扫描隐藏字操作符，已停止保存以避免重复或可见旧字。");
            int lineStart = segment.LastIndexOf('\n', tj) + 1;
            sb.Insert(start + lineStart, "3 Tr\n0 Tc\n" + tz.ToString("0.###", CultureInfo.InvariantCulture) + " Tz\n");
            gfx.Restore(state);
        }
    }

    // MARK: 兼容既有扫描文字绘制接口

    public static void DrawScannedBlockText(XGraphics gfx, EditableTextBlock block, bool invisible = false)
    {
        string text = block.EditedText;
        if (string.IsNullOrEmpty(text)) return;

        var style = (block.IsBold, block.IsItalic) switch
        {
            (true, true) => XFontStyleEx.BoldItalic,
            (true, false) => XFontStyleEx.Bold,
            (false, true) => XFontStyleEx.Italic,
            _ => XFontStyleEx.Regular
        };
        double sizePt = Math.Clamp(block.FontSize, 4.0, 240.0);
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var font = new XFont(block.SelectedFamilyName, sizePt, style, fontOpt);

        var rgba = block.ColorRgba;
        var brush = new XSolidBrush(XColor.FromArgb(
            (byte)Math.Clamp((int)Math.Round((rgba.Length >= 4 ? rgba[3] : 1.0) * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[0] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[1] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[2] * 255), 0, 255)));

        double movedDX = block.EditedBoundsDisplay.X - block.OriginalBoundsDisplay.X;
        double movedDY = block.EditedBoundsDisplay.Y - block.OriginalBoundsDisplay.Y;
        // DrawString 的 x 为字形原点左缘，略微左移补偿首字母 bearing（约 0.04 字号），使墨迹左边缘贴合原位置
        double x = Math.Max(0, block.OriginalInkLeftX + movedDX - sizePt * 0.04);
        // DrawString(x, y) 的 y 参数在 PDFsharp 中即「距页面顶部的距离」（内部自动转换为 PDF 基线坐标）
        double baselineY = Math.Clamp(block.OriginalBaselineYFromTop + movedDY, 2, 100000);

        double kern = block.CharacterSpacing;
        int oldLen = block.OriginalText.Length;
        if (Math.Abs(text.Length - oldLen) > 2)
        {
            kern = 0; // 文本长度明显变化时不沿用紧缩字距，让新文字自然舒展排列
        }
        else if (text.Length > 1)
        {
            // 等长替换时用 MeasureString 精确求 kern 使墨迹宽度贴合原框（字数减少时 kern 适度为负且不挤压过紧）
            double naturalW = gfx.MeasureString(text, font).Width;
            double targetW = block.OriginalBoundsDisplay.Width - 4.0;
            double measuredKern = (targetW - naturalW) / Math.Max(1, text.Length - 1);
            kern = Math.Clamp(measuredKern, -sizePt * 0.06, sizePt * 0.08);
        }
        kern = Math.Clamp(kern, -sizePt * 0.08, sizePt * 0.2);

        double tzPercent = 100.0;
        double measuredW = gfx.MeasureString(text, font).Width + kern * Math.Max(0, text.Length - 1);
        double origW = block.OriginalBoundsDisplay.Width;
        double newBoxW = block.EditedBoundsDisplay.Width;
        if (origW > 4 && Math.Abs(newBoxW - origW) > 1.0 && Math.Abs(text.Length - oldLen) <= 2 && measuredW > 1)
        {
            tzPercent = Math.Clamp(newBoxW / measuredW * 100.0, 45.0, 220.0);
        }

        bool hasSkew = Math.Abs(block.SkewAngleRadians) > 0.001;
        bool needsStreamInject = invisible || Math.Abs(kern) >= 0.005 || Math.Abs(tzPercent - 100.0) >= 0.1;
        var sb = gfx.Internals.ContentStringBuilder;
        if (!hasSkew && (!needsStreamInject || sb == null))
        {
            gfx.DrawString(text, font, brush, x, baselineY);
            return;
        }

        // 关键：Save() 会强制闭合上一个未闭合的 BT 块并压栈 q，使本次 DrawString 成为独立的 BT...ET 块；
        // Restore() 写入 ET\nQ 闭合，因此在其中插入的 3 Tr / Tc / Tz 与旋转矩阵完全作用域隔离，绝不影响其它文字块或坐标系。
        int startPos = sb?.Length ?? 0;
        var state = gfx.Save();
        if (hasSkew)
        {
            double deg = block.SkewAngleRadians * 180.0 / Math.PI;
            gfx.TranslateTransform(x, baselineY);
            gfx.RotateTransform(deg);
            gfx.TranslateTransform(-x, -baselineY);
        }
        gfx.DrawString(text, font, brush, x, baselineY);

        if (sb != null && needsStreamInject)
        {
            int segLen = sb.Length - startPos;
            if (segLen > 0)
            {
                string seg = sb.ToString(startPos, segLen);
                // 必须插入到「包含字符串字面量/hex 的 Tj 行」的行首（不能插在字符串参数与 Tj 操作符之间，
                // 否则操作符执行时字符串残留在 PDF 操作数栈上，导致 Tj 报 "Too few args" 且文字提取为空）！
                int tjIdx = seg.LastIndexOf(" Tj", StringComparison.Ordinal);
                var inject = new StringBuilder();
                if (invisible) inject.Append("3 Tr\n");
                if (Math.Abs(kern) > 0.005) inject.Append(kern.ToString("0.###", CultureInfo.InvariantCulture)).Append(" Tc\n");
                if (Math.Abs(tzPercent - 100.0) > 0.1) inject.Append(tzPercent.ToString("0.#", CultureInfo.InvariantCulture)).Append(" Tz\n");
                if (inject.Length > 0)
                {
                    if (tjIdx >= 0)
                    {
                        int lineStart = seg.LastIndexOf('\n', tjIdx) + 1;
                        sb.Insert(startPos + lineStart, inject.ToString());
                    }
                    else
                    {
                        int tfIdx = seg.IndexOf(" Tf", StringComparison.Ordinal);
                        int tfLineEnd = tfIdx >= 0 ? (seg.IndexOf('\n', tfIdx) is int e && e > 0 ? e : seg.Length - 1) : seg.Length - 1;
                        sb.Insert(startPos + tfLineEnd + 1, inject.ToString());
                    }
                }
            }
        }
        gfx.Restore(state);
    }
}
