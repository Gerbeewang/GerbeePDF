// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Printing;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Dialogs;

namespace GerbeePDF.Desktop;

/// <summary>
/// Windows 打印服务：统一弹出带左侧实时预览与完整「布局」选项的 <see cref="PrintPreviewDialog"/>，
/// 并与预览画布、另存为排版 PDF 共用 <see cref="PrintSheetLayout"/> 同一套布局数学，做到所见即所得。
/// </summary>
public static class PrintService
{
    public static bool PrintPdf(
        string pdfPath,
        string jobTitle,
        string? password = null,
        IReadOnlyList<int>? pageIndices = null,
        Window? owner = null,
        string? defaultAnchor = null,
        Action<string>? onSavedPdf = null)
    {
        var pdfBytes = File.ReadAllBytes(pdfPath);
        var dims = PdfRenderService.GetAllPageDimensions(pdfBytes, password);
        if (dims.Count <= 0)
        {
            return false;
        }

        var previewOwner = owner ?? ResolveOwnerWindow();
        var effectiveTitle = string.IsNullOrWhiteSpace(jobTitle) ? "GerbeePDF 文档" : jobTitle;
        var choice = PrintPreviewDialog.Show(
            previewOwner,
            pdfBytes,
            effectiveTitle,
            password,
            pageIndices,
            defaultAnchor ?? pdfPath,
            dims);
        if (choice is null)
        {
            return false;
        }

        if (choice.SavedAsPdf)
        {
            if (!string.IsNullOrEmpty(choice.SavedPdfPath))
                onSavedPdf?.Invoke(choice.SavedPdfPath);
            return false;
        }

        var baseSheets = PrintSheetLayout.BuildSheets(
            dims, choice.Options, pageIndices, choice.ExcludedSheetIndices, includeExcluded: false);
        var sheets = PrintSheetLayout.ExpandCopies(baseSheets, choice.Options.Copies, choice.Options.Collate);
        if (sheets.Count == 0)
        {
            return false;
        }

        var dialog = new PrintDialog
        {
            UserPageRangeEnabled = false
        };

        PrintQueue? selectedQueue = null;
        try
        {
            if (choice.UseSystemDialog)
            {
                if (dialog.ShowDialog() != true)
                    return false;
            }
            else if (!string.IsNullOrWhiteSpace(choice.PrinterName))
            {
                selectedQueue = FindPrintQueue(choice.PrinterName);
                if (selectedQueue is null)
                    throw new InvalidOperationException($"未找到打印机「{choice.PrinterName}」，请检查系统打印机设置。");

                try
                {
                    dialog.PrintQueue = selectedQueue;
                    var ticket = BuildPrintTicket(selectedQueue, choice.Options, sheets[0]);
                    if (ticket is not null)
                        dialog.PrintTicket = ticket;
                }
                catch
                {
                    // 若打印机驱动拒绝部分自定义票据，仍保留选中队列继续打印
                }
            }

            // 若打印机队列可用，以目标纸张可打印区域（DIP 96dpi）为基准绘制；否则按首张纸 pt->DIP 换算
            var pageSize = dialog.PrintableAreaWidth > 1 && dialog.PrintableAreaHeight > 1
                ? new Size(dialog.PrintableAreaWidth, dialog.PrintableAreaHeight)
                : new Size(sheets[0].SheetWidthPt * 96.0 / 72.0, sheets[0].SheetHeightPt * 96.0 / 72.0);

            var paginator = new SheetDocumentPaginator(pdfBytes, sheets, dims, choice.Options, pageSize, password);
            dialog.PrintDocument(paginator, effectiveTitle);
            return true;
        }
        catch (PrintingCanceledException)
        {
            return false;
        }
        finally
        {
            selectedQueue?.Dispose();
        }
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
    /// `<see cref="PrintPdf"/>` 在弹出预览和调用 `PrintDocument` 之前已把整个文件读成内存字节，
    /// 因此返回后在 `finally` 中立即删除临时文件是安全的。
    /// </summary>
    public static bool PrintBatchTemporaryPdf(string tempPdfPath, string jobTitle, Window? owner = null)
    {
        try
        {
            return PrintPdf(tempPdfPath, jobTitle, owner: owner);
        }
        finally
        {
            BatchPrintPlan.TryDeleteTemporaryFile(tempPdfPath);
        }
    }

    /// <summary>
    /// 预览画布与 Windows 打印分页器共用的单张纸绘制入口（确保布局方向、边框、颠倒方向、水平翻转 100% 一致）。
    /// </summary>
    internal static void RenderSheetToDrawingContext(
        DrawingContext dc,
        PrintSheetSpec sheet,
        PrintSheetOptions options,
        Size targetSize,
        IReadOnlyList<PageDimensionInfo> pageDimensions,
        Func<int, BitmapSource?> resolvePageBitmap,
        Func<int, string?>? resolvePlaceholderText = null)
    {
        var sw = Math.Max(1.0, sheet.SheetWidthPt);
        var sh = Math.Max(1.0, sheet.SheetHeightPt);

        // 在目标区域内等比居中映射 [0..sw, 0..sh]（预览时严格同比例填满，打印时避免物理纸张差异裁切）
        var scaleX = targetSize.Width / sw;
        var scaleY = targetSize.Height / sh;
        var fitScale = Math.Min(scaleX, scaleY);
        var offsetX = (targetSize.Width - sw * fitScale) / 2.0;
        var offsetY = (targetSize.Height - sh * fitScale) / 2.0;

        dc.PushTransform(new TranslateTransform(offsetX, offsetY));
        dc.PushTransform(new ScaleTransform(fitScale, fitScale));

        var pushedSheetTransforms = 0;
        if (options.ReverseOrientation || options.FlipHorizontally)
        {
            dc.PushTransform(new TranslateTransform(sw / 2.0, sh / 2.0));
            pushedSheetTransforms++;
            if (options.ReverseOrientation)
            {
                dc.PushTransform(new RotateTransform(180.0));
                pushedSheetTransforms++;
            }
            if (options.FlipHorizontally)
            {
                dc.PushTransform(new ScaleTransform(-1.0, 1.0));
                pushedSheetTransforms++;
            }
            dc.PushTransform(new TranslateTransform(-sw / 2.0, -sh / 2.0));
            pushedSheetTransforms++;
        }

        var strokes = PrintSheetLayout.GetBorderStrokes(options.BorderStyle);
        var placeholderBrush = new SolidColorBrush(Color.FromRgb(245, 246, 249));
        placeholderBrush.Freeze();
        var borderColor = Color.FromRgb(40, 44, 52);

        foreach (var cell in sheet.Cells)
        {
            if (cell.SourcePageIndex < 0 || cell.SourcePageIndex >= pageDimensions.Count) continue;
            var srcDim = pageDimensions[cell.SourcePageIndex];
            var bmp = resolvePageBitmap(cell.SourcePageIndex);

            dc.PushClip(new RectangleGeometry(new Rect(cell.X, cell.Y, cell.Width, cell.Height)));
            if (bmp is not null)
            {
                var (dx, dy, dw, dh) = PrintSheetLayout.ComputeContentDrawRect(
                    cell.X, cell.Y, cell.Width, cell.Height,
                    srcDim.WidthPt, srcDim.HeightPt,
                    options.ScaleMode, options.CustomScalePercent);
                dc.DrawImage(bmp, new Rect(dx, dy, dw, dh));
            }
            else
            {
                dc.DrawRectangle(placeholderBrush, null, new Rect(cell.X, cell.Y, cell.Width, cell.Height));
                var placeholder = resolvePlaceholderText?.Invoke(cell.SourcePageIndex);
                if (!string.IsNullOrWhiteSpace(placeholder))
                {
                    var fontSize = Math.Clamp(Math.Min(cell.Width, cell.Height) * 0.045, 9.0, 26.0);
                    var textBrush = new SolidColorBrush(Color.FromRgb(120, 126, 138));
                    textBrush.Freeze();
                    var ft = new FormattedText(
                        placeholder,
                        System.Globalization.CultureInfo.CurrentUICulture,
                        FlowDirection.LeftToRight,
                        new Typeface("Microsoft YaHei UI"),
                        fontSize,
                        textBrush,
                        1.0)
                    {
                        MaxTextWidth = Math.Max(20.0, cell.Width * 0.86),
                        TextAlignment = TextAlignment.Center
                    };
                    var tx = cell.X + (cell.Width - ft.MaxTextWidth) / 2.0;
                    var ty = cell.Y + (cell.Height - ft.Height) / 2.0;
                    dc.DrawText(ft, new Point(tx, ty));
                }
            }
            dc.Pop();

            if (strokes.Count > 0)
            {
                foreach (var s in strokes)
                {
                    var pen = new Pen(new SolidColorBrush(borderColor), s.ThicknessPt);
                    var rx = cell.X + s.InsetPt;
                    var ry = cell.Y + s.InsetPt;
                    var rw = Math.Max(1.0, cell.Width - s.InsetPt * 2.0);
                    var rh = Math.Max(1.0, cell.Height - s.InsetPt * 2.0);
                    dc.DrawRectangle(null, pen, new Rect(rx, ry, rw, rh));
                }
            }
        }

        for (var i = 0; i < pushedSheetTransforms; i++)
            dc.Pop();

        dc.Pop(); // fitScale
        dc.Pop(); // offset
    }

    private static Window? ResolveOwnerWindow()
    {
        var app = Application.Current;
        if (app is null) return null;
        return app.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive) ?? app.MainWindow;
    }

