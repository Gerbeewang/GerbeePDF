// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Markup;
using System.Windows.Media;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using UglyToad.PdfPig.Content;
using UglyToad.PdfPig.Graphics.Colors;
using UglyToad.PdfPig.Util;
using PdfPigDocument = UglyToad.PdfPig.PdfDocument;
using PdfPigParsingOptions = UglyToad.PdfPig.ParsingOptions;

namespace GerbeePDF.Core;

public enum FontMatchQuality
{
    Exact,
    Approximate
}

public static class FontMatchQualityExtensions
{
    public static string DisplayBadge(this FontMatchQuality quality) => quality switch
    {
        FontMatchQuality.Exact => "完美匹配",
        FontMatchQuality.Approximate => "近似匹配",
        _ => "近似匹配"
    };
}

public sealed record FontMatchResult(
    string RawPdfBaseFont,
    string CleanPdfFontName,
    string MatchedFamilyName,
    string MatchedDisplayName,
    FontMatchQuality Quality,
    string Reason,
    bool IsBold,
    bool IsItalic,
    bool IsMonospace,
    bool IsSerif);

public sealed record SystemFontFamilyOption(
    string FamilyName,
    string DisplayName,
    bool IsRecommended);

public sealed record PdfFontDescriptorHint(
    string BaseFont,
    int? Flags,
    double? ItalicAngle,
    int? FontWeight);

