// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace GerbeePDF.Core;

public enum UpdateReleaseSource
{
    GitHub,
    Mirror
}

public sealed record UpdateCheckResult(
    bool HasUpdate,
    string CurrentVersion,
    string LatestVersion,
    string ReleaseNotes,
    string ReleasePageUrl,
    ReleaseAssetInfo? RecommendedAsset,
    bool IsPortableMode,
    IReadOnlyList<ReleaseAssetInfo>? AllAssets = null,
    UpdateReleaseSource Source = UpdateReleaseSource.GitHub,
    string? TagName = null,
    DateTimeOffset? PublishedAt = null);

public sealed record DownloadAssetResult(string FilePath, UpdateReleaseSource Source);

public sealed record UpdatePreferences(
    bool AutoCheckOnLaunch = true,
    bool AutoDownloadAndInstall = false,
    string? SkippedVersion = null);

/// <summary>持久化 Windows 更新偏好（自动检查、自动下载安装、跳过版本号），存放于 %LOCALAPPDATA%\GerbeePDF\update-prefs.json。</summary>
public static class UpdatePreferencesStore
{
    private static string DefaultPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF",
        "update-prefs.json");

    public static UpdatePreferences Load(string? path = null)
    {
        var file = string.IsNullOrWhiteSpace(path) ? DefaultPath : path;
        try
        {
            if (!File.Exists(file)) return new UpdatePreferences();
            var json = File.ReadAllText(file, Encoding.UTF8);
            var parsed = JsonSerializer.Deserialize<UpdatePreferences>(json);
            return parsed ?? new UpdatePreferences();
        }
        catch
        {
            return new UpdatePreferences();
        }
    }

    public static void Save(UpdatePreferences prefs, string? path = null)
    {
        var file = string.IsNullOrWhiteSpace(path) ? DefaultPath : path;
        var dir = Path.GetDirectoryName(file);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tmp = file + $".tmp-{Guid.NewGuid():N}";
        var json = JsonSerializer.Serialize(prefs, new JsonSerializerOptions { WriteIndented = true });
        File.WriteAllText(tmp, json, new UTF8Encoding(false));
        File.Move(tmp, file, overwrite: true);
    }
}

/// <summary>
/// GitHub Releases 更新检查、下载校验与自动覆盖更新器（Issue #27 + 白名单镜像自动回退）：
/// - 优先连接 GitHub Releases API（10 秒超时）；超时或失败自动切至国内镜像站；
/// - 下载安装包优先 GitHub（10 秒连接/首包超时或失败自动切至国内镜像站）；
/// - 下载后校验 SHA-256（镜像源强制要求 SHA-256 校验通过）；
/// - 安装版静默运行 Setup.exe 自动覆盖并重启；便携版解压后通过独立 PowerShell 脚本替换并重启（保留 .portable 与配置）。
/// </summary>
public static class UpdateCheckerService
{
    public static readonly TimeSpan PrimaryTimeout = TimeSpan.FromSeconds(10);
    public static readonly TimeSpan MirrorTimeout = TimeSpan.FromSeconds(10);

    private static readonly HttpClient Http = CreateHttpClient();

