// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
namespace GerbeePDF.Core.TextSelection;

/// <summary>页面透明选择层的文本来源。</summary>
public enum PageTextSource
{
    None,
    PdfText,
    Ocr,
    Failed
}

/// <summary>
/// 页面上的一个可选中字符（坐标一律为归一化显示坐标：u∈[0,1] 向右，v∈[0,1] 向下，原点为页面显示区域左上角；
/// 已包含 CropBox 与 /Rotate 旋转，与阅读区位图/显示尺寸严格一致）。
/// </summary>
public sealed record PageTextChar(
    int Index,
    string Text,
    double X,
    double Y,
    double W,
    double H,
    bool IsGenerated,
    bool IsWhitespace,
    int LineIndex,
    int WordIndex,
    bool HasBox = true)
{
    public double CenterX => X + W * 0.5;
    public double CenterY => Y + H * 0.5;
    public double Right => X + W;
    public double Bottom => Y + H;
}

/// <summary>页面文本行（按字符流顺序切分，供三击选行与换行复制使用）。</summary>
public sealed record PageTextLine(
    int Index,
    int StartCharIndex,
    int EndCharIndexExclusive,
    double Top,
    double Bottom,
    IReadOnlyList<int> WordStartIndexes);

/// <summary>页面文本词（双击选词单位）。</summary>
public sealed record PageTextWord(
    int LineIndex,
    int WordIndex,
    int StartCharIndex,
    int EndCharIndexExclusive,
    double X,
    double Y,
    double Width,
    double Height);