public sealed class EditableTextBlock
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public int PageIndex { get; init; }
    public string OriginalText { get; init; } = string.Empty;
    private string _editedText = string.Empty;
    private List<int>? _currentToOriginalUtf16;

    /// <summary>直接赋值仅用于兼容既有调用；交互编辑必须用 ReplaceTextInUtf16Range 保留重复字的真实位置。</summary>
    public string EditedText
    {
        get => _editedText;
        set
        {
            value ??= string.Empty;
            if (string.Equals(value, _editedText, StringComparison.Ordinal)) return;
            _editedText = value;
            _currentToOriginalUtf16 = null;
        }
    }

    /// <summary>左上角原点显示坐标（pt，与 WPF Canvas / PDFsharp XGraphics 对齐）。</summary>
    public PdfRectPt OriginalBoundsDisplay { get; init; } = new(0, 0, 120, 20);
    public PdfRectPt EditedBoundsDisplay { get; set; } = new(0, 0, 120, 20);

    public string OriginalPdfFontName { get; init; } = string.Empty;
    public FontMatchResult FontMatch { get; init; } = null!;
    public string SelectedFamilyName { get; set; } = "Segoe UI";
    public bool IsBold { get; set; }
    public bool IsItalic { get; set; }

    public double OriginalFontSize { get; init; } = 14.0;
    public double FontSize { get; set; } = 14.0;

    /// <summary>RGBA [0..1] x 4。</summary>
    public double[] OriginalColorRgba { get; init; } = [0, 0, 0, 1];
    public double[] ColorRgba { get; set; } = [0, 0, 0, 1];

    /// <summary>背景遮盖色（自动采样或用户手选），RGBA [0..1] x 4。</summary>
    public double[] OriginalBackgroundColorRgba { get; init; } = [1, 1, 1, 1];
    public double[]? BackgroundColorRgba { get; set; } = [1, 1, 1, 1];

    public bool IsNewBlock { get; init; }
    public bool IsDeleted { get; set; }

    /// <summary>是否来自扫描页 / 扫描区域 OCR 识别（Issue #36）。</summary>
    public bool IsScannedBlock { get; init; }
    public double? OcrConfidence { get; init; }
    /// <summary>原基线距页面顶部距离（显示坐标 pt，左上角原点）。</summary>
    public double OriginalBaselineYFromTop { get; set; }
    /// <summary>原墨迹左边缘 X（显示坐标 pt）。</summary>
    public double OriginalInkLeftX { get; set; }
    public double CharacterSpacing { get; set; }
    public double OriginalCharacterSpacing { get; set; }
    /// <summary>扫描行微倾斜角（弧度，顺时针为正，范围约 ±3.5°）。</summary>
    public double SkewAngleRadians { get; set; }
    public double BackgroundComplexity { get; init; }
    public PdfRectPt? ErasePatchRect { get; set; }
    /// <summary>OCR 字符级显示坐标框（与 OriginalText 逐字符对齐，用于纯删除局部擦除）。</summary>
    public IReadOnlyList<PdfRectPt> OcrCharBoundsDisplay { get; init; } = Array.Empty<PdfRectPt>();

    public bool NeedsManualReview =>
        (OcrConfidence.HasValue && OcrConfidence.Value < 0.65) || BackgroundComplexity > 0.35;

    private bool HasUnchangedStyleAndBounds =>
        Math.Abs(CharacterSpacing - OriginalCharacterSpacing) <= 0.1
        && Math.Abs(FontSize - OriginalFontSize) <= 0.25
        && Math.Abs(EditedBoundsDisplay.X - OriginalBoundsDisplay.X) <= 0.5
        && Math.Abs(EditedBoundsDisplay.Y - OriginalBoundsDisplay.Y) <= 0.5
        && Math.Abs(EditedBoundsDisplay.Width - OriginalBoundsDisplay.Width) <= 0.5
        && Math.Abs(EditedBoundsDisplay.Height - OriginalBoundsDisplay.Height) <= 0.5
        && ColorsClose(ColorRgba, OriginalColorRgba)
        && (string.Equals(SelectedFamilyName, FontMatch.MatchedFamilyName, StringComparison.OrdinalIgnoreCase)
            || string.Equals(SelectedFamilyName, OriginalPdfFontName, StringComparison.OrdinalIgnoreCase))
        && IsBold == FontMatch.IsBold
        && IsItalic == FontMatch.IsItalic;

    /// <summary>未改、仅删（含整行清空）且样式/位置未变时，不重绘任何存活扫描字像素。</summary>
    public bool PreservesScannedPixels => IsScannedBlock && !IsNewBlock && HasUnchangedStyleAndBounds
        && TryGetCurrentToOriginalUtf16(out _);

    public bool IsPureDeletionEdit => PreservesScannedPixels && (IsDeleted
        || !string.Equals(EditedText, OriginalText, StringComparison.Ordinal));

    /// <summary>实际 UTF16 替换；拒绝拆开 surrogate、组合字符或 ZWJ grapheme。返回 false 时不改草稿。</summary>
    public bool ReplaceTextInUtf16Range(int start, int length, string replacement)
    {
        replacement ??= string.Empty;
        if (start < 0 || length < 0 || start > EditedText.Length - length
            || !IsTextElementBoundary(EditedText, start) || !IsTextElementBoundary(EditedText, start + length))
            return false;

        if (length == replacement.Length && string.Equals(EditedText.Substring(start, length), replacement, StringComparison.Ordinal))
            return true;

        TryGetCurrentToOriginalUtf16(out var previousMap);
        var nextMap = previousMap is null ? Enumerable.Repeat(-1, EditedText.Length).ToList() : new List<int>(previousMap);
        nextMap.RemoveRange(start, length);
        nextMap.InsertRange(start, Enumerable.Repeat(-1, replacement.Length));
        _editedText = EditedText.Remove(start, length).Insert(start, replacement);
        _currentToOriginalUtf16 = nextMap;
        IsDeleted = false;
        return true;
    }

    /// <summary>当前每个 UTF16 单元的原扫描框（纯删保持空洞；重绘模式由统一排版计算）。</summary>
    public IReadOnlyList<PdfRectPt> CurrentCharacterBoundsDisplay
    {
        get
        {
            if (PreservesScannedPixels && TryGetCurrentToOriginalUtf16(out var map) && map is not null && HasValidOriginalCharacterBounds)
                return map.Select(i => OcrCharBoundsDisplay[i]).ToArray();
            return ScannedTextEditSupport.LayoutCurrentCharacterBounds(this);
        }
    }

    public IReadOnlyList<PdfRectPt> CharBoundsForRange(int start, int length)
    {
        if (start < 0 || length < 0 || start > EditedText.Length - length) return Array.Empty<PdfRectPt>();
        return CurrentCharacterBoundsDisplay.Skip(start).Take(length).Distinct().ToArray();
    }

    public int NearestUtf16InsertionIndex(double displayX, double displayY)
    {
        var boxes = CurrentCharacterBoundsDisplay;
        var starts = StringInfo.ParseCombiningCharacters(EditedText);
        if (starts.Length == 0 || boxes.Count != EditedText.Length) return 0;
        double bestDistance = double.MaxValue;
        int bestIndex = 0;
        foreach (var start in starts)
        {
            var box = boxes[start];
            int end = NextTextElementBoundary(EditedText, start);
            double dy = displayY < box.Y ? box.Y - displayY : Math.Max(0, displayY - box.Y - box.Height);
            foreach (var (x, index) in new[] { (box.X, start), (box.X + box.Width, end) })
            {
                double distance = Math.Abs(displayX - x) + dy * 2;
                if (distance < bestDistance) { bestDistance = distance; bestIndex = index; }
            }
        }
        return bestIndex;
    }

    internal bool HasValidOriginalCharacterBounds => OcrCharBoundsDisplay.Count == OriginalText.Length
        && OcrCharBoundsDisplay.All(b => double.IsFinite(b.X) && double.IsFinite(b.Y)
            && double.IsFinite(b.Width) && double.IsFinite(b.Height) && b.Width >= 0 && b.Height > 0);

    internal bool TryGetCurrentToOriginalUtf16(out List<int>? map)
    {
        if (_currentToOriginalUtf16 is null)
        {
            if (string.Equals(OriginalText, EditedText, StringComparison.Ordinal))
                _currentToOriginalUtf16 = Enumerable.Range(0, OriginalText.Length).ToList();
            else
                _currentToOriginalUtf16 = ScannedTextEditSupport.TryMapUnambiguousDeletion(OriginalText, EditedText)
                    ?? Enumerable.Repeat(-1, EditedText.Length).ToList();
        }
        map = _currentToOriginalUtf16;
        int previous = -1;
        foreach (int index in map)
        {
            if (index <= previous || index >= OriginalText.Length) return false;
            previous = index;
        }
        return map.Count == EditedText.Length;
    }

    internal IReadOnlyList<(int Start, int End)> GetDeletedOriginalUtf16Ranges()
    {
        if (IsDeleted) return OriginalText.Length == 0 ? [] : [(0, OriginalText.Length)];
        if (!TryGetCurrentToOriginalUtf16(out var map) || map is null) return [];
        var retained = map.ToHashSet();
        var ranges = new List<(int, int)>();
        int start = -1;
        for (int i = 0; i <= OriginalText.Length; i++)
        {
            bool deleted = i < OriginalText.Length && !retained.Contains(i);
            if (deleted && start < 0) start = i;
            if (!deleted && start >= 0) { ranges.Add((start, i)); start = -1; }
        }
        return ranges;
    }

    public static bool IsTextElementBoundary(string text, int index) => index == text.Length
        || (index >= 0 && Array.BinarySearch(StringInfo.ParseCombiningCharacters(text), index) >= 0);

    public static int PreviousTextElementBoundary(string text, int index) =>
        StringInfo.ParseCombiningCharacters(text).LastOrDefault(i => i < index);

    public static int NextTextElementBoundary(string text, int index) =>
        StringInfo.ParseCombiningCharacters(text).FirstOrDefault(i => i > index, text.Length);

    public IReadOnlyList<PdfRectPt> GetPureDeletionPatchRects(double pageWidthPt, double pageHeightPt) =>
        ScannedTextEditSupport.ComputePureDeletionPatchRects(this, pageWidthPt, pageHeightPt);

    public bool IsModified
    {
        get
        {
            if (IsNewBlock)
            {
                return !IsDeleted && !string.IsNullOrWhiteSpace(EditedText);
            }

            if (IsDeleted)
            {
                return true;
            }

            if (!string.Equals(EditedText, OriginalText, StringComparison.Ordinal)
                || (IsScannedBlock && !TryGetCurrentToOriginalUtf16(out _)))
            {
                // 同字删后再填仍是新字符；仅文字相等不能视为恢复原扫描像素身份。
                return true;
            }

            return !HasUnchangedStyleAndBounds;
        }
    }

    public void ResetToOriginal()
    {
        EditedText = OriginalText;
        _currentToOriginalUtf16 = Enumerable.Range(0, OriginalText.Length).ToList();
        EditedBoundsDisplay = OriginalBoundsDisplay;
        SelectedFamilyName = FontMatch.MatchedFamilyName;
        IsBold = FontMatch.IsBold;
        IsItalic = FontMatch.IsItalic;
        FontSize = OriginalFontSize;
        ColorRgba = [.. OriginalColorRgba];
        BackgroundColorRgba = [.. OriginalBackgroundColorRgba];
        CharacterSpacing = OriginalCharacterSpacing;
        IsDeleted = false;
    }

    /// <summary>深拷贝草稿块（保留 Id 以便撤销后选中态与修复贴片缓存仍匹配）。</summary>
    public EditableTextBlock CloneForDraft()
    {
        return new EditableTextBlock
        {
            Id = Id,
            PageIndex = PageIndex,
            OriginalText = OriginalText,
            EditedText = EditedText,
            OriginalBoundsDisplay = OriginalBoundsDisplay,
            EditedBoundsDisplay = EditedBoundsDisplay,
            OriginalPdfFontName = OriginalPdfFontName,
            FontMatch = FontMatch,
            SelectedFamilyName = SelectedFamilyName,
            IsBold = IsBold,
            IsItalic = IsItalic,
            OriginalFontSize = OriginalFontSize,
            FontSize = FontSize,
            OriginalColorRgba = [.. OriginalColorRgba],
            ColorRgba = [.. ColorRgba],
            OriginalBackgroundColorRgba = [.. OriginalBackgroundColorRgba],
            BackgroundColorRgba = BackgroundColorRgba is null ? null : [.. BackgroundColorRgba],
            IsNewBlock = IsNewBlock,
            IsDeleted = IsDeleted,
            IsScannedBlock = IsScannedBlock,
            OcrConfidence = OcrConfidence,
            OriginalBaselineYFromTop = OriginalBaselineYFromTop,
            OriginalInkLeftX = OriginalInkLeftX,
            CharacterSpacing = CharacterSpacing,
            OriginalCharacterSpacing = OriginalCharacterSpacing,
            SkewAngleRadians = SkewAngleRadians,
            BackgroundComplexity = BackgroundComplexity,
            ErasePatchRect = ErasePatchRect,
            OcrCharBoundsDisplay = OcrCharBoundsDisplay.ToArray(),
            _currentToOriginalUtf16 = _currentToOriginalUtf16 is null ? null : new List<int>(_currentToOriginalUtf16)
        };
    }

    private static bool ColorsClose(double[]? a, double[]? b)
    {
        if (a is null || b is null || a.Length < 4 || b.Length < 4) return false;
        return Math.Abs(a[0] - b[0]) < 0.015
            && Math.Abs(a[1] - b[1]) < 0.015
            && Math.Abs(a[2] - b[2]) < 0.015
            && Math.Abs(a[3] - b[3]) < 0.015;
    }
}

/// <summary>
/// Windows 系统字体智能匹配引擎（剥离 Subset 前缀 -> 直连/别名 -> 跨平台 CJK/Serif/Mono 近似匹配 + 字形缺字校验）。
/// </summary>
public static class WindowsFontMatcher
{
    private static readonly XmlLanguage ZhCnLang = XmlLanguage.GetLanguage("zh-cn");
    private static readonly XmlLanguage EnUsLang = XmlLanguage.GetLanguage("en-us");

    private sealed record CrossPlatformRule(string[] Tokens, string[] WindowsCandidates, bool IsCjk);

