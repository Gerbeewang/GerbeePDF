// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Text;

namespace GerbeePDF.Core.TextSelection;

/// <summary>
/// 纯逻辑的文本选择模型（无 WPF 依赖，可单元测试）：
/// 支持字符级拖选、双击选词、三击选行、Shift 点击扩展、跨页选区、整页/全文选择，
/// 以及按字符流顺序生成选区文本与归一化高亮矩形（高亮按行合并）。
/// </summary>
public sealed class TextSelectionModel
{
    public TextCaretPosition? Anchor { get; private set; }
    public TextCaretPosition? Focus { get; private set; }
    public bool IsDragging { get; private set; }

    public bool HasSelection
    {
        get
        {
            if (Anchor is null || Focus is null) return false;
            if (Anchor.PageIndex != Focus.PageIndex) return true;
            return Anchor.CharIndex + (Anchor.After ? 1 : 0) != Focus.CharIndex + (Focus.After ? 1 : 0);
        }
    }

    public void Clear()
    {
        Anchor = null;
        Focus = null;
        IsDragging = false;
    }

    public void EndDrag() => IsDragging = false;

    /// <summary>鼠标左键按下：普通点击开始新选区；extend=true（Shift）保留原 anchor 仅移动 focus。</summary>
    public bool BeginDrag(PageTextLayout? layout, int pageIndex, double u, double v, bool extend, double toleranceU = 0.012, double toleranceV = 0.012)
    {
        var hit = HitTest(layout, pageIndex, u, v, toleranceU, toleranceV);
        if (hit is null) return false;

        if (extend && Anchor is not null)
        {
            Focus = hit;
            IsDragging = false;
            return true;
        }

        Anchor = hit;
        Focus = hit;
        IsDragging = true;
        return true;
    }

    public bool DragTo(PageTextLayout? layout, int pageIndex, double u, double v, double toleranceU = 0.012, double toleranceV = 0.012)
    {
        if (!IsDragging || Anchor is null) return false;
        var hit = HitTest(layout, pageIndex, u, v, toleranceU, toleranceV, forDrag: true);
        if (hit is null) return false;
        Focus = hit;
        return true;
    }

    public bool ExtendTo(PageTextLayout? layout, int pageIndex, double u, double v, double toleranceU = 0.012, double toleranceV = 0.012)
    {
        if (Anchor is null) return false;
        var hit = HitTest(layout, pageIndex, u, v, toleranceU, toleranceV, forDrag: true);
        if (hit is null) return false;
        Focus = hit;
        return true;
    }

    /// <summary>
    /// 拖动进入尚未加载布局的页面（页间/页首/页末）时，把 focus 定位到该页开头或末尾；
    /// 待该页布局到达后 GetRanges 会自动按真实字符数截断。
    /// </summary>
    public bool DragToEdge(int pageIndex, bool atEnd)
    {
        if (!IsDragging || Anchor is null) return false;
        Focus = new TextCaretPosition(pageIndex, atEnd ? int.MaxValue : 0, atEnd);
        return true;
    }

    /// <summary>Shift 点击扩展到尚未加载布局的页面。</summary>
    public bool ExtendToEdge(int pageIndex, bool atEnd)
    {
        if (Anchor is null) return false;
        Focus = new TextCaretPosition(pageIndex, atEnd ? int.MaxValue : 0, atEnd);
        return true;
    }

    /// <summary>双击选中一个词。</summary>
    public bool SelectWord(PageTextLayout? layout, int pageIndex, double u, double v, double toleranceU = 0.012, double toleranceV = 0.012)
    {
        var hit = HitTest(layout, pageIndex, u, v, toleranceU, toleranceV);
        if (hit is null || layout is null) return false;

        var word = FindWord(layout, hit.CharIndex);
        if (word is null) return false;

        Anchor = new TextCaretPosition(pageIndex, word.StartCharIndex, false);
        Focus = new TextCaretPosition(pageIndex, Math.Max(word.StartCharIndex, word.EndCharIndexExclusive - 1), true);
        IsDragging = false;
        return true;
    }