/// <summary>
/// 单页文本布局（归一化字符框 + 行/词分组 + 原始文本）。
/// 纯数据模型，不依赖 WPF UI 线程；缩放/DPI 改变无需重建。
/// </summary>
public sealed record PageTextLayout(
    int PageIndex,
    PageTextSource Source,
    IReadOnlyList<PageTextChar> Chars,
    IReadOnlyList<PageTextLine> Lines,
    IReadOnlyList<PageTextWord> Words,
    string RawText,
    string UsedLanguage,
    int RotationAppliedDegrees,
    double TextAngleDegrees,
    bool IsLowQuality,
    string? FailureReason)
{
    public bool HasSelectableText
    {
        get
        {
            foreach (var c in Chars)
            {
                if (!c.IsWhitespace && c.W > 0 && c.H > 0) return true;
            }
            return false;
        }
    }

    /// <summary>有效可见字符数（非生成、非空白、有面积）。</summary>
    public int EffectiveCharCount
    {
        get
        {
            var n = 0;
            foreach (var c in Chars)
            {
                if (!c.IsGenerated && !c.IsWhitespace && c.W > 0 && c.H > 0) n++;
            }
            return n;
        }
    }

    public static PageTextLayout Empty(int pageIndex, PageTextSource source, string? failureReason = null) =>
        new(pageIndex, source, Array.Empty<PageTextChar>(), Array.Empty<PageTextLine>(),
            Array.Empty<PageTextWord>(), string.Empty, string.Empty, 0, 0, false, failureReason);

    /// <summary>由归一化字符列表构建布局，自动完成行/词分组并生成与字符流一致的 RawText。</summary>
    public static PageTextLayout FromChars(
        int pageIndex,
        PageTextSource source,
        IReadOnlyList<PageTextChar> chars,
        string? usedLanguage = null,
        int rotationAppliedDegrees = 0,
        double textAngleDegrees = 0,
        bool isLowQuality = false,
        bool preserveWordGroups = false)
    {
        var (normalized, lines, words) = BuildLineWordGroups(chars, preserveWordGroups);
        var raw = new System.Text.StringBuilder(normalized.Count);
        foreach (var c in normalized) raw.Append(c.Text);
        return new PageTextLayout(
            pageIndex,
            source,
            normalized,
            lines,
            words,
            raw.ToString(),
            usedLanguage ?? string.Empty,
            rotationAppliedDegrees,
            textAngleDegrees,
            isLowQuality,
            null);
    }

    /// <summary>
    /// 按「生成换行符优先、否则按纵向中心聚类」切行；行内按空白/标点/中英文边界切词。
    /// preserveWordGroups=true 时保留输入字符已有的 WordIndex 分组（用于 OCR 词）。
    /// 返回的字符 Index 统一重排为 0..n-1，便于选区模型按索引计算范围。
    /// </summary>
    public static (IReadOnlyList<PageTextChar> Chars, IReadOnlyList<PageTextLine> Lines, IReadOnlyList<PageTextWord> Words)
        BuildLineWordGroups(IReadOnlyList<PageTextChar> input, bool preserveWordGroups = false)
    {
        if (input.Count == 0)
        {
            return (Array.Empty<PageTextChar>(), Array.Empty<PageTextLine>(), Array.Empty<PageTextWord>());
        }

        // 1) 切行：零面积生成空格附着到当前行；遇到生成换行符或纵向位置明显变化（下一行）时开新行。
        // 注意：生成换行符本身也必须保留在字符流里（否则复制文本/行首换行会丢失）。
        var rowGroups = new List<List<PageTextChar>>();
        var current = new List<PageTextChar>();
        double rowCenter = double.NaN;
        double rowHeight = 0;

        foreach (var c in input)
        {
            var isGeneratedBreak = c.IsGenerated && (c.Text == "\n" || c.Text == "\r");
            if (isGeneratedBreak)
            {
                // 换行符归入当前行（若当前行空则自己开一行），随后强制下一行
                if (current.Count == 0)
                {
                    current.Add(c);
                    rowGroups.Add(current);
                    current = new List<PageTextChar>();
                }
                else
                {
                    current.Add(c);
                    rowGroups.Add(current);
                    current = new List<PageTextChar>();
                }
                rowCenter = double.NaN;
                rowHeight = 0;
                continue;
            }

            if (c.IsWhitespace && !c.HasBox)
            {
                // 零面积生成空格/空白：附着到当前行；若当前行空则先挂到下一批（下一批到来时归入其行）
                current.Add(c);
                continue;
            }

            if (current.Count == 0)
            {
                current.Add(c);
                rowCenter = c.CenterY;
                rowHeight = c.H;
                continue;
            }

            var tolerance = Math.Max(0.004, Math.Max(rowHeight, c.H) * 0.6);
            if (!double.IsNaN(rowCenter) && Math.Abs(c.CenterY - rowCenter) <= tolerance)
            {
                current.Add(c);
                // 行中心/行高做指数平滑，避免长行漂移
                rowCenter = rowCenter * 0.8 + c.CenterY * 0.2;
                if (c.H > 0) rowHeight = rowHeight <= 0 ? c.H : rowHeight * 0.8 + c.H * 0.2;
            }
            else
            {
                rowGroups.Add(current);
                current = new List<PageTextChar> { c };
                rowCenter = c.CenterY;
                rowHeight = c.H;
            }
        }
        if (current.Count > 0) rowGroups.Add(current);

        // 2) 重排 Index，并生成行与词。
        var chars = new List<PageTextChar>(input.Count);
        var lines = new List<PageTextLine>(rowGroups.Count);
        var words = new List<PageTextWord>();

        foreach (var row in rowGroups)
        {
            var lineIndex = lines.Count;
            var start = chars.Count;
            var wordStarts = new List<int>();
            var wordStartLocal = -1;
            var wordLastIndex = -1;
            var inWord = false;

            double lineTop = double.MaxValue, lineBottom = double.MinValue;

            for (var i = 0; i < row.Count; i++)
            {
                var c = row[i];
                var newIndex = chars.Count;
                chars.Add(c with { Index = newIndex, LineIndex = lineIndex });

                if (c.HasBox && c.H > 0)
                {
                    lineTop = Math.Min(lineTop, c.Y);
                    lineBottom = Math.Max(lineBottom, c.Bottom);
                }

                if (preserveWordGroups)
                {
                    continue;
                }

                var isBreak = c.IsWhitespace || (c.IsGenerated && !c.HasBox);
                if (isBreak)
                {
                    if (inWord)
                    {
                        words.Add(BuildWord(lineIndex, wordStarts.Count, wordStartLocal, newIndex, chars));
                        wordStarts.Add(wordStartLocal);
                        inWord = false;
                    }
                    continue;
                }

                if (!inWord)
                {
                    inWord = true;
                    wordStartLocal = newIndex;
                    wordLastIndex = newIndex;
                    continue;
                }

                // 中英文边界拆分（连续拉丁/数字算一词，CJK 按单字成词，标点单独成词）
                var prev = chars[wordLastIndex];
                if (ShouldSplitWord(prev.Text, c.Text))
                {
                    words.Add(BuildWord(lineIndex, wordStarts.Count, wordStartLocal, newIndex, chars));
                    wordStarts.Add(wordStartLocal);
                    wordStartLocal = newIndex;
                }
                wordLastIndex = newIndex;
            }

            if (inWord)
            {
                words.Add(BuildWord(lineIndex, wordStarts.Count, wordStartLocal, chars.Count, chars));
                wordStarts.Add(wordStartLocal);
            }

            if (preserveWordGroups)
            {
                // OCR 词：按输入字符携带的 WordIndex 分组（同一词可能在换行/空格符号处断开则合并相邻同号段）
                var wi = start;
                while (wi < chars.Count)
                {
                    var groupWord = chars[wi].WordIndex;
                    var groupStart = wi;
                    wi++;
                    while (wi < chars.Count && chars[wi].WordIndex == groupWord && !chars[wi].IsWhitespace)
                    {
                        wi++;
                    }
                    if (groupWord >= 0)
                    {
                        var w = BuildWord(lineIndex, words.Count, groupStart, wi, chars);
                        words.Add(w);
                        wordStarts.Add(groupStart);
                    }
                }
            }

            if (lineTop == double.MaxValue)
            {
                lineTop = 0;
                lineBottom = 0;
            }
            lines.Add(new PageTextLine(lineIndex, start, chars.Count, lineTop, lineBottom, wordStarts));
        }

        // 回填每个字符的 WordIndex
        for (var wi = 0; wi < words.Count; wi++)
        {
            var w = words[wi];
            for (var ci = w.StartCharIndex; ci < w.EndCharIndexExclusive && ci < chars.Count; ci++)
            {
                chars[ci] = chars[ci] with { WordIndex = wi };
            }
        }

        return (chars, lines, words);
    }

    private static PageTextWord BuildWord(int lineIndex, int wordIndex, int start, int end, List<PageTextChar> chars)
    {
        double minX = double.MaxValue, minY = double.MaxValue, maxX = double.MinValue, maxY = double.MinValue;
        for (var i = start; i < end && i < chars.Count; i++)
        {
            var c = chars[i];
            if (!c.HasBox || c.W <= 0 || c.H <= 0) continue;
            minX = Math.Min(minX, c.X);
            minY = Math.Min(minY, c.Y);
            maxX = Math.Max(maxX, c.Right);
            maxY = Math.Max(maxY, c.Bottom);
        }
        if (minX == double.MaxValue)
        {
            var first = start < chars.Count ? chars[start] : new PageTextChar(0, "", 0, 0, 0, 0, false, true, lineIndex, wordIndex, false);
            minX = first.X; minY = first.Y; maxX = first.X; maxY = first.Y;
        }
        return new PageTextWord(lineIndex, wordIndex, start, end, minX, minY, Math.Max(0, maxX - minX), Math.Max(0, maxY - minY));
    }

    private static bool ShouldSplitWord(string prev, string cur)
    {
        if (string.IsNullOrEmpty(prev) || string.IsNullOrEmpty(cur)) return false;
        var a = prev[0];
        var b = cur[0];
        if (IsCjk(a) || IsCjk(b)) return true;
        if (IsPunctuation(a) || IsPunctuation(b)) return true;
        // 拉丁/数字/下划线属于同一词，不拆分
        return false;
    }

    private static bool IsCjk(char c) =>
        (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) ||
        (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF) ||
        (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF);

    private static bool IsAsciiWordChar(char c) =>
        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';

    private static bool IsPunctuation(char c) => char.IsPunctuation(c) || char.IsSymbol(c);
}

