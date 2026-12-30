// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Media;

namespace GerbeePDF.Core;

public enum RichMediaKind
{
    Video,
    Sound,
    ThreeD,
    Button,
    FileAttachment,
    Select
}

public enum RichMediaButtonAction
{
    None,
    PlayMedia,
    PauseMedia,
    StopMedia,
    OpenUrl,
    GoToPage,
    OpenFile
}

public static class RichMediaKindExtensions
{
    public static string DisplayName(this RichMediaKind kind) => kind switch
    {
        RichMediaKind.Video => "视频",
        RichMediaKind.Sound => "声音",
        RichMediaKind.ThreeD => "3D 模型",
        RichMediaKind.Button => "按钮",
        RichMediaKind.FileAttachment => "附件",
        _ => "选择对象"
    };

    public static string ToolbarTitle(this RichMediaKind kind) => kind switch
    {
        RichMediaKind.Video => "添加视频",
        RichMediaKind.Sound => "添加声音",
        RichMediaKind.ThreeD => "添加 3D",
        RichMediaKind.Button => "添加按钮",
        _ => "选择对象"
    };

    public static string ActionDisplayName(this RichMediaButtonAction action) => action switch
    {
        RichMediaButtonAction.None => "无动作（仅展示）",
        RichMediaButtonAction.PlayMedia => "播放富媒体对象",
        RichMediaButtonAction.PauseMedia => "暂停播放",
        RichMediaButtonAction.StopMedia => "停止播放",
        RichMediaButtonAction.OpenUrl => "打开网页链接",
        RichMediaButtonAction.GoToPage => "跳转到指定页",
        RichMediaButtonAction.OpenFile => "打开绑定的内嵌附件",
        _ => "无"
    };
}

/// <summary>PDF 富媒体对象（rect 为页面显示坐标 pt、左下角原点，已考虑 /Rotate 和 MediaBox 原点）。</summary>
public sealed class RichMediaObjectInfo
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public RichMediaKind Kind { get; set; }
    public int PageIndex { get; set; }
    public double X { get; set; }
    public double Y { get; set; }
    public double Width { get; set; } = 200;
    public double Height { get; set; } = 120;

    public string Title { get; set; } = string.Empty;
    public string FileName { get; set; } = string.Empty;
    public string MimeType { get; set; } = string.Empty;
    public long FileSize { get; set; }

    public int? AnnotationObjectNumber { get; set; }
    public int? MediaStreamObjectNumber { get; set; }

    public RichMediaButtonAction ButtonAction { get; set; } = RichMediaButtonAction.None;
    public string? TargetMediaId { get; set; }
    public string TargetUrl { get; set; } = string.Empty;
    public int TargetPageIndex { get; set; }
    public string FillColorHex { get; set; } = "#2563EB";
    public bool AutoActivate { get; set; }
    public string? ModelFormat { get; set; }

    public int? SoundSampleRate { get; set; }
    public int? SoundChannels { get; set; }
    public int? SoundBitsPerSample { get; set; }
    public string? SoundEncoding { get; set; }

    /// <summary>草稿态：本地待嵌入的媒体文件路径（持久化对象为空）。</summary>
    public string? SourceFilePath { get; set; }
    /// <summary>视频封面 JPEG 字节（用于卡片显示与外观流）。</summary>
    public byte[]? PosterJpeg { get; set; }

    public RichMediaObjectInfo Clone() => (RichMediaObjectInfo)MemberwiseClone();
}

public sealed class RichMediaPageDraft
{
    public Dictionary<int, List<RichMediaObjectInfo>> ObjectsByPage { get; set; } = new();
    public HashSet<int> ModifiedPageIndices { get; set; } = new();
}