    /// <summary>三击选中整行。</summary>
    public bool SelectLine(PageTextLayout? layout, int pageIndex, double u, double v, double toleranceU = 0.012, double toleranceV = 0.012)
    {
        var hit = HitTest(layout, pageIndex, u, v, toleranceU, toleranceV);
        if (hit is null || layout is null) return false;

        var line = FindLine(layout, hit.CharIndex);
        if (line is null) return false;

        Anchor = new TextCaretPosition(pageIndex, line.StartCharIndex, false);
        Focus = new TextCaretPosition(pageIndex, Math.Max(line.StartCharIndex, line.EndCharIndexExclusive - 1), true);
        IsDragging = false;
        return true;
    }

    public bool SelectPage(PageTextLayout? layout, int pageIndex)
    {
        if (layout is null || layout.Chars.Count == 0) return false;
        Anchor = new TextCaretPosition(pageIndex, 0, false);
        Focus = new TextCaretPosition(pageIndex, layout.Chars.Count - 1, true);
        IsDragging = false;
        return true;
    }

    /// <summary>全选若干页（按页索引排序）。</summary>
    public bool SelectAll(IReadOnlyDictionary<int, PageTextLayout> layouts)
    {
        if (layouts.Count == 0) return false;
        var pages = layouts.Where(kv => kv.Value.Chars.Count > 0)
            .Select(kv => kv.Key)
            .OrderBy(i => i)
            .ToList();
        if (pages.Count == 0) return false;

        var first = pages[0];
        var last = pages[^1];
        Anchor = new TextCaretPosition(first, 0, false);
        Focus = new TextCaretPosition(last, layouts[last].Chars.Count - 1, true);
        IsDragging = false;
        return true;
    }

    /// <summary>整页文本（用于跨页选区中「未加载/无布局」的中间页按整页占位）。</summary>
    public void SetFullPagePlaceholder(int pageIndex)
    {
        Anchor = new TextCaretPosition(pageIndex, 0, false);
        Focus = new TextCaretPosition(pageIndex, int.MaxValue, true);
        IsDragging = false;
    }

    /// <summary>直接设置 anchor/focus（例如由外部恢复选区）。</summary>
    public void SetSelection(TextCaretPosition anchor, TextCaretPosition focus, bool dragging = false)
    {
        Anchor = anchor;
        Focus = focus;
        IsDragging = dragging;
    }

    /// <summary>
    /// 计算选区范围：同一页内为单个区间；跨页时首页 anchor→页末、中间页整页、末页页首→focus。
    /// 仅包含 layoutLookup 能返回布局且非空的页面。
    /// </summary>
    public IReadOnlyList<TextSelectionRange> GetRanges(Func<int, PageTextLayout?> layoutLookup)
    {
        if (Anchor is null || Focus is null || layoutLookup is null) return Array.Empty<TextSelectionRange>();

        var a = Anchor;
        var f = Focus;
        var ranges = new List<TextSelectionRange>();

        if (a.PageIndex == f.PageIndex)
        {
            var layout = layoutLookup(a.PageIndex);
            if (layout is null || layout.Chars.Count == 0) return Array.Empty<TextSelectionRange>();
            var ao = CaretOffset(a, layout.Chars.Count);
            var fo = CaretOffset(f, layout.Chars.Count);
            var start = Math.Min(ao, fo);
            var end = Math.Max(ao, fo);
            if (end > start) ranges.Add(new TextSelectionRange(a.PageIndex, start, end));
            return ranges;
        }

        var forward = a.PageIndex < f.PageIndex;
        var firstPage = forward ? a.PageIndex : f.PageIndex;
        var lastPage = forward ? f.PageIndex : a.PageIndex;

        // 注意：跨页时 anchor 与 focus 各在自己页上定义起点/终点。
        // 正向（anchor 页 < focus 页）：首页从 anchor 到页末，末页从页首到 focus；
        // 反向（anchor 页 > focus 页）：选区从 focus 页（focus → 页末）到 anchor 页（页首 → anchor）。
        for (var p = firstPage; p <= lastPage; p++)
        {
            var layout = layoutLookup(p);
            if (layout is null || layout.Chars.Count == 0) continue;
            int start, end;
            if (forward)
            {
                if (p == firstPage)
                {
                    start = CaretOffset(a, layout.Chars.Count);
                    end = layout.Chars.Count;
                }
                else if (p == lastPage)
                {
                    start = 0;
                    end = CaretOffset(f, layout.Chars.Count);
                }
                else
                {
                    start = 0;
                    end = layout.Chars.Count;
                }
            }
            else
            {
                // 反向跨页：选区从 focus 页到 anchor 页
                if (p == firstPage)
                {
                    start = CaretOffset(f, layout.Chars.Count);
                    end = layout.Chars.Count;
                }
                else if (p == lastPage)
                {
                    start = 0;
                    end = CaretOffset(a, layout.Chars.Count);
                }
                else
                {
                    start = 0;
                    end = layout.Chars.Count;
                }
            }
            start = Math.Clamp(start, 0, layout.Chars.Count);
            end = Math.Clamp(end, 0, layout.Chars.Count);
            if (end > start) ranges.Add(new TextSelectionRange(p, start, end));
        }

        return ranges;
    }

