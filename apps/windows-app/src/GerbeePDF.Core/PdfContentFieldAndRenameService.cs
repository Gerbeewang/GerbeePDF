// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

public sealed record ExtractedField(string Key, string Value, int PageIndex, double Confidence);

public sealed record RenamePreviewItem(
    string SourcePath,
    string CurrentName,
    string ProposedName,
    string DestinationPath,
    bool Selected,
    bool NeedsReview,
    string SourceSummary,
    double Confidence);

public sealed record RenameExecutionResult(
    int RenamedCount,
    int SkippedCount,
    string? UndoLogPath,
    List<string> Errors);

public sealed record RenameUndoEntry(string OldPath, string NewPath);

/// <summary>
/// 内容字段提取（#2/#12）+ 按内文批量重命名（#2）+ 按外部 CSV/TSV 清单批量改名（#18），共享撤销日志。
/// </summary>
public static class PdfContentFieldExtractor
{
    public static List<ExtractedField> ExtractFromPages(IReadOnlyList<ExtractedPageText> pages, string rule = "invoice", Dictionary<string, string>? customRegex = null)
    {
        var results = new List<ExtractedField>();
        var fullText = string.Join("\n", pages.Select(p => p.Text));
        var firstPage = pages.FirstOrDefault()?.Text ?? "";

        void TryAdd(string key, string pattern, int group = 1, double conf = 0.88)
        {
            if (results.Any(r => r.Key == key)) return;
            for (var i = 0; i < pages.Count; i++)
            {
                var m = Regex.Match(pages[i].Text, pattern, RegexOptions.IgnoreCase | RegexOptions.Multiline);
                if (m.Success)
                {
                    var val = (group < m.Groups.Count ? m.Groups[group].Value : m.Value).Trim();
                    if (!string.IsNullOrEmpty(val))
                    {
                        results.Add(new ExtractedField(key, val, pages[i].PageIndex, conf));
                        return;
                    }
                }
            }
        }

        if (customRegex is not null)
        {
            foreach (var (k, pat) in customRegex)
            {
                try { TryAdd(k, pat, 1, 0.90); } catch { }
            }
        }

        switch ((rule ?? "invoice").Trim().ToLowerInvariant())
        {
            case "invoice":
                TryAdd("发票号码", @"(?:发票号码|Invoice\s*(?:Number|No\.?))[\s:：#]*([A-Za-z0-9\-]{6,24})");
                TryAdd("发票代码", @"(?:发票代码|Invoice\s*Code)[\s:：]*(\d{8,14})");
                TryAdd("开票日期", @"(?:开票日期|日期|Date)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("金额", @"(?:价税合计|合计金额|小写|Total|Amount)[\s:：￥¥$]*([0-9,]+\.\d{2})");
                TryAdd("销售方", @"(?:销售方名称|销方名称|名称)[\s:：]*([^\r\n]{2,40})");
                break;
            case "contract":
                TryAdd("合同编号", @"(?:合同编号|协议编号|Contract\s*No\.?)[\s:：]*([A-Za-z0-9\-_/]{4,32})");
                TryAdd("甲方", @"(?:甲方|委托方)[\s:：]*([^\r\n]{2,40})");
                TryAdd("乙方", @"(?:乙方|受托方)[\s:：]*([^\r\n]{2,40})");
                TryAdd("签署日期", @"(?:签署日期|签订日期|日期)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("金额", @"(?:合同金额|总金额|总价)[\s:：￥¥$]*([0-9,]+(?:\.\d{1,2})?)");
                break;
            case "waybill":
                TryAdd("运单号", @"(?:运单号|快递单号|单号|Tracking\s*No\.?)[\s:：]*([A-Za-z0-9\-]{6,28})");
                TryAdd("日期", @"(?:寄件日期|日期|Date)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("收件人", @"(?:收件人|收货人)[\s:：]*([^\r\n]{2,30})");
                break;
        }

        // 通用标题兜底
        var titleLine = firstPage.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
            .Select(l => l.Trim())
            .FirstOrDefault(l => l.Length is >= 2 and <= 60);
        if (!string.IsNullOrEmpty(titleLine) && results.All(r => r.Key != "标题"))
        {
            results.Add(new ExtractedField("标题", titleLine, pages.FirstOrDefault()?.PageIndex ?? 0, 0.65));
        }

        // 启发式日期/编号兜底（防止全部落空）
        if (results.All(r => r.Key != "开票日期" && r.Key != "日期" && r.Key != "签署日期"))
        {
            TryAdd("日期", @"(\d{4}[年\-/]\d{1,2}[月\-/]\d{1,2}日?)", 1, 0.55);
        }
        return results;
    }

    public static string SanitizeFileName(string name)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var clean = new string(name.Select(c => invalid.Contains(c) || c == '/' || c == '\\' ? '_' : c).ToArray()).Trim();
        clean = Regex.Replace(clean, @"\s+", " ");
        if (clean.Length > 120) clean = clean[..120].Trim();
        return clean;
    }

    public static string FormatDateIfMatched(string raw, string fmt)
    {
        var norm = Regex.Replace(raw, @"[年月日/\.]", "-").TrimEnd('-');
        if (DateTime.TryParse(norm, out var dt))
            return dt.ToString(fmt);
        return raw;
    }

    public static string RenderTemplate(string template, Dictionary<string, string> fields, int index1Based, string originalBaseName)
    {
        var missing = false;
        var rendered = Regex.Replace(template, @"\{([^}:]+)(?::([^}]+))?\}", m =>
        {
            var key = m.Groups[1].Value.Trim();
            var fmt = m.Groups[2].Success ? m.Groups[2].Value.Trim() : "";
            if (key is "序号" or "index")
            {
                var width = int.TryParse(fmt, out var w) && w > 0 ? w : 1;
                return index1Based.ToString().PadLeft(width, '0');
            }
            if (key is "原文件名" or "name")
            {
                return originalBaseName;
            }
            if (fields.TryGetValue(key, out var val) && !string.IsNullOrWhiteSpace(val))
            {
                return !string.IsNullOrEmpty(fmt) ? FormatDateIfMatched(val, fmt) : val;
            }
            missing = true;
            return "";
        });

        rendered = SanitizeFileName(rendered).Trim('_', '-', ' ');
        if (string.IsNullOrEmpty(rendered) || missing)
            return string.IsNullOrEmpty(rendered) ? originalBaseName : rendered;
        return rendered;
    }
}

public static class PdfRenameEngine
{
    public static string DefaultUndoLogPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "rename-undo.json");

    public static List<RenamePreviewItem> BuildPreview(
        IReadOnlyList<string> filePaths,
        string rule = "invoice",
        string template = "{发票号码}_{开票日期:yyyyMMdd}",
        Dictionary<string, string>? customRegex = null,
        bool conflictSkip = false,
        string? password = null,
        Func<string, string?>? ocrProvider = null)
    {
        var items = new List<RenamePreviewItem>();
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < filePaths.Count; i++)
        {
            var src = filePaths[i];
            if (!File.Exists(src)) continue;
            var dir = Path.GetDirectoryName(src) ?? ".";
            var origName = Path.GetFileName(src);
            var origBase = Path.GetFileNameWithoutExtension(src);
            var ext = Path.GetExtension(src);
            if (string.IsNullOrEmpty(ext)) ext = ".pdf";

            var pages = PdfRenderService.ExtractText(src, null, password);
            if (pages.All(p => string.IsNullOrWhiteSpace(p.Text)) && ocrProvider is not null)
            {
                var ocr = ocrProvider(src);
                if (!string.IsNullOrWhiteSpace(ocr))
                    pages = [new ExtractedPageText(0, ocr)];
            }

            var fields = PdfContentFieldExtractor.ExtractFromPages(pages, rule, customRegex);
            var dict = fields.ToDictionary(f => f.Key, f => f.Value, StringComparer.OrdinalIgnoreCase);
            var neededKeys = Regex.Matches(template, @"\{([^}:]+)")
                .Select(m => m.Groups[1].Value.Trim())
                .Where(k => k is not ("序号" or "index" or "原文件名" or "name"))
                .ToList();
            var missing = neededKeys.Any(k => !dict.ContainsKey(k) || string.IsNullOrWhiteSpace(dict[k]));
            var newBase = PdfContentFieldExtractor.RenderTemplate(template, dict, i + 1, origBase);
            var candidate = Path.Combine(dir, newBase + ext);
            if (!conflictSkip && (taken.Contains(candidate) || (File.Exists(candidate) && !candidate.Equals(src, StringComparison.OrdinalIgnoreCase))))
            {
                candidate = OutputNaming.UniqueFilePath(dir, newBase, ext.TrimStart('.'));
            }
            taken.Add(candidate);
            var conf = fields.Count > 0 ? fields.Average(f => f.Confidence) : 0.0;
            var summary = fields.Count > 0 ? string.Join("，", fields.Take(3).Select(f => $"{f.Key}={f.Value}")) : "未提取到字段";
            items.Add(new RenamePreviewItem(src, origName, Path.GetFileName(candidate), candidate, !missing, missing, summary, conf));
        }

        return items;
    }

