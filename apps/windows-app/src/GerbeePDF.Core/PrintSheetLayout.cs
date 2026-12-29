// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Drawing;
using PdfSharp.Pdf;

namespace GerbeePDF.Core;

/// <summary>
/// 多页拼版布局方向（与 macOS 系统打印面板「布局方向」4 个选项 1:1 对应）。
/// </summary>
public enum PrintLayoutDirection
{
    /// <summary>Z 字形：从左到右，从上到下。</summary>
    LeftToRightTopToBottom,
    /// <summary>镜像 Z 字形：从右到左，从上到下。</summary>
    RightToLeftTopToBottom,
    /// <summary>N 字形：从上到下，从左到右。</summary>
    TopToBottomLeftToRight,
    /// <summary>镜像 N 字形：从上到下，从右到左。</summary>
    TopToBottomRightToLeft
}

/// <summary>
/// 打印页边框样式（与 macOS 系统打印面板「边框」选项 1:1 对应）。
/// </summary>
public enum PrintBorderStyle
{
    None,
    SingleHairline,
    SingleThick,
    DoubleHairline,
    DoubleThick
}

/// <summary>
/// 张数打印顺序（与 macOS 系统打印面板「纸张处理」对应）。
/// </summary>
public enum PrintPageOrder
{
    Normal,
    Reverse
}

/// <summary>
/// 奇偶张筛选（与 macOS 系统打印面板「纸张处理 → 要打印的张数」对应）。
/// </summary>
public enum PrintParityFilter
{
    All,
    OddOnly,
    EvenOnly
}

/// <summary>
/// 页数选择模式（与 macOS 系统打印面板「页数」对应）。
/// </summary>
public enum PrintPageSelectionMode
{
    All,
    Range,
    Selected
}

/// <summary>
/// 统一的打印与实时预览配置：预览绘制、Windows 打印机分页器、另存为排版 PDF 三端共用同一份布局数学。
/// </summary>
public sealed record PrintSheetOptions(
    PrintPageSelectionMode SelectionMode = PrintPageSelectionMode.All,
    int RangeFrom = 1,
    int RangeTo = 1,
    string PaperSpec = "a4",
    PrintOrientationMode Orientation = PrintOrientationMode.Auto,
    PrintScaleMode ScaleMode = PrintScaleMode.Fit,
    double CustomScalePercent = 100.0,
    int PagesPerSheet = 1,
    PrintLayoutDirection LayoutDirection = PrintLayoutDirection.LeftToRightTopToBottom,
    PrintBorderStyle BorderStyle = PrintBorderStyle.None,
    bool ReverseOrientation = false,
    bool FlipHorizontally = false,
    int Copies = 1,
    bool Collate = true,
    PrintPageOrder PageOrder = PrintPageOrder.Normal,
    PrintParityFilter ParityFilter = PrintParityFilter.All,
    double MarginPt = 0.0);

/// <summary>单张打印纸上的一个源页面摆放单元格（坐标单位 pt，左上角为原点）。</summary>
public sealed record PrintCellPlacement(
    int SourcePageIndex,
    double X,
    double Y,
    double Width,
    double Height,
    int Row,
    int Column);

/// <summary>单张物理打印纸（SheetIndex 为稳定 0-based 序号，用于左侧预览勾选跳过与「页码：k/M」显示）。</summary>
public sealed record PrintSheetSpec(
    int SheetIndex,
    double SheetWidthPt,
    double SheetHeightPt,
    int Columns,
    int Rows,
    bool IsLandscape,
    IReadOnlyList<PrintCellPlacement> Cells);

/// <summary>边框线绘制指令（单位 pt，InsetPt 为相对单元格边界的内缩距离，保证线框完整落在可打印范围内）。</summary>
public readonly record struct PrintBorderStroke(double InsetPt, double ThicknessPt);