    /// <summary>提取选区文本（按页/字符流顺序；页边界插入换行；清洗多余空格与空行）。</summary>
    public string GetSelectedText(Func<int, PageTextLayout?> layoutLookup)
    {
        var ranges = GetRanges(layoutLookup);
        if (ranges.Count == 0) return string.Empty;

        var sb = new StringBuilder();
        foreach (var range in ranges.OrderBy(r => r.PageIndex).ThenBy(r => r.StartCharIndex))
        {
            var layout = layoutLookup(range.PageIndex);
            if (layout is null) continue;
            var end = Math.Min(range.EndCharIndexExclusive, layout.Chars.Count);
            for (var i = Math.Max(0, range.StartCharIndex); i < end; i++)
            {
                sb.Append(layout.Chars[i].Text);
            }
            // 页边界：若非空且未以换行结尾，补一个换行
            if (sb.Length > 0 && sb[^1] != '\n' && sb[^1] != '\r')
            {
                sb.Append('\n');
            }
        }

        return NormalizeSelectedText(sb.ToString());
    }

    /// <summary>按页返回选区高亮矩形（归一化坐标，已按行合并）。</summary>
    public IReadOnlyList<(int PageIndex, IReadOnlyList<(double X, double Y, double W, double H)> Rects)> GetHighlights(
        Func<int, PageTextLayout?> layoutLookup, IEnumerable<int>? pageFilter = null)
    {
        var ranges = GetRanges(layoutLookup);
        var filter = pageFilter is null ? null : new HashSet<int>(pageFilter);
        var result = new List<(int, IReadOnlyList<(double, double, double, double)>)>();
        foreach (var range in ranges)
        {
            if (filter is not null && !filter.Contains(range.PageIndex)) continue;
            var layout = layoutLookup(range.PageIndex);
            if (layout is null) continue;
            var rects = BuildHighlightRects(layout, range.StartCharIndex, range.EndCharIndexExclusive);
            result.Add((range.PageIndex, rects));
        }
        return result;
    }

    /// <summary>把连续字符范围按行合并为尽量少的归一化矩形。</summary>
    public static IReadOnlyList<(double X, double Y, double W, double H)> BuildHighlightRects(
        PageTextLayout layout, int startCharIndex, int endCharIndexExclusive)
    {
        var rects = new List<(double X, double Y, double W, double H)>();
        var start = Math.Max(0, startCharIndex);
        var end = Math.Min(endCharIndexExclusive, layout.Chars.Count);
        if (end <= start) return rects;

        // 按行分组收集有面积的非空白字符框
        var byLine = new Dictionary<int, List<PageTextChar>>();
        for (var i = start; i < end; i++)
        {
            var c = layout.Chars[i];
            if (!c.HasBox || c.IsWhitespace || c.W <= 0 || c.H <= 0) continue;
            if (!byLine.TryGetValue(c.LineIndex, out var list))
            {
                list = new List<PageTextChar>();
                byLine[c.LineIndex] = list;
            }
            list.Add(c);
        }

        foreach (var line in byLine.Keys.OrderBy(k => k))
        {
            var list = byLine[line];
            double curX = double.MaxValue, curY = double.MaxValue, curR = double.MinValue, curB = double.MinValue;
            double lastRight = double.MinValue;

            foreach (var c in list.OrderBy(c => c.X))
            {
                var gapTolerance = Math.Max(0.003, c.H * 0.45);
                var sameBand = curX != double.MaxValue && c.Y < curB && c.Bottom > curY;
                var contiguous = lastRight == double.MinValue || c.X - lastRight <= gapTolerance;
                if (curX != double.MaxValue && sameBand && contiguous)
                {
                    curX = Math.Min(curX, c.X);
                    curY = Math.Min(curY, c.Y);
                    curR = Math.Max(curR, c.Right);
                    curB = Math.Max(curB, c.Bottom);
                }
                else
                {
                    if (curX != double.MaxValue) rects.Add((curX, curY, curR - curX, curB - curY));
                    curX = c.X; curY = c.Y; curR = c.Right; curB = c.Bottom;
                }
                lastRight = Math.Max(lastRight, c.Right);
            }
            if (curX != double.MaxValue) rects.Add((curX, curY, curR - curX, curB - curY));
        }

        return rects;
    }

