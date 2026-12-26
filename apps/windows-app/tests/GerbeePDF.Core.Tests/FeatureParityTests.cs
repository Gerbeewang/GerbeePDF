// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using GerbeePDF.Ocr;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// 全量功能回归测试：逐项覆盖 macOS v0.3.5 对齐的所有 12 类能力。
/// </summary>
public sealed class FeatureParityTests : IDisposable
{
    private readonly string _workDir;

    public FeatureParityTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"gerbee-parity-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    private string CreateSampleTextPdf(string name, int pages = 3, string prefix = "GerbeePDF 测试页面")
    {
        var md = Path.Combine(_workDir, name + ".md");
        var lines = new List<string>();
        for (var i = 1; i <= pages; i++)
        {
            lines.Add($"# {prefix} 第 {i} 页");
            lines.Add("");
            lines.Add($"这是第 {i} 页正文内容，包含关键词 AlphaToken{i} 和 中文测试段落。");
            lines.Add("");
            for (var k = 0; k < 28; k++)
            {
                lines.Add($"第 {i} 页 填充行 {k + 1}：GerbeePDF 本地离线处理引擎回归验证文本。");
            }
        }
        File.WriteAllText(md, string.Join("\n", lines));
        var pdf = Path.Combine(_workDir, name + ".pdf");
        PdfExtrasService.ImportToPdf(md, pdf, new ImportDocumentOptions(FontSize: 13));
        return pdf;
    }

    [Fact]
    public void PageDimensionInfo_DetectsA4PortraitAndLandscape()
    {
        var portrait = PageDimensionInfo.FromPageBox(595.28, 841.89, 0);
        Assert.Equal("A4", portrait.PaperLabel);
        Assert.Equal("纵向", portrait.OrientationLabel);
        Assert.Equal("A4 纵向", portrait.BadgeText);
        Assert.Contains("210.0", portrait.MmText);

        var rotated = PageDimensionInfo.FromPageBox(595.28, 841.89, 90);
        Assert.Equal("A4", rotated.PaperLabel);
        Assert.Equal("横向", rotated.OrientationLabel);
        Assert.Equal("A4 横向", rotated.BadgeText);
    }

    [Fact]
    public void PageRangeParser_ParsesRangesAndRejectsInvalid()
    {
        var idx = PageRangeParser.ParseIndices("1-3, 5");
        Assert.Equal([0, 1, 2, 4], idx);

        var groups = PageRangeParser.ParseRangeGroups("1-2,4", 5);
        Assert.Equal(2, groups.Count);
        Assert.Equal([0, 1], groups[0]);
        Assert.Equal([3], groups[1]);

        Assert.Throws<PdfEngineException>(() => PageRangeParser.ParseRangeGroups("5-3", 5));
        Assert.Throws<PdfEngineException>(() => PageRangeParser.ParseRangeGroups("1-9", 5));
    }

    [Fact]
    public void ImportMarkdown_ExtractText_AndSearch_WorkEndToEnd()
    {
        var pdf = CreateSampleTextPdf("sample", 2);
        var summary = PdfRenderService.GetDocumentSummary(pdf);
        Assert.True(summary.PageCount >= 2);
        Assert.NotNull(summary.FirstPageDimensions);
        Assert.Equal("A4", summary.FirstPageDimensions!.PaperLabel);

        var texts = PdfRenderService.ExtractText(pdf);
        Assert.Contains(texts, t => t.Text.Contains("AlphaToken1", StringComparison.Ordinal));

        var hits = PdfRenderService.SearchText(pdf, "AlphaToken1");
        Assert.NotEmpty(hits);
        Assert.NotEmpty(hits[0].Snippet);
    }

