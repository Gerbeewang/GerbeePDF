// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace GerbeePDF.Core;

/// <summary>
/// Issue #33：Windows 默认 PDF 打开方式自动设置 + 每周巡查（可关闭）。
/// - 启动/安装后自动把 GerbeePDF 设为 .pdf 默认打开方式；
/// - 通过“计划任务（每周）”定时巡查，若被改成其它软件则自动改回；
/// - 设置页可关闭巡查（同时删除计划任务）。
/// 说明：Windows 10/11 对 UserChoice 注册表键有哈希/ACL 保护，若写入被系统拦截，
/// 这里会退回到打开 Windows「默认应用」设置页引导用户点选（并记录日志）。
/// </summary>
public sealed class DefaultAppGuardSettings
{
    /// <summary>是否开启每周巡查（默认开启）。</summary>
    public bool Enabled { get; set; } = true;
    /// <summary>上次巡查时间（UTC）。</summary>
    public DateTime? LastCheckUtc { get; set; }
    /// <summary>已提示过“需手动设置”的版本号，避免每次启动重复弹窗。</summary>
    public string? LastPromptedVersion { get; set; }
}

public sealed record DefaultAppGuardResult(
    bool IsDefault,
    bool SetAttempted,
    bool SetSucceeded,
    bool TaskEnsured,
    string Message);

public static class DefaultAppGuardService
{
    public const string PdfExtension = ".pdf";
    public const string ProgId = "GerbeePDF.PDF";
    public const string TaskName = "GerbeePDF Default App Guard";
    public const string GuardArgument = "--guard-default-app";
    private const string UserChoiceRelative = @"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf\UserChoice";
    private const string UserChoiceLatestRelative = @"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf\UserChoiceLatest";
    private const string ApplicationAssociationToastsRelative = @"Software\Microsoft\Windows\CurrentVersion\ApplicationAssociationToasts";