    private static PrintQueue? FindPrintQueue(string fullName)
    {
        using var server = new LocalPrintServer();
        foreach (var q in server.GetPrintQueues([EnumeratedPrintQueueTypes.Local, EnumeratedPrintQueueTypes.Connections]))
        {
            if (string.Equals(q.FullName, fullName, StringComparison.OrdinalIgnoreCase))
                return q;
            q.Dispose();
        }
        return null;
    }

    private static PrintTicket? BuildPrintTicket(PrintQueue queue, PrintSheetOptions options, PrintSheetSpec firstSheet)
    {
        var delta = new PrintTicket
        {
            CopyCount = 1, // 份数与逐份排序由 PrintSheetLayout.ExpandCopies 统一展开，避免虚拟打印机忽略或重复计算
            PageOrientation = firstSheet.IsLandscape ? PageOrientation.Landscape : PageOrientation.Portrait
        };

        var mediaSizeName = options.PaperSpec.ToLowerInvariant() switch
        {
            "a3" => PageMediaSizeName.ISOA3,
            "a4" => PageMediaSizeName.ISOA4,
            "a5" => PageMediaSizeName.ISOA5,
            "letter" => PageMediaSizeName.NorthAmericaLetter,
            "legal" => PageMediaSizeName.NorthAmericaLegal,
            _ => (PageMediaSizeName?)null
        };
        if (mediaSizeName.HasValue)
        {
            delta.PageMediaSize = new PageMediaSize(mediaSizeName.Value);
        }

        var validated = queue.MergeAndValidatePrintTicket(queue.UserPrintTicket, delta);
        return validated.ValidatedPrintTicket;
    }

