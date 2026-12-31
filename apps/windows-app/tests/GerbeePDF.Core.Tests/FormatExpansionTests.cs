// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

public sealed class FormatExpansionTests : IDisposable
{
    private readonly string _tmpDir;

    public FormatExpansionTests()
    {
        _tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-win-fmt-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tmpDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tmpDir)) Directory.Delete(_tmpDir, recursive: true); } catch { }
    }

    private static BitmapSource MakeSolid(int w, int h, Color c)
    {
        var stride = w * 4;
        var pixels = new byte[stride * h];
        for (var i = 0; i < pixels.Length; i += 4)
        {
            pixels[i] = c.B;
            pixels[i + 1] = c.G;
            pixels[i + 2] = c.R;
            pixels[i + 3] = 255;
        }
        return BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgra32, null, pixels, stride);
    }

    [Fact]
    public void SupportedExtensions_IncludeExpandedImagesAndOffice()
    {
        foreach (var ext in new[] { ".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".bmp", ".gif", ".tif", ".tiff", ".ico", ".avif" })
        {
            Assert.True(OutputNaming.IsSupportedImage($"test{ext}"), $"Missing image ext: {ext}");
        }
        foreach (var ext in new[] { ".doc", ".docx", ".odt", ".rtf", ".ppt", ".pptx", ".xls", ".xlsx", ".csv", ".svg", ".md", ".txt", ".html" })
        {
            Assert.True(PdfExtrasService.IsSupportedImportDocument($"test{ext}"), $"Missing import ext: {ext}");
        }
    }

    [Fact]
    public void MultiPageTiff_ExpandsAllFramesToSeparatePages()
    {
        var tiffPath = Path.Combine(_tmpDir, "multi.tiff");
        var enc = new TiffBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(64, 80, Colors.Red)));
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(80, 64, Colors.Green)));
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(60, 60, Colors.Blue)));
        using (var fs = File.Create(tiffPath)) enc.Save(fs);

        var outPdf = Path.Combine(_tmpDir, "multi.pdf");
        PdfDocumentOperations.ConvertImageToPdf(tiffPath, outPdf);

        Assert.Equal(3, PdfRenderService.GetPageCount(outPdf));
    }

    [Fact]
    public void BmpAndGif_ConvertToSinglePagePdf()
    {
        var bmpPath = Path.Combine(_tmpDir, "sample.bmp");
        var bmpEnc = new BmpBitmapEncoder();
        bmpEnc.Frames.Add(BitmapFrame.Create(MakeSolid(64, 48, Colors.Orange)));
        using (var fs = File.Create(bmpPath)) bmpEnc.Save(fs);

        var gifPath = Path.Combine(_tmpDir, "sample.gif");
        var gifEnc = new GifBitmapEncoder();
        gifEnc.Frames.Add(BitmapFrame.Create(MakeSolid(64, 48, Colors.Purple)));
        gifEnc.Frames.Add(BitmapFrame.Create(MakeSolid(64, 48, Colors.Yellow)));
        using (var fs = File.Create(gifPath)) gifEnc.Save(fs);

        var bmpOut = Path.Combine(_tmpDir, "bmp.pdf");
        var gifOut = Path.Combine(_tmpDir, "gif.pdf");
        PdfDocumentOperations.ConvertImageToPdf(bmpPath, bmpOut);
        PdfDocumentOperations.ConvertImageToPdf(gifPath, gifOut);

        Assert.Equal(1, PdfRenderService.GetPageCount(bmpOut));
        Assert.Equal(1, PdfRenderService.GetPageCount(gifOut));
    }

    [Fact]
    public void Csv_ImportsToPdf()
    {
        var csvPath = Path.Combine(_tmpDir, "sample.csv");
        File.WriteAllText(csvPath, "Name,Count,Note\nApple,10,\"Red,Fresh\"\nBanana,5,Imported\n");
        var outPdf = Path.Combine(_tmpDir, "csv.pdf");
        var pages = PdfExtrasService.ImportToPdf(csvPath, outPdf);
        Assert.Equal(1, pages);
        Assert.Equal(1, PdfRenderService.GetPageCount(outPdf));
    }

    [Fact]
    public void PptxWithoutLibreOffice_ThrowsClearGuidance()
    {
        if (PdfExtrasService.FindLibreOfficeExecutable() is not null) return;
        var pptx = Path.Combine(_tmpDir, "slides.pptx");
        File.WriteAllBytes(pptx, [0x50, 0x4B, 0x03, 0x04]);
        var outPdf = Path.Combine(_tmpDir, "slides.pdf");
        var ex = Assert.Throws<PdfEngineException>(() => PdfExtrasService.ImportToPdf(pptx, outPdf));
        Assert.Contains("LibreOffice", ex.Message);
    }

    [Fact]
    public void BatchPrintPlan_CountsAllFramesOfMultiPageTiff()
    {
        var tiffPath = Path.Combine(_tmpDir, "scan3p.tiff");
        var enc = new TiffBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(48, 64, Colors.Red)));
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(64, 48, Colors.Green)));
        enc.Frames.Add(BitmapFrame.Create(MakeSolid(50, 50, Colors.Blue)));
        using (var fs = File.Create(tiffPath)) enc.Save(fs);

        var plan = BatchPrintPlan.Inspect([tiffPath]);
        Assert.Equal(1, plan.ValidFileCount);
        Assert.Equal(3, plan.TotalPages);

        var merged = BatchPrintPlan.MergeToTemporaryPdf(plan);
        try
        {
            Assert.Equal(3, PdfRenderService.GetPageCount(merged));
        }
        finally
        {
            BatchPrintPlan.TryDeleteTemporaryFile(merged);
        }
    }

    [Fact]
    public void CsvWithUtf8Bom_ImportsCleanly()
    {
        var csvPath = Path.Combine(_tmpDir, "bom.csv");
        File.WriteAllBytes(csvPath, [0xEF, 0xBB, 0xBF, .. System.Text.Encoding.UTF8.GetBytes("ColA,ColB\nVal1,Val2\n")]);
        var outPdf = Path.Combine(_tmpDir, "bom.pdf");
        var pages = PdfExtrasService.ImportToPdf(csvPath, outPdf);
        Assert.Equal(1, pages);
        Assert.Equal(1, PdfRenderService.GetPageCount(outPdf));
    }

    [Fact]
    public void CtrlK_IsReservedForMoreToolsOverlay()
    {
        var reason = ReservedKeys.ReservedReason(0x4B, ShortcutModifiers.Control);
        Assert.NotNull(reason);
        Assert.Contains("Ctrl+K", reason);
    }

    [Fact]
    public void ChineseCsv_ImportsWithCjkFontAndReadableText()
    {
        if (!WindowsCjkFontResolver.HasCjkFontInstalled()) return;
        var csvPath = Path.Combine(_tmpDir, "zh.csv");
        File.WriteAllText(csvPath, "名称,数量,备注\n苹果,10,\"红色,新鲜\"\n香蕉,5,进口\n", System.Text.Encoding.UTF8);
        var outPdf = Path.Combine(_tmpDir, "zh-csv.pdf");
        var pages = PdfExtrasService.ImportToPdf(csvPath, outPdf);
        Assert.Equal(1, pages);
        var extracted = string.Join("\n", PdfRenderService.ExtractText(outPdf).Select(p => p.Text));
        Assert.Contains("苹果", extracted);
        Assert.Contains("红色,新鲜", extracted);
    }

    [Fact]
    public void DocxFallback_PreservesTabsAndTables()
    {
        if (PdfExtrasService.FindLibreOfficeExecutable() is not null) return;
        if (!WindowsCjkFontResolver.HasCjkFontInstalled()) return;
        var docxPath = Path.Combine(_tmpDir, "table.docx");
        using (var zip = System.IO.Compression.ZipFile.Open(docxPath, System.IO.Compression.ZipArchiveMode.Create))
        {
            var entry = zip.CreateEntry("word/document.xml");
            using var writer = new StreamWriter(entry.Open(), System.Text.Encoding.UTF8);
            writer.Write("""
                <?xml version="1.0" encoding="UTF-8"?>
                <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
                  <w:body>
                    <w:p><w:r><w:t>一、认识不同</w:t><w:tab/><w:t>30分钟</w:t></w:r></w:p>
                    <w:tbl>
                      <w:tr>
                        <w:tc><w:p><w:r><w:t>工具</w:t></w:r></w:p></w:tc>
                        <w:tc><w:p><w:r><w:t>说明</w:t></w:r></w:p></w:tc>
                      </w:tr>
                      <w:tr>
                        <w:tc><w:p><w:r><w:t>GerbeePDF</w:t></w:r></w:p></w:tc>
                        <w:tc><w:p><w:r><w:t>离线处理</w:t></w:r></w:p></w:tc>
                      </w:tr>
                    </w:tbl>
                  </w:body>
                </w:document>
                """);
        }
        var outPdf = Path.Combine(_tmpDir, "table.pdf");
        var pages = PdfExtrasService.ImportToPdf(docxPath, outPdf);
        Assert.Equal(1, pages);
        var extracted = string.Join("\n", PdfRenderService.ExtractText(outPdf).Select(p => p.Text));
        Assert.Contains("一、认识不同", extracted);
        Assert.Contains("GerbeePDF", extracted);
        Assert.Contains("离线处理", extracted);
    }

    [Fact]
    public void LibreOfficeRegistryAndOoxmlNormalization_AreValidXmlAndFixCjk()
    {
        var (sans, serif) = PdfExtrasService.ResolveWindowsCjkFontTargets();
        Assert.False(string.IsNullOrWhiteSpace(sans));
        Assert.False(string.IsNullOrWhiteSpace(serif));

        var xcu = PdfExtrasService.BuildLibreOfficeRegistryXcu(sans, serif);
        Assert.Contains("UseSkia", xcu);
        Assert.Contains("DefaultLocale_CJK", xcu);
        Assert.Contains("PingFang SC", xcu);
        Assert.DoesNotContain("/org.openoffice.VCL/DefaultFonts", xcu);
        _ = System.Xml.Linq.XDocument.Parse(xcu);

        var normDocx = PdfExtrasService.NormalizeOoxmlXml(
            "<w:rPr><w:rFonts w:ascii=\"Cambria\" w:eastAsia=\"Cambria\"/><w:lang w:val=\"en-US\" w:eastAsia=\"en-US\"/></w:rPr>",
            ".docx", "word/styles.xml", "Microsoft YaHei", "SimSun");
        Assert.Contains("w:lang w:val=\"en-US\" w:eastAsia=\"en-US\"", normDocx);
        Assert.Contains("w:eastAsia=\"Microsoft YaHei\"", normDocx);
        Assert.Contains("w:ascii=\"Cambria\"", normDocx);

        var normXlsx = PdfExtrasService.NormalizeOoxmlXml(
            "<fonts><font><name val=\"Calibri\"/></font><font><name val=\"宋体\"/></font></fonts>",
            ".xlsx", "xl/styles.xml", "Microsoft YaHei", "SimSun");
        Assert.Contains("<name val=\"Microsoft YaHei\"/>", normXlsx);
        Assert.Contains("<name val=\"宋体\"/>", normXlsx);
    }
}
