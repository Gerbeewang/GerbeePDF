// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using PdfSharp.Fonts;

namespace GerbeePDF.Core;

/// <summary>
/// Windows 字体解析器：为 PDFsharp 6.2.4 提供稳定的中英文 TrueType (.ttf) 嵌入字体。
/// 优先使用 Windows 内置纯 .ttf 中文字体（等线 Deng.ttf / 黑体 simhei.ttf / 楷体 simkai.ttf），
/// 避免 .ttc 集合文件解析差异；在无中文字体的英文 CI 环境（如 windows-latest）自动降级到 Segoe UI / Arial。
/// </summary>
public sealed class WindowsCjkFontResolver : IFontResolver
{
    public const string SansFamily = "GerbeeSans";
    public const string MonoFamily = "GerbeeMono";

    private static readonly object Sync = new();
    private static bool _registered;

    private readonly string _regularPath;
    private readonly string _boldPath;
    private readonly string _italicPath;
    private readonly string _monoPath;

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

    private WindowsCjkFontResolver()
    {
        var fontsDir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
        if (string.IsNullOrWhiteSpace(fontsDir) || !Directory.Exists(fontsDir))
        {
            fontsDir = @"C:\Windows\Fonts";
        }

        _regularPath = FindFirst(fontsDir,
            "Deng.ttf", "simhei.ttf", "simfang.ttf", "simkai.ttf",
            "segoeui.ttf", "arial.ttf", "calibri.ttf", "tahoma.ttf");

        _boldPath = FindFirst(fontsDir,
            "Dengb.ttf", "simhei.ttf", "Deng.ttf",
            "segoeuib.ttf", "arialbd.ttf", "calibrib.ttf", "tahomabd.ttf");

        _italicPath = FindFirst(fontsDir,
            "simkai.ttf", "Deng.ttf",
            "segoeuii.ttf", "ariali.ttf", "calibrii.ttf");

        _monoPath = FindFirst(fontsDir,
            "consola.ttf", "cour.ttf", "lucon.ttf",
            "Deng.ttf", "arial.ttf");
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
        var lower = (familyName ?? "").ToLowerInvariant();
        if (lower.Contains("mono") || lower.Contains("consola") || lower.Contains("courier"))
        {
            return new FontResolverInfo("gerbee-mono");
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
        var path = faceName switch
        {
            "gerbee-bold" => _boldPath,
            "gerbee-italic" => _italicPath,
            "gerbee-mono" => _monoPath,
            _ => _regularPath
        };

        return File.Exists(path) ? File.ReadAllBytes(path) : null;
    }
}