    [Fact]
    public void PageOrganization_SplitDeleteRotateExtractReorder_AllWork()
    {
        var src = Path.Combine(_workDir, "org-src.pdf");
        PdfEngineFacade.CreateBlankPdf(src, 4, "OrgTest");

        // Split with subfolder
        var splitRoot = Path.Combine(_workDir, "split-out");
        var splitFiles = PdfDocumentOperations.Split(src, new SplitOptions(
            SplitMode.EveryN, splitRoot, EveryN: 2, CreateSubfolder: true, SubfolderName: "拆分子目录"));
        Assert.Equal(2, splitFiles.Count);
        Assert.Contains("拆分子目录", splitFiles[0]);
        Assert.Equal(2, PdfRenderService.GetPageCount(splitFiles[0]));

        // Delete
        var delOut = Path.Combine(_workDir, "deleted.pdf");
        PdfDocumentOperations.DeletePages(src, [1, 3], delOut);
        Assert.Equal(2, PdfRenderService.GetPageCount(delOut));

        // Rotate
        var rotOut = Path.Combine(_workDir, "rotated.pdf");
        PdfDocumentOperations.RotatePages(src, [0], 90, rotOut);
        var dim0 = PdfRenderService.GetPageDimensions(rotOut, 0);
        Assert.Equal("横向", dim0.OrientationLabel);

        // Extract & Reorder
        var extOut = Path.Combine(_workDir, "extracted.pdf");
        PdfDocumentOperations.ExtractPages(src, [0, 2], extOut);
        Assert.Equal(2, PdfRenderService.GetPageCount(extOut));

        var reordOut = Path.Combine(_workDir, "reordered.pdf");
        PdfDocumentOperations.ReorderPages(src, [3, 2, 1, 0], reordOut);
        Assert.Equal(4, PdfRenderService.GetPageCount(reordOut));
    }

    [Fact]
    public void ExportImages_MergeWithImage_AndExtractEmbeddedImages_Work()
    {
        var pdf = CreateSampleTextPdf("img-src", 1);
        var imgDir = Path.Combine(_workDir, "exported-imgs");
        var exported = PdfRenderService.ExportImages(pdf, new ExportImageOptions(imgDir, Dpi: 100, Format: ExportImageFormat.Png, PageIndices: [0]));
        Assert.Single(exported);
        Assert.True(File.Exists(exported[0].FilePath));
        Assert.True(exported[0].PixelWidth > 100);

        // Mix PDF + PNG in Merge
        var merged = Path.Combine(_workDir, "merged-mixed.pdf");
        PdfDocumentOperations.Merge([pdf, exported[0].FilePath], merged);
        Assert.Equal(PdfRenderService.GetPageCount(pdf) + 1, PdfRenderService.GetPageCount(merged));

        // Extract embedded images back out
        var extractDir = Path.Combine(_workDir, "embedded-imgs");
        var embedded = PdfExtrasService.ExtractEmbeddedImages(merged, extractDir, new ExtractEmbeddedImagesOptions(ExportImageFormat.Png, MinPixelSize: 16));
        Assert.NotEmpty(embedded);
    }

    [Fact]
    public void Compression_NoBloatProtection_AndRasterKeepTextLayer_Work()
    {
        var pdf = CreateSampleTextPdf("comp-src", 1);
        var compOut = Path.Combine(_workDir, "compressed.pdf");
        var res = PdfDocumentOperations.Compress(new CompressionRequest(pdf, compOut, CompressionPreset.Balanced, KeepTextLayer: true));
        Assert.True(File.Exists(compOut));
        Assert.True(res.CompressedBytes <= res.OriginalBytes);

        // Direct rasterize with invisible text layer keeps text searchable
        var rasterOut = Path.Combine(_workDir, "raster-searchable.pdf");
        PdfDocumentOperations.RasterizeCompress(File.ReadAllBytes(pdf), 96, 0.65, rasterOut, keepTextLayer: true, password: null);
        var hits = PdfRenderService.SearchText(rasterOut, "AlphaToken1");
        Assert.NotEmpty(hits);
    }

