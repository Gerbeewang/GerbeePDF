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

public sealed record RenamePreset(
    string Id,
    string DisplayName,
    string DefaultTemplate,
    IReadOnlyList<string> Fields);

/// <summary>
/// 内容字段提取（#2/#12/#26）+ 按内文/AI 批量重命名（#2/#26）+ 按外部 CSV/TSV 清单批量改名（#18），共享撤销日志。
/// </summary>
public static class PdfContentFieldExtractor
{
    public static readonly IReadOnlyList<RenamePreset> Presets =
    [
        new("invoice", "发票报销（普票/专票）", "{发票类型}-{发票号码}-{销售方}-{价税合计}元",
            ["发票类型", "发票号码", "销售方", "价税合计", "开票日期", "购买方"]),
        new("contract", "合同协议", "{合同类型}-{甲方}-{乙方}-{签署日期:yyyyMMdd}",
            ["合同类型", "合同编号", "甲方", "乙方", "签署日期", "金额"]),
        new("waybill", "物流运单 / 快递单", "{承运商}-{运单号}-{收件人}-{日期:yyyyMMdd}",
            ["承运商", "运单号", "收件人", "日期"]),
        new("title", "通用文档 / 标题日期", "{日期:yyyyMMdd}-{标题}",
            ["文档类型", "标题", "日期", "金额"]),
        new("academic", "学术论文 / 研究报告", "{年份}-{第一作者}-{论文标题}",
            ["年份", "第一作者", "论文标题"]),
        new("bank", "银行回单 / 付款凭证", "{交易日期:yyyyMMdd}-{付款方}-{收款方}-{金额}元",
            ["交易日期", "付款方", "收款方", "金额"]),
        new("medical", "医疗单据 / 检查报告", "{就诊日期:yyyyMMdd}-{医院}-{检查项目}-{姓名}",
            ["就诊日期", "医院", "检查项目", "姓名"]),
        new("engineering", "工程图纸 / 房产档案", "{项目名称}-{图号}-{图纸名称}-{版本}",
            ["项目名称", "图号", "图纸名称", "版本"]),
        new("hr", "HR 简历 / 证照档案", "{姓名}-{岗位或证件类型}-{日期:yyyyMMdd}",
            ["姓名", "岗位或证件类型", "日期"]),
    ];

