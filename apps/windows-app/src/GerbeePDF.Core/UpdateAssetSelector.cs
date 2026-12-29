// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
namespace GerbeePDF.Core;

public sealed record ReleaseAssetInfo(string Name, string DownloadUrl, long Size, string? FallbackDownloadUrl = null);

/// <summary>
/// Windows 端更新资产筛选与版本比较器：
/// 严格只匹配对应分发形态的 Windows x64 资产，绝不误匹配 macOS .dmg 或 SHA256SUMS.txt。
/// </summary>
public static class UpdateAssetSelector
{
    public static string NormalizeVersion(string version) =>
        version.Trim().TrimStart('v', 'V');

    public static int CompareVersions(string left, string right)
    {
        var a = ParseParts(NormalizeVersion(left));
        var b = ParseParts(NormalizeVersion(right));
        var count = Math.Max(a.Length, b.Length);
        for (var i = 0; i < count; i++)
        {
            var x = i < a.Length ? a[i] : 0;
            var y = i < b.Length ? b[i] : 0;
            if (x != y)
            {
                return x > y ? 1 : -1;
            }
        }

        return 0;
    }

    public static ReleaseAssetInfo? SelectPreferredWindowsAsset(
        IEnumerable<ReleaseAssetInfo> assets,
        bool isPortable)
    {
        var list = assets.ToList();
        if (list.Count == 0)
        {
            return null;
        }

        if (isPortable)
        {
            return list.FirstOrDefault(a => Matches(a.Name, ".zip", "windows", "x64", "portable"))
                ?? list.FirstOrDefault(a => Matches(a.Name, ".zip", "windows", "portable"));
        }

        return list.FirstOrDefault(a => Matches(a.Name, ".exe", "windows", "x64", "setup"))
            ?? list.FirstOrDefault(a => Matches(a.Name, ".exe", "windows", "setup"))
            ?? list.FirstOrDefault(a => Matches(a.Name, ".exe", "windows", "x64"));
    }

    private static bool Matches(string fileName, string extension, params string[] requiredTokens)
    {
        var lower = fileName.ToLowerInvariant();
        if (!lower.EndsWith(extension, StringComparison.Ordinal))
        {
            return false;
        }

        foreach (var token in requiredTokens)
        {
            if (!lower.Contains(token, StringComparison.Ordinal))
            {
                return false;
            }
        }

        return true;
    }

    private static int[] ParseParts(string version)
    {
        var dashIdx = version.IndexOf('-');
        var core = dashIdx >= 0 ? version[..dashIdx] : version;
        return core
            .Split('.', StringSplitOptions.RemoveEmptyEntries)
            .Select(p => int.TryParse(p, out var n) ? n : 0)
            .ToArray();
    }
}
