// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// v1.0 路线图全 23 项新功能 Windows 端端到端回归测试（含 CLI 子命令开关隔离、4-up 小册子、出血、转曲、骑缝章、批量盖章、发票、AI、工作流原子覆盖等）。
/// </summary>
public sealed class V1RoadmapParityTests : IDisposable
{
    private readonly string _dir;

    public V1RoadmapParityTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), $"gerbee-v1win-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    private string MakeSamplePdf(string name, int pages = 4, string text = "Invoice Number INV-2026-001 Date 2026-12-27 Total 123.45")
    {
        var md = Path.Combine(_dir, name + ".md");
        var lines = new List<string>();
        for (var i = 1; i <= pages; i++)
        {
            lines.Add($"# 第 {i} 章 标题");
            lines.Add("");
            lines.Add($"PAGE-{i} {text}");
            lines.Add("");
            for (var k = 0; k < 34; k++)
                lines.Add($"第 {i} 页填充行 {k + 1}：用于验证分页与跨页处理逻辑。");
        }
        File.WriteAllText(md, string.Join("\n", lines));
        var pdf = Path.Combine(_dir, name + ".pdf");
        PdfExtrasService.ImportToPdf(md, pdf, new ImportDocumentOptions(FontSize: 14));
        return pdf;
    }

    private string MakeSealPng(string name = "seal.png")
    {
        var p = Path.Combine(_dir, name);
        var w = 120; var h = 120;
        var pixels = new byte[w * h * 4];
        for (var y = 0; y < h; y++)
            for (var x = 0; x < w; x++)
            {
                var idx = (y * w + x) * 4;
                pixels[idx] = 20; pixels[idx + 1] = 20; pixels[idx + 2] = 220; pixels[idx + 3] = 200;
            }
        var bmp = BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgra32, null, pixels, w * 4);
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(bmp));
        using var fs = File.Create(p);
        enc.Save(fs);
        return p;
    }

    [Fact]
    public void CliArgumentParser_IsolatesPerCommandSwitches()
    {
        var ask = CliArgumentParser.Parse("ask", ["doc.pdf", "--json", "--question", "hello"]);
        Assert.Contains("json", ask.Switches);
        Assert.Equal("hello", ask.Flags["question"]);

        var cmp = CliArgumentParser.Parse("compare", ["a.pdf", "b.pdf", "--mode", "both", "--json", "cmp.json"]);
        Assert.Equal("cmp.json", cmp.Flags["json"]);
        Assert.DoesNotContain("json", cmp.Switches);

        var inv = CliArgumentParser.Parse("invoice-pack", ["a.pdf", "--out", "p.pdf", "--json", "info.json"]);
        Assert.Equal("info.json", inv.Flags["json"]);
        Assert.Equal("p.pdf", inv.Flags["out"]);

        var nup = CliArgumentParser.Parse("nup", ["in.pdf", "--marks", "--out", "out.pdf"]);
        Assert.Contains("marks", nup.Switches);
        Assert.Equal("out.pdf", nup.Flags["out"]);

        var booklet = CliArgumentParser.Parse("booklet", ["in.pdf", "--marks", "--out", "out.pdf"]);
        Assert.Contains("marks", booklet.Switches);
        Assert.Equal("out.pdf", booklet.Flags["out"]);

        var bleed = CliArgumentParser.Parse("bleed", ["in.pdf", "--marks", "crop,fold", "--out", "out.pdf"]);
        Assert.Equal("crop,fold", bleed.Flags["marks"]);
        Assert.DoesNotContain("marks", bleed.Switches);
    }

    [Fact]
    public void Booklet4Up_EightPagesOutputsTwoSheetsAllPages()
    {
        var slots = PdfLayoutService.BookletSheetSlots(8, 4);
        Assert.Equal(2, slots.Count);
        var flat = slots.SelectMany(s => s).Where(x => x.HasValue).Select(x => x!.Value).OrderBy(x => x).ToList();
        Assert.Equal(Enumerable.Range(0, 8).ToList(), flat);

        var src = Path.Combine(_dir, "eight.pdf");
        PdfEngineFacade.CreateBlankPdf(src, 8, "Booklet8");
        var outPdf = Path.Combine(_dir, "book4.pdf");
        var padded = PdfLayoutService.MakeBooklet(src, new BookletOptions(PerSheet: 4, DrawFoldLine: true, DrawCropMarks: true), outPdf);
        Assert.Equal(8, padded);
        Assert.Equal(2, PdfRenderService.GetPageCount(outPdf));
    }

    [Fact]
    public void Bleed_CropBoxPreservesBookmarks_Interleave_AndPrintPrep()
    {
        var src = Path.Combine(_dir, "base.pdf");
        PdfEngineFacade.CreateBlankPdf(src, 4, "Base");
        var bm = Path.Combine(_dir, "bm.pdf");
        PdfBookmarkService.WriteLossless([new BookmarkItem { Title = "Ch1", PageIndex = 0 }], src, bm);
        Assert.Single(PdfEnhancementService.ReadBookmarks(bm));

        var cropped = Path.Combine(_dir, "crop-box.pdf");
        PdfLayoutService.Crop(bm, new CropOptions(new PdfRectPt(10, 10, 300, 400), Mode: CropMode.Box), cropped);
        Assert.Single(PdfEnhancementService.ReadBookmarks(cropped));

        var bleedOut = Path.Combine(_dir, "bleed.pdf");
        var br = PdfMarkDrawer.ApplyBleed(src, bleedOut, new BleedOptions(Marks: PrepressMarkFlags.Crop | PrepressMarkFlags.Fold | PrepressMarkFlags.Register));
        Assert.True(br.MediaWidthPt > br.BleedWidthPt && br.BleedWidthPt > br.TrimWidthPt);

        var ilOut = Path.Combine(_dir, "interleave.pdf");
        var ir = PdfInterleaveService.InterleaveSingle(src, ilOut, new InterleaveOptions(FlipBack180: true));
        Assert.Equal(4, ir.TotalPages);

        var printOut = Path.Combine(_dir, "print.pdf");
        PdfPrintPreparation.PrepareToPdf(src, printOut, new PrintConfiguration(PageRangeSpec: "1-2", Copies: 2));
        Assert.Equal(4, PdfRenderService.GetPageCount(printOut));
    }

    [Fact]
    public void SizeTargetSolver_Outline_StraddleSeal_BatchStamp_InvoicePack()
    {
        var src = MakeSamplePdf("rich", 2);
        var solved = Path.Combine(_dir, "solved.pdf");
        var sr = PdfSizeTargetSolver.Solve(src, solved, new SizeTargetOptions(TargetBytes: 50 * 1024));
        Assert.True(File.Exists(solved));
        Assert.True(sr.FinalBytes > 0);

        var outlined = Path.Combine(_dir, "outlined.pdf");
        var or = PdfOutlineService.Outline(src, outlined, new OutlineOptions(MissingFontPolicy: OutlineMissingFontPolicy.Approx, VerifyPixels: false));
        Assert.Equal(PdfRenderService.GetPageCount(src), or.PageCount);

        var seal = MakeSealPng();
        var srcPages = PdfRenderService.GetPageCount(src);
        Assert.True(srcPages >= 2);
        var straddleOut = Path.Combine(_dir, "straddle.pdf");
        Assert.Equal(srcPages, PdfSealAndStampService.ApplyStraddleSeal(src, straddleOut, new StraddleSealOptions(seal)));

        var stampedDir = Path.Combine(_dir, "stamped");
        var stampRes = PdfSealAndStampService.ApplyBatch([src], stampedDir, [new StampPlacement(seal)], "last");
        Assert.Single(stampRes);
        Assert.Null(stampRes[0].Error);

        var packedOut = Path.Combine(_dir, "packed.pdf");
        var invRes = PdfInvoiceService.Pack([src], packedOut, new InvoicePackOptions(PerSheet: 4, TrimWhitespace: true));
        Assert.Equal(1, invRes.InvoiceCount);
        Assert.True(invRes.TotalAmount > 100);
    }

    [Fact]
    public void Markdown_Tables_Diagnostics_AI_Rename_Appearance_AndBatchWorkflow()
    {
        var src = MakeSamplePdf("inv", 2);
        var mdRes = PdfMarkdownWriter.Export(src, new MarkdownExportOptions());
        Assert.Contains("<!-- page 1 -->", mdRes.Markdown);

        var diag = PdfDiagnosticsService.Diagnose(src);
        Assert.True(diag.ObjectCount > 0);
        Assert.Contains("页数", diag.ToText());

        var kvs = PdfTabularExportService.ExtractKeyValues(src, "invoice");
        Assert.Contains(kvs, k => k.Key == "发票号码");

        var pages = PdfRenderService.ExtractText(src);
        var ans = PdfAIAssistantService.AnswerLocal(pages, "INV-2026-001");
        Assert.True(ans.Grounded);
        Assert.NotEmpty(ans.Citations);
        var refuse = PdfAIAssistantService.AnswerLocal(pages, "量子纠缠超导公式xyz999");
        Assert.False(refuse.Grounded);

        var copySrc = Path.Combine(_dir, "orig-inv.pdf");
        File.Copy(src, copySrc);
        var prev = PdfRenameEngine.BuildPreview([copySrc], "invoice", "{发票号码}");
        Assert.Single(prev);
        var rn = PdfRenameEngine.Apply(prev, undoLogPath: Path.Combine(_dir, "undo.json"));
        Assert.Equal(1, rn.RenamedCount);
        Assert.Equal(1, PdfRenameEngine.Undo(Path.Combine(_dir, "undo.json")));

        var listRows = PdfRenameFromListService.ParseCsvOrTsv("编号,客户\n001,Gerbee").Rows;
        var lPrev = PdfRenameFromListService.BuildPreviewFromList(listRows, [copySrc], "order", null, null, "invoice", "{序号:3}_{客户}");
        Assert.Equal("001_Gerbee.pdf", lPrev[0].ProposedName);

        var rendered = PdfRenderService.RenderPageToBgra(File.ReadAllBytes(src), 0, 72);
        var invBmp = PdfAppearanceService.ApplyDisplayFilter(rendered, PdfDisplayFilterMode.Inverted);
        Assert.Equal((byte)(255 - rendered.BgraPixels[0]), invBmp.BgraPixels[0]);

        // 工作流：encrypt -> decrypt -> watermark + overwrite 保护源文件
        var wfOutDir = Path.Combine(_dir, "wf-out");
        var steps = PdfWorkflowBatchService.ParseCliSteps("encrypt:pw123;decrypt;watermark:OK");
        var wf = PdfWorkflowBatchService.RunBatch([src], steps, wfOutDir, BatchOutputNaming.WithSuffix);
        Assert.Equal(1, wf.SucceededCount);
        Assert.False(PdfRenderService.CheckEncryptionStatus(wf.Items[0].OutputPath!).NeedsPassword);
    }
}