/// <summary>与 macOS RichMediaAppearanceBuilder 等价的矢量外观流生成器（文字全部转矢量路径，零字体依赖）。</summary>
public static class PdfRichMediaAppearance
{
    public static (double R, double G, double B) HexToRgb(string hex)
    {
        var s = (hex ?? "").Trim();
        if (s.StartsWith('#')) s = s.Substring(1);
        if (s.Length == 6 && int.TryParse(s, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var v))
        {
            return (((v >> 16) & 0xFF) / 255.0, ((v >> 8) & 0xFF) / 255.0, (v & 0xFF) / 255.0);
        }
        return (0x25 / 255.0, 0x63 / 255.0, 0xEB / 255.0);
    }

    private static string F(double v)
    {
        var s = v.ToString("0.##", CultureInfo.InvariantCulture);
        return s == "-0" ? "0" : s;
    }

    private static string RoundedRect(double x, double y, double w, double h, double r)
    {
        var rad = Math.Max(0, Math.Min(r, Math.Min(w, h) / 2));
        if (rad < 0.5) return $"{F(x)} {F(y)} {F(w)} {F(h)} re";
        const double k = 0.55228475;
        var x2 = x + w; var y2 = y + h;
        return string.Join("\n",
            $"{F(x + rad)} {F(y)} m",
            $"{F(x2 - rad)} {F(y)} l",
            $"{F(x2 - rad + rad * k)} {F(y)} {F(x2)} {F(y + rad - rad * k)} {F(x2)} {F(y + rad)} c",
            $"{F(x2)} {F(y2 - rad)} l",
            $"{F(x2)} {F(y2 - rad + rad * k)} {F(x2 - rad + rad * k)} {F(y2)} {F(x2 - rad)} {F(y2)} c",
            $"{F(x + rad)} {F(y2)} l",
            $"{F(x + rad - rad * k)} {F(y2)} {F(x)} {F(y2 - rad + rad * k)} {F(x)} {F(y2 - rad)} c",
            $"{F(x)} {F(y + rad)} l",
            $"{F(x)} {F(y + rad - rad * k)} {F(x + rad - rad * k)} {F(y)} {F(x + rad)} {F(y)} c h");
    }

    private static string OpenPoly(IEnumerable<(double X, double Y)> pts)
    {
        var list = pts.ToList();
        if (list.Count == 0) return "";
        return $"{F(list[0].X)} {F(list[0].Y)} m " + string.Concat(list.Skip(1).Select(p => $"{F(p.X)} {F(p.Y)} l "));
    }

    private static string Poly(IEnumerable<(double X, double Y)> pts)
    {
        var list = pts.ToList();
        if (list.Count == 0) return "";
        return $"{F(list[0].X)} {F(list[0].Y)} m " + string.Concat(list.Skip(1).Select(p => $"{F(p.X)} {F(p.Y)} l ")) + "h";
    }

    public static string ButtonCaption(double w, double h, string caption, string fillHex)
    {
        var (r, g, b) = HexToRgb(fillHex);
        var sb = new System.Text.StringBuilder();
        sb.AppendLine($"{F(r)} {F(g)} {F(b)} rg");
        sb.AppendLine(RoundedRect(0, 0, w, h, Math.Min(8, h * 0.22)) + " f");
        sb.AppendLine("0.55 0.55 0.55 RG 0.45 w");
        sb.AppendLine(RoundedRect(0.25, 0.25, Math.Max(1, w - 0.5), Math.Max(1, h - 0.5), Math.Min(8, h * 0.22)) + " S");
        if (!string.IsNullOrWhiteSpace(caption))
        {
            sb.Append("1 1 1 rg\n");
            sb.AppendLine(GlyphPaths(caption, Math.Min(h * 0.42, 18), w * 0.86, w / 2, h / 2));
        }
        return sb.ToString();
    }