    public static string SettingsPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "default-app-guard.json");

    public static string LogPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GerbeePDF", "Logs", "default-app-guard.log");

    // ---------- 设置读写 ----------

    public static DefaultAppGuardSettings LoadSettings(string? path = null)
    {
        var p = path ?? SettingsPath;
        if (!File.Exists(p)) return new DefaultAppGuardSettings();
        try
        {
            return JsonSerializer.Deserialize<DefaultAppGuardSettings>(File.ReadAllText(p)) ?? new DefaultAppGuardSettings();
        }
        catch { return new DefaultAppGuardSettings(); }
    }

    public static void SaveSettings(DefaultAppGuardSettings settings, string? path = null)
    {
        var p = path ?? SettingsPath;
        var dir = Path.GetDirectoryName(p);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        File.WriteAllText(p, JsonSerializer.Serialize(settings, new JsonSerializerOptions { WriteIndented = true }));
    }

    public static void Log(string message, string? path = null)
    {
        try
        {
            var p = path ?? LogPath;
            var dir = Path.GetDirectoryName(p);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.AppendAllText(p, $"[{DateTimeOffset.Now:O}] {message}{Environment.NewLine}", Encoding.UTF8);
        }
        catch { }
    }

    // ---------- 当前默认 PDF 程序探测 ----------

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern uint AssocQueryStringW(uint flags, int str, string pszAssoc, string? pszExtra, StringBuilder pszOut, ref uint pcchOut);

    [DllImport("shell32.dll")]
    private static extern void SHChangeNotify(uint wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    public static string? GetCurrentDefaultPdfExe()
    {
        try
        {
            uint len = 1024;
            var sb = new StringBuilder((int)len);
            // ASSOCSTR_EXECUTABLE = 2
            uint hr = AssocQueryStringW(0, 2, PdfExtension, null, sb, ref len);
            if (hr != 0) return null;
            var val = sb.ToString().Trim();
            return string.IsNullOrWhiteSpace(val) ? null : val;
        }
        catch { return null; }
    }

    public static bool IsGerbeeDefault(string exePath)
    {
        if (string.IsNullOrWhiteSpace(exePath)) return false;
        var current = GetCurrentDefaultPdfExe();
        if (string.IsNullOrWhiteSpace(current)) return false;
        try
        {
            return string.Equals(Path.GetFullPath(current), Path.GetFullPath(exePath), StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    public static bool IsUserChoiceGerbee()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(UserChoiceRelative);
            var prog = key?.GetValue("ProgId") as string;
            if (string.Equals(prog, ProgId, StringComparison.OrdinalIgnoreCase)) return true;
            using var latest = Registry.CurrentUser.OpenSubKey(UserChoiceLatestRelative + @"\ProgId");
            var latestProg = latest?.GetValue("") as string;
            return string.Equals(latestProg, ProgId, StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    // ---------- 设为默认（尝试直接写 UserChoice + 哈希；失败则返回 false） ----------

    /// <summary>尝试直接写入当前用户的 .pdf UserChoice（SFTA 哈希算法）。成功返回 true。</summary>
    public static bool TrySetDefaultPdf(string exePath)
    {
        try
        {
            var fullExe = Path.GetFullPath(exePath);
            ExplorerContextMenuService.RegisterDefaultApp(fullExe);
            // 同步写当前用户 Classes\.pdf 默认值（部分系统版本在 UserChoice 缺失时会回退到这里）
            using (var pdfClass = Registry.CurrentUser.CreateSubKey(@"Software\Classes\.pdf"))
            {
                pdfClass?.SetValue("", ProgId);
            }

            bool wrote = TryWriteUserChoice(ProgId, PdfExtension);
            SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
            return wrote && (IsGerbeeDefault(fullExe) || IsUserChoiceGerbee());
        }
        catch (Exception ex)
        {
            Log("TrySetDefaultPdf 异常: " + ex.Message);
            return false;
        }
    }

    /// <summary>写入 .pdf 的 UserChoice（含 Windows 11 24H2+ 的 UserChoiceLatest 结构），兼容旧版系统。</summary>
    private static bool TryWriteUserChoice(string progId, string ext)
    {
        try
        {
            string sid = WindowsIdentity.GetCurrent().User?.Value?.ToLowerInvariant() ?? "";
            var now = DateTime.Now;
            var dt = new DateTime(now.Year, now.Month, now.Day, now.Hour, now.Minute, 0);
            long ft = dt.ToFileTime();
            string dtHex = ((ft >> 32).ToString("x8") + (ft & 0xFFFFFFFFL).ToString("x8")).ToLowerInvariant();
            string ux = "User Choice set via Windows User Experience {D18B6DD5-6124-4341-9318-804003BAFA0B}";
            string baseInfo = (ext + sid + progId + dtHex + ux).ToLowerInvariant();
            string hash = ComputeUserChoiceHash(baseInfo);

            // ApplicationAssociationToasts（避免系统继续弹“如何打开此文件”选择框）
            try
            {
                using var toast = Registry.CurrentUser.CreateSubKey(ApplicationAssociationToastsRelative);
                toast?.SetValue(progId + ext, 0, RegistryValueKind.DWord);
            }
            catch { }

            // 经典 UserChoice
            bool legacyOk = WriteChoiceKey(UserChoiceRelative, progId, hash);
            // Windows 11 24H2+ 的 UserChoiceLatest
            try
            {
                WriteLatestChoiceKey(UserChoiceLatestRelative, progId, hash);
            }
            catch { }
            return legacyOk;
        }
        catch (Exception ex)
        {
            Log("TryWriteUserChoice 失败: " + ex.Message);
            return false;
        }
    }

    private static bool WriteChoiceKey(string relativeKey, string progId, string hash)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(relativeKey);
            if (key is null) return false;
            key.SetValue("ProgId", progId, RegistryValueKind.String);
            key.SetValue("Hash", hash, RegistryValueKind.String);
            return true;
        }
        catch (Exception ex)
        {
            Log("写入 " + relativeKey + " 被系统拒绝: " + ex.Message);
            return false;
        }
    }

    private static bool WriteLatestChoiceKey(string relativeKey, string progId, string hash)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(relativeKey);
            if (key is null) return false;
            using (var prog = key.CreateSubKey("ProgId"))
            {
                prog?.SetValue("", progId, RegistryValueKind.String);
            }
            key.SetValue("Hash", hash, RegistryValueKind.String);
            return true;
        }
        catch (Exception ex)
        {
            Log("写入 " + relativeKey + " 被系统拒绝: " + ex.Message);
            return false;
        }
    }

    /// <summary>
    /// 微软 UserChoice 哈希算法（公开的逆向实现，用于 Win10/11 计算 Hash 值）。
    /// 参考 SFTA / SetUserFTA 的开源实现。
    /// </summary>
    public static string ComputeUserChoiceHash(string baseInfo)
    {
        byte[] bytes = Encoding.Unicode.GetBytes(baseInfo);
        var list = new List<byte>(bytes) { 0, 0 };
        bytes = list.ToArray();
        byte[] md5 = MD5.HashData(bytes);

        static long LongAt(byte[] b, int i) => BitConverter.ToInt32(b, i);
        static long I32(long v) => BitConverter.ToInt32(BitConverter.GetBytes(v), 0);
        static long Shift(long v, int c) => (v & 0x80000000L) != 0 ? ((v >> c) ^ 0xFFFF0000L) : (v >> c);

        int lengthBase = (baseInfo.Length * 2) + 2;
        long length = ((lengthBase & 4) <= 1 ? 1 : 0) + Shift(lengthBase, 2) - 1;
        byte[] outHash = new byte[16];

        {
            long pdata = 0, cache = 0, outHash1 = 0, outHash2 = 0;
            long md51 = (LongAt(md5, 0) | 1) + 0x69FB0000L;
            long md52 = (LongAt(md5, 4) | 1) + 0x13DB0000L;
            int counter = (int)Shift(length - 2, 1) + 1;
            for (int n = 0; n < counter; n++)
            {
                long r0 = I32(LongAt(bytes, (int)pdata) + outHash1);
                long r1_0 = I32(LongAt(bytes, (int)(pdata + 4)));
                pdata += 8;
                long r2_0 = I32((r0 * md51) - (0x10FA9605L * Shift(r0, 16)));
                long r2_1 = I32((0x79F8A395L * r2_0) + (0x689B6B9FL * Shift(r2_0, 16)));
                long r3 = I32((0xEA970001L * r2_1) - (0x3C101569L * Shift(r2_1, 16)));
                long r4_0 = I32(r3 + r1_0);
                long r5_0 = I32(cache + r3);
                long r6_0 = I32((r4_0 * md52) - (0x3CE8EC25L * Shift(r4_0, 16)));
                long r6_1 = I32((0x59C3AF2DL * r6_0) - (0x2232E0F1L * Shift(r6_0, 16)));
                outHash1 = I32((0x1EC90001L * r6_1) + (0x35BD1EC9L * Shift(r6_1, 16)));
                outHash2 = I32(r5_0 + outHash1);
                cache = outHash2;
            }
            BitConverter.GetBytes((int)outHash1).CopyTo(outHash, 0);
            BitConverter.GetBytes((int)outHash2).CopyTo(outHash, 4);
        }
        {
            long pdata = 0, cache = 0, outHash1 = 0, outHash2 = 0;
            long md51 = (LongAt(md5, 0) | 1);
            long md52 = (LongAt(md5, 4) | 1);
            int counter = (int)Shift(length - 2, 1) + 1;
            for (int n = 0; n < counter; n++)
            {
                long r0 = I32(LongAt(bytes, (int)pdata) + outHash1);
                pdata += 8;
                long r1_0 = I32(r0 * md51);
                long r1_1 = I32((0xB1110000L * r1_0) - (0x30674EEFL * Shift(r1_0, 16)));
                long r2_0 = I32((0x5B9F0000L * r1_1) - (0x78F7A461L * Shift(r1_1, 16)));
                long r2_1 = I32((0x12CEB96DL * Shift(r2_0, 16)) - (0x46930000L * r2_0));
                long r3 = I32((0x1D830000L * r2_1) + (0x257E1D83L * Shift(r2_1, 16)));
                long r4_0 = I32(md52 * (r3 + LongAt(bytes, (int)(pdata - 4))));
                long r4_1 = I32((0x16F50000L * r4_0) - (0x5D8BE90BL * Shift(r4_0, 16)));
                long r5_0 = I32((0x96FF0000L * r4_1) - (0x2C7C6901L * Shift(r4_1, 16)));
                long r5_1 = I32((0x2B890000L * r5_0) + (0x7C932B89L * Shift(r5_0, 16)));
                outHash1 = I32((0x9F690000L * r5_1) - (0x405B6097L * Shift(r5_1, 16)));
                outHash2 = I32(outHash1 + cache + r3);
                cache = outHash2;
            }
            BitConverter.GetBytes((int)outHash1).CopyTo(outHash, 8);
            BitConverter.GetBytes((int)outHash2).CopyTo(outHash, 12);
        }
        long v1 = LongAt(outHash, 8) ^ LongAt(outHash, 0);
        long v2 = LongAt(outHash, 12) ^ LongAt(outHash, 4);
        byte[] outBase = new byte[8];
        BitConverter.GetBytes((int)v1).CopyTo(outBase, 0);
        BitConverter.GetBytes((int)v2).CopyTo(outBase, 4);
        return Convert.ToBase64String(outBase);
    }

    // ---------- 每周计划任务 ----------

    /// <summary>计划任务命令行参数（便于单测，不实际执行）。</summary>
    public static string BuildCreateTaskArguments(string exePath)
    {
        return $"/Create /TN \"{TaskName}\" /TR \"\\\"{Path.GetFullPath(exePath)}\\\" {GuardArgument}\" /SC WEEKLY /D SUN /ST 09:00 /F";
    }

    public static string BuildDeleteTaskArguments() => $"/Delete /TN \"{TaskName}\" /F";

    public static string BuildQueryTaskArguments() => $"/Query /TN \"{TaskName}\"";

    public static bool IsWeeklyTaskInstalled()
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", BuildQueryTaskArguments())
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            using var p = Process.Start(psi);
            if (p is null) return false;
            p.WaitForExit(4000);
            return p.HasExited && p.ExitCode == 0;
        }
        catch { return false; }
    }

    public static bool EnsureWeeklyTask(string exePath)
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", BuildCreateTaskArguments(exePath))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            using var p = Process.Start(psi);
            if (p is null) return false;
            p.WaitForExit(6000);
            bool ok = p.HasExited && p.ExitCode == 0;
            if (!ok) Log("创建每周巡查任务失败: " + p.StandardError.ReadToEnd());
            return ok;
        }
        catch (Exception ex)
        {
            Log("创建每周巡查任务异常: " + ex.Message);
            return false;
        }
    }

    public static bool RemoveWeeklyTask()
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", BuildDeleteTaskArguments())
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            using var p = Process.Start(psi);
            if (p is null) return false;
            p.WaitForExit(4000);
            return p.HasExited && p.ExitCode == 0;
        }
        catch { return false; }
    }

    /// <summary>打开 Windows「默认应用」中 GerbeePDF 的设置页面（无法直接写入时的引导兜底）。</summary>
    public static void OpenDefaultAppsSettings()
    {
        try
        {
            Process.Start(new ProcessStartInfo("ms-settings:defaultapps?registeredAppUser=GerbeePDF") { UseShellExecute = true });
        }
        catch
        {
            try { Process.Start(new ProcessStartInfo("ms-settings:defaultapps") { UseShellExecute = true }); } catch { }
        }
    }

    // ---------- 巡查 / 守卫主流程 ----------

    /// <summary>
    /// 执行一次巡查：若当前不是 GerbeePDF 则尝试改回；若启用巡查则确保每周计划任务存在。
    /// </summary>
    public static DefaultAppGuardResult RunGuard(string exePath, string? settingsPath = null, bool manageTask = true)
    {
        if (string.IsNullOrWhiteSpace(exePath))
            throw new ArgumentException("可执行文件路径无效", nameof(exePath));
        var settings = LoadSettings(settingsPath);
        settings.LastCheckUtc = DateTime.UtcNow;
        if (!settings.Enabled)
        {
            SaveSettings(settings, settingsPath);
            return new DefaultAppGuardResult(IsGerbeeDefault(exePath), false, false, false, "每周巡查已关闭");
        }
        bool wasDefault = IsGerbeeDefault(exePath);
        bool attempted = false;
        bool succeeded = wasDefault;
        if (!wasDefault)
        {
            attempted = true;
            succeeded = TrySetDefaultPdf(exePath);
        }
        bool task = manageTask && EnsureWeeklyTask(exePath);
        SaveSettings(settings, settingsPath);
        string msg = wasDefault
            ? "当前已是默认 PDF 打开方式"
            : (succeeded ? "已自动改回 GerbeePDF 为默认 PDF 打开方式" : "未能自动设为默认（Windows 系统保护），请在「默认应用」中手动选择 GerbeePDF");
        Log($"巡查: wasDefault={wasDefault} attempted={attempted} succeeded={succeeded} task={task} msg={msg}");
        return new DefaultAppGuardResult(wasDefault, attempted, succeeded, task, msg);
    }

    /// <summary>设置开关：开启/关闭每周巡查。</summary>
    public static void SetEnabled(bool enabled, string exePath, string? settingsPath = null)
    {
        var settings = LoadSettings(settingsPath);
        settings.Enabled = enabled;
        SaveSettings(settings, settingsPath);
        if (enabled)
        {
            EnsureDefaultAppRegisteredSafe(exePath);
            TrySetDefaultPdf(exePath);
            EnsureWeeklyTask(exePath);
        }
        else
        {
            RemoveWeeklyTask();
        }
    }

    private static void EnsureDefaultAppRegisteredSafe(string exePath)
    {
        try { ExplorerContextMenuService.EnsureDefaultAppRegistered(exePath); } catch { }
    }
}