/// <summary>OCR 词框：归一化显示坐标（0..1，左上原点），带行号/词序号。</summary>
public sealed record OcrOverlayWord(
    string Text,
    double X,
    double Y,
    double Width,
    double Height,
    int LineIndex,
    int WordIndex);

/// <summary>单页 OCR overlay 结果（坐标相对原始页面显示位图归一化）。</summary>
public sealed record OcrOverlayPageResult(
    int PageIndex,
    IReadOnlyList<OcrOverlayWord> Words,
    string UsedLanguage,
    int RotationAppliedDegrees,
    bool TextAngleUsable,
    double TextAngleDegrees);

/// <summary>
/// 选区范围（每页一个字符区间 [StartCharIndex, EndCharIndexExclusive)），按页索引与字符顺序排序。
/// </summary>
public sealed record TextSelectionRange(int PageIndex, int StartCharIndex, int EndCharIndexExclusive)
{
    public int Length => Math.Max(0, EndCharIndexExclusive - StartCharIndex);
    public bool Contains(int charIndex) => charIndex >= StartCharIndex && charIndex < EndCharIndexExclusive;
}

/// <summary>页内命中的 anchor/focus 位置（字符索引 + 是否位于字符之后，用于绘制/拖动连续性）。</summary>
public sealed record TextCaretPosition(int PageIndex, int CharIndex, bool After)
{
    public int SortKey => CharIndex;
}

/// <summary>页面归一化坐标命中结果。</summary>
public sealed record PageHitResult(int PageIndex, double U, double V, int NearestCharIndex, bool IsAfterChar);
