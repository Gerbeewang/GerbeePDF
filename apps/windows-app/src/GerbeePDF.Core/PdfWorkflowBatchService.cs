// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace GerbeePDF.Core;

public enum BatchOutputNaming
{
    KeepName,
    WithSuffix,
    Overwrite
}

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum BatchStepKind
{
    Compress,
    Watermark,
    HeaderFooter,
    SetMetadata,
    Grayscale,
    Invert,
    Flatten,
    Ocr,
    ExportImages,
    ExportWordEditable,
    Rename,
    ExtractFields,
    Stamp,
    Repair,
    Outline,
    Encrypt,
    Decrypt,
    Redact,
    Merge,
    Split,
    Move,
    Copy
}

public sealed class BatchWorkflowStep
{
    public BatchStepKind Kind { get; set; }
    public string Argument { get; set; } = "";
    public string Argument2 { get; set; } = "";
    public string Argument3 { get; set; } = "";
}

public sealed class BatchWorkflowTemplate
{
    public string Name { get; set; } = "自定义工作流";
    public List<BatchWorkflowStep> Steps { get; set; } = new();
}

public sealed record BatchFileItemResult(
    string InputPath,
    string? OutputPath,
    bool Success,
    bool DryRun,
    double ElapsedSeconds,
    string Message,
    List<string> Warnings);

public sealed record BatchWorkflowRunResult(
    int TotalFiles,
    int SucceededCount,
    int FailedCount,
    List<BatchFileItemResult> Items);

/// <summary>
/// 批量工作流升级引擎（#10）：临时文件原子替换（.overwrite 失败绝不删源文件）、并发预占唯一输出名、
/// 完成数进度、cancel/retry/dry-run、encrypt->decrypt activePassword 传递、全步骤覆盖与 CSV/JSON 报告。
/// </summary>
public static class PdfWorkflowBatchService
{
    public static List<BatchWorkflowTemplate> BuiltInTemplates =>
    [
        new BatchWorkflowTemplate
        {
            Name = "发票归档",
            Steps =
            [
                new BatchWorkflowStep { Kind = BatchStepKind.Ocr },
                new BatchWorkflowStep { Kind = BatchStepKind.Rename, Argument = "invoice", Argument2 = "{发票号码}_{开票日期:yyyyMMdd}" },
                new BatchWorkflowStep { Kind = BatchStepKind.Compress, Argument = "balanced" }
            ]
        },
        new BatchWorkflowTemplate
        {
            Name = "合同脱敏",
            Steps =
            [
                new BatchWorkflowStep { Kind = BatchStepKind.Watermark, Argument = "内部机密" },
                new BatchWorkflowStep { Kind = BatchStepKind.Flatten },
                new BatchWorkflowStep { Kind = BatchStepKind.Compress, Argument = "balanced" }
            ]
        },
        new BatchWorkflowTemplate
        {
            Name = "扫描件转可搜索",
            Steps =
            [
                new BatchWorkflowStep { Kind = BatchStepKind.Repair },
                new BatchWorkflowStep { Kind = BatchStepKind.Ocr }
            ]
        },
        new BatchWorkflowTemplate
        {
            Name = "印前转曲",
            Steps =
            [
                new BatchWorkflowStep { Kind = BatchStepKind.Flatten },
                new BatchWorkflowStep { Kind = BatchStepKind.Outline, Argument = "approx" }
            ]
        }
    ];

    public static BatchWorkflowTemplate? FindTemplate(string? nameOrKey)
    {
        var key = (nameOrKey ?? "").Trim().ToLowerInvariant();
        return key switch
        {
            "invoice" or "发票归档" => BuiltInTemplates[0],
            "contract" or "合同脱敏" => BuiltInTemplates[1],
            "scan" or "扫描件转可搜索" => BuiltInTemplates[2],
            "outline" or "印前转曲" => BuiltInTemplates[3],
            _ => BuiltInTemplates.FirstOrDefault(t => t.Name.Equals(nameOrKey, StringComparison.OrdinalIgnoreCase))
        };
    }

