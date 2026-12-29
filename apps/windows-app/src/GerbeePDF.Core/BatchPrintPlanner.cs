// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace GerbeePDF.Core;

/// <summary>#31 批量打印的单个来源：一个 PDF 或一张图片。</summary>
public sealed record BatchPrintSource(
    string Path,
    string DisplayName,
    bool IsImage,
    int PageCount,
    long FileSizeBytes,
    string? Password = null,
    string? ErrorMessage = null,
    bool NeedsPassword = false)
{
    /// <summary>是否可用（无错误且至少 1 页）。</summary>
    public bool IsValid => ErrorMessage is null && PageCount > 0;
}

/// <summary>
/// #31 批量打印计划：有序来源 + 页数统计 + 临时合并/清理的纯逻辑层（不依赖 WPF/Desktop）。
/// 与现有打印通道（PrintService.PrintPdf / PrintNUp / 单文档打印）完全隔离。
/// </summary>
public sealed class BatchPrintPlan
{
    public const string TemporaryFilePrefix = "gerbee-batchprint-";

    public IReadOnlyList<BatchPrintSource> Sources { get; }

    public BatchPrintPlan(IReadOnlyList<BatchPrintSource>? sources = null)
    {
        Sources = sources ?? Array.Empty<BatchPrintSource>();
    }

    /// <summary>参与打印的有效来源（保持列表顺序）。</summary>
    public IEnumerable<BatchPrintSource> ValidSources => Sources.Where(s => s.IsValid);

    public int ValidFileCount => ValidSources.Count();

    /// <summary>全部有效来源的合计页数。</summary>
    public int TotalPages => ValidSources.Sum(s => s.PageCount);

    public bool CanPrint => ValidFileCount > 0 && TotalPages > 0;

    /// <summary>底部合计文案，例如「3 个文件 · 共 7 页」。</summary>
    public string SummaryText
    {
        get
        {
            var files = ValidFileCount;
            return files == 0 ? "尚未添加可打印的文件" : $"{files} 个文件 · 共 {TotalPages} 页";
        }
    }

    /// <summary>系统打印任务标题，例如「批量打印：合同.pdf 等 3 个文件（共 7 页）」。</summary>
    public string JobTitle
    {
        get
        {
            var valid = ValidSources.ToList();
            if (valid.Count == 0) return "批量打印";
            return valid.Count == 1
                ? $"批量打印：{valid[0].DisplayName}（共 {TotalPages} 页）"
                : $"批量打印：{valid[0].DisplayName} 等 {valid.Count} 个文件（共 {TotalPages} 页）";
        }
    }

    /// <summary>按列表顺序得到合并输入 (路径, 密码) 序列；图片密码忽略（图片本身无密码）。</summary>
    public IReadOnlyList<(string InputPath, string? Password)> MakeMergeInputs() =>
        ValidSources.Select(s => (s.Path, s.IsImage ? null : s.Password)).ToList();

    /// <summary>将 index 对应来源上移一位；返回是否发生变化。</summary>
    public static bool MoveUp(IList<BatchPrintSource> sources, int index)
    {
        if (index <= 0 || index >= sources.Count) return false;
        (sources[index - 1], sources[index]) = (sources[index], sources[index - 1]);
        return true;
    }

    /// <summary>将 index 对应来源下移一位；返回是否发生变化。</summary>
    public static bool MoveDown(IList<BatchPrintSource> sources, int index)
    {
        if (index < 0 || index >= sources.Count - 1) return false;
        (sources[index + 1], sources[index]) = (sources[index], sources[index + 1]);
        return true;
    }

    // MARK: 临时输出

    /// <summary>系统临时目录中的唯一临时 PDF 路径（不落入用户目录）。</summary>
    public static string MakeTemporaryOutputPath() =>
        Path.Combine(Path.GetTempPath(), $"{TemporaryFilePrefix}{Guid.NewGuid():N}.pdf");

    /// <summary>是否为批量打印临时文件。</summary>
    public static bool IsTemporaryBatchFile(string path) =>
        Path.GetFileName(path).StartsWith(TemporaryFilePrefix, StringComparison.OrdinalIgnoreCase);