    [Fact]
    public void Enhancements_WatermarkHeaderFooterBookmarksAnnotationMetadataEncryptDecryptRedact_Work()
    {
        var pdf = CreateSampleTextPdf("enh-src", 2);

        // Watermark
        var wm = Path.Combine(_workDir, "wm.pdf");
        PdfEnhancementService.AddWatermark(pdf, new WatermarkOptions("内部机密", Layout: WatermarkLayout.Tiled), null, wm);
        Assert.True(PdfRenderService.GetPageCount(wm) >= 2);

        // Header/Footer
        var hf = Path.Combine(_workDir, "hf.pdf");
        PdfEnhancementService.AddHeaderFooter(wm, new HeaderFooterOptions(HeaderCenter: "测试页眉", FooterCenter: "{page}/{pages}"), null, hf);
        Assert.True(File.Exists(hf));

        // Bookmarks
        var bm = Path.Combine(_workDir, "bm.pdf");
        PdfEnhancementService.WriteBookmarks([new BookmarkItem { Title = "第一章", PageIndex = 0 }], hf, bm);
        var readBm = PdfEnhancementService.ReadBookmarks(bm);
        Assert.Single(readBm);
        Assert.Equal("第一章", readBm[0].Title);

        // Annotation
        var ann = Path.Combine(_workDir, "ann.pdf");
        PdfEnhancementService.AddAnnotation(bm, new AnnotationSpec(AnnotationKind.StickyNote, 0, new PdfRectPt(60, 700, 26, 26), "测试便签", AnnotationColor.Yellow), ann);
        Assert.NotEmpty(PdfEnhancementService.ListAnnotations(ann, 0));

        // Metadata write + clear
        var metaPdf = Path.Combine(_workDir, "meta.pdf");
        PdfEnhancementService.WriteMetadata(new DocumentMetadata("自定义标题", "Gerbee", "主题", ["k1", "k2"]), ann, metaPdf);
        var readMeta = PdfEnhancementService.ReadMetadata(metaPdf);
        Assert.Equal("自定义标题", readMeta.Title);
        Assert.Equal("Gerbee", readMeta.Author);

        var cleanPdf = Path.Combine(_workDir, "clean.pdf");
        PdfEnhancementService.ClearMetadata(metaPdf, cleanPdf);
        var afterClean = PdfEnhancementService.ReadMetadata(cleanPdf);
        Assert.Equal("", afterClean.Title);

        // Encrypt & Decrypt
        var encPdf = Path.Combine(_workDir, "enc.pdf");
        PdfEnhancementService.Encrypt(cleanPdf, "pass123", "owner456", encPdf);
        var (isEnc, needsPw) = PdfRenderService.CheckEncryptionStatus(encPdf);
        Assert.True(isEnc);
        Assert.True(needsPw);
        Assert.Throws<PdfPasswordRequiredException>(() => PdfRenderService.GetPageCount(encPdf));
        Assert.Equal(PdfRenderService.GetPageCount(cleanPdf), PdfRenderService.GetPageCount(encPdf, "pass123"));

        var decPdf = Path.Combine(_workDir, "dec.pdf");
        PdfEnhancementService.Decrypt(encPdf, "pass123", decPdf);
        var (_, needsPwAfter) = PdfRenderService.CheckEncryptionStatus(decPdf);
        Assert.False(needsPwAfter);

        // True Redaction destroys underlying text on redacted page
        var redPdf = Path.Combine(_workDir, "redacted.pdf");
        PdfEnhancementService.Redact(pdf, new Dictionary<int, IReadOnlyList<PdfRectPt>>
        {
            [0] = [new PdfRectPt(0, 0, 600, 850)]
        }, redPdf);
        var p0Text = PdfRenderService.ExtractText(redPdf, [0])[0].Text;
        Assert.DoesNotContain("AlphaToken1", p0Text, StringComparison.Ordinal);

        // Analyze elements
        var elems = PdfEnhancementService.AnalyzeElements(pdf);
        Assert.NotEmpty(elems);
    }

    [Fact]
    public void PageLayout_CropResizeNUpBookletPosterHalve_AllWork()
    {
        var src = Path.Combine(_workDir, "layout-src.pdf");
        PdfEngineFacade.CreateBlankPdf(src, 4, "Layout");

        var crop = Path.Combine(_workDir, "crop.pdf");
        PdfLayoutService.Crop(src, new CropOptions(new PdfRectPt(20, 20, 300, 400)), crop);
        var cd = PdfRenderService.GetPageDimensions(crop, 0);
        Assert.InRange(cd.WidthPt, 298, 302);
        Assert.InRange(cd.HeightPt, 398, 402);

        var resized = Path.Combine(_workDir, "resized-letter.pdf");
        PdfLayoutService.ChangePageSize(src, new ResizeOptions(PageSizePreset.Letter, Orientation: PageOrientationOverride.Landscape), resized);
        var rd = PdfRenderService.GetPageDimensions(resized, 0);
        Assert.Equal("Letter", rd.PaperLabel);
        Assert.Equal("横向", rd.OrientationLabel);

        var nup = Path.Combine(_workDir, "nup.pdf");
        PdfLayoutService.NUp(src, new NUpOptions(2, 2, ShowPageNumbers: true), nup);
        Assert.Equal(1, PdfRenderService.GetPageCount(nup));

        var booklet = Path.Combine(_workDir, "booklet.pdf");
        var padded = PdfLayoutService.MakeBooklet(src, new BookletOptions(), booklet);
        Assert.Equal(4, padded);
        Assert.Equal(2, PdfRenderService.GetPageCount(booklet));

        var poster = Path.Combine(_workDir, "poster.pdf");
        var pr = PdfLayoutService.MakePoster(src, new PosterOptions(Scale: 2.0), poster, [0]);
        Assert.Equal(2, pr.Columns);
        Assert.Equal(2, pr.Rows);
        Assert.Equal(4, pr.PageCount);

        var halve = Path.Combine(_workDir, "halve.pdf");
        PdfLayoutService.HalvePages(src, vertical: true, halve);
        Assert.Equal(8, PdfRenderService.GetPageCount(halve));
    }

