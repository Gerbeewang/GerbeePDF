// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

public enum RepairStrength
{
    Light,
    Standard,
    Salvage
}

public sealed record DiagnosticIssue(
    string Code,
    string Severity,
    string Message,
    List<int> Pages);

public sealed record DiagnosticReport(
    string FilePath,
    int PageCount,
    bool IsEncrypted,
    bool IsLocked,
    bool HasXRefStream,
    bool HasObjectStream,
    int EofCount,
    int ObjectCount,
    List<DiagnosticIssue> Issues,
    string Summary)
{
    public string ToText()
    {
        var sb = new StringBuilder();
        sb.AppendLine($"文件：{FilePath}");
        sb.AppendLine($"页数：{PageCount}  加密：{(IsEncrypted ? "是" : "否")}  锁定：{(IsLocked ? "是" : "否")}");
        sb.AppendLine($"xref 流：{(HasXRefStream ? "是" : "否")}  对象流：{(HasObjectStream ? "是" : "否")}  %%EOF 数量：{EofCount}  对象数：{ObjectCount}");
        sb.AppendLine($"诊断结论：{Summary}");
        if (Issues.Count > 0)
        {
            sb.AppendLine("问题清单：");
            foreach (var iss in Issues)
            {
                var pStr = iss.Pages.Count > 0 ? $"（页：{string.Join(",", iss.Pages.Select(p => p + 1))}）" : "";
                sb.AppendLine($"  [{iss.Severity}] {iss.Code}: {iss.Message}{pStr}");
            }
        }
        return sb.ToString();
    }

    public string ToJson() => JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
}

/// <summary>
/// PDF 深度诊断服务（#20）：xref/增量更新/对象流/加密/对象计数（兼容 \r?\nendobj）、空白页与渲染异常检查。
/// </summary>
public static class PdfDiagnosticsService
{
    private static readonly Regex EndObjRegex = new(@"(?:^|\r?\n|\s)endobj\b", RegexOptions.Compiled);
    private static readonly Regex EofRegex = new(@"%%EOF", RegexOptions.Compiled);

    public static DiagnosticReport Diagnose(string inputPath, string? password = null)
    {
        if (!File.Exists(inputPath))
            throw new FileNotFoundException("未找到需要诊断的文件。", inputPath);

        var raw = File.ReadAllBytes(inputPath);
        var latin = Encoding.Latin1.GetString(raw);
        var issues = new List<DiagnosticIssue>();

        var hasXRefStream = latin.Contains("/Type /XRef", StringComparison.Ordinal) || latin.Contains("/Type/XRef", StringComparison.Ordinal);
        var hasObjStm = latin.Contains("/Type /ObjStm", StringComparison.Ordinal) || latin.Contains("/Type/ObjStm", StringComparison.Ordinal);
        var eofCount = EofRegex.Matches(latin).Count;
        var objCount = EndObjRegex.Matches(latin).Count;

        if (!latin.StartsWith("%PDF-", StringComparison.Ordinal))
            issues.Add(new DiagnosticIssue("HEADER", "高", "缺少标准 %PDF- 文件头", []));
        if (eofCount == 0)
            issues.Add(new DiagnosticIssue("EOF_MISSING", "高", "缺少 %%EOF 结束标记（文件可能被截断）", []));
        else if (eofCount > 1)
            issues.Add(new DiagnosticIssue("INCREMENTAL", "低", $"检测到 {eofCount} 个 %%EOF（含增量更新残留）", []));
        if (hasXRefStream || hasObjStm)
            issues.Add(new DiagnosticIssue("MODERN_XREF", "信息", "文档使用现代对象流/交叉引用流（ObjStm/XRef）", []));

        var (isEnc, isLocked) = PdfRenderService.CheckEncryptionStatus(inputPath);
        if (isEnc)
            issues.Add(new DiagnosticIssue("ENCRYPTED", isLocked ? "中" : "信息", isLocked ? "文档已加密且需要打开密码" : "文档带权限加密（可无密码读取）", []));

        var pageCount = 0;
        if (!isLocked || !string.IsNullOrEmpty(password))
        {
            try
            {
                pageCount = PdfRenderService.GetPageCount(inputPath, password);
            }
            catch (Exception ex)
            {
                issues.Add(new DiagnosticIssue("OPEN_FAIL", "高", $"无法打开文档结构：{ex.Message}", []));
            }

            try
            {
                using var _ = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
            }
            catch (Exception ex)
            {
                issues.Add(new DiagnosticIssue("XREF_WARN", "中", $"PDFsharp 结构解析异常：{ex.Message}", []));
            }

            if (pageCount > 0)
            {
                var unrenderable = new List<int>();
                var abnormalSize = new List<int>();
                for (var i = 0; i < pageCount; i++)
                {
                    try
                    {
                        var dim = PdfRenderService.GetPageDimensions(raw, i, password);
                        if (dim.WidthPt < 10 || dim.HeightPt < 10 || dim.WidthPt > 14400 || dim.HeightPt > 14400)
                            abnormalSize.Add(i);
                    }
                    catch
                    {
                        unrenderable.Add(i);
                    }
                }
                if (abnormalSize.Count > 0)
                    issues.Add(new DiagnosticIssue("PAGE_SIZE", "中", "存在尺寸异常页面", abnormalSize));
                if (unrenderable.Count > 0)
                    issues.Add(new DiagnosticIssue("RENDER_FAIL", "高", "存在无法渲染/读取尺寸的页面", unrenderable));
            }
        }

        var summary = issues.Any(i => i.Severity == "高") ? "检测到严重结构问题，建议执行标准修复或尽力抢救"
            : issues.Any(i => i.Severity == "中") ? "存在中等结构警告，建议执行修复重建"
            : "文档结构正常，未发现明显问题";

        return new DiagnosticReport(inputPath, pageCount, isEnc, isLocked, hasXRefStream, hasObjStm, eofCount, objCount, issues, summary);
    }
}