    public static List<BatchWorkflowStep> ParseCliSteps(string spec)
    {
        var list = new List<BatchWorkflowStep>();
        foreach (var raw in spec.Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            var segs = raw.Trim().Split(':');
            if (segs.Length == 0) continue;
            var cmd = segs[0].Trim().ToLowerInvariant();
            BatchStepKind? kind = cmd switch
            {
                "compress" => BatchStepKind.Compress,
                "watermark" => BatchStepKind.Watermark,
                "headerfooter" => BatchStepKind.HeaderFooter,
                "metadata" => BatchStepKind.SetMetadata,
                "grayscale" => BatchStepKind.Grayscale,
                "invert" => BatchStepKind.Invert,
                "flatten" => BatchStepKind.Flatten,
                "ocr" => BatchStepKind.Ocr,
                "images" => BatchStepKind.ExportImages,
                "word" => BatchStepKind.ExportWordEditable,
                "rename" => BatchStepKind.Rename,
                "extractfields" or "extract-fields" => BatchStepKind.ExtractFields,
                "stamp" => BatchStepKind.Stamp,
                "repair" => BatchStepKind.Repair,
                "outline" => BatchStepKind.Outline,
                "encrypt" => BatchStepKind.Encrypt,
                "decrypt" => BatchStepKind.Decrypt,
                "redact" => BatchStepKind.Redact,
                "merge" => BatchStepKind.Merge,
                "split" => BatchStepKind.Split,
                "move" => BatchStepKind.Move,
                "copy" => BatchStepKind.Copy,
                _ => null
            };
            if (kind.HasValue)
            {
                list.Add(new BatchWorkflowStep
                {
                    Kind = kind.Value,
                    Argument = segs.Length > 1 ? segs[1] : "",
                    Argument2 = segs.Length > 2 ? segs[2] : "",
                    Argument3 = segs.Length > 3 ? segs[3] : ""
                });
            }
        }
        return list;
    }

    public static BatchWorkflowRunResult RunBatch(
        IReadOnlyList<string> inputPaths,
        IReadOnlyList<BatchWorkflowStep> steps,
        string outputDirectory,
        BatchOutputNaming naming = BatchOutputNaming.WithSuffix,
        int maxConcurrency = 1,
        bool continueOnError = true,
        bool retryOnce = false,
        bool dryRun = false,
        string? password = null,
        Func<string, string, string?>? ocrHandler = null,
        Action<double>? progress = null,
        CancellationToken ct = default)
    {
        Directory.CreateDirectory(outputDirectory);
        var reservedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var nameLock = new object();
        var results = new BatchFileItemResult[inputPaths.Count];
        var completed = 0;
        var shouldStop = 0;

        string AllocateDestPath(string src, string proposedBase)
        {
            lock (nameLock)
            {
                var ext = ".pdf";
                var name = naming == BatchOutputNaming.WithSuffix ? $"{proposedBase}-处理" : proposedBase;
                var candidate = Path.Combine(outputDirectory, name + ext);
                if (naming == BatchOutputNaming.Overwrite)
                {
                    reservedNames.Add(candidate);
                    return candidate;
                }
                if (!reservedNames.Contains(candidate) && !File.Exists(candidate))
                {
                    reservedNames.Add(candidate);
                    return candidate;
                }
                for (var n = 2; n < 10000; n++)
                {
                    var alt = Path.Combine(outputDirectory, $"{name} {n}{ext}");
                    if (!reservedNames.Contains(alt) && !File.Exists(alt))
                    {
                        reservedNames.Add(alt);
                        return alt;
                    }
                }
                var fallback = Path.Combine(outputDirectory, $"{name}-{Guid.NewGuid():N}{ext}");
                reservedNames.Add(fallback);
                return fallback;
            }
        }

        void ProcessIndex(int i)
        {
            if (ct.IsCancellationRequested || Volatile.Read(ref shouldStop) == 1)
            {
                results[i] = new BatchFileItemResult(inputPaths[i], null, false, dryRun, 0, "已取消", []);
                return;
            }

            var src = inputPaths[i];
            var sw = Stopwatch.StartNew();
            if (dryRun)
            {
                var dest = AllocateDestPath(src, Path.GetFileNameWithoutExtension(src));
                results[i] = new BatchFileItemResult(src, dest, true, true, sw.Elapsed.TotalSeconds, $"试运行：{steps.Count} 步 -> {Path.GetFileName(dest)}", []);
                var done = Interlocked.Increment(ref completed);
                progress?.Invoke((double)done / Math.Max(1, inputPaths.Count));
                return;
            }

            Exception? lastEx = null;
            var attempts = retryOnce ? 2 : 1;
            for (var a = 0; a < attempts; a++)
            {
                try
                {
                    var (finalPath, warnings) = RunSinglePipeline(src, steps, outputDirectory, AllocateDestPath, password, ocrHandler, ct);
                    sw.Stop();
                    results[i] = new BatchFileItemResult(src, finalPath, true, false, sw.Elapsed.TotalSeconds, "完成", warnings);
                    lastEx = null;
                    break;
                }
                catch (Exception ex)
                {
                    lastEx = ex;
                }
            }

            if (lastEx is not null)
            {
                sw.Stop();
                results[i] = new BatchFileItemResult(src, null, false, false, sw.Elapsed.TotalSeconds, lastEx.Message, []);
                if (!continueOnError) Interlocked.Exchange(ref shouldStop, 1);
            }

            var d = Interlocked.Increment(ref completed);
            progress?.Invoke((double)d / Math.Max(1, inputPaths.Count));
        }

        var workers = Math.Max(1, maxConcurrency);
        if (workers == 1)
        {
            for (var i = 0; i < inputPaths.Count; i++) ProcessIndex(i);
        }
        else
        {
            Parallel.For(0, inputPaths.Count, new ParallelOptions { MaxDegreeOfParallelism = workers, CancellationToken = ct }, ProcessIndex);
        }

        var list = results.Where(r => r is not null).ToList();
        return new BatchWorkflowRunResult(list.Count, list.Count(r => r.Success), list.Count(r => !r.Success), list);
    }