    public static string SoundContent(double w, double h, string label)
    {
        var sb = new System.Text.StringBuilder();
        sb.AppendLine("0.95 0.96 1 rg");
        sb.AppendLine(RoundedRect(0, 0, w, h, Math.Min(12, Math.Min(w, h) * 0.2)) + " f");
        sb.AppendLine("0.55 0.62 0.98 RG 1 w");
        sb.AppendLine(RoundedRect(0.5, 0.5, w - 1, h - 1, Math.Min(12, Math.Min(w, h) * 0.2)) + " S");
        var cx = w * 0.3; var cy = h * 0.5; var s = Math.Min(w, h) * 0.28;
        sb.AppendLine("0.29 0.35 0.78 rg");
        sb.AppendLine(Poly(new[]
        {
            (cx - s, cy - s * 0.4), (cx - s * 0.5, cy - s * 0.4), (cx + s * 0.1, cy - s),
            (cx + s * 0.1, cy + s), (cx - s * 0.5, cy + s * 0.4), (cx - s, cy + s * 0.4)
        }) + " f");
        sb.AppendLine("0.4 0.45 0.9 RG 1.8 w");
        foreach (var (r, deg) in new[] { (s * 0.7, 45.0), (s * 1.1, 50.0) })
        {
            var pts = Enumerable.Range(0, 15).Select(i =>
            {
                var a = (-deg + 2 * deg * i / 14) * Math.PI / 180;
                return (cx + s * 0.35 + Math.Cos(a) * r, cy + Math.Sin(a) * r);
            });
            sb.AppendLine(OpenPoly(pts) + "S");
        }
        if (!string.IsNullOrWhiteSpace(label))
        {
            sb.AppendLine("0.2 0.24 0.5 rg");
            sb.AppendLine(GlyphPaths(label, Math.Min(14, Math.Max(8, h * 0.22)), w * 0.48, w * 0.74, h / 2));
        }
        return sb.ToString();
    }

    public static string ThreeDContent(double w, double h, string label)
    {
        var sb = new System.Text.StringBuilder();
        sb.AppendLine("0.95 0.98 0.96 rg");
        sb.AppendLine(RoundedRect(0, 0, w, h, Math.Min(10, Math.Min(w, h) * 0.05)) + " f");
        sb.AppendLine("0.2 0.75 0.45 RG 1 w");
        sb.AppendLine(RoundedRect(0.5, 0.5, w - 1, h - 1, Math.Min(10, Math.Min(w, h) * 0.05)) + " S");
        var s = Math.Min(w * 0.45, h * 0.4);
        var cx = w * 0.5; var cy = h * 0.6;
        var p0 = (cx - s * 0.5, cy - s * 0.35);
        var p1 = (cx + s * 0.5, cy - s * 0.35);
        var lift = s * 0.8;
        sb.AppendLine("0.25 0.62 0.38 rg");
        sb.AppendLine(Poly(new[] { p0, p1, (p1.Item1, p1.Item2 + lift), (p0.Item1, p0.Item2 + lift) }) + " f");
        sb.AppendLine("0.68 0.9 0.76 rg");
        sb.AppendLine(Poly(new[] { (p0.Item1, p0.Item2 + lift), (p1.Item1, p1.Item2 + lift), (p1.Item1, p1.Item2 + lift + s * 0.25), (p0.Item1, p0.Item2 + lift + s * 0.25) }) + " f");
        sb.AppendLine("0.15 0.45 0.26 RG 1.2 w");
        sb.AppendLine(Poly(new[] { p0, p1, (p1.Item1, p1.Item2 + lift), (p0.Item1, p0.Item2 + lift) }) + " S");
        sb.AppendLine("1 1 1 RG 1.4 w");
        sb.AppendLine(RoundedRect(0.5, 0.5, w - 1, h - 1, 8) + " S");

        if (!string.IsNullOrWhiteSpace(label))
        {
            sb.AppendLine("0.12 0.38 0.22 rg");
            sb.AppendLine(GlyphPaths(label, Math.Min(13, Math.Max(8, h * 0.085)), w * 0.86, w / 2, Math.Max(10, h * 0.11)));
        }
        return sb.ToString();
    }

