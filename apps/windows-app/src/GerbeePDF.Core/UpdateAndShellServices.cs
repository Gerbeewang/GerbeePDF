// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Net.Http;
using System.Text.Json;
using Microsoft.Win32;

namespace GerbeePDF.Core;

public sealed record UpdateCheckResult(
    bool HasUpdate,
    string CurrentVersion,
    string LatestVersion,
    string ReleaseNotes,
    string ReleasePageUrl,
    ReleaseAssetInfo? RecommendedAsset,
    bool IsPortableMode);

/// <summary>
/// GitHub Releases 更新检查与下载器（严格使用 UpdateAssetSelector 匹配对应 Windows x64 安装包或便携包）。
/// </summary>
public static class UpdateCheckerService
{
    private static readonly HttpClient Http = CreateHttpClient();

    private static HttpClient CreateHttpClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(25) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"GerbeePDF-Windows/{GerbeeAppInfo.Version}");
        c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return c;
    }

    public static async Task<UpdateCheckResult> CheckForUpdateAsync(CancellationToken ct = default)
    {
        using var resp = await Http.GetAsync(GerbeeAppInfo.ReleasesApiUrl, ct);
        resp.EnsureSuccessStatusCode();
        await using var stream = await resp.Content.ReadAsStreamAsync(ct);
        using var json = await JsonDocument.ParseAsync(stream, cancellationToken: ct);

        var root = json.RootElement;
        var tag = root.TryGetProperty("tag_name", out var t) ? t.GetString() ?? "" : "";
        var body = root.TryGetProperty("body", out var b) ? b.GetString() ?? "" : "";
        var htmlUrl = root.TryGetProperty("html_url", out var h) ? h.GetString() ?? GerbeeAppInfo.ReleasesUrl : GerbeeAppInfo.ReleasesUrl;

        var assets = new List<ReleaseAssetInfo>();
        if (root.TryGetProperty("assets", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in arr.EnumerateArray())
            {
                var name = item.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "";
                var url = item.TryGetProperty("browser_download_url", out var u) ? u.GetString() ?? "" : "";
                var size = item.TryGetProperty("size", out var s) && s.TryGetInt64(out var sz) ? sz : 0L;
                if (!string.IsNullOrEmpty(name) && !string.IsNullOrEmpty(url))
                {
                    assets.Add(new ReleaseAssetInfo(name, url, size));
                }
            }
        }

        var current = GerbeeAppInfo.Version;
        var latest = UpdateAssetSelector.NormalizeVersion(tag);
        var hasUpdate = !string.IsNullOrEmpty(latest) && UpdateAssetSelector.CompareVersions(latest, current) > 0;
        var isPortable = GerbeeAppInfo.IsPortableMode();
        var preferred = UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable);

        return new UpdateCheckResult(hasUpdate, current, latest, body, htmlUrl, preferred, isPortable);
    }

    public static async Task<string> DownloadAssetAsync(
        ReleaseAssetInfo asset,
        string destinationDirectory,
        Action<double>? progress = null,
        CancellationToken ct = default)
    {
        Directory.CreateDirectory(destinationDirectory);
        var target = Path.Combine(destinationDirectory, asset.Name);
        using var resp = await Http.GetAsync(asset.DownloadUrl, HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();

        var total = resp.Content.Headers.ContentLength ?? asset.Size;
        await using var input = await resp.Content.ReadAsStreamAsync(ct);
        await using var output = File.Create(target);
        var buffer = new byte[81920];
        long readTotal = 0;
        int read;
        while ((read = await input.ReadAsync(buffer, ct)) > 0)
        {
            await output.WriteAsync(buffer.AsMemory(0, read), ct);
            readTotal += read;
            if (total > 0)
            {
                progress?.Invoke(Math.Clamp((double)readTotal / total, 0.0, 1.0));
            }
        }

        progress?.Invoke(1.0);
        return target;
    }
}