    private sealed class SheetDocumentPaginator : DocumentPaginator
    {
        private readonly byte[] _pdfBytes;
        private readonly IReadOnlyList<PrintSheetSpec> _sheets;
        private readonly IReadOnlyList<PageDimensionInfo> _dims;
        private readonly PrintSheetOptions _options;
        private readonly string? _password;
        private readonly Dictionary<int, BitmapSource> _cache = [];
        private Size _pageSize;

        public SheetDocumentPaginator(
            byte[] pdfBytes,
            IReadOnlyList<PrintSheetSpec> sheets,
            IReadOnlyList<PageDimensionInfo> dims,
            PrintSheetOptions options,
            Size pageSize,
            string? password)
        {
            _pdfBytes = pdfBytes;
            _sheets = sheets;
            _dims = dims;
            _options = options;
            _pageSize = pageSize;
            _password = password;
        }

        public override bool IsPageCountValid => true;
        public override int PageCount => _sheets.Count;
        public override IDocumentPaginatorSource? Source => null;

        public override Size PageSize
        {
            get => _pageSize;
            set => _pageSize = value;
        }

        public override DocumentPage GetPage(int pageNumber)
        {
            var sheet = _sheets[pageNumber];
            var targetSize = new Size(
                _pageSize.Width > 1 ? _pageSize.Width : sheet.SheetWidthPt * 96.0 / 72.0,
                _pageSize.Height > 1 ? _pageSize.Height : sheet.SheetHeightPt * 96.0 / 72.0);

            // 若当前页与首页方向不同（如原页面尺寸混排文档），自动适配宽高方向
            if ((sheet.SheetWidthPt > sheet.SheetHeightPt) != (targetSize.Width > targetSize.Height))
            {
                targetSize = new Size(targetSize.Height, targetSize.Width);
            }

            var visual = new DrawingVisual();
            using (var dc = visual.RenderOpen())
            {
                dc.DrawRectangle(Brushes.White, null, new Rect(targetSize));
                RenderSheetToDrawingContext(dc, sheet, _options, targetSize, _dims, pIdx =>
                {
                    if (_cache.TryGetValue(pIdx, out var cached))
                        return cached;
                    var dpi = sheet.Cells.Count >= 9 ? 140 : (sheet.Cells.Count >= 4 ? 180 : 240);
                    var data = PdfRenderService.RenderPageToBgra(_pdfBytes, pIdx, dpi: dpi, false, false, 3600, _password);
                    var bmp = PdfRenderService.ToFrozenBitmapSource(data, 96.0);
                    // 简单控制缓存上限，防止超大文档内存暴涨
                    if (_cache.Count >= 24) _cache.Clear();
                    _cache[pIdx] = bmp;
                    return bmp;
                });
            }

            return new DocumentPage(visual, targetSize, new Rect(targetSize), new Rect(targetSize));
        }
    }
}