/// <summary>
/// 打印排版与实时预览共用核心引擎（无 UI 依赖，可直接单测）。
/// </summary>
public static class PrintSheetLayout
{
    public static readonly int[] AllowedPagesPerSheet = [1, 2, 4, 6, 9, 16];

    public static readonly (string Spec, string Label)[] PaperOptions =
    [
        ("a4", "A4 (210×297 mm)"),
        ("a3", "A3 (297×420 mm)"),
        ("a5", "A5 (148×210 mm)"),
        ("letter", "Letter (8.5×11 in)"),
        ("legal", "Legal (8.5×14 in)"),
        ("original", "原页面尺寸")
    ];

    public static string DisplayName(PrintBorderStyle style) => style switch
    {
        PrintBorderStyle.SingleHairline => "单细线",
        PrintBorderStyle.SingleThick => "单粗线",
        PrintBorderStyle.DoubleHairline => "双细线",
        PrintBorderStyle.DoubleThick => "双粗线",
        _ => "无"
    };

    public static string DisplayName(PrintLayoutDirection dir) => dir switch
    {
        PrintLayoutDirection.RightToLeftTopToBottom => "从右到左，从上到下",
        PrintLayoutDirection.TopToBottomLeftToRight => "从上到下，从左到右",
        PrintLayoutDirection.TopToBottomRightToLeft => "从上到下，从右到左",
        _ => "从左到右，从上到下"
    };

    public static string DisplayName(PrintParityFilter parity) => parity switch
    {
        PrintParityFilter.OddOnly => "仅奇数张",
        PrintParityFilter.EvenOnly => "仅偶数张",
        _ => "所有张数"
    };

    public static string DisplayName(PrintPageOrder order) => order switch
    {
        PrintPageOrder.Reverse => "逆序",
        _ => "正序"
    };

    public static string DisplayName(PrintOrientationMode orientation) => orientation switch
    {
        PrintOrientationMode.Portrait => "纵向",
        PrintOrientationMode.Landscape => "横向",
        _ => "自动"
    };

    public static string DisplayName(PrintScaleMode scale) => scale switch
    {
        PrintScaleMode.FitWidth => "适应宽度",
        PrintScaleMode.Actual => "实际大小（100%）",
        PrintScaleMode.Custom => "自定义百分比",
        _ => "适应纸张"
    };

    public static int NormalizePagesPerSheet(int raw)
    {
        return Array.IndexOf(AllowedPagesPerSheet, raw) >= 0 ? raw : 1;
    }

    /// <summary>
    /// 与 macOS 系统打印面板一致的网格策略：
    /// 2 合 1 / 6 合 1 依据纸张方向自动取横/竖排列，避免页面被大幅缩小。
    /// </summary>
    public static (int Columns, int Rows) ResolveGrid(int pagesPerSheet, bool sheetLandscape)
    {
        return NormalizePagesPerSheet(pagesPerSheet) switch
        {
            2 => sheetLandscape ? (2, 1) : (1, 2),
            4 => (2, 2),
            6 => sheetLandscape ? (3, 2) : (2, 3),
            9 => (3, 3),
            16 => (4, 4),
            _ => (1, 1)
        };
    }

    /// <summary>
    /// 计算有效纸张方向：自动模式下 2/6 合 1 翻转方向（如竖版 2 页自动并排放在横版 A4 上）。
    /// </summary>
    public static bool ResolveSheetLandscape(PrintSheetOptions options, PageDimensionInfo firstPage)
    {
        if (options.Orientation == PrintOrientationMode.Portrait) return false;
        if (options.Orientation == PrintOrientationMode.Landscape) return true;
        var srcIsLandscape = firstPage.WidthPt > firstPage.HeightPt;
        var n = NormalizePagesPerSheet(options.PagesPerSheet);
        return (n is 2 or 6) ? !srcIsLandscape : srcIsLandscape;
    }