/// <summary>
/// Windows 资源管理器右键菜单管理器（严格写 HKCU，无需 UAC 管理员权限即可一键启用与干净卸载）。
/// 对标 macOS Finder 扩展的 4 项操作：打开、快速合并为 PDF、压缩 PDF、导出为图片。
/// </summary>
public static class ExplorerContextMenuService
{
    private const string PdfShellRoot = @"Software\Classes\SystemFileAssociations\.pdf\shell";
    private static readonly string[] ImageExtensions = [".jpg", ".jpeg", ".png"];

    private static readonly (string Key, string Label, string ArgsTemplate)[] PdfEntries =
    [
        ("GerbeePDFOpen", "用 GerbeePDF 打开", "\"%1\""),
        ("GerbeePDFMerge", "GerbeePDF：快速合并为 PDF", "--action merge \"%1\""),
        ("GerbeePDFCompress", "GerbeePDF：压缩 PDF", "--action compress \"%1\""),
        ("GerbeePDFImages", "GerbeePDF：导出为图片", "--action images \"%1\""),
    ];

    public static bool IsRegistered()
    {
        using var key = Registry.CurrentUser.OpenSubKey($@"{PdfShellRoot}\GerbeePDFOpen\command");
        return key?.GetValue("") is string val && !string.IsNullOrWhiteSpace(val);
    }

    public static string? GetRegisteredExePath()
    {
        using var key = Registry.CurrentUser.OpenSubKey($@"{PdfShellRoot}\GerbeePDFOpen\command");
        return key?.GetValue("") as string;
    }

    public static void Register(string exePath)
    {
        if (string.IsNullOrWhiteSpace(exePath))
        {
            throw new ArgumentException("可执行文件路径无效。", nameof(exePath));
        }

        foreach (var (sub, label, args) in PdfEntries)
        {
            using var entryKey = Registry.CurrentUser.CreateSubKey($@"{PdfShellRoot}\{sub}");
            entryKey.SetValue("", label);
            entryKey.SetValue("Icon", $"\"{exePath}\",0");
            using var cmdKey = entryKey.CreateSubKey("command");
            cmdKey.SetValue("", $"\"{exePath}\" {args}");
        }

        // 图片右键支持「用 GerbeePDF 打开」与「快速合并为 PDF」
        foreach (var ext in ImageExtensions)
        {
            var root = $@"Software\Classes\SystemFileAssociations\{ext}\shell";
            using var openKey = Registry.CurrentUser.CreateSubKey($@"{root}\GerbeePDFOpen");
            openKey.SetValue("", "用 GerbeePDF 打开");
            openKey.SetValue("Icon", $"\"{exePath}\",0");
            using var openCmd = openKey.CreateSubKey("command");
            openCmd.SetValue("", $"\"{exePath}\" \"%1\"");

            using var mergeKey = Registry.CurrentUser.CreateSubKey($@"{root}\GerbeePDFMerge");
            mergeKey.SetValue("", "GerbeePDF：快速合并为 PDF");
            mergeKey.SetValue("Icon", $"\"{exePath}\",0");
            using var mergeCmd = mergeKey.CreateSubKey("command");
            mergeCmd.SetValue("", $"\"{exePath}\" --action merge \"%1\"");
        }
    }

    public static void Unregister()
    {
        foreach (var (sub, _, _) in PdfEntries)
        {
            Registry.CurrentUser.DeleteSubKeyTree($@"{PdfShellRoot}\{sub}", throwOnMissingSubKey: false);
        }

        foreach (var ext in ImageExtensions)
        {
            var root = $@"Software\Classes\SystemFileAssociations\{ext}\shell";
            Registry.CurrentUser.DeleteSubKeyTree($@"{root}\GerbeePDFOpen", throwOnMissingSubKey: false);
            Registry.CurrentUser.DeleteSubKeyTree($@"{root}\GerbeePDFMerge", throwOnMissingSubKey: false);
        }
    }
}
