// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text.Json;

namespace GerbeePDF.Core;

public enum AppAppearanceMode
{
    System,
    Light,
    Dark
}

public enum PdfDisplayFilterMode
{
    Original,
    Inverted,
    Grayscale,
    PaperGray
}

public sealed class AppearanceSettings
{
    public AppAppearanceMode Theme { get; set; } = AppAppearanceMode.System;
    public PdfDisplayFilterMode PdfMode { get; set; } = PdfDisplayFilterMode.Original;
}

/// <summary>
/// 暗黑模式与 PDF 页面非破坏性显示滤镜设置服务（#14）。
/// 滤镜仅作用于阅读区显示位图，绝不影响缩略图、导出图片、打印或原 PDF 内容。
/// </summary>
public static class PdfAppearanceService
{
    public static string SettingsPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "appearance.json");

    public static AppearanceSettings Load()
    {
        if (!File.Exists(SettingsPath)) return new AppearanceSettings();
        try
        {
            return JsonSerializer.Deserialize<AppearanceSettings>(File.ReadAllText(SettingsPath)) ?? new AppearanceSettings();
        }
        catch { return new AppearanceSettings(); }
    }

    public static void Save(AppearanceSettings settings)
    {
        var dir = Path.GetDirectoryName(SettingsPath)!;
        Directory.CreateDirectory(dir);
        File.WriteAllText(SettingsPath, JsonSerializer.Serialize(settings, new JsonSerializerOptions { WriteIndented = true }));
    }

    public static RenderedBitmapData ApplyDisplayFilter(RenderedBitmapData src, PdfDisplayFilterMode mode)
    {
        if (mode == PdfDisplayFilterMode.Original) return src;
        var outBytes = new byte[src.BgraPixels.Length];
        Buffer.BlockCopy(src.BgraPixels, 0, outBytes, 0, outBytes.Length);

        for (var i = 0; i + 3 < outBytes.Length; i += 4)
        {
            byte b = outBytes[i], g = outBytes[i + 1], r = outBytes[i + 2];
            switch (mode)
            {
                case PdfDisplayFilterMode.Inverted:
                    outBytes[i] = (byte)(255 - b);
                    outBytes[i + 1] = (byte)(255 - g);
                    outBytes[i + 2] = (byte)(255 - r);
                    break;
                case PdfDisplayFilterMode.Grayscale:
                {
                    var gray = (byte)Math.Clamp(0.299 * r + 0.587 * g + 0.114 * b, 0, 255);
                    outBytes[i] = outBytes[i + 1] = outBytes[i + 2] = gray;
                    break;
                }
                case PdfDisplayFilterMode.PaperGray:
                {
                    // 降饱和 + 柔和提亮，模仿纸灰护眼效果
                    var lum = 0.299 * r + 0.587 * g + 0.114 * b;
                    var nr = Math.Clamp((lum * 0.8 + r * 0.2) * 0.88 + 20, 0, 240);
                    var ng = Math.Clamp((lum * 0.8 + g * 0.2) * 0.87 + 19, 0, 238);
                    var nb = Math.Clamp((lum * 0.8 + b * 0.2) * 0.84 + 16, 0, 230);
                    outBytes[i] = (byte)nb;
                    outBytes[i + 1] = (byte)ng;
                    outBytes[i + 2] = (byte)nr;
                    break;
                }
            }
        }
        return new RenderedBitmapData(outBytes, src.Width, src.Height, src.Stride);
    }
}
