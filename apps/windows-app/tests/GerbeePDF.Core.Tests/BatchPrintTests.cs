// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// #31 批量打印：收集（递归/过滤/自然排序/去重）、页数统计（5 页 PDF + JPG + PNG = 7 页）、
/// 排序变更、按文件密码合并（不同加密 PDF）、合并顺序、临时文件命名与清理、异常文件。
/// </summary>
public sealed class BatchPrintTests : IDisposable
{
    private readonly string _workDir;

    public BatchPrintTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"gerbee-batchprint-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    private string CreateSampleTextPdf(string name, int pages, string prefix = "Gerbee batch page")
    {
        var md = Path.Combine(_workDir, name + ".md");
        var lines = new List<string>();
        for (var i = 1; i <= pages; i++)
        {
            lines.Add($"# {prefix} {i}");
            lines.Add("");
            lines.Add($"这是第 {i} 页正文内容，包含标记 BatchToken{i} 与中文测试段落。");
            lines.Add("");
            for (var k = 0; k < 20; k++)
            {
                lines.Add($"P{i}R{k + 1} 第{i}页 行{k + 1}：GerbeePDF 批量打印。");
            }
        }
        File.WriteAllText(md, string.Join("\n", lines));
        var pdf = Path.Combine(_workDir, name + ".pdf");
        PdfExtrasService.ImportToPdf(md, pdf, new ImportDocumentOptions(FontSize: 13));
        return pdf;
    }

    private (string Jpg, string Png) CreateTestImages()
    {
        var srcPdf = Path.Combine(_workDir, "img-src.pdf");
        PdfEngineFacade.CreateBlankPdf(srcPdf, 1, "Image Source");
        var outDir = Path.Combine(_workDir, "imgs");
        var jpg = PdfRenderService.ExportImages(
            srcPdf,
            new ExportImageOptions(outDir, Dpi: 72, Format: ExportImageFormat.Jpeg, FileNamePrefix: "photo")).Single();
        var png = PdfRenderService.ExportImages(
            srcPdf,
            new ExportImageOptions(outDir, Dpi: 72, Format: ExportImageFormat.Png, FileNamePrefix: "scan")).Single();
        return (jpg.FilePath, png.FilePath);
    }

    // MARK: 7 页示例

    [Fact]
    public void FivePagePdfPlusJpgPlusPng_EqualsSevenPages()
    {
        var pdf = CreateSampleTextPdf("five", 5);
        var (jpg, png) = CreateTestImages();

        var plan = BatchPrintPlan.Inspect([pdf, jpg, png]);
        Assert.Equal(3, plan.Sources.Count);
        Assert.Equal([5, 1, 1], plan.Sources.Select(s => s.PageCount).ToArray());
        Assert.All(plan.Sources, s => Assert.True(s.IsValid));
        Assert.Equal(7, plan.TotalPages);
        Assert.Equal(3, plan.ValidFileCount);
        Assert.True(plan.CanPrint);
        Assert.Equal("3 个文件 · 共 7 页", plan.SummaryText);
        Assert.Equal("批量打印：five.pdf 等 3 个文件（共 7 页）", plan.JobTitle);

        var inputs = plan.MakeMergeInputs();
        Assert.Equal([pdf, jpg, png], inputs.Select(i => i.InputPath).ToArray());
    }

    // MARK: 递归文件夹 / 过滤 / 自然排序 / 去重