    /// <summary>
    /// 按选区范围计算「字符框增量矩形」用于混合合并（避免空格在合并相邻字符时被抹掉）：
    /// 直接给出已按行合并的连续字符段，段间空隙保留。
    /// </summary>
    public static IReadOnlyList<(double X, double Y, double W, double H)> BuildSelectionRects(
        PageTextLayout layout, int startCharIndex, int endCharIndexExclusive)
        => BuildHighlightRects(layout, startCharIndex, endCharIndexExclusive);

    /// <summary>清洗复制文本：统一换行/空白、折叠多余空行、去除首尾空白。</summary>
    public static string NormalizeSelectedText(string raw)
    {
        if (string.IsNullOrEmpty(raw)) return string.Empty;
        var s = raw.Replace("\r\n", "\n").Replace('\r', '\n').Replace('\u00A0', ' ');
        var lines = s.Split('\n');
        var cleaned = new List<string>();
        foreach (var line in lines)
        {
            // 折叠行内连续空格/制表符
            var sb = new StringBuilder(line.Length);
            var prevSpace = false;
            foreach (var ch in line)
            {
                if (ch == ' ' || ch == '\t')
                {
                    if (!prevSpace) sb.Append(' ');
                    prevSpace = true;
                }
                else
                {
                    sb.Append(ch);
                    prevSpace = false;
                }
            }
            cleaned.Add(sb.ToString().TrimEnd());
        }

        // 去除首尾空行
        while (cleaned.Count > 0 && cleaned[0].Trim().Length == 0) cleaned.RemoveAt(0);
        while (cleaned.Count > 0 && cleaned[^1].Trim().Length == 0) cleaned.RemoveAt(cleaned.Count - 1);

        // 折叠 3+ 连续空行为 1 个空行（保留段落间隔）
        var result = new List<string>(cleaned.Count);
        var blankRun = 0;
        foreach (var line in cleaned)
        {
            if (line.Length == 0)
            {
                blankRun++;
                if (blankRun <= 1) result.Add(string.Empty);
            }
            else
            {
                blankRun = 0;
                result.Add(line);
            }
        }
        return string.Join("\n", result).Trim();
    }