    public static RenameExecutionResult Apply(IReadOnlyList<RenamePreviewItem> items, bool conflictSkip = false, string? undoLogPath = null)
    {
        var logPath = undoLogPath ?? DefaultUndoLogPath;
        var entries = new List<RenameUndoEntry>();
        var errors = new List<string>();
        int renamed = 0, skipped = 0;

        foreach (var item in items)
        {
            if (!item.Selected) { skipped++; continue; }
            var safeName = PdfContentFieldExtractor.SanitizeFileName(item.ProposedName);
            if (!safeName.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase))
                safeName += Path.GetExtension(item.SourcePath);
            var dir = Path.GetDirectoryName(item.SourcePath) ?? ".";
            var dest = Path.Combine(dir, safeName);
            if (dest.Equals(item.SourcePath, StringComparison.OrdinalIgnoreCase)) { skipped++; continue; }

            if (File.Exists(dest))
            {
                if (conflictSkip) { skipped++; continue; }
                dest = OutputNaming.UniqueFilePath(dir, Path.GetFileNameWithoutExtension(safeName), Path.GetExtension(safeName).TrimStart('.'));
            }

            try
            {
                File.Move(item.SourcePath, dest);
                entries.Add(new RenameUndoEntry(item.SourcePath, dest));
                renamed++;
            }
            catch (Exception ex)
            {
                errors.Add($"{item.CurrentName}: {ex.Message}");
            }
        }

