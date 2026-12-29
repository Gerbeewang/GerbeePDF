// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text.RegularExpressions;

namespace GerbeePDF.Core;

public class PdfEngineException : Exception
{
    public PdfEngineException(string message) : base(message) { }
    public PdfEngineException(string message, Exception inner) : base(message, inner) { }
}

public sealed class PdfPasswordRequiredException : PdfEngineException
{
    public PdfPasswordRequiredException() : base("该 PDF 已加密，需要输入打开密码。") { }
}

public sealed class PdfWrongPasswordException : PdfEngineException
{
    public PdfWrongPasswordException() : base("打开密码不正确，请重试。") { }
}

public sealed record PdfRectPt(double X, double Y, double Width, double Height);

/// <summary>
/// 当前 PDF 页面显示尺寸信息（考虑 CropBox 与页面旋转角），供阅读区左下角浮层与标题栏复用。
/// 与 macOS PageDimensionInfo 保持 1:1 语义一致。
/// </summary>
public sealed record PageDimensionInfo
{
    public double WidthPt { get; }
    public double HeightPt { get; }
    public double WidthMm { get; }
    public double HeightMm { get; }
    public double WidthInches { get; }
    public double HeightInches { get; }
    public string? PaperLabel { get; }
    public string OrientationLabel { get; }

    public PageDimensionInfo(double widthPt, double heightPt)
    {
        WidthPt = Math.Max(0, widthPt);
        HeightPt = Math.Max(0, heightPt);
        WidthInches = WidthPt / 72.0;
        HeightInches = HeightPt / 72.0;
        WidthMm = WidthPt * 25.4 / 72.0;
        HeightMm = HeightPt * 25.4 / 72.0;
        OrientationLabel = Math.Abs(WidthPt - HeightPt) < 1.0
            ? "方形"
            : (WidthPt > HeightPt ? "横向" : "纵向");
        PaperLabel = DetectStandardPaper(WidthMm, HeightMm);
    }

    public static PageDimensionInfo FromPageBox(double boxWidthPt, double boxHeightPt, int rotationDegrees)
    {
        var rot = ((rotationDegrees % 360) + 360) % 360;
        var swapped = rot is 90 or 270;
        return new PageDimensionInfo(
            swapped ? boxHeightPt : boxWidthPt,
            swapped ? boxWidthPt : boxHeightPt);
    }

    public string MmText => $"{WidthMm:F1} × {HeightMm:F1} mm";
    public string InchText => $"{WidthInches:F2} × {HeightInches:F2} in";
    public string PtText => $"{Math.Round(WidthPt):0} × {Math.Round(HeightPt):0} pt";
    public string BadgeText => PaperLabel is not null ? $"{PaperLabel} {OrientationLabel}" : OrientationLabel;

    private static string? DetectStandardPaper(double widthMm, double heightMm)
    {
        var shortSide = Math.Min(widthMm, heightMm);
        var longSide = Math.Max(widthMm, heightMm);
        (string Name, double Short, double Long)[] standards =
        [
            ("A3", 297.0, 420.0),
            ("A4", 210.0, 297.0),
            ("A5", 148.0, 210.0),
            ("A6", 105.0, 148.0),
            ("B5", 176.0, 250.0),
            ("Letter", 215.9, 279.4),
            ("Legal", 215.9, 355.6),
            ("Tabloid", 279.4, 431.8),
        ];

        foreach (var s in standards)
        {
            if (Math.Abs(shortSide - s.Short) <= 2.5 && Math.Abs(longSide - s.Long) <= 2.5)
            {
                return s.Name;
            }
        }

        return null;
    }
}

public sealed record DocumentSummary(
    string FilePath,
    int PageCount,
    PageDimensionInfo? FirstPageDimensions,
    long FileSizeBytes,
    bool IsEncrypted,
    bool IsLocked,
    string? Title,
    string? Author,
    string? Subject,
    IReadOnlyList<string> Keywords,
    string? Creator,
    string? Producer);

public sealed record ExtractedPageText(int PageIndex, string Text);

public sealed record SearchHit(
    int PageIndex,
    int CharacterOffset,
    int Length,
    string MatchedText,
    string Snippet,
    IReadOnlyList<PdfRectPt> Bounds,
    int OccurrenceIndex);

public enum ExportImageFormat
{
    Png,
    Jpeg
}