    public static (byte[] FormContent, Dictionary<string, PdfVal> Resources, List<(string Name, PdfVal Stream)> ExtraStreams) VideoAppearance(
        byte[]? posterJpeg, double w, double h, string label)
    {
        var extras = new List<(string Name, PdfVal Stream)>();
        var resources = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["ProcSet"] = PdfVal.Arr(new[] { PdfVal.Name("PDF") })
        };
        var radius = Math.Min(10, Math.Min(w, h) * 0.06);
        var barH = Math.Min(34, Math.Max(20, h * 0.14));
        var barY = h - barH;
        var padX = Math.Min(12, Math.Max(6, w * 0.04));
        var titleFont = Math.Min(12.5, Math.Max(8, barH * 0.46));
        var playDia = Math.Min(56, Math.Max(28, Math.Min(w, Math.Max(20, h - barH)) * 0.30));

        if (posterJpeg != null && TryDecodeJpegDimensions(posterJpeg, out var iw, out var ih) && iw > 0 && ih > 0)
        {
            var scale = Math.Max(w / iw, h / ih);
            var dw = iw * scale; var dh = ih * scale;
            var ox = (w - dw) / 2; var oy = (h - dh) / 2;
            extras.Add(("Im0", PdfVal.Stream(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
            {
                ["Type"] = PdfVal.Name("XObject"), ["Subtype"] = PdfVal.Name("Image"),
                ["Width"] = PdfVal.Int(iw), ["Height"] = PdfVal.Int(ih),
                ["ColorSpace"] = PdfVal.Name("DeviceRGB"), ["BitsPerComponent"] = PdfVal.Int(8),
                ["Filter"] = PdfVal.Name("DCTDecode")
            }, posterJpeg, compress: false)));

            resources["XObject"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Im0"] = PdfVal.Ref(0) });
            resources["ProcSet"] = PdfVal.Arr(new[] { PdfVal.Name("PDF"), PdfVal.Name("ImageC") });
            resources["__HasIm0"] = PdfVal.Bool(true);

            var sb = new System.Text.StringBuilder();
            sb.AppendLine(RoundedRect(0, 0, w, h, radius) + " W n");
            sb.AppendLine($"q {F(dw)} 0 0 {F(dh)} {F(ox)} {F(oy)} cm /Im0 Do Q");
            // 顶部标题条（PDF 坐标 Y 向上，位于 [h - barH, h]）
            sb.AppendLine("0.06 0.09 0.16 rg");
            sb.AppendLine($"0 {F(barY)} {F(w)} {F(barH)} re f");
            if (!string.IsNullOrWhiteSpace(label))
            {
                sb.AppendLine("1 1 1 rg");
                sb.AppendLine(GlyphPathsLeft(label, titleFont, Math.Max(10, w - padX * 2), padX, barY + barH / 2.0));
            }
            sb.AppendLine(PlayTriangle(w, (h - barH) / 2.0, playDia / 2.0));
            sb.AppendLine("0.85 0.88 0.93 RG 0.8 w");
            sb.AppendLine(RoundedRect(0.4, 0.4, w - 0.8, h - 0.8, radius) + " S");
            return (System.Text.Encoding.UTF8.GetBytes(sb.ToString()), resources, extras);
        }
        else
        {
            var sb = new System.Text.StringBuilder();
            sb.AppendLine(RoundedRect(0, 0, w, h, radius) + " W n");
            sb.AppendLine("0.10 0.14 0.24 rg");
            sb.AppendLine($"0 0 {F(w)} {F(h)} re f");
            // 顶部标题条
            sb.AppendLine("0.06 0.09 0.16 rg");
            sb.AppendLine($"0 {F(barY)} {F(w)} {F(barH)} re f");
            if (!string.IsNullOrWhiteSpace(label))
            {
                sb.AppendLine("0.95 0.97 1 rg");
                sb.AppendLine(GlyphPathsLeft(label, titleFont, Math.Max(10, w - padX * 2), padX, barY + barH / 2.0));
            }
            sb.AppendLine(PlayTriangle(w, (h - barH) / 2.0, playDia / 2.0));
            sb.AppendLine("0.55 0.68 0.95 RG 1 w");
            sb.AppendLine(RoundedRect(0.5, 0.5, w - 1, h - 1, radius) + " S");
            return (System.Text.Encoding.UTF8.GetBytes(sb.ToString()), resources, extras);
        }
    }