        if (entries.Count > 0)
        {
            var ldir = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(ldir)) Directory.CreateDirectory(ldir);
            File.WriteAllText(logPath, JsonSerializer.Serialize(entries, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
        }

        return new RenameExecutionResult(renamed, skipped, entries.Count > 0 ? logPath : null, errors);
    }

    public static int Undo(string? undoLogPath = null)
    {
        var logPath = undoLogPath ?? DefaultUndoLogPath;
        if (!File.Exists(logPath)) throw new PdfEngineException("没有可撤销的重命名记录。");
        var entries = JsonSerializer.Deserialize<List<RenameUndoEntry>>(File.ReadAllText(logPath, Encoding.UTF8)) ?? [];
        var restored = 0;
        for (var i = entries.Count - 1; i >= 0; i--)
        {
            var e = entries[i];
            if (File.Exists(e.NewPath) && !File.Exists(e.OldPath))
            {
                File.Move(e.NewPath, e.OldPath);
                restored++;
            }
        }
        File.Delete(logPath);
        return restored;
    }

    public static void ExportMappingCsv(IReadOnlyList<RenamePreviewItem> items, string csvPath)
    {
        var sb = new StringBuilder();
        sb.AppendLine("原路径,原文件名,新文件名,状态,提取摘要");
        foreach (var it in items)
        {
            var st = it.NeedsReview ? "待确认" : (it.Selected ? "将改名" : "跳过");
            sb.AppendLine($"\"{it.SourcePath}\",\"{it.CurrentName}\",\"{it.ProposedName}\",\"{st}\",\"{it.SourceSummary.Replace("\"", "\"\"")}\"");
        }
        File.WriteAllText(csvPath, sb.ToString(), new UTF8Encoding(true));
    }
}