    /// <summary>根据选项与文档选中页解析将参与排版的 0-based 源页索引。</summary>
    public static List<int> ResolveSourcePages(
        int totalPages,
        PrintSheetOptions options,
        IReadOnlyList<int>? selectedPages = null)
    {
        if (totalPages <= 0) return [];
        switch (options.SelectionMode)
        {
            case PrintPageSelectionMode.Range:
            {
                var from = Math.Clamp(options.RangeFrom, 1, totalPages);
                var to = Math.Clamp(options.RangeTo, 1, totalPages);
                if (from > to) (from, to) = (to, from);
                return Enumerable.Range(from - 1, to - from + 1).ToList();
            }
            case PrintPageSelectionMode.Selected:
            {
                if (selectedPages is null || selectedPages.Count == 0) return [];
                return selectedPages.Where(i => i >= 0 && i < totalPages).Distinct().OrderBy(i => i).ToList();
            }
            default:
                return Enumerable.Range(0, totalPages).ToList();
        }
    }

    /// <summary>把源页序号 slotIndex（0..n-1）按指定布局方向映射为 (row, col)。</summary>
    public static (int Row, int Column) MapSlotToCell(int slotIndex, int columns, int rows, PrintLayoutDirection direction)
    {
        columns = Math.Max(1, columns);
        rows = Math.Max(1, rows);
        return direction switch
        {
            PrintLayoutDirection.RightToLeftTopToBottom => (slotIndex / columns, (columns - 1) - (slotIndex % columns)),
            PrintLayoutDirection.TopToBottomLeftToRight => (slotIndex % rows, slotIndex / rows),
            PrintLayoutDirection.TopToBottomRightToLeft => (slotIndex % rows, (columns - 1) - (slotIndex / rows)),
            _ => (slotIndex / columns, slotIndex % columns)
        };
    }

    /// <summary>返回边框样式对应的内缩线框指令，保证预览 / 打印 / PDF 三端线宽完全一致。</summary>
    public static IReadOnlyList<PrintBorderStroke> GetBorderStrokes(PrintBorderStyle style) => style switch
    {
        PrintBorderStyle.SingleHairline => [new(0.5, 0.75)],
        PrintBorderStyle.SingleThick => [new(1.25, 2.0)],
        PrintBorderStyle.DoubleHairline => [new(0.5, 0.75), new(3.25, 0.75)],
        PrintBorderStyle.DoubleThick => [new(1.25, 2.0), new(5.75, 2.0)],
        _ => []
    };

    /// <summary>计算源页在目标单元格内按缩放模式摆放后的矩形（居中对齐，单位 pt）。</summary>
    public static (double X, double Y, double Width, double Height) ComputeContentDrawRect(
        double cellX,
        double cellY,
        double cellW,
        double cellH,
        double srcW,
        double srcH,
        PrintScaleMode scaleMode,
        double customScalePercent)
    {
        srcW = Math.Max(1.0, srcW);
        srcH = Math.Max(1.0, srcH);
        cellW = Math.Max(1.0, cellW);
        cellH = Math.Max(1.0, cellH);

        var scale = scaleMode switch
        {
            PrintScaleMode.FitWidth => cellW / srcW,
            PrintScaleMode.Actual => 1.0,
            PrintScaleMode.Custom => Math.Clamp(customScalePercent / 100.0, 0.05, 5.0),
            _ => Math.Min(cellW / srcW, cellH / srcH)
        };

        var drawW = srcW * scale;
        var drawH = srcH * scale;
        var drawX = cellX + (cellW - drawW) / 2.0;
        var drawY = cellY + (cellH - drawH) / 2.0;
        return (drawX, drawY, drawW, drawH);
    }