public sealed record ExportImageOptions(
    string OutputDirectory,
    double Dpi = 150,
    ExportImageFormat Format = ExportImageFormat.Png,
    double JpegQuality = 0.85,
    IReadOnlyList<int>? PageIndices = null,
    string? FileNamePrefix = null,
    bool TransparentBackground = false,
    bool Grayscale = false);

public sealed record ExportedImageResult(
    int PageIndex,
    string FilePath,
    int PixelWidth,
    int PixelHeight,
    long ByteSize);

public enum SplitMode
{
    EachPage,
    EveryN,
    Ranges
}

public sealed record SplitOptions(
    SplitMode Mode,
    string OutputDirectory,
    string? FileNamePrefix = null,
    int EveryN = 2,
    IReadOnlyList<IReadOnlyList<int>>? Ranges = null,
    bool CreateSubfolder = false,
    string? SubfolderName = null);

public enum CompressionPreset
{
    Lossless,
    Light,
    Balanced,
    Strong,
    Extreme
}

public static class CompressionPresetExtensions
{
    public static string DisplayName(this CompressionPreset preset) => preset switch
    {
        CompressionPreset.Lossless => "无损（仅优化结构）",
        CompressionPreset.Light => "轻度（清晰优先）",
        CompressionPreset.Balanced => "均衡（推荐）",
        CompressionPreset.Strong => "强力（体积优先）",
        CompressionPreset.Extreme => "极限（最小体积）",
        _ => preset.ToString()
    };

    public static string Detail(this CompressionPreset preset) => preset switch
    {
        CompressionPreset.Lossless => "不降采样、不重编码，保留可选中文本",
        CompressionPreset.Light => "约 150 DPI，JPEG 质量 0.85",
        CompressionPreset.Balanced => "约 120 DPI，JPEG 质量 0.72",
        CompressionPreset.Strong => "约 96 DPI，JPEG 质量 0.55",
        CompressionPreset.Extreme => "约 72 DPI，JPEG 质量 0.42，栅格化页面",
        _ => ""
    };

    public static double? RasterDpi(this CompressionPreset preset) => preset switch
    {
        CompressionPreset.Lossless => null,
        CompressionPreset.Light => 150,
        CompressionPreset.Balanced => 120,
        CompressionPreset.Strong => 96,
        CompressionPreset.Extreme => 72,
        _ => 120
    };

    public static double JpegQuality(this CompressionPreset preset) => preset switch
    {
        CompressionPreset.Lossless => 1.0,
        CompressionPreset.Light => 0.85,
        CompressionPreset.Balanced => 0.72,
        CompressionPreset.Strong => 0.55,
        CompressionPreset.Extreme => 0.42,
        _ => 0.72
    };

    public static CompressionPreset Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "lossless" => CompressionPreset.Lossless,
        "light" => CompressionPreset.Light,
        "balanced" => CompressionPreset.Balanced,
        "strong" => CompressionPreset.Strong,
        "extreme" => CompressionPreset.Extreme,
        _ => CompressionPreset.Balanced
    };
}

public sealed record CompressionRequest(
    string InputPath,
    string OutputPath,
    CompressionPreset Preset = CompressionPreset.Balanced,
    long? TargetBytes = null,
    bool KeepTextLayer = true,
    bool AllowRasterize = true,
    string? Password = null);

public sealed record CompressionResult(
    string OutputPath,
    long OriginalBytes,
    long CompressedBytes,
    CompressionPreset UsedPreset,
    int PageCount,
    bool ReachedTarget,
    string Note)
{
    public double Ratio => OriginalBytes > 0 ? (double)CompressedBytes / OriginalBytes : 1.0;
    public long SavedBytes => Math.Max(0, OriginalBytes - CompressedBytes);
    public double SavedPercent => (1.0 - Ratio) * 100.0;
}

public enum AnnotationColor
{
    Yellow,
    Green,
    Blue,
    Pink,
    Purple,
    Orange
}

public enum AnnotationKind
{
    Highlight,
    StickyNote,
    FreeText
}

public sealed record AnnotationSpec(
    AnnotationKind Kind,
    int PageIndex,
    PdfRectPt Rect,
    string Text,
    AnnotationColor Color = AnnotationColor.Yellow,
    double FontSize = 14);

public sealed record AnnotationInfo(
    int Index,
    int PageIndex,
    string Subtype,
    string Contents,
    PdfRectPt Rect);

public enum WatermarkLayout
{
    Center,
    Tiled,
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight
}

public sealed record WatermarkOptions(
    string Text,
    double FontSize = 60,
    byte ColorR = 220,
    byte ColorG = 45,
    byte ColorB = 45,
    double Opacity = 0.25,
    double RotationDegrees = -35,
    WatermarkLayout Layout = WatermarkLayout.Center);

