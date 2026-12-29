// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop;

/// <summary>
/// Windows 原生打印服务：支持普通打印与 N 合 1 拼版后打印（使用 WPF PrintDialog + PDFium 高清 300 DPI 光栅分页器）。
/// </summary>
public static class PrintService
{
    public static bool PrintPdf(string pdfPath, string jobTitle, string? password = null, IReadOnlyList<int>? pageIndices = null)
    {
        var pdfBytes = File.ReadAllBytes(pdfPath);
        var total = PdfRenderService.GetPageCount(pdfBytes, password);
        if (total <= 0)
        {
            return false;
        }

        var dialog = new PrintDialog
        {
            UserPageRangeEnabled = true,
            MinPage = 1,
            MaxPage = (uint)total
        };

        if (dialog.ShowDialog() != true)
        {
            return false;
        }

        List<int> indices;

        if (dialog.PageRangeSelection == PageRangeSelection.UserPages)
        {
            var from = Math.Clamp(dialog.PageRange.PageFrom - 1, 0, Math.Max(0, total - 1));
            var to = Math.Clamp(dialog.PageRange.PageTo - 1, from, Math.Max(0, total - 1));
            indices = Enumerable.Range(from, to - from + 1).ToList();
        }
        else if (pageIndices is { Count: > 0 })
        {
            indices = pageIndices.Where(i => i >= 0 && i < total).ToList();
        }
        else
        {
            indices = Enumerable.Range(0, total).ToList();
        }

        if (indices.Count == 0)
        {
            return false;
        }

        var pageSize = new Size(dialog.PrintableAreaWidth, dialog.PrintableAreaHeight);
        var paginator = new PdfDocumentPaginator(pdfBytes, indices, pageSize, password);
        dialog.PrintDocument(paginator, string.IsNullOrWhiteSpace(jobTitle) ? "GerbeePDF 文档" : jobTitle);
        return true;
    }

    public static bool PrintNUp(string pdfPath, NUpOptions options, string jobTitle, string? password = null)
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"gerbee-nup-print-{Guid.NewGuid():N}.pdf");
        try
        {
            PdfLayoutService.NUp(pdfPath, options, tmp, password);
            return PrintPdf(tmp, $"{jobTitle}（{options.Columns}×{options.Rows} 拼版）", null, null);
        }
        finally
        {
            if (File.Exists(tmp)) try { File.Delete(tmp); } catch { }
        }
    }

    /// <summary>
    /// 批量打印（#31）：打印已静默合并到系统临时目录的临时 PDF。
    /// `<see cref="PrintPdf"/>` 在 `PrintDocument` 之前已把整个文件读成内存字节（分页器持有字节，不再依赖磁盘文件），
    /// 因此调用返回（打印完成、取消或失败）后在 `finally` 中立即删除临时文件是安全的——与 `PrintNUp` 相同模式。
    /// 临时文件在用户点击系统打印对话框之前必须保持存在，所以不能提前删除。
    /// </summary>
    public static bool PrintBatchTemporaryPdf(string tempPdfPath, string jobTitle)
    {
        try
        {
            return PrintPdf(tempPdfPath, jobTitle);
        }
        finally
        {
            BatchPrintPlan.TryDeleteTemporaryFile(tempPdfPath);
        }
    }

    private sealed class PdfDocumentPaginator : DocumentPaginator
    {
        private readonly byte[] _pdfBytes;
        private readonly List<int> _indices;
        private readonly string? _password;
        private Size _pageSize;

        public PdfDocumentPaginator(byte[] pdfBytes, List<int> indices, Size pageSize, string? password)
        {
            _pdfBytes = pdfBytes;
            _indices = indices;
            _pageSize = pageSize;
            _password = password;
        }

        public override bool IsPageCountValid => true;
        public override int PageCount => _indices.Count;
        public override IDocumentPaginatorSource? Source => null;

        public override Size PageSize
        {
            get => _pageSize;
            set => _pageSize = value;
        }

        public override DocumentPage GetPage(int pageNumber)
        {
            var pIdx = _indices[pageNumber];
            var data = PdfRenderService.RenderPageToBgra(_pdfBytes, pIdx, dpi: 240, false, false, 3600, _password);
            var bitmap = PdfRenderService.ToFrozenBitmapSource(data, 96.0);

            var img = new Image
            {
                Source = bitmap,
                Stretch = Stretch.Uniform,
                Width = _pageSize.Width,
                Height = _pageSize.Height
            };

            var visual = new Grid
            {
                Width = _pageSize.Width,
                Height = _pageSize.Height,
                Background = Brushes.White
            };
            visual.Children.Add(img);
            visual.Measure(_pageSize);
            visual.Arrange(new Rect(new Point(0, 0), _pageSize));
            visual.UpdateLayout();

            return new DocumentPage(visual, _pageSize, new Rect(_pageSize), new Rect(_pageSize));
        }
    }
}