    [Fact]
    public void Collect_RecursiveFolder_FiltersNaturalSortsAndDedupes()
    {
        var folder = Path.Combine(_workDir, "Batch");
        var sub = Path.Combine(folder, "子目录");
        Directory.CreateDirectory(sub);

        var a2 = Path.Combine(folder, "a2.pdf");
        var a10 = Path.Combine(folder, "a10.pdf");
        var img = Path.Combine(folder, "b1.png");
        var txt = Path.Combine(folder, "notes.txt");
        var hidden = Path.Combine(folder, ".secret.pdf");
        var subPdf = Path.Combine(sub, "c3.pdf");
        var subJpg = Path.Combine(sub, "c10.jpg");

        PdfEngineFacade.CreateBlankPdf(a2, 1);
        PdfEngineFacade.CreateBlankPdf(a10, 1);
        var (jpg, png) = CreateTestImages();
        File.Copy(png, img);
        File.Copy(jpg, subJpg);
        File.WriteAllText(txt, "hello");
        PdfEngineFacade.CreateBlankPdf(hidden, 1);
        PdfEngineFacade.CreateBlankPdf(subPdf, 1);

        var (files, skipped) = BatchPrintPlan.Collect([folder]);
        // 自然排序：a2 在 a10 前；子目录 c3 在 c10 前；隐藏文件与 txt 不收
        Assert.Equal(new[] { "a2.pdf", "a10.pdf", "b1.png", "c3.pdf", "c10.jpg" }, files.Select(f => Path.GetFileName(f)!).ToArray());
        Assert.Contains("notes.txt", skipped);
        Assert.DoesNotContain(files, f => Path.GetFileName(f) == ".secret.pdf");

        // 去重：重复传入同一文件/文件夹/大小写变体只保留一次
        var (deduped, _) = BatchPrintPlan.Collect([a10, folder, a10.ToUpperInvariant()]);
        Assert.Single(deduped, f => Path.GetFileName(f).Equals("a10.pdf", StringComparison.OrdinalIgnoreCase));
        Assert.Equal(5, deduped.Count);

        // recursive=false 不进入子目录
        var (flat, _) = BatchPrintPlan.Collect([folder], recursive: false);
        Assert.Equal(new[] { "a2.pdf", "a10.pdf", "b1.png" }, flat.Select(f => Path.GetFileName(f)!).ToArray());
    }

    [Fact]
    public void Collect_PreservesDirectFileOrder_AndDropsMissing()
    {
        var first = Path.Combine(_workDir, "z.pdf");
        var second = Path.Combine(_workDir, "a.pdf");
        var missing = Path.Combine(_workDir, "missing.pdf");
        PdfEngineFacade.CreateBlankPdf(first, 2);
        PdfEngineFacade.CreateBlankPdf(second, 1);

        var (files, skipped) = BatchPrintPlan.Collect([first, missing, second]);
        Assert.Equal(new[] { "z.pdf", "a.pdf" }, files.Select(f => Path.GetFileName(f)!).ToArray());
        Assert.Contains("missing.pdf", skipped);
    }

    // MARK: 排序 / 删除 / 合计

    [Fact]
    public void ReorderAndRemove_UpdatesInputsAndTotals()
    {
        var pdf = CreateSampleTextPdf("five", 5);
        var (jpg, png) = CreateTestImages();
        var sources = BatchPrintPlan.Inspect([pdf, jpg, png]).Sources.ToList();

        Assert.True(BatchPrintPlan.MoveUp(sources, 2));
        var pngName = Path.GetFileName(png);
        var jpgName = Path.GetFileName(jpg);
        Assert.Equal(new[] { "five.pdf", pngName, jpgName }, sources.Select(s => s.DisplayName).ToArray());
        var plan = new BatchPrintPlan(sources);
        Assert.Equal(7, plan.TotalPages);
        Assert.Equal(pngName, Path.GetFileName(plan.MakeMergeInputs()[1].InputPath));
        Assert.Equal(jpgName, Path.GetFileName(plan.MakeMergeInputs()[2].InputPath));

        Assert.True(BatchPrintPlan.MoveDown(sources, 0));
        Assert.Equal(new[] { pngName, "five.pdf", jpgName }, sources.Select(s => s.DisplayName).ToArray());
        Assert.False(BatchPrintPlan.MoveUp(sources, 0));
        Assert.False(BatchPrintPlan.MoveDown(sources, 2));

        // 删除中间的 5 页 PDF → 2 个文件 2 页
        sources.RemoveAt(1);
        var reduced = new BatchPrintPlan(sources);
        Assert.Equal(2, reduced.ValidFileCount);
        Assert.Equal(2, reduced.TotalPages);
        Assert.Equal("2 个文件 · 共 2 页", reduced.SummaryText);

        var empty = new BatchPrintPlan();
        Assert.False(empty.CanPrint);
        Assert.Equal("尚未添加可打印的文件", empty.SummaryText);
    }

    // MARK: 合并顺序与临时文件