    private static HttpClient CreateHttpClient()
    {
        // 依赖按请求/按读取的 CancellationTokenSource 控制超时，避免大包下载被全局 Timeout 中断
        var c = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"GerbeePDF-Windows/{GerbeeAppInfo.Version}");
        return c;
    }

    /// <summary>
    /// 校验更新链接安全性：仅允许绝对 https:// URL，或主机与端口严格匹配官方镜像站的 http:// URL。
    /// 拒绝 file://、本地路径、ms-msdt: 等危险协议。
    /// </summary>
    public static bool IsAllowedUpdateUrl(string? url, string? mirrorBaseUrl = null)
    {
        if (string.IsNullOrWhiteSpace(url)) return false;
        var trimmed = url.Trim();
        if (trimmed.Any(char.IsControl)) return false;
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return false;
        if (uri.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase))
        {
            return !string.IsNullOrWhiteSpace(uri.Host);
        }
        if (uri.Scheme.Equals("http", StringComparison.OrdinalIgnoreCase))
        {
            var expectedBase = string.IsNullOrWhiteSpace(mirrorBaseUrl) ? GerbeeAppInfo.MirrorBaseUrl : mirrorBaseUrl;
            if (Uri.TryCreate(expectedBase, UriKind.Absolute, out var mirrorUri) &&
                string.Equals(uri.Host, mirrorUri.Host, StringComparison.OrdinalIgnoreCase) &&
                uri.Port == mirrorUri.Port)
            {
                return true;
            }
            if (!string.Equals(expectedBase, GerbeeAppInfo.MirrorBaseUrl, StringComparison.OrdinalIgnoreCase) &&
                Uri.TryCreate(GerbeeAppInfo.MirrorBaseUrl, UriKind.Absolute, out var defaultMirror) &&
                string.Equals(uri.Host, defaultMirror.Host, StringComparison.OrdinalIgnoreCase) &&
                uri.Port == defaultMirror.Port)
            {
                return true;
            }
        }
        return false;
    }

    private static string ResolveSafeAssetTargetPath(string destinationDirectory, string assetName)
    {
        if (string.IsNullOrWhiteSpace(assetName))
        {
            throw new InvalidOperationException("更新包文件名为空。");
        }
        var safeName = Path.GetFileName(assetName);
        if (string.IsNullOrWhiteSpace(safeName) ||
            !string.Equals(safeName, assetName, StringComparison.Ordinal) ||
            safeName is "." or ".." ||
            safeName.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
        {
            throw new InvalidOperationException($"拒绝非法的更新包文件名：{assetName}");
        }
        Directory.CreateDirectory(destinationDirectory);
        var destRoot = Path.GetFullPath(destinationDirectory)
            .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
        var target = Path.GetFullPath(Path.Combine(destinationDirectory, safeName));
        if (!target.StartsWith(destRoot, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException($"更新包目标路径越界：{assetName}");
        }
        return target;
    }

    public static string BuildMirrorAssetUrl(
        string tagName,
        string assetName,
        string mirrorBaseUrl = GerbeeAppInfo.MirrorBaseUrl,
        string owner = GerbeeAppInfo.GithubOwner,
        string repo = GerbeeAppInfo.GithubRepo)
    {
        var trimmed = mirrorBaseUrl.TrimEnd('/');
        var encodedTag = Uri.EscapeDataString(tagName);
        var encodedAsset = Uri.EscapeDataString(assetName);
        return $"{trimmed}/{owner}/{repo}/releases/{encodedTag}/{encodedAsset}";
    }

    public static IReadOnlyList<(string Url, UpdateReleaseSource Source)> BuildDownloadCandidates(
        ReleaseAssetInfo asset,
        UpdateReleaseSource releaseSource)
    {
        if (releaseSource == UpdateReleaseSource.Mirror)
        {
            return [(asset.DownloadUrl, UpdateReleaseSource.Mirror)];
        }

        var list = new List<(string Url, UpdateReleaseSource Source)>
        {
            (asset.DownloadUrl, UpdateReleaseSource.GitHub)
        };
        if (!string.IsNullOrWhiteSpace(asset.FallbackDownloadUrl) &&
            !string.Equals(asset.FallbackDownloadUrl, asset.DownloadUrl, StringComparison.OrdinalIgnoreCase))
        {
            list.Add((asset.FallbackDownloadUrl, UpdateReleaseSource.Mirror));
        }

        return list;
    }

    public static async Task<UpdateCheckResult> CheckForUpdateAsync(
        CancellationToken ct = default,
        HttpClient? httpClient = null,
        string? primaryApiUrl = null,
        string? mirrorApiUrl = null,
        string? mirrorBaseUrl = null,
        TimeSpan? primaryTimeout = null,
        TimeSpan? mirrorTimeout = null,
        string? legacyMirrorApiUrl = null,
        bool? isPortableOverride = null,
        string? currentVersionOverride = null)
    {
        var client = httpClient ?? Http;
        var primary = string.IsNullOrWhiteSpace(primaryApiUrl) ? GerbeeAppInfo.ReleasesListApiUrl : primaryApiUrl;
        var mirror = string.IsNullOrWhiteSpace(mirrorApiUrl) ? GerbeeAppInfo.MirrorWindowsReleasesApiUrl : mirrorApiUrl;
        var legacyMirror = legacyMirrorApiUrl ?? (string.IsNullOrWhiteSpace(mirrorApiUrl) ? GerbeeAppInfo.MirrorReleasesApiUrl : null);
        var mBase = string.IsNullOrWhiteSpace(mirrorBaseUrl) ? GerbeeAppInfo.MirrorBaseUrl : mirrorBaseUrl;
        var ghTimeout = primaryTimeout ?? PrimaryTimeout;
        var mTimeout = mirrorTimeout ?? MirrorTimeout;
        var isPortable = isPortableOverride ?? GerbeeAppInfo.IsPortableMode();
        var current = string.IsNullOrWhiteSpace(currentVersionOverride) ? GerbeeAppInfo.Version : currentVersionOverride;

        Exception? primaryError = null;
        try
        {
            return await FetchReleaseFromUrlAsync(client, primary, UpdateReleaseSource.GitHub, mBase, ghTimeout, isPortable, current, ct);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            primaryError = ex;
        }

        var mirrorUrls = new List<string> { mirror };
        if (!string.IsNullOrWhiteSpace(legacyMirror) &&
            !string.Equals(legacyMirror, mirror, StringComparison.OrdinalIgnoreCase))
        {
            mirrorUrls.Add(legacyMirror);
        }

        var mirrorErrors = new List<string>();
        foreach (var candidateUrl in mirrorUrls)
        {
            try
            {
                return await FetchReleaseFromUrlAsync(client, candidateUrl, UpdateReleaseSource.Mirror, mBase, mTimeout, isPortable, current, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception mirrorError)
            {
                mirrorErrors.Add(mirrorError.Message);
            }
        }

        throw new InvalidOperationException(
            $"GitHub 连接失败（{primaryError?.Message}），备用国内镜像站也无法访问（{string.Join("；", mirrorErrors)}）");
    }

    private static UpdateCheckResult? ParseReleaseElement(
        JsonElement root,
        UpdateReleaseSource source,
        string mirrorBaseUrl,
        bool isPortable,
        string current)
    {
        if (root.TryGetProperty("draft", out var draftProp) && draftProp.ValueKind == JsonValueKind.True)
        {
            return null;
        }
        if (root.TryGetProperty("prerelease", out var preProp) && preProp.ValueKind == JsonValueKind.True)
        {
            return null;
        }

        var tag = root.TryGetProperty("tag_name", out var t) ? t.GetString() ?? "" : "";
        var body = root.TryGetProperty("body", out var b) ? b.GetString() ?? "" : "";
        DateTimeOffset? publishedAt = null;
        if (root.TryGetProperty("published_at", out var pubProp) && pubProp.ValueKind == JsonValueKind.String
            && DateTimeOffset.TryParse(pubProp.GetString(), out var parsedDate))
        {
            publishedAt = parsedDate;
        }
        var defaultPage = source == UpdateReleaseSource.Mirror ? GerbeeAppInfo.MirrorPageUrl : GerbeeAppInfo.ReleasesUrl;
        var rawHtmlUrl = root.TryGetProperty("html_url", out var h) ? h.GetString() : null;
        var htmlUrl = IsAllowedUpdateUrl(rawHtmlUrl, mirrorBaseUrl) ? rawHtmlUrl!.Trim() : defaultPage;

        var assets = new List<ReleaseAssetInfo>();
        if (root.TryGetProperty("assets", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in arr.EnumerateArray())
            {
                var name = item.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "";
                var url = item.TryGetProperty("browser_download_url", out var u) ? u.GetString() ?? "" : "";
                var size = item.TryGetProperty("size", out var s) && s.TryGetInt64(out var sz) ? sz : 0L;
                var safeName = Path.GetFileName(name);
                if (string.IsNullOrWhiteSpace(name) ||
                    !string.Equals(safeName, name, StringComparison.Ordinal) ||
                    safeName is "." or ".." ||
                    !IsAllowedUpdateUrl(url, mirrorBaseUrl))
                {
                    continue;
                }

                string? fallback = null;
                if (source == UpdateReleaseSource.GitHub && !string.IsNullOrWhiteSpace(tag))
                {
                    var candidate = BuildMirrorAssetUrl(tag, name, mirrorBaseUrl);
                    if (!string.Equals(candidate, url, StringComparison.OrdinalIgnoreCase) &&
                        IsAllowedUpdateUrl(candidate, mirrorBaseUrl))
                    {
                        fallback = candidate;
                    }
                }

                assets.Add(new ReleaseAssetInfo(name, url.Trim(), size, fallback));
            }
        }

        var latest = UpdateAssetSelector.NormalizeVersion(tag);
        if (string.IsNullOrEmpty(latest) || latest.Contains("..", StringComparison.Ordinal)
            || latest.Contains('/') || latest.Contains('\\'))
        {
            return null;
        }

        var hasUpdate = UpdateAssetSelector.CompareVersions(latest, current) > 0;
        var preferred = UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable);

        return new UpdateCheckResult(hasUpdate, current, latest, body, htmlUrl, preferred, isPortable, assets, source, tag, publishedAt);
    }

    private static bool IsEligibleWindowsRelease(UpdateCheckResult candidate)
    {
        if (candidate.RecommendedAsset is not null)
        {
            return true;
        }
        // 早期便携版允许命中含 Windows 安装包的稳定 Release，保留打开 Releases 页面改下 Setup.exe 的兼容路径
        if (candidate.IsPortableMode && candidate.AllAssets is not null)
        {
            return UpdateAssetSelector.SelectPreferredWindowsAsset(candidate.AllAssets, isPortable: false) is not null;
        }
        return false;
    }

    private static async Task<UpdateCheckResult> FetchReleaseFromUrlAsync(
        HttpClient client,
        string apiUrl,
        UpdateReleaseSource source,
        string mirrorBaseUrl,
        TimeSpan timeout,
        bool isPortable,
        string current,
        CancellationToken ct)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout);
        using var req = new HttpRequestMessage(HttpMethod.Get, apiUrl);
        req.Headers.UserAgent.TryParseAdd($"GerbeePDF-Windows/{GerbeeAppInfo.Version}");
        req.Headers.Accept.TryParseAdd("application/vnd.github+json");
        using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
        resp.EnsureSuccessStatusCode();
        await using var stream = await resp.Content.ReadAsStreamAsync(cts.Token);
        using var json = await JsonDocument.ParseAsync(stream, cancellationToken: cts.Token);

        var defaultPage = source == UpdateReleaseSource.Mirror ? GerbeeAppInfo.MirrorPageUrl : GerbeeAppInfo.ReleasesUrl;
        if (json.RootElement.ValueKind == JsonValueKind.Array)
        {
            UpdateCheckResult? best = null;
            foreach (var elem in json.RootElement.EnumerateArray())
            {
                if (elem.ValueKind != JsonValueKind.Object) continue;
                var candidate = ParseReleaseElement(elem, source, mirrorBaseUrl, isPortable, current);
                if (candidate is null || !IsEligibleWindowsRelease(candidate)) continue;
                if (best is null)
                {
                    best = candidate;
                    continue;
                }
                var cmp = UpdateAssetSelector.CompareVersions(candidate.LatestVersion, best.LatestVersion);
                if (cmp > 0 || (cmp == 0 && (candidate.PublishedAt ?? DateTimeOffset.MinValue) > (best.PublishedAt ?? DateTimeOffset.MinValue)))
                {
                    best = candidate;
                }
            }
            return best ?? new UpdateCheckResult(false, current, current, "", defaultPage, null, isPortable, [], source, $"v{current}");
        }

        var single = ParseReleaseElement(json.RootElement, source, mirrorBaseUrl, isPortable, current);
        if (single is null)
        {
            return new UpdateCheckResult(false, current, current, "", defaultPage, null, isPortable, [], source, $"v{current}");
        }
        if (!IsEligibleWindowsRelease(single))
        {
            return new UpdateCheckResult(false, current, current, "", single.ReleasePageUrl, null, isPortable, single.AllAssets, source, $"v{current}", single.PublishedAt);
        }
        return single;
    }

    /// <summary>判断是否需要弹出更新提醒（后台自动检查会尊重「跳过此版本」，手动检查始终弹出；缺可用资产时安装版不误报）。</summary>
    public static bool ShouldAutoPrompt(UpdateCheckResult result, UpdatePreferences prefs, bool userInitiated)
    {
        if (!result.HasUpdate) return false;
        if (!result.IsPortableMode && result.RecommendedAsset is null) return false;
        if (userInitiated) return true;
        var latestNorm = UpdateAssetSelector.NormalizeVersion(result.LatestVersion);
        var skippedNorm = UpdateAssetSelector.NormalizeVersion(prefs.SkippedVersion ?? "");
        return string.IsNullOrEmpty(skippedNorm) || !string.Equals(latestNorm, skippedNorm, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>将发布日期格式化为中文日期（如「2026年12月31日」）。</summary>
    public static string? FormatReleaseDate(DateTimeOffset? publishedAt)
    {
        if (publishedAt is null) return null;
        var local = publishedAt.Value.ToLocalTime();
        return $"{local.Year}年{local.Month}月{local.Day}日";
    }

    /// <summary>从 Release Markdown 中提取面向中文用户的精简标题与要点列表。</summary>
    public static (string Heading, IReadOnlyList<string> Items) ParseChangelogSummary(string? rawNotes)
    {
        var normalized = (rawNotes ?? "").Replace("\r\n", "\n").Trim();
        if (normalized.Length == 0)
        {
            return ("更新内容", ["性能优化与问题修复"]);
        }

        var section = normalized;
        var zhIdx = normalized.IndexOf("### 中文", StringComparison.Ordinal);
        if (zhIdx >= 0)
        {
            var afterZh = normalized[zhIdx..];
            var enIdx = afterZh.IndexOf("\n### English", StringComparison.Ordinal);
            section = enIdx >= 0 ? afterZh[..enIdx] : afterZh;
        }

        var heading = "更新内容";
        var items = new List<string>();
        foreach (var rawLine in section.Split('\n'))
        {
            var trimmed = rawLine.Trim();
            if (trimmed.Length == 0 || trimmed.StartsWith("## ", StringComparison.Ordinal)) continue;
            if (trimmed.StartsWith("### ", StringComparison.Ordinal))
            {
                var title = trimmed[4..].Trim();
                if (title.StartsWith("中文", StringComparison.Ordinal))
                {
                    var dot = title.IndexOf('·');
                    if (dot >= 0 && dot + 1 < title.Length)
                    {
                        var sub = title[(dot + 1)..].Replace("）", "").Trim();
                        if (sub.Length > 0) heading = sub;
                    }
                }
                else if (title.Length > 0)
                {
                    heading = title;
                }
                continue;
            }
            if (trimmed.StartsWith("- ", StringComparison.Ordinal) || trimmed.StartsWith("* ", StringComparison.Ordinal))
            {
                var item = trimmed[2..].Trim().Replace("**", "").Replace("`", "");
                if (item.Length > 0) items.Add(item);
            }
        }

        if (items.Count == 0)
        {
            foreach (var rawLine in section.Split('\n'))
            {
                var plain = rawLine.Trim().Replace("**", "").Replace("`", "");
                if (plain.Length > 0 && !plain.StartsWith('#'))
                {
                    items.Add(plain);
                    if (items.Count >= 6) break;
                }
            }
        }

        return (heading, items.Count > 0 ? items : ["性能优化与问题修复"]);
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

    public static async Task VerifySha256IfAvailableAsync(
        UpdateCheckResult check,
        ReleaseAssetInfo asset,
        string filePath,
        UpdateReleaseSource downloadedFrom = UpdateReleaseSource.GitHub,
        CancellationToken ct = default,
        HttpClient? httpClient = null)
    {
        var client = httpClient ?? Http;
        var sumsAsset = check.AllAssets?.FirstOrDefault(a => a.Name.Equals("SHA256SUMS.txt", StringComparison.OrdinalIgnoreCase));
        string? expected = null;

        if (sumsAsset is not null)
        {
            var sumsUrls = new List<(string Url, TimeSpan Timeout)>();
            if (check.Source == UpdateReleaseSource.GitHub)
            {
                sumsUrls.Add((sumsAsset.DownloadUrl, downloadedFrom == UpdateReleaseSource.Mirror ? TimeSpan.FromSeconds(5) : PrimaryTimeout));
                if (!string.IsNullOrWhiteSpace(sumsAsset.FallbackDownloadUrl) &&
                    !string.Equals(sumsAsset.FallbackDownloadUrl, sumsAsset.DownloadUrl, StringComparison.OrdinalIgnoreCase))
                {
                    sumsUrls.Add((sumsAsset.FallbackDownloadUrl, MirrorTimeout));
                }
            }
            else
            {
                sumsUrls.Add((sumsAsset.DownloadUrl, MirrorTimeout));
            }

            foreach (var (url, timeout) in sumsUrls)
            {
                if (!IsAllowedUpdateUrl(url)) continue;
                try
                {
                    using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    cts.CancelAfter(timeout);
                    var sumsText = await client.GetStringAsync(url, cts.Token);
                    var parsed = ParseExpectedSha256(sumsText, asset.Name);
                    if (!string.IsNullOrEmpty(parsed))
                    {
                        expected = parsed;
                        break;
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    throw;
                }
                catch
                {
                    // Try next candidate
                }
            }
        }

        if (expected is null)
        {
            if (downloadedFrom == UpdateReleaseSource.Mirror)
            {
                try { File.Delete(filePath); } catch { }
                throw new InvalidOperationException("无法获取镜像站安装包的 SHA-256 校验值，为保证安全已取消自动更新。");
            }
            return;
        }

        await using var fs = File.OpenRead(filePath);
        var actual = Convert.ToHexString(await SHA256.HashDataAsync(fs, ct)).ToLowerInvariant();
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
        {
            try { fs.Close(); File.Delete(filePath); } catch { }
            throw new InvalidOperationException("安装包 SHA-256 校验失败（文件可能损坏或被篡改），已取消自动更新。");
        }
    }

    public static async Task<DownloadAssetResult> DownloadAssetWithFallbackAsync(
        UpdateCheckResult check,
        ReleaseAssetInfo asset,
        string destinationDirectory,
        Action<double>? progress = null,
        Action<string>? statusCallback = null,
        CancellationToken ct = default,
        HttpClient? httpClient = null,
        TimeSpan? githubTimeout = null,
        TimeSpan? mirrorTimeout = null)
    {
        var client = httpClient ?? Http;
        var candidates = BuildDownloadCandidates(asset, check.Source);
        var ghWait = githubTimeout ?? PrimaryTimeout;
        var mirrorWait = mirrorTimeout ?? TimeSpan.FromSeconds(30);

        Exception? lastError = null;
        for (var i = 0; i < candidates.Count; i++)
        {
            var (url, source) = candidates[i];
            var wait = source == UpdateReleaseSource.GitHub ? ghWait : mirrorWait;
            try
            {
                if (i == 0 && source == UpdateReleaseSource.Mirror)
                {
                    statusCallback?.Invoke($"正在通过国内镜像站下载 {asset.Name}…");
                }
                var saved = await DownloadSingleUrlAsync(client, url, asset.Name, asset.Size, destinationDirectory, wait, progress, ct);
                return new DownloadAssetResult(saved, source);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                lastError = ex;
                if (i + 1 < candidates.Count)
                {
                    progress?.Invoke(0.0);
                    statusCallback?.Invoke($"GitHub 下载超时或失败，已自动切换至国内镜像站重新下载 {asset.Name}…");
                }
            }
        }

        throw new InvalidOperationException($"下载安装包失败：{lastError?.Message}", lastError);
    }

    public static async Task<string> DownloadAssetAsync(
        ReleaseAssetInfo asset,
        string destinationDirectory,
        Action<double>? progress = null,
        CancellationToken ct = default,
        HttpClient? httpClient = null)
    {
        var client = httpClient ?? Http;
        return await DownloadSingleUrlAsync(client, asset.DownloadUrl, asset.Name, asset.Size, destinationDirectory, TimeSpan.FromSeconds(30), progress, ct);
    }

    private static async Task<string> DownloadSingleUrlAsync(
        HttpClient client,
        string url,
        string assetName,
        long fallbackSize,
        string destinationDirectory,
        TimeSpan idleTimeout,
        Action<double>? progress,
        CancellationToken ct)
    {
        if (!IsAllowedUpdateUrl(url))
        {
            throw new InvalidOperationException($"拒绝不安全的更新下载地址：{url}");
        }
        var target = ResolveSafeAssetTargetPath(destinationDirectory, assetName);
        var tempPath = target + $".part-{Guid.NewGuid():N}";
        try
        {
            using var headerCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            headerCts.CancelAfter(idleTimeout);
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.UserAgent.TryParseAdd($"GerbeePDF-Windows/{GerbeeAppInfo.Version}");
            using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, headerCts.Token);
            resp.EnsureSuccessStatusCode();

            var total = resp.Content.Headers.ContentLength ?? fallbackSize;
            await using (var input = await resp.Content.ReadAsStreamAsync(headerCts.Token))
            await using (var output = File.Create(tempPath))
            {
                var buffer = new byte[81920];
                long readTotal = 0;
                while (true)
                {
                    using var readCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    readCts.CancelAfter(idleTimeout);
                    var read = await input.ReadAsync(buffer, readCts.Token);
                    if (read <= 0) break;
                    await output.WriteAsync(buffer.AsMemory(0, read), ct);
                    readTotal += read;
                    if (total > 0)
                    {
                        progress?.Invoke(Math.Clamp((double)readTotal / total, 0.0, 1.0));
                    }
                }
            }

            File.Move(tempPath, target, overwrite: true);
            progress?.Invoke(1.0);
            return target;
        }
        catch
        {
            try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { }
            throw;
        }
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
                $exited = $false
                for ($i = 0; $i -lt 120; $i++) {
                    if (-not (Get-Process -Id {{pid}} -ErrorAction SilentlyContinue)) {
                        $exited = $true
                        break
                    }
                    Start-Sleep -Milliseconds 250
                }
                if (-not $exited) {
                    Remove-Item -LiteralPath {{Q(stageDir)}} -Recurse -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
                    exit 1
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
/// Windows 资源管理器右键菜单与「默认应用 / 打开方式」注册管理器（严格写 HKCU，无需 UAC 管理员权限）。
/// 1) 右键菜单对标 macOS Finder 扩展的 4 项操作：打开、快速合并为 PDF、压缩 PDF、导出为图片；
/// 2) 默认应用注册：写入 ProgID (GerbeePDF.PDF)、.pdf\OpenWithProgids、Applications\GerbeePDF.exe、
///    App Paths、Capabilities 与 RegisteredApplications，并发送 SHChangeNotify 通知外壳刷新，
///    让 Windows 10/11「设置 → 默认应用」与右键「打开方式 → 选择其他应用」都能直接找到 GerbeePDF。
/// </summary>
public static class ExplorerContextMenuService
{
    private const string PdfShellRoot = @"Software\Classes\SystemFileAssociations\.pdf\shell";
    private const string ProgId = "GerbeePDF.PDF";
    private const string ProgIdKey = @"Software\Classes\" + ProgId;
    private const string PdfOpenWithProgidsKey = @"Software\Classes\.pdf\OpenWithProgids";
    private const string ApplicationsKey = @"Software\Classes\Applications\GerbeePDF.exe";
    private const string AppPathsKey = @"Software\Microsoft\Windows\CurrentVersion\App Paths\GerbeePDF.exe";
    private const string CapabilitiesRootKey = @"Software\GerbeePDF\Capabilities";
    private const string RegisteredAppsKey = @"Software\RegisteredApplications";
    private const string RegisteredAppValueName = "GerbeePDF";

    private static readonly string[] ImageExtensions = [".jpg", ".jpeg", ".png"];

    private static readonly (string Key, string Label, string ArgsTemplate)[] PdfEntries =
    [
        ("GerbeePDFOpen", "用 GerbeePDF 打开", "\"%1\""),
        ("GerbeePDFMerge", "GerbeePDF：快速合并为 PDF", "--action merge \"%1\""),
        ("GerbeePDFCompress", "GerbeePDF：压缩 PDF", "--action compress \"%1\""),
        ("GerbeePDFImages", "GerbeePDF：导出为图片", "--action images \"%1\""),
        ("GerbeePDFBatchPrint", "GerbeePDF：批量打印…", "--action batchprint \"%1\""),
    ];

    [DllImport("shell32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    private static extern void SHChangeNotify(uint wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    private const uint SHCNE_ASSOCCHANGED = 0x08000000;
    private const uint SHCNF_IDLIST = 0x0000;

    public static void NotifyShellAssociationsChanged()
    {
        try { SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, IntPtr.Zero, IntPtr.Zero); }
        catch { }
    }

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

    public static bool IsDefaultAppRegistered()
    {
        using var regApps = Registry.CurrentUser.OpenSubKey(RegisteredAppsKey);
        var capPath = regApps?.GetValue(RegisteredAppValueName) as string;
        if (string.IsNullOrWhiteSpace(capPath)) return false;
        using var cmd = Registry.CurrentUser.OpenSubKey($@"{ProgIdKey}\shell\open\command");
        return cmd?.GetValue("") is string val && !string.IsNullOrWhiteSpace(val);
    }

    /// <summary>
    /// 幂等确保默认应用能力已注册到当前 exePath：若已注册且路径一致则不重复写入、不触发外壳刷新。
    /// </summary>
    public static void EnsureDefaultAppRegistered(string exePath)
    {
        if (string.IsNullOrWhiteSpace(exePath)) return;
        var expectedCmd = $"\"{exePath}\" \"%1\"";
        using (var regApps = Registry.CurrentUser.OpenSubKey(RegisteredAppsKey))
        using (var cmd = Registry.CurrentUser.OpenSubKey($@"{ProgIdKey}\shell\open\command"))
        using (var appCmd = Registry.CurrentUser.OpenSubKey($@"{ApplicationsKey}\shell\open\command"))
        {
            if (regApps?.GetValue(RegisteredAppValueName) is string cap && !string.IsNullOrWhiteSpace(cap)
                && string.Equals(cmd?.GetValue("") as string, expectedCmd, StringComparison.OrdinalIgnoreCase)
                && string.Equals(appCmd?.GetValue("") as string, expectedCmd, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }
        }
        RegisterDefaultApp(exePath);
    }

    /// <summary>
    /// 向 Windows 10/11 注册 GerbeePDF 为可选 PDF 默认应用（不篡改用户现有默认选择，仅使其出现在「默认应用」与「打开方式」列表中）。
    /// </summary>
    public static void RegisterDefaultApp(string exePath)
    {
        if (string.IsNullOrWhiteSpace(exePath))
            throw new ArgumentException("可执行文件路径无效。", nameof(exePath));

        var fullExe = Path.GetFullPath(exePath);
        var appDir = Path.GetDirectoryName(fullExe) ?? "";
        var openCommand = $"\"{fullExe}\" \"%1\"";
        var iconValue = $"\"{fullExe}\",0";

        // 1. ProgID: GerbeePDF.PDF
        using (var prog = Registry.CurrentUser.CreateSubKey(ProgIdKey))
        {
            prog.SetValue("", "GerbeePDF Document");
            prog.SetValue("FriendlyTypeName", "GerbeePDF Document");
            using (var icon = prog.CreateSubKey("DefaultIcon")) icon.SetValue("", iconValue);
            using (var open = prog.CreateSubKey(@"shell\open"))
            {
                open.SetValue("", "用 GerbeePDF 打开");
                open.SetValue("FriendlyAppName", "GerbeePDF");
                using var cmd = open.CreateSubKey("command");
                cmd.SetValue("", openCommand);
            }
        }

        // 2. .pdf\OpenWithProgids
        using (var openWith = Registry.CurrentUser.CreateSubKey(PdfOpenWithProgidsKey))
        {
            openWith.SetValue(ProgId, "");
        }

        // 3. Applications\GerbeePDF.exe（供资源管理器右键「打开方式 → 选择其他应用」列出）
        using (var appKey = Registry.CurrentUser.CreateSubKey(ApplicationsKey))
        {
            appKey.SetValue("FriendlyAppName", "GerbeePDF");
            appKey.SetValue("ApplicationCompany", "Gerbee Wang");
            using (var icon = appKey.CreateSubKey("DefaultIcon")) icon.SetValue("", iconValue);
            using (var types = appKey.CreateSubKey("SupportedTypes"))
            {
                types.SetValue(".pdf", "");
                foreach (var ext in ImageExtensions) types.SetValue(ext, "");
            }
            using (var open = appKey.CreateSubKey(@"shell\open"))
            {
                open.SetValue("FriendlyAppName", "GerbeePDF");
                using var cmd = open.CreateSubKey("command");
                cmd.SetValue("", openCommand);
            }
        }

        // 4. App Paths\GerbeePDF.exe
        using (var appPaths = Registry.CurrentUser.CreateSubKey(AppPathsKey))
        {
            appPaths.SetValue("", fullExe);
            if (!string.IsNullOrEmpty(appDir)) appPaths.SetValue("Path", appDir);
        }

        // 5. Default Programs Capabilities + RegisteredApplications（供 Windows 设置 → 默认应用 识别）
        using (var cap = Registry.CurrentUser.CreateSubKey(CapabilitiesRootKey))
        {
            cap.SetValue("ApplicationName", "GerbeePDF");
            cap.SetValue("ApplicationDescription", "GerbeePDF - 本地离线 PDF 桌面工作台");
            using var fa = cap.CreateSubKey("FileAssociations");
            fa.SetValue(".pdf", ProgId);
        }
        using (var regApps = Registry.CurrentUser.CreateSubKey(RegisteredAppsKey))
        {
            regApps.SetValue(RegisteredAppValueName, CapabilitiesRootKey);
        }

        NotifyShellAssociationsChanged();
    }

    public static void UnregisterDefaultApp()
    {
        Registry.CurrentUser.DeleteSubKeyTree(ProgIdKey, throwOnMissingSubKey: false);
        Registry.CurrentUser.DeleteSubKeyTree(ApplicationsKey, throwOnMissingSubKey: false);
        Registry.CurrentUser.DeleteSubKeyTree(AppPathsKey, throwOnMissingSubKey: false);
        Registry.CurrentUser.DeleteSubKeyTree(CapabilitiesRootKey, throwOnMissingSubKey: false);
        using (var openWith = Registry.CurrentUser.OpenSubKey(PdfOpenWithProgidsKey, writable: true))
        {
            openWith?.DeleteValue(ProgId, throwOnMissingValue: false);
        }
        using (var regApps = Registry.CurrentUser.OpenSubKey(RegisteredAppsKey, writable: true))
        {
            regApps?.DeleteValue(RegisteredAppValueName, throwOnMissingValue: false);
        }
        NotifyShellAssociationsChanged();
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

            using var bpKey = Registry.CurrentUser.CreateSubKey($@"{root}\GerbeePDFBatchPrint");
            bpKey.SetValue("", "GerbeePDF：批量打印…");
            bpKey.SetValue("Icon", $"\"{exePath}\",0");
            using var bpCmd = bpKey.CreateSubKey("command");
            bpCmd.SetValue("", $"\"{exePath}\" --action batchprint \"%1\"");
        }

        // 同步注册默认应用与「打开方式」能力
        RegisterDefaultApp(exePath);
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
            Registry.CurrentUser.DeleteSubKeyTree($@"{root}\GerbeePDFBatchPrint", throwOnMissingSubKey: false);
        }
        NotifyShellAssociationsChanged();
    }
}