    private static (string FinalPath, List<string> Warnings) RunSinglePipeline(
        string inputPath,
        IReadOnlyList<BatchWorkflowStep> steps,
        string outputDirectory,
        Func<string, string, string> allocateDest,
        string? initialPassword,
        Func<string, string, string?>? ocrHandler,
        CancellationToken ct)
    {
        var workDir = Path.Combine(Path.GetTempPath(), $"gerbee-wf-{Guid.NewGuid():N}");
        Directory.CreateDirectory(workDir);
        var warnings = new List<string>();
        var current = Path.Combine(workDir, "step-0.pdf");
        File.Copy(inputPath, current, overwrite: true);
        var proposedBase = Path.GetFileNameWithoutExtension(inputPath);
        string? activePassword = initialPassword;
        var idx = 0;

        try
        {
            foreach (var step in steps)
            {
                ct.ThrowIfCancellationRequested();
                idx++;
                var next = Path.Combine(workDir, $"step-{idx}.pdf");
                switch (step.Kind)
                {
                    case BatchStepKind.Compress:
                        if (step.Argument.StartsWith("exact:", StringComparison.OrdinalIgnoreCase))
                        {
                            var b = ByteSizeFormatter.ParseBytes(step.Argument[6..]) ?? 512 * 1024;
                            PdfSizeTargetSolver.Solve(current, next, new SizeTargetOptions(b, Password: activePassword), ct: ct);
                        }
                        else
                        {
                            var preset = CompressionPresetExtensions.Parse(step.Argument);
                            PdfDocumentOperations.Compress(new CompressionRequest(current, next, preset, Password: activePassword));
                        }
                        current = next;
                        break;

                    case BatchStepKind.Watermark:
                        PdfEnhancementService.AddWatermark(current, new WatermarkOptions(string.IsNullOrWhiteSpace(step.Argument) ? "机密" : step.Argument), null, next, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.HeaderFooter:
                    {
                        var h = string.IsNullOrWhiteSpace(step.Argument) ? "|{title}|" : step.Argument;
                        var f = string.IsNullOrWhiteSpace(step.Argument2) ? "|{page}/{pages}|" : step.Argument2;
                        var hp = h.Split('|');
                        var fp = f.Split('|');
                        PdfEnhancementService.AddHeaderFooter(current, new HeaderFooterOptions(
                            hp.ElementAtOrDefault(0) ?? "", hp.ElementAtOrDefault(1) ?? "", hp.ElementAtOrDefault(2) ?? "",
                            fp.ElementAtOrDefault(0) ?? "", fp.ElementAtOrDefault(1) ?? "", fp.ElementAtOrDefault(2) ?? ""),
                            null, next, activePassword);
                        current = next;
                        break;
                    }

                    case BatchStepKind.SetMetadata:
                        PdfEnhancementService.WriteMetadata(new DocumentMetadata(Title: step.Argument, Author: step.Argument2), current, next, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Grayscale:
                        PdfExtrasService.ConvertColor(current, new ColorConvertOptions(ColorConvertMode.Grayscale), next, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Invert:
                        PdfExtrasService.ConvertColor(current, new ColorConvertOptions(ColorConvertMode.Invert), next, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Flatten:
                        PdfExtrasService.Flatten(current, next, null, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Ocr:
                        if (ocrHandler is not null)
                        {
                            var produced = ocrHandler(current, next);
                            if (!string.IsNullOrEmpty(produced) && File.Exists(produced)) current = produced;
                        }
                        else
                        {
                            warnings.Add("未注入 OCR 处理器，跳过 OCR 步骤");
                        }
                        break;

                    case BatchStepKind.Repair:
                        PdfExtrasService.Repair(current, next, activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Outline:
                        PdfOutlineService.Outline(current, next, new OutlineOptions(MissingFontPolicy: PdfOutlineService.ParsePolicy(step.Argument)), activePassword);
                        current = next;
                        break;

                    case BatchStepKind.Encrypt:
                    {
                        var pw = step.Argument;
                        PdfEnhancementService.Encrypt(current, pw, pw, next);
                        activePassword = pw;
                        current = next;
                        break;
                    }

                    case BatchStepKind.Decrypt:
                    {
                        var pw = string.IsNullOrEmpty(step.Argument) ? (activePassword ?? "") : step.Argument;
                        PdfEnhancementService.Decrypt(current, pw, next);
                        activePassword = null;
                        current = next;
                        break;
                    }

                    case BatchStepKind.Redact:
                    {
                        var p1 = int.TryParse(step.Argument, out var pn) ? Math.Max(0, pn - 1) : 0;
                        var coords = step.Argument2.Split(',').Select(s => double.TryParse(s, out var v) ? v : 0).ToArray();
                        if (coords.Length == 4)
                        {
                            PdfEnhancementService.Redact(current, new Dictionary<int, IReadOnlyList<PdfRectPt>>
                            {
                                [p1] = [new PdfRectPt(coords[0], coords[1], coords[2], coords[3])]
                            }, next, activePassword);
                            current = next;
                        }
                        break;
                    }

                    case BatchStepKind.Rename:
                    {
                        var rule = string.IsNullOrWhiteSpace(step.Argument) ? "invoice" : step.Argument;
                        var tpl = string.IsNullOrWhiteSpace(step.Argument2) ? "{发票号码}_{开票日期:yyyyMMdd}" : step.Argument2;
                        var pages = PdfRenderService.ExtractText(current, null, activePassword);
                        var fields = PdfContentFieldExtractor.ExtractFromPages(pages, rule).ToDictionary(f => f.Key, f => f.Value);
                        proposedBase = PdfContentFieldExtractor.RenderTemplate(tpl, fields, 1, proposedBase);
                        break;
                    }

                    case BatchStepKind.ExtractFields:
                    {
                        var rule = string.IsNullOrWhiteSpace(step.Argument) ? "invoice" : step.Argument;
                        var kvs = PdfTabularExportService.ExtractKeyValues(current, rule, null, activePassword);
                        var fieldOut = Path.Combine(outputDirectory, $"{proposedBase}-fields.json");
                        if (File.Exists(fieldOut)) File.Delete(fieldOut);
                        PdfTabularExportService.ExportKeyValues(kvs, fieldOut, TabularExportFormat.Json);
                        break;
                    }

                    case BatchStepKind.Stamp:
                        if (!string.IsNullOrWhiteSpace(step.Argument) && File.Exists(step.Argument))
                        {
                            var pos = PdfSealAndStampService.ParsePosition(step.Argument2);
                            var total = PdfRenderService.GetPageCount(current, activePassword);
                            var pages = PdfSealAndStampService.ResolvePageSelector(string.IsNullOrWhiteSpace(step.Argument3) ? "last" : step.Argument3, total);
                            PdfSealAndStampService.ApplyStamp(current, next, [new StampPlacement(step.Argument, pos)], pages, activePassword);
                            current = next;
                        }
                        else
                        {
                            warnings.Add($"签章文件不存在：{step.Argument}");
                        }
                        break;

                    case BatchStepKind.Merge:
                        if (!string.IsNullOrWhiteSpace(step.Argument) && File.Exists(step.Argument))
                        {
                            PdfDocumentOperations.Merge([current, step.Argument], next, activePassword);
                            current = next;
                        }
                        else
                        {
                            warnings.Add($"合并附加文件不存在：{step.Argument}");
                        }
                        break;

                    case BatchStepKind.Split:
                    {
                        var splitDir = Path.Combine(outputDirectory, $"{proposedBase}-拆分");
                        PdfDocumentOperations.Split(current, new SplitOptions(SplitMode.EachPage, splitDir), activePassword);
                        break;
                    }

                    case BatchStepKind.ExportImages:
                    {
                        var imgDir = Path.Combine(outputDirectory, $"{proposedBase}-图片");
                        PdfRenderService.ExportImages(current, new ExportImageOptions(imgDir), activePassword);
                        break;
                    }

                    case BatchStepKind.ExportWordEditable:
                    {
                        var rtfOut = Path.Combine(outputDirectory, $"{proposedBase}.rtf");
                        PdfExtrasService.ExportWord(current, rtfOut, WordExportStrategy.Editable, activePassword);
                        break;
                    }

                    case BatchStepKind.Copy:
                        if (!string.IsNullOrWhiteSpace(step.Argument))
                        {
                            Directory.CreateDirectory(step.Argument);
                            File.Copy(current, Path.Combine(step.Argument, proposedBase + ".pdf"), overwrite: true);
                        }
                        break;

                    case BatchStepKind.Move:
                        if (!string.IsNullOrWhiteSpace(step.Argument))
                        {
                            Directory.CreateDirectory(step.Argument);
                            var moved = Path.Combine(step.Argument, proposedBase + ".pdf");
                            File.Copy(current, moved, overwrite: true);
                            return (moved, warnings);
                        }
                        break;
                }
            }

            // 全部成功后再原子替换目标文件（.overwrite 失败绝不会删掉输入源文件）
            var dest = allocateDest(inputPath, proposedBase);
            var tmpDest = dest + $".tmp-{Guid.NewGuid():N}";
            File.Copy(current, tmpDest, overwrite: true);
            File.Move(tmpDest, dest, overwrite: true);
            return (dest, warnings);
        }
        finally
        {
            try { Directory.Delete(workDir, recursive: true); } catch { }
        }
    }

    public static void SaveReport(BatchWorkflowRunResult result, string reportPath)
    {
        if (reportPath.EndsWith(".json", StringComparison.OrdinalIgnoreCase))
        {
            File.WriteAllText(reportPath, JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }), Encoding.UTF8);
        }
        else
        {
            var sb = new StringBuilder();
            sb.AppendLine("输入文件,输出文件,状态,耗时(s),说明");
            foreach (var it in result.Items)
            {
                var st = it.DryRun ? "试运行" : (it.Success ? "成功" : "失败");
                sb.AppendLine($"\"{it.InputPath}\",\"{it.OutputPath ?? ""}\",\"{st}\",{it.ElapsedSeconds:F2},\"{it.Message.Replace("\"", "\"\"")}\"");
            }
            File.WriteAllText(reportPath, sb.ToString(), new UTF8Encoding(true));
        }
    }
}
