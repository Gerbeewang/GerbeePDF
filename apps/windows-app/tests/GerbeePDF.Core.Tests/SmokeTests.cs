// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using GerbeePDF.Ocr;
using Xunit;

namespace GerbeePDF.Core.Tests;

public sealed class SmokeTests
{
    [Fact]
    public void Version_MatchesRootVersionFile()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        string? versionFile = null;
        while (dir is not null)
        {
            var candidate = Path.Combine(dir.FullName, "VERSION");
            if (File.Exists(candidate))
            {
                versionFile = candidate;
                break;
            }

            dir = dir.Parent;
        }

        Assert.NotNull(versionFile);
        var expected = File.ReadAllText(versionFile!).Trim();
        Assert.Equal(expected, GerbeeAppInfo.Version);
    }

    [Fact]
    public void UpdateAssetSelector_InstalledMode_PicksOnlyWindowsSetupExe()
    {
        var assets = new[]
        {
            new ReleaseAssetInfo("GerbeePDF-macOS-Universal.dmg", "https://example.invalid/mac.dmg", 100),
            new ReleaseAssetInfo("GerbeePDF-Windows-x64-Portable.zip", "https://example.invalid/win.zip", 200),
            new ReleaseAssetInfo("GerbeePDF-Windows-x64-Setup.exe", "https://example.invalid/win.exe", 300),
            new ReleaseAssetInfo("SHA256SUMS.txt", "https://example.invalid/sha.txt", 10),
        };

        var picked = UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable: false);
        Assert.NotNull(picked);
        Assert.Equal("GerbeePDF-Windows-x64-Setup.exe", picked!.Name);
    }

    [Fact]
    public void UpdateAssetSelector_PortableMode_PicksOnlyWindowsPortableZip()
    {
        var assets = new[]
        {
            new ReleaseAssetInfo("GerbeePDF-macOS-Universal.dmg", "https://example.invalid/mac.dmg", 100),
            new ReleaseAssetInfo("GerbeePDF-Windows-x64-Setup.exe", "https://example.invalid/win.exe", 300),
            new ReleaseAssetInfo("GerbeePDF-Windows-x64-Portable.zip", "https://example.invalid/win.zip", 200),
            new ReleaseAssetInfo("SHA256SUMS.txt", "https://example.invalid/sha.txt", 10),
        };

        var picked = UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable: true);
        Assert.NotNull(picked);
        Assert.Equal("GerbeePDF-Windows-x64-Portable.zip", picked!.Name);
    }

    [Fact]
    public void UpdateAssetSelector_NeverFallsBackToMacDmg()
    {
        var assets = new[]
        {
            new ReleaseAssetInfo("GerbeePDF-macOS-Universal.dmg", "https://example.invalid/mac.dmg", 100),
            new ReleaseAssetInfo("SHA256SUMS.txt", "https://example.invalid/sha.txt", 10),
        };

        Assert.Null(UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable: false));
        Assert.Null(UpdateAssetSelector.SelectPreferredWindowsAsset(assets, isPortable: true));
    }

    [Theory]
    [InlineData("0.4.0", "0.3.4", 1)]
    [InlineData("v0.10.0", "0.3.4", 1)]
    [InlineData("v0.3.4", "0.3.4", 0)]
    [InlineData("0.3.3", "0.3.4", -1)]
    public void VersionCompare_WorksAsExpected(string left, string right, int expectedSign)
    {
        Assert.Equal(expectedSign, UpdateAssetSelector.CompareVersions(left, right));
    }

    [Fact]
    public void PdfEngines_CreateMergeAndInspect_EndToEnd()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"gerbeepdf-win-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var pdfA = Path.Combine(tempDir, "a.pdf");
            var pdfB = Path.Combine(tempDir, "b.pdf");
            var merged = Path.Combine(tempDir, "merged.pdf");

            PdfEngineFacade.CreateBlankPdf(pdfA, 2, "DocA");
            PdfEngineFacade.CreateBlankPdf(pdfB, 3, "DocB");
            PdfEngineFacade.MergePdfs(new[] { pdfA, pdfB }, merged);

            var info = PdfEngineFacade.InspectDocument(merged);
            Assert.Equal(5, info.PageCountByPdfPig);
            Assert.Equal(5, info.PageCountByPdfium);
            Assert.True(info.FileSizeBytes > 0);
        }
        finally
        {
            if (Directory.Exists(tempDir))
            {
                Directory.Delete(tempDir, recursive: true);
            }
        }
    }

    [Fact]
    public void WindowsOcrAvailability_DoesNotThrow()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        Assert.NotNull(langs);
    }
}