    private static readonly CrossPlatformRule[] CrossPlatformEquivalents =
    [
        // 中文字体（macOS / Linux / Office -> Windows 原生对应体）
        new(["pingfang", "hiragino", "stheiti", "heitisc", "notosanscjk", "sourcehansans", "思源黑体", "alibaba", "harmonyos", "wenquanyi"],
            ["Microsoft YaHei", "DengXian", "SimHei"], true),
        new(["songti", "stsong", "simsun", "nsimsun", "notoserifcjk", "sourcehanserif", "思源宋体", "fzshusong", "宋体", "新宋体"],
            ["SimSun", "NSimSun", "FangSong"], true),
        new(["kaiti", "stkaiti", "dfkai", "fzkai", "楷体"],
            ["KaiTi", "STKaiti", "FangSong"], true),
        new(["fangsong", "stfangsong", "fzfangsong", "仿宋"],
            ["FangSong", "SimSun"], true),
        // 西文等宽字体
        new(["menlo", "sfmono", "monaco", "firacode", "jetbrains", "cascadia", "consolas", "dejavusansmono", "liberationmono", "inconsolata", "sourcecodepro", "ubuntumono", "hack", "courier"],
            ["Consolas", "Courier New", "Lucida Console"], false),
        // 西文衬线字体
        new(["georgia", "times", "cambria", "caladea", "garamond", "palatino", "baskerville", "minion", "caslon", "century", "liberationserif", "dejavuserif", "notoserif"],
            ["Times New Roman", "Georgia", "Cambria", "Palatino Linotype"], false),
        // 西文无衬线字体
        new(["sfpro", "helvetica", "helveticaneue", "arial", "calibri", "segoeui", "carlito", "roboto", "opensans", "lato", "inter", "notosans", "sourcesans", "tahoma", "verdana", "trebuchet", "liberationsans", "dejavusans"],
            ["Segoe UI", "Arial", "Calibri", "Tahoma"], false),
    ];

    private static readonly Dictionary<string, string[]> ExactAliases = new(StringComparer.OrdinalIgnoreCase)
    {
        ["times-roman"] = ["Times New Roman", "Georgia"],
        ["times-bold"] = ["Times New Roman", "Georgia"],
        ["times-italic"] = ["Times New Roman", "Georgia"],
        ["times-bolditalic"] = ["Times New Roman", "Georgia"],
        ["timesnewroman"] = ["Times New Roman"],
        ["timesnewromanpsmt"] = ["Times New Roman"],
        ["arial"] = ["Arial"],
        ["arialmt"] = ["Arial"],
        ["helvetica"] = ["Arial", "Segoe UI"],
        ["courier"] = ["Courier New", "Consolas"],
        ["couriernew"] = ["Courier New", "Consolas"],
        ["couriernewpsmt"] = ["Courier New", "Consolas"],
        ["microsoftyahei"] = ["Microsoft YaHei", "DengXian"],
        ["msyh"] = ["Microsoft YaHei"],
        ["dengxian"] = ["DengXian"],
        ["simsun"] = ["SimSun"],
        ["nsimsun"] = ["NSimSun", "SimSun"],
        ["simhei"] = ["SimHei"],
        ["kaiti"] = ["KaiTi"],
        ["fangsong"] = ["FangSong"],
        ["segoeui"] = ["Segoe UI"],
        ["calibri"] = ["Calibri"],
        ["cambria"] = ["Cambria"],
        ["consolas"] = ["Consolas"],
        ["georgia"] = ["Georgia"],
        ["verdana"] = ["Verdana"],
        ["tahoma"] = ["Tahoma"],
    };

    private static readonly HashSet<string> ExcludedSymbolFamilies = new(StringComparer.OrdinalIgnoreCase)
    {
        "Wingdings", "Wingdings 2", "Wingdings 3", "Webdings", "Symbol", "Marlett",
        "HoloLens MDL2 Assets", "Segoe MDL2 Assets", "Segoe Fluent Icons"
    };

    private static List<SystemFontFamilyOption>? _cachedOptions;
    private static readonly object CacheSync = new();

    public static string StripSubsetPrefix(string rawName)
    {
        var s = (rawName ?? string.Empty).Trim().TrimStart('/');
        var plusIdx = s.IndexOf('+');
        if (plusIdx == 6 && s[..6].All(c => c is >= 'A' and <= 'Z'))
        {
            return s[(plusIdx + 1)..];
        }
        return s;
    }

    public static FontMatchResult Match(
        string? pdfFontName,
        PdfFontDescriptorHint? hint = null,
        string sampleText = "")
    {
        var raw = (pdfFontName ?? string.Empty).Trim();
        var clean = StripSubsetPrefix(raw);
        var lower = clean.ToLowerInvariant();
        var compact = lower.Replace(" ", "", StringComparison.Ordinal)
            .Replace("-", "", StringComparison.Ordinal)
            .Replace("_", "", StringComparison.Ordinal)
            .Replace(",", "", StringComparison.Ordinal);

        var flags = hint?.Flags ?? 0;
        var isBold = lower.Contains("bold", StringComparison.Ordinal)
            || lower.Contains("black", StringComparison.Ordinal)
            || lower.Contains("heavy", StringComparison.Ordinal)
            || lower.Contains("semibold", StringComparison.Ordinal)
            || lower.Contains("-bd", StringComparison.Ordinal)
            || (flags & (1 << 18)) != 0
            || (hint?.FontWeight ?? 0) >= 600;

        var isItalic = lower.Contains("italic", StringComparison.Ordinal)
            || lower.Contains("oblique", StringComparison.Ordinal)
            || (flags & (1 << 6)) != 0
            || Math.Abs(hint?.ItalicAngle ?? 0) > 1.0;

        var isMono = lower.Contains("mono", StringComparison.Ordinal)
            || lower.Contains("courier", StringComparison.Ordinal)
            || lower.Contains("consolas", StringComparison.Ordinal)
            || lower.Contains("menlo", StringComparison.Ordinal)
            || lower.Contains("code", StringComparison.Ordinal)
            || (flags & (1 << 0)) != 0;

        var isSerif = !isMono && (
            lower.Contains("serif", StringComparison.Ordinal)
            || lower.Contains("times", StringComparison.Ordinal)
            || lower.Contains("song", StringComparison.Ordinal)
            || lower.Contains("宋体", StringComparison.Ordinal)
            || lower.Contains("fangsong", StringComparison.Ordinal)
            || lower.Contains("georgia", StringComparison.Ordinal)
            || lower.Contains("cambria", StringComparison.Ordinal)
            || lower.Contains("palatino", StringComparison.Ordinal)
            || lower.Contains("garamond", StringComparison.Ordinal)
            || (flags & (1 << 1)) != 0);

        var hasCjk = ContainsCjk(sampleText)
            || lower.Contains("pingfang", StringComparison.Ordinal)
            || lower.Contains("song", StringComparison.Ordinal)
            || lower.Contains("kai", StringComparison.Ordinal)
            || lower.Contains("hei", StringComparison.Ordinal)
            || lower.Contains("yahei", StringComparison.Ordinal)
            || lower.Contains("deng", StringComparison.Ordinal)
            || lower.Contains("simsun", StringComparison.Ordinal)
            || lower.Contains("cjk", StringComparison.Ordinal);

        // 1. 直接按规范名 / 别名完美匹配本机已安装字体
        var exactCandidates = new List<string>();
        if (!string.IsNullOrEmpty(clean))
        {
            exactCandidates.Add(clean);
            var sepIdx = clean.IndexOfAny(['-', ',', '_']);
            if (sepIdx > 0)
            {
                exactCandidates.Add(clean[..sepIdx]);
            }
        }
        if (ExactAliases.TryGetValue(compact, out var aliasList))
        {
            exactCandidates.AddRange(aliasList);
        }

        foreach (var cand in exactCandidates.Where(c => !string.IsNullOrWhiteSpace(c)).Distinct(StringComparer.OrdinalIgnoreCase))
        {
            var fam = WindowsCjkFontResolver.FindWpfFontFamily(cand);
            if (fam is not null && CanRenderFamily(fam, isBold, isItalic, sampleText))
            {
                var canonical = CanonicalFamilyName(fam);
                var disp = LocalizedDisplayName(fam);
                return new FontMatchResult(
                    RawPdfBaseFont: string.IsNullOrEmpty(raw) ? clean : raw,
                    CleanPdfFontName: string.IsNullOrEmpty(clean) ? canonical : clean,
                    MatchedFamilyName: canonical,
                    MatchedDisplayName: disp,
                    Quality: FontMatchQuality.Exact,
                    Reason: $"系统已安装原字体（{disp}）",
                    IsBold: isBold,
                    IsItalic: isItalic,
                    IsMonospace: isMono,
                    IsSerif: isSerif);
            }
        }

        // 2. 系统未安装：按跨平台映射表 + CJK/Monospace/Serif/Sans 风格挑近似字体
        FontFamily? approxFam = null;
        foreach (var rule in CrossPlatformEquivalents)
        {
            if (!rule.Tokens.Any(tok => compact.Contains(tok, StringComparison.Ordinal)))
            {
                continue;
            }
            if (hasCjk && !rule.IsCjk)
            {
                continue;
            }

            foreach (var cand in rule.WindowsCandidates)
            {
                var fam = WindowsCjkFontResolver.FindWpfFontFamily(cand);
                if (fam is not null && CanRenderFamily(fam, isBold, isItalic, sampleText))
                {
                    approxFam = fam;
                    break;
                }
            }
            if (approxFam is not null) break;
        }

        if (approxFam is null)
        {
            string[] fallbacks = hasCjk
                ? (isSerif
                    ? ["SimSun", "FangSong", "DengXian", "Microsoft YaHei", "Segoe UI"]
                    : lower.Contains("kai", StringComparison.Ordinal) || lower.Contains("楷", StringComparison.Ordinal)
                        ? ["KaiTi", "FangSong", "DengXian", "Microsoft YaHei"]
                        : ["Microsoft YaHei", "DengXian", "SimHei", "SimSun", "Segoe UI"])
                : (isMono
                    ? ["Consolas", "Courier New", "Lucida Console", "Segoe UI"]
                    : (isSerif
                        ? ["Times New Roman", "Georgia", "Cambria", "Segoe UI"]
                        : ["Segoe UI", "Arial", "Calibri", "Tahoma"]));

            foreach (var cand in fallbacks)
            {
                var fam = WindowsCjkFontResolver.FindWpfFontFamily(cand);
                if (fam is not null && CanRenderFamily(fam, isBold, isItalic, sampleText))
                {
                    approxFam = fam;
                    break;
                }
            }
        }

        approxFam ??= Fonts.SystemFontFamilies.FirstOrDefault(f => CanRenderFamily(f, isBold, isItalic, sampleText))
            ?? new FontFamily("Segoe UI");

        var matchedCanonical = CanonicalFamilyName(approxFam);
        var matchedDisp = LocalizedDisplayName(approxFam);
        var styleLabel = hasCjk ? (isSerif ? "宋体" : "黑体") : (isMono ? "等宽体" : (isSerif ? "衬线体" : "无衬线体"));
        var origLabel = string.IsNullOrEmpty(clean) ? "未知字体" : clean;

        return new FontMatchResult(
            RawPdfBaseFont: string.IsNullOrEmpty(raw) ? origLabel : raw,
            CleanPdfFontName: origLabel,
            MatchedFamilyName: matchedCanonical,
            MatchedDisplayName: matchedDisp,
            Quality: FontMatchQuality.Approximate,
            Reason: $"系统未安装「{origLabel}」，已近似匹配{styleLabel}：{matchedDisp}",
            IsBold: isBold,
            IsItalic: isItalic,
            IsMonospace: isMono,
            IsSerif: isSerif);
    }