public sealed record HeaderFooterOptions(
    string HeaderLeft = "",
    string HeaderCenter = "",
    string HeaderRight = "",
    string FooterLeft = "",
    string FooterCenter = "",
    string FooterRight = "",
    double FontSize = 10,
    byte ColorR = 90,
    byte ColorG = 90,
    byte ColorB = 90);

public sealed class BookmarkItem
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Title { get; set; } = string.Empty;
    public int PageIndex { get; set; }
    public List<BookmarkItem> Children { get; set; } = new();
}

public sealed record FormFieldInfo(
    string Id,
    string Name,
    string FieldType,
    string Value,
    int PageIndex,
    bool HasFieldName = true);

public sealed record ElementSizeItem(
    string Id,
    string Name,
    string Kind,
    long Bytes);

public sealed record DocumentMetadata(
    string Title = "",
    string Author = "",
    string Subject = "",
    IReadOnlyList<string>? Keywords = null,
    string Creator = "",
    string Producer = "");

public enum CropMode
{
    Hard,
    Box
}

public sealed record CropOptions(
    PdfRectPt Rect,
    IReadOnlyList<int>? PageIndices = null,
    CropMode Mode = CropMode.Hard);

public enum ContentFitMode
{
    Contain,
    Cover,
    Stretch,
    None
}

public enum ContentAlignment
{
    Center,
    TopLeft,
    TopCenter,
    TopRight,
    MiddleLeft,
    MiddleRight,
    BottomLeft,
    BottomCenter,
    BottomRight
}

public enum PageSizePreset
{
    Original,
    A4,
    A3,
    A5,
    Letter,
    Legal,
    Custom
}

public enum PageOrientationOverride
{
    Portrait,
    Landscape
}

public sealed record ResizeOptions(
    PageSizePreset TargetPreset = PageSizePreset.A4,
    double? CustomWidthPt = null,
    double? CustomHeightPt = null,
    bool ScaleContent = true,
    double Margin = 0,
    bool KeepOrientation = true,
    PageOrientationOverride? Orientation = null,
    ContentFitMode Fit = ContentFitMode.Contain,
    ContentAlignment Alignment = ContentAlignment.Center,
    int ExtraRotationDegrees = 0);

public sealed record NUpOptions(
    int Columns = 2,
    int Rows = 2,
    double PaperWidthPt = 595.28,
    double PaperHeightPt = 841.89,
    bool Landscape = false,
    double Gap = 8,
    double Margin = 24,
    bool DrawBorder = true,
    bool ShowPageNumbers = false,
    bool DrawCropMarks = false,
    bool DrawRegistration = false,
    bool AutoRotate = false,
    IReadOnlyList<int>? PageIndices = null);

public sealed record BookletOptions(
    double PaperWidthPt = 595.28,
    double PaperHeightPt = 841.89,
    bool Landscape = true,
    double Gap = 0,
    double Margin = 0,
    bool DrawBorder = false,
    int PerSheet = 2,
    bool DrawFoldLine = false,
    bool DrawCropMarks = false,
    bool DrawRegistration = false,
    bool AutoRotate = false,
    IReadOnlyList<int>? PageIndices = null);

public sealed record PosterOptions(
    double Scale = 2.0,
    int? Columns = null,
    int? Rows = null,
    double? TileWidthPt = null,
    double? TileHeightPt = null,
    double Overlap = 0,
    bool DrawBorder = true);

public sealed record PosterResult(int Columns, int Rows, int PageCount);

public enum ColorConvertMode
{
    Grayscale,
    Invert,
    Adjust,
    Cmyk
}

public sealed record ColorConvertOptions(
    ColorConvertMode Mode = ColorConvertMode.Grayscale,
    double Brightness = 0,
    double Contrast = 1,
    double Saturation = 1,
    double Dpi = 150);

public sealed record RepairResult(string OutputPath, int PageCount, string Method, string Note);

public sealed record PageDifference(
    int PageIndex,
    double DifferenceRatio,
    string Status,
    string TextSummary,
    int LeftPixelWidth,
    int LeftPixelHeight,
    int RightPixelWidth,
    int RightPixelHeight)
{
    public string PercentText => $"{DifferenceRatio * 100.0:F2}%";
}

public sealed record CompareResult(
    int LeftPageCount,
    int RightPageCount,
    IReadOnlyList<PageDifference> Differences,
    int IdenticalPages,
    int ChangedPages,
    int TotalPages);

