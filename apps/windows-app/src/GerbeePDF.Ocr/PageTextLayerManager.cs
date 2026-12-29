// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using GerbeePDF.Core.TextSelection;
using Windows.Media.Ocr;

namespace GerbeePDF.Ocr;

/// <summary>文本选择层的文档级状态快照（供状态栏展示；带 Generation 防跨切标签旧回调覆盖，W-08）。</summary>
public sealed record PageTextLayerState(
    bool HasDocument,
    int TotalPages,
    int ReadyPages,
    int OcrDonePages,
    bool OcrUnavailable,
    string? OcrUnavailableReason,
    bool IsComplete,
    int Generation = 0);

/// <summary>
/// 文档级页面文本布局管理器：
/// 1. 文本型页面用 PDFium 提取字符框（不 OCR）；
/// 2. 扫描页/零文本页由 Windows.Media.Ocr 后台自动识别（单并发、当前页优先、可取消）；
/// 3. 缓存归一化布局（0..1 坐标），缩放/重建阅读页不重复提取或 OCR；
/// 4. 文档切换/编辑提交（generation 变化）时丢弃旧结果，语言包缺失优雅降级。
/// </summary>
public sealed class PageTextLayerManager : IDisposable
{
    private readonly object _sync = new();
    private readonly IReadOnlyList<string>? _preferredLanguages;
    private readonly Func<byte[], int, string?, CancellationToken, Task<OcrOverlayPageResult>>? _ocrOverride;
    private readonly Func<IReadOnlyList<OcrLanguageInfo>> _availability;
    private readonly Func<IReadOnlyList<string>?, OcrEngine?> _engineFactory;

    private readonly Dictionary<int, PageTextLayout> _layouts = new();
    private readonly Dictionary<int, bool> _pending = new(); // page -> allowOcr
    private readonly HashSet<int> _inFlight = new();
    private readonly HashSet<int> _ocrAttempted = new();
    private readonly SemaphoreSlim _wake = new(0);
    private readonly Task _worker;

    private CancellationTokenSource _cts = new();
    private readonly List<CancellationTokenSource> _retiredCts = new();
    private int _generation;
    private bool _disposed;

    private byte[]? _pdfBytes;
    private string? _pendingPath;
    private string? _password;
    private int _pageCount;
    private int _currentPage;
    private bool _autoOcr;
    private bool _hasDocument;

    private OcrEngine? _engine;
    private bool _ocrUnavailable;
    private string? _ocrUnavailableReason;
    private int _ocrDonePages;

    public PageTextLayerManager(
        IReadOnlyList<string>? preferredLanguages = null,
        Func<byte[], int, string?, CancellationToken, Task<OcrOverlayPageResult>>? ocrOverride = null,
        Func<IReadOnlyList<OcrLanguageInfo>>? availabilityOverride = null,
        Func<IReadOnlyList<string>?, OcrEngine?>? engineFactory = null)
    {
        _preferredLanguages = preferredLanguages;
        _ocrOverride = ocrOverride;
        _availability = availabilityOverride ?? WindowsOcrAvailability.GetInstalledLanguages;
        _engineFactory = engineFactory ?? WindowsOcrService.CreateEngine;
        _worker = Task.Run(WorkerLoopAsync);
    }

    public event Action<PageTextLayerState>? StateChanged;
    public event Action<int, PageTextLayout>? LayoutReady;

    public int PageCount
    {
        get { lock (_sync) return _pageCount; }
    }

    /// <summary>当前文档代际编号，用于 UI 过滤切标签/切文档前的过时异步回调（W-08）。</summary>
    public int Generation
    {
        get { lock (_sync) return _generation; }
    }

    public PageTextLayout? TryGetLayout(int pageIndex)
    {
        lock (_sync)
        {
            return _layouts.TryGetValue(pageIndex, out var layout) ? layout : null;
        }
    }

    public IReadOnlyDictionary<int, PageTextLayout> SnapshotLayouts()
    {
        lock (_sync)
        {
            return new Dictionary<int, PageTextLayout>(_layouts);
        }
    }