    /// <summary>
    /// 构建待预览或待打印的物理纸张序列。
    /// - `includeExcluded = true` 用于左侧预览（保留被勾选跳过的纸张，界面灰显并标记）；
    /// - `includeExcluded = false` 用于实际打印与导出 PDF（过滤掉用户取消勾选的纸张）。
    /// </summary>
    public static List<PrintSheetSpec> BuildSheets(
        IReadOnlyList<PageDimensionInfo> allPageDimensions,
        PrintSheetOptions options,
        IReadOnlyList<int>? selectedPages = null,
        IReadOnlySet<int>? excludedSheetIndices = null,
        bool includeExcluded = true)
    {
        if (allPageDimensions.Count == 0) return [];
        var sourcePages = ResolveSourcePages(allPageDimensions.Count, options, selectedPages);
        if (sourcePages.Count == 0) return [];

        var n = NormalizePagesPerSheet(options.PagesPerSheet);
        var isOriginalPaper = string.Equals(options.PaperSpec, "original", StringComparison.OrdinalIgnoreCase);
        var basePaper = isOriginalPaper
            ? ((double WidthPt, double HeightPt)?)null
            : (PdfLengthUnitExtensions.ParsePaperSize(options.PaperSpec) ?? (595.28, 841.89));

        var firstDim = allPageDimensions[sourcePages[0]];
        var defaultLandscape = ResolveSheetLandscape(options, firstDim);

        var sheets = new List<PrintSheetSpec>();
        var rawSheetCount = (sourcePages.Count + n - 1) / n;

        for (var sIdx = 0; sIdx < rawSheetCount; sIdx++)
        {
            var chunkStart = sIdx * n;
            var chunkCount = Math.Min(n, sourcePages.Count - chunkStart);

            double sheetW;
            double sheetH;
            bool isLandscape;

            if (basePaper is null && n == 1)
            {
                var pDim = allPageDimensions[sourcePages[chunkStart]];
                var shortSide = Math.Min(Math.Max(1.0, pDim.WidthPt), Math.Max(1.0, pDim.HeightPt));
                var longSide = Math.Max(Math.Max(1.0, pDim.WidthPt), Math.Max(1.0, pDim.HeightPt));
                isLandscape = options.Orientation switch
                {
                    PrintOrientationMode.Portrait => false,
                    PrintOrientationMode.Landscape => true,
                    _ => pDim.WidthPt > pDim.HeightPt
                };
                sheetW = isLandscape ? longSide : shortSide;
                sheetH = isLandscape ? shortSide : longSide;
            }
            else
            {
                var p = basePaper ?? (firstDim.WidthPt, firstDim.HeightPt);
                var shortSide = Math.Min(Math.Max(1.0, p.WidthPt), Math.Max(1.0, p.HeightPt));
                var longSide = Math.Max(Math.Max(1.0, p.WidthPt), Math.Max(1.0, p.HeightPt));
                isLandscape = defaultLandscape;
                sheetW = isLandscape ? longSide : shortSide;
                sheetH = isLandscape ? shortSide : longSide;
            }

            var (cols, rows) = ResolveGrid(n, isLandscape);
            var outerMargin = n == 1 ? Math.Max(0.0, options.MarginPt) : Math.Max(12.0, options.MarginPt);
            var gap = n == 1 ? 0.0 : 8.0;

            var innerW = Math.Max(1.0, sheetW - outerMargin * 2.0 - gap * (cols - 1));
            var innerH = Math.Max(1.0, sheetH - outerMargin * 2.0 - gap * (rows - 1));
            var cellW = innerW / cols;
            var cellH = innerH / rows;

            var cells = new List<PrintCellPlacement>(chunkCount);
            for (var slot = 0; slot < chunkCount; slot++)
            {
                var srcIdx = sourcePages[chunkStart + slot];
                var (row, col) = MapSlotToCell(slot, cols, rows, options.LayoutDirection);
                var x = outerMargin + col * (cellW + gap);
                var y = outerMargin + row * (cellH + gap);
                cells.Add(new PrintCellPlacement(srcIdx, x, y, cellW, cellH, row, col));
            }

            sheets.Add(new PrintSheetSpec(sIdx, sheetW, sheetH, cols, rows, isLandscape, cells));
        }

        // 纸张处理：奇偶张筛选作用于物理纸张（1-based），与 macOS 打印面板一致
        IEnumerable<PrintSheetSpec> filtered = options.ParityFilter switch
        {
            PrintParityFilter.OddOnly => sheets.Where(s => (s.SheetIndex + 1) % 2 == 1),
            PrintParityFilter.EvenOnly => sheets.Where(s => (s.SheetIndex + 1) % 2 == 0),
            _ => sheets
        };

        if (!includeExcluded && excludedSheetIndices is { Count: > 0 })
        {
            filtered = filtered.Where(s => !excludedSheetIndices.Contains(s.SheetIndex));
        }

        var result = filtered.ToList();
        if (options.PageOrder == PrintPageOrder.Reverse)
        {
            result.Reverse();
        }
        return result;
    }

