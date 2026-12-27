// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;

namespace GerbeePDF.Core;

public sealed record SizeTargetOptions(
    long TargetBytes,
    double TolerancePercent = 2.0,
    bool StrictBelow = false,
    bool PreferQuality = true,
    bool KeepTextLayer = true,
    string? Password = null);

public sealed record SizeTargetResult(
    string OutputPath,
    long OriginalBytes,
    long FinalBytes,
    long TargetBytes,
    double ErrorPercent,
    double UsedDpi,
    double UsedQuality,
    int Iterations,
    double ElapsedSeconds,
    bool ReachedTarget,
    bool KeptOriginal,
    string Message);

/// <summary>
/// 精确目标体积求解器（#3）：连续二分调节 DPI 与 JPEG 质量，误差 ±2% 或严格 ≤ 目标，支持取消与最小可达报告。
/// </summary>
public static class PdfSizeTargetSolver
{
    public static SizeTargetResult Solve(
        string inputPath,
        string outputPath,
        SizeTargetOptions options,
        Action<double>? progress = null,
        CancellationToken ct = default)
    {
        if (!File.Exists(inputPath))
            throw new FileNotFoundException("未找到输入 PDF。", inputPath);
        if (options.TargetBytes <= 0)
            throw new PdfEngineException("目标体积必须大于 0。");

        var sw = Stopwatch.StartNew();
        var originalBytes = new FileInfo(inputPath).Length;
        var pdfBytes = File.ReadAllBytes(inputPath);
        var tolBytes = options.TargetBytes * Math.Max(0.1, options.TolerancePercent) / 100.0;
        var minAcceptable = options.StrictBelow ? 0.0 : options.TargetBytes - tolBytes;
        var maxAcceptable = options.StrictBelow ? options.TargetBytes : options.TargetBytes + tolBytes;

        var tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-solver-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);