    public PageTextLayerState GetState()
    {
        lock (_sync)
        {
            return BuildStateLocked();
        }
    }

    /// <summary>切换/重新加载文档：取消旧任务、可选回填标签级缓存布局，仅对缺失页面入队（W-08）。</summary>
    public void ResetDocument(
        string path,
        string? password,
        int pageCount,
        int currentPage,
        bool autoOcr,
        IReadOnlyDictionary<int, PageTextLayout>? cachedLayouts = null)
    {
        // 只记录路径，文件字节在后台线程按需读取，避免大文档阻塞 UI 线程
        ResetCore(null, File.Exists(path) ? path : null, password, pageCount, currentPage, autoOcr, cachedLayouts);
    }

    /// <summary>以内存字节重置文档（测试/会话快照直接复用）。</summary>
    public void ResetDocument(byte[] pdfBytes, string? password, int pageCount, int currentPage, bool autoOcr)
    {
        ResetCore(pdfBytes, null, password, pageCount, currentPage, autoOcr, null);
    }

    /// <summary>关闭文档：取消后台任务并清空缓存。</summary>
    public void CloseDocument()
    {
        ResetCore(null, null, null, 0, 0, false, null);
    }

    private void ResetCore(
        byte[]? bytes,
        string? path,
        string? password,
        int pageCount,
        int currentPage,
        bool autoOcr,
        IReadOnlyDictionary<int, PageTextLayout>? cachedLayouts)
    {
        PageTextLayerState state;
        lock (_sync)
        {
            _generation++;
            var oldCts = _cts;
            _cts = new CancellationTokenSource();
            try { oldCts.Cancel(); } catch { }
            // 若当前无任务在跑，立即释放旧 CTS；否则交由 worker 完成当前迭代后统一 Dispose（W-08）
            if (_inFlight.Count == 0)
            {
                try { oldCts.Dispose(); } catch { }
            }
            else
            {
                _retiredCts.Add(oldCts);
            }
            _layouts.Clear();
            _pending.Clear();
            _inFlight.Clear();
            _ocrAttempted.Clear();
            _pdfBytes = bytes;
            _pendingPath = path;
            _password = password;
            _pageCount = Math.Max(0, pageCount);
            _currentPage = Math.Clamp(currentPage, 0, Math.Max(0, _pageCount - 1));
            _autoOcr = autoOcr;
            _hasDocument = bytes is not null || path is not null;
            _ocrDonePages = 0;
            _ocrUnavailable = false;
            _ocrUnavailableReason = null;

            if (_hasDocument && _pageCount > 0)
            {
                if (cachedLayouts is not null)
                {
                    foreach (var (idx, cached) in cachedLayouts)
                    {
                        if (idx >= 0 && idx < _pageCount)
                        {
                            _layouts[idx] = cached;
                            if (cached.Source == PageTextSource.Ocr)
                            {
                                _ocrDonePages++;
                                _ocrAttempted.Add(idx);
                            }
                        }
                    }
                }
                for (var i = 0; i < _pageCount; i++)
                {
                    if (_layouts.ContainsKey(i)) continue;
                    // autoOcr=false 时仍入队但不允许 OCR（只提取 PDF 文本层，滚动/点选立即可选）
                    _pending[i] = autoOcr;
                }
            }
            state = BuildStateLocked();
        }

        try { _wake.Release(); } catch { }
        RaiseState(state);
    }

    public void SetCurrentPage(int pageIndex)
    {
        lock (_sync)
        {
            _currentPage = Math.Clamp(pageIndex, 0, Math.Max(0, _pageCount - 1));
        }
        try { _wake.Release(); } catch { }
    }