    /// <summary>
    /// 命中测试：优先命中字符框（含容差），否则找最近行并定位水平最近字符；
    /// 返回 caret 位置（字符索引 + 是否位于字符之后）。
    /// </summary>
    public static TextCaretPosition? HitTest(PageTextLayout? layout, int pageIndex, double u, double v,
        double toleranceU = 0.012, double toleranceV = 0.012, bool forDrag = false)
    {
        if (layout is null || layout.Chars.Count == 0) return null;

        // 若布局只有空白/虚拟字符（无任何可见字符框），仍允许按行兜底定位
        PageTextChar? best = null;
        var bestDist = double.MaxValue;
        var bestArea = double.MaxValue;
        for (var i = 0; i < layout.Chars.Count; i++)
        {
            var c = layout.Chars[i];
            if (!c.HasBox || c.IsWhitespace || c.W <= 0 || c.H <= 0) continue;
            var dx = u < c.X ? c.X - u : (u > c.Right ? u - c.Right : 0);
            var dy = v < c.Y ? c.Y - v : (v > c.Bottom ? v - c.Bottom : 0);
            if (dx > toleranceU || dy > toleranceV) continue;
            var dist = dx * dx + dy * dy;
            var area = c.W * c.H;
            if (dist < bestDist - 1e-12 || (Math.Abs(dist - bestDist) <= 1e-12 && area < bestArea))
            {
                best = c;
                bestDist = dist;
                bestArea = area;
            }
        }
        if (best is not null)
        {
            // 字符框内点击：左半 ⇒ 字符前，右半 ⇒ 字符后（统一 caret 语义）。
            // 特殊处理：OCR 词展开的近似字符框允许整词命中时按词内字符中心定位。
            return new TextCaretPosition(pageIndex, best.Index, u > best.CenterX);
        }

        // 最近行（仅当点击位置距行框足够近时才吸附，避免点击页边空白误选）
        PageTextLine? nearestLine = null;
        var lineDist = double.MaxValue;
        foreach (var line in layout.Lines)
        {
            var d = v < line.Top ? line.Top - v : (v > line.Bottom ? v - line.Bottom : 0);
            if (line.Top == 0 && line.Bottom == 0) d = Math.Abs(v - 0.5);
            if (d < lineDist)
            {
                lineDist = d;
                nearestLine = line;
            }
        }

        var maxSnapDist = Math.Max(toleranceV * 5.0, 0.04);
        if (nearestLine is not null && lineDist <= maxSnapDist)
        {
            PageTextChar? lineBest = null;
            var lineBestDist = double.MaxValue;
            for (var i = nearestLine.StartCharIndex; i < nearestLine.EndCharIndexExclusive && i < layout.Chars.Count; i++)
            {
                var c = layout.Chars[i];
                if (!c.HasBox || c.IsWhitespace || c.W <= 0) continue;
                var dx = u < c.X ? c.X - u : (u > c.Right ? u - c.Right : 0);
                if (dx < lineBestDist)
                {
                    lineBestDist = dx;
                    lineBest = c;
                }
            }
            if (lineBest is not null)
            {
                return new TextCaretPosition(pageIndex, lineBest.Index, u > lineBest.CenterX);
            }
        }

        // 兜底：按中心距离找最近可见字符
        PageTextChar? nearest = null;
        var nearestDist = double.MaxValue;
        for (var i = 0; i < layout.Chars.Count; i++)
        {
            var c = layout.Chars[i];
            if (!c.HasBox || c.IsWhitespace || c.W <= 0) continue;
            var d = (c.CenterX - u) * (c.CenterX - u) + (c.CenterY - v) * (c.CenterY - v);
            if (d < nearestDist)
            {
                nearestDist = d;
                nearest = c;
            }
        }
        return nearest is null ? null : new TextCaretPosition(pageIndex, nearest.Index, u > nearest.CenterX);
    }

    private static int CaretOffset(TextCaretPosition caret, int charCount)
    {
        var raw = (long)caret.CharIndex + (caret.After ? 1L : 0L);
        if (raw <= 0) return 0;
        if (raw >= charCount) return charCount;
        return (int)raw;
    }

    private static PageTextWord? FindWord(PageTextLayout layout, int charIndex)
    {
        if (charIndex < 0 || charIndex >= layout.Chars.Count) return null;
        var c = layout.Chars[charIndex];
        if (c.WordIndex >= 0 && c.WordIndex < layout.Words.Count)
        {
            var w = layout.Words[c.WordIndex];
            if (charIndex >= w.StartCharIndex && charIndex < w.EndCharIndexExclusive) return w;
        }
        // 落在空白/行末：在同一行找距离最近的词
        var line = FindLine(layout, charIndex);
        PageTextWord? best = null;
        var bestDist = double.MaxValue;
        foreach (var w in layout.Words)
        {
            if (line is not null && w.LineIndex != line.Index) continue;
            var d = Math.Abs(w.X + w.Width / 2 - c.CenterX) + Math.Abs(w.Y + w.Height / 2 - c.CenterY);
            if (d < bestDist)
            {
                bestDist = d;
                best = w;
            }
        }
        return best;
    }

    private static PageTextLine? FindLine(PageTextLayout layout, int charIndex)
    {
        if (charIndex < 0 || charIndex >= layout.Chars.Count) return null;
        var lineIndex = layout.Chars[charIndex].LineIndex;
        if (lineIndex >= 0 && lineIndex < layout.Lines.Count && layout.Lines[lineIndex].Index == lineIndex)
        {
            return layout.Lines[lineIndex];
        }
        return layout.Lines.FirstOrDefault(l => charIndex >= l.StartCharIndex && charIndex < l.EndCharIndexExclusive);
    }
}