    [Fact]
    public void MergeToTemporaryPdf_KeepsOrderAndCleansUp()
    {
        var pdf = CreateSampleTextPdf("five", 5);
        var (jpg, png) = CreateTestImages();
        var plan = BatchPrintPlan.Inspect([pdf, jpg, png]);

        var tmp = BatchPrintPlan.MergeToTemporaryPdf(plan);
        try
        {
            Assert.True(File.Exists(tmp));
            Assert.StartsWith("gerbee-batchprint-", Path.GetFileName(tmp));
            Assert.Equal(".pdf", Path.GetExtension(tmp));
            Assert.Equal(Path.GetTempPath().TrimEnd(Path.DirectorySeparatorChar), Path.GetDirectoryName(tmp)!.TrimEnd(Path.DirectorySeparatorChar));
            Assert.Equal(7, PdfRenderService.GetPageCount(tmp));

            // 顺序：前 5 页为 PDF（每页正文含 "GerbeePDF 批量打印测试文本" 的页标记 BatchToken{页号} 可能被文本提取的阅读顺序影响，
            // 改用每页唯一的第几页标记 + 图片页无文本标记校验），第 6/7 页为图片（无文本）
            var texts = PdfRenderService.ExtractText(tmp);
            Assert.Equal(7, texts.Count);
            var hasCjk = WindowsCjkFontResolver.HasCjkFontInstalled();
            var pageTextCount = 0;
            for (var i = 0; i < 5; i++)
            {
                Assert.Contains("GerbeePDF", texts[i].Text, StringComparison.Ordinal);
                Assert.Contains($"P{i + 1}R", texts[i].Text, StringComparison.Ordinal);
                if (hasCjk)
                {
                    Assert.Contains($"第{i + 1}页", texts[i].Text, StringComparison.Ordinal);
                    Assert.Contains("批量打印", texts[i].Text, StringComparison.Ordinal);
                }
                pageTextCount++;
            }
            Assert.Equal(5, pageTextCount);
            Assert.True(string.IsNullOrWhiteSpace(texts[5].Text));
            Assert.True(string.IsNullOrWhiteSpace(texts[6].Text));
        }
        finally
        {
            BatchPrintPlan.TryDeleteTemporaryFile(tmp);
        }
        Assert.False(File.Exists(tmp));
    }

    [Fact]
    public void CleanupStaleTemporaryFiles_OnlyRemovesOldBatchPrintFiles()
    {
        var dir = Path.Combine(_workDir, "temp-clean");
        Directory.CreateDirectory(dir);
        var stale = Path.Combine(dir, BatchPrintPlan.TemporaryFilePrefix + "old.pdf");
        var fresh = Path.Combine(dir, BatchPrintPlan.TemporaryFilePrefix + "new.pdf");
        var other = Path.Combine(dir, "gerbee-nup-print-old.pdf");
        foreach (var f in new[] { stale, fresh, other }) File.WriteAllText(f, "x");
        File.SetLastWriteTimeUtc(stale, DateTime.UtcNow.AddHours(-30));
        File.SetLastWriteTimeUtc(other, DateTime.UtcNow.AddHours(-30));

        var removed = BatchPrintPlan.CleanupStaleTemporaryFiles(TimeSpan.FromHours(24), dir);
        Assert.Equal(1, removed);
        Assert.False(File.Exists(stale));
        Assert.True(File.Exists(fresh));
        Assert.True(File.Exists(other));
    }

    [Fact]
    public void MergeToTemporaryPdf_RejectsEmptyPlan()
    {
        Assert.Throws<PdfEngineException>(() => BatchPrintPlan.MergeToTemporaryPdf(new BatchPrintPlan()));
    }

    // MARK: 按文件密码重载 / 加密与损坏文件