    /// <summary>
    /// 按需请求一页（滚动/点击/右键/全选时调用）。
    /// allowOcr=false 表示只看 PDF 文本层（不触发 OCR）；allowOcr=true 时若语言包未安装会重新探测一次引擎。
    /// </summary>
    public void RequestPage(int pageIndex, bool allowOcr = true)
    {
        PageTextLayerState? state = null;
        lock (_sync)
        {
            if (!_hasDocument || pageIndex < 0 || pageIndex >= _pageCount) return;
            if (_inFlight.Contains(pageIndex) || _pending.ContainsKey(pageIndex)) return;
            if (_layouts.TryGetValue(pageIndex, out var existing))
            {
                // Auto-OCR 关闭时若已提取过（哪怕是扫描页 None），绝不重复入队（W-07）
                if (!allowOcr) return;
                if (existing.Source != PageTextSource.None && existing.Source != PageTextSource.Failed) return;
                // 已尝试过 OCR（无结果/失败）或语言包缺失：不再自动重试，避免悬停/拖动时反复排队
                if (_ocrAttempted.Contains(pageIndex) || _ocrUnavailable) return;
            }
            _pending[pageIndex] = allowOcr;
            state = BuildStateLocked();
        }
        try { _wake.Release(); } catch { }
        if (state is not null) RaiseState(state);
    }

    /// <summary>用户显式要求重新探测 OCR（例如刚安装语言包后）并重试本页。</summary>
    public void ForceRetryOcr(int pageIndex)
    {
        PageTextLayerState? state = null;
        lock (_sync)
        {
            if (!_hasDocument || pageIndex < 0 || pageIndex >= _pageCount) return;
            _ocrUnavailable = false;
            _ocrUnavailableReason = null;
            _ocrAttempted.Remove(pageIndex);
            if (_inFlight.Contains(pageIndex) || _pending.ContainsKey(pageIndex)) return;
            _layouts.Remove(pageIndex);
            _pending[pageIndex] = true;
            state = BuildStateLocked();
        }
        try { _wake.Release(); } catch { }
        if (state is not null) RaiseState(state);
    }

    /// <summary>请求全部页面（仅按自动 OCR 设置决定是否 OCR）。</summary>
    public void RequestAll()
    {
        PageTextLayerState? state = null;
        lock (_sync)
        {
            if (!_hasDocument) return;
            for (var i = 0; i < _pageCount; i++)
            {
                if (_layouts.ContainsKey(i) || _pending.ContainsKey(i) || _inFlight.Contains(i)) continue;
                _pending[i] = _autoOcr;
            }
            state = BuildStateLocked();
        }
        try { _wake.Release(); } catch { }
        if (state is not null) RaiseState(state);
    }

