// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

public enum TabularExportFormat
{
    Csv,
    Xls,
    Json
}

public sealed record ExtractedTable(
    string Id,
    int StartPageIndex,
    int EndPageIndex,
    List<string> Headers,
    List<List<string>> Rows);

public sealed record ExtractedKeyValue(
    string Id,
    string Key,
    string Value,
    int PageIndex,
    double Confidence);

/// <summary>
/// 表格与键值结构化导出服务（#12）：支持跨页合并、CSV(UTF-8 BOM)、Excel 2003 XML(.xls)、JSON 与发票/合同/运单/标题规则提取。
/// </summary>
public static class PdfTabularExportService
{
    public static List<ExtractedTable> ExtractTables(
        string inputPath,
        IReadOnlyList<int>? pageIndices = null,
        bool mergeAcrossPages = true,
        string? password = null,
        Func<int, string?>? ocrPageProvider = null)
    {
        var blocks = PdfLayoutAnalyzer.Analyze(inputPath, pageIndices, password, ocrPageProvider);
        var tables = new List<ExtractedTable>();

        foreach (var b in blocks)
        {
            if (b.Kind != LayoutBlockKind.Table || b.TableRows is not { Count: > 0 }) continue;
            var headers = b.TableRows[0].Select((h, idx) => string.IsNullOrWhiteSpace(h) ? $"列{idx + 1}" : h).ToList();
            var dataRows = b.TableRows.Skip(1).ToList();

            if (mergeAcrossPages && tables.Count > 0)
            {
                var prev = tables[^1];
                if (b.PageIndex == prev.EndPageIndex + 1 && prev.Headers.Count == headers.Count)
                {
                    var sameHeader = prev.Headers.SequenceEqual(headers, StringComparer.OrdinalIgnoreCase);
                    var rowsToAppend = sameHeader ? dataRows : b.TableRows;
                    tables[^1] = prev with
                    {
                        EndPageIndex = b.PageIndex,
                        Rows = prev.Rows.Concat(rowsToAppend).ToList()
                    };
                    continue;
                }
            }

            tables.Add(new ExtractedTable(Guid.NewGuid().ToString("N"), b.PageIndex, b.PageIndex, headers, dataRows));
        }

        return tables;
    }