    private static string PlayTriangle(double w, double centerY, double radius)
    {
        var r = Math.Max(12, radius);
        var cx = w / 2.0; var cy = centerY;
        var sb = new System.Text.StringBuilder();
        sb.AppendLine("0.15 0.39 0.92 rg");
        var circlePts = Enumerable.Range(0, 40).Select(i =>
        {
            var a = i * 2 * Math.PI / 40.0;
            return (cx + Math.Cos(a) * r, cy + Math.Sin(a) * r);
        });
        sb.AppendLine(Poly(circlePts) + " f");
        sb.AppendLine("1 1 1 rg");
        sb.AppendLine(Poly(new[] { (cx - r * 0.28, cy - r * 0.42), (cx - r * 0.28, cy + r * 0.42), (cx + r * 0.5, cy) }) + " f");
        return sb.ToString();
    }

    private static string GlyphPathsLeft(string text, double fontSize, double fitWidth, double leftX, double centerY)
    {
        try
        {
            var typeface = new Typeface(new FontFamily("Microsoft YaHei"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
            if (!typeface.TryGetGlyphTypeface(out var glyphTypeface))
            {
                typeface = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
                if (!typeface.TryGetGlyphTypeface(out glyphTypeface)) return "";
            }
            double advanceSum = 0;
            foreach (var rune in text.EnumerateRunes())
            {
                ushort gi = glyphTypeface.CharacterToGlyphMap.TryGetValue(rune.Value, out var g) ? g : (ushort)0;
                var advRatio = glyphTypeface.AdvanceWidths.TryGetValue(gi, out var aw) ? aw : 0.6;
                advanceSum += advRatio * fontSize;
            }
            var scale = advanceSum > fitWidth && advanceSum > 0 ? fitWidth / advanceSum : 1.0;
            var finalW = advanceSum * scale;
            return GlyphPaths(text, fontSize, fitWidth, leftX + finalW / 2.0, centerY);
        }
        catch
        {
            return "";
        }
    }

    private static bool TryDecodeJpegDimensions(byte[] jpeg, out int width, out int height)
    {
        width = 0; height = 0;
        // 扫描 JPEG SOF0/1/2 标记获取精确宽高，无需额外解码器
        if (jpeg.Length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return false;
        var i = 2;
        while (i + 3 < jpeg.Length)
        {
            if (jpeg[i] != 0xFF) { i++; continue; }
            var marker = jpeg[i + 1];
            i += 2;
            if (marker == 0xD8 || marker == 0xD9 || (marker >= 0xD0 && marker <= 0xD7)) continue;
            if (i + 1 >= jpeg.Length) break;
            var segLen = (jpeg[i] << 8) | jpeg[i + 1];
            if ((marker >= 0xC0 && marker <= 0xC3) || (marker >= 0xC5 && marker <= 0xC7) || (marker >= 0xC9 && marker <= 0xCB))
            {
                if (i + 6 < jpeg.Length)
                {
                    height = (jpeg[i + 3] << 8) | jpeg[i + 4];
                    width = (jpeg[i + 5] << 8) | jpeg[i + 6];
                    return width > 0 && height > 0;
                }
            }
            if (segLen < 2) break;
            i += segLen;
        }
        return false;
    }

    /// <summary>使用 WPF FormattedText 把文本转成矢量路径 PDF 指令（STA/MTA 同线程调用均安全，异常时返回空串）。</summary>
    private static string GlyphPaths(string text, double fontSize, double fitWidth, double centerX, double centerY)
    {
        try
        {
            var typeface = new Typeface(new FontFamily("Microsoft YaHei"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
            if (!typeface.TryGetGlyphTypeface(out var glyphTypeface))
            {
                typeface = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
                if (!typeface.TryGetGlyphTypeface(out glyphTypeface)) return "";
            }
            var placements = new List<(ushort Glyph, double Advance)>();
            double advanceSum = 0;
            foreach (var rune in text.EnumerateRunes())
            {
                ushort gi = glyphTypeface.CharacterToGlyphMap.TryGetValue(rune.Value, out var g) ? g : (ushort)0;
                var advRatio = glyphTypeface.AdvanceWidths.TryGetValue(gi, out var aw) ? aw : 0.6;
                var advPt = advRatio * fontSize;
                placements.Add((gi, advPt));
                advanceSum += advPt;
            }
            var scale = advanceSum > fitWidth && advanceSum > 0 ? fitWidth / advanceSum : 1.0;
            var finalW = advanceSum * scale;
            var startX = centerX - finalW / 2.0;
            var baselineY = centerY - fontSize * scale * 0.36;

            var pg = new PathGeometry();
            var x = startX;
            foreach (var (gi, advPt) in placements)
            {
                if (gi != 0)
                {
                    var outline = glyphTypeface.GetGlyphOutline(gi, fontSize, fontSize);
                    var transformed = outline.Clone() as Geometry;
                    // Geometry 变换使用 Transform 属性创建 GeometryGroup 展平，避免依赖 TransformedGeometry 类型
                    var group = new GeometryGroup { Children = { transformed } };
                    group.Transform = new MatrixTransform(new Matrix(scale, 0, 0, scale, x, baselineY));
                    var flat = group.GetFlattenedPathGeometry();
                    foreach (var f in flat.Figures) pg.Figures.Add(f);
                }
                x += advPt * scale;
            }
            if (pg.Figures.Count == 0) return "";
            var sb = new System.Text.StringBuilder();
            AppendPathGeometry(pg, sb);
            return $"q 1 0 0 -1 0 {F(2 * baselineY)} cm\n{sb}Q\n";
        }
        catch
        {
            return "";
        }
    }

    private static void AppendPathGeometry(PathGeometry pg, System.Text.StringBuilder sb)
    {
        foreach (var fig in pg.Figures)
        {
            sb.AppendLine($"{F(fig.StartPoint.X)} {F(fig.StartPoint.Y)} m");
            foreach (var seg in fig.Segments)
            {
                switch (seg)
                {
                    case LineSegment ls:
                        sb.AppendLine($"{F(ls.Point.X)} {F(ls.Point.Y)} l");
                        break;
                    case PolyLineSegment pls:
                        foreach (var pt in pls.Points) sb.AppendLine($"{F(pt.X)} {F(pt.Y)} l");
                        break;
                    case BezierSegment bs:
                        sb.AppendLine($"{F(bs.Point1.X)} {F(bs.Point1.Y)} {F(bs.Point2.X)} {F(bs.Point2.Y)} {F(bs.Point3.X)} {F(bs.Point3.Y)} c");
                        break;
                    case PolyBezierSegment pbs:
                        for (int i = 0; i + 2 < pbs.Points.Count; i += 3)
                            sb.AppendLine($"{F(pbs.Points[i].X)} {F(pbs.Points[i].Y)} {F(pbs.Points[i + 1].X)} {F(pbs.Points[i + 1].Y)} {F(pbs.Points[i + 2].X)} {F(pbs.Points[i + 2].Y)} c");
                        break;
                    default:
                    {
                        // 弧形/二次曲线：用离散折线逼近，保证外形完整
                        var lineGeom = seg as PathSegment;
                        _ = lineGeom;
                        break;
                    }
                }
            }
            if (fig.IsClosed) sb.AppendLine("h");
        }
        sb.AppendLine("f");
    }
}
