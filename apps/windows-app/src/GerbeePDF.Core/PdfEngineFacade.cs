// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PDFiumCore;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfSharpDocument = PdfSharp.Pdf.PdfDocument;
using PdfSharpReader = PdfSharp.Pdf.IO.PdfReader;
using PdfSharpOpenMode = PdfSharp.Pdf.IO.PdfDocumentOpenMode;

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
    private static readonly object PdfiumSync = new();
    private static bool _pdfiumInitialized;

    public static void EnsurePdfiumInitialized()
    {
        lock (PdfiumSync)
        {
            if (_pdfiumInitialized)
            {
                return;
            }

            fpdfview.FPDF_InitLibrary();
            _pdfiumInitialized = true;
        }
    }

    public static int GetPageCountWithPdfium(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        EnsurePdfiumInitialized();
        lock (PdfiumSync)
        {
            var doc = fpdfview.FPDF_LoadDocument(filePath, password);
            if (doc is null)
            {
                var err = fpdfview.FPDF_GetLastError();
                throw new InvalidOperationException($"PDFium 无法打开文档（错误码：{err}）。");
            }

            try
            {
                return fpdfview.FPDF_GetPageCount(doc);
            }
            finally
            {
                fpdfview.FPDF_CloseDocument(doc);
            }
        }
    }

    public static PdfInspectionResult InspectDocument(string filePath, string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var fileInfo = new FileInfo(filePath);
        var pdfiumPages = GetPageCountWithPdfium(filePath, password);

        var openOptions = string.IsNullOrEmpty(password)
            ? new UglyToad.PdfPig.ParsingOptions()
            : new UglyToad.PdfPig.ParsingOptions { Password = password };

        using var pigDoc = PdfPigDocument.Open(filePath, openOptions);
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

        using var doc = new PdfSharpDocument();
        if (!string.IsNullOrWhiteSpace(title))
        {
            doc.Info.Title = title;
        }

        for (var i = 0; i < pageCount; i++)
        {
            doc.AddPage();
        }

        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        doc.Save(outputPath);
    }

    public static void MergePdfs(IEnumerable<string> inputPaths, string outputPath)
    {
        var inputs = inputPaths.ToList();
        if (inputs.Count == 0)
        {
            throw new ArgumentException("至少需要提供一个输入 PDF 文件。", nameof(inputPaths));
        }

        using var output = new PdfSharpDocument();
        foreach (var path in inputs)
        {
            using var input = PdfSharpReader.Open(path, PdfSharpOpenMode.Import);
            for (var i = 0; i < input.PageCount; i++)
            {
                output.AddPage(input.Pages[i]);
            }
        }

        var dir = Path.GetDirectoryName(outputPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        output.Save(outputPath);
    }
}
