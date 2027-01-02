// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

public sealed class UpdateFallbackTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), $"gerbee-upd-test-{Guid.NewGuid():N}");

    public UpdateFallbackTests()
    {
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    private sealed class StubHttpHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
            => handler(request, cancellationToken);
    }

    [Fact]
    public async Task CheckForUpdate_UsesGitHubAndPopulatesMirrorFallbackUrls()
    {
        var payload = """
            {
              "tag_name": "v9.9.0",
              "body": "release notes",
              "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v9.9.0",
              "assets": [
                {
                  "name": "GerbeePDF-Windows-x64-Setup.exe",
                  "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.0/GerbeePDF-Windows-x64-Setup.exe",
                  "size": 1024
                },
                {
                  "name": "SHA256SUMS.txt",
                  "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.0/SHA256SUMS.txt",
                  "size": 194
                }
              ]
            }
            """;

        var seen = new List<string>();
        using var client = new HttpClient(new StubHttpHandler((req, _) =>
        {
            seen.Add(req.RequestUri!.ToString());
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(payload, Encoding.UTF8, "application/json")
            });
        }));

        var res = await UpdateCheckerService.CheckForUpdateAsync(httpClient: client);
        Assert.Equal([GerbeeAppInfo.ReleasesListApiUrl], seen);
        Assert.Equal(UpdateReleaseSource.GitHub, res.Source);
        Assert.True(res.HasUpdate);
        Assert.Equal("9.9.0", res.LatestVersion);
        Assert.NotNull(res.RecommendedAsset);
        Assert.Equal(
            "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v9.9.0/GerbeePDF-Windows-x64-Setup.exe",
            res.RecommendedAsset!.FallbackDownloadUrl);
    }

    [Fact]
    public async Task CheckForUpdate_FallsBackToMirrorWhenGitHubTimesOut()
    {
        var mirrorPayload = """
            {
              "tag_name": "v9.9.0",
              "body": "mirror notes",
              "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v9.9.0",
              "assets": [
                {
                  "name": "GerbeePDF-Windows-x64-Setup.exe",
                  "browser_download_url": "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v9.9.0/GerbeePDF-Windows-x64-Setup.exe",
                  "size": 1024
                }
              ]
            }
            """;

        var seen = new List<string>();
        using var client = new HttpClient(new StubHttpHandler(async (req, ct) =>
        {
            var url = req.RequestUri!.ToString();
            seen.Add(url);
            if (url == GerbeeAppInfo.ReleasesListApiUrl)
            {
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
            }
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(mirrorPayload, Encoding.UTF8, "application/json")
            };
        }));

        var res = await UpdateCheckerService.CheckForUpdateAsync(
            httpClient: client,
            primaryTimeout: TimeSpan.FromMilliseconds(150),
            mirrorTimeout: TimeSpan.FromSeconds(5));

        Assert.Equal([GerbeeAppInfo.ReleasesListApiUrl, GerbeeAppInfo.MirrorWindowsReleasesApiUrl], seen);
        Assert.Equal(UpdateReleaseSource.Mirror, res.Source);
        Assert.Equal("9.9.0", res.LatestVersion);
        var candidates = UpdateCheckerService.BuildDownloadCandidates(res.RecommendedAsset!, res.Source);
        Assert.Single(candidates);
        Assert.Equal(UpdateReleaseSource.Mirror, candidates[0].Source);
    }

    [Fact]
    public async Task DownloadWithFallback_SwitchesToMirrorAndVerifiesSha256()
    {
        var binary = Encoding.UTF8.GetBytes("mock-windows-setup-exe-payload");
        var sha = Convert.ToHexString(SHA256.HashData(binary)).ToLowerInvariant();
        var sumsText = $"{sha}  GerbeePDF-Windows-x64-Setup.exe\n";

        var ghAssetUrl = "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.0/GerbeePDF-Windows-x64-Setup.exe";
        var mirrorAssetUrl = "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v9.9.0/GerbeePDF-Windows-x64-Setup.exe";
        var ghSumsUrl = "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.0/SHA256SUMS.txt";
        var mirrorSumsUrl = "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v9.9.0/SHA256SUMS.txt";

        var asset = new ReleaseAssetInfo("GerbeePDF-Windows-x64-Setup.exe", ghAssetUrl, binary.Length, mirrorAssetUrl);
        var sumsAsset = new ReleaseAssetInfo("SHA256SUMS.txt", ghSumsUrl, sumsText.Length, mirrorSumsUrl);
        var check = new UpdateCheckResult(
            true, "1.4.1", "9.9.0", "", GerbeeAppInfo.ReleasesUrl, asset, false, [asset, sumsAsset], UpdateReleaseSource.GitHub, "v9.9.0");

        var seen = new List<string>();
        var statusMessages = new List<string>();
        using var client = new HttpClient(new StubHttpHandler((req, _) =>
        {
            var url = req.RequestUri!.ToString();
            seen.Add(url);
            if (url == ghAssetUrl || url == ghSumsUrl)
            {
                throw new HttpRequestException("simulated GitHub network failure");
            }
            if (url == mirrorAssetUrl)
            {
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new ByteArrayContent(binary)
                });
            }
            if (url == mirrorSumsUrl)
            {
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent(sumsText, Encoding.UTF8, "text/plain")
                });
            }
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound));
        }));

        var dl = await UpdateCheckerService.DownloadAssetWithFallbackAsync(
            check, asset, _dir, statusCallback: m => statusMessages.Add(m), httpClient: client);
        Assert.Equal(UpdateReleaseSource.Mirror, dl.Source);
        Assert.True(File.Exists(dl.FilePath));
        Assert.Contains(statusMessages, m => m.Contains("国内镜像站", StringComparison.Ordinal));
        Assert.Equal([ghAssetUrl, mirrorAssetUrl], seen);

        // SHA-256 verification succeeds via mirror fallback
        await UpdateCheckerService.VerifySha256IfAvailableAsync(check, asset, dl.FilePath, dl.Source, httpClient: client);
        Assert.True(File.Exists(dl.FilePath));

        // Tampered file is rejected and deleted
        await File.WriteAllBytesAsync(dl.FilePath, Encoding.UTF8.GetBytes("corrupted"));
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            UpdateCheckerService.VerifySha256IfAvailableAsync(check, asset, dl.FilePath, UpdateReleaseSource.Mirror, httpClient: client));
        Assert.False(File.Exists(dl.FilePath));

        // Mirror download without reachable SHA256SUMS is rejected and deleted
        var unverifiedFile = Path.Combine(_dir, "unverified.exe");
        await File.WriteAllBytesAsync(unverifiedFile, binary);
        using var failingClient = new HttpClient(new StubHttpHandler((_, _) =>
            throw new HttpRequestException("offline")));
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            UpdateCheckerService.VerifySha256IfAvailableAsync(check, asset, unverifiedFile, UpdateReleaseSource.Mirror, httpClient: failingClient));
        Assert.False(File.Exists(unverifiedFile));
    }

    [Fact]
    public async Task CheckAndDownload_RejectsUnsafeUrlsAndPathTraversalAssetNames()
    {
        // 1) JSON 中恶意 html_url 与恶意/穿越资产应被过滤与回退
        var maliciousPayload = """
            {
              "tag_name": "v9.9.1",
              "body": "notes",
              "html_url": "file:///C:/Windows/System32/calc.exe",
              "assets": [
                {
                  "name": "..\\..\\evil-Setup.exe",
                  "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.1/GerbeePDF-Windows-x64-Setup.exe",
                  "size": 1024
                },
                {
                  "name": "GerbeePDF-Windows-x64-Setup.exe",
                  "browser_download_url": "file:///C:/Windows/win.ini",
                  "size": 1024
                },
                {
                  "name": "GerbeePDF-Windows-x64-Setup2.exe",
                  "browser_download_url": "http://evil.example.com/setup.exe",
                  "size": 1024
                }
              ]
            }
            """;

        using var client = new HttpClient(new StubHttpHandler((_, _) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(maliciousPayload, Encoding.UTF8, "application/json")
            })));

        var check = await UpdateCheckerService.CheckForUpdateAsync(httpClient: client);
        Assert.Equal(GerbeeAppInfo.ReleasesUrl, check.ReleasePageUrl);
        Assert.NotNull(check.AllAssets);
        Assert.Empty(check.AllAssets!);
        Assert.Null(check.RecommendedAsset);

        // 2) 直接调用 DownloadAssetAsync：拒绝 file:// URL
        var fileUrlAsset = new ReleaseAssetInfo("GerbeePDF-Windows-x64-Setup.exe", "file:///C:/Windows/win.ini", 10);
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            UpdateCheckerService.DownloadAssetAsync(fileUrlAsset, _dir, httpClient: client));

        // 3) 直接调用 DownloadAssetAsync：拒绝 ..\ 路径穿越文件名
        var traversalAsset = new ReleaseAssetInfo(
            @"..\..\pwned.exe",
            "https://github.com/Gerbeewang/GerbeePDF/releases/download/v9.9.1/pwned.exe",
            10);
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            UpdateCheckerService.DownloadAssetAsync(traversalAsset, _dir, httpClient: client));

        // 4) IsAllowedUpdateUrl 白名单校验
        Assert.True(UpdateCheckerService.IsAllowedUpdateUrl("https://github.com/Gerbeewang/GerbeePDF/releases"));
        Assert.True(UpdateCheckerService.IsAllowedUpdateUrl("http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json"));
        Assert.False(UpdateCheckerService.IsAllowedUpdateUrl("http://evil.example.com/setup.exe"));
        Assert.False(UpdateCheckerService.IsAllowedUpdateUrl("file:///C:/Windows/calc.exe"));
        Assert.False(UpdateCheckerService.IsAllowedUpdateUrl("ms-msdt:/id PCWDiagnostic"));
    }

    [Fact]
    public void UpdatePreferencesAndChangelogSummary_RespectSkipAndParseChineseNotes()
    {
        var prefPath = Path.Combine(_dir, "update-prefs.json");
        var def = UpdatePreferencesStore.Load(prefPath);
        Assert.True(def.AutoCheckOnLaunch);
        Assert.False(def.AutoDownloadAndInstall);
        Assert.Null(def.SkippedVersion);

        var saved = new UpdatePreferences(AutoCheckOnLaunch: true, AutoDownloadAndInstall: true, SkippedVersion: "1.6.0");
        UpdatePreferencesStore.Save(saved, prefPath);
        var loaded = UpdatePreferencesStore.Load(prefPath);
        Assert.True(loaded.AutoDownloadAndInstall);
        Assert.Equal("1.6.0", loaded.SkippedVersion);

        var check = new UpdateCheckResult(
            HasUpdate: true,
            CurrentVersion: "1.5.3",
            LatestVersion: "1.6.0",
            ReleaseNotes: "## v1.6.0 — 2026-12-31\n\n### 中文（`[双端]` · 自动更新提醒）\n- **启动自动弹窗**：检测新版本后自动提醒\n- **顶栏绿色圆标**：悬停展示更新日志\n\n### English\n- Auto update popup",
            ReleasePageUrl: "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.6.0",
            RecommendedAsset: new ReleaseAssetInfo(
                "GerbeePDF-Windows-x64-Setup.exe",
                "https://github.com/Gerbeewang/GerbeePDF/releases/download/v1.6.0/GerbeePDF-Windows-x64-Setup.exe",
                1024),
            IsPortableMode: false,
            PublishedAt: new DateTimeOffset(2026, 12, 31, 4, 0, 0, TimeSpan.Zero));

        // 后台自动检查尊重「跳过此版本」，手动检查仍弹出
        Assert.False(UpdateCheckerService.ShouldAutoPrompt(check, loaded, userInitiated: false));
        Assert.True(UpdateCheckerService.ShouldAutoPrompt(check, loaded, userInitiated: true));
        Assert.True(UpdateCheckerService.ShouldAutoPrompt(check, new UpdatePreferences(), userInitiated: false));
        // 安装版缺少可用 Windows 资产时不误弹窗
        Assert.False(UpdateCheckerService.ShouldAutoPrompt(check with { RecommendedAsset = null }, new UpdatePreferences(), userInitiated: false));

        var dateStr = UpdateCheckerService.FormatReleaseDate(check.PublishedAt);
        Assert.NotNull(dateStr);
        Assert.Contains("2026年12月31日", dateStr);

        var (heading, items) = UpdateCheckerService.ParseChangelogSummary(check.ReleaseNotes);
        Assert.Equal("自动更新提醒", heading);
        Assert.Equal(2, items.Count);
        Assert.Contains("启动自动弹窗", items[0]);
        Assert.DoesNotContain("**", items[0]);
        Assert.DoesNotContain("Auto update popup", string.Join("\n", items));
    }

    [Fact]
    public async Task CheckForUpdate_SkipsMacOnlyDraftAndPrereleaseAndSelectsWindowsRelease()
    {
        var listPayload = """
            [
              {
                "tag_name": "v2.2.0",
                "body": "draft win",
                "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.2.0",
                "draft": true,
                "prerelease": false,
                "assets": [
                  {
                    "name": "GerbeePDF-Windows-x64-Setup.exe",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.2.0/GerbeePDF-Windows-x64-Setup.exe",
                    "size": 100
                  }
                ]
              },
              {
                "tag_name": "v2.1.0-beta.1",
                "body": "pre win",
                "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.1.0-beta.1",
                "draft": false,
                "prerelease": true,
                "assets": [
                  {
                    "name": "GerbeePDF-Windows-x64-Setup.exe",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.1.0-beta.1/GerbeePDF-Windows-x64-Setup.exe",
                    "size": 100
                  }
                ]
              },
              {
                "tag_name": "v2.0.5",
                "body": "macOS only release",
                "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.5",
                "draft": false,
                "prerelease": false,
                "assets": [
                  {
                    "name": "GerbeePDF-macOS-Universal.dmg",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.5/GerbeePDF-macOS-Universal.dmg",
                    "size": 500
                  },
                  {
                    "name": "SHA256SUMS.txt",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.5/SHA256SUMS.txt",
                    "size": 90
                  }
                ]
              },
              {
                "tag_name": "v2.0.1",
                "body": "windows jump patch",
                "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.1",
                "draft": false,
                "prerelease": false,
                "assets": [
                  {
                    "name": "GerbeePDF-Windows-x64-Setup.exe",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.1/GerbeePDF-Windows-x64-Setup.exe",
                    "size": 1024
                  },
                  {
                    "name": "SHA256SUMS.txt",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.1/SHA256SUMS.txt",
                    "size": 95
                  }
                ]
              }
            ]
            """;

        using var client = new HttpClient(new StubHttpHandler((_, _) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(listPayload, Encoding.UTF8, "application/json")
            })));

        var res = await UpdateCheckerService.CheckForUpdateAsync(
            httpClient: client,
            isPortableOverride: false,
            currentVersionOverride: "1.5.6");

        Assert.True(res.HasUpdate);
        Assert.Equal("2.0.1", res.LatestVersion);
        Assert.Equal("v2.0.1", res.TagName);
        Assert.Equal("windows jump patch", res.ReleaseNotes);
        Assert.Equal("https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.1", res.ReleasePageUrl);
        Assert.Equal("GerbeePDF-Windows-x64-Setup.exe", res.RecommendedAsset?.Name);
        Assert.Contains(res.AllAssets!, a => a.Name == "SHA256SUMS.txt" && a.DownloadUrl.Contains("/v2.0.1/"));
        Assert.True(UpdateCheckerService.ShouldAutoPrompt(res, new UpdatePreferences(), userInitiated: false));
    }

    [Fact]
    public async Task CheckForUpdate_MacOnlyDoesNotAlertWindowsAndMirrorFallsBackToLegacyLatest()
    {
        var macOnlyList = """
            [
              {
                "tag_name": "v2.0.0",
                "body": "macOS only",
                "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v2.0.0",
                "assets": [
                  {
                    "name": "GerbeePDF-macOS-Universal.dmg",
                    "browser_download_url": "https://github.com/Gerbeewang/GerbeePDF/releases/download/v2.0.0/GerbeePDF-macOS-Universal.dmg",
                    "size": 500
                  }
                ]
              }
            ]
            """;

        using var macOnlyClient = new HttpClient(new StubHttpHandler((_, _) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(macOnlyList, Encoding.UTF8, "application/json")
            })));

        var macRes = await UpdateCheckerService.CheckForUpdateAsync(
            httpClient: macOnlyClient,
            isPortableOverride: false,
            currentVersionOverride: "1.5.6");
        Assert.False(macRes.HasUpdate);
        Assert.Null(macRes.RecommendedAsset);
        Assert.False(UpdateCheckerService.ShouldAutoPrompt(macRes, new UpdatePreferences(), userInitiated: false));

        var legacyMirrorPayload = """
            {
              "tag_name": "v1.8.0",
              "body": "legacy mirror win",
              "html_url": "https://github.com/Gerbeewang/GerbeePDF/releases/tag/v1.8.0",
              "assets": [
                {
                  "name": "GerbeePDF-Windows-x64-Setup.exe",
                  "browser_download_url": "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/releases/v1.8.0/GerbeePDF-Windows-x64-Setup.exe",
                  "size": 1024
                }
              ]
            }
            """;
        var seen = new List<string>();
        using var fallbackClient = new HttpClient(new StubHttpHandler((req, _) =>
        {
            var url = req.RequestUri!.ToString();
            seen.Add(url);
            if (url == GerbeeAppInfo.ReleasesListApiUrl)
                throw new HttpRequestException("github down");
            if (url == GerbeeAppInfo.MirrorWindowsReleasesApiUrl)
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound));
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(legacyMirrorPayload, Encoding.UTF8, "application/json")
            });
        }));

        var fallbackRes = await UpdateCheckerService.CheckForUpdateAsync(
            httpClient: fallbackClient,
            isPortableOverride: false,
            currentVersionOverride: "1.5.6");
        Assert.Equal([GerbeeAppInfo.ReleasesListApiUrl, GerbeeAppInfo.MirrorWindowsReleasesApiUrl, GerbeeAppInfo.MirrorReleasesApiUrl], seen);
        Assert.Equal(UpdateReleaseSource.Mirror, fallbackRes.Source);
        Assert.True(fallbackRes.HasUpdate);
        Assert.Equal("1.8.0", fallbackRes.LatestVersion);
    }
}
