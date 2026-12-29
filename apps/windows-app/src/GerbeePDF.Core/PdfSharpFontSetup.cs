// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections.Concurrent;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Media;
using PdfSharp.Fonts;

namespace GerbeePDF.Core;

/// <summary>
/// Windows 字体解析器：为 PDFsharp 6.2.4 提供稳定的中英文 TrueType (.ttf/.ttc 解包) 嵌入字体。
/// 兼容基础 Sans/Mono 字体通道，并支持按系统已安装 WPF 字体家族动态解析任意选中字体。
/// </summary>
public sealed class WindowsCjkFontResolver : IFontResolver
{
    public const string SansFamily = "GerbeeSans";
    public const string MonoFamily = "GerbeeMono";

    private sealed record DynamicFontSource(string Path, int FaceIndex, bool IsRegularStyle, bool IsBoldStyle, bool IsItalicStyle);

    private static readonly object Sync = new();
    private static bool _registered;

    private readonly string _regularPath;
    private readonly string _boldPath;
    private readonly string _italicPath;
    private readonly string _monoPath;
    private readonly ConcurrentDictionary<string, DynamicFontSource> _dynamicFaces = new(StringComparer.OrdinalIgnoreCase);

    public static void EnsureRegistered()
    {
        lock (Sync)
        {
            if (_registered)
            {
                return;
            }

            if (GlobalFontSettings.FontResolver is null)
            {
                GlobalFontSettings.FontResolver = new WindowsCjkFontResolver();
            }

            _registered = true;
        }
    }

    private static readonly string[] CjkCandidateFonts =
    [
        "Deng.ttf", "simhei.ttf", "simfang.ttf", "simkai.ttf",
        "msyh.ttc", "simsun.ttc", "msjh.ttc", "YuGothR.ttc"
    ];

    /// <summary>当前系统是否安装了可用的 CJK 字体（英文 Windows Server CI 可能未预装中文字体）。</summary>
    public static bool HasCjkFontInstalled()
    {
        var fontsDir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
        if (string.IsNullOrWhiteSpace(fontsDir) || !Directory.Exists(fontsDir))
        {
            fontsDir = @"C:\Windows\Fonts";
        }
        return CjkCandidateFonts.Any(name => File.Exists(Path.Combine(fontsDir, name)));
    }

    private WindowsCjkFontResolver()
    {
        var fontsDir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
        if (string.IsNullOrWhiteSpace(fontsDir) || !Directory.Exists(fontsDir))
        {
            fontsDir = @"C:\Windows\Fonts";
        }

        _regularPath = FindFirst(fontsDir,
            "Deng.ttf", "simhei.ttf", "simfang.ttf", "simkai.ttf",
            "msyh.ttc", "simsun.ttc", "msjh.ttc", "YuGothR.ttc",
            "segoeui.ttf", "arial.ttf", "calibri.ttf", "tahoma.ttf");

        _boldPath = FindFirst(fontsDir,
            "Dengb.ttf", "simhei.ttf", "Deng.ttf",
            "msyhbd.ttc", "msyh.ttc", "simsun.ttc",
            "segoeuib.ttf", "arialbd.ttf", "calibrib.ttf", "tahomabd.ttf");

        _italicPath = FindFirst(fontsDir,
            "simkai.ttf", "Deng.ttf", "msyh.ttc", "simsun.ttc",
            "segoeuii.ttf", "ariali.ttf", "calibrii.ttf");

        _monoPath = FindFirst(fontsDir,
            "consola.ttf", "cour.ttf", "lucon.ttf",
            "Deng.ttf", "msyh.ttc", "arial.ttf");
    }

    private static string FindFirst(string dir, params string[] candidates)
    {
        foreach (var name in candidates)
        {
            var full = Path.Combine(dir, name);
            if (File.Exists(full))
            {
                return full;
            }
        }

        if (Directory.Exists(dir))
        {
            var anyTtf = Directory.EnumerateFiles(dir, "*.ttf").FirstOrDefault();
            if (anyTtf is not null)
            {
                return anyTtf;
            }
        }

        return Path.Combine(dir, "arial.ttf");
    }