    /// <summary>按份数与逐份打印设置展开最终发送给打印机的纸张序列。</summary>
    public static List<PrintSheetSpec> ExpandCopies(IReadOnlyList<PrintSheetSpec> sheets, int copies, bool collate)
    {
        if (sheets.Count == 0) return [];
        var c = Math.Clamp(copies, 1, 999);
        var result = new List<PrintSheetSpec>(sheets.Count * c);
        if (collate)
        {
            for (var k = 0; k < c; k++)
                result.AddRange(sheets);
        }
        else
        {
            foreach (var sheet in sheets)
            {
                for (var k = 0; k < c; k++)
                    result.Add(sheet);
            }
        }
        return result;
    }

    /// <summary>生成排版摘要文本（如「每张 4 页 · 边框：单细线」）。</summary>
    public static string BuildLayoutSummary(PrintSheetOptions options)
    {
        var parts = new List<string> { $"每张 {NormalizePagesPerSheet(options.PagesPerSheet)} 页" };
        if (options.BorderStyle != PrintBorderStyle.None)
            parts.Add($"边框：{DisplayName(options.BorderStyle)}");
        if (options.ReverseOrientation)
            parts.Add("颠倒方向");
        if (options.FlipHorizontally)
            parts.Add("水平翻转");
        return string.Join(" · ", parts);
    }

    /// <summary>生成纸张处理摘要文本（如「逐份打印 • 所有张数」）。</summary>
    public static string BuildPaperHandlingSummary(PrintSheetOptions options)
    {
        var parts = new List<string>
        {
            options.Collate ? "逐份打印" : "不逐份打印",
            DisplayName(options.ParityFilter)
        };
        if (options.PageOrder == PrintPageOrder.Reverse)
            parts.Add("逆序");
        return string.Join(" • ", parts);
    }

    /// <summary>
    /// 按与左侧实时预览完全一致的排版配置导出为新 PDF（供「PDF ▾ → 另存为排版 PDF…」使用）。
    /// 优先走 PDFsharp 矢量叠加；若源文件受特殊加密/对象流限制无法由 PDFsharp 直接打开，则自动回退 PDFium 高清栅格嵌入。
    /// </summary>
    public static void ExportToPdf(
        string inputPath,
        string outputPath,
        PrintSheetOptions options,
        string? password = null,
        IReadOnlyList<int>? selectedPages = null,
        IReadOnlySet<int>? excludedSheetIndices = null)
    {
        if (!File.Exists(inputPath))
            throw new FileNotFoundException("未找到输入 PDF。", inputPath);

        var pdfBytes = File.ReadAllBytes(inputPath);
        ExportToPdf(pdfBytes, outputPath, options, password, selectedPages, excludedSheetIndices);
    }