    [Fact]
    public void Extras_RepairFlattenColorCompareWordImportWorkflow_AllWork()
    {
        var pdf1 = CreateSampleTextPdf("extra1", 1, "对比文档A");
        var pdf2 = CreateSampleTextPdf("extra2", 1, "对比文档B");

        // Compare
        var cmp = PdfExtrasService.Compare(pdf1, pdf2);
        Assert.True(cmp.ChangedPages >= 1);

        var cmpSame = PdfExtrasService.Compare(pdf1, pdf1);
        Assert.Equal(cmpSame.TotalPages, cmpSame.IdenticalPages);

        // Repair
        var repaired = Path.Combine(_workDir, "repaired.pdf");
        var rr = PdfExtrasService.Repair(pdf1, repaired);
        Assert.Equal(PdfRenderService.GetPageCount(pdf1), rr.PageCount);

        // Flatten
        var flattened = Path.Combine(_workDir, "flattened.pdf");
        PdfExtrasService.Flatten(pdf1, flattened);
        Assert.Equal(PdfRenderService.GetPageCount(pdf1), PdfRenderService.GetPageCount(flattened));

        // Color grayscale + invert
        var gray = Path.Combine(_workDir, "gray.pdf");
        PdfExtrasService.ConvertColor(pdf1, new ColorConvertOptions(ColorConvertMode.Grayscale, Dpi: 72), gray);
        Assert.True(File.Exists(gray));

        // Export Word RTF
        var rtf = Path.Combine(_workDir, "out.rtf");
        PdfExtrasService.ExportWord(pdf1, rtf, WordExportStrategy.Editable);
        Assert.True(File.Exists(rtf));
        Assert.StartsWith(@"{\rtf1", File.ReadAllText(rtf));

        // Import HTML
        var html = Path.Combine(_workDir, "page.html");
        File.WriteAllText(html, "<html><body><h1>HTML 标题</h1><p>正文 Hello World</p></body></html>");
        var htmlPdf = Path.Combine(_workDir, "page.pdf");
        Assert.True(PdfExtrasService.ImportToPdf(html, htmlPdf) >= 1);

        // Batch Workflow
        var wfOut = Path.Combine(_workDir, "wf.pdf");
        var wfRes = PdfExtrasService.RunWorkflow(pdf1, wfOut,
        [
            new WorkflowStep(WorkflowStepKind.Watermark, WatermarkText: "工作流测试"),
            new WorkflowStep(WorkflowStepKind.SetMetadata, MetaTitle: "WF标题"),
            new WorkflowStep(WorkflowStepKind.Grayscale),
            new WorkflowStep(WorkflowStepKind.ExportWordEditable)
        ]);
        Assert.True(File.Exists(wfOut));
        Assert.True(wfRes.ProducedFiles.Count >= 2);
        Assert.Equal("WF标题", PdfEnhancementService.ReadMetadata(wfOut).Title);
    }