    public static IReadOnlyList<SystemFontFamilyOption> AvailableSystemFontFamilies()
    {
        lock (CacheSync)
        {
            if (_cachedOptions is not null)
            {
                return _cachedOptions;
            }

            string[] recommended =
            [
                "Microsoft YaHei", "DengXian", "SimSun", "KaiTi", "FangSong", "SimHei",
                "Segoe UI", "Arial", "Calibri", "Times New Roman", "Georgia", "Cambria",
                "Consolas", "Courier New", "Verdana", "Tahoma"
            ];

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var options = new List<SystemFontFamilyOption>();

            void TryAdd(FontFamily fam, bool isRec)
            {
                var canonical = CanonicalFamilyName(fam);
                if (string.IsNullOrWhiteSpace(canonical) || ExcludedSymbolFamilies.Contains(canonical) || !seen.Add(canonical))
                {
                    return;
                }

                var tf = new Typeface(fam, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
                if (!tf.TryGetGlyphTypeface(out var glyph) || !WindowsCjkFontResolver.IsTrueTypeCompatibleUri(glyph.FontUri))
                {
                    return;
                }

                options.Add(new SystemFontFamilyOption(canonical, LocalizedDisplayName(fam), isRec));
            }

            foreach (var recName in recommended)
            {
                var fam = WindowsCjkFontResolver.FindWpfFontFamily(recName);
                if (fam is not null)
                {
                    TryAdd(fam, true);
                }
            }

            foreach (var fam in Fonts.SystemFontFamilies.OrderBy(LocalizedDisplayName, StringComparer.CurrentCultureIgnoreCase))
            {
                TryAdd(fam, false);
            }

            _cachedOptions = options;
            return _cachedOptions;
        }
    }

    internal static bool ContainsCjk(string text)
    {
        if (string.IsNullOrEmpty(text)) return false;
        foreach (var rune in text.EnumerateRunes())
        {
            var v = rune.Value;
            if ((v >= 0x4E00 && v <= 0x9FFF)
                || (v >= 0x3400 && v <= 0x4DBF)
                || (v >= 0xF900 && v <= 0xFAFF)
                || (v >= 0x3000 && v <= 0x303F))
            {
                return true;
            }
        }
        return false;
    }

    private static bool CanRenderFamily(FontFamily fam, bool isBold, bool isItalic, string sampleText)
    {
        var tf = new Typeface(
            fam,
            isItalic ? FontStyles.Italic : FontStyles.Normal,
            isBold ? FontWeights.Bold : FontWeights.Normal,
            FontStretches.Normal);
        if (!tf.TryGetGlyphTypeface(out var glyph))
        {
            return false;
        }

        if (!WindowsCjkFontResolver.IsTrueTypeCompatibleUri(glyph.FontUri))
        {
            return false;
        }

        if (string.IsNullOrWhiteSpace(sampleText))
        {
            return true;
        }

        var map = glyph.CharacterToGlyphMap;
        var checkedChars = 0;
        var missing = 0;
        foreach (var rune in sampleText.EnumerateRunes())
        {
            if (Rune.IsWhiteSpace(rune)) continue;
            checkedChars++;
            if (!map.ContainsKey(rune.Value))
            {
                missing++;
            }
            if (checkedChars >= 16) break;
        }

        return checkedChars == 0 || missing == 0;
    }

    private static string CanonicalFamilyName(FontFamily fam)
    {
        if (fam.FamilyNames.TryGetValue(EnUsLang, out var en) && !string.IsNullOrWhiteSpace(en))
        {
            return en;
        }
        return fam.FamilyNames.Values.FirstOrDefault() ?? fam.Source;
    }

    private static string LocalizedDisplayName(FontFamily fam)
    {
        if (fam.FamilyNames.TryGetValue(ZhCnLang, out var zh) && !string.IsNullOrWhiteSpace(zh))
        {
            return zh;
        }
        if (fam.FamilyNames.TryGetValue(EnUsLang, out var en) && !string.IsNullOrWhiteSpace(en))
        {
            return en;
        }
        return fam.FamilyNames.Values.FirstOrDefault() ?? fam.Source;
    }
}

/// <summary>
/// Adobe 风格「编辑 PDF 文字」服务：提取页内可编辑文本行（含字形/字体匹配/字色/周边背景色采样）+ 重写页面输出。
/// </summary>
public static class PdfTextEditService
{
    /// <summary>提取页面可编辑文字块：自动检测纯扫描页与混合页并本地 OCR（Issue #36）。</summary>
    public static List<EditableTextBlock> ExtractEditableBlocks(
        string filePath, int pageIndex, string? password = null)
    {
        return ExtractEditableBlocksWithScanInfo(filePath, pageIndex, password).Blocks;
    }

