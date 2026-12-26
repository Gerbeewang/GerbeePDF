// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using Windows.Media.Ocr;

namespace GerbeePDF.Ocr;

public sealed record OcrLanguageInfo(string LanguageTag, string DisplayName);

/// <summary>
/// Windows 原生离线 OCR（Windows.Media.Ocr）可用性探测。
/// 系统未安装 OCR 语言包时仅返回空列表，不影响主程序启动。
/// </summary>
public static class WindowsOcrAvailability
{
    public static IReadOnlyList<OcrLanguageInfo> GetInstalledLanguages()
    {
        try
        {
            var langs = OcrEngine.AvailableRecognizerLanguages;
            if (langs is null || langs.Count == 0)
            {
                return Array.Empty<OcrLanguageInfo>();
            }

            return langs
                .Select(l => new OcrLanguageInfo(l.LanguageTag, l.DisplayName))
                .ToList();
        }
        catch
        {
            return Array.Empty<OcrLanguageInfo>();
        }
    }

    public static bool IsSupportedOnCurrentSystem => GetInstalledLanguages().Count > 0;
}
