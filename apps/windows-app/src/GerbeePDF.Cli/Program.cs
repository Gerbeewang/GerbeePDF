// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using GerbeePDF.Core;
using GerbeePDF.Ocr;

namespace GerbeePDF.Cli;

internal static class Program
{
    private static readonly HashSet<string> BooleanSwitches = new(StringComparer.OrdinalIgnoreCase)
    {
        "remove-bg", "no-dedup", "no-scale", "landscape", "portrait",
        "no-border", "page-numbers", "border", "vertical", "transparent", "grayscale", "help"
    };

    private static int Main(string[] args)
    {
        try
        {
            Console.OutputEncoding = Encoding.UTF8;
        }
        catch { }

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

        var (pos, flags, switches) = ParseArgs(args.Skip(1).ToArray());
        var password = flags.GetValueOrDefault("password");

        try
        {
            return cmd switch
            {
                "ocr-langs" => RunOcrLangs(),
                "info" => RunInfo(pos, password),
                "text" => RunText(pos, flags, password),
                "search" => RunSearch(pos, password),
                "merge" => RunMerge(pos, password),
                "split" => RunSplit(pos, flags, password),
                "delete" => RunDelete(pos, flags, password),
                "rotate" => RunRotate(pos, flags, password),
                "extract" => RunExtract(pos, flags, password),
                "reorder" => RunReorder(pos, flags, password),
                "images" => RunImages(pos, flags, switches, password),
                "compress" => RunCompress(pos, flags, password),
                "watermark" => RunWatermark(pos, flags, password),
                "headerfooter" => RunHeaderFooter(pos, flags, password),
                "encrypt" => RunEncrypt(pos, flags),
                "decrypt" => RunDecrypt(pos, flags),
                "clean-meta" => RunCleanMeta(pos, flags, password),
                "redact" => RunRedact(pos, flags, password),
                "analyze" => RunAnalyze(pos),
                "ocr" => RunOcr(pos, flags, switches, password),
                "word" => RunWord(pos, flags, password),
                "extract-images" => RunExtractImages(pos, flags, switches, password),
                "crop" => RunCrop(pos, flags, password),
                "pagesize" => RunPageSize(pos, flags, switches, password),
                "nup" => RunNUp(pos, flags, switches, password),
                "booklet" => RunBooklet(pos, flags, switches, password),
                "poster" => RunPoster(pos, flags, switches, password),
                "halve" => RunHalve(pos, flags, switches, password),
                "repair" => RunRepair(pos, flags, password),
                "flatten" => RunFlatten(pos, flags, password),
                "color" => RunColor(pos, flags, password),
                "metadata" => RunMetadata(pos, flags, password),
                "compare" => RunCompare(pos, flags, password),
                "import" => RunImport(pos, flags, switches),
                "workflow" => RunWorkflow(pos, flags, password),
                _ => Fail($"未知命令：{cmd}\n运行 gerbeepdf-cli help 查看用法")
            };
        }
        catch (Exception ex)
        {
            return Fail(ex.Message);
        }
    }

    private static (List<string> Pos, Dictionary<string, string> Flags, HashSet<string> Switches) ParseArgs(string[] args)
    {
        var pos = new List<string>();
        var flags = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var switches = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < args.Length; i++)
        {
            var a = args[i];
            if (a.StartsWith("--", StringComparison.Ordinal))
            {
                var key = a[2..];
                if (BooleanSwitches.Contains(key))
                {
                    switches.Add(key);
                    continue;
                }

                if (i + 1 < args.Length)
                {
                    var next = args[i + 1];
                    var nextIsKnownSwitch = next.StartsWith("--", StringComparison.Ordinal)
                        && BooleanSwitches.Contains(next[2..]);
                    if (!nextIsKnownSwitch)
                    {
                        flags[key] = next;
                        i++;
                        continue;
                    }
                }

                switches.Add(key);
            }
            else
            {
                pos.Add(a);
            }
        }

