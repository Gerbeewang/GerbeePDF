// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Reflection;

namespace GerbeePDF.Core;

/// <summary>
/// GerbeePDF Windows 版应用元信息（版本号由根目录 VERSION 在编译期自动注入）。
/// </summary>
public static class GerbeeAppInfo
{
    public const string AppName = "GerbeePDF";
    public const string GithubOwner = "Gerbeewang";
    public const string GithubRepo = "GerbeePDF";
    public const string GithubUrl = "https://github.com/Gerbeewang/GerbeePDF";
    public const string ReleasesUrl = "https://github.com/Gerbeewang/GerbeePDF/releases";
    public const string ReleasesApiUrl = "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest";
    public const string ReleasesListApiUrl = "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases?per_page=30";
    public const string MirrorBaseUrl = "http://www.gerbee.top:18888/mirror";
    public const string MirrorPageUrl = "http://www.gerbee.top:18888/mirror/";
    public const string MirrorReleasesApiUrl = "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json";
    public const string MirrorWindowsReleasesApiUrl = "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest-windows.json";
    public const string PortableMarkerFileName = ".portable";

    public static string Version
    {
        get
        {
            var asm = typeof(GerbeeAppInfo).Assembly;
            var infoVer = asm.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
            if (!string.IsNullOrWhiteSpace(infoVer))
            {
                var plusIdx = infoVer.IndexOf('+');
                return (plusIdx > 0 ? infoVer[..plusIdx] : infoVer).Trim();
            }

            var v = asm.GetName().Version;
            return v is null ? "0.0.0" : $"{v.Major}.{v.Minor}.{v.Build}";
        }
    }

    public static bool IsPortableMode(string? baseDirectory = null)
    {
        var dir = string.IsNullOrWhiteSpace(baseDirectory) ? AppContext.BaseDirectory : baseDirectory;
        return File.Exists(Path.Combine(dir, PortableMarkerFileName));
    }

    public static string? ResolveDonateAssetFile(string fileName, string? baseDirectory = null)
    {
        var dir = string.IsNullOrWhiteSpace(baseDirectory) ? AppContext.BaseDirectory : baseDirectory;
        var candidate = Path.Combine(dir, "assets", "donate-qr-placeholder", fileName);
        return File.Exists(candidate) ? candidate : null;
    }
}
