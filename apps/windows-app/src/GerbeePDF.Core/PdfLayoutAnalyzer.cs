// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using UglyToad.PdfPig.Content;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

public enum LayoutBlockKind
{
    Heading,
    Paragraph,
    ListItem,
    CodeBlock,
    Table
}

public sealed record LayoutBlock(
    LayoutBlockKind Kind,
    int PageIndex,
    string Text,
    int HeadingLevel = 0,
    List<List<string>>? TableRows = null,
    double FontSize = 12,
    double TopY = 0);

public enum MarkdownTableMode
{
    Markdown,
    Html,
    Plain
}

public sealed record MarkdownExportOptions(
    IReadOnlyList<int>? PageIndices = null,
    MarkdownTableMode TableMode = MarkdownTableMode.Markdown,
    bool IncludePageComments = true,
    bool UseOcrForScans = false);

public sealed record MarkdownExportResult(
    string Markdown,
    int HeadingCount,
    int ParagraphCount,
    int ListCount,
    int TableCount);

/// <summary>
/// 公共版面分析底座（#11/#12/#13/#17）：标题层级、段落、列表、代码块、表格识别（页眉页脚不误吞页顶标题）。
/// </summary>
public static class PdfLayoutAnalyzer
{
    private static readonly Regex PageNumRegex = new(@"^\s*(?:第\s*\d+\s*页(?:\s*/\s*共\s*\d+\s*页)?|\d+\s*/\s*\d+|-\s*\d+\s*-|page\s+\d+(?:\s+of\s+\d+)?)\s*$", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex BulletRegex = new(@"^\s*(?:[•·▪◦●\-*–—]\s+|\d{1,3}[\.、\)]\s+|[（(]?\d{1,2}[）)]\s*)", RegexOptions.Compiled);

    public static List<LayoutBlock> Analyze(
        string inputPath,
        IReadOnlyList<int>? pageIndices = null,
        string? password = null,
        Func<int, string?>? ocrPageProvider = null)
    {
        var bytes = File.ReadAllBytes(inputPath);
        var opt = string.IsNullOrEmpty(password) ? new PdfPigParsingOptions() : new PdfPigParsingOptions { Password = password };
        using var pig = PdfPigDocument.Open(bytes, opt);

        var targets = pageIndices is { Count: > 0 }
            ? pageIndices.Where(i => i >= 0 && i < pig.NumberOfPages).Distinct().OrderBy(i => i).ToList()
            : Enumerable.Range(0, pig.NumberOfPages).ToList();

        var allBlocks = new List<LayoutBlock>();
        var fontSizes = new List<double>();

        // 预收集字号分布以计算正文基线字号
        foreach (var pIdx in targets)
        {
            var page = pig.GetPage(pIdx + 1);
            foreach (var letter in page.Letters)
            {
                if (letter.PointSize is >= 4 and <= 120) fontSizes.Add(Math.Round(letter.PointSize * 2) / 2.0);
            }
        }
        var bodyFontSize = fontSizes.Count > 0
            ? fontSizes.GroupBy(x => x).OrderByDescending(g => g.Count()).First().Key
            : 11.0;

        foreach (var pIdx in targets)
        {
            var page = pig.GetPage(pIdx + 1);
            var words = page.GetWords().ToList();
            if (words.Count == 0 && ocrPageProvider is not null)
            {
                var ocrText = ocrPageProvider(pIdx);
                if (!string.IsNullOrWhiteSpace(ocrText))
                {
                    foreach (var line in ocrText.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
                    {
                        var t = line.Trim();
                        if (string.IsNullOrEmpty(t)) continue;
                        var kind = BulletRegex.IsMatch(t) ? LayoutBlockKind.ListItem : LayoutBlockKind.Paragraph;
                        allBlocks.Add(new LayoutBlock(kind, pIdx, t, FontSize: bodyFontSize));
                    }
                }
                continue;
            }

            var lines = GroupWordsIntoLines(words);
            var pageH = page.Height;
            var filtered = FilterHeaderFooter(lines, pageH, bodyFontSize, pIdx == 0);

            // 识别等距多列表格段
            var i = 0;
            while (i < filtered.Count)
            {
                if (TryConsumeTable(filtered, i, out var rows, out var consumed))
                {
                    allBlocks.Add(new LayoutBlock(LayoutBlockKind.Table, pIdx, "", TableRows: rows, FontSize: bodyFontSize, TopY: filtered[i].TopY));
                    i += consumed;
                    continue;
                }

                var line = filtered[i];
                var text = line.Text.Trim();
                if (string.IsNullOrEmpty(text)) { i++; continue; }

                // 代码块（等宽字体特征）
                if (line.IsMonospace && text.Length > 0)
                {
                    var codeLines = new List<string> { line.Text };
                    var j = i + 1;
                    while (j < filtered.Count && filtered[j].IsMonospace)
                    {
                        codeLines.Add(filtered[j].Text);
                        j++;
                    }
                    allBlocks.Add(new LayoutBlock(LayoutBlockKind.CodeBlock, pIdx, string.Join("\n", codeLines), FontSize: line.FontSize, TopY: line.TopY));
                    i = j;
                    continue;
                }

                // 标题判定（字号明显大于正文字号）
                if (line.FontSize >= bodyFontSize * 1.22 && text.Length <= 120)
                {
                    var level = line.FontSize >= bodyFontSize * 1.65 ? 1
                        : line.FontSize >= bodyFontSize * 1.4 ? 2 : 3;
                    allBlocks.Add(new LayoutBlock(LayoutBlockKind.Heading, pIdx, text, HeadingLevel: level, FontSize: line.FontSize, TopY: line.TopY));
                    i++;
                    continue;
                }

                // 列表项
                if (BulletRegex.IsMatch(text))
                {
                    allBlocks.Add(new LayoutBlock(LayoutBlockKind.ListItem, pIdx, text, FontSize: line.FontSize, TopY: line.TopY));
                    i++;
                    continue;
                }

                // 合并连续正文行成为段落
                var sb = new StringBuilder(text);
                var prevBottom = line.BottomY;
                var prevFont = line.FontSize;
                var k = i + 1;
                while (k < filtered.Count)
                {
                    var next = filtered[k];
                    var nt = next.Text.Trim();
                    if (string.IsNullOrEmpty(nt)) break;
                    if (next.FontSize >= bodyFontSize * 1.22 || BulletRegex.IsMatch(nt) || next.IsMonospace) break;
                    if (TryConsumeTable(filtered, k, out _, out _)) break;
                    var gap = prevBottom - next.TopY;
                    if (gap > Math.Max(prevFont, next.FontSize) * 1.4) break;
                    sb.Append(NeedsSpace(sb.ToString(), nt) ? " " : "").Append(nt);
                    prevBottom = next.BottomY;
                    prevFont = next.FontSize;
                    k++;
                }

                allBlocks.Add(new LayoutBlock(LayoutBlockKind.Paragraph, pIdx, sb.ToString(), FontSize: line.FontSize, TopY: line.TopY));
                i = k;
            }
        }

        return allBlocks;
    }

    private sealed record VisualLine(string Text, List<Word> Words, double TopY, double BottomY, double FontSize, bool IsMonospace);

    private static List<VisualLine> GroupWordsIntoLines(List<Word> words)
    {
        if (words.Count == 0) return [];
        var sorted = words
            .Where(w => !string.IsNullOrWhiteSpace(w.Text))
            .OrderByDescending(w => w.BoundingBox.Bottom)
            .ThenBy(w => w.BoundingBox.Left)
            .ToList();

        var groups = new List<List<Word>>();
        foreach (var w in sorted)
        {
            var placed = false;
            var wy = w.BoundingBox.Bottom;
            foreach (var g in groups)
            {
                var gy = g[0].BoundingBox.Bottom;
                var tol = Math.Max(3.0, Math.Min(g[0].BoundingBox.Height, w.BoundingBox.Height) * 0.55);
                if (Math.Abs(wy - gy) <= tol)
                {
                    g.Add(w);
                    placed = true;
                    break;
                }
            }
            if (!placed) groups.Add([w]);
        }

        var lines = new List<VisualLine>();
        foreach (var g in groups.OrderByDescending(gr => gr.Max(x => x.BoundingBox.Top)))
        {
            var ordered = g.OrderBy(x => x.BoundingBox.Left).ToList();
            var sb = new StringBuilder();
            for (var i = 0; i < ordered.Count; i++)
            {
                if (i > 0)
                {
                    var gap = ordered[i].BoundingBox.Left - ordered[i - 1].BoundingBox.Right;
                    if (gap > Math.Max(1.8, ordered[i].BoundingBox.Height * 0.18)) sb.Append(' ');
                }
                sb.Append(ordered[i].Text);
            }
            var avgSize = ordered.SelectMany(w => w.Letters).Select(l => l.PointSize).DefaultIfEmpty(11.0).Average();
            var isMono = ordered.SelectMany(w => w.Letters)
                .Select(l => (l.FontName ?? "").ToLowerInvariant())
                .Any(fn => fn.Contains("consol") || fn.Contains("courier") || fn.Contains("mono") || fn.Contains("menlo"));
            lines.Add(new VisualLine(sb.ToString(), ordered, ordered.Max(x => x.BoundingBox.Top), ordered.Min(x => x.BoundingBox.Bottom), avgSize, isMono));
        }
        return lines;
    }

    private static List<VisualLine> FilterHeaderFooter(List<VisualLine> lines, double pageH, double bodyFontSize, bool isFirstPage)
    {
        var result = new List<VisualLine>();
        foreach (var line in lines)
        {
            var nearTop = line.TopY > pageH * 0.93;
            var nearBottom = line.BottomY < pageH * 0.07;
            // 仅剔除明确的页码行或小字号非首页页眉页脚，绝不误吞页顶主标题
            if ((nearTop || nearBottom) && PageNumRegex.IsMatch(line.Text))
                continue;
            if (isFirstPage && nearTop && line.FontSize >= bodyFontSize * 1.15)
            {
                result.Add(line);
                continue;
            }
            result.Add(line);
        }
        return result;
    }

    private static List<string> SplitLineIntoCells(VisualLine line)
    {
        if (line.Words.Count <= 1) return [line.Text.Trim()];
        var cells = new List<string>();
        var cur = new StringBuilder(line.Words[0].Text);
        for (var i = 1; i < line.Words.Count; i++)
        {
            var gap = line.Words[i].BoundingBox.Left - line.Words[i - 1].BoundingBox.Right;
            var colThreshold = Math.Max(14.0, line.FontSize * 1.45);
            if (gap >= colThreshold)
            {
                cells.Add(cur.ToString().Trim());
                cur.Clear();
            }
            else if (gap > Math.Max(1.8, line.FontSize * 0.18))
            {
                cur.Append(' ');
            }
            cur.Append(line.Words[i].Text);
        }
        cells.Add(cur.ToString().Trim());
        return cells;
    }

    private static bool TryConsumeTable(List<VisualLine> lines, int startIdx, out List<List<string>> rows, out int consumed)
    {
        rows = [];
        consumed = 0;
        if (startIdx + 1 >= lines.Count) return false;
        var firstCells = SplitLineIntoCells(lines[startIdx]);
        if (firstCells.Count < 2) return false;

        var candidate = new List<List<string>> { firstCells };
        var idx = startIdx + 1;
        while (idx < lines.Count)
        {
            var cells = SplitLineIntoCells(lines[idx]);
            if (cells.Count < 2 || Math.Abs(cells.Count - firstCells.Count) > 1) break;
            candidate.Add(cells);
            idx++;
        }

        if (candidate.Count >= 2 && candidate.All(r => r.Count >= 2))
        {
            var maxCols = candidate.Max(r => r.Count);
            rows = candidate.Select(r =>
            {
                var padded = new List<string>(r);
                while (padded.Count < maxCols) padded.Add("");
                return padded;
            }).ToList();
            consumed = candidate.Count;
            return true;
        }
        return false;
    }

    private static bool NeedsSpace(string left, string right)
    {
        if (string.IsNullOrEmpty(left) || string.IsNullOrEmpty(right)) return false;
        var lc = left[^1];
        var rc = right[0];
        if (IsCjk(lc) || IsCjk(rc)) return false;
        return true;
    }

    private static bool IsCjk(char c) => c >= 0x4E00 && c <= 0x9FFF;
}

/// <summary>
/// Markdown 生成器（#11）：支持 Markdown / HTML / 纯文本三种表格渲染与页码注释。
/// </summary>
public static class PdfMarkdownWriter
{
    public static MarkdownExportResult Export(
        string inputPath,
        MarkdownExportOptions options,
        string? password = null,
        Func<int, string?>? ocrPageProvider = null)
    {
        var blocks = PdfLayoutAnalyzer.Analyze(inputPath, options.PageIndices, password, ocrPageProvider);
        var sb = new StringBuilder();
        int headings = 0, paras = 0, lists = 0, tables = 0;
        int? lastPage = null;

        foreach (var b in blocks)
        {
            if (options.IncludePageComments && lastPage != b.PageIndex)
            {
                if (sb.Length > 0) sb.AppendLine();
                sb.AppendLine($"<!-- page {b.PageIndex + 1} -->");
                lastPage = b.PageIndex;
            }

            switch (b.Kind)
            {
                case LayoutBlockKind.Heading:
                    headings++;
                    var hashes = new string('#', Math.Clamp(b.HeadingLevel, 1, 6));
                    sb.AppendLine($"{hashes} {b.Text}");
                    sb.AppendLine();
                    break;
                case LayoutBlockKind.ListItem:
                    lists++;
                    var normalized = Regex.Replace(b.Text, @"^\s*[•·▪◦●–—]\s+", "- ");
                    sb.AppendLine(normalized);
                    break;
                case LayoutBlockKind.CodeBlock:
                    sb.AppendLine("```");
                    sb.AppendLine(b.Text);
                    sb.AppendLine("```");
                    sb.AppendLine();
                    break;
                case LayoutBlockKind.Table when b.TableRows is { Count: > 0 }:
                    tables++;
                    AppendTable(sb, b.TableRows, options.TableMode);
                    sb.AppendLine();
                    break;
                default:
                    paras++;
                    sb.AppendLine(b.Text);
                    sb.AppendLine();
                    break;
            }
        }

        return new MarkdownExportResult(sb.ToString().TrimEnd() + "\n", headings, paras, lists, tables);
    }

    private static void AppendTable(StringBuilder sb, List<List<string>> rows, MarkdownTableMode mode)
    {
        if (rows.Count == 0) return;
        switch (mode)
        {
            case MarkdownTableMode.Html:
                sb.AppendLine("<table>");
                for (var r = 0; r < rows.Count; r++)
                {
                    sb.AppendLine("  <tr>");
                    var tag = r == 0 ? "th" : "td";
                    foreach (var c in rows[r])
                        sb.AppendLine($"    <{tag}>{System.Net.WebUtility.HtmlEncode(c)}</{tag}>");
                    sb.AppendLine("  </tr>");
                }
                sb.AppendLine("</table>");
                break;
            case MarkdownTableMode.Plain:
                foreach (var r in rows)
                    sb.AppendLine(string.Join("\t", r));
                break;
            default:
                var header = rows[0];
                sb.AppendLine("| " + string.Join(" | ", header.Select(EscapeMdCell)) + " |");
                sb.AppendLine("| " + string.Join(" | ", header.Select(_ => "---")) + " |");
                for (var r = 1; r < rows.Count; r++)
                    sb.AppendLine("| " + string.Join(" | ", rows[r].Select(EscapeMdCell)) + " |");
                break;
        }
    }

    private static string EscapeMdCell(string s) => s.Replace("|", "\\|").Replace("\r", " ").Replace("\n", " ");
}
