// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;
using GerbeePDF.Core;
using GerbeePDF.Ocr;

namespace GerbeePDF.Cli;

internal static class Program
{
    private static int Main(string[] args)
    {
        try { Console.OutputEncoding = Encoding.UTF8; } catch { }

        if (args.Length == 0 || args[0] is "help" or "-h" or "--help")
        {
            PrintUsage();
            return 0;
        }

        var cmd = args[0].ToLowerInvariant();
        if (cmd is "--version" or "-v" or "version")
        {
            Console.WriteLine($"GerbeePDF {GerbeeAppInfo.Version} (Windows x64)");
            return 0;
        }

        var parsed = CliArgumentParser.Parse(cmd, args.Skip(1).ToArray());
        var pos = parsed.Positionals;
        var flags = parsed.Flags;
        var switches = parsed.Switches;
        var password = flags.GetValueOrDefault("password");

        try
        {
            return cmd switch
            {
                "ocr-langs" => RunOcrLangs(),
                "appearance" => RunAppearance(pos),
                "info" => RunInfo(pos, password),
                "text" => RunText(pos, flags, password),
                "summary" => RunSummary(pos, flags, password),
                "toc" => RunToc(pos, flags, password),
                "ask" => RunAsk(pos, flags, switches, password),
                "md" => RunMarkdown(pos, flags, switches, password),
                "table" => RunTable(pos, flags, switches, password),
                "kv" => RunKv(pos, flags, password),
                "search" => RunSearch(pos, password),
                "merge" => RunMerge(pos, password),
                "split" => RunSplit(pos, flags, password),
                "delete" => RunDelete(pos, flags, password),
                "rotate" => RunRotate(pos, flags, password),
                "extract" => RunExtract(pos, flags, password),
                "reorder" => RunReorder(pos, flags, password),
                "interleave" => RunInterleave(pos, flags, switches, password),
                "images" => RunImages(pos, flags, switches, password),
                "compress" => RunCompress(pos, flags, switches, password),
                "print" => RunPrint(pos, flags, switches, password),
                "watermark" => RunWatermark(pos, flags, password),
                "headerfooter" => RunHeaderFooter(pos, flags, password),
                "encrypt" => RunEncrypt(pos, flags),
                "decrypt" => RunDecrypt(pos, flags),
                "clean-meta" => RunCleanMeta(pos, flags, password),
                "redact" => RunRedact(pos, flags, password),
                "analyze" => RunAnalyze(pos),
                "bookmarks" => RunBookmarks(pos, flags, switches, password),
                "ocr" => RunOcr(pos, flags, switches, password),
                "word" => RunWord(pos, flags, password),
                "extract-images" => RunExtractImages(pos, flags, switches, password),
                "crop" => RunCrop(pos, flags, password),
                "pagesize" => RunPageSize(pos, flags, switches, password),
                "nup" => RunNUp(pos, flags, switches, password),
                "booklet" => RunBooklet(pos, flags, switches, password),
                "poster" => RunPoster(pos, flags, switches, password),
                "halve" => RunHalve(pos, flags, switches, password),
                "repair" => RunRepair(pos, flags, switches, password),
                "flatten" => RunFlatten(pos, flags, switches, password),
                "color" => RunColor(pos, flags, switches, password),
                "invoice-pack" => RunInvoicePack(pos, flags, switches, password),
                "stamp" => RunStamp(pos, flags, switches, password),
                "straddle-seal" => RunStraddleSeal(pos, flags, password),
                "outline" => RunOutline(pos, flags, switches, password),
                "bleed" => RunBleed(pos, flags, password),
                "metadata" => RunMetadata(pos, flags, password),
                "prepress" => RunPrepress(pos, flags, switches, password),
                "compare" => RunCompare(pos, flags, switches, password),
                "import" => RunImport(pos, flags, switches),
                "workflow" => RunWorkflow(pos, flags, password),
                "run" => RunBatchWorkflow(pos, flags, switches, password),
                "rename-from" => RunRenameFrom(pos, flags, switches, password),
                "rename" => RunRename(pos, flags, switches, password),
                _ => Fail($"未知命令：{cmd}\n运行 gerbeepdf-cli help 查看用法")
            };
        }
        catch (Exception ex)
        {
            return Fail(ex.Message);
        }
    }

    private static int Fail(string msg)
    {
        Console.Error.WriteLine($"错误：{msg}");
        return 1;
    }

    private static PdfRectPt ParseRect(string raw)
    {
        var p = raw.Split(',').Select(s => double.TryParse(s.Trim(), out var v) ? v : double.NaN).ToArray();
        if (p.Length != 4 || p.Any(double.IsNaN)) return new PdfRectPt(0, 0, 0, 0);
        return new PdfRectPt(p[0], p[1], p[2], p[3]);
    }

    private static void PrintUsage()
    {
        Console.WriteLine($"""
GerbeePDF {GerbeeAppInfo.Version} 本地离线 PDF 工具（Windows x64）

用法: gerbeepdf-cli <命令> [选项]
通用: 加密 PDF 在各命令后加 --password <打开密码>

只读与结构化:
  --version                          显示版本号
  ocr-langs                          列出系统已安装的 Windows 离线 OCR 语言包
  info / text / search               查看信息 / 提取文本 / 全文搜索
  summary <pdf> --out summary.md     摘要（--engine local|api --model path.gguf --ocr）
  toc <pdf> --out toc.md             生成目录（支持 --write-bookmarks out.pdf）
  ask <pdf> --question "..."         问答（--top 4 --json --engine local|api --model path.gguf）
  md <pdf> --out out.md              导出 Markdown（--table md|html|plain --no-page-comments）
  table <pdf> --out out.csv          表格导出（--format csv|xls|json --no-merge-pages --sheet-per-table）
  kv <pdf> --out out.json            键值导出（--rule invoice|contract|waybill|title --format json|csv|xls）

页面组织与打印:
  merge / split / delete / rotate / extract / reorder
  interleave <odd> <even> --out <pdf> [--flip-back] [--uneven pad|truncate|error]
  interleave <one> --split --out <pdf> [--odd-pages 1,3] [--even-pages 2,4]
  print <pdf> --out <pdf> [--pages all|1-3] [--paper a4] [--portrait|--landscape] [--fit fit|width|actual|custom] [--scale 100] [--margins ...] [--copies 1] [--no-rotate]

导出与压缩:
  images <pdf> --out <目录> [--format png|jpg] [--dpi 150] [--transparent] [--grayscale]
  compress <pdf> --out <pdf> [--preset lossless|light|balanced|strong|extreme] [--target 2MB]
  compress <pdf> --out <pdf> --exact 2MB [--tolerance 2%] [--strict-below] [--keep-text] [--priority size|quality]
  extract-images <pdf> --out <目录> [--format png|jpg|tiff|original] [--min 16] [--no-dedup] [--skip-unused] [--no-alpha] [--list]

版面、印前与安全:
  crop / pagesize / nup / booklet (--per-sheet 2|4) / poster / halve
  bleed <pdf> --out <pdf> [--bleed 3mm] [--mode extend|marks] [--fill edge|scale|white] [--marks crop,fold,register,colorbar,info]
  outline <pdf> --out <pdf> [--pages 1-3] [--missing-font abort|approx|box|rasterize] [--no-verify] [--keep-text]
  watermark / headerfooter / encrypt / decrypt / clean-meta / redact / analyze / bookmarks / ocr / word
  stamp <pdf...> --seal seal.png --out <目录或pdf> [--pos bottom-right] [--margin 15mm] [--page last] [--size 40mm] [--keyword 签章] [--overwrite]
  straddle-seal <pdf> --seal seal.png --out <pdf> [--edge left|right|top] [--width 40mm] [--height 40mm] [--offset 5mm] [--pages all|odd|even|1-10]
  invoice-pack <pdf...> --out packed.pdf [--per-sheet 4] [--paper a4|a5] [--landscape] [--sort order|amount|date] [--json info.json]
  repair / flatten / color / metadata / prepress / compare (--json report.json) / import

工作流与批量改名:
  appearance [show | set system|light|dark | mode original|inverted|grayscale|papergray | reset]
  workflow <pdf> --out <pdf> --steps "compress:balanced;watermark:机密;encrypt:pw;decrypt;..."
  run <workflow.json> <文件或目录...> --out <目录> [--dry-run] [--jobs 4] [--continue-on-error] [--retry] [--report r.csv] [--template invoice|contract|scan|outline]
  rename <文件或目录...> [--rule invoice|contract|waybill|title] [--template "..."] [--dry-run] [--apply] [--conflict suffix|skip] [--undo] [--csv map.csv]
  rename-from <list.csv> <文件或目录...> [--match order|key|field] [--key-col 名称] [--template "..."] [--dry-run] [--apply] [--csv map.csv]
""");
    }