    public static void ExportToPdf(
        byte[] pdfBytes,
        string outputPath,
        PrintSheetOptions options,
        string? password = null,
        IReadOnlyList<int>? selectedPages = null,
        IReadOnlySet<int>? excludedSheetIndices = null)
    {
        var pageCount = PdfRenderService.GetPageCount(pdfBytes, password);
        if (pageCount <= 0)
            throw new PdfEngineException("文档没有任何页面。");

        var dims = new List<PageDimensionInfo>(pageCount);
        for (var i = 0; i < pageCount; i++)
            dims.Add(PdfRenderService.GetPageDimensions(pdfBytes, i, password));

        var baseSheets = BuildSheets(dims, options, selectedPages, excludedSheetIndices, includeExcluded: false);
        var finalSheets = ExpandCopies(baseSheets, options.Copies, options.Collate);
        if (finalSheets.Count == 0)
            throw new PdfEngineException("没有可导出的页面，请检查页范围、奇偶页或跳过勾选。");

        var outDir = Path.GetDirectoryName(Path.GetFullPath(outputPath));
        if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);

        var tempInput = Path.Combine(Path.GetTempPath(), $"gerbee-print-export-{Guid.NewGuid():N}.pdf");
        string? unlockedPath = null;
        try
        {
            File.WriteAllBytes(tempInput, pdfBytes);
            string srcPath;
            try
            {
                (srcPath, unlockedPath) = PdfLayoutService.PrepareUnlockedSourceInternal(tempInput, password);
            }
            catch
            {
                srcPath = tempInput;
            }

            bool vectorOk = false;
            try
            {
                using var form = XPdfForm.FromFile(srcPath);
                if (form.PageCount > 0)
                {
                    ExportSheetsVector(form, dims, finalSheets, options, outputPath);
                    vectorOk = true;
                }
            }
            catch
            {
                vectorOk = false;
            }

            if (!vectorOk)
            {
                ExportSheetsRaster(pdfBytes, password, dims, finalSheets, options, outputPath);
            }
        }
        finally
        {
            if (File.Exists(tempInput)) try { File.Delete(tempInput); } catch { }
            if (!string.IsNullOrEmpty(unlockedPath) && File.Exists(unlockedPath)) try { File.Delete(unlockedPath); } catch { }
        }
    }

    private static void ExportSheetsVector(
        XPdfForm form,
        IReadOnlyList<PageDimensionInfo> dims,
        IReadOnlyList<PrintSheetSpec> sheets,
        PrintSheetOptions options,
        string outputPath)
    {
        using var outDoc = new PdfDocument();
        var strokes = GetBorderStrokes(options.BorderStyle);

        foreach (var sheet in sheets)
        {
            var page = outDoc.AddPage();
            page.Width = XUnit.FromPoint(sheet.SheetWidthPt);
            page.Height = XUnit.FromPoint(sheet.SheetHeightPt);
            using var gfx = XGraphics.FromPdfPage(page);
            gfx.DrawRectangle(XBrushes.White, 0, 0, sheet.SheetWidthPt, sheet.SheetHeightPt);

            var sheetState = gfx.Save();
            ApplySheetTransform(gfx, sheet.SheetWidthPt, sheet.SheetHeightPt, options.ReverseOrientation, options.FlipHorizontally);

            foreach (var cell in sheet.Cells)
            {
                if (cell.SourcePageIndex < 0 || cell.SourcePageIndex >= form.PageCount) continue;
                var srcDim = dims[cell.SourcePageIndex];
                form.PageNumber = cell.SourcePageIndex + 1;
                var (dx, dy, dw, dh) = ComputeContentDrawRect(
                    cell.X, cell.Y, cell.Width, cell.Height,
                    srcDim.WidthPt, srcDim.HeightPt,
                    options.ScaleMode, options.CustomScalePercent);

                var cellState = gfx.Save();
                gfx.IntersectClip(new XRect(cell.X, cell.Y, cell.Width, cell.Height));
                gfx.DrawImage(form, new XRect(dx, dy, dw, dh));
                gfx.Restore(cellState);

                DrawBorder(gfx, cell, strokes);
            }

            gfx.Restore(sheetState);
        }

        outDoc.Save(outputPath);
    }

    private static void ExportSheetsRaster(
        byte[] pdfBytes,
        string? password,
        IReadOnlyList<PageDimensionInfo> dims,
        IReadOnlyList<PrintSheetSpec> sheets,
        PrintSheetOptions options,
        string outputPath)
    {
        using var outDoc = new PdfDocument();
        var strokes = GetBorderStrokes(options.BorderStyle);
        var cache = new Dictionary<int, byte[]>();

        try
        {
            foreach (var sheet in sheets)
            {
                var page = outDoc.AddPage();
                page.Width = XUnit.FromPoint(sheet.SheetWidthPt);
                page.Height = XUnit.FromPoint(sheet.SheetHeightPt);
                using var gfx = XGraphics.FromPdfPage(page);
                gfx.DrawRectangle(XBrushes.White, 0, 0, sheet.SheetWidthPt, sheet.SheetHeightPt);

                var sheetState = gfx.Save();
                ApplySheetTransform(gfx, sheet.SheetWidthPt, sheet.SheetHeightPt, options.ReverseOrientation, options.FlipHorizontally);

                foreach (var cell in sheet.Cells)
                {
                    if (!cache.TryGetValue(cell.SourcePageIndex, out var jpegBytes))
                    {
                        var rendered = PdfRenderService.RenderPageToBgra(
                            pdfBytes, cell.SourcePageIndex, dpi: 200,
                            transparentBackground: false, grayscale: false,
                            maxPixelDimension: 3200, password: password);
                        jpegBytes = EncodeJpeg(rendered, 90);
                        cache[cell.SourcePageIndex] = jpegBytes;
                    }

                    using var ms = new MemoryStream(jpegBytes);
                    using var xImg = XImage.FromStream(ms);
                    var srcDim = dims[cell.SourcePageIndex];
                    var (dx, dy, dw, dh) = ComputeContentDrawRect(
                        cell.X, cell.Y, cell.Width, cell.Height,
                        srcDim.WidthPt, srcDim.HeightPt,
                        options.ScaleMode, options.CustomScalePercent);

                    var cellState = gfx.Save();
                    gfx.IntersectClip(new XRect(cell.X, cell.Y, cell.Width, cell.Height));
                    gfx.DrawImage(xImg, new XRect(dx, dy, dw, dh));
                    gfx.Restore(cellState);

                    DrawBorder(gfx, cell, strokes);
                }

                gfx.Restore(sheetState);
            }

            outDoc.Save(outputPath);
        }
        finally
        {
            cache.Clear();
        }
    }

    private static void ApplySheetTransform(XGraphics gfx, double width, double height, bool reverseOrientation, bool flipHorizontally)
    {
        if (!reverseOrientation && !flipHorizontally) return;
        gfx.TranslateTransform(width / 2.0, height / 2.0);
        if (reverseOrientation) gfx.RotateTransform(180.0);
        if (flipHorizontally) gfx.ScaleTransform(-1.0, 1.0);
        gfx.TranslateTransform(-width / 2.0, -height / 2.0);
    }

    private static void DrawBorder(XGraphics gfx, PrintCellPlacement cell, IReadOnlyList<PrintBorderStroke> strokes)
    {
        if (strokes.Count == 0) return;
        foreach (var s in strokes)
        {
            var pen = new XPen(XColor.FromArgb(40, 44, 52), s.ThicknessPt);
            var rx = cell.X + s.InsetPt;
            var ry = cell.Y + s.InsetPt;
            var rw = Math.Max(1.0, cell.Width - s.InsetPt * 2.0);
            var rh = Math.Max(1.0, cell.Height - s.InsetPt * 2.0);
            gfx.DrawRectangle(pen, rx, ry, rw, rh);
        }
    }

    private static byte[] EncodeJpeg(RenderedBitmapData rendered, int quality)
    {
        var bmp = PdfRenderService.ToFrozenBitmapSource(rendered, 96.0);
        var encoder = new System.Windows.Media.Imaging.JpegBitmapEncoder { QualityLevel = Math.Clamp(quality, 50, 98) };
        encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bmp));
        using var ms = new MemoryStream();
        encoder.Save(ms);
        return ms.ToArray();
    }
}