    public static RenamePreset GetPreset(string? id) =>
        Presets.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase)) ?? Presets[0];

    public static string NormalizeInvoiceType(string raw)
    {
        var s = (raw ?? "").Trim();
        if (s.Contains("专用") || s.Contains("专票")) return "专票";
        if (s.Contains("普通") || s.Contains("普票")) return "普票";
        if (s.Contains("行程单")) return "行程单";
        if (s.Contains("电子")) return "电子发票";
        return s;
    }

    public static string NormalizeAmount(string raw) =>
        (raw ?? "").Replace("¥", "").Replace("￥", "").Replace("元", "").Replace("RMB", "").Trim();

    public static Dictionary<string, string> ParseAiJsonFields(string raw)
    {
        var text = (raw ?? "").Trim();
        var s = text.IndexOf('{');
        var e = text.LastIndexOf('}');
        if (s < 0 || e < s) return new(StringComparer.OrdinalIgnoreCase);
        text = text[s..(e + 1)];
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            using var doc = JsonDocument.Parse(text);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return dict;
            foreach (var prop in doc.RootElement.EnumerateObject())
            {
                var val = prop.Value.ValueKind switch
                {
                    JsonValueKind.String => prop.Value.GetString()?.Trim() ?? "",
                    JsonValueKind.Number => prop.Value.ToString().Trim(),
                    _ => ""
                };
                if (val.Length > 0 && val is not ("null" or "无" or "未知" or "N/A"))
                    dict[prop.Name] = val;
            }
        }
        catch { }
        return dict;
    }

    public static Dictionary<string, string> NormalizeFields(Dictionary<string, string> values, string ruleId)
    {
        var outDict = new Dictionary<string, string>(values, StringComparer.OrdinalIgnoreCase);
        if (string.Equals(ruleId, "invoice", StringComparison.OrdinalIgnoreCase))
        {
            if (outDict.TryGetValue("发票类型", out var t) || outDict.TryGetValue("标题", out t))
            {
                var norm = NormalizeInvoiceType(t);
                if (norm.Length > 0) outDict["发票类型"] = norm;
            }
            if (outDict.TryGetValue("价税合计", out var a) || outDict.TryGetValue("金额", out a))
            {
                var norm = NormalizeAmount(a);
                if (norm.Length > 0) outDict["价税合计"] = norm;
            }
        }
        else if (outDict.TryGetValue("金额", out var amt))
        {
            var norm = NormalizeAmount(amt);
            if (norm.Length > 0) outDict["金额"] = norm;
        }
        return outDict;
    }

    public static List<ExtractedField> ExtractFromPages(IReadOnlyList<ExtractedPageText> pages, string rule = "invoice", Dictionary<string, string>? customRegex = null)
    {
        var results = new List<ExtractedField>();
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
                TryAdd("发票类型", @"(专用发票|专票|普通发票|普票|电子发票|行程单)");
                TryAdd("发票号码", @"(?:发票号码|发票号|Invoice\s*(?:Number|No\.?))[\s:：#]*([A-Za-z0-9\-]{5,24})");
                TryAdd("发票代码", @"(?:发票代码|Invoice\s*Code)[\s:：]*(\d{8,14})");
                TryAdd("开票日期", @"(?:开票日期|日期|Date)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("价税合计", @"(?:价税合计|小写|合计金额|Total|Amount)[（(小写)）\s:：￥¥$]*([0-9,]+(?:\.\d{1,2})?)");
                TryAdd("金额", @"(?:金额|合计|小写)[（(小写)）\s:：￥¥$]*([0-9,]+\.\d{2})");
                TryAdd("购买方", @"(?:购买方名称|买方名称|购买方)[\s:：]*([^\r\n]{2,40})");
                TryAdd("销售方", @"(?:销售方名称|销方名称|销售方|名称)[\s:：]*([^\r\n]{2,60})");
                break;
            case "contract":
                TryAdd("合同类型", @"([^\s\r\n]{2,16}(?:合同|协议书|协议))");
                TryAdd("合同编号", @"(?:合同编号|协议编号|Contract\s*No\.?)[\s:：]*([A-Za-z0-9\-_/]{4,32})");
                TryAdd("甲方", @"(?:甲方|委托方)[\s:：]*([^\r\n]{2,40})");
                TryAdd("乙方", @"(?:乙方|受托方)[\s:：]*([^\r\n]{2,40})");
                TryAdd("签署日期", @"(?:签署日期|签订日期|日期)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("金额", @"(?:合同金额|总金额|总价)[\s:：￥¥$]*([0-9,]+(?:\.\d{1,2})?)");
                break;
            case "waybill":
                TryAdd("承运商", @"(顺丰|圆通|中通|申通|韵达|京东物流|极兔|德邦|EMS|邮政|DHL|FedEx)");
                TryAdd("运单号", @"(?:运单号|快递单号|单号|Tracking\s*No\.?)[\s:：]*([A-Za-z0-9\-]{6,28})");
                TryAdd("日期", @"(?:寄件日期|日期|Date)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("收件人", @"(?:收件人|收货人)[\s:：]*([^\r\n]{2,30})");
                break;
            case "academic":
                TryAdd("年份", @"\b((?:19|20)\d{2})\b");
                TryAdd("第一作者", @"(?:作者|Author[s]?)[\s:：]*([^\r\n,，;；]{2,24})");
                TryAdd("论文标题", @"^\s*([^\r\n]{4,60})");
                break;
            case "bank":
                TryAdd("交易日期", @"(?:交易日期|记账日期|日期)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("付款方", @"(?:付款人|付款方|付方户名|户名)[\s:：]*([^\r\n]{2,40})");
                TryAdd("收款方", @"(?:收款人|收款方|收方户名)[\s:：]*([^\r\n]{2,40})");
                TryAdd("金额", @"(?:交易金额|金额|小写)[\s:：￥¥RMB]*([0-9,]+\.\d{2})");
                break;
            case "medical":
                TryAdd("就诊日期", @"(?:就诊日期|检查日期|报告日期|日期)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                TryAdd("医院", @"([^\r\n]{2,20}(?:医院|卫生院|诊所|体检中心))");
                TryAdd("检查项目", @"(?:检查项目|项目|科室)[\s:：]*([^\r\n]{2,24})");
                TryAdd("姓名", @"(?:姓名|患者)[\s:：]*([^\s:：]{2,10})");
                break;
            case "engineering":
                TryAdd("项目名称", @"(?:工程名称|项目名称|项目)[\s:：]*([^\r\n]{2,30})");
                TryAdd("图号", @"(?:图号|图纸编号|编号)[\s:：]*([A-Za-z0-9\-_/]{2,24})");
                TryAdd("图纸名称", @"(?:图名|图纸名称)[\s:：]*([^\r\n]{2,30})");
                TryAdd("版本", @"(?:版本|版次|Rev\.?)[\s:：]*([A-Za-z0-9.]{1,10})");
                break;
            case "hr":
                TryAdd("姓名", @"(?:姓名|Name)[\s:：]*([^\s,，:：]{2,12})");
                TryAdd("岗位或证件类型", @"(?:应聘岗位|岗位|职位|证件类型|证书名称)[\s:：]*([^\r\n]{2,24})");
                TryAdd("日期", @"(?:日期|签发日期|出生日期)[\s:：]*(\d{4}[年\-/\.]\d{1,2}[月\-/\.]\d{1,2}日?)");
                break;
            case "title":
                TryAdd("文档类型", @"(通知|公告|报告|方案|纪要|说明|证明|函|清单|手册|总结)");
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

        // 启发式日期兜底
        if (results.All(r => r.Key != "开票日期" && r.Key != "日期" && r.Key != "签署日期" && r.Key != "交易日期" && r.Key != "就诊日期"))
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
        string template = "{发票类型}-{发票号码}-{销售方}-{价税合计}元",
        Dictionary<string, string>? customRegex = null,
        bool conflictSkip = false,
        string? password = null,
        Func<string, string?>? ocrProvider = null,
        string? outputDirectory = null)
    {
        var items = new List<RenamePreviewItem>();
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < filePaths.Count; i++)
        {
            var src = filePaths[i];
            if (!File.Exists(src)) continue;
            var dir = !string.IsNullOrWhiteSpace(outputDirectory) ? outputDirectory : (Path.GetDirectoryName(src) ?? ".");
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
            var dict = PdfContentFieldExtractor.NormalizeFields(
                fields.ToDictionary(f => f.Key, f => f.Value, StringComparer.OrdinalIgnoreCase), rule);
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
            var summary = fields.Count > 0 ? string.Join("，", dict.Take(4).Select(kv => $"{kv.Key}={kv.Value}")) : "未提取到字段";
            items.Add(new RenamePreviewItem(src, origName, Path.GetFileName(candidate), candidate, !missing, missing, summary, conf));
        }

        return items;
    }

    public static async Task<List<RenamePreviewItem>> BuildPreviewWithAiAsync(
        IReadOnlyList<string> filePaths,
        string rule = "invoice",
        string template = "{发票类型}-{发票号码}-{销售方}-{价税合计}元",
        string recognitionMode = "auto", // "auto" | "ai" | "rule"
        AiPreference aiPreference = AiPreference.Local,
        Guid? providerId = null,
        Dictionary<string, string>? customRegex = null,
        bool conflictSkip = false,
        string? password = null,
        Func<string, string?>? ocrProvider = null,
        string? outputDirectory = null,
        Action<double>? progress = null,
        CancellationToken ct = default)
    {
        if (recognitionMode == "rule")
            return BuildPreview(filePaths, rule, template, customRegex, conflictSkip, password, ocrProvider, outputDirectory);

        var preset = PdfContentFieldExtractor.GetPreset(rule);
        var fieldNames = preset.Fields.ToList();
        if (customRegex is not null)
            foreach (var k in customRegex.Keys)
                if (!fieldNames.Contains(k, StringComparer.OrdinalIgnoreCase)) fieldNames.Add(k);

        var items = new List<RenamePreviewItem>();
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < filePaths.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            var src = filePaths[i];
            if (!File.Exists(src)) continue;
            var dir = !string.IsNullOrWhiteSpace(outputDirectory) ? outputDirectory : (Path.GetDirectoryName(src) ?? ".");
            var origName = Path.GetFileName(src);
            var origBase = Path.GetFileNameWithoutExtension(src);
            var ext = Path.GetExtension(src);
            if (string.IsNullOrEmpty(ext)) ext = ".pdf";

            var docText = AiDocumentTextExtractor.Extract(src, password,
                ocrPageProvider: aiPreference == AiPreference.Local && ocrProvider is not null ? _ => ocrProvider(src) : null);
            var images = new List<byte[]>();
            if (aiPreference == AiPreference.Api && docText.EmptyPages.Count > 0)
            {
                foreach (var pIdx in docText.EmptyPages.Take(2))
                {
                    var jpeg = AiDocumentTextExtractor.RenderPageJpeg(src, pIdx, password);
                    if (jpeg is not null) images.Add(jpeg);
                }
            }

            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var usedAi = false;
            var aiErr = "";
            if (!string.IsNullOrWhiteSpace(docText.FullText) || images.Count > 0)
            {
                var hints = preset.Id == "invoice"
                    ? "\n特殊规范：\n- 「发票类型」只填：专票、普票、电子发票 或 行程单（增值税专用发票写“专票”，增值税普通发票写“普票”）。\n- 「价税合计」只填数字金额，不要带 ¥ 或“元”。\n- 「销售方」填写销售方完整公司名称。\n"
                    : "\n特殊规范：\n- 金额字段只填数字，不要带 ¥ 或“元”。\n- 日期尽量输出 YYYY-MM-DD 格式。\n";
                var schema = string.Join(", ", fieldNames.Select(f => $"\"{f}\": \"\""));
                var body = string.IsNullOrWhiteSpace(docText.FullText) && images.Count > 0
                    ? "（请直接查看附带的文档页面图片提取以下字段）"
                    : $"文档内容：\n{(docText.FullText.Length > 8000 ? docText.FullText[..8000] : docText.FullText)}";
                var sys = "你是文档结构化信息提取助手。严格只输出一个合法 JSON 对象，键名必须完全使用用户指定的字段名，不要输出任何额外说明或 Markdown 代码块。未找到的字段设为空字符串 \"\"。";
                var user = $"文档类别：{preset.DisplayName}\n请提取以下字段并严格按 JSON 输出：{{{schema}}}{hints}\n{body}";
                try
                {
                    var res = await AiEngineRouter.GenerateAsync(
                        new AiGenerateRequest(sys, user, 0.0, 512, providerId, images),
                        aiPreference, providerId, null, ct);
                    var parsed = PdfContentFieldExtractor.NormalizeFields(PdfContentFieldExtractor.ParseAiJsonFields(res.Text), preset.Id);
                    if (parsed.Count > 0) { dict = parsed; usedAi = true; }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (Exception ex) { aiErr = ex.Message; }
            }

            if (recognitionMode == "auto")
            {
                var pages = PdfRenderService.ExtractText(src, null, password);
                if (pages.All(p => string.IsNullOrWhiteSpace(p.Text)) && ocrProvider is not null)
                {
                    var ocr = ocrProvider(src);
                    if (!string.IsNullOrWhiteSpace(ocr)) pages = [new ExtractedPageText(0, ocr)];
                }
                var ruleFields = PdfContentFieldExtractor.ExtractFromPages(pages, rule, customRegex);
                var ruleDict = PdfContentFieldExtractor.NormalizeFields(
                    ruleFields.ToDictionary(f => f.Key, f => f.Value, StringComparer.OrdinalIgnoreCase), preset.Id);
                if (!usedAi) dict = ruleDict;
                else
                {
                    foreach (var kv in ruleDict)
                        if (!dict.TryGetValue(kv.Key, out var existing) || string.IsNullOrWhiteSpace(existing))
                            dict[kv.Key] = kv.Value;
                }
            }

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
            var conf = usedAi ? 0.92 : (dict.Count > 0 ? 0.72 : 0.0);
            var tag = usedAi ? "[AI] " : "[规则] ";
            var summary = dict.Count > 0
                ? tag + string.Join("，", dict.Take(4).Select(kv => $"{kv.Key}={kv.Value}"))
                : (aiErr.Length > 0 ? $"AI 识别失败：{aiErr}" : "未提取到字段");
            items.Add(new RenamePreviewItem(src, origName, Path.GetFileName(candidate), candidate, !missing, missing, summary, conf));
            progress?.Invoke((double)(i + 1) / Math.Max(1, filePaths.Count));
        }

        progress?.Invoke(1.0);
        return items;
    }

    public static RenameExecutionResult Apply(IReadOnlyList<RenamePreviewItem> items, bool conflictSkip = false,
        string? undoLogPath = null, bool copyMode = false, string? outputDirectory = null)
    {
        var logPath = undoLogPath ?? DefaultUndoLogPath;
        var entries = new List<RenameUndoEntry>();
        var errors = new List<string>();
        int renamed = 0, skipped = 0;

        foreach (var item in items)
        {
            if (!item.Selected) { skipped++; continue; }
            var safeName = PdfContentFieldExtractor.SanitizeFileName(item.ProposedName);
            var srcExt = Path.GetExtension(item.SourcePath);
            if (!safeName.EndsWith(srcExt, StringComparison.OrdinalIgnoreCase))
                safeName += srcExt;
            var dir = !string.IsNullOrWhiteSpace(outputDirectory)
                ? outputDirectory
                : (Path.GetDirectoryName(item.DestinationPath) ?? Path.GetDirectoryName(item.SourcePath) ?? ".");
            Directory.CreateDirectory(dir);
            var dest = Path.Combine(dir, safeName);
            if (!copyMode && dest.Equals(item.SourcePath, StringComparison.OrdinalIgnoreCase)) { skipped++; continue; }

            if (File.Exists(dest) && (copyMode || !dest.Equals(item.SourcePath, StringComparison.OrdinalIgnoreCase)))
            {
                if (conflictSkip) { skipped++; continue; }
                dest = OutputNaming.UniqueFilePath(dir, Path.GetFileNameWithoutExtension(safeName), Path.GetExtension(safeName).TrimStart('.'));
            }

            try
            {
                if (copyMode) File.Copy(item.SourcePath, dest, overwrite: false);
                else File.Move(item.SourcePath, dest);
                entries.Add(new RenameUndoEntry(item.SourcePath, dest));
                renamed++;
            }
            catch (Exception ex)
            {
                errors.Add($"{item.CurrentName}: {ex.Message}");
            }
        }

        if (!copyMode && entries.Count > 0)
        {
            var ldir = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(ldir)) Directory.CreateDirectory(ldir);
            File.WriteAllText(logPath, JsonSerializer.Serialize(entries, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
        }

        return new RenameExecutionResult(renamed, skipped, !copyMode && entries.Count > 0 ? logPath : null, errors);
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
