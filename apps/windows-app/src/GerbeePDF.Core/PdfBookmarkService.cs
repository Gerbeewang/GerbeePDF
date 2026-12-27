// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

/// <summary>
/// 书签增强服务（#17）：目录页解析（点线+页码+偏移+缩进层级）、标题层级生成、TXT/CSV 导入导出、树安全调序/拖拽防自环、无损写入保留批注表单元数据。
/// </summary>
public static class PdfBookmarkService
{
    private static readonly Regex TocLineRegex = new(@"^(?<indent>\s*)(?<title>.+?)(?:[\.·…_\-\s]{2,}|\s{2,})(?<page>\d{1,5})\s*$", RegexOptions.Compiled);

    public static List<BookmarkItem> ParseTocText(string text, int pageOffset = 0, int maxPages = int.MaxValue)
    {
        var roots = new List<BookmarkItem>();
        var stack = new List<(int Indent, BookmarkItem Item)>();
        foreach (var rawLine in text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var m = TocLineRegex.Match(rawLine);
            if (!m.Success) continue;
            var indent = m.Groups["indent"].Value.Replace("\t", "    ").Length;
            var title = m.Groups["title"].Value.Trim().TrimEnd('.', '·', '…');
            if (string.IsNullOrEmpty(title)) continue;
            if (!int.TryParse(m.Groups["page"].Value, out var page1)) continue;
            var pageIdx = Math.Clamp(page1 + pageOffset - 1, 0, Math.Max(0, maxPages - 1));
            var item = new BookmarkItem { Title = title, PageIndex = pageIdx };

            while (stack.Count > 0 && stack[^1].Indent >= indent)
                stack.RemoveAt(stack.Count - 1);

            if (stack.Count == 0) roots.Add(item);
            else stack[^1].Item.Children.Add(item);

            stack.Add((indent, item));
        }
        return roots;
    }

    public static List<BookmarkItem> ParseFromTocPages(string inputPath, int pageOffset = 0, string? password = null)
    {
        var total = PdfRenderService.GetPageCount(inputPath, password);
        var scanPages = Enumerable.Range(0, Math.Min(total, 12)).ToList();
        var texts = PdfRenderService.ExtractText(inputPath, scanPages, password);
        var combined = string.Join("\n", texts.Select(t => t.Text));
        return ParseTocText(combined, pageOffset, total);
    }

    public static List<BookmarkItem> GenerateFromHeadings(string inputPath, string? password = null)
    {
        var blocks = PdfLayoutAnalyzer.Analyze(inputPath, null, password)
            .Where(b => b.Kind == LayoutBlockKind.Heading && !string.IsNullOrWhiteSpace(b.Text))
            .ToList();
        var roots = new List<BookmarkItem>();
        var stack = new List<(int Level, BookmarkItem Item)>();
        foreach (var b in blocks)
        {
            var lvl = Math.Clamp(b.HeadingLevel, 1, 6);
            var item = new BookmarkItem { Title = b.Text.Trim(), PageIndex = b.PageIndex };
            while (stack.Count > 0 && stack[^1].Level >= lvl) stack.RemoveAt(stack.Count - 1);
            if (stack.Count == 0) roots.Add(item);
            else stack[^1].Item.Children.Add(item);
            stack.Add((lvl, item));
        }
        return roots;
    }

    public static string ExportToText(IReadOnlyList<BookmarkItem> items, bool asCsv = false)
    {
        var sb = new StringBuilder();
        if (asCsv) sb.AppendLine("层级,标题,页码");
        void Walk(IReadOnlyList<BookmarkItem> list, int level)
        {
            foreach (var it in list)
            {
                if (asCsv)
                {
                    var t = it.Title.Replace("\"", "\"\"");
                    sb.AppendLine($"{level},\"{t}\",{it.PageIndex + 1}");
                }
                else
                {
                    sb.AppendLine($"{new string(' ', level * 2)}{it.Title}\t{it.PageIndex + 1}");
                }
                if (it.Children.Count > 0) Walk(it.Children, level + 1);
            }
        }
        Walk(items, 0);
        return sb.ToString();
    }