    [Fact]
    public void MergeWithPerFilePasswords_SupportsMixedEncryptedAndPlain()
    {
        var plain1 = CreateSampleTextPdf("plain1", 2, "PlainOne");
        var plain2 = CreateSampleTextPdf("plain2", 1, "PlainTwo");
        var encPdf = Path.Combine(_workDir, "locked.pdf");
        PdfEnhancementService.Encrypt(plain2, "pw-a", "owner-a", encPdf);
        var encPdf2 = Path.Combine(_workDir, "locked2.pdf");
        PdfEnhancementService.Encrypt(plain1, "pw-b", "owner-b", encPdf2);

        // 不提供密码：Inspector 标错且 needsPassword，不参与合计
        var noPw = BatchPrintPlan.InspectSource(encPdf);
        Assert.False(noPw.IsValid);
        Assert.True(noPw.NeedsPassword);
        Assert.Contains("密码", noPw.ErrorMessage!);

        // 错误密码同样标错
        var wrongPw = BatchPrintPlan.InspectSource(encPdf, "nope");
        Assert.False(wrongPw.IsValid);
        Assert.True(wrongPw.NeedsPassword);

        // 正确密码可读
        var goodA = BatchPrintPlan.InspectSource(encPdf, "pw-a");
        Assert.True(goodA.IsValid);
        Assert.Equal(1, goodA.PageCount);

        // 合法来源 + 两个不同密码的加密文件 + 未加密文件，按计划顺序合并
        var plan = BatchPrintPlan.Inspect([plain2, encPdf, encPdf2], p =>
            p == encPdf ? "pw-a" : p == encPdf2 ? "pw-b" : null);
        Assert.Equal(3, plan.ValidFileCount);
        Assert.Equal(4, plan.TotalPages);

        var inputs = plan.MakeMergeInputs();
        Assert.Null(inputs[0].Password);
        Assert.Equal("pw-a", inputs[1].Password);
        Assert.Equal("pw-b", inputs[2].Password);

        var tmp = BatchPrintPlan.MergeToTemporaryPdf(plan);
        try
        {
            Assert.Equal(4, PdfRenderService.GetPageCount(tmp));
            var texts = PdfRenderService.ExtractText(tmp);
            // 顺序：plain2(1 页) → encPdf(1 页) → encPdf2(2 页)；兼容英文 CI 无中文字体环境
            Assert.Contains("P1R", texts[0].Text);
            Assert.Contains("P1R", texts[1].Text);
            Assert.Contains("P1R", texts[2].Text);
            Assert.Contains("P2R", texts[3].Text);
            if (WindowsCjkFontResolver.HasCjkFontInstalled())
            {
                Assert.Contains("第1页", texts[0].Text);
                Assert.Contains("第2页", texts[3].Text);
            }
        }
        finally
        {
            BatchPrintPlan.TryDeleteTemporaryFile(tmp);
        }

        // 新重载遇到缺失密码应抛出 PdfPasswordRequiredException（保持旧行为）
        Assert.Throws<PdfPasswordRequiredException>(() =>
            PdfDocumentOperations.Merge([(encPdf, (string?)null)], Path.Combine(_workDir, "should-fail.pdf")));

        // 旧 Merge 签名行为不变（单一密码）
        var oldOut = Path.Combine(_workDir, "old-merge.pdf");
        PdfDocumentOperations.Merge([plain2, plain1], oldOut);
        Assert.Equal(3, PdfRenderService.GetPageCount(oldOut));
    }

    [Fact]
    public void Inspect_MarksCorruptAndUnsupportedFiles()
    {
        var broken = Path.Combine(_workDir, "broken.pdf");
        File.WriteAllText(broken, "not a real pdf");
        var brokenSource = BatchPrintPlan.InspectSource(broken);
        Assert.False(brokenSource.IsValid);
        Assert.False(brokenSource.NeedsPassword);
        Assert.NotNull(brokenSource.ErrorMessage);

        var txt = Path.Combine(_workDir, "readme.txt");
        File.WriteAllText(txt, "text");
        var (files, skipped) = BatchPrintPlan.Collect([txt]);
        Assert.Empty(files);
        Assert.Contains("readme.txt", skipped);
        var unsupported = BatchPrintPlan.InspectSource(txt);
        Assert.False(unsupported.IsValid);
        Assert.NotNull(unsupported.ErrorMessage);

        var badImage = Path.Combine(_workDir, "broken.png");
        File.WriteAllBytes(badImage, [0x89, 0x50, 0x4E, 0x47]);
        var badImageSource = BatchPrintPlan.InspectSource(badImage);
        Assert.False(badImageSource.IsValid);
        Assert.True(badImageSource.IsImage);
        Assert.NotNull(badImageSource.ErrorMessage);

        // 空计划 / 全失败计划不可打印
        Assert.False(new BatchPrintPlan([brokenSource, unsupported]).CanPrint);
        Assert.False(BatchPrintPlan.Inspect([]).CanPrint);
    }
}