public static class PdfRenameFromListService
{
    public static (List<string> Headers, List<Dictionary<string, string>> Rows) ParseCsvOrTsv(string content)
    {
        var lines = content.Replace("\r\n", "\n").Replace('\r', '\n')
            .Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .ToList();
        if (lines.Count == 0) return ([], []);
        var delim = lines[0].Contains('\t') ? '\t' : ',';
        List<string> SplitLine(string line)
        {
            var cols = new List<string>();
            var cur = new StringBuilder();
            bool inQ = false;
            for (var i = 0; i < line.Length; i++)
            {
                var c = line[i];
                if (c == '"')
                {
                    if (inQ && i + 1 < line.Length && line[i + 1] == '"') { cur.Append('"'); i++; }
                    else inQ = !inQ;
                }
                else if (c == delim && !inQ) { cols.Add(cur.ToString().Trim()); cur.Clear(); }
                else cur.Append(c);
            }
            cols.Add(cur.ToString().Trim());
            return cols;
        }

        var headers = SplitLine(lines[0]).Select(h => h.TrimStart('\uFEFF')).ToList();
        var rows = new List<Dictionary<string, string>>();
        for (var i = 1; i < lines.Count; i++)
        {
            var vals = SplitLine(lines[i]);
            var row = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (var c = 0; c < headers.Count; c++)
                row[headers[c]] = c < vals.Count ? vals[c] : "";
            rows.Add(row);
        }
        return (headers, rows);
    }

    public static string ReadTextAutoEncoding(string path)
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        var bytes = File.ReadAllBytes(path);
        if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
            return Encoding.UTF8.GetString(bytes, 3, bytes.Length - 3);
        try
        {
            return new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes);
        }
        catch
        {
            return Encoding.GetEncoding(936).GetString(bytes); // GBK
        }
    }

    private static string NormKey(string s) => Regex.Replace(s.Trim().ToLowerInvariant(), @"[\s_\-]", "").TrimStart('0');

    public static List<RenamePreviewItem> BuildPreviewFromList(
        IReadOnlyList<Dictionary<string, string>> rows,
        IReadOnlyList<string> filePaths,
        string matchMode = "order",
        string? keyColumn = null,
        string? fieldName = null,
        string rule = "invoice",
        string template = "{序号:3}_{原文件名}",
        string? sortColumn = null,
        bool groupNumbering = false,
        string? password = null)
    {
        var orderedRows = string.IsNullOrWhiteSpace(sortColumn)
            ? rows.ToList()
            : rows.OrderBy(r => r.GetValueOrDefault(sortColumn, "")).ToList();

        var items = new List<RenamePreviewItem>();
        var groupCounters = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < filePaths.Count; i++)
        {
            var src = filePaths[i];
            var dir = Path.GetDirectoryName(src) ?? ".";
            var origName = Path.GetFileName(src);
            var origBase = Path.GetFileNameWithoutExtension(src);
            var ext = Path.GetExtension(src);

            Dictionary<string, string>? matched = null;
            if (matchMode == "order")
            {
                if (i < orderedRows.Count) matched = orderedRows[i];
            }
            else if (matchMode == "key" && !string.IsNullOrEmpty(keyColumn))
            {
                var normBase = NormKey(origBase);
                matched = orderedRows.FirstOrDefault(r =>
                {
                    var k = NormKey(r.GetValueOrDefault(keyColumn, ""));
                    return !string.IsNullOrEmpty(k) && (normBase.Contains(k, StringComparison.Ordinal) || k.Contains(normBase, StringComparison.Ordinal));
                });
            }
            else if (matchMode == "field" && !string.IsNullOrEmpty(keyColumn))
            {
                var extracted = PdfContentFieldExtractor.ExtractFromPages(PdfRenderService.ExtractText(src, null, password), rule);
                var fVal = extracted.FirstOrDefault(f => f.Key == (fieldName ?? keyColumn))?.Value ?? "";
                var nk = NormKey(fVal);
                if (!string.IsNullOrEmpty(nk))
                    matched = orderedRows.FirstOrDefault(r => NormKey(r.GetValueOrDefault(keyColumn, "")) == nk);
            }

            if (matched is null)
            {
                items.Add(new RenamePreviewItem(src, origName, origName, src, false, true, "清单未匹配（待确认）", 0));
                continue;
            }

            var groupKey = groupNumbering && !string.IsNullOrEmpty(sortColumn) ? matched.GetValueOrDefault(sortColumn, "") : "";
            var seq = groupCounters.GetValueOrDefault(groupKey, 0) + 1;
            groupCounters[groupKey] = seq;

            var newBase = PdfContentFieldExtractor.RenderTemplate(template, matched, seq, origBase);
            var dest = Path.Combine(dir, newBase + ext);
            items.Add(new RenamePreviewItem(src, origName, newBase + ext, dest, true, false,
                string.Join("，", matched.Take(3).Select(kv => $"{kv.Key}={kv.Value}")), 1.0));
        }
        return items;
    }
}
