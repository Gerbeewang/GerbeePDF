// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>Issue #33：Windows 默认打开方式自动设置 + 每周巡查可关闭。</summary>
public sealed class DefaultAppGuardTests
{
    [Fact]
    public void SettingsRoundTripAndDefaultEnabled()
    {
        var path = Path.Combine(Path.GetTempPath(), $"gerbee-guard-{Guid.NewGuid():N}", "default-app-guard.json");
        try
        {
            var defaults = DefaultAppGuardService.LoadSettings(path);
            Assert.True(defaults.Enabled, "默认应开启每周巡查");
            Assert.Null(defaults.LastCheckUtc);

            var now = new DateTime(2026, 12, 29, 4, 0, 0, DateTimeKind.Utc);
            DefaultAppGuardService.SaveSettings(new DefaultAppGuardSettings { Enabled = false, LastCheckUtc = now, LastPromptedVersion = "1.3.2" }, path);
            var loaded = DefaultAppGuardService.LoadSettings(path);
            Assert.False(loaded.Enabled);
            Assert.Equal(now, loaded.LastCheckUtc);
            Assert.Equal("1.3.2", loaded.LastPromptedVersion);
        }
        finally
        {
            var dir = Path.GetDirectoryName(path);
            if (dir is not null && Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void CorruptedSettingsFallBackToDefaults()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"gerbee-guard-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "default-app-guard.json");
        try
        {
            File.WriteAllText(path, "{not valid json");
            var loaded = DefaultAppGuardService.LoadSettings(path);
            Assert.True(loaded.Enabled);
            Assert.Null(loaded.LastCheckUtc);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void WeeklyTaskCommandArgumentsAreCorrect()
    {
        var exe = Path.Combine(Path.GetTempPath(), "GerbeePDF", "GerbeePDF.exe");
        var create = DefaultAppGuardService.BuildCreateTaskArguments(exe);
        Assert.Contains("/SC WEEKLY", create);
        Assert.Contains("/D SUN", create);
        Assert.Contains("/ST 09:00", create);
        Assert.Contains("/F", create);
        Assert.Contains(DefaultAppGuardService.TaskName, create);
        Assert.Contains(DefaultAppGuardService.GuardArgument, create);
        Assert.Contains("GerbeePDF.exe", create);

        Assert.Contains("/Query", DefaultAppGuardService.BuildQueryTaskArguments());
        Assert.Contains(DefaultAppGuardService.TaskName, DefaultAppGuardService.BuildQueryTaskArguments());
        Assert.Contains("/Delete", DefaultAppGuardService.BuildDeleteTaskArguments());
        Assert.Contains(DefaultAppGuardService.TaskName, DefaultAppGuardService.BuildDeleteTaskArguments());
    }

    [Fact]
    public void GuardArgumentIsStable()
    {
        Assert.Equal("--guard-default-app", DefaultAppGuardService.GuardArgument);
        Assert.Equal("GerbeePDF.PDF", DefaultAppGuardService.ProgId);
        Assert.Equal(".pdf", DefaultAppGuardService.PdfExtension);
    }

    [Fact]
    public void UserChoiceHashIsDeterministicAndNonEmpty()
    {
        // 相同输入产生相同 hash，不同输入产生不同 hash（算法自身正确性）
        const string baseInfo = ".pdfs-1-5-21-1234567890-1000gerbeepdf.pdf01dd9751e02a5a00user choice set via windows user experience {d18b6dd5-6124-4341-9318-804003bafa0b}";
        var h1 = DefaultAppGuardService.ComputeUserChoiceHash(baseInfo);
        var h2 = DefaultAppGuardService.ComputeUserChoiceHash(baseInfo);
        Assert.False(string.IsNullOrWhiteSpace(h1));
        Assert.Equal(8, Convert.FromBase64String(h1).Length);
        Assert.Equal(h1, h2);
        Assert.NotEqual(h1, DefaultAppGuardService.ComputeUserChoiceHash(baseInfo + "x"));
    }

    [Fact]
    public void DisabledGuardDoesNotAttemptToChangeDefault()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"gerbee-guard-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "default-app-guard.json");
        try
        {
            DefaultAppGuardService.SaveSettings(new DefaultAppGuardSettings { Enabled = false }, path);
            var exe = Path.Combine(dir, "GerbeePDF.exe");
            var result = DefaultAppGuardService.RunGuard(exe, path, manageTask: false);
            Assert.False(result.SetAttempted, "关闭巡查后不得尝试修改默认打开方式");
            Assert.False(result.TaskEnsured);
            Assert.Contains("关闭", result.Message);
            Assert.NotNull(DefaultAppGuardService.LoadSettings(path).LastCheckUtc);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }
}