    /// <summary>删除临时文件（忽略不存在/占用等错误）。</summary>
    public static void TryDeleteTemporaryFile(string? path)
    {
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            if (File.Exists(path)) File.Delete(path);
        }
        catch
        {
            // 临时文件清理失败不影响主流程，系统临时目录会兜底回收
        }
    }

    /// <summary>
    /// 清理系统临时目录中超过 <paramref name="olderThan"/> 的遗留批量打印临时 PDF
    /// （应用崩溃/强杀时的兜底，启动时调用）。
    /// </summary>
    public static int CleanupStaleTemporaryFiles(TimeSpan olderThan, string? tempDirectory = null)
    {
        var dir = tempDirectory ?? Path.GetTempPath();
        var removed = 0;
        if (!Directory.Exists(dir)) return 0;
        var cutoff = DateTime.UtcNow - olderThan;
        foreach (var file in EnumerateFilesSafe(dir, TemporaryFilePrefix + "*.pdf"))
        {
            try
            {
                if (File.GetLastWriteTimeUtc(file) < cutoff)
                {
                    File.Delete(file);
                    removed++;
                }
            }
            catch
            {
                // 跳过被占用/无权限的遗留文件
            }
        }
        return removed;
    }

    // MARK: 文件夹收集

    /// <summary>是否为批量打印支持的来源文件（PDF 或平台支持的图片格式）。</summary>
    public static bool IsSupported(string path) =>
        OutputNaming.IsPdf(path) || OutputNaming.IsSupportedImage(path);

    /// <summary>
    /// 展开输入（文件/文件夹）并过滤支持的 PDF/图片：
    /// - 直接传入的文件保持原有顺序（拖入顺序）；文件夹递归展开，内部按文件名自然排序（a2 在 a10 前）。
    /// - 跳过隐藏/系统文件、不支持的类型与不存在的路径。
    /// - 按规范化全路径（大小写不敏感）去重，保留首次出现的位置。
    /// </summary>
    public static (List<string> Files, List<string> Skipped) Collect(IEnumerable<string> paths, bool recursive = true)
    {
        var result = new List<string>();
        var skipped = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        void AddIfNeeded(string file)
        {
            var full = NormalizePath(file);
            if (seen.Add(full)) result.Add(full);
        }

        foreach (var raw in paths)
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            if (Directory.Exists(raw))
            {
                foreach (var file in EnumerateFolder(raw, recursive))
                {
                    if (IsSupported(file)) AddIfNeeded(file);
                    else skipped.Add(Path.GetFileName(file));
                }
            }
            else if (File.Exists(raw))
            {
                if (IsSupported(raw)) AddIfNeeded(raw);
                else skipped.Add(Path.GetFileName(raw));
            }
            else
            {
                skipped.Add(Path.GetFileName(raw.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)));
            }
        }
        return (result, skipped);
    }

    private static List<string> EnumerateFolder(string folder, bool recursive)
    {
        var found = new List<string>();
        try
        {
            var options = new EnumerationOptions
            {
                RecurseSubdirectories = recursive,
                IgnoreInaccessible = true,
                AttributesToSkip = FileAttributes.Hidden | FileAttributes.System,
                ReturnSpecialDirectories = false
            };
            foreach (var file in Directory.EnumerateFiles(folder, "*", options))
            {
                // 跳过 . 开头的隐藏文件（Windows 上点文件不一定带 Hidden 属性）
                if (Path.GetFileName(file).StartsWith(".", StringComparison.Ordinal)) continue;
                // 跳过重解析点（符号链接/联接点）造成的循环与跨卷意外收集
                try
                {
                    var attrs = File.GetAttributes(file);
                    if ((attrs & FileAttributes.ReparsePoint) != 0) continue;
                }
                catch
                {
                    continue;
                }
                found.Add(NormalizePath(file));
            }
        }
        catch
        {
            // 无权限/目录消失：按空文件夹处理
        }
        found.Sort(NaturalCompare);
        return found;
    }

    private static string NormalizePath(string path)
    {
        try
        {
            return Path.GetFullPath(path);
        }
        catch
        {
            return path;
        }
    }

    // MARK: 自然排序

    /// <summary>自然顺序比较（a2 在 a10 前）：先比较文件名，其次比较完整路径；与 macOS 语义一致。</summary>
    public static int NaturalCompare(string a, string b)
    {
        var nameCmp = NaturalCompareNames(Path.GetFileName(a), Path.GetFileName(b));
        if (nameCmp != 0) return nameCmp;
        return NaturalCompareNames(a, b);
    }

    /// <summary>按字符段比较字符串：连续数字按数值比较，其余按不区分大小写的序比较。</summary>
    public static int NaturalCompareNames(string a, string b)
    {
        int ia = 0, ib = 0;
        while (ia < a.Length && ib < b.Length)
        {
            var ca = a[ia];
            var cb = b[ib];
            if (char.IsDigit(ca) && char.IsDigit(cb))
            {
                var startA = ia;
                var startB = ib;
                while (ia < a.Length && char.IsDigit(a[ia])) ia++;
                while (ib < b.Length && char.IsDigit(b[ib])) ib++;
                var sa = a.AsSpan(startA, ia - startA).TrimStart('0');
                var sb = b.AsSpan(startB, ib - startB).TrimStart('0');
                if (sa.Length != sb.Length) return sa.Length < sb.Length ? -1 : 1;
                var numCmp = sa.SequenceCompareTo(sb);
                if (numCmp != 0) return numCmp < 0 ? -1 : 1;
            }
            else
            {
                var cmp = char.ToLowerInvariant(ca).CompareTo(char.ToLowerInvariant(cb));
                if (cmp != 0) return cmp < 0 ? -1 : 1;
                ia++;
                ib++;
            }
        }
        if (ia < a.Length) return 1;
        if (ib < b.Length) return -1;
        return 0;
    }

    // MARK: 页数/加密检查

    /// <summary>检查单个文件，生成来源条目（不抛错；失败信息写入 ErrorMessage）。</summary>
    public static BatchPrintSource InspectSource(string path, string? password = null)
    {
        var name = Path.GetFileName(path);
        var isImage = OutputNaming.IsSupportedImage(path);
        long size = 0;
        try
        {
            if (File.Exists(path)) size = new FileInfo(path).Length;
        }
        catch
        {
            // 文件大小仅用于展示
        }

        if (!File.Exists(path))
        {
            return new BatchPrintSource(path, name, isImage, 0, 0, password, "找不到文件");
        }

        if (isImage)
        {
            // 仅验证图片头可解码（不整张渲染）；多页 TIFF 展开全部帧，其余图片为 1 页。
            var ext = System.IO.Path.GetExtension(path).ToLowerInvariant();
            try
            {
                using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                var decoder = System.Windows.Media.Imaging.BitmapDecoder.Create(
                    stream,
                    System.Windows.Media.Imaging.BitmapCreateOptions.PreservePixelFormat,
                    System.Windows.Media.Imaging.BitmapCacheOption.None);
                if (decoder.Frames.Count == 0)
                {
                    return new BatchPrintSource(path, name, true, 0, size, password, "无法读取图片：" + name);
                }
                var pageCount = (ext is ".tif" or ".tiff" && decoder.Frames.Count > 1) ? decoder.Frames.Count : 1;
                return new BatchPrintSource(path, name, true, pageCount, size, password);
            }
            catch (Exception ex)
            {
                var errMsg = ext is ".heic" or ".heif" or ".avif"
                    ? $"系统缺少 {ext.ToUpperInvariant()} 解码器（请在 Microsoft Store 安装免费扩展）：{name}"
                    : "无法读取图片：" + ex.Message;
                return new BatchPrintSource(path, name, true, 0, size, password, errMsg);
            }
        }

        if (!OutputNaming.IsPdf(path))
        {
            return new BatchPrintSource(path, name, false, 0, size, password, "不支持的文件类型：" + name);
        }

        try
        {
            var pages = PdfRenderService.GetPageCount(path, password);
            if (pages <= 0)
            {
                return new BatchPrintSource(path, name, false, 0, size, password, "PDF 没有可打印的页面：" + name);
            }
            return new BatchPrintSource(path, name, false, pages, size, password);
        }
        catch (PdfPasswordRequiredException ex)
        {
            return new BatchPrintSource(path, name, false, 0, size, password, ex.Message, NeedsPassword: true);
        }
        catch (PdfWrongPasswordException ex)
        {
            return new BatchPrintSource(path, name, false, 0, size, password, ex.Message, NeedsPassword: true);
        }
        catch (Exception ex)
        {
            return new BatchPrintSource(path, name, false, 0, size, password, "无法打开 PDF：" + ex.Message);
        }
    }

    /// <summary>检查一批来源（保持传入顺序），生成批量打印计划。</summary>
    public static BatchPrintPlan Inspect(IEnumerable<string> paths, Func<string, string?>? passwordProvider = null)
    {
        passwordProvider ??= _ => null;
        var list = new List<BatchPrintSource>();
        foreach (var path in paths)
        {
            list.Add(InspectSource(path, passwordProvider(path)));
        }
        return new BatchPrintPlan(list);
    }

    // MARK: 临时合并

    /// <summary>
    /// 按顺序把 `plan` 的有效来源静默合并为系统临时目录中的单一临时 PDF。
    /// 返回临时文件路径；失败时清理半成品并抛出异常。
    /// </summary>
    public static string MergeToTemporaryPdf(BatchPrintPlan plan, Action<double>? progress = null)
    {
        if (!plan.CanPrint)
        {
            throw new PdfEngineException("没有可打印的文件。");
        }
        var output = MakeTemporaryOutputPath();
        try
        {
            PdfDocumentOperations.Merge(plan.MakeMergeInputs(), output, progress, allowRasterFallback: true);
            return output;
        }
        catch
        {
            TryDeleteTemporaryFile(output);
            throw;
        }
    }

    private static IEnumerable<string> EnumerateFilesSafe(string dir, string pattern)
    {
        try
        {
            return Directory.EnumerateFiles(dir, pattern, SearchOption.TopDirectoryOnly).ToList();
        }
        catch
        {
            return Array.Empty<string>();
        }
    }
}