        return (pos, flags, switches);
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

只读:
  --version                          显示版本号
  ocr-langs                          列出系统已安装的 Windows 离线 OCR 语言包
  info <pdf>                         输出页数/尺寸/元数据
  text <pdf> [--pages 1-3]           提取文本
  search <pdf> <关键词>              全文搜索

页面组织:
  merge <输出pdf> <输入1> [输入2...]  合并 PDF/图片（支持混排）
  split <pdf> --mode each|n|ranges --out <目录> [--n 2] [--ranges "1-3,5"]
  delete <pdf> --pages 2,4 --out <pdf>
  rotate <pdf> --pages 1,3 --degrees 90 --out <pdf>
  extract <pdf> --pages 1,3 --out <pdf>
  reorder <pdf> --order 3,1,2 --out <pdf>

导出/压缩:
  images <pdf> --out <目录> [--format png|jpg] [--dpi 150] [--pages 1-3] [--transparent] [--grayscale]
  compress <pdf> --out <pdf> [--preset lossless|light|balanced|strong|extreme] [--target 2MB]

文档增强与隐私:
  watermark <pdf> --text "机密" --out <pdf>
  headerfooter <pdf> --out <pdf> [--header "左|中|右"] [--footer "左|中|右"]
  encrypt <pdf> --password <pw> [--owner <opw>] --out <pdf>
  decrypt <pdf> --password <pw> --out <pdf>
  clean-meta <pdf> --out <pdf>
  redact <pdf> --page 1 --rect 40,740,200,40 --out <pdf>
  analyze <pdf>
  ocr <pdf> [--pages 1-3] [--langs zh-Hans,en-US] [--out <pdf>] [--remove-bg]
  word <pdf> --out <rtf> [--strategy editable|layout]

扩展工具:
  extract-images <pdf> --out <目录> [--format png|jpg] [--min 16] [--no-dedup]
  crop <pdf> --rect x,y,w,h --out <pdf> [--pages 1-3]
  pagesize <pdf> --size a4|a3|a5|letter|legal|WxH --out <pdf> [--landscape] [--portrait] [--no-scale] [--margin 0]
  nup <pdf> --out <pdf> [--cols 2 --rows 2] [--landscape] [--gap 8] [--margin 24] [--no-border] [--page-numbers]
  booklet <pdf> --out <pdf> [--landscape] [--gap 0] [--margin 0] [--border]
  poster <pdf> --out <pdf> [--scale 2] [--cols N --rows N] [--overlap 0] [--pages 1-3]
  halve <pdf> --out <pdf> [--vertical]
  repair <pdf> --out <pdf>
  flatten <pdf> --out <pdf> [--pages 1-3]
  color <pdf> --mode grayscale|invert|adjust|cmyk --out <pdf> [--brightness 0] [--contrast 1] [--saturation 1] [--dpi 150]
  metadata <pdf> --out <pdf> [--title T] [--author A] [--subject S] [--keywords "k1,k2"]
  compare <left.pdf> <right.pdf> [--threshold 0.01]
  import <doc> --out <pdf> [--landscape] [--margin 56] [--font 14]
  workflow <pdf> --out <pdf> --steps "compress:balanced;watermark:机密;grayscale;flatten"
""");
    }

    private static int RunOcrLangs()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count == 0)
        {
            Console.WriteLine("No Windows OCR language packs detected.");
            return 0;
        }
        foreach (var l in langs) Console.WriteLine($"{l.LanguageTag}\t{l.DisplayName}");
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
        var output = pos[0];
        var inputs = pos.Skip(1).ToList();
        PdfDocumentOperations.Merge(inputs, output, password);
        Console.WriteLine($"已合并 {inputs.Count} 个文件 -> {output}");
        return 0;
    }

    private static int RunSplit(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir))
            return Fail("用法: gerbeepdf-cli split <pdf> --mode each|n|ranges --out <目录>");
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
        PdfDocumentOperations.DeletePages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages")), outPath, password);
        Console.WriteLine($"完成 -> {outPath}");
        return 0;
    }

    private static int RunRotate(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --pages ... --degrees 90 --out <pdf>");
        var deg = int.TryParse(flags.GetValueOrDefault("degrees", "90"), out var d) ? d : 90;
        PdfDocumentOperations.RotatePages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages")), deg, outPath, password);
        Console.WriteLine($"完成 -> {outPath}");
        return 0;
    }

    private static int RunExtract(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --pages ... --out <pdf>");
        PdfDocumentOperations.ExtractPages(pos[0], PageRangeParser.ParseIndices(flags.GetValueOrDefault("pages")), outPath, password);
        Console.WriteLine($"完成 -> {outPath}");
        return 0;
    }

    private static int RunReorder(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --order 3,1,2 --out <pdf>");
        var order = (flags.GetValueOrDefault("order") ?? "")
            .Split([',', '，'], StringSplitOptions.RemoveEmptyEntries)
            .Select(s => int.TryParse(s.Trim(), out var v) ? v - 1 : -1)
            .Where(i => i >= 0)
            .ToList();
        PdfDocumentOperations.ReorderPages(pos[0], order, outPath, password);
        Console.WriteLine($"完成 -> {outPath}");
        return 0;
    }

    private static int RunImages(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir)) return Fail("用法: gerbeepdf-cli images <pdf> --out <目录>");
        var fmtStr = flags.GetValueOrDefault("format", "png").ToLowerInvariant();
        var fmt = fmtStr is "jpg" or "jpeg" ? ExportImageFormat.Jpeg : ExportImageFormat.Png;
        var dpi = double.TryParse(flags.GetValueOrDefault("dpi", "150"), out var d) ? d : 150;
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var results = PdfRenderService.ExportImages(pos[0], new ExportImageOptions(
            outDir, dpi, fmt, 0.85, pages, Path.GetFileNameWithoutExtension(pos[0]),
            switches.Contains("transparent") && fmt == ExportImageFormat.Png,
            switches.Contains("grayscale")), password);
        foreach (var r in results)
            Console.WriteLine($"{Path.GetFileName(r.FilePath)}  {r.PixelWidth}x{r.PixelHeight}  {ByteSizeFormatter.Format(r.ByteSize)}");
        Console.WriteLine($"共导出 {results.Count} 张");
        return 0;
    }

    private static int RunCompress(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("用法: gerbeepdf-cli compress <pdf> --out <pdf>");
        var preset = CompressionPresetExtensions.Parse(flags.GetValueOrDefault("preset", "balanced"));
        var target = ByteSizeFormatter.ParseBytes(flags.GetValueOrDefault("target"));
        var r = PdfDocumentOperations.Compress(new CompressionRequest(pos[0], outPath, preset, target, true, true, password));
        Console.WriteLine($"{ByteSizeFormatter.Format(r.OriginalBytes)} -> {ByteSizeFormatter.Format(r.CompressedBytes)}（节省 {r.SavedPercent:F1}%，档位 {r.UsedPreset}）");
        if (!string.IsNullOrEmpty(r.Note)) Console.WriteLine(r.Note);
        return 0;
    }

    private static int RunWatermark(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var text = flags.GetValueOrDefault("text", "机密 CONFIDENTIAL");
        PdfEnhancementService.AddWatermark(pos[0], new WatermarkOptions(text), null, outPath, password);
        Console.WriteLine($"水印已添加 -> {outPath}");
        return 0;
    }

    private static int RunHeaderFooter(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var h = (flags.GetValueOrDefault("header") ?? "").Split('|');
        var f = (flags.GetValueOrDefault("footer") ?? "").Split('|');
        static string At(string[] a, int idx) => idx < a.Length ? a[idx] : "";
        PdfEnhancementService.AddHeaderFooter(pos[0],
            new HeaderFooterOptions(At(h, 0), At(h, 1), At(h, 2), At(f, 0), At(f, 1), At(f, 2)),
            null, outPath, password);
        Console.WriteLine($"页眉页脚已添加 -> {outPath}");
        return 0;
    }

    private static int RunEncrypt(List<string> pos, Dictionary<string, string> flags)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("password", out var pw))
            return Fail("需要 <pdf> --password <pw> --out <pdf>");
        PdfEnhancementService.Encrypt(pos[0], pw, flags.GetValueOrDefault("owner"), outPath);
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
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --page 1 --rect x,y,w,h --out <pdf>");
        var page = Math.Max(0, (int.TryParse(flags.GetValueOrDefault("page", "1"), out var p) ? p : 1) - 1);
        var rect = ParseRect(flags.GetValueOrDefault("rect", "40,700,200,40"));
        PdfEnhancementService.Redact(pos[0], new Dictionary<int, IReadOnlyList<PdfRectPt>> { [page] = [rect] }, outPath, password);
        Console.WriteLine($"已涂黑第 {page + 1} 页 -> {outPath}");
        return 0;
    }

    private static int RunAnalyze(List<string> pos)
    {
        if (pos.Count < 1) return Fail("需要 <pdf>");
        foreach (var item in PdfEnhancementService.AnalyzeElements(pos[0]))
            Console.WriteLine($"{item.Kind}  {ByteSizeFormatter.Format(item.Bytes)}  {item.Name}");
        return 0;
    }

    private static int RunOcr(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1) return Fail("需要 <pdf>");
        var langs = flags.GetValueOrDefault("langs", "zh-Hans,en-US")
            .Split(',', StringSplitOptions.RemoveEmptyEntries)
            .Select(s => s.Trim())
            .ToList();
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        var opt = new OcrOptions(langs, 200, true, switches.Contains("remove-bg"));
        if (flags.TryGetValue("out", out var outPath))
        {
            WindowsOcrService.MakeSearchablePdf(pos[0], outPath, pages, opt, password);
            Console.WriteLine($"可搜索 PDF 已生成 -> {outPath}");
        }
        else
        {
            foreach (var r in WindowsOcrService.Recognize(pos[0], pages, opt, password))
            {
                Console.WriteLine($"--- 第 {r.PageIndex + 1} 页 ---");
                Console.WriteLine(r.Text);
            }
        }
        return 0;
    }

    private static int RunWord(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <rtf>");
        var strat = flags.GetValueOrDefault("strategy", "editable").Equals("layout", StringComparison.OrdinalIgnoreCase)
            ? WordExportStrategy.LayoutPreserving : WordExportStrategy.Editable;
        PdfExtrasService.ExportWord(pos[0], outPath, strat, password);
        Console.WriteLine($"已导出 -> {outPath}");
        return 0;
    }

    private static int RunExtractImages(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outDir)) return Fail("用法: gerbeepdf-cli extract-images <pdf> --out <目录>");
        var fmtStr = flags.GetValueOrDefault("format", "png").ToLowerInvariant();
        var fmt = fmtStr is "jpg" or "jpeg" ? ExportImageFormat.Jpeg : ExportImageFormat.Png;
        var minPx = Math.Max(1, int.TryParse(flags.GetValueOrDefault("min", "16"), out var m) ? m : 16);
        var res = PdfExtrasService.ExtractEmbeddedImages(pos[0], outDir,
            new ExtractEmbeddedImagesOptions(fmt, 0.9, minPx, !switches.Contains("no-dedup")), password);
        foreach (var r in res) Console.WriteLine($"{Path.GetFileName(r.FilePath)}  {r.PixelWidth}x{r.PixelHeight}  {ByteSizeFormatter.Format(r.ByteSize)}");
        Console.WriteLine($"共提取 {res.Count} 张图片到 {outDir}");
        return 0;
    }

    private static int RunCrop(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("rect", out var rectStr))
            return Fail("需要 <pdf> --rect x,y,w,h --out <pdf>");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        PdfLayoutService.Crop(pos[0], new CropOptions(ParseRect(rectStr), pages), outPath, password);
        Console.WriteLine($"裁剪完成 -> {outPath}");
        return 0;
    }

    private static int RunPageSize(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("size", out var sizeRaw))
            return Fail("需要 <pdf> --size a4|a3|a5|letter|legal|WxH --out <pdf>");
        var sz = sizeRaw.ToLowerInvariant();
        PageSizePreset preset;
        double? cw = null, ch = null;
        switch (sz)
        {
            case "a4": preset = PageSizePreset.A4; break;
            case "a3": preset = PageSizePreset.A3; break;
            case "a5": preset = PageSizePreset.A5; break;
            case "letter": preset = PageSizePreset.Letter; break;
            case "legal": preset = PageSizePreset.Legal; break;
            default:
                var parts = sz.Split(['x', '*', '×'], StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length != 2 || !double.TryParse(parts[0], out var w) || !double.TryParse(parts[1], out var h))
                    return Fail($"未知尺寸：{sizeRaw}（示例：a4 或 595x842）");
                preset = PageSizePreset.Custom; cw = w; ch = h;
                break;
        }
        PageOrientationOverride? orient = switches.Contains("landscape")
            ? PageOrientationOverride.Landscape
            : (switches.Contains("portrait") ? PageOrientationOverride.Portrait : null);
        var margin = double.TryParse(flags.GetValueOrDefault("margin", "0"), out var mg) ? mg : 0;
        PdfLayoutService.ChangePageSize(pos[0], new ResizeOptions(preset, cw, ch, !switches.Contains("no-scale"), margin, true, orient), outPath, password);
        Console.WriteLine($"页面尺寸已调整 -> {outPath}");
        return 0;
    }

    private static int RunNUp(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var opt = new NUpOptions(
            Columns: int.TryParse(flags.GetValueOrDefault("cols", "2"), out var c) ? c : 2,
            Rows: int.TryParse(flags.GetValueOrDefault("rows", "2"), out var r) ? r : 2,
            Landscape: switches.Contains("landscape"),
            Gap: double.TryParse(flags.GetValueOrDefault("gap", "8"), out var g) ? g : 8,
            Margin: double.TryParse(flags.GetValueOrDefault("margin", "24"), out var m) ? m : 24,
            DrawBorder: !switches.Contains("no-border"),
            ShowPageNumbers: switches.Contains("page-numbers"));
        PdfLayoutService.NUp(pos[0], opt, outPath, password);
        Console.WriteLine($"N 合 1 完成 -> {outPath}");
        return 0;
    }

    private static int RunBooklet(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var opt = new BookletOptions(
            Landscape: switches.Contains("landscape") || !switches.Contains("portrait"),
            Gap: double.TryParse(flags.GetValueOrDefault("gap", "0"), out var g) ? g : 0,
            Margin: double.TryParse(flags.GetValueOrDefault("margin", "0"), out var m) ? m : 0,
            DrawBorder: switches.Contains("border"));
        var padded = PdfLayoutService.MakeBooklet(pos[0], opt, outPath, password);
        Console.WriteLine($"小册子已生成（{padded} 页 -> {padded / 4} 张纸双面）-> {outPath}");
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

    private static int RunRepair(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var r = PdfExtrasService.Repair(pos[0], outPath, password);
        Console.WriteLine($"修复完成（{r.Method}，{r.PageCount} 页）-> {outPath}");
        if (!string.IsNullOrEmpty(r.Note)) Console.WriteLine(r.Note);
        return 0;
    }

    private static int RunFlatten(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --out <pdf>");
        var pages = flags.TryGetValue("pages", out var p) ? PageRangeParser.ParseIndices(p) : null;
        PdfExtrasService.Flatten(pos[0], outPath, pages, password);
        Console.WriteLine($"已拍平 -> {outPath}");
        return 0;
    }

    private static int RunColor(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <pdf> --mode grayscale|invert|adjust|cmyk --out <pdf>");
        var modeStr = flags.GetValueOrDefault("mode", "grayscale").ToLowerInvariant();
        var mode = modeStr switch
        {
            "grayscale" => ColorConvertMode.Grayscale,
            "invert" => ColorConvertMode.Invert,
            "adjust" => ColorConvertMode.Adjust,
            "cmyk" => ColorConvertMode.Cmyk,
            _ => throw new PdfEngineException($"未知模式：{modeStr}")
        };
        var opt = new ColorConvertOptions(
            mode,
            Brightness: double.TryParse(flags.GetValueOrDefault("brightness", "0"), out var br) ? br : 0,
            Contrast: double.TryParse(flags.GetValueOrDefault("contrast", "1"), out var ct) ? ct : 1,
            Saturation: double.TryParse(flags.GetValueOrDefault("saturation", "1"), out var st) ? st : 1,
            Dpi: double.TryParse(flags.GetValueOrDefault("dpi", "150"), out var dpi) ? dpi : 150);
        PdfExtrasService.ConvertColor(pos[0], opt, outPath, password);
        Console.WriteLine($"{mode} 完成 -> {outPath}");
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

    private static int RunCompare(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 2) return Fail("用法: gerbeepdf-cli compare <left.pdf> <right.pdf>");
        var th = double.TryParse(flags.GetValueOrDefault("threshold", "0.01"), out var t) ? t : 0.01;
        var r = PdfExtrasService.Compare(pos[0], pos[1], 72, th, password, flags.GetValueOrDefault("right-password"));
        Console.WriteLine($"共 {r.TotalPages} 页：一致 {r.IdenticalPages} 页，差异 {r.ChangedPages} 页");
        foreach (var d in r.Differences) Console.WriteLine($"第 {d.PageIndex + 1} 页: {d.Status} {d.PercentText}  {d.TextSummary}");
        return 0;
    }

    private static int RunImport(List<string> pos, Dictionary<string, string> flags, HashSet<string> switches)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath)) return Fail("需要 <文档> --out <pdf>");
        var opt = new ImportDocumentOptions(
            Landscape: switches.Contains("landscape"),
            Margin: double.TryParse(flags.GetValueOrDefault("margin", "56"), out var mg) ? mg : 56,
            FontSize: double.TryParse(flags.GetValueOrDefault("font", "14"), out var fs) ? fs : 14);
        var pages = PdfExtrasService.ImportToPdf(pos[0], outPath, opt);
        Console.WriteLine($"已转换 {pages} 页 -> {outPath}");
        return 0;
    }

    private static int RunWorkflow(List<string> pos, Dictionary<string, string> flags, string? password)
    {
        if (pos.Count < 1 || !flags.TryGetValue("out", out var outPath) || !flags.TryGetValue("steps", out var stepsStr))
            return Fail("需要 <pdf> --out <pdf> --steps \"compress:balanced;watermark:机密;grayscale;flatten\"");
        var steps = new List<WorkflowStep>();
        foreach (var raw in stepsStr.Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            var t = raw.Trim();
            var idx = t.IndexOf(':');
            var name = (idx >= 0 ? t[..idx] : t).Trim().ToLowerInvariant();
            var arg = idx >= 0 ? t[(idx + 1)..].Trim() : "";
            steps.Add(name switch
            {
                "compress" => new WorkflowStep(WorkflowStepKind.Compress, CompressPreset: CompressionPresetExtensions.Parse(arg)),
                "watermark" => new WorkflowStep(WorkflowStepKind.Watermark, WatermarkText: string.IsNullOrEmpty(arg) ? "机密" : arg),
                "headerfooter" => new WorkflowStep(WorkflowStepKind.HeaderFooter),
                "metadata" => new WorkflowStep(WorkflowStepKind.SetMetadata, MetaTitle: arg),
                "grayscale" => new WorkflowStep(WorkflowStepKind.Grayscale),
                "invert" => new WorkflowStep(WorkflowStepKind.Invert),
                "flatten" => new WorkflowStep(WorkflowStepKind.Flatten),
                "ocr" => new WorkflowStep(WorkflowStepKind.Ocr),
                "images" => new WorkflowStep(WorkflowStepKind.ExportImages),
                "word" => new WorkflowStep(WorkflowStepKind.ExportWordEditable),
                _ => throw new PdfEngineException($"未知工作流步骤：{t}")
            });
        }
        var res = PdfExtrasService.RunWorkflow(pos[0], outPath, steps, password,
            (src, dst, pw, p) => WindowsOcrService.MakeSearchablePdf(src, dst, null, null, pw, p));
        foreach (var line in res.Log) Console.WriteLine(line);
        Console.WriteLine($"工作流完成 -> {outPath}");
        return 0;
    }
}