    public static List<string> ExportTables(
        IReadOnlyList<ExtractedTable> tables,
        string outputPath,
        TabularExportFormat format,
        bool sheetPerTable = false)
    {
        if (tables.Count == 0)
            throw new PdfEngineException("未识别到表格（可尝试开启 OCR 或检查页面是否为表格版式）。");

        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var baseName = Path.GetFileNameWithoutExtension(outputPath);
        var written = new List<string>();

        if (format == TabularExportFormat.Csv && sheetPerTable && tables.Count > 1)
        {
            var outDir = string.IsNullOrEmpty(dir) ? "." : dir;
            for (var i = 0; i < tables.Count; i++)
            {
                var p = Path.Combine(outDir, $"{baseName}-表{i + 1}.csv");
                File.WriteAllText(p, BuildCsv(tables[i]), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                written.Add(p);
            }
            return written;
        }

        switch (format)
        {
            case TabularExportFormat.Csv:
            {
                var sb = new StringBuilder();
                for (var i = 0; i < tables.Count; i++)
                {
                    if (i > 0) sb.AppendLine();
                    if (tables.Count > 1) sb.AppendLine($"# 表 {i + 1}（第 {tables[i].StartPageIndex + 1} 页）");
                    sb.Append(BuildCsv(tables[i]));
                }
                File.WriteAllText(outputPath, sb.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                written.Add(outputPath);
                break;
            }
            case TabularExportFormat.Xls:
                File.WriteAllText(outputPath, BuildSpreadsheetXml(tables), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                written.Add(outputPath);
                break;
            case TabularExportFormat.Json:
            {
                var json = JsonSerializer.Serialize(tables.Select((t, i) => new
                {
                    tableIndex = i + 1,
                    startPage = t.StartPageIndex + 1,
                    endPage = t.EndPageIndex + 1,
                    headers = t.Headers,
                    rows = t.Rows
                }), new JsonSerializerOptions { WriteIndented = true });
                File.WriteAllText(outputPath, json, Encoding.UTF8);
                written.Add(outputPath);
                break;
            }
        }
        return written;
    }

    public static List<ExtractedKeyValue> ExtractKeyValues(
        string inputPath,
        string rule = "invoice",
        IReadOnlyList<int>? pageIndices = null,
        string? password = null)
    {
        var texts = PdfRenderService.ExtractText(inputPath, pageIndices, password);
        var list = new List<ExtractedKeyValue>();
        var fields = PdfContentFieldExtractor.ExtractFromPages(texts, rule);
        foreach (var kv in fields)
        {
            list.Add(new ExtractedKeyValue(Guid.NewGuid().ToString("N"), kv.Key, kv.Value, kv.PageIndex, kv.Confidence));
        }
        return list;
    }

    public static void ExportKeyValues(IReadOnlyList<ExtractedKeyValue> items, string outputPath, TabularExportFormat format)
    {
        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        switch (format)
        {
            case TabularExportFormat.Csv:
            {
                var sb = new StringBuilder();
                sb.AppendLine("键,值,页码,置信度");
                foreach (var it in items)
                    sb.AppendLine($"{EscapeCsv(it.Key)},{EscapeCsv(it.Value)},{it.PageIndex + 1},{it.Confidence:F2}");
                File.WriteAllText(outputPath, sb.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                break;
            }
            case TabularExportFormat.Xls:
            {
                var fake = new ExtractedTable("kv", 0, 0, ["键", "值", "页码", "置信度"],
                    items.Select(it => new List<string> { it.Key, it.Value, (it.PageIndex + 1).ToString(), $"{it.Confidence:F2}" }).ToList());
                File.WriteAllText(outputPath, BuildSpreadsheetXml([fake]), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                break;
            }
            default:
            {
                var json = JsonSerializer.Serialize(items.Select(it => new
                {
                    key = it.Key,
                    value = it.Value,
                    page = it.PageIndex + 1,
                    confidence = Math.Round(it.Confidence, 2)
                }), new JsonSerializerOptions { WriteIndented = true });
                File.WriteAllText(outputPath, json, Encoding.UTF8);
                break;
            }
        }
    }

    private static string BuildCsv(ExtractedTable table)
    {
        var sb = new StringBuilder();
        sb.AppendLine(string.Join(",", table.Headers.Select(EscapeCsv)));
        foreach (var row in table.Rows)
            sb.AppendLine(string.Join(",", row.Select(EscapeCsv)));
        return sb.ToString();
    }

    private static string EscapeCsv(string? v)
    {
        var s = v ?? "";
        if (s.Contains(',') || s.Contains('"') || s.Contains('\n') || s.Contains('\r'))
            return "\"" + s.Replace("\"", "\"\"") + "\"";
        return s;
    }

    private static string BuildSpreadsheetXml(IReadOnlyList<ExtractedTable> tables)
    {
        var sb = new StringBuilder();
        sb.AppendLine("""<?xml version="1.0" encoding="utf-8"?>""");
        sb.AppendLine("""<?mso-application progid="Excel.Sheet"?>""");
        sb.AppendLine("""<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet" xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">""");
        for (var i = 0; i < tables.Count; i++)
        {
            var t = tables[i];
            sb.AppendLine($"""  <Worksheet ss:Name="Sheet{i + 1}">""");
            sb.AppendLine("    <Table>");
            sb.AppendLine("      <Row>" + string.Concat(t.Headers.Select(h => $"<Cell><Data ss:Type=\"String\">{WebUtility.HtmlEncode(h)}</Data></Cell>")) + "</Row>");
            foreach (var r in t.Rows)
                sb.AppendLine("      <Row>" + string.Concat(r.Select(c => $"<Cell><Data ss:Type=\"String\">{WebUtility.HtmlEncode(c)}</Data></Cell>")) + "</Row>");
            sb.AppendLine("    </Table>");
            sb.AppendLine("  </Worksheet>");
        }
        sb.AppendLine("</Workbook>");
        return sb.ToString();
    }
}