public sealed record ImportDocumentOptions(
    double PageWidthPt = 595.28,
    double PageHeightPt = 841.89,
    bool Landscape = false,
    double Margin = 56,
    double FontSize = 14,
    bool ShowPageNumbers = true);

public enum WordExportStrategy
{
    Editable,
    LayoutPreserving
}

public sealed record ExtractEmbeddedImagesOptions(
    ExportImageFormat Format = ExportImageFormat.Png,
    double JpegQuality = 0.9,
    int MinPixelSize = 16,
    bool Deduplicate = true);

public sealed record ExtractedEmbeddedImage(
    int PageIndex,
    string FilePath,
    int PixelWidth,
    int PixelHeight,
    long ByteSize);

public enum WorkflowStepKind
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
    ExportWordEditable
}

public sealed record WorkflowStep(
    WorkflowStepKind Kind,
    CompressionPreset CompressPreset = CompressionPreset.Balanced,
    long? TargetBytes = null,
    string WatermarkText = "机密",
    double WatermarkOpacity = 0.25,
    WatermarkLayout WatermarkLayout = WatermarkLayout.Tiled,
    string Header = "|{title}|",
    string Footer = "|{page}/{pages}|",
    string MetaTitle = "",
    string MetaAuthor = "",
    string MetaSubject = "",
    string MetaKeywords = "",
    ExportImageFormat ImageFormat = ExportImageFormat.Png,
    double ImageDpi = 150)
{
    public string DisplayTitle => Kind switch
    {
        WorkflowStepKind.Compress => $"压缩（{CompressPreset.DisplayName()}）",
        WorkflowStepKind.Watermark => $"水印：{WatermarkText}",
        WorkflowStepKind.HeaderFooter => "页眉页脚",
        WorkflowStepKind.SetMetadata => "修改文档属性",
        WorkflowStepKind.Grayscale => "转为灰度",
        WorkflowStepKind.Invert => "反色",
        WorkflowStepKind.Flatten => "拍平批注与表单",
        WorkflowStepKind.Ocr => "OCR 可搜索文本",
        WorkflowStepKind.ExportImages => $"导出图片（{(ImageFormat == ExportImageFormat.Png ? "PNG" : "JPG")} {(int)ImageDpi}DPI）",
        WorkflowStepKind.ExportWordEditable => "导出可编辑 Word（RTF）",
        _ => Kind.ToString()
    };
}

public sealed record WorkflowResult(
    string FinalPath,
    IReadOnlyList<string> ProducedFiles,
    IReadOnlyList<string> Log);

public static class PageRangeParser
{
    /// <summary>解析 1-based 页码列表（如 "1-3,5"）为去重前的 0-based 列表。</summary>
    public static List<int> ParseIndices(string? spec)
    {
        var result = new List<int>();
        if (string.IsNullOrWhiteSpace(spec))
        {
            return result;
        }

        var parts = spec.Split([',', '，', ';', '；'], StringSplitOptions.RemoveEmptyEntries);
        foreach (var raw in parts)
        {
            var t = raw.Trim();
            if (t.Contains('-'))
            {
                var nums = t.Split('-', StringSplitOptions.RemoveEmptyEntries);
                if (nums.Length == 2
                    && int.TryParse(nums[0].Trim(), out var a)
                    && int.TryParse(nums[1].Trim(), out var b)
                    && a >= 1 && b >= a)
                {
                    for (var p = a; p <= b; p++)
                    {
                        result.Add(p - 1);
                    }
                }
            }
            else if (int.TryParse(t, out var single) && single >= 1)
            {
                result.Add(single - 1);
            }
        }

        return result;
    }