    public static (List<EditableTextBlock> Blocks, ScannedPageEditInfo ScanInfo) ExtractEditableBlocksWithScanInfo(
        string filePath, int pageIndex, string? password = null)
    {
        // 自有隐藏字不是 native；metadata 先恢复扫描来源，tombstone 也要保留以阻止 OCR 复活。
        var persisted = ScannedTextEditPersistence.ReadBlocks(filePath, pageIndex, password);
        var native = ExtractNativeEditableBlocks(filePath, pageIndex, password);
        var nativeChars = native.Sum(b => b.OriginalText.Count(c => !char.IsWhiteSpace(c)));
        if (persisted is not null)
        {
            var restored = native.Concat(persisted).ToList();
            return (restored, new ScannedPageEditInfo(nativeChars < 8, nativeChars >= 8 && persisted.Count > 0,
                persisted.Count(b => b.OriginalText.Length > 0), persisted.Count(b => b.OcrConfidence < 0.65),
                persisted.Count(b => b.BackgroundComplexity > 0.35), null));
        }
        if (nativeChars >= 8 && !ScannedTextEditSupport.PageContainsRasterImages(filePath, pageIndex, password))
        {
            return (native, ScannedPageEditInfo.None);
        }
        if (!ScannedTextEditSupport.IsOcrAvailable)
        {
            var info = nativeChars < 8
                ? new ScannedPageEditInfo(true, false, 0, 0, 0,
                    "当前页未检测到文本层，且系统未安装可用的离线 OCR 语言包（Windows 设置 → 时间和语言 → 语言和区域 → 添加语言包）。仍可点击「添加文字」手动插入。")
                : ScannedPageEditInfo.None;
            return (native, info);
        }

        var scanned = ScannedTextEditSupport.ExtractScannedBlocks(filePath, pageIndex, native, out var scanInfo, password);
        var merged = new List<EditableTextBlock>();
        merged.AddRange(native);
        merged.AddRange(scanned);
        return (merged, scanInfo with { IsScannedPage = nativeChars < 8, IsMixedPage = nativeChars >= 8 && scanned.Count > 0 });
    }

    public static List<EditableTextBlock> ExtractNativeEditableBlocks(
        string filePath,
        int pageIndex,
        string? password = null)
    {
        if (!File.Exists(filePath))
        {
            throw new FileNotFoundException("未找到指定的 PDF 文件。", filePath);
        }

        var bytes = File.ReadAllBytes(filePath);
        var opt = string.IsNullOrEmpty(password)
            ? new PdfPigParsingOptions()
            : new PdfPigParsingOptions { Password = password };

        using var pig = PdfPigDocument.Open(bytes, opt);
        if (pageIndex < 0 || pageIndex >= pig.NumberOfPages)
        {
            throw new PdfEngineException($"页码越界：第 {pageIndex + 1} 页不存在。");
        }

        var pigPage = pig.GetPage(pageIndex + 1);
        var pageHeight = Math.Max(1.0, pigPage.Height);
        var dim = PdfRenderService.GetPageDimensions(bytes, pageIndex, password);
        var hints = ReadFontDescriptorHints(bytes, pageIndex, password);

        // PDF 文本渲染模式 3（不可见）/7（仅裁切）不是可见原生文字，尤其不能用自有 OCR 隐藏层压掉扫描编辑。
        var visibleLetters = pigPage.Letters.Where(l => (int)l.RenderingMode is not (3 or 7)).ToList();
        var words = DefaultWordExtractor.Instance.GetWords(visibleLetters).ToList();
        if (words.Count == 0)
        {
            return [];
        }

        // 按视觉行聚类（从上到下、从左到右）
        var lines = new List<List<Word>>();
        foreach (var w in words.OrderByDescending(w => w.BoundingBox.Bottom).ThenBy(w => w.BoundingBox.Left))
        {
            var placed = false;
            var tol = Math.Max(3.0, w.BoundingBox.Height * 0.55);
            foreach (var line in lines)
            {
                var refY = line[0].BoundingBox.Bottom;
                if (Math.Abs(w.BoundingBox.Bottom - refY) <= tol)
                {
                    line.Add(w);
                    placed = true;
                    break;
                }
            }
            if (!placed)
            {
                lines.Add([w]);
            }
        }

        // 渲染 144 DPI 图像一次，供自动采样每行文字周边背景色
        RenderedBitmapData? renderedPage = null;
        try
        {
            renderedPage = PdfRenderService.RenderPageToBgra(bytes, pageIndex, dpi: 144, false, false, null, password);
        }
        catch
        {
            renderedPage = null;
        }

        var blocks = new List<EditableTextBlock>();
        foreach (var line in lines.OrderByDescending(l => l.Average(w => w.BoundingBox.Bottom)))
        {
            var orderedWords = line.OrderBy(w => w.BoundingBox.Left).ToList();
            var joined = JoinLineWords(orderedWords);
            if (string.IsNullOrWhiteSpace(joined))
            {
                continue;
            }

            var minLeft = Math.Max(0, orderedWords.Min(w => w.BoundingBox.Left));
            var maxRight = Math.Min(dim.WidthPt, orderedWords.Max(w => w.BoundingBox.Right));
            var minBottom = Math.Max(0, orderedWords.Min(w => w.BoundingBox.Bottom));
            var maxTop = Math.Min(pageHeight, orderedWords.Max(w => w.BoundingBox.Top));
            var boxW = Math.Max(2, maxRight - minLeft);
            var boxH = Math.Max(2, maxTop - minBottom);
            if (boxW < 2 || boxH < 2)
            {
                continue;
            }

            // 转为左上角原点显示坐标（pt）
            var dispTop = Math.Clamp(pageHeight - maxTop, 0, Math.Max(0, dim.HeightPt - boxH));
            var boundsDisp = new PdfRectPt(minLeft, dispTop, boxW, boxH);

            var letters = orderedWords.SelectMany(w => w.Letters).ToList();
            var rawFontName = PickDominantFontName(letters, orderedWords);
            var fontSize = EstimatePointSize(letters, boxH);
            var hint = LookupDescriptorHint(rawFontName, hints);
            var match = WindowsFontMatcher.Match(rawFontName, hint, joined);
            var textColor = ExtractDominantColorRgba(letters);
            var bgColor = SampleBackgroundColor(boundsDisp, dim, renderedPage);

            blocks.Add(new EditableTextBlock
            {
                PageIndex = pageIndex,
                OriginalText = joined,
                EditedText = joined,
                OriginalBoundsDisplay = boundsDisp,
                EditedBoundsDisplay = boundsDisp,
                OriginalPdfFontName = match.CleanPdfFontName,
                FontMatch = match,
                SelectedFamilyName = match.MatchedFamilyName,
                IsBold = match.IsBold,
                IsItalic = match.IsItalic,
                OriginalFontSize = fontSize,
                FontSize = fontSize,
                OriginalColorRgba = textColor,
                ColorRgba = [.. textColor],
                OriginalBackgroundColorRgba = bgColor,
                BackgroundColorRgba = [.. bgColor],
                IsNewBlock = false,
                IsDeleted = false
            });
        }

        return blocks;
    }

    public static void ApplyEdits(
        string inputPath,
        IReadOnlyDictionary<int, IReadOnlyList<EditableTextBlock>> editsByPage,
        bool removeUnderlyingText,
        string outputPath,
        string? password = null,
        Action<double>? progress = null)
    {
        WindowsCjkFontResolver.EnsureRegistered();
        var pdfBytes = File.ReadAllBytes(inputPath);
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfDocumentOpenMode.Import, password);
        var total = src.PageCount;
        if (total <= 0)
        {
            throw new PdfEngineException("文档没有任何页面。");
        }

        var modifiedPages = editsByPage
            .Where(kv => kv.Key >= 0 && kv.Key < total && kv.Value.Any(b => b.IsModified))
            .ToDictionary(kv => kv.Key, kv => kv.Value);

