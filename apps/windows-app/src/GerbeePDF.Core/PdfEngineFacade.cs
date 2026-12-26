// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

public sealed record PdfInspectionResult(
    string FilePath,
    long FileSizeBytes,
    int PageCountByPdfPig,
    int PageCountByPdfium,
    string? Title,
    string? Author);

/// <summary>
/// Windows 核心 PDF 引擎门面（串联 PDFsharp 6.2.4 + PdfPig + PDFiumCore，保证合规且原生离线）。
/// </summary>
public static class PdfEngineFacade
{
    public static void EnsurePdfiumInitialized() => PdfRenderService.EnsureInitialized();

    public static int GetPageCountWithPdfium(string filePath, string? password = null) =>
        PdfRenderService.GetPageCount(filePath, password);

    public static PdfInspectionResult InspectDocument(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var fileInfo = new FileInfo(filePath);
        var bytes = File.ReadAllBytes(filePath);
        var pdfiumPages = PdfRenderService.GetPageCount(filePath, password);

        var openOptions = string.IsNullOrEmpty(password)
            ? new UglyToad.PdfPig.ParsingOptions()
            : new UglyToad.PdfPig.ParsingOptions { Password = password };

        using var pigDoc = UglyToad.PdfPig.PdfDocument.Open(bytes, openOptions);
        return new PdfInspectionResult(
            FilePath: filePath,
            FileSizeBytes: fileInfo.Length,
            PageCountByPdfPig: pigDoc.NumberOfPages,
            PageCountByPdfium: pdfiumPages,
            Title: pigDoc.Information?.Title,
            Author: pigDoc.Information?.Author);
    }

    public static void CreateBlankPdf(string outputPath, int pageCount, string? title = null)
    {
        if (pageCount <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(pageCount), "页数必须大于 0。");
        }

        using var doc = new PdfDocument();
        if (!string.IsNullOrWhiteSpace(title))
        {
            doc.Info.Title = title;
        }

        for (var i = 0; i < pageCount; i++)
        {
            doc.AddPage();
        }

        PdfDocumentOperations.SaveAtomically(doc, outputPath);
    }

    public static void MergePdfs(IEnumerable<string> inputPaths, string outputPath) =>
        PdfDocumentOperations.Merge(inputPaths.ToList(), outputPath);
}
