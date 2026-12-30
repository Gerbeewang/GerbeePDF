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
/// 精确目标体积求解器（#3，性能优化版）：
/// - 复用 PdfRasterCompressionSession：每个 DPI 只并行渲染一次并缓存位图，调 JPEG 质量仅并行重编码，不再反复重渲染整本；
/// - 试探阶段用「去重后 JPEG 字节和 + 已校准容器开销」快速估算成品体积，避免每次试探都组装并写入整份 PDF；
/// - 最终选中点真实组装一次校准，若偏离目标窗口再基于缓存位图做少量局部质量精修；
/// - 保留原文件不膨胀保护、严格 ≤ 目标、±容差、取消令牌与时间预算。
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

        double tolBytes = options.TargetBytes * Math.Max(0, options.TolerancePercent) / 100.0;
        // 默认容差兜底不小于 0.1%（与原行为一致）
        if (tolBytes < options.TargetBytes * 0.001) tolBytes = options.TargetBytes * 0.001;
        var minAcceptable = options.StrictBelow ? 0.0 : options.TargetBytes - tolBytes;
        var maxAcceptable = options.StrictBelow ? options.TargetBytes : options.TargetBytes + tolBytes;
        double target = options.TargetBytes;

        bool IsMatch(double size) => size >= minAcceptable && size <= maxAcceptable;

        string SizeStr(long b) => ByteSizeFormatter.Format(b);

        // 若原文件本身已满足目标上限（含容差窗口），直接保留原文件，避免无损画质劣化
        if (originalBytes <= maxAcceptable)
        {
            CopyIfDifferent(inputPath, outputPath);
            progress?.Invoke(1.0);
            sw.Stop();
            return MakeResult(outputPath, originalBytes, originalBytes, options.TargetBytes, 0, 1.0, 0, sw, true, true,
                "原文件体积已在目标范围内，已保留原文件");
        }

        using var session = new PdfRasterCompressionSession(pdfBytes, options.Password, options.KeepTextLayer);
        var tmpDir = Path.Combine(Path.GetTempPath(), $"gerbee-solver-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);

        try
        {
            // 先做无损结构优化尝试（轻量且保留矢量/原始画质）
            ct.ThrowIfCancellationRequested();
            var losslessPath = Path.Combine(tmpDir, "lossless.pdf");
            try
            {
                var losslessRes = PdfDocumentOperations.Compress(
                    new CompressionRequest(inputPath, losslessPath, CompressionPreset.Lossless,
                        KeepTextLayer: options.KeepTextLayer, AllowRasterize: false, Password: options.Password),
                    null);
                if (losslessRes.CompressedBytes >= minAcceptable && losslessRes.CompressedBytes <= maxAcceptable)
                {
                    CopyIfDifferent(losslessPath, outputPath);
                    progress?.Invoke(1.0);
                    sw.Stop();
                    return MakeResult(outputPath, originalBytes, losslessRes.CompressedBytes, options.TargetBytes, 0, 1.0, 1, sw, true, false,
                        "无损优化已达成目标体积");
                }
            }
            catch (OperationCanceledException) { throw; }
            catch
            {
                // 无损结构重写若因字体/编码不支持失败，不影响后续栅格化求解
            }

            const double qMin = 0.05, qMax = 1.0;
            double overhead = Math.Max(1024, session.PageCount * 900 + 1500);
            bool calibrated = false;
            int iterations = 0;
            var timeBudget = TimeSpan.FromSeconds(180);

            bool OutOfTime() => sw.Elapsed > timeBudget;

            bool Better(long a, long b)
            {
                var ai = IsMatch(a);
                var bi = IsMatch(b);
                if (ai != bi) return ai;
                if (options.StrictBelow)
                {
                    var au = a <= options.TargetBytes;
                    var bu = b <= options.TargetBytes;
                    if (au != bu) return au;
                    return au ? a > b : a < b;
                }
                return Math.Abs(a - target) < Math.Abs(b - target);
            }

            (long bytes, double dpi, double quality)? bestAny = null;
            long minEstimated = long.MaxValue;

            void Record(long bytes, double dpi, double q)
            {
                if (bytes < minEstimated) minEstimated = bytes;
                if (bestAny is null || Better(bytes, bestAny.Value.bytes))
                {
                    bestAny = (bytes, dpi, q);
                }
            }

            (long bytes, double quality) Eval(RenderedBitmapData[] level, double dpi, double q, bool exact = false)
            {
                ct.ThrowIfCancellationRequested();
                iterations++;
                progress?.Invoke(Math.Min(0.9, (double)iterations / 16.0));
                q = Math.Clamp(q, qMin, qMax);
                var jpegs = session.EncodeJpegs(level, q, ct);
                // PDFsharp 对每个 XImage 独立嵌入流，不会跨页合并相同 JPEG；直接求和（与真实成品字节一一对应）
                double sum = 0;
                for (var idx = 0; idx < jpegs.Length; idx++) sum += jpegs[idx].Length;
                long est = (long)Math.Round(sum + overhead);
                long actual = -1;
                if (exact || !calibrated)
                {
                    var data = session.BuildPdfBytes(jpegs, ct);
                    actual = data.Length;
                    est = actual;
                    overhead = Math.Max(0, data.Length - sum);
                    calibrated = true;
                }
                Record(est, dpi, q);
                return (est, q);
            }

            (double minBytes, double bestQ) SearchQualityAtDpi(double dpi, double? seedQ = null)
            {
                var level = session.GetRenderedLevel(dpi, ct);
                var low = Eval(level, dpi, qMin);
                if (low.bytes > maxAcceptable) return (low.bytes, qMin);

                var probe = Eval(level, dpi, seedQ ?? 0.7);
                double lo = low.quality, hi = qMax;
                double bestQ = low.quality;
                if (probe.bytes <= maxAcceptable) lo = Math.Max(lo, probe.quality);
                else hi = Math.Min(hi, probe.quality);

                // strictBelow 模式下有效目标下界取 target*(1-tolerance/100)，避免过早停在远低于目标的解
                var effectiveLower = options.StrictBelow
                    ? Math.Max(0.0, target * (1.0 - Math.Max(1.0, Math.Min(options.TolerancePercent, 2.0)) / 100.0))
                    : minAcceptable;
                var halfWindow = Math.Max(1.0, (maxAcceptable - effectiveLower) / 2.0);
                for (var step = 0; step < 9; step++)
                {
                    if (OutOfTime() || hi - lo < 0.012) break;
                    var mid = Math.Round((lo + hi) / 2, 2);
                    var c = Eval(level, dpi, mid);
                    if (c.bytes <= maxAcceptable)
                    {
                        lo = c.quality;
                        bestQ = c.quality;
                    }
                    else
                    {
                        hi = c.quality;
                    }
                    if (c.bytes >= effectiveLower && c.bytes <= maxAcceptable && Math.Abs(c.bytes - target) <= halfWindow * 0.35) break;
                }
                return (low.bytes, bestQ);
            }

            var ratio = originalBytes > 0 ? target / originalBytes : 0.5;
            // 根据总页数与平均页面面积限制最大 DPI，保证缓存位图不超过约 512MB
            double sumAreaPt2 = 0;
            foreach (var d in session.Dimensions) sumAreaPt2 += Math.Max(1, d.WidthPt) * Math.Max(1, d.HeightPt);
            double maxDpiForMemory = 600;
            if (sumAreaPt2 > 0)
            {
                // 每单位 (DPI²) 的字节数 = 总页面面积(pt²) * 4 字节/px / (72 pt/inch)²
                double bytesPerDpiSquared = sumAreaPt2 * 4.0 / (72.0 * 72.0);
                maxDpiForMemory = Math.Sqrt(420.0 * 1024 * 1024 / Math.Max(1.0, bytesPerDpiSquared));
                maxDpiForMemory = Math.Clamp(maxDpiForMemory, 36, 600);
            }
            double startDpi = ratio > 0.7 ? 170 : (ratio > 0.4 ? 135 : (ratio > 0.2 ? 105 : 80));
            double upperDpiCap = Math.Min(maxDpiForMemory, options.PreferQuality ? 600 : 240);
            startDpi = Math.Clamp(startDpi, 36, upperDpiCap);

            const double minDpi = 36.0;
            var effectiveLower = options.StrictBelow
                ? Math.Max(0.0, target * (1.0 - Math.Max(0.1, options.TolerancePercent) / 100.0))
                : minAcceptable;

            var initial = SearchQualityAtDpi(startDpi);

            if (initial.minBytes > maxAcceptable)
            {
                // 初始 DPI 下最低质量仍超标：二分 DPI 找最大可达标档位
                double loD = minDpi, hiD = startDpi;
                double bestD = minDpi;
                for (var i = 0; i < 8; i++)
                {
                    if (OutOfTime() || hiD - loD < 3) break;
                    var mid = Math.Round((loD + hiD) / 2);
                    var r = SearchQualityAtDpi(mid);
                    if (r.minBytes <= maxAcceptable) { loD = mid; bestD = mid; }
                    else { hiD = mid; }
                }
                SearchQualityAtDpi(bestD);
            }
            else if (options.PreferQuality && bestAny is not null && bestAny.Value.bytes < effectiveLower)
            {
                // 清晰优先且当前最优仍低于有效下限（含 StrictBelow 模式）：尝试提升 DPI 利用目标预算
                double loD = startDpi, hiD = Math.Min(upperDpiCap, startDpi * 3);
                double bestD = startDpi;
                for (var i = 0; i < 5; i++)
                {
                    if (OutOfTime() || hiD - loD < 3) break;
                    var mid = Math.Round((loD + hiD) / 2);
                    var r = SearchQualityAtDpi(mid);
                    if (r.minBytes <= maxAcceptable) { loD = mid; bestD = mid; }
                    else { hiD = mid; }
                }
                SearchQualityAtDpi(bestD);
            }

            ct.ThrowIfCancellationRequested();
            var anchorDpi = bestAny?.dpi ?? startDpi;
            var anchorQ = bestAny?.quality ?? 0.5;
            var bestLevel = session.GetRenderedLevel(anchorDpi, ct);

            // 真实组装输出一次并校准，若不在窗口内则在已缓存位图上做局部质量精修
            var bestJpegs = session.EncodeJpegs(bestLevel, anchorQ, ct);
            var tmpBest = Path.Combine(tmpDir, "best.pdf");
            session.WritePdfFile(bestJpegs, tmpBest, ct);
            long bestActual = new FileInfo(tmpBest).Length;
            double bestActualQ = anchorQ;
            double bestActualDpi = anchorDpi;

            double sumAnchor = bestJpegs.Sum(j => (double)j.Length);
            overhead = Math.Max(0, bestActual - sumAnchor);

            var refineLower = options.StrictBelow
                ? Math.Max(0.0, target * (1.0 - Math.Max(1.0, Math.Min(options.TolerancePercent, 2.0)) / 100.0))
                : minAcceptable;
            bool InTargetWindow(double bytes) => bytes >= refineLower && bytes <= maxAcceptable && (!options.StrictBelow || bytes <= target);
            bool NeedsRefinement(long b) => !InTargetWindow(b);

            if (NeedsRefinement(bestActual) && !OutOfTime())
            {
                // 基于已编码位图做「整数质量档位去重 + 括号区间插值二分」（WIC QualityLevel 为 5..100 整数）
                var testedLevels = new HashSet<int>();
                var tested = new List<(int QLevel, double Q, long Bytes)>();

                void TryPoint(double qRaw)
                {
                    if (OutOfTime()) return;
                    ct.ThrowIfCancellationRequested();
                    var qLevel = Math.Clamp((int)Math.Round(qRaw * 100), 5, 100);
                    if (!testedLevels.Add(qLevel)) return;
                    var q = qLevel / 100.0;
                    iterations++;
                    var jpegs = session.EncodeJpegs(bestLevel, q, ct);
                    var data = session.BuildPdfBytes(jpegs, ct);
                    long actual = data.Length;
                    overhead = Math.Max(0, actual - jpegs.Sum(j => (double)j.Length));
                    if (actual < minEstimated) minEstimated = actual;
                    tested.Add((qLevel, q, actual));
                    if (Better(actual, bestActual))
                    {
                        bestActual = actual;
                        bestActualQ = q;
                        bestActualDpi = anchorDpi;
                        File.WriteAllBytes(tmpBest, data);
                    }
                }

                // 先广撒网扫整个 [qMin, qMax] 的 12 个均匀点（复用缓存位图，每点纯编码约 20ms）
                TryPoint(anchorQ);
                for (var i = 0; i <= 12 && !InTargetWindow(bestActual) && !OutOfTime(); i++)
                {
                    TryPoint(qMin + (qMax - qMin) * i / 12.0);
                }

                // 找到当前最接近目标且位于目标两侧的相邻整数质量档位做加密
                for (var round = 0; round < 14 && NeedsRefinement(bestActual) && !OutOfTime(); round++)
                {
                    var below = tested.Where(t => t.Bytes < target).OrderByDescending(t => t.Bytes).FirstOrDefault();
                    var above = tested.Where(t => t.Bytes >= target).OrderBy(t => t.Bytes).FirstOrDefault();
                    if (below.Bytes > 0 && above.Bytes > 0 && below.QLevel < above.QLevel)
                    {
                        if (above.QLevel - below.QLevel <= 1) break;
                        var ratioQ = below.Q + (above.Q - below.Q) * ((target - below.Bytes) / Math.Max(1.0, above.Bytes - below.Bytes));
                        var candQ = (round % 2 == 0) ? ratioQ : (below.Q + above.Q) / 2.0;
                        var candLevel = Math.Clamp((int)Math.Round(candQ * 100), below.QLevel + 1, above.QLevel - 1);
                        if (testedLevels.Contains(candLevel))
                        {
                            candLevel = -1;
                            for (var qScan = below.QLevel + 1; qScan < above.QLevel; qScan++)
                            {
                                if (!testedLevels.Contains(qScan)) { candLevel = qScan; break; }
                            }
                            if (candLevel < 0) break;
                        }
                        TryPoint(candLevel / 100.0);
                    }
                    else
                    {
                        // 已扫过端点 5 与 100 仍同侧，当前 DPI 无法再逼近
                        break;
                    }
                }

                // 若因量化跳变确实无法在单一 DPI 命中，最后尝试 2 个邻近 DPI 的小范围点（复用缓存位图）
                if (NeedsRefinement(bestActual) && !OutOfTime())
                {
                    foreach (var dc in new[] { Math.Round(anchorDpi * 1.04), Math.Round(anchorDpi * 0.96) })
                    {
                        var d = Math.Clamp(dc, minDpi, upperDpiCap);
                        if (Math.Abs(d - anchorDpi) < 1) continue;
                        var lv2 = session.GetRenderedLevel(d, ct);
                        var seenLvl2 = new HashSet<int>();
                        for (var i = 0; i <= 14 && NeedsRefinement(bestActual) && !OutOfTime(); i++)
                        {
                            ct.ThrowIfCancellationRequested();
                            var qLevel = Math.Clamp((int)Math.Round((qMin + (qMax - qMin) * i / 14.0) * 100), 5, 100);
                            if (!seenLvl2.Add(qLevel)) continue;
                            var q = qLevel / 100.0;
                            iterations++;
                            var jpegs = session.EncodeJpegs(lv2, q, ct);
                            var data = session.BuildPdfBytes(jpegs, ct);
                            long actual = data.Length;
                            if (actual < minEstimated) minEstimated = actual;
                            if (Better(actual, bestActual))
                            {
                                bestActual = actual;
                                bestActualQ = q;
                                bestActualDpi = d;
                                File.WriteAllBytes(tmpBest, data);
                            }
                        }
                        if (!NeedsRefinement(bestActual)) break;
                    }
                }
            }

            // StrictBelow 兜底：若精修后仍超过目标且 DPI 高于 minDpi，则继续向下二分 DPI 直至 <= target
            if (options.StrictBelow && bestActual > options.TargetBytes && bestActualDpi > minDpi && !OutOfTime())
            {
                long EvalExactAt(RenderedBitmapData[] lv, double dpiVal, int qLevel)
                {
                    ct.ThrowIfCancellationRequested();
                    iterations++;
                    var q = Math.Clamp(qLevel, 5, 100) / 100.0;
                    var jpegs = session.EncodeJpegs(lv, q, ct);
                    var data = session.BuildPdfBytes(jpegs, ct);
                    long actual = data.Length;
                    if (actual < minEstimated) minEstimated = actual;
                    if (Better(actual, bestActual))
                    {
                        bestActual = actual;
                        bestActualQ = q;
                        bestActualDpi = dpiVal;
                        File.WriteAllBytes(tmpBest, data);
                    }
                    return actual;
                }

                double loD = minDpi;
                double hiD = bestActualDpi;
                double feasibleDpi = -1;

                for (var step = 0; step < 7 && hiD - loD >= 2 && !OutOfTime(); step++)
                {
                    var mid = Math.Clamp(Math.Floor((loD + hiD) / 2.0), minDpi, hiD - 1);
                    var lv = session.GetRenderedLevel(mid, ct);
                    var actualLow = EvalExactAt(lv, mid, 5);
                    if (actualLow <= options.TargetBytes)
                    {
                        feasibleDpi = mid;
                        loD = mid;
                    }
                    else
                    {
                        hiD = mid;
                    }
                }

                if (bestActual > options.TargetBytes && !OutOfTime())
                {
                    var lvMin = session.GetRenderedLevel(minDpi, ct);
                    var actualMin = EvalExactAt(lvMin, minDpi, 5);
                    if (actualMin <= options.TargetBytes)
                    {
                        feasibleDpi = minDpi;
                    }
                }

                if (feasibleDpi > 0 && !OutOfTime())
                {
                    var lvFeasible = session.GetRenderedLevel(feasibleDpi, ct);
                    int qLo = 5, qHi = 100;
                    while (qHi - qLo > 1 && !OutOfTime())
                    {
                        var qMid = (qLo + qHi) / 2;
                        var actualMid = EvalExactAt(lvFeasible, feasibleDpi, qMid);
                        if (actualMid <= options.TargetBytes) qLo = qMid;
                        else qHi = qMid;
                    }
                }
            }

            sw.Stop();
            if (bestActual >= originalBytes && originalBytes > 0)
            {
                CopyIfDifferent(inputPath, outputPath);
                var origErr = ((double)originalBytes - target) * 100.0 / target;
                return new SizeTargetResult(outputPath, originalBytes, originalBytes, options.TargetBytes,
                    origErr, 0, 1.0, iterations, sw.Elapsed.TotalSeconds, originalBytes <= maxAcceptable, true,
                    "原文件已是较小形态，栅格化后无法更小，已保留原文件");
            }

            CopyIfDifferent(tmpBest, outputPath);
            var finalBytes = new FileInfo(outputPath).Length;
            var finalErr = ((double)finalBytes - target) * 100.0 / target;
            var reached = IsMatch(finalBytes);
            var msg = reached
                ? $"已达成目标（误差 {finalErr:+0.0;-0.0;0.0}%，DPI {bestActualDpi:0}，质量 {bestActualQ:F2}）"
                : $"未完全达成目标（最接近体积 {SizeStr(finalBytes)}，目标 {SizeStr(options.TargetBytes)}，误差 {finalErr:+0.0;-0.0;0.0}%，建议适当放宽目标体积）";

            progress?.Invoke(1.0);
            return new SizeTargetResult(outputPath, originalBytes, finalBytes, options.TargetBytes,
                finalErr, bestActualDpi, bestActualQ, iterations, sw.Elapsed.TotalSeconds, reached, false, msg);
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    private static void CopyIfDifferent(string src, string dst)
    {
        if (!Path.GetFullPath(src).Equals(Path.GetFullPath(dst), StringComparison.OrdinalIgnoreCase))
        {
            var dir = Path.GetDirectoryName(dst);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.Copy(src, dst, overwrite: true);
        }
    }

    private static SizeTargetResult MakeResult(string outputPath, long orig, long final, long target,
        double dpi, double q, int iters, Stopwatch sw, bool reached, bool kept, string msg)
    {
        var err = ((double)final - target) * 100.0 / target;
        return new SizeTargetResult(outputPath, orig, final, target, err, dpi, q, iters,
            sw.Elapsed.TotalSeconds, reached, kept, msg);
    }
}
