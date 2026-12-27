// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
namespace GerbeePDF.Core;

/// <summary>
/// 长度单位换算工具（与 macOS LengthUnit 保持 1:1 精度）。
/// </summary>
public enum PdfLengthUnit
{
    Pt,
    Mm,
    Cm,
    Inch
}

public static class PdfLengthUnitExtensions
{
    public const double PointsPerInch = 72.0;
    public const double MmPerInch = 25.4;
    public const double PointsPerMm = PointsPerInch / MmPerInch;
    public const double PointsPerCm = PointsPerInch / 2.54;

    public static string Symbol(this PdfLengthUnit unit) => unit switch
    {
        PdfLengthUnit.Pt => "pt",
        PdfLengthUnit.Mm => "mm",
        PdfLengthUnit.Cm => "cm",
        PdfLengthUnit.Inch => "in",
        _ => "pt"
    };

    public static double ToPoints(this PdfLengthUnit unit, double value) => unit switch
    {
        PdfLengthUnit.Pt => value,
        PdfLengthUnit.Mm => value * PointsPerMm,
        PdfLengthUnit.Cm => value * PointsPerCm,
        PdfLengthUnit.Inch => value * PointsPerInch,
        _ => value
    };

    public static double FromPoints(this PdfLengthUnit unit, double points) => unit switch
    {
        PdfLengthUnit.Pt => points,
        PdfLengthUnit.Mm => points / PointsPerMm,
        PdfLengthUnit.Cm => points / PointsPerCm,
        PdfLengthUnit.Inch => points / PointsPerInch,
        _ => points
    };

    public static PdfLengthUnit Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "mm" => PdfLengthUnit.Mm,
        "cm" => PdfLengthUnit.Cm,
        "in" or "inch" => PdfLengthUnit.Inch,
        _ => PdfLengthUnit.Pt
    };

    /// <summary>解析带可选单位后缀的长度字符串，如 "10mm"、"0.5in"、"12pt"、"2cm"、"18"（默认为 pt）。</summary>
    public static double? ParseToPoints(string? raw, PdfLengthUnit defaultUnit = PdfLengthUnit.Pt)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim().ToLowerInvariant();
        PdfLengthUnit unit = defaultUnit;
        string num = s;

        if (s.EndsWith("mm", StringComparison.Ordinal)) { unit = PdfLengthUnit.Mm; num = s[..^2]; }
        else if (s.EndsWith("cm", StringComparison.Ordinal)) { unit = PdfLengthUnit.Cm; num = s[..^2]; }
        else if (s.EndsWith("in", StringComparison.Ordinal)) { unit = PdfLengthUnit.Inch; num = s[..^2]; }
        else if (s.EndsWith("pt", StringComparison.Ordinal)) { unit = PdfLengthUnit.Pt; num = s[..^2]; }

        if (double.TryParse(num.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var val))
        {
            return unit.ToPoints(val);
        }
        return null;
    }

    /// <summary>解析纸张尺寸字符串，如 "a4"、"letter"、"210x297mm"、"8.5x11in"、"595x842"。</summary>
    public static (double WidthPt, double HeightPt)? ParsePaperSize(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim().ToLowerInvariant();
        switch (s)
        {
            case "a3": return (841.89, 1190.55);
            case "a4": return (595.28, 841.89);
            case "a5": return (419.53, 595.28);
            case "a6": return (297.64, 419.53);
            case "b5": return (498.90, 708.66);
            case "letter": return (612.0, 792.0);
            case "legal": return (612.0, 1008.0);
            case "tabloid": return (792.0, 1224.0);
        }

        var unit = PdfLengthUnit.Pt;
        if (s.EndsWith("mm", StringComparison.Ordinal)) { unit = PdfLengthUnit.Mm; s = s[..^2]; }
        else if (s.EndsWith("cm", StringComparison.Ordinal)) { unit = PdfLengthUnit.Cm; s = s[..^2]; }
        else if (s.EndsWith("in", StringComparison.Ordinal)) { unit = PdfLengthUnit.Inch; s = s[..^2]; }
        else if (s.EndsWith("pt", StringComparison.Ordinal)) { unit = PdfLengthUnit.Pt; s = s[..^2]; }

        var parts = s.Split(['x', '×', ',', '*'], StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 2
            && double.TryParse(parts[0].Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var w)
            && double.TryParse(parts[1].Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var h)
            && w > 1 && h > 1)
        {
            return (unit.ToPoints(w), unit.ToPoints(h));
        }
        return null;
    }

    public static string Format(double points, PdfLengthUnit unit, int decimals = 1)
    {
        var v = unit.FromPoints(points);
        return $"{Math.Round(v, decimals).ToString($"F{decimals}", System.Globalization.CultureInfo.InvariantCulture)} {unit.Symbol()}";
    }
}