    /// <summary>解析拆分用页范围分组（如 "1-3, 5, 7-9" -> [[0,1,2], [4], [6,7,8]]），非法输入抛出明确提示。</summary>
    public static List<IReadOnlyList<int>> ParseRangeGroups(string? spec, int? maxPages = null)
    {
        if (string.IsNullOrWhiteSpace(spec))
        {
            throw new PdfEngineException("请输入页码范围（例如：1-3,5,7-9）。");
        }

        var groups = new List<IReadOnlyList<int>>();
        var parts = spec.Split([',', '，', ';', '；'], StringSplitOptions.RemoveEmptyEntries);
        foreach (var raw in parts)
        {
            var t = raw.Trim();
            if (string.IsNullOrEmpty(t))
            {
                continue;
            }

            if (t.Contains('-'))
            {
                var nums = t.Split('-', StringSplitOptions.None);
                if (nums.Length != 2
                    || !int.TryParse(nums[0].Trim(), out var start)
                    || !int.TryParse(nums[1].Trim(), out var end)
                    || start < 1 || end < start)
                {
                    throw new PdfEngineException($"页码范围格式无效：「{t}」（示例：1-3,5）");
                }

                if (maxPages.HasValue && end > maxPages.Value)
                {
                    throw new PdfEngineException($"页码 {end} 超出文档总页数（{maxPages.Value} 页）。");
                }

                var g = new List<int>();
                for (var p = start; p <= end; p++)
                {
                    g.Add(p - 1);
                }
                groups.Add(g);
            }
            else
            {
                if (!int.TryParse(t, out var page) || page < 1)
                {
                    throw new PdfEngineException($"页码无效：「{t}」");
                }

                if (maxPages.HasValue && page > maxPages.Value)
                {
                    throw new PdfEngineException($"页码 {page} 超出文档总页数（{maxPages.Value} 页）。");
                }

                groups.Add([page - 1]);
            }
        }

        if (groups.Count == 0)
        {
            throw new PdfEngineException("未解析到有效的页码范围。");
        }

        return groups;
    }
}

public static class ByteSizeFormatter
{
    public static string Format(long bytes)
    {
        if (bytes < 0) bytes = 0;
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{bytes / 1024.0:F1} KB";
        if (bytes < 1024L * 1024 * 1024) return $"{bytes / (1024.0 * 1024.0):F2} MB";
        return $"{bytes / (1024.0 * 1024.0 * 1024.0):F2} GB";
    }

    public static long? ParseBytes(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim().Replace(" ", "").ToUpperInvariant();
        if (s.EndsWith("MB", StringComparison.Ordinal) && double.TryParse(s[..^2], out var mb) && mb > 0)
        {
            return (long)(mb * 1024 * 1024);
        }
        if (s.EndsWith("KB", StringComparison.Ordinal) && double.TryParse(s[..^2], out var kb) && kb > 0)
        {
            return (long)(kb * 1024);
        }
        if (long.TryParse(s, out var b) && b > 0)
        {
            return b;
        }
        return null;
    }
}

public static class OutputNaming
{
    private static readonly HashSet<string> SupportedImageExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".bmp", ".gif", ".tif", ".tiff", ".ico", ".avif"
    };

    public static bool IsSupportedImage(string path) =>
        SupportedImageExts.Contains(Path.GetExtension(path));

    public static bool IsPdf(string path) =>
        Path.GetExtension(path).Equals(".pdf", StringComparison.OrdinalIgnoreCase);

    public static string UniqueFilePath(string directory, string baseName, string extensionWithoutDot)
    {
        Directory.CreateDirectory(directory);
        var ext = extensionWithoutDot.TrimStart('.');
        var candidate = Path.Combine(directory, $"{baseName}.{ext}");
        if (!File.Exists(candidate))
        {
            return candidate;
        }

        for (var i = 2; i < 10000; i++)
        {
            var next = Path.Combine(directory, $"{baseName} {i}.{ext}");
            if (!File.Exists(next))
            {
                return next;
            }
        }

        return Path.Combine(directory, $"{baseName}-{Guid.NewGuid():N}.{ext}");
    }

    public static string UniqueBasedOn(string sourcePath, string suffix, string? overrideDirectory = null, string ext = "pdf")
    {
        var dir = overrideDirectory ?? Path.GetDirectoryName(sourcePath) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        var name = Path.GetFileNameWithoutExtension(sourcePath);
        return UniqueFilePath(dir, name + suffix, ext);
    }

    public static string UniqueDirectory(string parentDir, string folderName)
    {
        Directory.CreateDirectory(parentDir);
        var safe = Regex.Replace(folderName, @"[<>:""/\\|?*]", "_").Trim();
        if (string.IsNullOrEmpty(safe)) safe = "GerbeePDF-输出";
        var candidate = Path.Combine(parentDir, safe);
        if (!Directory.Exists(candidate))
        {
            Directory.CreateDirectory(candidate);
            return candidate;
        }

        for (var i = 2; i < 10000; i++)
        {
            var next = Path.Combine(parentDir, $"{safe} {i}");
            if (!Directory.Exists(next))
            {
                Directory.CreateDirectory(next);
                return next;
            }
        }

        var fallback = Path.Combine(parentDir, $"{safe}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(fallback);
        return fallback;
    }
}