        try
        {
            // 若原文件本身已达到或小于目标且严格低于目标，保留原文件避免不必要劣化
            if (originalBytes <= maxAcceptable && (options.StrictBelow || originalBytes <= options.TargetBytes))
            {
                if (!Path.GetFullPath(inputPath).Equals(Path.GetFullPath(outputPath), StringComparison.OrdinalIgnoreCase))
                    File.Copy(inputPath, outputPath, overwrite: true);
                progress?.Invoke(1.0);
                sw.Stop();
                var err = ((double)originalBytes - options.TargetBytes) * 100.0 / options.TargetBytes;
                return new SizeTargetResult(outputPath, originalBytes, originalBytes, options.TargetBytes,
                    err, 0, 1.0, 0, sw.Elapsed.TotalSeconds, true, true,
                    "原文件已是较小形态，栅格化后无法更小，已保留原文件");
            }

            // 1) 无损尝试
            var losslessPath = Path.Combine(tmpDir, "lossless.pdf");
            var losslessRes = PdfDocumentOperations.Compress(
                new CompressionRequest(inputPath, losslessPath, CompressionPreset.Lossless, KeepTextLayer: options.KeepTextLayer, AllowRasterize: false, Password: options.Password));
            if (losslessRes.CompressedBytes >= minAcceptable && losslessRes.CompressedBytes <= maxAcceptable)
            {
                File.Copy(losslessPath, outputPath, overwrite: true);
                progress?.Invoke(1.0);
                sw.Stop();
                var err = ((double)losslessRes.CompressedBytes - options.TargetBytes) * 100.0 / options.TargetBytes;
                return new SizeTargetResult(outputPath, originalBytes, losslessRes.CompressedBytes, options.TargetBytes,
                    err, 0, 1.0, 1, sw.Elapsed.TotalSeconds, true, false, "无损优化已达成目标体积");
            }

            double[] dpiLadder = options.PreferQuality ? [200, 150, 120, 96, 72, 54] : [150, 120, 96, 72, 54, 40];
            string? bestPath = null;
            long bestBytes = long.MaxValue;
            double bestDpi = dpiLadder[^1];
            double bestQuality = 0.25;
            double bestScore = double.MaxValue;
            int iterations = 0;

            bool IsMatch(long size) => size >= minAcceptable && size <= maxAcceptable;

            long TryRender(double dpi, double q, out string path)
            {
                ct.ThrowIfCancellationRequested();
                iterations++;
                path = Path.Combine(tmpDir, $"iter-{iterations}.pdf");
                PdfDocumentOperations.RasterizeCompress(pdfBytes, dpi, q, path, options.KeepTextLayer, options.Password);
                return new FileInfo(path).Length;
            }

            bool found = false;
            for (var di = 0; di < dpiLadder.Length && !found; di++)
            {
                ct.ThrowIfCancellationRequested();
                var dpi = dpiLadder[di];
                double lo = 0.10, hi = 0.92;

                var lowBytes = TryRender(dpi, lo, out var lowPath);
                UpdateBest(lowBytes, lowPath, dpi, lo);
                if (IsMatch(lowBytes)) { found = true; break; }

                // 此 DPI 的最小质量仍超出上限 -> 直接降 DPI
                if (lowBytes > maxAcceptable)
                {
                    progress?.Invoke((double)(di + 1) / dpiLadder.Length);
                    continue;
                }

                var highBytes = TryRender(dpi, hi, out var highPath);
                UpdateBest(highBytes, highPath, dpi, hi);
                if (IsMatch(highBytes)) { found = true; break; }

                // 二分搜索 JPEG 质量
                for (var step = 0; step < 6; step++)
                {
                    ct.ThrowIfCancellationRequested();
                    var mid = (lo + hi) / 2.0;
                    var midBytes = TryRender(dpi, mid, out var midPath);
                    UpdateBest(midBytes, midPath, dpi, mid);
                    if (IsMatch(midBytes))
                    {
                        found = true;
                        break;
                    }
                    if (midBytes > options.TargetBytes) hi = mid;
                    else lo = mid;
                }
                progress?.Invoke((double)(di + 1) / dpiLadder.Length);
            }

            void UpdateBest(long bytes, string path, double dpi, double quality)
            {
                double score = options.StrictBelow
                    ? (bytes <= options.TargetBytes ? options.TargetBytes - bytes : double.MaxValue / 2 + bytes)
                    : Math.Abs(bytes - options.TargetBytes);
                if (score < bestScore)
                {
                    bestScore = score;
                    bestBytes = bytes;
                    bestPath = path;
                    bestDpi = dpi;
                    bestQuality = quality;
                }
            }

            sw.Stop();
            if (bestPath is null || !File.Exists(bestPath) || bestBytes >= originalBytes)
            {
                if (!Path.GetFullPath(inputPath).Equals(Path.GetFullPath(outputPath), StringComparison.OrdinalIgnoreCase))
                    File.Copy(inputPath, outputPath, overwrite: true);
                var err = ((double)originalBytes - options.TargetBytes) * 100.0 / options.TargetBytes;
                return new SizeTargetResult(outputPath, originalBytes, originalBytes, options.TargetBytes,
                    err, 0, 1.0, iterations, sw.Elapsed.TotalSeconds, originalBytes <= maxAcceptable, true,
                    "原文件已是较小形态，栅格化后无法更小，已保留原文件");
            }

            File.Copy(bestPath, outputPath, overwrite: true);
            var finalErr = ((double)bestBytes - options.TargetBytes) * 100.0 / options.TargetBytes;
            var reached = IsMatch(bestBytes);
            var msg = reached
                ? $"已达成目标（误差 {finalErr:+0.0;-0.0;0.0}%，DPI {bestDpi:0}，质量 {bestQuality:F2}）"
                : $"未完全达成目标（最小可达 {ByteSizeFormatter.Format(bestBytes)}，误差 {finalErr:+0.0;-0.0;0.0}%，建议提高目标或降低页数）";

            progress?.Invoke(1.0);
            return new SizeTargetResult(outputPath, originalBytes, bestBytes, options.TargetBytes,
                finalErr, bestDpi, bestQuality, iterations, sw.Elapsed.TotalSeconds, reached, false, msg);
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }
}