    [Fact]
    public void WindowsOcr_RecognizesRasterScanAndProducesSearchablePdf()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count == 0) return;

        // 先生成一份清晰单页文档，再栅格化为纯图片 PDF（去掉矢量文本层，模拟真实扫描件）
        var md = Path.Combine(_workDir, "ocr-raw.md");
        File.WriteAllText(md, "# GerbeePDF 2026\n\nOffline Windows OCR Verification Test");
        var vecPdf = Path.Combine(_workDir, "ocr-vec.pdf");
        Assert.Equal(1, PdfExtrasService.ImportToPdf(md, vecPdf, new ImportDocumentOptions(FontSize: 22)));

        var scanPdf = Path.Combine(_workDir, "ocr-scan.pdf");
        PdfDocumentOperations.RasterizeCompress(File.ReadAllBytes(vecPdf), 200, 0.95, scanPdf, keepTextLayer: false, password: null);
        Assert.Empty(PdfRenderService.SearchText(scanPdf, "GerbeePDF"));

        var searchable = Path.Combine(_workDir, "ocr-searchable.pdf");
        WindowsOcrService.MakeSearchablePdf(scanPdf, searchable, [0], new OcrOptions(["en-US", "zh-Hans"], Dpi: 200));
        Assert.True(File.Exists(searchable));
        Assert.Equal(1, PdfRenderService.GetPageCount(searchable));

        var hits = PdfRenderService.SearchText(searchable, "GerbeePDF");
        Assert.NotEmpty(hits);
    }

    [Fact]
    public void DragDropPageOps_ReorderMultiple_InsertExternalFiles_AndSuggestedNaming_Work()
    {
        // ReorderedOrder 纯算法验证（连续 / 不连续多选前移与后移）
        Assert.Equal([1, 2, 0, 3], PdfDocumentOperations.ReorderedOrder(4, [0], 3));
        Assert.Equal([0, 2, 3, 1], PdfDocumentOperations.ReorderedOrder(4, [2, 3], 1));
        Assert.Equal([1, 3, 0, 2], PdfDocumentOperations.ReorderedOrder(4, [0, 2], 4));

        // 友好的拖出提取命名
        Assert.Equal("季度报告-第2页.pdf", PdfDocumentOperations.SuggestedExtractFileName("季度报告.pdf", [1]));
        Assert.Equal("季度报告-第1-3,5页.pdf", PdfDocumentOperations.SuggestedExtractFileName("季度报告.pdf", [4, 2, 0, 1]));

        var basePdf = Path.Combine(_workDir, "base-doc.pdf");
        PdfEngineFacade.CreateBlankPdf(basePdf, 3, "Base");
        var extraPdf = CreateSampleTextPdf("inserted", 1, "InsertedMarker");

        var pngBytes = PdfRenderService.EncodeImageBytes(
            new RenderedBitmapData(Enumerable.Repeat((byte)200, 32 * 32 * 4).ToArray(), 32, 32, 32 * 4),
            ExportImageFormat.Png);
        var extraImg = Path.Combine(_workDir, "photo.png");
        File.WriteAllBytes(extraImg, pngBytes);

        // 在第 1 页与第 2 页之间（insertAtIndex = 1）同时插入 1 份 PDF + 1 张图片
        var afterInsert = Path.Combine(_workDir, "after-insert.pdf");
        var inserted = PdfDocumentOperations.InsertExternalFiles(basePdf, [extraPdf, extraImg], 1, afterInsert);
        Assert.True(inserted >= 2);
        Assert.Equal(3 + inserted, PdfRenderService.GetPageCount(afterInsert));

        var texts = PdfRenderService.ExtractText(afterInsert);
        Assert.True(texts[1].Text.Contains("InsertedMarker", StringComparison.Ordinal));

        // 验证多选跨槽重排不会丢页
        var reordered = Path.Combine(_workDir, "reordered.pdf");
        var total = PdfRenderService.GetPageCount(afterInsert);
        PdfDocumentOperations.ReorderMultiplePages(afterInsert, [1, 2], total, reordered);
        Assert.Equal(total, PdfRenderService.GetPageCount(reordered));
    }

    [Fact]
    public void WindowsFontMatcher_MatchesExactAndCrossPlatformApproximateFonts()
    {
        Assert.Equal("PingFangSC-Regular", WindowsFontMatcher.StripSubsetPrefix("ABCDEF+PingFangSC-Regular"));
        Assert.Equal("ArialMT", WindowsFontMatcher.StripSubsetPrefix("/ArialMT"));

        var families = WindowsFontMatcher.AvailableSystemFontFamilies();
        Assert.NotEmpty(families);

        var cjkMatch = WindowsFontMatcher.Match("GHIJKL+PingFangSC-Regular", null, "中文排版测试");
        Assert.False(string.IsNullOrWhiteSpace(cjkMatch.MatchedFamilyName));

        var serifBoldMatch = WindowsFontMatcher.Match(
            "TimesNewRomanPS-BoldItalicMT",
            new PdfFontDescriptorHint("TimesNewRomanPS-BoldItalicMT", null, -12, 700),
            "Heading Title");
        Assert.True(serifBoldMatch.IsBold);
        Assert.True(serifBoldMatch.IsItalic);
        Assert.True(serifBoldMatch.IsSerif);
        Assert.False(string.IsNullOrWhiteSpace(serifBoldMatch.MatchedFamilyName));

        var unknownFallback = WindowsFontMatcher.Match("NonExistentAlienFont-Bold", null, "Plain ASCII Text");
        Assert.Equal(FontMatchQuality.Approximate, unknownFallback.Quality);
        Assert.True(unknownFallback.IsBold);
        Assert.False(string.IsNullOrWhiteSpace(unknownFallback.MatchedFamilyName));
    }

    [Fact]
    public void PdfTextEditService_ExtractAndApply_VectorAndCleanBackground_Work()
    {
        var mdLines = new List<string>
        {
            "# EditHeader Page1",
            "",
            "AlphaToken1 KeepOriginalSample",
            "",
            "DeleteTargetLine1 RemoveMeCompletely",
            ""
        };
        for (var k = 0; k < 28; k++) mdLines.Add($"Page1PaddingLine {k + 1}: GerbeePDF test line");
        mdLines.Add("# Page2 Header");
        mdLines.Add("");
        mdLines.Add("AlphaToken2 SecondPagePreserved");
        var md = Path.Combine(_workDir, "text-edit-src.md");
        File.WriteAllText(md, string.Join("\n", mdLines));
        var src = Path.Combine(_workDir, "text-edit-src.pdf");
        PdfExtrasService.ImportToPdf(md, src, new ImportDocumentOptions(FontSize: 13));

        var blocks = PdfTextEditService.ExtractEditableBlocks(src, 0);
        Assert.NotEmpty(blocks);

        var alphaBlock = blocks.FirstOrDefault(b => b.OriginalText.Contains("AlphaToken1", StringComparison.Ordinal));
        Assert.NotNull(alphaBlock);
        Assert.NotNull(alphaBlock!.FontMatch);
        Assert.Equal(4, alphaBlock.ColorRgba.Length);
        Assert.NotNull(alphaBlock.BackgroundColorRgba);
        Assert.True(alphaBlock.OriginalBoundsDisplay.Width > 5);

        alphaBlock.EditedText = "UpdatedBetaToken99";
        alphaBlock.FontSize = 15.0;
        alphaBlock.ColorRgba = [0.75, 0.1, 0.1, 1.0];

        var toDelete = blocks.FirstOrDefault(b => b != alphaBlock && b.OriginalText.Contains("DeleteTargetLine1", StringComparison.Ordinal));
        Assert.NotNull(toDelete);
        toDelete!.IsDeleted = true;

        var newBlock = new EditableTextBlock
        {
            PageIndex = 0,
            OriginalText = "",
            EditedText = "BrandNewBox88",
            OriginalBoundsDisplay = new PdfRectPt(60, 740, 220, 28),
            EditedBoundsDisplay = new PdfRectPt(60, 740, 220, 28),
            OriginalPdfFontName = "Segoe UI",
            FontMatch = alphaBlock.FontMatch,
            SelectedFamilyName = alphaBlock.SelectedFamilyName,
            FontSize = 16,
            IsNewBlock = true
        };
        blocks.Add(newBlock);

        var map = new Dictionary<int, IReadOnlyList<EditableTextBlock>> { [0] = blocks };
        var expectedPages = PdfRenderService.GetPageCount(src);

        // 模式 1：矢量保留写回
        var vectorOut = Path.Combine(_workDir, "edited-vector.pdf");
        PdfTextEditService.ApplyEdits(src, map, removeUnderlyingText: false, vectorOut);
        Assert.Equal(expectedPages, PdfRenderService.GetPageCount(vectorOut));
        Assert.NotEmpty(PdfRenderService.SearchText(vectorOut, "UpdatedBetaToken99"));
        Assert.NotEmpty(PdfRenderService.SearchText(vectorOut, "BrandNewBox88"));
        Assert.NotEmpty(PdfRenderService.SearchText(vectorOut, "AlphaToken2"));

        // 模式 2：清除旧字底稿模式（300 DPI 底图 + 矢量新字，被删/被改旧词不再被搜到）
        var cleanOut = Path.Combine(_workDir, "edited-clean.pdf");
        PdfTextEditService.ApplyEdits(src, map, removeUnderlyingText: true, cleanOut);
        Assert.Equal(expectedPages, PdfRenderService.GetPageCount(cleanOut));
        Assert.Empty(PdfRenderService.SearchText(cleanOut, "AlphaToken1"));
        Assert.Empty(PdfRenderService.SearchText(cleanOut, "DeleteTargetLine1"));
        Assert.NotEmpty(PdfRenderService.SearchText(cleanOut, "UpdatedBetaToken99"));
        Assert.NotEmpty(PdfRenderService.SearchText(cleanOut, "BrandNewBox88"));
        Assert.NotEmpty(PdfRenderService.SearchText(cleanOut, "AlphaToken2"));
    }
}
