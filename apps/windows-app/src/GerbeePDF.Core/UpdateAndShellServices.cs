// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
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
    bool IsPortableMode,
    IReadOnlyList<ReleaseAssetInfo>? AllAssets = null);

/// <summary>
/// GitHub Releases 更新检查、下载校验与自动覆盖更新器（Issue #27）：
/// - 检查后先弹出更新说明由用户决定是否下载；
/// - 若 Release 含 SHA256SUMS.txt，下载后先校验 SHA-256；
/// - 安装版静默运行 Setup.exe 自动覆盖并重启；便携版解压后通过独立 PowerShell 脚本替换并重启（保留 .portable 与配置）。
/// </summary>
public static class UpdateCheckerService
{
    private static readonly HttpClient Http = CreateHttpClient();

    private static HttpClient CreateHttpClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromMinutes(10) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"GerbeePDF-Windows/{GerbeeAppInfo.Version}");
        c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return c;
    }

    public static async Task<UpdateCheckResult> CheckForUpdateAsync(CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(25));
        using var resp = await Http.GetAsync(GerbeeAppInfo.ReleasesApiUrl, cts.Token);
        resp.EnsureSuccessStatusCode();
        await using var stream = await resp.Content.ReadAsStreamAsync(cts.Token);
        using var json = await JsonDocument.ParseAsync(stream, cancellationToken: cts.Token);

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

        return new UpdateCheckResult(hasUpdate, current, latest, body, htmlUrl, preferred, isPortable, assets);
    }

    public static string? ParseExpectedSha256(string sumsText, string assetName)
    {
        foreach (var rawLine in sumsText.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = rawLine.Trim().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 2) continue;
            var hash = parts[0].Trim().ToLowerInvariant();
            var file = parts[1].Trim().TrimStart('*', '.', '/', '\\');
            if (hash.Length == 64 && (file.Equals(assetName, StringComparison.OrdinalIgnoreCase)
                || file.EndsWith("/" + assetName, StringComparison.OrdinalIgnoreCase)
                || file.EndsWith("\\" + assetName, StringComparison.OrdinalIgnoreCase)))
            {
                return hash;
            }
        }
        return null;
    }

    public static async Task VerifySha256IfAvailableAsync(UpdateCheckResult check, ReleaseAssetInfo asset, string filePath, CancellationToken ct = default)
    {
        var sumsAsset = check.AllAssets?.FirstOrDefault(a => a.Name.Equals("SHA256SUMS.txt", StringComparison.OrdinalIgnoreCase));
        if (sumsAsset is null) return;
        string sumsText;
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromSeconds(20));
            sumsText = await Http.GetStringAsync(sumsAsset.DownloadUrl, cts.Token);
        }
        catch { return; }

        var expected = ParseExpectedSha256(sumsText, asset.Name);
        if (expected is null) return;
        await using var fs = File.OpenRead(filePath);
        var actual = Convert.ToHexString(await SHA256.HashDataAsync(fs, ct)).ToLowerInvariant();
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
        {
            try { fs.Close(); File.Delete(filePath); } catch { }
            throw new InvalidOperationException("安装包 SHA-256 校验失败（文件可能损坏或被篡改），已取消自动更新。");
        }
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

    /// <summary>启动自动覆盖更新（安装版：静默运行 Inno Setup；便携版：后台 PowerShell 脚本替换并重启）。</summary>
    public static void LaunchAutoInstall(string downloadedPath, bool isPortableMode)
    {
        if (!isPortableMode && downloadedPath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            // Inno Setup 静默安装并自动关闭/重启主程序
            Process.Start(new ProcessStartInfo
            {
                FileName = downloadedPath,
                Arguments = "/SP- /SILENT /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS /NORESTART",
                UseShellExecute = true,
            });
            return;
        }

        if (downloadedPath.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
        {
            var appDir = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            var exePath = Path.Combine(appDir, "GerbeePDF.exe");
            var stageDir = Path.Combine(Path.GetTempPath(), $"GerbeePDF-Stage-{Guid.NewGuid():N}");
            Directory.CreateDirectory(stageDir);
            ZipFile.ExtractToDirectory(downloadedPath, stageDir, overwriteFiles: true);

            // 若压缩包内多了一层根目录，自动下钻
            var sourceRoot = stageDir;
            if (!File.Exists(Path.Combine(sourceRoot, "GerbeePDF.exe")))
            {
                var sub = Directory.GetDirectories(stageDir).FirstOrDefault(d => File.Exists(Path.Combine(d, "GerbeePDF.exe")));
                if (sub is not null) sourceRoot = sub;
            }

            var pid = Environment.ProcessId;
            var psPath = Path.Combine(Path.GetTempPath(), $"gerbee-update-{pid}.ps1");
            static string Q(string s) => "'" + s.Replace("'", "''") + "'";
            var script = $$"""
                $ErrorActionPreference = 'Continue'
                for ($i = 0; $i -lt 120; $i++) {
                    if (-not (Get-Process -Id {{pid}} -ErrorAction SilentlyContinue)) { break }
                    Start-Sleep -Milliseconds 250
                }
                $src = {{Q(sourceRoot)}}
                $dst = {{Q(appDir)}}
                Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force
                Remove-Item -LiteralPath {{Q(stageDir)}} -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath {{Q(downloadedPath)}} -Force -ErrorAction SilentlyContinue
                Start-Process -FilePath {{Q(exePath)}}
                Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
                """;
            File.WriteAllText(psPath, script, Encoding.UTF8);
            Process.Start(new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{psPath}\"",
                UseShellExecute = false,
                CreateNoWindow = true,
            });
            return;
        }

        throw new InvalidOperationException($"不支持自动安装的更新包格式：{Path.GetFileName(downloadedPath)}");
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