    public FontResolverInfo? ResolveTypeface(string familyName, bool isBold, bool isItalic)
    {
        var trimmed = (familyName ?? string.Empty).Trim();
        var lower = trimmed.ToLowerInvariant();

        if (!string.IsNullOrEmpty(trimmed)
            && !lower.Equals("gerbeesans", StringComparison.OrdinalIgnoreCase)
            && !lower.Equals("gerbeemono", StringComparison.OrdinalIgnoreCase))
        {
            var dynamicInfo = TryResolveInstalledWpfFont(trimmed, isBold, isItalic);
            if (dynamicInfo is not null)
            {
                return dynamicInfo;
            }
        }

        if (lower.Contains("mono") || lower.Contains("consola") || lower.Contains("courier"))
        {
            return new FontResolverInfo("gerbee-mono", mustSimulateBold: isBold, mustSimulateItalic: isItalic);
        }

        if (isBold && isItalic)
        {
            return new FontResolverInfo("gerbee-bold", mustSimulateBold: false, mustSimulateItalic: true);
        }

        if (isBold)
        {
            return new FontResolverInfo("gerbee-bold");
        }

        if (isItalic)
        {
            return new FontResolverInfo("gerbee-italic");
        }

        return new FontResolverInfo("gerbee-regular");
    }

    public byte[]? GetFont(string faceName)
    {
        if (_dynamicFaces.TryGetValue(faceName, out var dyn) && File.Exists(dyn.Path))
        {
            try
            {
                var raw = File.ReadAllBytes(dyn.Path);
                if (IsTtcHeader(raw))
                {
                    if (TryExtractTrueTypeFromTtc(raw, dyn.FaceIndex, out var extracted))
                    {
                        return extracted;
                    }
                }
                else if (IsTrueTypeSfnt(raw))
                {
                    return raw;
                }
            }
            catch
            {
                // 失败则安全回退到基础字体
            }

            var fallback = dyn.IsBoldStyle ? _boldPath : (dyn.IsItalicStyle ? _italicPath : _regularPath);
            return LoadTrueTypeBytes(fallback);
        }

        var path = faceName switch
        {
            "gerbee-bold" => _boldPath,
            "gerbee-italic" => _italicPath,
            "gerbee-mono" => _monoPath,
            _ => _regularPath
        };

        return LoadTrueTypeBytes(path);
    }