    public static List<BookmarkItem> ImportFromFile(string path, int pageOffset = 0, int maxPages = int.MaxValue)
    {
        var content = PdfRenameFromListService.ReadTextAutoEncoding(path);
        var ext = Path.GetExtension(path).ToLowerInvariant();
        if (ext == ".csv")
        {
            var (_, rows) = PdfRenameFromListService.ParseCsvOrTsv(content);
            var roots = new List<BookmarkItem>();
            var stack = new List<(int Level, BookmarkItem Item)>();
            foreach (var r in rows)
            {
                var title = r.GetValueOrDefault("标题", r.GetValueOrDefault("title", "")).Trim();
                if (string.IsNullOrEmpty(title)) continue;
                int.TryParse(r.GetValueOrDefault("层级", r.GetValueOrDefault("level", "0")), out var lvl);
                int.TryParse(r.GetValueOrDefault("页码", r.GetValueOrDefault("page", "1")), out var p1);
                var item = new BookmarkItem { Title = title, PageIndex = Math.Clamp(p1 + pageOffset - 1, 0, Math.Max(0, maxPages - 1)) };
                while (stack.Count > 0 && stack[^1].Level >= lvl) stack.RemoveAt(stack.Count - 1);
                if (stack.Count == 0) roots.Add(item);
                else stack[^1].Item.Children.Add(item);
                stack.Add((lvl, item));
            }
            return roots;
        }
        // TXT 支持 tab 分隔或点线 TOC
        var tabItems = new List<BookmarkItem>();
        var tStack = new List<(int Indent, BookmarkItem Item)>();
        foreach (var line in content.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var indent = line.TakeWhile(c => c == ' ').Count();
            var parts = line.Trim().Split('\t');
            if (parts.Length >= 2 && int.TryParse(parts[^1].Trim(), out var p1))
            {
                var item = new BookmarkItem { Title = parts[0].Trim(), PageIndex = Math.Clamp(p1 + pageOffset - 1, 0, Math.Max(0, maxPages - 1)) };
                while (tStack.Count > 0 && tStack[^1].Indent >= indent) tStack.RemoveAt(tStack.Count - 1);
                if (tStack.Count == 0) tabItems.Add(item);
                else tStack[^1].Item.Children.Add(item);
                tStack.Add((indent, item));
            }
        }
        return tabItems.Count > 0 ? tabItems : ParseTocText(content, pageOffset, maxPages);
    }

    /// <summary>无损写入书签：Modify 模式原位更新 Outlines，100% 保留批注、表单与文档元数据。</summary>
    public static void WriteLossless(IReadOnlyList<BookmarkItem> bookmarks, string inputPath, string outputPath, string? password = null)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Modify, password);
        doc.Outlines.Clear();
        void AddRecursive(PdfOutlineCollection col, IReadOnlyList<BookmarkItem> items)
        {
            foreach (var it in items)
            {
                var pIdx = Math.Clamp(it.PageIndex, 0, Math.Max(0, doc.PageCount - 1));
                var ol = col.Add(it.Title, doc.Pages[pIdx], opened: true);
                if (it.Children.Count > 0) AddRecursive(ol.Outlines, it.Children);
            }
        }
        AddRecursive(doc.Outlines, bookmarks);
        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    // 树操作（防拖入自身子孙造成整棵子树丢失）
    public static bool ContainsDescendant(BookmarkItem node, string targetId)
    {
        foreach (var ch in node.Children)
        {
            if (ch.Id == targetId || ContainsDescendant(ch, targetId)) return true;
        }
        return false;
    }

    public static bool MoveSibling(List<BookmarkItem> list, string id, bool up)
    {
        var idx = list.FindIndex(x => x.Id == id);
        if (idx >= 0)
        {
            var target = up ? idx - 1 : idx + 1;
            if (target < 0 || target >= list.Count) return false;
            (list[idx], list[target]) = (list[target], list[idx]);
            return true;
        }
        foreach (var item in list)
            if (MoveSibling(item.Children, id, up)) return true;
        return false;
    }

    public static bool MoveAfter(List<BookmarkItem> roots, string movingId, string targetId)
    {
        if (movingId == targetId) return false;
        var moving = FindNode(roots, movingId);
        if (moving is null || ContainsDescendant(moving, targetId)) return false;
        if (!RemoveNode(roots, movingId)) return false;
        return InsertAfter(roots, targetId, moving);
    }

    private static BookmarkItem? FindNode(List<BookmarkItem> list, string id)
    {
        foreach (var it in list)
        {
            if (it.Id == id) return it;
            var f = FindNode(it.Children, id);
            if (f is not null) return f;
        }
        return null;
    }

    public static bool RemoveNode(List<BookmarkItem> list, string id)
    {
        var idx = list.FindIndex(x => x.Id == id);
        if (idx >= 0) { list.RemoveAt(idx); return true; }
        foreach (var it in list)
            if (RemoveNode(it.Children, id)) return true;
        return false;
    }

    private static bool InsertAfter(List<BookmarkItem> list, string targetId, BookmarkItem node)
    {
        var idx = list.FindIndex(x => x.Id == targetId);
        if (idx >= 0) { list.Insert(idx + 1, node); return true; }
        foreach (var it in list)
            if (InsertAfter(it.Children, targetId, node)) return true;
        return false;
    }
}