        using var outDoc = new PdfDocument();
        var tempStreams = new List<MemoryStream>();
        var metadataByPage = new Dictionary<int, byte[]>();
        string stagingPath = outputPath + ".scanedit-" + Guid.NewGuid().ToString("N") + ".pdf";

        try
        {
            for (var i = 0; i < total; i++)
            {
                if (ScannedTextEditPersistence.ExistingMetadataBytes(src.Pages[i]) is { } existingJson)
                    metadataByPage[i] = existingJson;
                if (modifiedPages.TryGetValue(i, out var pageBlocks))
                {
                    if (metadataByPage.ContainsKey(i))
                    {
                        var saved = ScannedTextEditPersistence.ReadBlocks(inputPath, i, password) ?? [];
                        var ids = pageBlocks.Select(b => b.Id).ToHashSet();
                        pageBlocks = pageBlocks.Concat(saved.Where(b => !ids.Contains(b.Id))).ToArray();
                    }
                    bool hasScannedBlocks = pageBlocks.Any(b => b.IsScannedBlock && !b.IsNewBlock);
                    if (hasScannedBlocks && !metadataByPage.ContainsKey(i))
                    {
                        // 首次保存也允许只提交修改块；先补齐其余扫描行，否则 metadata 会让重开跳过整页 OCR。
                        var native = ExtractNativeEditableBlocks(inputPath, i, password);
                        var known = native.Concat(pageBlocks.Where(b => !b.IsNewBlock)).ToArray();
                        if (!ScannedTextEditSupport.IsOcrAvailable)
                            throw new PdfEngineException("当前系统没有可用的离线 OCR，无法补齐未提交扫描行；请安装 OCR 语言包后再保存。");
                        var remaining = ScannedTextEditSupport.ExtractScannedBlocks(inputPath, i, known,
                            out _, password, forceOcr: true);
                        pageBlocks = pageBlocks.Concat(remaining).ToArray();
                    }
                    // 畸形 CropBox 可能被 PDFium 渲成 1×1；擦字取样必须使用与保存页相同的修复范围。
                    var repairedRenderSource = hasScannedBlocks
                        ? ScannedTextEditPersistence.CropRepairRenderSource(src.Pages[i]) : null;
                    var renderBytes = repairedRenderSource ?? pdfBytes;
                    int renderPageIndex = repairedRenderSource is null ? i : 0;
                    string? renderPassword = repairedRenderSource is null ? password : null;
                    if (removeUnderlyingText)
                    {
                        RewritePageRasterClean(renderBytes, renderPageIndex, pageBlocks, outDoc, tempStreams, renderPassword);
                    }
                    else
                    {
                        var addedPage = outDoc.AddPage(src.Pages[i]);
                        if (hasScannedBlocks)
                        {
                            ScannedTextEditPersistence.RepairInvalidCropBox(addedPage);
                            ScannedTextEditPersistence.RemoveOwnedHiddenStreams(addedPage);
                            ScannedTextEditPersistence.RemoveLegacyHiddenText(addedPage);
                        }
                        OverlayVectorEdits(renderBytes, renderPageIndex, addedPage, pageBlocks, tempStreams, renderPassword, hasScannedBlocks);
                    }
                    if (hasScannedBlocks)
                    {
                        var page = outDoc.Pages[outDoc.PageCount - 1];
                        AppendScannedHiddenLayer(page, pageBlocks);
                        metadataByPage[i] = ScannedTextEditPersistence.EncodePage(pageBlocks, page);
                    }
                }
                else
                {
                    outDoc.AddPage(src.Pages[i]);
                }

                progress?.Invoke((double)(i + 1) / total);
            }

            PdfDocumentOperations.SaveAtomically(outDoc, stagingPath);
            ScannedTextEditPersistence.WriteMetadata(stagingPath, metadataByPage);
            File.Move(stagingPath, outputPath, overwrite: true);
        }
        finally
        {
            foreach (var ms in tempStreams) ms.Dispose();
            try { if (File.Exists(stagingPath)) File.Delete(stagingPath); } catch { }
        }
    }

    private static void RewritePageRasterClean(
        byte[] pdfBytes,
        int pageIndex,
        IReadOnlyList<EditableTextBlock> blocks,
        PdfDocument outDoc,
        List<MemoryStream> streams,
        string? password)
    {
        var dim = PdfRenderService.GetPageDimensions(pdfBytes, pageIndex, password);
        var bg = PdfRenderService.RenderPageToBgra(pdfBytes, pageIndex, dpi: 300, false, false, null, password);
        // 若用户开启了清除底稿且本页有原生修改块，在内存底图上先按墨迹 IDW 修复原生改字区域，避免任何遮盖色块矩形
        var bgraCopy = (byte[])bg.BgraPixels.Clone();
        foreach (var b in blocks.Where(x => x.IsModified && !x.IsNewBlock))
        {
            if (b.IsScannedBlock) continue;
            ScannedGlyphErasureHelper.EraseRegionForNativeOnRaster(bgraCopy, bg.Width, bg.Height, bg.Stride, dim.WidthPt, dim.HeightPt, b.OriginalBoundsDisplay);
        }
        var patchedBg = bg with { BgraPixels = bgraCopy };
        var png = PdfRenderService.EncodeImageBytes(patchedBg, ExportImageFormat.Png);
        var ms = new MemoryStream(png);
        streams.Add(ms);

        var page = outDoc.AddPage();
        page.Width = XUnit.FromPoint(Math.Max(36, dim.WidthPt));
        page.Height = XUnit.FromPoint(Math.Max(36, dim.HeightPt));
        page.Rotate = 0;

        using var gfx = XGraphics.FromPdfPage(page);
        using var ximg = XImage.FromStream(ms);
        gfx.DrawImage(ximg, 0, 0, page.Width.Point, page.Height.Point);

        DrawScannedPatchesAndAllText(gfx, blocks: blocks, pdfBytes: pdfBytes, pageIndex: pageIndex, dimW: dim.WidthPt, dimH: dim.HeightPt, streams: streams, password: password, nativeAlreadyErasedOnBg: true);
    }