    private async Task WorkerLoopAsync()
    {
        while (true)
        {
            int page;
            int gen;
            CancellationToken ct;
            bool allowOcr;
            lock (_sync)
            {
                if (_disposed) return;
                page = PickNextPageLocked(out allowOcr);
                if (page < 0)
                {
                    gen = -1;
                    ct = default;
                }
                else
                {
                    gen = _generation;
                    ct = _cts.Token;
                    _inFlight.Add(page);
                }
            }

            if (page < 0)
            {
                try { await _wake.WaitAsync(TimeSpan.FromMilliseconds(120)).ConfigureAwait(false); }
                catch { }
                continue;
            }

            PageTextLayout? result = null;
            var ocrRan = false;
            try
            {
                (result, ocrRan) = await ProcessPageAsync(gen, page, allowOcr, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                result = null;
            }
            catch (Exception ex)
            {
                result = PageTextLayout.Empty(page, PageTextSource.Failed, ex.Message);
            }

            PageTextLayerState? state = null;
            var published = false;
            List<CancellationTokenSource>? toDispose = null;
            lock (_sync)
            {
                if (gen == _generation) _inFlight.Remove(page);
                if (_inFlight.Count == 0 && _retiredCts.Count > 0)
                {
                    toDispose = new List<CancellationTokenSource>(_retiredCts);
                    _retiredCts.Clear();
                }
                if (!_disposed && gen == _generation && !ct.IsCancellationRequested && result is not null)
                {
                    _layouts[page] = result;
                    if (ocrRan)
                    {
                        _ocrDonePages++;
                        _ocrAttempted.Add(page);
                    }
                    published = true;
                    // 全页提取完毕且保留了磁盘路径时释放内存副本，避免多标签大文档长期驻留内存（W-08）
                    if (_pending.Count == 0 && _inFlight.Count == 0 && _layouts.Count >= _pageCount && _pendingPath is not null)
                    {
                        _pdfBytes = null;
                    }
                }
                state = BuildStateLocked();
            }
            if (toDispose is not null)
            {
                foreach (var old in toDispose)
                {
                    try { old.Dispose(); } catch { }
                }
            }

            if (published && result is not null)
            {
                try { LayoutReady?.Invoke(page, result); } catch { }
            }
            if (state is not null) RaiseState(state);
        }
    }

    private int PickNextPageLocked(out bool allowOcr)
    {
        allowOcr = false;
        if (_pending.Count == 0) return -1;
        var best = -1;
        var bestScore = int.MaxValue;
        foreach (var p in _pending.Keys)
        {
            var score = Math.Abs(p - _currentPage);
            if (score < bestScore || (score == bestScore && p < best))
            {
                bestScore = score;
                best = p;
            }
        }
        if (best >= 0)
        {
            allowOcr = _pending[best];
            _pending.Remove(best);
        }
        return best;
    }

    private async Task<(PageTextLayout Result, bool OcrRan)> ProcessPageAsync(int gen, int pageIndex, bool allowOcr, CancellationToken ct)
    {
        byte[]? bytes;
        string? path;
        string? password;
        lock (_sync)
        {
            if (gen != _generation) return (PageTextLayout.Empty(pageIndex, PageTextSource.None), false);
            bytes = _pdfBytes;
            path = _pendingPath;
            password = _password;
        }

        if (bytes is null && path is not null)
        {
            try
            {
                bytes = await Task.Run(() => File.ReadAllBytes(path), ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                return (PageTextLayout.Empty(pageIndex, PageTextSource.Failed, ex.Message), false);
            }

            if (bytes is not null)
            {
                lock (_sync)
                {
                    if (gen == _generation) _pdfBytes = bytes;
                }
            }
        }
        if (bytes is null) return (PageTextLayout.Empty(pageIndex, PageTextSource.Failed, "未找到文档数据"), false);

        ct.ThrowIfCancellationRequested();
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, pageIndex, password);
        if (gen != CurrentGeneration() || ct.IsCancellationRequested)
        {
            return (PageTextLayout.Empty(pageIndex, PageTextSource.None), false);
        }

        var needsOcr = layout.Source != PageTextSource.Failed
                       && layout.EffectiveCharCount < PdfTextGeometryExtractor.MinTextPageEffectiveChars;
        if (!needsOcr) return (layout, false);
        if (!allowOcr) return (layout, false);

        // 语言包/引擎可用性（无语言包则静默降级，保留零散 PDF 文本）
        if (!EnsureOcrReady(out var engine))
        {
            return (layout, false);
        }

        ct.ThrowIfCancellationRequested();
        try
        {
            OcrOverlayPageResult ocr;
            if (_ocrOverride is not null)
            {
                ocr = await _ocrOverride(bytes, pageIndex, password, ct).ConfigureAwait(false);
            }
            else
            {
                ocr = await WindowsOcrService.RecognizePageForOverlayAsync(
                    bytes, pageIndex, password, _preferredLanguages, 200, engine, ct).ConfigureAwait(false);
            }

            if (gen != CurrentGeneration() || ct.IsCancellationRequested)
            {
                return (PageTextLayout.Empty(pageIndex, PageTextSource.None), false);
            }

            var ocrLayout = OcrOverlayBuilder.ToPageTextLayout(ocr);
            if (ocrLayout.EffectiveCharCount >= PdfTextGeometryExtractor.MinTextPageEffectiveChars)
            {
                // 页面若已有少量 PDF 文本（例如页码），不覆盖而是合并，保留原精确文本
                var merged = layout.EffectiveCharCount > 0 ? MergeLayouts(pageIndex, ocrLayout, layout) : ocrLayout;
                return (merged, true);
            }

            if (layout.EffectiveCharCount > 0) return (layout, true);
            return (ocrLayout, true);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            if (layout.EffectiveCharCount > 0)
            {
                return (layout, true);
            }
            return (PageTextLayout.Empty(pageIndex, PageTextSource.Failed, ex.Message), true);
        }
    }

    private bool EnsureOcrReady(out OcrEngine? engine)
    {
        engine = null;
        lock (_sync)
        {
            if (_ocrUnavailable)
            {
                engine = _engine;
                return false;
            }
            if (_engine is not null)
            {
                engine = _engine;
                return true;
            }
        }

        if (_ocrOverride is not null)
        {
            return true;
        }

        try
        {
            var langs = _availability();
            if (langs is null || langs.Count == 0)
            {
                MarkOcrUnavailable("未安装 Windows OCR 语言包");
                return false;
            }
            var created = _engineFactory(_preferredLanguages);
            if (created is null)
            {
                MarkOcrUnavailable("无法初始化 Windows OCR 引擎");
                return false;
            }
            lock (_sync)
            {
                _engine = created;
                engine = created;
            }
            return true;
        }
        catch (Exception ex)
        {
            MarkOcrUnavailable(ex.Message);
            return false;
        }
    }

    private void MarkOcrUnavailable(string reason)
    {
        lock (_sync)
        {
            _ocrUnavailable = true;
            _ocrUnavailableReason = reason;
        }
    }

    private int CurrentGeneration()
    {
        lock (_sync) return _generation;
    }

    private static PageTextLayout MergeLayouts(int pageIndex, PageTextLayout ocrLayout, PageTextLayout pdfLayout)
    {
        var chars = new List<PageTextChar>(ocrLayout.Chars.Count + pdfLayout.Chars.Count + 1);
        chars.AddRange(ocrLayout.Chars);
        chars.Add(new PageTextChar(chars.Count, "\n", 0, 0, 0, 0, true, true, 0, -1, HasBox: false));
        chars.AddRange(pdfLayout.Chars);
        return PageTextLayout.FromChars(
            pageIndex,
            PageTextSource.Ocr,
            chars,
            ocrLayout.UsedLanguage,
            ocrLayout.RotationAppliedDegrees,
            ocrLayout.TextAngleDegrees,
            ocrLayout.IsLowQuality);
    }

    private PageTextLayerState BuildStateLocked()
    {
        var complete = !_hasDocument || (_layouts.Count >= _pageCount && _pending.Count == 0 && _inFlight.Count == 0);
        return new PageTextLayerState(
            _hasDocument,
            _pageCount,
            _layouts.Count,
            _ocrDonePages,
            _ocrUnavailable,
            _ocrUnavailableReason,
            complete,
            _generation);
    }

    private void RaiseState(PageTextLayerState? state)
    {
        if (state is null) return;
        try { StateChanged?.Invoke(state); } catch { }
    }

    public void Dispose()
    {
        CancellationTokenSource? activeCts;
        List<CancellationTokenSource> retired;
        lock (_sync)
        {
            if (_disposed) return;
            _disposed = true;
            _generation++;
            activeCts = _cts;
            retired = new List<CancellationTokenSource>(_retiredCts);
            _retiredCts.Clear();
            try { activeCts.Cancel(); } catch { }
            _layouts.Clear();
            _pending.Clear();
            _inFlight.Clear();
            _ocrAttempted.Clear();
            _engine = null;
            _hasDocument = false;
            _pageCount = 0;
            _pdfBytes = null;
            _pendingPath = null;
        }
        try { _wake.Release(); } catch { }
        try { _worker.Wait(TimeSpan.FromMilliseconds(300)); } catch { }
        try { activeCts.Dispose(); } catch { }
        foreach (var old in retired)
        {
            try { old.Dispose(); } catch { }
        }
        try { _wake.Dispose(); } catch { }
    }
}