    private static int RunOcrLangs()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count == 0) { Console.WriteLine("No Windows OCR language packs detected."); return 0; }
        foreach (var l in langs) Console.WriteLine($"{l.LanguageTag}\t{l.DisplayName}");
        return 0;
    }

    private static int RunAppearance(List<string> pos)
    {
        var s = PdfAppearanceService.Load();
        if (pos.Count == 0 || pos[0].Equals("show", StringComparison.OrdinalIgnoreCase))
        {
            Console.WriteLine($"外观：{s.Theme}  页面显示模式：{s.PdfMode}");
            return 0;
        }
        switch (pos[0].ToLowerInvariant())
        {
            case "set" when pos.Count >= 2:
                s.Theme = pos[1].ToLowerInvariant() switch { "light" => AppAppearanceMode.Light, "dark" => AppAppearanceMode.Dark, _ => AppAppearanceMode.System };
                PdfAppearanceService.Save(s);
                Console.WriteLine($"外观已设置为：{s.Theme}");
                break;
            case "mode" when pos.Count >= 2:
                s.PdfMode = pos[1].ToLowerInvariant() switch
                {
                    "inverted" => PdfDisplayFilterMode.Inverted,
                    "grayscale" => PdfDisplayFilterMode.Grayscale,
                    "papergray" => PdfDisplayFilterMode.PaperGray,
                    _ => PdfDisplayFilterMode.Original
                };
                PdfAppearanceService.Save(s);
                Console.WriteLine($"页面显示模式已设置为：{s.PdfMode}");
                break;
            case "reset":
                s = new AppearanceSettings();
                PdfAppearanceService.Save(s);
                Console.WriteLine("外观设置已重置。");
                break;
            default:
                return Fail("用法: appearance [show | set system|light|dark | mode original|inverted|grayscale|papergray | reset]");
        }
        return 0;
    }

    private static int RunInfo(List<string> pos, string? password)
    {
        if (pos.Count < 1) return Fail("需要 PDF 路径");
        var s = PdfRenderService.GetDocumentSummary(pos[0], password);
        Console.WriteLine($"文件: {s.FilePath}");
        Console.WriteLine($"页数: {s.PageCount}");
        if (s.FirstPageDimensions is not null)
            Console.WriteLine($"首页尺寸: {s.FirstPageDimensions.PtText} ({s.FirstPageDimensions.MmText}, {s.FirstPageDimensions.BadgeText})");
        Console.WriteLine($"大小: {ByteSizeFormatter.Format(s.FileSizeBytes)}");
        Console.WriteLine($"加密: {(s.IsEncrypted ? "是" : "否")}");
        Console.WriteLine($"标题: {s.Title ?? "-"}");
        Console.WriteLine($"作者: {s.Author ?? "-"}");
        Console.WriteLine($"创建器: {s.Creator ?? "-"}");
        Console.WriteLine($"生成器: {s.Producer ?? "-"}");
        return 0;
    }

    private static int RunText(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1) return Fail("需要 PDF 路径");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        foreach (var t in PdfRenderService.ExtractText(pos[0], pages, password))
        {
            Console.WriteLine($"--- 第 {t.PageIndex + 1} 页 ---");
            Console.WriteLine(t.Text);
        }
        return 0;
    }

    private static int RunSummary(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: summary <pdf> --out summary.md [--engine local|api] [--model path.gguf] [--ocr]");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var engine = (flags.GetValueOrDefault("engine") ?? "").ToLowerInvariant();
        var modelPath = flags.GetValueOrDefault("model");
        if (!string.IsNullOrWhiteSpace(modelPath))
            RegisterCliModel(modelPath!);
        var hasLocal = AiLocalModelRegistry.Shared.SelectedModel is not null;
        AiPreference? pref = engine switch
        {
            "local" => AiPreference.Local,
            "api" => AiPreference.Api,
            "extractive" or "none" => null,
            _ => hasLocal ? AiPreference.Local : null
        };
        AiSummaryResult res;
        if (pref is not null)
        {
            var extracted = ExtractForCli(pos[0], password, pages);
            res = AiDocumentSummarizer.SummarizeDocumentAsync(extracted.FullText, Path.GetFileNameWithoutExtension(pos[0]),
                extracted.PageCount, pref.Value, null,
                onError: msg => Console.Error.WriteLine("提示：" + msg)).GetAwaiter().GetResult();
        }
        else
        {
            res = PdfAIAssistantService.SummarizeLocal(PdfRenderService.ExtractText(pos[0], pages, password));
        }
        File.WriteAllText(outPath, res.SummaryMarkdown, Encoding.UTF8);
        Console.WriteLine($"摘要完成：{res.KeyPoints.Count} 个要点（引擎：{AiEngineRouter.EngineDisplayName(AiDocumentSummarizer.ToEngineKindWin(res.Engine))}）-> {outPath}");
        return 0;
    }

    private static void RegisterCliModel(string modelPath)
    {
        if (!File.Exists(modelPath)) return;
        var inspected = AiLocalModelRegistry.Inspect(modelPath);
        if (inspected is not null)
        {
            AiLocalModelRegistry.Shared.Register(inspected);
            AiLocalModelRegistry.Shared.SetSelected(inspected.Id);
        }
    }

    private static AiDocumentText ExtractForCli(string pdfPath, string? password, IReadOnlyList<int>? pages)
    {
        return AiDocumentTextExtractor.Extract(pdfPath, password, pages,
            ocrPageProvider: idx =>
            {
                try
                {
                    var r = WindowsOcrService.Recognize(pdfPath, [idx], new OcrOptions(Dpi: 180), password);
                    return r.FirstOrDefault()?.Text ?? "";
                }
                catch { return null; }
            });
    }

    private static int RunToc(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: toc <pdf> --out toc.md [--write-bookmarks out.pdf]");
        var items = PdfBookmarkService.GenerateFromHeadings(pos[0], password);
        File.WriteAllText(outPath, PdfBookmarkService.ExportToText(items, false), Encoding.UTF8);
        if (flags.TryGetValue("write-bookmarks", out var bmOut))
            PdfBookmarkService.WriteLossless(items, pos[0], bmOut, password);
        Console.WriteLine($"目录已生成：{items.Count} 条 -> {outPath}");
        return 0;
    }

    private static int RunAsk(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("question", out var q)) return Fail("用法: ask <pdf> --question \"问题\" [--top 4] [--json] [--engine local|api] [--model path.gguf]");
        var top = Math.Max(1, int.TryParse(flags.GetValueOrDefault("top", "4"), out var t) ? t : 4);
        var engine = (flags.GetValueOrDefault("engine") ?? "").ToLowerInvariant();
        var modelPath = flags.GetValueOrDefault("model");
        if (!string.IsNullOrWhiteSpace(modelPath)) RegisterCliModel(modelPath!);
        var hasLocal = AiLocalModelRegistry.Shared.SelectedModel is not null;
        AiPreference? pref = engine switch
        {
            "local" => AiPreference.Local,
            "api" => AiPreference.Api,
            "extractive" or "none" => null,
            _ => hasLocal ? AiPreference.Local : null
        };
        AiAnswerResult res;
        if (pref is not null)
        {
            var extracted = ExtractForCli(pos[0], password, null);
            res = AiDocumentSummarizer.AnswerDocumentAsync(q, extracted.FullText, Path.GetFileNameWithoutExtension(pos[0]),
                pref.Value, null, onError: msg => Console.Error.WriteLine("提示：" + msg)).GetAwaiter().GetResult();
        }
        else
        {
            res = PdfAIAssistantService.AnswerLocal(PdfRenderService.ExtractText(pos[0], null, password), q, top);
        }
        if (switches.Contains("json"))
        {
            Console.WriteLine(JsonSerializer.Serialize(new
            {
                question = res.Question,
                answer = res.Answer,
                grounded = res.Grounded,
                engine = AiEngineRouter.EngineName(AiDocumentSummarizer.ToEngineKindWin(res.Engine)),
                citations = res.Citations.Select(c => new { pageIndex = c.PageIndex, snippet = c.Snippet })
            }, new JsonSerializerOptions { WriteIndented = true }));
        }
        else
        {
            Console.WriteLine(res.Answer);
            foreach (var c in res.Citations) Console.WriteLine($"  [第 {c.PageIndex + 1} 页] {c.Snippet}");
            Console.WriteLine($"（引擎：{AiEngineRouter.EngineDisplayName(AiDocumentSummarizer.ToEngineKindWin(res.Engine))}）");
        }
        return 0;
    }

    private static int RunMarkdown(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: md <pdf> --out out.md");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var mode = (flags.GetValueOrDefault("table") ?? "md").ToLowerInvariant() switch
        {
            "html" => MarkdownTableMode.Html,
            "plain" or "text" => MarkdownTableMode.Plain,
            _ => MarkdownTableMode.Markdown
        };
        var res = PdfMarkdownWriter.Export(pos[0], new MarkdownExportOptions(pages, mode, !switches.Contains("no-page-comments"), switches.Contains("ocr")), password);
        File.WriteAllText(outPath, res.Markdown, Encoding.UTF8);
        Console.WriteLine($"Markdown 已导出：标题 {res.HeadingCount} / 段落 {res.ParagraphCount} / 列表 {res.ListCount} / 表格 {res.TableCount} -> {outPath}");
        return 0;
    }

    private static int RunTable(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: table <pdf> --out out.csv [--format csv|xls|json]");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var fmtStr = (flags.GetValueOrDefault("format") ?? Path.GetExtension(outPath).TrimStart('.')).ToLowerInvariant();
        var fmt = fmtStr is "xls" or "excel" ? TabularExportFormat.Xls : (fmtStr == "json" ? TabularExportFormat.Json : TabularExportFormat.Csv);
        var tables = PdfTabularExportService.ExtractTables(pos[0], pages, !switches.Contains("no-merge-pages"), password);
        var files = PdfTabularExportService.ExportTables(tables, outPath, fmt, switches.Contains("sheet-per-table"));
        Console.WriteLine($"表格导出完成：{tables.Count} 张表 -> {string.Join(", ", files)}");
        return 0;
    }

    private static int RunKv(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: kv <pdf> --out out.json [--rule invoice|contract|waybill|title]");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var rule = flags.GetValueOrDefault("rule") ?? "invoice";
        var fmtStr = (flags.GetValueOrDefault("format") ?? Path.GetExtension(outPath).TrimStart('.')).ToLowerInvariant();
        var fmt = fmtStr == "csv" ? TabularExportFormat.Csv : (fmtStr == "xls" ? TabularExportFormat.Xls : TabularExportFormat.Json);
        var kvs = PdfTabularExportService.ExtractKeyValues(pos[0], rule, pages, password);
        PdfTabularExportService.ExportKeyValues(kvs, outPath, fmt);
        Console.WriteLine($"键值对导出完成：{kvs.Count} 项 -> {outPath}");
        return 0;
    }

    private static int RunSearch(List<string> pos, string? password)
    {
        if (pos.Count < 2) return Fail("用法: gerbeepdf-cli search <pdf> <关键词>");
        var hits = PdfRenderService.SearchText(pos[0], pos[1], password);
        Console.WriteLine($"命中 {hits.Count} 处");
        foreach (var h in hits) Console.WriteLine($"第 {h.PageIndex + 1} 页: {h.Snippet}");
        return 0;
    }

    private static int RunMerge(List<string> pos, string? password)
    {
        if (pos.Count < 2) return Fail("用法: gerbeepdf-cli merge <输出pdf> <输入1> [输入2...]");
        PdfDocumentOperations.Merge(pos.Skip(1).ToList(), pos[0], password);
        Console.WriteLine($"已合并 {pos.Count - 1} 个文件 -> {pos[0]}");
        return 0;
    }

    private static int RunSplit(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir)) return Fail("用法: split <pdf> --mode each|n|ranges --out <目录>");
        var modeStr = flags.GetValueOrDefault("mode", "each").ToLowerInvariant();
        SplitOptions opt = modeStr switch
        {
            "each" => new SplitOptions(SplitMode.EachPage, outDir),
            "n" => new SplitOptions(SplitMode.EveryN, outDir, EveryN: Math.Max(1, int.TryParse(flags.GetValueOrDefault("n", "2"), out var n) ? n : 2)),
            "ranges" => new SplitOptions(SplitMode.Ranges, outDir, Ranges: PageRangeParser.ParseRangeGroups(flags.GetValueOrDefault("ranges", ""))),
            _ => throw new PdfEngineException($"未知 mode: {modeStr}")
        };
        var outs = PdfDocumentOperations.Split(pos[0], opt, password);
        Console.WriteLine($"已拆分 {outs.Count} 个文件到 {outDir}");
        return 0;
    }

    private static int RunDelete(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --pages ... --out <pdf>");
        PdfDocumentOperations.DeletePages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages", "")), outPath, password);
        Console.WriteLine($"删页完成 -> {outPath}");
        return 0;
    }

    private static int RunRotate(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --pages ... --degrees 90 --out <pdf>");
        var deg = int.TryParse(flags.GetValueOrDefault("degrees", "90"), out var d) ? d : 90;
        PdfDocumentOperations.RotatePages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages", "")), deg, outPath, password);
        Console.WriteLine($"旋转完成 -> {outPath}");
        return 0;
    }

    private static int RunExtract(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --pages ... --out <pdf>");
        PdfDocumentOperations.ExtractPages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages", "")), outPath, password);
        Console.WriteLine($"提取完成 -> {outPath}");
        return 0;
    }

    private static int RunReorder(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("order", out var orderStr))
            return Fail("需要 <pdf> --order 3,1,2 --out <pdf>");
        var order = orderStr.Split(',').Select(s => int.TryParse(s.Trim(), out var v) ? v - 1 : -1).Where(v => v >= 0).ToList();
        PdfDocumentOperations.ReorderPages(pos[0], order, outPath, password);
        Console.WriteLine($"重排完成 -> {outPath}");
        return 0;
    }

    private static int RunInterleave(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (!flags.TryGetValue("out", out var outPath)) return Fail("需要 --out <pdf>");
        var policy = (flags.GetValueOrDefault("uneven") ?? "pad").ToLowerInvariant() switch
        {
            "truncate" or "trim" => UnevenPagePolicy.Truncate,
            "error" or "fail" => UnevenPagePolicy.Error,
            _ => UnevenPagePolicy.PadBlank
        };
        var opts = new InterleaveOptions(switches.Contains("flip-back"), policy);
        InterleaveResult res;
        if (switches.Contains("split"))
        {
            if (pos.Count < 1) return Fail("用法: interleave <one.pdf> --split --out <pdf>");
            var odds = flags.TryGetValue("odd-pages", out var os) ? PageRangeParser.ParseIndices(os) : null;
            var evens = flags.TryGetValue("even-pages", out var es) ? PageRangeParser.ParseIndices(es) : null;
            res = PdfInterleaveService.InterleaveSingle(pos[0], outPath, opts, odds, evens, password);
            Console.WriteLine($"单文件奇偶交错完成：{res.TotalPages} 页（奇 {res.OddCount} / 偶 {res.EvenCount}，补白 {res.BlankPagesAdded}）-> {outPath}");
        }
        else
        {
            if (pos.Count < 2) return Fail("用法: interleave <odd.pdf> <even.pdf> --out <pdf>");
            res = PdfInterleaveService.Interleave(pos[0], pos[1], outPath, opts, password, flags.GetValueOrDefault("even-password") ?? password);
            Console.WriteLine($"奇偶交错完成：{res.TotalPages} 页（奇 {res.OddCount} / 偶 {res.EvenCount}，补白 {res.BlankPagesAdded}）-> {outPath}");
        }
        foreach (var w in res.SizeWarnings) Console.WriteLine($"警告：{w}");
        return 0;
    }

    private static int RunImages(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir)) return Fail("需要 <pdf> --out <目录>");
        var fmt = (flags.GetValueOrDefault("format") ?? "png").ToLowerInvariant() is "jpg" or "jpeg" ? ExportImageFormat.Jpeg : ExportImageFormat.Png;
        var dpi = double.TryParse(flags.GetValueOrDefault("dpi", "150"), out var d) ? d : 150;
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var res = PdfRenderService.ExportImages(pos[0], new ExportImageOptions(outDir, dpi, fmt, 0.85, pages, null, switches.Contains("transparent"), switches.Contains("grayscale")), password);
        Console.WriteLine($"已导出 {res.Count} 张图片到 {outDir}");
        return 0;
    }

    private static int RunCompress(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        if (flags.TryGetValue("exact", out var exactStr) && ByteSizeFormatter.ParseBytes(exactStr) is { } exactBytes)
        {
            var tol = double.TryParse((flags.GetValueOrDefault("tolerance") ?? "2").TrimEnd('%'), out var tv) ? tv : 2.0;
            var preferQ = !string.Equals(flags.GetValueOrDefault("priority"), "size", StringComparison.OrdinalIgnoreCase);
            var r = PdfSizeTargetSolver.Solve(pos[0], outPath, new SizeTargetOptions(exactBytes, tol, switches.Contains("strict-below"), preferQ, switches.Contains("keep-text"), password));
            Console.WriteLine($"{ByteSizeFormatter.Format(r.OriginalBytes)} -> {ByteSizeFormatter.Format(r.FinalBytes)}（目标 {ByteSizeFormatter.Format(r.TargetBytes)}，误差 {r.ErrorPercent:+0.0;-0.0;0.0}%，DPI {r.UsedDpi:0}，质量 {r.UsedQuality:F2}，耗时 {r.ElapsedSeconds:F2}s，迭代 {r.Iterations} 次）");
            Console.WriteLine($"结果：{(r.ReachedTarget ? "已达成目标" : "未完全达成")}");
            Console.WriteLine(r.Message);
            return 0;
        }
        var preset = CompressionPresetExtensions.Parse(flags.GetValueOrDefault("preset"));
        var target = flags.TryGetValue("target", out var tStr) ? ByteSizeFormatter.ParseBytes(tStr) : null;
        var res = PdfDocumentOperations.Compress(new CompressionRequest(pos[0], outPath, preset, target, true, true, password));
        Console.WriteLine($"{ByteSizeFormatter.Format(res.OriginalBytes)} -> {ByteSizeFormatter.Format(res.CompressedBytes)}（省 {res.SavedPercent:F1}%，档位 {res.UsedPreset.DisplayName()}）-> {outPath}");
        if (!string.IsNullOrEmpty(res.Note)) Console.WriteLine(res.Note);
        return 0;
    }

    private static int RunPrint(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: print <pdf> --out <pdf> [...]");
        var cfg = PdfPrintPreparation.ParseCli(flags, switches);
        PdfPrintPreparation.PrepareToPdf(pos[0], outPath, cfg, password);
        Console.WriteLine($"打印版 PDF 已生成 -> {outPath}");
        return 0;
    }

    private static int RunWatermark(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --text \"机密\" --out <pdf>");
        PdfEnhancementService.AddWatermark(pos[0], new WatermarkOptions(flags.GetValueOrDefault("text") ?? "机密"), null, outPath, password);
        Console.WriteLine($"水印已添加 -> {outPath}");
        return 0;
    }

    private static int RunHeaderFooter(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var hp = (flags.GetValueOrDefault("header") ?? "||").Split('|');
        var fp = (flags.GetValueOrDefault("footer") ?? "|{page}/{pages}|").Split('|');
        PdfEnhancementService.AddHeaderFooter(pos[0], new HeaderFooterOptions(
            hp.ElementAtOrDefault(0) ?? "", hp.ElementAtOrDefault(1) ?? "", hp.ElementAtOrDefault(2) ?? "",
            fp.ElementAtOrDefault(0) ?? "", fp.ElementAtOrDefault(1) ?? "", fp.ElementAtOrDefault(2) ?? ""), null, outPath, password);
        Console.WriteLine($"页眉页脚已添加 -> {outPath}");
        return 0;
    }

    private static int RunEncrypt(List<string> pos, Dictionary<string, string> flags)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("password", out var pw))
            return Fail("需要 <pdf> --password <pw> --out <pdf>");
        PdfEnhancementService.Encrypt(pos[0], pw, flags.GetValueOrDefault("owner") ?? pw, outPath);
        Console.WriteLine($"加密完成 -> {outPath}");
        return 0;
    }

    private static int RunDecrypt(List<string> pos, Dictionary<string, string> flags)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("password", out var pw))
            return Fail("需要 <pdf> --password <pw> --out <pdf>");
        PdfEnhancementService.Decrypt(pos[0], pw, outPath);
        Console.WriteLine($"解密完成 -> {outPath}");
        return 0;
    }

    private static int RunCleanMeta(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        PdfEnhancementService.ClearMetadata(pos[0], outPath, password);
        Console.WriteLine($"元数据已清理 -> {outPath}");
        return 0;
    }

    private static int RunRedact(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("rect", out var rectStr))
            return Fail("需要 <pdf> --page 1 --rect x,y,w,h --out <pdf>");
        var pIdx = Math.Max(0, (int.TryParse(flags.GetValueOrDefault("page", "1"), out var pn) ? pn : 1) - 1);
        PdfEnhancementService.Redact(pos[0], new Dictionary<int, IReadOnlyList<PdfRectPt>> { [pIdx] = [ParseRect(rectStr)] }, outPath, password);
        Console.WriteLine($"真涂黑完成 -> {outPath}");
        return 0;
    }

    private static int RunAnalyze(List<string> pos)
    {
        if (pos.Count < 1) return Fail("需要 PDF 路径");
        foreach (var e in PdfEnhancementService.AnalyzeElements(pos[0]))
            Console.WriteLine($"{e.Kind}\t{e.Name}\t{ByteSizeFormatter.Format(e.Bytes)}");
        return 0;
    }

    private static int RunBookmarks(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1) return Fail("用法: bookmarks <pdf> [--out out.pdf] [--from-toc|--from-headings|--import toc.txt|--export toc.csv] [--offset +1]");
        var offset = int.TryParse((flags.GetValueOrDefault("offset") ?? "0").TrimStart('+'), out var ov) ? ov : 0;
        var total = PdfRenderService.GetPageCount(pos[0], password);
        List<BookmarkItem> items;
        if (switches.Contains("from-toc")) items = PdfBookmarkService.ParseFromTocPages(pos[0], offset, password);
        else if (switches.Contains("from-headings")) items = PdfBookmarkService.GenerateFromHeadings(pos[0], password);
        else if (flags.TryGetValue("import", out var imp)) items = PdfBookmarkService.ImportFromFile(imp, offset, total);
        else items = PdfEnhancementService.ReadBookmarks(pos[0], password);

        if (flags.TryGetValue("export", out var exp))
        {
            File.WriteAllText(exp, PdfBookmarkService.ExportToText(items, exp.EndsWith(".csv", StringComparison.OrdinalIgnoreCase)), Encoding.UTF8);
            Console.WriteLine($"书签已导出：{items.Count} 条 -> {exp}");
        }
        if (flags.TryGetValue("out", out var outPath))
        {
            if (switches.Contains("lossless")) PdfBookmarkService.WriteLossless(items, pos[0], outPath, password);
            else PdfEnhancementService.WriteBookmarks(items, pos[0], outPath, password);
            Console.WriteLine($"书签已写入（{items.Count} 条）-> {outPath}");
        }
        return 0;
    }

    private static int RunOcr(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1) return Fail("需要 PDF 路径");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var langs = flags.TryGetValue("langs", out var l) ? l.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trim()).ToList() : null;
        if (flags.TryGetValue("out", out var outPath))
        {
            var ocrOpts = new OcrOptions(Languages: langs, RemoveBackground: switches.Contains("remove-bg"));
            WindowsOcrService.MakeSearchablePdf(pos[0], outPath, pages, ocrOpts, password);
            Console.WriteLine($"可搜索 PDF 已生成 -> {outPath}");
        }
        else
        {
            var ocrOpts = new OcrOptions(Languages: langs, Dpi: 200, RemoveBackground: switches.Contains("remove-bg"));
            var res = WindowsOcrService.Recognize(pos[0], pages, ocrOpts, password);
            foreach (var r in res) Console.WriteLine($"--- 第 {r.PageIndex + 1} 页 ---\n{r.Text}");
        }
        return 0;
    }

    private static int RunWord(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <rtf>");
        var strat = string.Equals(flags.GetValueOrDefault("strategy"), "layout", StringComparison.OrdinalIgnoreCase)
            ? WordExportStrategy.LayoutPreserving : WordExportStrategy.Editable;
        PdfExtrasService.ExportWord(pos[0], outPath, strat, password);
        Console.WriteLine($"导出 Word 完成 -> {outPath}");
        return 0;
    }

    private static int RunExtractImages(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir)) return Fail("需要 <pdf> --out <目录>");
        var fmt = (flags.GetValueOrDefault("format") ?? "png").ToLowerInvariant() switch
        {
            "jpg" or "jpeg" => EmbeddedImageOutputFormat.Jpeg,
            "tiff" or "tif" => EmbeddedImageOutputFormat.Tiff,
            "original" => EmbeddedImageOutputFormat.Original,
            _ => EmbeddedImageOutputFormat.Png
        };
        var minPx = Math.Max(1, int.TryParse(flags.GetValueOrDefault("min", "16"), out var m) ? m : 16);
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var res = PdfImageExtractorService.Extract(pos[0], outDir, new EmbeddedImageExtractOptions(
            fmt, 0.9, minPx, !switches.Contains("no-dedup"), switches.Contains("skip-unused"), !switches.Contains("no-alpha"), pages), password);
        foreach (var r in res)
        {
            var tag = r.Referenced ? "" : " [未引用]";
            Console.WriteLine($"{Path.GetFileName(r.FilePath)}  {r.PixelWidth}x{r.PixelHeight}  {r.OriginalFormat} {r.BitsPerComponent}bit {r.ColorSpace}  {ByteSizeFormatter.Format(r.ByteSize)}  页:{string.Join(",", r.AllPageIndices.Select(x => x + 1))}{tag}");
        }
        Console.WriteLine($"共提取 {res.Count} 张图片到 {outDir}");
        if (switches.Contains("list"))
        {
            Console.WriteLine("--- 全部图片清单 ---");
            foreach (var r in res) Console.WriteLine($"p{r.PageIndex + 1} {r.ResourceName} {r.PixelWidth}x{r.PixelHeight} {r.OriginalFormat} {r.ColorSpace} {r.BitsPerComponent}bit {Path.GetFileName(r.FilePath)} {r.Note}");
        }
        return 0;
    }

    private static int RunCrop(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf> [--rect x,y,w,h | --insets 10mm] [--mode box|hard]");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var mode = string.Equals(flags.GetValueOrDefault("mode"), "box", StringComparison.OrdinalIgnoreCase) ? CropMode.Box : CropMode.Hard;
        PdfRectPt rect;
        if (flags.TryGetValue("insets", out var ins))
        {
            var dim = PdfRenderService.GetPageDimensions(pos[0], pages?.FirstOrDefault() ?? 0, password);
            var parts = ins.Split(',').Select(s => PdfLengthUnitExtensions.ParseToPoints(s) ?? 0).ToArray();
            double t = parts[0], r = parts.Length > 1 ? parts[1] : t, b = parts.Length > 2 ? parts[2] : t, l = parts.Length > 3 ? parts[3] : r;
            rect = new PdfRectPt(l, b, Math.Max(2, dim.WidthPt - l - r), Math.Max(2, dim.HeightPt - t - b));
        }
        else if (flags.TryGetValue("rect", out var rectStr))
        {
            rect = ParseRect(rectStr);
        }
        else return Fail("请提供 --rect 或 --insets");
        PdfLayoutService.Crop(pos[0], new CropOptions(rect, pages, mode), outPath, password);
        Console.WriteLine($"裁剪完成 -> {outPath}");
        return 0;
    }

    private static int RunPageSize(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("size", out var sizeRaw))
            return Fail("需要 <pdf> --size a4|a3|a5|letter|legal|WxH --out <pdf>");
        PageSizePreset preset = sizeRaw.ToLowerInvariant() switch
        {
            "a4" => PageSizePreset.A4,
            "a3" => PageSizePreset.A3,
            "a5" => PageSizePreset.A5,
            "letter" => PageSizePreset.Letter,
            "legal" => PageSizePreset.Legal,
            "original" => PageSizePreset.Original,
            _ => PageSizePreset.Custom
        };
        double? cw = null, ch = null;
        if (preset == PageSizePreset.Custom)
        {
            var parsed = PdfLengthUnitExtensions.ParsePaperSize(sizeRaw);
            if (parsed is null) return Fail($"未知尺寸：{sizeRaw}");
            cw = parsed.Value.WidthPt; ch = parsed.Value.HeightPt;
        }
        PageOrientationOverride? orient = switches.Contains("landscape") ? PageOrientationOverride.Landscape : (switches.Contains("portrait") ? PageOrientationOverride.Portrait : null);
        var margin = PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("margin") ?? "0") ?? 0;
        var fit = (flags.GetValueOrDefault("fit") ?? "contain").ToLowerInvariant() switch
        {
            "cover" => ContentFitMode.Cover, "stretch" => ContentFitMode.Stretch, "none" => ContentFitMode.None, _ => ContentFitMode.Contain
        };
        var extraRot = int.TryParse(flags.GetValueOrDefault("rotate", "0"), out var rv) ? rv : 0;
        PdfLayoutService.ChangePageSize(pos[0], new ResizeOptions(preset, cw, ch, !switches.Contains("no-scale"), margin, true, orient, fit, ContentAlignment.Center, extraRot), outPath, password);
        Console.WriteLine($"页面尺寸已调整 -> {outPath}");
        return 0;
    }

    private static int RunNUp(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var paper = PdfLengthUnitExtensions.ParsePaperSize(flags.GetValueOrDefault("paper") ?? "a4") ?? (595.28, 841.89);
        var opt = new NUpOptions(
            Columns: int.TryParse(flags.GetValueOrDefault("cols", "2"), out var c) ? c : 2,
            Rows: int.TryParse(flags.GetValueOrDefault("rows", "2"), out var r) ? r : 2,
            PaperWidthPt: paper.WidthPt, PaperHeightPt: paper.HeightPt,
            Landscape: switches.Contains("landscape"),
            Gap: double.TryParse(flags.GetValueOrDefault("gap", "8"), out var g) ? g : 8,
            Margin: double.TryParse(flags.GetValueOrDefault("margin", "24"), out var m) ? m : 24,
            DrawBorder: !switches.Contains("no-border"),
            ShowPageNumbers: switches.Contains("page-numbers"),
            DrawCropMarks: switches.Contains("marks"),
            DrawRegistration: switches.Contains("marks"),
            AutoRotate: string.Equals(flags.GetValueOrDefault("rotate"), "auto", StringComparison.OrdinalIgnoreCase),
            PageIndices: flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null);
        PdfLayoutService.NUp(pos[0], opt, outPath, password);
        Console.WriteLine($"N 合 1 完成 -> {outPath}");
        return 0;
    }

    private static int RunBooklet(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var per = int.TryParse(flags.GetValueOrDefault("per-sheet", "2"), out var ps) && ps == 4 ? 4 : 2;
        var opt = new BookletOptions(
            Landscape: switches.Contains("landscape") || !switches.Contains("portrait"),
            Gap: double.TryParse(flags.GetValueOrDefault("gap", "0"), out var g) ? g : 0,
            Margin: double.TryParse(flags.GetValueOrDefault("margin", "0"), out var m) ? m : 0,
            DrawBorder: switches.Contains("border"),
            PerSheet: per,
            DrawFoldLine: switches.Contains("fold"),
            DrawCropMarks: switches.Contains("marks"),
            DrawRegistration: switches.Contains("marks"),
            AutoRotate: string.Equals(flags.GetValueOrDefault("rotate"), "auto", StringComparison.OrdinalIgnoreCase),
            PageIndices: flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null);
        var padded = PdfLayoutService.MakeBooklet(pos[0], opt, outPath, password);
        var faces = Math.Max(1, padded / per);
        var sheets = Math.Max(1, (faces + 1) / 2);
        Console.WriteLine($"小册子已生成（{padded} 页，每张 {per} 页 -> {faces} 面 / {sheets} 张双面纸）-> {outPath}");
        return 0;
    }

    private static int RunPoster(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var opt = new PosterOptions(
            Scale: double.TryParse(flags.GetValueOrDefault("scale", "2"), out var sc) ? sc : 2,
            Columns: flags.TryGetValue("cols", out var cs) && int.TryParse(cs, out var cv) ? cv : null,
            Rows: flags.TryGetValue("rows", out var rs) && int.TryParse(rs, out var rv) ? rv : null,
            Overlap: double.TryParse(flags.GetValueOrDefault("overlap", "0"), out var ov) ? ov : 0,
            DrawBorder: !switches.Contains("no-border"));
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var res = PdfLayoutService.MakePoster(pos[0], opt, outPath, pages, password);
        Console.WriteLine($"海报分块完成：{res.Columns}×{res.Rows} = {res.PageCount} 块 -> {outPath}");
        return 0;
    }

    private static int RunHalve(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        PdfLayoutService.HalvePages(pos[0], switches.Contains("vertical"), outPath, password);
        Console.WriteLine($"拆半完成 -> {outPath}");
        return 0;
    }

    private static int RunRepair(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1) return Fail("用法: repair <pdf> [--out <pdf>] [--diagnose-only] [--report report.json]");
        if (switches.Contains("diagnose-only") || !flags.ContainsKey("out"))
        {
            var diag = PdfDiagnosticsService.Diagnose(pos[0], password);
            Console.WriteLine(diag.ToText());
            if (flags.TryGetValue("report", out var repPath))
                File.WriteAllText(repPath, repPath.EndsWith(".json", StringComparison.OrdinalIgnoreCase) ? diag.ToJson() : diag.ToText(), Encoding.UTF8);
            return 0;
        }
        var outPath = flags["out"];
        var r = PdfExtrasService.Repair(pos[0], outPath, password);
        Console.WriteLine($"修复完成（{r.Method}，{r.PageCount} 页）-> {outPath}");
        if (!string.IsNullOrEmpty(r.Note)) Console.WriteLine(r.Note);
        return 0;
    }

    private static int RunFlatten(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        PdfExtrasService.Flatten(pos[0], outPath, pages, password);
        Console.WriteLine($"已拍平 -> {outPath}");
        return 0;
    }

    private static int RunColor(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --mode grayscale|invert|adjust|cmyk --out <pdf>");
        var mode = (flags.GetValueOrDefault("mode") ?? "grayscale").ToLowerInvariant() switch
        {
            "invert" => ColorConvertMode.Invert, "adjust" => ColorConvertMode.Adjust, "cmyk" => ColorConvertMode.Cmyk, _ => ColorConvertMode.Grayscale
        };
        var opt = new ColorConvertOptions(mode,
            double.TryParse(flags.GetValueOrDefault("brightness", "0"), out var br) ? br : 0,
            double.TryParse(flags.GetValueOrDefault("contrast", "1"), out var ct) ? ct : 1,
            double.TryParse(flags.GetValueOrDefault("saturation", "1"), out var st) ? st : 1,
            double.TryParse(flags.GetValueOrDefault("dpi", "150"), out var dpi) ? dpi : 150);
        PdfExtrasService.ConvertColor(pos[0], opt, outPath, password);
        Console.WriteLine($"{mode} 完成 -> {outPath}");
        return 0;
    }

    private static int RunInvoicePack(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: invoice-pack <pdf...> --out packed.pdf [--json info.json]");
        var paper = PdfLengthUnitExtensions.ParsePaperSize(flags.GetValueOrDefault("paper") ?? "a4") ?? (595.28, 841.89);
        var sort = (flags.GetValueOrDefault("sort") ?? "order").ToLowerInvariant() switch
        {
            "amount" => InvoiceSortOrder.Amount, "date" => InvoiceSortOrder.Date, _ => InvoiceSortOrder.Original
        };
        var opt = new InvoicePackOptions(
            Math.Max(1, int.TryParse(flags.GetValueOrDefault("per-sheet", "4"), out var ps) ? ps : 4),
            paper.WidthPt, paper.HeightPt, switches.Contains("landscape"), sort,
            !switches.Contains("no-trim"), !switches.Contains("no-summary"), !switches.Contains("no-label"));
        var r = PdfInvoiceService.Pack(pos, outPath, opt, password);
        Console.WriteLine($"发票拼版完成：{r.InvoiceCount} 张 -> {r.SheetCount} 张纸，总金额 {r.TotalAmount:F2} -> {outPath}");
        if (flags.TryGetValue("json", out var jsonPath))
        {
            PdfInvoiceService.SaveJson(r.Invoices, jsonPath);
            Console.WriteLine($"识别结果 JSON -> {jsonPath}");
        }
        return 0;
    }

    private static int RunStamp(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("seal", out var seal) || !flags.TryGetValue("out", out var outArg))
            return Fail("用法: stamp <pdf...> --seal seal.png --out <目录或pdf>");
        var placement = new StampPlacement(
            seal,
            PdfSealAndStampService.ParsePosition(flags.GetValueOrDefault("pos")),
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("margin") ?? "15mm") ?? (15 * PdfLengthUnitExtensions.PointsPerMm),
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("size") ?? "40mm") ?? (40 * PdfLengthUnitExtensions.PointsPerMm),
            flags.TryGetValue("rect", out var rs) ? ParseRect(rs) : null,
            flags.GetValueOrDefault("keyword"),
            (flags.GetValueOrDefault("keyword-side") ?? "right").ToLowerInvariant() switch
            {
                "left" => KeywordSide.Left, "below" => KeywordSide.Below, "overlay" => KeywordSide.Overlay, _ => KeywordSide.Right
            },
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("keyword-gap") ?? "5mm") ?? (5 * PdfLengthUnitExtensions.PointsPerMm));
        var sel = flags.GetValueOrDefault("page") ?? "last";
        if (pos.Count == 1 && outArg.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase))
        {
            var pages = PdfSealAndStampService.ResolvePageSelector(sel, PdfRenderService.GetPageCount(pos[0], password));
            var n = PdfSealAndStampService.ApplyStamp(pos[0], outArg, [placement], pages, password);
            Console.WriteLine($"盖章完成：{n} 页 -> {outArg}");
        }
        else
        {
            var results = PdfSealAndStampService.ApplyBatch(pos, outArg, [placement], sel, switches.Contains("overwrite"), password);
            Console.WriteLine($"批量盖章完成：成功 {results.Count(r => r.Error is null)} / 失败 {results.Count(r => r.Error is not null)}");
        }
        return 0;
    }

    private static int RunStraddleSeal(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("seal", out var seal) || !flags.TryGetValue("out", out var outPath))
            return Fail("用法: straddle-seal <pdf> --seal seal.png --out <pdf>");
        var edge = (flags.GetValueOrDefault("edge") ?? "right").ToLowerInvariant() switch
        {
            "left" => StraddleEdge.Left, "top" => StraddleEdge.Top, _ => StraddleEdge.Right
        };
        var pages = PdfSealAndStampService.ResolvePageSelector(flags.GetValueOrDefault("pages") ?? "all", PdfRenderService.GetPageCount(pos[0], password));
        var opt = new StraddleSealOptions(seal, edge,
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("width") ?? "40mm") ?? (40 * PdfLengthUnitExtensions.PointsPerMm),
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("height") ?? "40mm") ?? (40 * PdfLengthUnitExtensions.PointsPerMm),
            PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("offset") ?? "5mm") ?? (5 * PdfLengthUnitExtensions.PointsPerMm),
            pages);
        var n = PdfSealAndStampService.ApplyStraddleSeal(pos[0], outPath, opt, password);
        Console.WriteLine($"骑缝章完成：{n} 页 -> {outPath}");
        return 0;
    }

    private static int RunOutline(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: outline <pdf> --out outlined.pdf [--missing-font abort|approx|box|rasterize]");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var opt = new OutlineOptions(pages, PdfOutlineService.ParsePolicy(flags.GetValueOrDefault("missing-font")), !switches.Contains("no-verify"), 0.05, switches.Contains("keep-text"));
        var r = PdfOutlineService.Outline(pos[0], outPath, opt, password);
        Console.WriteLine($"转曲完成：{r.PageCount} 页，字体 {r.Fonts.Count} 种{(r.MissingFonts.Count > 0 ? $"（缺失 {r.MissingFonts.Count} 种：{string.Join("、", r.MissingFonts)}）" : "")}，最大像素差 {r.MaxPixelDiff * 100:F2}% -> {outPath}");
        foreach (var w in r.Warnings) Console.WriteLine($"警告：{w}");
        return 0;
    }

    private static int RunBleed(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: bleed <pdf> --out <pdf> [--bleed 3mm] [--marks crop,fold,register]");
        var r = PdfMarkDrawer.ApplyBleed(pos[0], outPath, PdfMarkDrawer.ParseCli(flags), password);
        Console.WriteLine($"出血完成：{r.PageCount} 页，成品框 {r.TrimWidthPt:F1}×{r.TrimHeightPt:F1} pt，出血框 {r.BleedWidthPt:F1}×{r.BleedHeightPt:F1} pt，MediaBox {r.MediaWidthPt:F1}×{r.MediaHeightPt:F1} pt -> {outPath}");
        return 0;
    }

    private static int RunMetadata(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var m = PdfEnhancementService.ReadMetadata(pos[0], password);
        var kw = flags.TryGetValue("keywords", out var kRaw)
            ? kRaw.Split([',', ';', '，', '；'], StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trim()).Where(s => s.Length > 0).ToList()
            : m.Keywords;
        var updated = m with
        {
            Title = flags.GetValueOrDefault("title", m.Title),
            Author = flags.GetValueOrDefault("author", m.Author),
            Subject = flags.GetValueOrDefault("subject", m.Subject),
            Keywords = kw,
            Creator = flags.GetValueOrDefault("creator", m.Creator),
            Producer = flags.GetValueOrDefault("producer", m.Producer)
        };
        PdfEnhancementService.WriteMetadata(updated, pos[0], outPath, password);
        Console.WriteLine($"文档属性已更新 -> {outPath}");
        return 0;
    }

    private static int RunPrepress(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: prepress <pdf> --out <pdf> [--flatten] [--grayscale|--invert] [--title T]");
        var cur = pos[0];
        var tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-prep-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            if (switches.Contains("flatten"))
            {
                var t = Path.Combine(tmpDir, "flat.pdf");
                PdfExtrasService.Flatten(cur, t, null, password);
                cur = t;
            }
            if (switches.Contains("invert") || switches.Contains("grayscale"))
            {
                var t = Path.Combine(tmpDir, "color.pdf");
                var mode = switches.Contains("invert") ? ColorConvertMode.Invert : ColorConvertMode.Grayscale;
                PdfExtrasService.ConvertColor(cur, new ColorConvertOptions(mode), t, password);
                cur = t;
            }
            if (flags.TryGetValue("title", out var title))
            {
                var t = Path.Combine(tmpDir, "meta.pdf");
                var m = PdfEnhancementService.ReadMetadata(cur, password);
                PdfEnhancementService.WriteMetadata(m with { Title = title }, cur, t, password);
                cur = t;
            }
            File.Copy(cur, outPath, overwrite: true);
            Console.WriteLine($"印前处理链完成 -> {outPath}");
            return 0;
        }
        finally { try { Directory.Delete(tmpDir, recursive: true); } catch { } }
    }

    private static int RunCompare(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 2) return Fail("用法: compare <left.pdf> <right.pdf> [--threshold 0.01] [--out report.md] [--json report.json]");
        var th = double.TryParse(flags.GetValueOrDefault("threshold", "0.01"), out var t) ? t : 0.01;
        var dpi = double.TryParse(flags.GetValueOrDefault("dpi", "72"), out var d) ? d : 72;
        var r = PdfExtrasService.Compare(pos[0], pos[1], dpi, th, password, flags.GetValueOrDefault("right-password"));
        Console.WriteLine($"共 {r.TotalPages} 页：一致 {r.IdenticalPages} 页，差异 {r.ChangedPages} 页");
        foreach (var df in r.Differences) Console.WriteLine($"第 {df.PageIndex + 1} 页: {df.Status} {df.PercentText}  {df.TextSummary}");
        if (flags.TryGetValue("out", out var mdPath))
        {
            var sb = new StringBuilder();
            sb.AppendLine($"# PDF 对比报告\n\n- 左侧：{pos[0]}\n- 右侧：{pos[1]}\n- 总页数：{r.TotalPages}（一致 {r.IdenticalPages}，差异 {r.ChangedPages}）\n");
            foreach (var df in r.Differences) sb.AppendLine($"- 第 {df.PageIndex + 1} 页：{df.Status} {df.PercentText} — {df.TextSummary}");
            File.WriteAllText(mdPath, sb.ToString(), Encoding.UTF8);
            Console.WriteLine($"Markdown 报告 -> {mdPath}");
        }
        if (flags.TryGetValue("json", out var jsonPath))
        {
            File.WriteAllText(jsonPath, JsonSerializer.Serialize(r, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
            Console.WriteLine($"JSON 报告 -> {jsonPath}");
        }
        return 0;
    }

    private static int RunImport(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <文档> --out <pdf>");
        var opt = new ImportDocumentOptions(
            Landscape: switches.Contains("landscape"),
            Margin: PdfLengthUnitExtensions.ParseToPoints(flags.GetValueOrDefault("margin") ?? "56") ?? 56,
            FontSize: double.TryParse(flags.GetValueOrDefault("font", "14"), out var fs) ? fs : 14);
        var pages = PdfExtrasService.ImportToPdf(pos[0], outPath, opt);
        Console.WriteLine($"已转换 {pages} 页 -> {outPath}");
        return 0;
    }

    private static int RunWorkflow(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("steps", out var stepsStr))
            return Fail("需要 <pdf> --out <pdf> --steps \"compress:balanced;watermark:机密;grayscale;flatten\"");
        var steps = PdfWorkflowBatchService.ParseCliSteps(stepsStr);
        var workDir = Path.Combine(Path.GetTempPath(), $"gerbee-cli-wf-{Guid.NewGuid():N}");
        Directory.CreateDirectory(workDir);
        try
        {
            var res = PdfWorkflowBatchService.RunBatch([pos[0]], steps, workDir, BatchOutputNaming.Overwrite, 1, false, false, false, password,
                (src, dst) => { WindowsOcrService.MakeSearchablePdf(src, dst, null, new OcrOptions(), null); return dst; });
            if (res.FailedCount > 0) return Fail(res.Items.FirstOrDefault(i => !i.Success)?.Message ?? "工作流失败");
            if (res.Items.Count > 0 && res.Items[0].OutputPath is { } produced && File.Exists(produced))
            {
                var fullOut = Path.GetFullPath(outPath);
                var outParent = Path.GetDirectoryName(fullOut);
                if (!string.IsNullOrEmpty(outParent)) Directory.CreateDirectory(outParent);
                File.Copy(produced, fullOut, overwrite: true);
            }
            Console.WriteLine($"工作流完成 -> {outPath}");
            return 0;
        }
        finally
        {
            try { Directory.Delete(workDir, recursive: true); } catch { }
        }
    }

    private static int RunBatchWorkflow(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (!flags.TryGetValue("out", out var outDir)) return Fail("用法: run <workflow.json> <文件或目录...> --out <目录> [--template invoice]");
        BatchWorkflowTemplate? tpl = flags.TryGetValue("template", out var tk) ? PdfWorkflowBatchService.FindTemplate(tk) : null;
        var inputs = pos.ToList();
        if (tpl is null && inputs.Count > 0 && inputs[0].EndsWith(".json", StringComparison.OrdinalIgnoreCase) && File.Exists(inputs[0]))
        {
            tpl = JsonSerializer.Deserialize<BatchWorkflowTemplate>(File.ReadAllText(inputs[0], Encoding.UTF8));
            inputs = inputs.Skip(1).ToList();
        }
        if (tpl is null) return Fail("未加载有效的工作流模板。");
        var expanded = ExpandPdfInputs(inputs);
        var jobs = Math.Max(1, int.TryParse(flags.GetValueOrDefault("jobs", "1"), out var j) ? j : 1);
        var res = PdfWorkflowBatchService.RunBatch(expanded, tpl.Steps, outDir, BatchOutputNaming.WithSuffix, jobs,
            switches.Contains("continue-on-error") || !switches.Contains("stop-on-error"),
            switches.Contains("retry"), switches.Contains("dry-run"), password,
            (src, dst) => { WindowsOcrService.MakeSearchablePdf(src, dst, null, new OcrOptions(), null); return dst; });
        Console.WriteLine($"批量工作流完成：成功 {res.SucceededCount} / 失败 {res.FailedCount} / 共 {res.TotalFiles}");
        if (flags.TryGetValue("report", out var rep)) PdfWorkflowBatchService.SaveReport(res, rep);
        return res.FailedCount == 0 ? 0 : 1;
    }

    private static List<string> ExpandPdfInputs(IEnumerable<string> raw)
    {
        var list = new List<string>();
        foreach (var r in raw)
        {
            if (Directory.Exists(r)) list.AddRange(Directory.EnumerateFiles(r, "*.pdf", SearchOption.AllDirectories));
            else if (File.Exists(r)) list.Add(r);
        }
        return list;
    }

    private static int RunRename(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (switches.Contains("undo"))
        {
            var n = PdfRenameEngine.Undo();
            Console.WriteLine($"已撤销 {n} 个文件重命名。");
            return 0;
        }
        var files = ExpandPdfInputs(pos);
        var rule = flags.GetValueOrDefault("rule") ?? "invoice";
        var tpl = flags.GetValueOrDefault("template") ?? "{发票号码}_{开票日期:yyyyMMdd}";
        var skip = string.Equals(flags.GetValueOrDefault("conflict"), "skip", StringComparison.OrdinalIgnoreCase);
        var items = PdfRenameEngine.BuildPreview(files, rule, tpl, null, skip, password);
        foreach (var it in items) Console.WriteLine($"{(it.NeedsReview ? "[待确认]" : "[将改名]")} {it.CurrentName} -> {it.ProposedName}  ({it.SourceSummary})");
        if (flags.TryGetValue("csv", out var csv)) PdfRenameEngine.ExportMappingCsv(items, csv);
        if (switches.Contains("apply"))
        {
            var r = PdfRenameEngine.Apply(items, skip);
            Console.WriteLine($"已重命名 {r.RenamedCount} 个，跳过 {r.SkippedCount} 个");
        }
        return 0;
    }

    private static int RunRenameFrom(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 2) return Fail("用法: rename-from <list.csv> <文件或目录...> [--match order|key|field] [--apply]");
        var content = PdfRenameFromListService.ReadTextAutoEncoding(pos[0]);
        var (_, rows) = PdfRenameFromListService.ParseCsvOrTsv(content);
        var files = ExpandPdfInputs(pos.Skip(1));
        var items = PdfRenameFromListService.BuildPreviewFromList(rows, files,
            flags.GetValueOrDefault("match") ?? "order",
            flags.GetValueOrDefault("key-col"),
            flags.GetValueOrDefault("field-col"),
            flags.GetValueOrDefault("rule") ?? "invoice",
            flags.GetValueOrDefault("template") ?? "{序号:3}_{原文件名}",
            password: password);
        foreach (var it in items) Console.WriteLine($"{(it.NeedsReview ? "[待确认]" : "[匹配]")} {it.CurrentName} -> {it.ProposedName}");
        if (flags.TryGetValue("csv", out var csv)) PdfRenameEngine.ExportMappingCsv(items, csv);
        if (switches.Contains("apply"))
        {
            var r = PdfRenameEngine.Apply(items);
            Console.WriteLine($"已重命名 {r.RenamedCount} 个，跳过 {r.SkippedCount} 个");
        }
        return 0;
    }
}