    private static void OverlayVectorEdits(byte[] pdfBytes, int pageIndex, PdfPage page, IReadOnlyList<EditableTextBlock> blocks, List<MemoryStream> streams, string? password, bool hasScannedEdits)
    {
        _ = hasScannedEdits;
        var geometry = ScannedTextEditPersistence.Geometry(page);
        using var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append);
        var state = gfx.Save();
        gfx.MultiplyTransform(geometry.CropToGraphics);
        DrawScannedPatchesAndAllText(gfx, blocks, pdfBytes, pageIndex, geometry.CropWidth, geometry.CropHeight,
            streams, password, nativeAlreadyErasedOnBg: false);
        gfx.Restore(state);
    }

    private static void AppendScannedHiddenLayer(PdfPage page, IReadOnlyList<EditableTextBlock> blocks)
    {
        if (!blocks.Any(b => b.IsScannedBlock && !b.IsDeleted && b.EditedText.Length > 0)) return;
        int previousCount = page.Contents.Elements.Count;
        using (var gfx = XGraphics.FromPdfPage(page, XGraphicsPdfPageOptions.Append))
        {
            var state = gfx.Save();
            gfx.MultiplyTransform(ScannedTextEditPersistence.Geometry(page).CropToGraphics);
            foreach (var block in blocks.Where(b => b.IsScannedBlock && !b.IsNewBlock))
                ScannedTextEditSupport.DrawScannedHiddenTextAtCurrentBounds(gfx, block);
            gfx.Restore(state);
        }
        ScannedTextEditPersistence.MarkLastHiddenStream(page, previousCount);
    }

    private static void DrawScannedPatchesAndAllText(
        XGraphics gfx, IReadOnlyList<EditableTextBlock> blocks, byte[] pdfBytes, int pageIndex,
        double dimW, double dimH, List<MemoryStream> streams, string? password, bool nativeAlreadyErasedOnBg)
    {
        // 1. 扫描块局部背景修复补丁：先采集本页 300 DPI 位图（一次），逐个修复修改过的扫描块区域
        var scannedModified = blocks.Where(b => b.IsScannedBlock && b.IsModified).ToList();
        if (scannedModified.Count > 0)
        {
            var canvas = PdfRenderService.RenderPageToBgra(pdfBytes, pageIndex, dpi: ScannedTextEditSupport.PatchDpi, false, false, 12000, password);
            foreach (var block in scannedModified)
            {
                IReadOnlyList<PdfRectPt> rectsToRepair;
                if (block.IsPureDeletionEdit)
                {
                    // 空列表可以是只删空格；绝不回退整行擦除后仍仅写隐藏字。
                    rectsToRepair = block.GetPureDeletionPatchRects(dimW, dimH);
                }
                else
                {
                    rectsToRepair = [block.ErasePatchRect ?? new PdfRectPt(
                        Math.Max(0, block.OriginalBoundsDisplay.X - 2.5),
                        Math.Max(0, block.OriginalBoundsDisplay.Y - 2.5),
                        Math.Min(dimW - Math.Max(0, block.OriginalBoundsDisplay.X - 2.5), block.OriginalBoundsDisplay.Width + 5),
                        block.OriginalBoundsDisplay.Height + 5)];
                }

                foreach (var pr in rectsToRepair)
                {
                    var patch = ScannedTextEditSupport.MakeRepairedPatch(canvas, pr, dimW, dimH);
                    if (patch is { } p)
                    {
                        var ms = new MemoryStream(p.JpegBytes);
                        streams.Add(ms);
                        using var ximg = XImage.FromStream(ms);
                        gfx.DrawImage(ximg, p.DisplayRect.X, p.DisplayRect.Y, p.DisplayRect.Width, p.DisplayRect.Height);
                    }
                }
            }
        }

        // 2. 原生矢量文本块遮盖（扫描块不画白块，原生块在纯矢量模式下用采样纸色；清除底稿模式已在位图上抹除）
        if (!nativeAlreadyErasedOnBg)
        {
            foreach (var block in blocks)
            {
                if (block.IsScannedBlock || block.IsNewBlock || !block.IsModified) continue;
                if (block.BackgroundColorRgba is not { Length: >= 3 } bg) continue;
                if (bg.Length >= 4 && bg[3] <= 0.01) continue;

                var ob = block.OriginalBoundsDisplay;
                var rx = Math.Max(0, ob.X - 1.5);
                var ry = Math.Max(0, ob.Y - 1.5);
                var rw = Math.Min(dimW - rx, ob.Width + 3.0);
                var rh = Math.Min(dimH - ry, ob.Height + 3.0);
                if (rw <= 0 || rh <= 0) continue;

                var fill = XColor.FromArgb(
                    (byte)Math.Clamp((int)Math.Round((bg.Length >= 4 ? bg[3] : 1.0) * 255), 0, 255),
                    (byte)Math.Clamp((int)Math.Round(bg[0] * 255), 0, 255),
                    (byte)Math.Clamp((int)Math.Round(bg[1] * 255), 0, 255),
                    (byte)Math.Clamp((int)Math.Round(bg[2] * 255), 0, 255));
                gfx.DrawRectangle(new XSolidBrush(fill), rx, ry, rw, rh);
            }
        }

        // 3. 用纯矢量写出修改后 / 新增的文字（扫描纯删除写入不可见可搜索文字层，保留未删原稿像素）
        foreach (var block in blocks)
        {
            if (!block.IsModified || block.IsDeleted || string.IsNullOrWhiteSpace(block.EditedText)) continue;
            if (block.IsScannedBlock)
            {
                // 可见扫描替换字只写轮廓，不留可搜索旧字；独立 hidden stream 在本页全部视觉绘制完成后统一追加。
                if (!block.PreservesScannedPixels) ScannedTextEditSupport.DrawScannedVisibleGlyphPaths(gfx, block);
            }
            else
            {
                DrawSingleNativeVectorBlock(gfx, block);
            }
        }
    }

    private static void DrawSingleNativeVectorBlock(XGraphics gfx, EditableTextBlock block)
    {
        var fontOpt = new XPdfFontOptions(PdfFontEncoding.Unicode);
        var style = (block.IsBold, block.IsItalic) switch
        {
            (true, true) => XFontStyleEx.BoldItalic,
            (true, false) => XFontStyleEx.Bold,
            (false, true) => XFontStyleEx.Italic,
            _ => XFontStyleEx.Regular
        };
        var sizePt = Math.Clamp(block.FontSize, 4.0, 240.0);
        var family = string.IsNullOrWhiteSpace(block.SelectedFamilyName)
            ? WindowsCjkFontResolver.SansFamily
            : block.SelectedFamilyName;
        var font = new XFont(family, sizePt, style, fontOpt);
        var rgba = block.ColorRgba;
        var color = XColor.FromArgb(
            (byte)Math.Clamp((int)Math.Round((rgba.Length >= 4 ? rgba[3] : 1.0) * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[0] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[1] * 255), 0, 255),
            (byte)Math.Clamp((int)Math.Round(rgba[2] * 255), 0, 255));
        var brush = new XSolidBrush(color);

        var targetW = Math.Max(24.0, block.EditedBoundsDisplay.Width + 6.0);
        var wrappedLines = WrapParagraphsForGraphics(gfx, block.EditedText, font, targetW);
        var lineH = Math.Max(sizePt * 1.18, font.GetHeight());
        var curY = Math.Max(0, block.EditedBoundsDisplay.Y - sizePt * 0.12);
        var x = Math.Max(0, block.EditedBoundsDisplay.X);
        foreach (var line in wrappedLines)
        {
            gfx.DrawString(line, font, brush, new XRect(x, curY, targetW + 40, lineH + 4), XStringFormats.TopLeft);
            curY += lineH;
        }
    }

    /// <summary>清除底稿模式下，对原生文本修改区域先做纯背景 IDW 擦除，避免白块与旧字残留。</summary>
    internal static class ScannedGlyphErasureHelper
    {
        public static void EraseRegionForNativeOnRaster(byte[] bgra, int w, int h, int stride, double dimW, double dimH, PdfRectPt rectPt)
        {
            double sx = (double)w / Math.Max(1, dimW), sy = (double)h / Math.Max(1, dimH);
            var small = new byte[
                Math.Max(4, Math.Min(w, (int)Math.Ceiling((rectPt.Width + 5) * sx))) *
                Math.Max(4, Math.Min(h, (int)Math.Ceiling((rectPt.Height + 5) * sy))) * 4];
            int sw = Math.Max(4, Math.Min(w, (int)Math.Ceiling((rectPt.Width + 5) * sx)));
            int sh = Math.Max(4, Math.Min(h, (int)Math.Ceiling((rectPt.Height + 5) * sy)));
            int ox = Math.Max(0, Math.Min(w - sw, (int)Math.Floor((rectPt.X - 2.5) * sx)));
            int oy = Math.Max(0, Math.Min(h - sh, (int)Math.Floor((rectPt.Y - 2.5) * sy)));
            Array.Resize(ref small, sw * sh * 4);
            for (int y = 0; y < sh; y++) Buffer.BlockCopy(bgra, (oy + y) * stride + ox * 4, small, y * sw * 4, sw * 4);
            ScannedTextEditSupport.RepairBgraInPlace(small, sw, sh, bgra, w, h, stride, ox, oy);
            for (int y = 0; y < sh; y++) Buffer.BlockCopy(small, y * sw * 4, bgra, (oy + y) * stride + ox * 4, sw * 4);
        }
    }

    private static List<string> WrapParagraphsForGraphics(XGraphics gfx, string text, XFont font, double maxWidth)
    {
        var result = new List<string>();
        var rawLines = text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
        foreach (var raw in rawLines)
        {
            if (string.IsNullOrEmpty(raw))
            {
                result.Add(string.Empty);
                continue;
            }
            if (gfx.MeasureString(raw, font).Width <= maxWidth)
            {
                result.Add(raw);
                continue;
            }

            var current = new StringBuilder();
            foreach (var ch in raw)
            {
                var candidate = current.ToString() + ch;
                if (current.Length > 0 && gfx.MeasureString(candidate, font).Width > maxWidth)
                {
                    result.Add(current.ToString());
                    current.Clear();
                }
                current.Append(ch);
            }
            if (current.Length > 0)
            {
                result.Add(current.ToString());
            }
        }
        return result;
    }

    private static string JoinLineWords(List<Word> words)
    {
        if (words.Count == 0) return string.Empty;
        var sb = new StringBuilder();
        for (var i = 0; i < words.Count; i++)
        {
            if (i > 0)
            {
                var gap = words[i].BoundingBox.Left - words[i - 1].BoundingBox.Right;
                var threshold = Math.Max(1.2, Math.Min(words[i].BoundingBox.Height, words[i - 1].BoundingBox.Height) * 0.16);
                if (gap > threshold)
                {
                    sb.Append(' ');
                }
            }
            sb.Append(words[i].Text);
        }
        return sb.ToString().Trim();
    }

    private static string PickDominantFontName(List<Letter> letters, List<Word> words)
    {
        var fromLetters = letters
            .Where(l => !string.IsNullOrWhiteSpace(l.Value) && !string.IsNullOrWhiteSpace(l.FontName))
            .GroupBy(l => l.FontName!, StringComparer.OrdinalIgnoreCase)
            .OrderByDescending(g => g.Count())
            .FirstOrDefault()?.Key;
        if (!string.IsNullOrEmpty(fromLetters))
        {
            return fromLetters;
        }

        return words.Select(w => w.FontName).FirstOrDefault(n => !string.IsNullOrWhiteSpace(n)) ?? "Helvetica";
    }

    private static double EstimatePointSize(List<Letter> letters, double boxHeightPt)
    {
        var validSizes = letters
            .Where(l => l.FontSize > 4.0 && l.FontSize < 180.0 && l.FontSize >= boxHeightPt * 0.45 && l.FontSize <= boxHeightPt * 2.4)
            .Select(l => l.FontSize)
            .OrderBy(s => s)
            .ToList();

        if (validSizes.Count > 0)
        {
            return Math.Round(validSizes[validSizes.Count / 2], 1);
        }

        return Math.Round(Math.Clamp(boxHeightPt * 1.05, 8.0, 96.0), 1);
    }

    private static double[] ExtractDominantColorRgba(List<Letter> letters)
    {
        var freq = new Dictionary<(byte R, byte G, byte B), int>();
        foreach (var l in letters)
        {
            try
            {
                if (l.Color is null || l.Color.ColorSpace == ColorSpace.Pattern)
                {
                    continue;
                }
                var (r, g, b) = l.Color.ToRGBValues();
                var key = (
                    (byte)Math.Clamp((int)Math.Round(r * 255), 0, 255),
                    (byte)Math.Clamp((int)Math.Round(g * 255), 0, 255),
                    (byte)Math.Clamp((int)Math.Round(b * 255), 0, 255));
                freq[key] = freq.GetValueOrDefault(key) + 1;
            }
            catch
            {
                // 忽略特殊图案/未实现 ColorSpace 的字形
            }
        }

        if (freq.Count == 0)
        {
            return [0, 0, 0, 1];
        }

        var top = freq.OrderByDescending(kv => kv.Value).First().Key;
        return [top.R / 255.0, top.G / 255.0, top.B / 255.0, 1.0];
    }

    private static Dictionary<string, PdfFontDescriptorHint> ReadFontDescriptorHints(
        byte[] pdfBytes,
        int pageIndex,
        string? password)
    {
        var hints = new Dictionary<string, PdfFontDescriptorHint>(StringComparer.OrdinalIgnoreCase);
        try
        {
            using var ms = new MemoryStream(pdfBytes);
            using var doc = string.IsNullOrEmpty(password)
                ? PdfReader.Open(ms, PdfDocumentOpenMode.Import)
                : PdfReader.Open(ms, password, PdfDocumentOpenMode.Import);
            if (pageIndex < 0 || pageIndex >= doc.PageCount) return hints;
            var res = doc.Pages[pageIndex].Elements.GetDictionary("/Resources");
            var fontDict = res?.Elements.GetDictionary("/Font");
            if (fontDict is null) return hints;

            foreach (var key in fontDict.Elements.Keys)
            {
                var f = fontDict.Elements.GetDictionary(key);
                if (f is null) continue;
                var baseFont = f.Elements.GetName("/BaseFont")?.TrimStart('/') ?? string.Empty;
                var desc = f.Elements.GetDictionary("/FontDescriptor");
                int? flags = desc?.Elements.ContainsKey("/Flags") == true ? (int)Math.Round(desc.Elements.GetReal("/Flags")) : null;
                double? italic = desc?.Elements.ContainsKey("/ItalicAngle") == true ? desc.Elements.GetReal("/ItalicAngle") : null;
                int? weight = desc?.Elements.ContainsKey("/FontWeight") == true ? (int)Math.Round(desc.Elements.GetReal("/FontWeight")) : null;

                if (!string.IsNullOrEmpty(baseFont))
                {
                    var h = new PdfFontDescriptorHint(baseFont, flags, italic, weight);
                    hints[baseFont] = h;
                    hints[WindowsFontMatcher.StripSubsetPrefix(baseFont)] = h;
                }
            }
        }
        catch
        {
            // 部分损坏或压缩字体字典允许回退给名称启发式
        }
        return hints;
    }

    private static PdfFontDescriptorHint? LookupDescriptorHint(
        string rawFontName,
        Dictionary<string, PdfFontDescriptorHint> hints)
    {
        if (hints.TryGetValue(rawFontName, out var exact)) return exact;
        var stripped = WindowsFontMatcher.StripSubsetPrefix(rawFontName);
        if (hints.TryGetValue(stripped, out var cleanHit)) return cleanHit;
        return null;
    }

    /// <summary>采样文本块外圈 2px 边缘像素的中位数背景色，适配白底/灰底表格/深色卡片。</summary>
    private static double[] SampleBackgroundColor(
        PdfRectPt dispRect,
        PageDimensionInfo dim,
        RenderedBitmapData? rendered)
    {
        if (rendered is null || rendered.Width <= 0 || rendered.Height <= 0 || dim.WidthPt <= 0 || dim.HeightPt <= 0)
        {
            return [1, 1, 1, 1];
        }

        var sx = rendered.Width / dim.WidthPt;
        var sy = rendered.Height / dim.HeightPt;
        var pxMinX = Math.Clamp((int)Math.Floor(dispRect.X * sx) - 2, 0, rendered.Width - 1);
        var pxMaxX = Math.Clamp((int)Math.Ceiling((dispRect.X + dispRect.Width) * sx) + 2, 0, rendered.Width - 1);
        var pxMinY = Math.Clamp((int)Math.Floor(dispRect.Y * sy) - 2, 0, rendered.Height - 1);
        var pxMaxY = Math.Clamp((int)Math.Ceiling((dispRect.Y + dispRect.Height) * sy) + 2, 0, rendered.Height - 1);

        var bs = new List<byte>();
        var gs = new List<byte>();
        var rs = new List<byte>();

        void Sample(int x, int y)
        {
            var off = y * rendered.Stride + x * 4;
            if (off < 0 || off + 2 >= rendered.BgraPixels.Length) return;
            bs.Add(rendered.BgraPixels[off]);
            gs.Add(rendered.BgraPixels[off + 1]);
            rs.Add(rendered.BgraPixels[off + 2]);
        }

        var stepX = Math.Max(1, (pxMaxX - pxMinX) / 16);
        for (var x = pxMinX; x <= pxMaxX; x += stepX)
        {
            Sample(x, pxMinY);
            Sample(x, pxMaxY);
        }

        var stepY = Math.Max(1, (pxMaxY - pxMinY) / 8);
        for (var y = pxMinY; y <= pxMaxY; y += stepY)
        {
            Sample(pxMinX, y);
            Sample(pxMaxX, y);
        }

        if (rs.Count == 0) return [1, 1, 1, 1];
        rs.Sort(); gs.Sort(); bs.Sort();
        var mid = rs.Count / 2;
        return [rs[mid] / 255.0, gs[mid] / 255.0, bs[mid] / 255.0, 1.0];
    }
}