    private static byte[]? LoadTrueTypeBytes(string path, int faceIndex = 0)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return null;
        var raw = File.ReadAllBytes(path);
        if (IsTtcHeader(raw))
        {
            return TryExtractTrueTypeFromTtc(raw, faceIndex, out var extracted) ? extracted : null;
        }
        return raw;
    }

    private FontResolverInfo? TryResolveInstalledWpfFont(string familyName, bool isBold, bool isItalic)
    {
        try
        {
            var matched = FindWpfFontFamily(familyName);
            if (matched is null)
            {
                return null;
            }

            var weight = isBold ? FontWeights.Bold : FontWeights.Normal;
            var style = isItalic ? FontStyles.Italic : FontStyles.Normal;
            var typeface = new Typeface(matched, style, weight, FontStretches.Normal);
            if (!typeface.TryGetGlyphTypeface(out var glyph) || glyph.FontUri is null || !glyph.FontUri.IsFile)
            {
                return null;
            }

            var localPath = glyph.FontUri.LocalPath;
            if (!File.Exists(localPath))
            {
                return null;
            }

            // 跳过 PDFsharp 6.2.4 不支持子集嵌入的 CFF .otf 字体
            if (localPath.EndsWith(".otf", StringComparison.OrdinalIgnoreCase) || IsCffOpenTypeFile(localPath))
            {
                return null;
            }

            var faceIdx = 0;
            var frag = glyph.FontUri.Fragment;
            if (!string.IsNullOrEmpty(frag) && frag.StartsWith('#') && int.TryParse(frag[1..], NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsedIdx))
            {
                faceIdx = Math.Max(0, parsedIdx);
            }

            if (localPath.EndsWith(".ttc", StringComparison.OrdinalIgnoreCase))
            {
                // 确认目标面确实是 TrueType 轮廓，且解包有效
                using var fs = File.OpenRead(localPath);
                var header = new byte[Math.Min(4096, (int)Math.Min(fs.Length, 4096))];
                var read = fs.Read(header, 0, header.Length);
                if (read < 16 || !IsTtcHeader(header))
                {
                    return null;
                }
            }

            var actualBold = glyph.Weight >= FontWeights.SemiBold;
            var actualItalic = glyph.Style != FontStyles.Normal;
            var simBold = isBold && !actualBold;
            var simItalic = isItalic && !actualItalic;

            var faceKey = $"dyn|{familyName.ToLowerInvariant()}|{(isBold ? 1 : 0)}|{(isItalic ? 1 : 0)}";
            _dynamicFaces[faceKey] = new DynamicFontSource(localPath, faceIdx, !isBold && !isItalic, isBold, isItalic);
            return new FontResolverInfo(faceKey, simBold, simItalic);
        }
        catch
        {
            return null;
        }
    }

    internal static FontFamily? FindWpfFontFamily(string familyName)
    {
        if (string.IsNullOrWhiteSpace(familyName))
        {
            return null;
        }

        var target = familyName.Trim();
        var targetCompact = target.Replace(" ", "", StringComparison.Ordinal);

        foreach (var fam in Fonts.SystemFontFamilies)
        {
            if (string.Equals(fam.Source, target, StringComparison.OrdinalIgnoreCase))
            {
                return fam;
            }

            foreach (var name in fam.FamilyNames.Values)
            {
                if (string.Equals(name, target, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(name.Replace(" ", "", StringComparison.Ordinal), targetCompact, StringComparison.OrdinalIgnoreCase))
                {
                    return fam;
                }
            }
        }

        return null;
    }

    internal static bool IsTrueTypeCompatibleUri(Uri? fontUri)
    {
        if (fontUri is null || !fontUri.IsFile)
        {
            return false;
        }

        var path = fontUri.LocalPath;
        if (!File.Exists(path))
        {
            return false;
        }

        if (path.EndsWith(".otf", StringComparison.OrdinalIgnoreCase) || IsCffOpenTypeFile(path))
        {
            return false;
        }

        return true;
    }

    private static bool IsCffOpenTypeFile(string path)
    {
        try
        {
            using var fs = File.OpenRead(path);
            Span<byte> buf = stackalloc byte[4];
            if (fs.Read(buf) < 4) return false;
            return buf[0] == (byte)'O' && buf[1] == (byte)'T' && buf[2] == (byte)'T' && buf[3] == (byte)'O';
        }
        catch
        {
            return true;
        }
    }

    private static bool IsTtcHeader(ReadOnlySpan<byte> data) =>
        data.Length >= 16 && data[0] == (byte)'t' && data[1] == (byte)'t' && data[2] == (byte)'c' && data[3] == (byte)'f';

    private static bool IsTrueTypeSfnt(ReadOnlySpan<byte> data)
    {
        if (data.Length < 12) return false;
        // TrueType SFNT: 0x00010000 or 'true' (0x74727565)
        return (data[0] == 0x00 && data[1] == 0x01 && data[2] == 0x00 && data[3] == 0x00)
            || (data[0] == (byte)'t' && data[1] == (byte)'r' && data[2] == (byte)'u' && data[3] == (byte)'e');
    }

    /// <summary>
    /// 从 Windows TrueType Collection (.ttc) 提取指定面索引的独立单字体 (.ttf) SFNT 字节流，供 PDFsharp 6.2.4 子集嵌入。
    /// </summary>
    internal static bool TryExtractTrueTypeFromTtc(byte[] ttcData, int requestedFaceIndex, out byte[] ttfBytes)
    {
        ttfBytes = [];
        if (!IsTtcHeader(ttcData))
        {
            return false;
        }

        var numFonts = ReadUInt32BE(ttcData, 8);
        if (numFonts == 0 || numFonts > 128 || ttcData.Length < 12 + (int)numFonts * 4)
        {
            return false;
        }

        var faceIndex = Math.Clamp(requestedFaceIndex, 0, (int)numFonts - 1);
        var sfntOffset = (int)ReadUInt32BE(ttcData, 12 + faceIndex * 4);
        if (sfntOffset <= 0 || sfntOffset + 12 > ttcData.Length)
        {
            return false;
        }

        // 只提取 TrueType 轮廓面（排除 OTTO CFF）
        var ver0 = ttcData[sfntOffset];
        var ver1 = ttcData[sfntOffset + 1];
        var isTtfFace = (ver0 == 0x00 && ver1 == 0x01 && ttcData[sfntOffset + 2] == 0x00 && ttcData[sfntOffset + 3] == 0x00)
            || (ver0 == (byte)'t' && ver1 == (byte)'r' && ttcData[sfntOffset + 2] == (byte)'u' && ttcData[sfntOffset + 3] == (byte)'e');
        if (!isTtfFace)
        {
            return false;
        }

        var numTables = (ttcData[sfntOffset + 4] << 8) | ttcData[sfntOffset + 5];
        if (numTables <= 0 || numTables > 256 || sfntOffset + 12 + numTables * 16 > ttcData.Length)
        {
            return false;
        }

        var headerAndDirLen = 12 + numTables * 16;
        var totalSize = headerAndDirLen;
        for (var i = 0; i < numTables; i++)
        {
            var recOff = sfntOffset + 12 + i * 16;
            var srcOffset = ReadUInt32BE(ttcData, recOff + 8);
            var length = ReadUInt32BE(ttcData, recOff + 12);
            if (srcOffset + length > (uint)ttcData.Length || length > 64 * 1024 * 1024)
            {
                return false;
            }
            var padded = ((int)length + 3) & ~3;
            totalSize += padded;
        }

        var output = new byte[totalSize];
        Buffer.BlockCopy(ttcData, sfntOffset, output, 0, 12);

        var writeCursor = headerAndDirLen;
        for (var i = 0; i < numTables; i++)
        {
            var srcRecOff = sfntOffset + 12 + i * 16;
            var dstRecOff = 12 + i * 16;

            // Tag + CheckSum
            Buffer.BlockCopy(ttcData, srcRecOff, output, dstRecOff, 8);
            var srcTableOff = (int)ReadUInt32BE(ttcData, srcRecOff + 8);
            var length = (int)ReadUInt32BE(ttcData, srcRecOff + 12);

            WriteUInt32BE(output, dstRecOff + 8, (uint)writeCursor);
            Buffer.BlockCopy(ttcData, srcRecOff + 12, output, dstRecOff + 12, 4);

            Buffer.BlockCopy(ttcData, srcTableOff, output, writeCursor, length);
            writeCursor += (length + 3) & ~3;
        }

        ttfBytes = output;
        return true;
    }

    private static uint ReadUInt32BE(byte[] buf, int offset) =>
        ((uint)buf[offset] << 24)
        | ((uint)buf[offset + 1] << 16)
        | ((uint)buf[offset + 2] << 8)
        | buf[offset + 3];

    private static void WriteUInt32BE(byte[] buf, int offset, uint val)
    {
        buf[offset] = (byte)(val >> 24);
        buf[offset + 1] = (byte)((val >> 16) & 0xFF);
        buf[offset + 2] = (byte)((val >> 8) & 0xFF);
        buf[offset + 3] = (byte)(val & 0xFF);
    }
}
