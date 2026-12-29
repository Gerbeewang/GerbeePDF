// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GerbeePDF.Core;
using GerbeePDF.Ocr;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// #13 AI 助手（Windows 版，与 macOS AIAssistantView 对齐）：
/// - 首次使用引导安装本地模型（不强制，可跳过或改用在线 API）；
/// - 仅「本地模型 / 在线 API」两种引擎，可切换并选择具体模型/配置；
/// - 自动提取 PDF 文本（文本层优先，扫描页用 Windows.Media.Ocr 自动 OCR）喂给大模型；
/// - AI 问答（全文喂给模型 + 页码引用）、长文档总结（一句话总结/核心要点/分章概述/结论，可导出 Markdown）、智能目录写入书签；
/// - AI 设置：本地模型目录下载/导入/删除、API 预设/多配置/Key 测试、推理参数、内存管理。
/// </summary>
internal static partial class V1FeatureDialogs
{
    private sealed class AiDocState
    {
        public string PdfPath = "";
        public string? Password;
        public AiDocumentText? DocText;
        public string TextSourcePath = "";
        public string Title = "";
    }

    public static void ShowAiAssistantDialog(Window owner, string pdfPath, string? password = null,
        Action<int>? jumpToPage = null, Action<List<BookmarkItem>>? onWriteBookmarks = null)
    {
        if (string.IsNullOrWhiteSpace(pdfPath) || !File.Exists(pdfPath))
        {
            MessageBox.Show(owner, "请先打开一个 PDF 文档再使用 AI 助手。", "AI 助手", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        try
        {
            ShowAiAssistantDialogCore(owner, pdfPath, password, jumpToPage, onWriteBookmarks);
        }
        catch (Exception ex)
        {
            AiPaths.Log($"打开 AI 助手失败：{ex}");
            MessageBox.Show(owner, "打开 AI 助手失败：" + ex.Message, "AI 助手", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private static void ShowAiAssistantDialogCore(Window owner, string pdfPath, string? password,
        Action<int>? jumpToPage, Action<List<BookmarkItem>>? onWriteBookmarks)
    {
        var win = DialogHelpers.CreateDialog(owner, "AI 助手", 920, 740, resizable: true);
        var store = AiProviderStore.Shared;
        var registry = AiLocalModelRegistry.Shared;
        var service = AiLocalLlmService.Shared;

        var docState = new AiDocState { PdfPath = pdfPath, Password = password };
        var docSummary = PdfRenderService.GetDocumentSummary(pdfPath, password);
        docState.Title = docSummary.Title ?? Path.GetFileNameWithoutExtension(pdfPath);
        var docPageCount = Math.Max(1, docSummary.PageCount);

        // 若本机未安装本地模型但已配置好在线 API，自动默认切到「在线 API」，
        // 避免用户填好 Key、测试通过却依然在用未安装的本地模型。
        if (store.EnginePreference == "local" && registry.SelectedModel is null
            && store.DefaultProvider is { } readyDef && store.IsReady(readyDef))
        {
            store.EnginePreference = "api";
        }

        // 顶部：引擎切换 + 模型/API 选择
        var engineCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 150 };
        engineCombo.Items.Add("本地模型");
        engineCombo.Items.Add("在线 API");
        engineCombo.SelectedIndex = store.EnginePreference == "api" ? 1 : 0;

        var modelCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 260, Margin = new Thickness(8, 0, 0, 0) };
        var apiCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 260, Margin = new Thickness(8, 0, 0, 0), Visibility = Visibility.Collapsed };
        var downloadLocalBtn = DialogHelpers.MakeSecondaryButton("下载本地模型…", (_, _) => { });
        downloadLocalBtn.Margin = new Thickness(8, 0, 0, 0);
        var apiSettingsBtn = DialogHelpers.MakeSecondaryButton("配置在线 API…", (_, _) => { });
        apiSettingsBtn.Margin = new Thickness(8, 0, 0, 0);
        var aiSettingsBtn = DialogHelpers.MakeSecondaryButton("AI 设置", (_, _) => { });

        // RefreshEngineUi 的程序化赋值（Items.Clear + SelectedIndex）会触发 SelectionChanged，
        // 若不屏蔽则每次窗口激活都误调用 service.Restart() 杀掉已加载的模型（数 GB 需重新加载）。
        bool suppressComboEvents = false;

        // 记住用户在当前窗口临时选中的 API 配置，避免 win.Activated 重置回默认配置（R7-11）
        Guid? selectedApiProviderId = store.DefaultProvider?.Id;
        var pdfUploadUnsupportedProviders = new HashSet<Guid>();
        var chatHistory = new List<AiChatMessage>();

        var uploadPdfCk = new CheckBox { Content = "直接上传 PDF 原件给 API", IsChecked = store.UploadRawPdfToApi, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
        var sendImagesCk = new CheckBox { Content = "扫描页直传图片", IsChecked = true, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
        var docInfoText = new TextBlock { Text = "", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) };
        Button? reExtractBtn = null;

        bool CanDirectUploadPdf()
        {
            if (engineCombo.SelectedIndex != 1 || uploadPdfCk.IsChecked != true) return false;
            if (!string.IsNullOrEmpty(docState.Password)) return false;
            var pid = selectedApiProviderId ?? store.DefaultProvider?.Id;
            if (pid.HasValue && pdfUploadUnsupportedProviders.Contains(pid.Value)) return false;
            try
            {
                var fi = new FileInfo(docState.PdfPath);
                return fi.Exists && fi.Length > 0 && fi.Length <= AiPdfAttachment.MaxDirectUploadBytes;
            }
            catch { return false; }
        }

        void UpdateDocBarUi()
        {
            var isApi = engineCombo.SelectedIndex == 1;
            var directPdf = CanDirectUploadPdf();
            uploadPdfCk.Visibility = isApi ? Visibility.Visible : Visibility.Collapsed;
            sendImagesCk.Visibility = (isApi && !directPdf) ? Visibility.Visible : Visibility.Collapsed;
            if (reExtractBtn is not null)
                reExtractBtn.Visibility = directPdf ? Visibility.Collapsed : Visibility.Visible;
            if (directPdf)
            {
                var fi = new FileInfo(docState.PdfPath);
                var sizeText = fi.Length >= 1048576 ? $"{fi.Length / 1048576.0:0.0} MB" : $"{Math.Max(1, fi.Length / 1024)} KB";
                docInfoText.Text = $"将直接上传 {fi.Name}（{docPageCount} 页 · {sizeText}）给在线 API 阅读（无需本地 OCR）";
            }
        }

        void RefreshEngineUi()
        {
            var pref = engineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            modelCombo.Visibility = pref == AiPreference.Local ? Visibility.Visible : Visibility.Collapsed;
            apiCombo.Visibility = pref == AiPreference.Api ? Visibility.Visible : Visibility.Collapsed;
            downloadLocalBtn.Visibility = pref == AiPreference.Local ? Visibility.Visible : Visibility.Collapsed;
            apiSettingsBtn.Visibility = pref == AiPreference.Api ? Visibility.Visible : Visibility.Collapsed;

            suppressComboEvents = true;
            try
            {
                modelCombo.Items.Clear();
                var models = registry.Models.Where(m => m.Exists()).ToList();
                foreach (var m in models) modelCombo.Items.Add(m.Name + " · " + m.Quantization);
                if (models.Count > 0)
                {
                    var idx = models.FindIndex(m => m.Id == registry.SelectedModelId);
                    modelCombo.SelectedIndex = idx >= 0 ? idx : 0;
                }

                apiCombo.Items.Clear();
                var provs = store.Providers;
                foreach (var p in provs) apiCombo.Items.Add($"{p.Name} · {p.ModelId}");
                var targetId = selectedApiProviderId ?? store.DefaultProvider?.Id;
                if (provs.Count > 0)
                {
                    var idx = targetId.HasValue ? provs.ToList().FindIndex(p => p.Id == targetId.Value) : 0;
                    if (idx < 0) idx = 0;
                    apiCombo.SelectedIndex = idx;
                    selectedApiProviderId = provs[idx].Id;
                }
                else
                {
                    selectedApiProviderId = null;
                }
            }
            finally { suppressComboEvents = false; }
            UpdateDocBarUi();
        }

        void SyncEngineAfterSettings()
        {
            var hasLocal = registry.SelectedModel is not null;
            var readyApi = store.DefaultProvider is { } d && store.IsReady(d);
            if (!hasLocal && readyApi && store.EnginePreference == "local")
                store.EnginePreference = "api";
            var wantIndex = store.EnginePreference == "api" ? 1 : 0;
            suppressComboEvents = true;
            try
            {
                if (engineCombo.SelectedIndex != wantIndex)
                    engineCombo.SelectedIndex = wantIndex;
                if (selectedApiProviderId is null || store.FindProvider(selectedApiProviderId.Value) is null)
                    selectedApiProviderId = store.DefaultProvider?.Id;
            }
            finally { suppressComboEvents = false; }
            RefreshEngineUi();
        }

        downloadLocalBtn.Click += (_, _) => { ShowOnboardingOrSettings(win, 0); SyncEngineAfterSettings(); };
        apiSettingsBtn.Click += (_, _) => { ShowAiSettingsDialog(win, initialTab: 1); SyncEngineAfterSettings(); };
        aiSettingsBtn.Click += (_, _) => { ShowAiSettingsDialog(win); SyncEngineAfterSettings(); };

        engineCombo.SelectionChanged += (_, _) =>
        {
            if (!suppressComboEvents)
            {
                store.EnginePreference = engineCombo.SelectedIndex == 1 ? "api" : "local";
            }
            RefreshEngineUi();
        };
        modelCombo.SelectionChanged += (_, _) =>
        {
            if (suppressComboEvents) return;
            var models = registry.Models.Where(m => m.Exists()).ToList();
            if (modelCombo.SelectedIndex >= 0 && modelCombo.SelectedIndex < models.Count)
            {
                registry.SetSelected(models[modelCombo.SelectedIndex].Id);
                service.Restart();
            }
        };
        apiCombo.SelectionChanged += (_, _) =>
        {
            if (suppressComboEvents) return;
            var provs = store.Providers;
            if (apiCombo.SelectedIndex >= 0 && apiCombo.SelectedIndex < provs.Count)
            {
                selectedApiProviderId = provs[apiCombo.SelectedIndex].Id;
                store.SetDefaultProvider(provs[apiCombo.SelectedIndex].Id);
                UpdateDocBarUi();
            }
        };

        // 功能页签
        var tabs = new TabControl { Margin = new Thickness(0, 8, 0, 0) };
        var qaPanel = new StackPanel();
        var summaryPanel = new StackPanel();
        var tocPanel = new StackPanel();
        tabs.Items.Add(new TabItem { Header = "AI 问答", Content = new ScrollViewer { Content = qaPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });
        tabs.Items.Add(new TabItem { Header = "长文档总结", Content = new ScrollViewer { Content = summaryPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });
        tabs.Items.Add(new TabItem { Header = "智能目录", Content = new ScrollViewer { Content = tocPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });

        // 文档文字状态条（在线 API 模式下优先直接上传 PDF 原件，无需先做本地 OCR）
        CancellationTokenSource? extractCts = null;
        reExtractBtn = DialogHelpers.MakeSecondaryButton("重新提取文字（含 OCR）", (_, _) => _ = ExtractDocTextAsync(force: true, forceOcr: true));

        async Task ExtractDocTextAsync(bool force, bool forceOcr = false)
        {
            if (!force && docState.DocText is not null && docState.TextSourcePath == docState.PdfPath) return;
            var curPdfPath = docState.PdfPath;
            var curPassword = docState.Password;
            var pref = engineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            var skipOcr = !forceOcr && pref == AiPreference.Api && sendImagesCk.IsChecked == true;
            extractCts?.Cancel();
            extractCts?.Dispose();
            extractCts = new CancellationTokenSource();
            var ct = extractCts.Token;
            docInfoText.Text = skipOcr ? "正在读取文本层（扫描页免 OCR 直传 API 看图）…" : "正在提取文档文字（扫描页会自动 OCR）…";
            try
            {
                var extracted = await Task.Run(() =>
                {
                    if (skipOcr)
                    {
                        return AiDocumentTextExtractor.Extract(curPdfPath, curPassword, ocrPageProvider: null);
                    }
                    var probe = AiDocumentTextExtractor.Extract(curPdfPath, curPassword, ocrPageProvider: _ => null);
                    var needOcr = probe.EmptyPages.ToList();
                    var ocrMap = new Dictionary<int, string>();
                    if (needOcr.Count > 0)
                    {
                        try
                        {
                            var rs = WindowsOcrService.Recognize(curPdfPath, needOcr,
                                new OcrOptions(Dpi: 180), curPassword);
                            foreach (var r in rs) ocrMap[r.PageIndex] = r.Text ?? "";
                        }
                        catch { }
                    }
                    return AiDocumentTextExtractor.Extract(curPdfPath, curPassword,
                        ocrPageProvider: idx => ocrMap.TryGetValue(idx, out var t) ? t : null);
                }, ct);
                if (ct.IsCancellationRequested || docState.PdfPath != curPdfPath) return;
                docState.DocText = extracted;
                docState.TextSourcePath = curPdfPath;
                if (CanDirectUploadPdf())
                {
                    UpdateDocBarUi();
                }
                else if (extracted.SkippedOcr && pref == AiPreference.Api && sendImagesCk.IsChecked == true)
                {
                    docInfoText.Text = $"已秒读 {extracted.CharacterCount} 字 · {extracted.PageCount} 页 · {extracted.EmptyPages.Count} 页扫描件将直传 API 看图（免 OCR）";
                }
                else
                {
                    var ocrNote = extracted.UsedOcr ? $" · 其中 {extracted.OcrPages.Count} 页自动 OCR" : "";
                    var emptyNote = extracted.EmptyPages.Count > 0 ? $" · {extracted.EmptyPages.Count} 页无文字" : "";
                    docInfoText.Text = $"已提取 {extracted.CharacterCount} 字 · {extracted.PageCount} 页{ocrNote}{emptyNote}";
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                docInfoText.Text = "提取文本失败：" + ex.Message;
            }
        }

        engineCombo.SelectionChanged += (_, _) =>
        {
            UpdateDocBarUi();
            if (engineCombo.SelectedIndex == 0)
            {
                if (docState.DocText is null || docState.DocText.SkippedOcr)
                    _ = ExtractDocTextAsync(force: true, forceOcr: true);
            }
            else if (!CanDirectUploadPdf() && docState.DocText is null)
            {
                _ = ExtractDocTextAsync(force: false);
            }
        };
        uploadPdfCk.Checked += (_, _) => { store.UploadRawPdfToApi = true; UpdateDocBarUi(); };
        uploadPdfCk.Unchecked += (_, _) =>
        {
            store.UploadRawPdfToApi = false;
            UpdateDocBarUi();
            if (docState.DocText is null) _ = ExtractDocTextAsync(force: false);
        };
        sendImagesCk.Checked += (_, _) => _ = ExtractDocTextAsync(force: true, forceOcr: false);
        sendImagesCk.Unchecked += (_, _) => { if (docState.DocText is { SkippedOcr: true }) _ = ExtractDocTextAsync(force: true, forceOcr: true); };

        AiPdfAttachment? TryBuildPdfAttachment()
        {
            if (!CanDirectUploadPdf()) return null;
            try
            {
                var bytes = File.ReadAllBytes(docState.PdfPath);
                if (bytes.Length == 0 || bytes.Length > AiPdfAttachment.MaxDirectUploadBytes) return null;
                return new AiPdfAttachment(Path.GetFileName(docState.PdfPath), bytes);
            }
            catch { return null; }
        }

        bool EnsureEngineReady(out AiPreference pref, out Guid? providerId)
        {
            pref = engineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            providerId = SelectedProviderId(apiCombo, store);
            if (pref == AiPreference.Local && registry.SelectedModel is null)
            {
                // 如果用户已配置好在线 API 但仍停在「本地模型」，自动切换为在线 API
                if (store.DefaultProvider is { } def && store.IsReady(def))
                {
                    store.EnginePreference = "api";
                    suppressComboEvents = true;
                    try { engineCombo.SelectedIndex = 1; } finally { suppressComboEvents = false; }
                    RefreshEngineUi();
                    pref = AiPreference.Api;
                    providerId = SelectedProviderId(apiCombo, store);
                }
                else
                {
                    MessageBox.Show(win, "尚未安装本地模型，也没有配置在线 API。请先在「AI 设置」中配置在线 API 或下载本地模型。", "AI 助手", MessageBoxButton.OK, MessageBoxImage.Information);
                    return false;
                }
            }
            if (pref == AiPreference.Api && !EnsureApiReady(win, providerId)) return false;
            return true;
        }

        // AI 问答
        var qBox = DialogHelpers.MakeTextBox("");
        var qaOut = new TextBox { Height = 300, IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 6, 0, 0) };
        var citePanel = new StackPanel { Margin = new Thickness(0, 4, 0, 0) };
        var qaStatus = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 0) };
        CancellationTokenSource? qaCts = null;
        CancellationTokenSource? sumCts = null;
        Button? askBtn = null;
        askBtn = DialogHelpers.MakePrimaryButton("发送", async (_, _) =>
        {
            var q = qBox.Text.Trim();
            if (q.Length == 0) return;
            if (!EnsureEngineReady(out var pref, out var providerId)) return;
            var pdfAttachment = pref == AiPreference.Api ? TryBuildPdfAttachment() : null;
            if (askBtn is not null) askBtn.IsEnabled = false;
            qaStatus.Text = pdfAttachment is not null
                ? "正在上传 PDF 原件给在线 API 分析…"
                : (pref == AiPreference.Local ? "正在加载本地模型并生成回答…" : "正在发送文档给在线 API 生成回答…");
            try
            {
                var errors = new List<string>();
                qaCts?.Cancel();
                qaCts?.Dispose();
                qaCts = new CancellationTokenSource();
                var curCt = qaCts.Token;
                var historySnapshot = chatHistory.TakeLast(12).ToList();
                AiAnswerResult? ans = null;

                // 1) 在线 API 优先直接上传 PDF 原件
                if (pdfAttachment is not null)
                {
                    var fileUnsupported = false;
                    var directRes = await AiDocumentSummarizer.AnswerDocumentAsync(
                        q, docState.DocText?.FullText ?? "", docState.Title, AiPreference.Api, providerId,
                        onError: msg => errors.Add(msg), ct: curCt,
                        totalPageCount: docPageCount, pdfAttachment: pdfAttachment,
                        history: historySnapshot,
                        onFileUploadUnsupported: () => fileUnsupported = true);
                    if (fileUnsupported && !curCt.IsCancellationRequested)
                    {
                        if (providerId.HasValue) pdfUploadUnsupportedProviders.Add(providerId.Value);
                        UpdateDocBarUi();
                        qaStatus.Text = "该 API 不支持直接上传 PDF 原件，正在提取文档内容发送给该 API…";
                    }
                    else
                    {
                        ans = directRes;
                    }
                }

                // 2) 本地模型路径，或不支持 PDF 原件直传时的在线 API 完整文本/视觉图片路径
                if (ans is null && !curCt.IsCancellationRequested)
                {
                    await ExtractDocTextAsync(force: false);
                    if (docState.DocText is null)
                    {
                        qaStatus.Text = "文档文字尚未提取成功，请重试。";
                        return;
                    }
                    var useVision = pref == AiPreference.Api && sendImagesCk.IsChecked == true && docState.DocText.EmptyPages.Count > 0;
                    List<(int PageIndex, byte[] Jpeg)> scanImgs = [];
                    if (useVision)
                    {
                        qaStatus.Text = "正在渲染扫描页直传 API 看图…";
                        var pPath = docState.PdfPath;
                        var pw = docState.Password;
                        var emptyPages = docState.DocText.EmptyPages.Take(8).ToList();
                        scanImgs = await Task.Run(() =>
                        {
                            var list = new List<(int, byte[])>();
                            foreach (var idx in emptyPages)
                            {
                                var jpeg = AiDocumentTextExtractor.RenderPageJpeg(pPath, idx, pw);
                                if (jpeg is not null) list.Add((idx, jpeg));
                            }
                            return list;
                        }, curCt);
                    }
                    var visionUnsupported = false;
                    var res = await AiDocumentSummarizer.AnswerDocumentAsync(
                        q, docState.DocText.FullText, docState.Title, pref, providerId,
                        onError: msg => errors.Add(msg), ct: curCt,
                        totalPageCount: docState.DocText.PageCount, scanImages: scanImgs,
                        onVisionUnsupported: () => visionUnsupported = true,
                        history: historySnapshot);
                    if (visionUnsupported && !curCt.IsCancellationRequested)
                    {
                        qaStatus.Text = "API 不支持看图，正在自动本地 OCR 并重试发送给该 API…";
                        await ExtractDocTextAsync(force: true, forceOcr: true);
                        res = await AiDocumentSummarizer.AnswerDocumentAsync(
                            q, docState.DocText.FullText, docState.Title, pref, providerId,
                            onError: msg => errors.Add(msg), ct: curCt,
                            totalPageCount: docState.DocText.PageCount, history: historySnapshot);
                    }
                    ans = res;
                }

                if (curCt.IsCancellationRequested || ans is null) return;
                var sb = new StringBuilder();
                sb.AppendLine($"问：{q}");
                var engineLabel = AiEngineRouter.EngineDisplayName(AiDocumentSummarizer.ToEngineKindWin(ans.Engine));
                if (ans.IsError)
                {
                    sb.AppendLine($"[{engineLabel} · 调用失败]");
                    sb.AppendLine(ans.Answer);
                }
                else
                {
                    sb.AppendLine($"[{engineLabel}]");
                    sb.AppendLine(ans.Answer);
                    chatHistory.Add(new AiChatMessage("user", q));
                    chatHistory.Add(new AiChatMessage("assistant", ans.Answer));
                    qBox.Text = "";
                }
                if (qaOut.Text.Length > 0) qaOut.AppendText("\n\n" + new string('─', 40) + "\n\n");
                qaOut.AppendText(sb.ToString());
                qaOut.ScrollToEnd();

                citePanel.Children.Clear();
                if (!ans.IsError && ans.Citations.Count > 0)
                {
                    citePanel.Children.Add(new TextBlock
                    {
                        Text = "出处引用（点击跳转）：",
                        Foreground = Brushes.DimGray,
                        FontSize = 12,
                        Margin = new Thickness(0, 0, 0, 2),
                    });
                    var maxPages = docState.DocText?.PageCount ?? docPageCount;
                    foreach (var c in ans.Citations)
                    {
                        var pageIdx = Math.Clamp(c.PageIndex, 0, Math.Max(0, maxPages - 1));
                        var btn = new Button
                        {
                            Content = $"[第 {pageIdx + 1} 页] {c.Snippet}",
                            HorizontalContentAlignment = HorizontalAlignment.Left,
                            Background = Brushes.Transparent,
                            BorderThickness = new Thickness(0),
                            Padding = new Thickness(0, 2, 0, 2),
                            Cursor = System.Windows.Input.Cursors.Hand,
                            FontSize = 12,
                        };
                        btn.Click += (_, _) => jumpToPage?.Invoke(pageIdx);
                        citePanel.Children.Add(btn);
                    }
                }
            }
            catch (OperationCanceledException) { }
            finally
            {
                if (askBtn is not null) askBtn.IsEnabled = true;
                qaStatus.Text = "";
            }
        });
        qBox.KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Enter) { e.Handled = true; askBtn?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); }
        };
        // 长文档总结
        var summaryOut = new TextBox { Height = 430, IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 6, 0, 0) };
        var summaryStatus = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 0) };
        var clearQaBtn = DialogHelpers.MakeSecondaryButton("清空对话", (_, _) =>
        {
            chatHistory.Clear();
            qaOut.Clear();
            citePanel.Children.Clear();
        });
        clearQaBtn.Margin = new Thickness(8, 0, 0, 0);
        var stopBtn = DialogHelpers.MakeSecondaryButton("停止", (_, _) =>
        {
            qaCts?.Cancel();
            sumCts?.Cancel();
            AiLocalLlmService.Shared.ReleaseMemory();
            qaStatus.Text = "已停止";
            summaryStatus.Text = "已停止";
        });
        stopBtn.Margin = new Thickness(8, 0, 0, 0);
        var askRow = new StackPanel { Orientation = Orientation.Horizontal };
        askRow.Children.Add(askBtn);
        askRow.Children.Add(clearQaBtn);
        askRow.Children.Add(stopBtn);
        qaPanel.Children.Add(DialogHelpers.MakeLabeledRow("提示词/问题", qBox, 80));
        qaPanel.Children.Add(askRow);
        qaPanel.Children.Add(qaStatus);
        qaPanel.Children.Add(qaOut);
        qaPanel.Children.Add(citePanel);

        var lastSummary = new AiSummaryResult("", [], AiEngineKind.ExternalApi);
        Button? sumBtn = null;
        sumBtn = DialogHelpers.MakePrimaryButton("生成总结", async (_, _) =>
        {
            if (!EnsureEngineReady(out var pref, out var providerId)) return;
            var pdfAttachment = pref == AiPreference.Api ? TryBuildPdfAttachment() : null;
            if (sumBtn is not null) sumBtn.IsEnabled = false;
            var errors = new List<string>();
            sumCts?.Cancel();
            sumCts?.Dispose();
            sumCts = new CancellationTokenSource();
            var curCt = sumCts.Token;
            summaryStatus.Text = pdfAttachment is not null ? "正在上传 PDF 原件给在线 API 生成总结…" : "正在准备文档…";
            try
            {
                AiSummaryResult? s = null;

                // 1) 在线 API 优先直接上传 PDF 原件总结
                if (pdfAttachment is not null)
                {
                    var fileUnsupported = false;
                    var directSum = await AiDocumentSummarizer.SummarizeDocumentAsync(
                        docState.DocText?.FullText ?? "", docState.Title, docPageCount, AiPreference.Api, providerId,
                        onError: msg => errors.Add(msg),
                        onProgress: msg => win.Dispatcher.BeginInvoke(() => summaryStatus.Text = msg),
                        ct: curCt,
                        pdfAttachment: pdfAttachment,
                        onFileUploadUnsupported: () => fileUnsupported = true);
                    if (fileUnsupported && !curCt.IsCancellationRequested)
                    {
                        if (providerId.HasValue) pdfUploadUnsupportedProviders.Add(providerId.Value);
                        UpdateDocBarUi();
                        summaryStatus.Text = "该 API 不支持直接上传 PDF 原件，正在提取文档内容发送给该 API…";
                    }
                    else
                    {
                        s = directSum;
                    }
                }

                // 2) 本地模型路径，或不支持 PDF 原件直传时的在线 API 完整文本/视觉图片路径
                if (s is null && !curCt.IsCancellationRequested)
                {
                    await ExtractDocTextAsync(force: false);
                    if (docState.DocText is null)
                    {
                        summaryStatus.Text = "文档文字尚未提取成功，请重试。";
                        return;
                    }
                    var useVision = pref == AiPreference.Api && sendImagesCk.IsChecked == true && docState.DocText.EmptyPages.Count > 0;
                    List<(int PageIndex, byte[] Jpeg)> scanImgs = [];
                    if (useVision)
                    {
                        summaryStatus.Text = "正在渲染扫描页直传 API 看图…";
                        var pPath = docState.PdfPath;
                        var pw = docState.Password;
                        var emptyPages = docState.DocText.EmptyPages.ToList();
                        scanImgs = await Task.Run(() =>
                        {
                            var list = new List<(int, byte[])>();
                            foreach (var idx in emptyPages)
                            {
                                var jpeg = AiDocumentTextExtractor.RenderPageJpeg(pPath, idx, pw);
                                if (jpeg is not null) list.Add((idx, jpeg));
                            }
                            return list;
                        }, curCt);
                    }
                    var visionUnsupported = false;
                    var res = await AiDocumentSummarizer.SummarizeDocumentAsync(
                        docState.DocText.FullText, docState.Title, docState.DocText.PageCount, pref, providerId,
                        onError: msg => { errors.Add(msg); },
                        onProgress: msg => win.Dispatcher.BeginInvoke(() => summaryStatus.Text = msg),
                        ct: curCt,
                        scanImages: scanImgs,
                        onVisionUnsupported: () => visionUnsupported = true);
                    if (visionUnsupported && !curCt.IsCancellationRequested)
                    {
                        summaryStatus.Text = "API 不支持看图，正在自动本地 OCR 并重试发送给该 API…";
                        await ExtractDocTextAsync(force: true, forceOcr: true);
                        res = await AiDocumentSummarizer.SummarizeDocumentAsync(
                            docState.DocText.FullText, docState.Title, docState.DocText.PageCount, pref, providerId,
                            onError: msg => { errors.Add(msg); },
                            onProgress: msg => win.Dispatcher.BeginInvoke(() => summaryStatus.Text = msg),
                            ct: curCt);
                    }
                    s = res;
                }

                if (curCt.IsCancellationRequested || s is null) return;
                lastSummary = s;
                if (!string.IsNullOrWhiteSpace(s.ErrorMessage))
                {
                    summaryOut.Text = $"生成总结失败：{s.ErrorMessage}\n\n请点击上方「AI 设置」检查 API 地址、模型与 Key 配置。";
                }
                else
                {
                    var sb = new StringBuilder();
                    sb.AppendLine(s.SummaryMarkdown);
                    var err = string.Join("；", errors.Distinct());
                    if (err.Length > 0) sb.AppendLine("\n提示：" + err);
                    summaryOut.Text = sb.ToString();
                }
            }
            catch (OperationCanceledException) { }
            finally
            {
                if (sumBtn is not null) sumBtn.IsEnabled = true;
                summaryStatus.Text = "";
            }
        });
        var exportBtn = DialogHelpers.MakeSecondaryButton("导出 Markdown…", (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(lastSummary.SummaryMarkdown)) { MessageBox.Show(win, "请先生成总结。", "提示"); return; }
            var dlg = new SaveFileDialog { Filter = "Markdown (*.md)|*.md", FileName = docState.Title + "-总结.md" };
            if (dlg.ShowDialog(win) != true) return;
            try
            {
                File.WriteAllText(dlg.FileName, lastSummary.SummaryMarkdown, Encoding.UTF8);
                MessageBox.Show(win, $"总结已导出：{dlg.FileName}", "已导出");
            }
            catch (Exception ex)
            {
                // 写入失败（只读目录、磁盘满、外接盘已拔出）必须如实报错，不能崩溃或假装成功。
                MessageBox.Show(win, "导出失败：" + ex.Message, "导出失败",
                    MessageBoxButton.OK, MessageBoxImage.Error);
            }
        });
        var sumButtons = new StackPanel { Orientation = Orientation.Horizontal };
        sumButtons.Children.Add(sumBtn);
        exportBtn.Margin = new Thickness(8, 0, 0, 0);
        sumButtons.Children.Add(exportBtn);
        summaryPanel.Children.Add(sumButtons);
        summaryPanel.Children.Add(summaryStatus);
        summaryPanel.Children.Add(summaryOut);

        // 智能目录
        var tocOut = new TextBox { Height = 430, IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 6, 0, 0) };
        List<BookmarkItem>? pendingToc = null;
        Button? writeTocBtn = null;
        writeTocBtn = DialogHelpers.MakeSecondaryButton("写入书签…", (_, _) =>
        {
            if (pendingToc is null) return;
            // 写入书签会真实改写文档（MainWindow 的 StageInPlaceEdit 会 CommitEditSnapshot），
            // 因此必须先让用户确认，不能点一下「识别目录」就直接改文档。
            if (MessageBox.Show(win, $"将把 {pendingToc.Count} 项目录写入 PDF 书签（可通过撤销恢复）。继续？",
                "写入书签", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            onWriteBookmarks?.Invoke(pendingToc);
            tocOut.Text = $"已写入 {pendingToc.Count} 项书签（可在主窗口撤销）。\n\n" + PdfBookmarkService.ExportToText(pendingToc, false);
            pendingToc = null;
            if (writeTocBtn is not null) writeTocBtn.IsEnabled = false;
        });
        writeTocBtn.IsEnabled = false;
        writeTocBtn.Margin = new Thickness(8, 0, 0, 0);
        var tocBtn = DialogHelpers.MakePrimaryButton("识别目录", (_, _) =>
        {
            try
            {
                var bms = PdfBookmarkService.GenerateFromHeadings(docState.PdfPath, docState.Password);
                if (bms.Count == 0)
                {
                    pendingToc = null;
                    if (writeTocBtn is not null) writeTocBtn.IsEnabled = false;
                    tocOut.Text = "未检测到明显标题层级，请检查文档或先执行 OCR。";
                    return;
                }
                // 只预览，不改文档；写入交给独立的「写入书签…」按钮并需确认。
                pendingToc = bms;
                if (writeTocBtn is not null) writeTocBtn.IsEnabled = true;
                tocOut.Text = $"已识别 {bms.Count} 项目录（预览，尚未写入文档）：\n" + PdfBookmarkService.ExportToText(bms, false);
            }
            catch (Exception ex)
            {
                pendingToc = null;
                if (writeTocBtn is not null) writeTocBtn.IsEnabled = false;
                tocOut.Text = "识别目录失败：" + ex.Message;
            }
        });
        var tocBtns = new StackPanel { Orientation = Orientation.Horizontal };
        tocBtns.Children.Add(tocBtn);
        if (writeTocBtn is not null) tocBtns.Children.Add(writeTocBtn);
        tocPanel.Children.Add(tocBtns);
        tocPanel.Children.Add(tocOut);

        // 布局
        var body = new StackPanel();
        var topRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 2) };
        topRow.Children.Add(new TextBlock { Text = "引擎", VerticalAlignment = VerticalAlignment.Center, Width = 44 });
        topRow.Children.Add(engineCombo);
        topRow.Children.Add(modelCombo);
        topRow.Children.Add(apiCombo);
        topRow.Children.Add(downloadLocalBtn);
        topRow.Children.Add(apiSettingsBtn);
        topRow.Children.Add(aiSettingsBtn);
        body.Children.Add(topRow);
        var docRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 2) };
        docRow.Children.Add(uploadPdfCk);
        docRow.Children.Add(reExtractBtn);
        docRow.Children.Add(sendImagesCk);
        docRow.Children.Add(docInfoText);
        docInfoText.Margin = new Thickness(10, 4, 0, 0);
        body.Children.Add(docRow);
        body.Children.Add(tabs);

        var closeBtn = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "AI 助手",
            "在线 API 模式优先直接上传 PDF 原件（无需本地 OCR），本地模型模式完全离线运行。",
            body, [closeBtn], scrollableBody: false);
        win.Closed += (_, _) =>
        {
            try { service.ReleaseMemory(); } catch { }
        };

        RefreshEngineUi();
        // 首次引导
        var hasEngine = registry.SelectedModel is not null || (store.DefaultProvider is not null && store.IsReady(store.DefaultProvider));
        if (!store.OnboardingDone && !hasEngine)
        {
            win.Loaded += (_, _) =>
            {
                ShowOnboardingOrSettings(win, 0, onboardingOnly: true);
                SyncEngineAfterSettings();
            };
        }
        else
        {
            if (!store.OnboardingDone && hasEngine) store.OnboardingDone = true;
        }
        win.Loaded += (_, _) =>
        {
            if (!CanDirectUploadPdf())
                _ = ExtractDocTextAsync(force: false);
        };
        win.Activated += (_, _) => SyncEngineAfterSettings();
        win.ShowDialog();
    }

    private static Guid? SelectedProviderId(ComboBox apiCombo, AiProviderStore store)
    {
        var provs = store.Providers;
        if (apiCombo.SelectedIndex >= 0 && apiCombo.SelectedIndex < provs.Count)
            return provs[apiCombo.SelectedIndex].Id;
        return store.DefaultProvider?.Id;
    }

    /// <summary>首次启用某在线 API 服务商前弹窗确认（按 provider.Id 隔离，与 macOS 一致）。</summary>
    private static bool EnsureApiReady(Window owner, Guid? providerId = null)
    {
        var store = AiProviderStore.Shared;
        var provider = providerId.HasValue ? store.FindProvider(providerId.Value) : store.DefaultProvider;
        if (provider is null)
        {
            MessageBox.Show(owner, "还没有 API 配置，请先点击「配置在线 API…」或「AI 设置」添加配置并填写 API Key。", "在线 API", MessageBoxButton.OK, MessageBoxImage.Information);
            return false;
        }
        if (!store.IsReady(provider))
        {
            MessageBox.Show(owner, "在线 API 配置未就绪（请检查 Base URL、模型和 API Key）。", "在线 API", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
        if (!store.IsUploadConfirmed(provider.Id))
        {
            var r = MessageBox.Show(owner,
                $"即将使用外部 API 服务商「{provider.Name}」（{provider.BaseUrl}）。\n\n开启后，AI 问答与长文档总结会优先直接将当前 PDF 原件发送到该外部服务由模型阅读（无需本地 OCR）；若该服务商不支持直接传 PDF 文件，则自动改为发送文档提取出的文字或扫描页图片。\n\nAPI Key 保存在本机加密存储中（主密钥由 Windows DPAPI 绑定当前登录用户），不会写入明文或仓库。如不同意上传，请取消或改用本地模型。\n\n是否同意并启用该服务商？",
                "确认启用在线 API", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (r != MessageBoxResult.Yes) return false;
            store.ConfirmUpload(provider.Id);
        }
        return true;
    }

    /// <summary>首次使用引导：方案一安装本地模型（推荐）/ 方案二使用在线 API / 方案三暂不设置。</summary>
    /// <param name="dialogOwner">引导框的父窗口（应为 AI 助手对话框本身）。
    /// 此前形参名与调用顺序相反，导致 Owner 传成主窗口：AI 助手是模态窗，
    /// 引导框与它没有父子关系，会被压在下面，用户以为「点了没反应」。</param>
    private static void ShowOnboardingOrSettings(Window dialogOwner, int initialTab, bool onboardingOnly = false)
    {
        var store = AiProviderStore.Shared;
        var registry = AiLocalModelRegistry.Shared;
        var model = AiLlmCatalog.Recommended;

        var win = DialogHelpers.CreateDialog(dialogOwner, "首次使用 AI 助手", 680, 560, resizable: true);
        var status = new TextBlock { Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 0) };
        Button? dlBtn = null;
        dlBtn = DialogHelpers.MakePrimaryButton("下载此模型", async (_, _) =>
        {
            if (dlBtn is not null) dlBtn.IsEnabled = false;
            status.Text = $"正在下载 {model.Name}…";
            try
            {
                var ok = await AiModelDownloadManager.Shared.DownloadAsync(model, t =>
                {
                    var pct = (int)Math.Round(t.Progress * 100);
                    // BeginInvoke 异步封送：Invoke 是同步等待，3GB 模型约 3.8 万次回调会与下载线程互相卡死。
                    win.Dispatcher.BeginInvoke(() => status.Text = t.State switch
                    {
                        "downloading" => $"下载中 {pct}%（{t.DownloadedBytes / 1048576} MB / {t.TotalBytes / 1048576} MB）",
                        "verifying" => "正在校验文件…",
                        "completed" => "已完成",
                        "cancelled" => "已取消",
                        "failed" => "失败：" + t.Error,
                        _ => t.State,
                    });
                });
                if (ok)
                {
                    registry.ScanDisk();
                    store.OnboardingDone = true;
                    store.EnginePreference = "local";
                    MessageBox.Show(win, $"本地模型 {model.Name} 已安装并设为默认引擎。", "安装完成", MessageBoxButton.OK, MessageBoxImage.Information);
                    win.Close();
                }
            }
            catch (Exception ex)
            {
                // async void 事件处理器必须自己 catch，否则未处理异常会直接杀掉整个应用。
                MessageBox.Show(win, "下载出错：" + ex.Message, "下载失败",
                    MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                if (dlBtn is not null) dlBtn.IsEnabled = true;
            }
        });

        var body = new StackPanel();
        body.Children.Add(new TextBlock
        {
            Text = "第一次使用 AI 助手：让总结和问答由大模型真正理解文档内容来生成。本地模型可选安装；不想安装也可以改用在线 API。",
            TextWrapping = TextWrapping.Wrap, Foreground = Brushes.DimGray, Margin = new Thickness(0, 0, 0, 10)
        });
        var localBox = new Border { BorderBrush = new SolidColorBrush(Color.FromRgb(205, 211, 220)), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(12), Margin = new Thickness(0, 0, 0, 10), Background = Brushes.White };
        var localPanel = new StackPanel();
        localPanel.Children.Add(new TextBlock { Text = "方案一：安装本地模型（推荐）  全程离线 · 免费 · 不上传文档", FontWeight = FontWeights.SemiBold });
        localPanel.Children.Add(new TextBlock { Text = $"{model.Name} · {model.TotalBytes / 1048576} MB · {model.License} · {model.Summary}", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) });
        localPanel.Children.Add(dlBtn);
        localBox.Child = localPanel;
        body.Children.Add(localBox);
        body.Children.Add(status);

        var apiBox = new Border { BorderBrush = new SolidColorBrush(Color.FromRgb(205, 211, 220)), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(12), Margin = new Thickness(0, 8, 0, 10), Background = Brushes.White };
        var apiPanel = new StackPanel();
        apiPanel.Children.Add(new TextBlock { Text = "方案二：使用在线 API", FontWeight = FontWeights.SemiBold });
        apiPanel.Children.Add(new TextBlock { Text = "支持 OpenAI / DeepSeek / 通义千问 / 硅基流动 / 智谱 / Kimi / OpenRouter / MiniMax / 本地 Ollama 等 OpenAI 兼容接口；需要配置 API Key，会把文档文本发送到所选服务。", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) });
        var apiBtn = DialogHelpers.MakeSecondaryButton("去配置 API…", (_, _) =>
        {
            store.OnboardingDone = true;
            win.Close();
            ShowAiSettingsDialog(dialogOwner, initialTab: 1);
        });
        apiPanel.Children.Add(apiBtn);
        apiBox.Child = apiPanel;
        body.Children.Add(apiBox);

        var skipBox = new Border { BorderBrush = new SolidColorBrush(Color.FromRgb(205, 211, 220)), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(12), Background = Brushes.White };
        var skipPanel = new StackPanel();
        skipPanel.Children.Add(new TextBlock { Text = "方案三：暂不设置", FontWeight = FontWeights.SemiBold });
        skipPanel.Children.Add(new TextBlock { Text = "之后可随时在 AI 助手的「AI 设置」中安装本地模型或配置在线 API。", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) });
        var skipBtn = DialogHelpers.MakeSecondaryButton("暂不设置，稍后在 AI 设置中选择", (_, _) =>
        {
            store.OnboardingDone = true;
            win.Close();
        });
        skipPanel.Children.Add(skipBtn);
        skipBox.Child = skipPanel;
        body.Children.Add(skipBox);

        var closeBtn = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => { store.OnboardingDone = true; win.Close(); });
        win.Content = DialogHelpers.CreatePinnedDialogLayout("首次使用 AI 助手", null, body, [closeBtn]);
        win.ShowDialog();
        if (!onboardingOnly) { /* 仅引导 */ }
    }

    /// <summary>AI 设置：本地模型目录/已安装、在线 API 多配置+预设、推理参数、内存管理。</summary>
    public static void ShowAiSettingsDialog(Window owner, int initialTab = 0)
    {
        var win = DialogHelpers.CreateDialog(owner, "AI 设置", 820, 720, resizable: true);
        var store = AiProviderStore.Shared;
        var registry = AiLocalModelRegistry.Shared;
        var service = AiLocalLlmService.Shared;

        var tabs = new TabControl { Margin = new Thickness(0, 6, 0, 0) };

        // Tab 1 本地模型
        var localPanel = new StackPanel { Margin = new Thickness(10) };
        var installedList = new ListBox { Height = 110 };
        var statusText = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 4), TextWrapping = TextWrapping.Wrap };
        void RefreshLocalList()
        {
            installedList.Items.Clear();
            foreach (var m in registry.Models.Where(m => m.Exists()))
                installedList.Items.Add($"{m.Name} · {m.Quantization} · {m.SizeBytes / 1048576} MB · 上下文 {m.ContextLength}  |  {m.Path}");
            statusText.Text = $"运行状态：{service.StateDescription}" + (service.IsRunning && service.LastBackend.Length > 0 ? $"（{service.LastBackend}）" : "");
        }
        RefreshLocalList();
        localPanel.Children.Add(new TextBlock { Text = "已安装的本地模型（独立于应用存放，升级/删除 App 不会丢失）", FontWeight = FontWeights.SemiBold });
        localPanel.Children.Add(installedList);
        localPanel.Children.Add(statusText);
        var localBtns = new StackPanel { Orientation = Orientation.Horizontal };
        var useBtn = DialogHelpers.MakeSecondaryButton("使用选中模型", (_, _) =>
        {
            var models = registry.Models.Where(m => m.Exists()).ToList();
            if (installedList.SelectedIndex >= 0 && installedList.SelectedIndex < models.Count)
            {
                registry.SetSelected(models[installedList.SelectedIndex].Id);
                service.Restart();
                store.EnginePreference = "local";
                RefreshLocalList();
            }
        });
        var delBtn = DialogHelpers.MakeSecondaryButton("删除选中模型", (_, _) =>
        {
            var models = registry.Models.Where(m => m.Exists()).ToList();
            if (installedList.SelectedIndex >= 0 && installedList.SelectedIndex < models.Count)
            {
                if (MessageBox.Show(win, "将从磁盘删除模型文件，无法恢复。继续？", "删除模型", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
                {
                    registry.Delete(models[installedList.SelectedIndex]);
                    service.Restart();
                    RefreshLocalList();
                }
            }
        });
        var importBtn = DialogHelpers.MakeSecondaryButton("导入 GGUF 模型文件…", async (_, _) =>
        {
            var dlg = new OpenFileDialog { Filter = "GGUF 模型 (*.gguf)|*.gguf" };
            if (dlg.ShowDialog(win) != true) return;
            var file = dlg.FileName;
            statusText.Text = "正在导入模型文件（后台拷贝，请稍候）…";
            try
            {
                var m = await Task.Run(() => registry.Import(file));
                RefreshLocalList();
                MessageBox.Show(win, $"已导入 {m.Name}", "导入成功");
            }
            catch (Exception ex) { RefreshLocalList(); MessageBox.Show(win, ex.Message, "导入失败", MessageBoxButton.OK, MessageBoxImage.Error); }
        });
        var rescanBtn = DialogHelpers.MakeSecondaryButton("重新扫描", (_, _) => { registry.ScanDisk(); RefreshLocalList(); });
        localBtns.Children.Add(useBtn); localBtns.Children.Add(delBtn); localBtns.Children.Add(importBtn); localBtns.Children.Add(rescanBtn);
        localPanel.Children.Add(localBtns);

        localPanel.Children.Add(new TextBlock { Text = "下载模型（开源 GGUF）", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 12, 0, 4) });
        foreach (var model in AiLlmCatalog.Models)
        {
            var row = new Grid { Margin = new Thickness(0, 2, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var info = new StackPanel();
            info.Children.Add(new TextBlock { Text = model.Name + (model.Recommended ? "  [推荐]" : ""), FontWeight = FontWeights.SemiBold });
            info.Children.Add(new TextBlock { Text = $"{model.TotalBytes / 1048576} MB · {model.License} · {model.Summary}", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, FontSize = 12 });
            row.Children.Add(info);
            if (registry.IsInstalled(model))
            {
                var installed = new TextBlock { Text = "已安装", Foreground = new SolidColorBrush(Color.FromRgb(20, 130, 60)), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
                Grid.SetColumn(installed, 1); row.Children.Add(installed);
            }
            else
            {
                // R7-11：下载按钮 / 进度条 / 状态文字垂直堆叠在同一 StackPanel 中，避免在 Grid 同单元格重叠。
                var dlStack = new StackPanel { Orientation = Orientation.Vertical, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
                var bar = new ProgressBar { Minimum = 0, Maximum = 100, Height = 6, Width = 120, Margin = new Thickness(0, 4, 0, 0), Visibility = Visibility.Collapsed };
                var note = new TextBlock { Foreground = Brushes.DimGray, FontSize = 11, HorizontalAlignment = HorizontalAlignment.Right };
                Button? dl = null;
                dl = DialogHelpers.MakeSecondaryButton("下载", async (_, _) =>
                {
                    if (dl is not null) dl.IsEnabled = false;
                    bar.Visibility = Visibility.Visible;
                    try
                    {
                        var ok = await AiModelDownloadManager.Shared.DownloadAsync(model, t =>
                            win.Dispatcher.BeginInvoke(() =>
                            {
                                var pct = (int)Math.Round(t.Progress * 100);
                                bar.Value = pct;
                                note.Text = t.State switch
                                {
                                    "downloading" => $"下载中 {pct}%",
                                    "verifying" => "校验文件中…",
                                    "completed" => "已完成",
                                    "cancelled" => "已取消",
                                    _ => t.State,
                                };
                            }));
                        if (ok)
                        {
                            registry.ScanDisk();
                            RefreshLocalList();
                            MessageBox.Show(win, $"{model.Name} 下载完成并已登记。", "下载完成");
                        }
                        else if (AiModelDownloadManager.Shared.TaskFor(model.Id)?.Error is { Length: > 0 } err)
                            MessageBox.Show(win, err, "下载失败", MessageBoxButton.OK, MessageBoxImage.Error);
                    }
                    catch (Exception ex)
                    {
                        MessageBox.Show(win, "下载出错：" + ex.Message, "下载失败",
                            MessageBoxButton.OK, MessageBoxImage.Error);
                    }
                    finally
                    {
                        if (dl is not null) dl.IsEnabled = true;
                        bar.Visibility = Visibility.Collapsed;
                    }
                });
                if (dl is not null) dlStack.Children.Add(dl);
                dlStack.Children.Add(bar);
                dlStack.Children.Add(note);
                Grid.SetColumn(dlStack, 1); row.Children.Add(dlStack);
            }
            localPanel.Children.Add(row);
        }
        localPanel.Children.Add(new TextBlock { Text = "模型保存位置：" + AiPaths.LlmModels, Foreground = Brushes.DimGray, FontSize = 12, Margin = new Thickness(0, 6, 0, 0) });
        tabs.Items.Add(new TabItem { Header = "本地模型", Content = new ScrollViewer { Content = localPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });

        // Tab 2 在线 API
        var apiPanel = new StackPanel { Margin = new Thickness(10) };
        var providerList = new ListBox { Height = 130, DisplayMemberPath = null };
        var testResult = new TextBlock { Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) };
        void RefreshProviders()
        {
            providerList.Items.Clear();
            foreach (var p in store.Providers)
            {
                var def = store.DefaultProvider?.Id == p.Id ? " [默认]" : "";
                var keyNote = store.HasApiKey(p.Id) ? "有Key" : (p.IsKeyOptional() ? "本地服务·无需Key" : "未配置Key");
                providerList.Items.Add($"{p.Name}{def} · {p.ModelId} · {keyNote} · {p.BaseUrl}");
            }
        }
        RefreshProviders();
        apiPanel.Children.Add(new TextBlock { Text = "在线 API 配置（OpenAI 兼容，多配置）", FontWeight = FontWeights.SemiBold });
        apiPanel.Children.Add(providerList);
        apiPanel.Children.Add(testResult);
        var apiBtns = new StackPanel { Orientation = Orientation.Horizontal };
        var presetCombo = new ComboBox { Width = 200, Padding = new Thickness(6, 4, 6, 4) };
        var customPreset = new AiProviderPreset("自定义", "https://api.example.com/v1", "", [], "自定义 OpenAI 兼容接口");
        presetCombo.Items.Add("选择服务商预设…");
        foreach (var preset in AiProviderPresets.All) presetCombo.Items.Add(preset.Name);
        presetCombo.Items.Add("自定义…");
        presetCombo.SelectedIndex = 0;

        void AddOrEditProvider(AiProviderPreset? preset, Guid? editId = null)
        {
            var existing = editId.HasValue ? store.FindProvider(editId.Value) : null;
            var p = existing is null ? new AiApiProvider() : new AiApiProvider { Id = existing.Id, Name = existing.Name, BaseUrl = existing.BaseUrl, ModelId = existing.ModelId, Temperature = existing.Temperature, MaxTokens = existing.MaxTokens };
            if (existing is null && preset is not null)
            {
                p.Name = preset.Name;
                p.BaseUrl = preset.BaseUrl;
                p.ModelId = preset.DefaultModel;
            }
            var ew = DialogHelpers.CreateDialog(win, existing is null ? "添加 API 配置" : "编辑 API 配置", 580, 520, resizable: true);
            var nameBox = DialogHelpers.MakeTextBox(p.Name);
            var urlBox = DialogHelpers.MakeTextBox(p.BaseUrl);
            var modelBox = DialogHelpers.MakeTextBox(p.ModelId);
            var origEndpoint = existing?.Endpoint() ?? "";
            var keyBox = new PasswordBox { Padding = new Thickness(6, 4, 6, 4) };
            // R7-01：不再预填旧 Key 到密码框；留空代表保持原 Key（仅当服务地址未变时有效）。
            bool hasSavedKey = existing is not null && store.HasApiKey(existing.Id);
            bool IsEndpointChanged()
            {
                if (existing is null) return false;
                var cur = new AiApiProvider { BaseUrl = urlBox.Text.Trim() }.Endpoint();
                return !string.Equals(origEndpoint, cur, StringComparison.OrdinalIgnoreCase);
            }
            string ResolveKeyForPreview()
            {
                var typed = keyBox.Password.Trim();
                if (typed.Length > 0) return typed;
                if (hasSavedKey && !IsEndpointChanged()) return store.GetApiKey(existing!.Id);
                return "";
            }
            var noteText = new TextBlock { Text = preset?.Note ?? (hasSavedKey ? "已保存 API Key（留空保持不变；更换 Base URL 必须重新填写）。" : ""), Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap };
            var suggestionList = new ListBox { Height = 80 };
            var suggestions = preset?.SuggestedModels ?? [];
            foreach (var s in suggestions) suggestionList.Items.Add(s);
            suggestionList.SelectionChanged += (_, _) =>
            {
                if (suggestionList.SelectedItem is string sm) modelBox.Text = sm;
            };
            var fetchBtn = DialogHelpers.MakeSecondaryButton("获取模型列表", async (_, _) =>
            {
                if (IsEndpointChanged() && string.IsNullOrWhiteSpace(keyBox.Password))
                {
                    noteText.Text = "服务地址已变更，请先填写新地址对应的 API Key 再获取列表（旧 Key 不会发往新地址）。";
                    return;
                }
                var temp = new AiApiProvider { Name = nameBox.Text.Trim(), BaseUrl = urlBox.Text.Trim(), ModelId = modelBox.Text.Trim() };
                var list = await AiEngineRouter.ListModelsAsync(temp, ResolveKeyForPreview());
                suggestionList.Items.Clear();
                foreach (var s in list) suggestionList.Items.Add(s);
                if (list.Count == 0) noteText.Text = "未能获取模型列表（该服务端可能不支持 /models 接口），请手动填写 Model ID。";
            });
            var testBtn = DialogHelpers.MakeSecondaryButton("测试连接", async (_, _) =>
            {
                if (IsEndpointChanged() && string.IsNullOrWhiteSpace(keyBox.Password))
                {
                    MessageBox.Show(ew, "服务地址已变更，请先填写新地址对应的 API Key 再测试连接（旧 Key 不会发往新地址）。", "需要重新填写 Key", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                var temp = new AiApiProvider { Name = nameBox.Text.Trim(), BaseUrl = urlBox.Text.Trim(), ModelId = modelBox.Text.Trim() };
                try
                {
                    var reply = await AiEngineRouter.CallOpenAiCompatibleAsync(temp, ResolveKeyForPreview(), "你是连接测试助手。", "请只回复 OK。", 0, 64);
                    MessageBox.Show(ew, "连接成功：" + (reply.Length > 60 ? reply[..60] : reply), "连接成功");
                }
                catch (Exception ex) { MessageBox.Show(ew, "连接失败：" + ex.Message, "连接失败", MessageBoxButton.OK, MessageBoxImage.Error); }
            });
            var saveBtn = DialogHelpers.MakePrimaryButton("保存", (_, _) =>
            {
                p.Name = nameBox.Text.Trim();
                p.BaseUrl = urlBox.Text.Trim();
                p.ModelId = modelBox.Text.Trim();
                if (p.Name.Length == 0 || p.Endpoint().Length == 0 || p.ModelId.Length == 0) { MessageBox.Show(ew, "请填写 API 名称、有效 Base URL 和 Model ID。", "提示"); return; }
                var changed = IsEndpointChanged();
                var typedKey = keyBox.Password.Trim();
                if (typedKey.Length == 0 && !p.IsKeyOptional() && (!hasSavedKey || changed))
                {
                    MessageBox.Show(ew, changed ? "已更换服务地址，请重新填写该服务商的 API Key（旧 Key 将被清除）。" : "请填写 API Key。", "需要 API Key", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                store.UpsertProvider(p, typedKey);
                // 若本机尚未安装本地模型，保存可用在线 API 后自动将默认引擎切为「在线 API」
                if (registry.SelectedModel is null && store.IsReady(p))
                {
                    store.SetDefaultProvider(p.Id);
                    store.EnginePreference = "api";
                }
                providerList.SelectedIndex = store.Providers.ToList().FindIndex(x => x.Id == p.Id);
                RefreshProviders();
                ew.Close();
            });
            var cancelBtn = DialogHelpers.MakeSecondaryButton("取消", (_, _) => ew.Close());
            var eb = new StackPanel();
            eb.Children.Add(DialogHelpers.MakeLabeledRow("API 名称", nameBox, 90));
            eb.Children.Add(DialogHelpers.MakeLabeledRow("Base URL", urlBox, 90));
            eb.Children.Add(noteText);
            eb.Children.Add(DialogHelpers.MakeLabeledRow("模型", modelBox, 90));
            if (suggestions.Count > 0)
            {
                eb.Children.Add(new TextBlock { Text = "推荐模型（点击填充）", Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 2) });
                eb.Children.Add(suggestionList);
            }
            var rowBtns = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 4) };
            rowBtns.Children.Add(fetchBtn); rowBtns.Children.Add(testBtn);
            eb.Children.Add(rowBtns);
            eb.Children.Add(DialogHelpers.MakeLabeledRow("API Key", keyBox, 90));
            eb.Children.Add(new TextBlock { Text = "API Key 使用本机 AES-GCM 加密存储，主密钥由 Windows DPAPI 绑定当前登录用户，不写明文。本地 Ollama 等本机地址可留空。", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap });
            ew.Content = DialogHelpers.CreatePinnedDialogLayout(existing is null ? "添加 API 配置" : "编辑 API 配置", null, eb, [cancelBtn, saveBtn]);
            ew.ShowDialog();
        }

        var addBtn = DialogHelpers.MakeSecondaryButton("添加配置…", (_, _) =>
        {
            if (presetCombo.SelectedIndex == 0)
            {
                AddOrEditProvider(AiProviderPresets.All[0]);
            }
            else if (presetCombo.SelectedIndex == presetCombo.Items.Count - 1)
            {
                AddOrEditProvider(customPreset);
            }
            else
            {
                AddOrEditProvider(AiProviderPresets.All[presetCombo.SelectedIndex - 1]);
            }
        });
        var editBtn = DialogHelpers.MakeSecondaryButton("编辑选中", (_, _) =>
        {
            var provs = store.Providers;
            if (providerList.SelectedIndex >= 0 && providerList.SelectedIndex < provs.Count)
            {
                var p = provs[providerList.SelectedIndex];
                var matched = AiProviderPresets.All.FirstOrDefault(x => string.Equals(x.BaseUrl, p.BaseUrl, StringComparison.OrdinalIgnoreCase));
                AddOrEditProvider(matched, p.Id);
            }
        });
        var defBtn = DialogHelpers.MakeSecondaryButton("设为默认", (_, _) =>
        {
            var provs = store.Providers;
            if (providerList.SelectedIndex >= 0 && providerList.SelectedIndex < provs.Count)
            {
                store.SetDefaultProvider(provs[providerList.SelectedIndex].Id);
                // R7-11：设为默认 API 不再强改全局引擎偏好（尊重用户当前本地/API 选择）
                RefreshProviders();
            }
        });
        var testProvBtn = DialogHelpers.MakeSecondaryButton("测试连接", async (_, _) =>
        {
            var provs = store.Providers;
            if (providerList.SelectedIndex < 0 || providerList.SelectedIndex >= provs.Count) return;
            var p = provs[providerList.SelectedIndex];
            try
            {
                var reply = await AiEngineRouter.CallOpenAiCompatibleAsync(p, store.GetApiKey(p.Id), "你是连接测试助手。", "请只回复 OK。", 0, 64);
                testResult.Text = "连接成功：" + (reply.Length > 60 ? reply[..60] : reply);
                if (registry.SelectedModel is null)
                {
                    store.SetDefaultProvider(p.Id);
                    store.EnginePreference = "api";
                }
            }
            catch (Exception ex) { testResult.Text = "连接失败：" + ex.Message; }
        });
        var delProvBtn = DialogHelpers.MakeSecondaryButton("删除选中", (_, _) =>
        {
            var provs = store.Providers;
            if (providerList.SelectedIndex >= 0 && providerList.SelectedIndex < provs.Count)
            {
                store.DeleteProvider(provs[providerList.SelectedIndex].Id);
                RefreshProviders();
            }
        });
        apiBtns.Children.Add(presetCombo); apiBtns.Children.Add(addBtn); apiBtns.Children.Add(editBtn); apiBtns.Children.Add(defBtn); apiBtns.Children.Add(testProvBtn); apiBtns.Children.Add(delProvBtn);
        foreach (UIElement el in apiBtns.Children) if (el is FrameworkElement fe) fe.Margin = new Thickness(el == presetCombo ? 0 : 6, 6, 0, 4);
        apiPanel.Children.Add(apiBtns);
        apiPanel.Children.Add(new TextBlock
        {
            Text = "已内置主流服务商预设：" + string.Join(" / ", AiProviderPresets.All.Select(p => p.Name)) +
                   "\n首次使用在线 API 会弹出上传确认（把文档文本发送到外部服务）。",
            Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0)
        });
        tabs.Items.Add(new TabItem { Header = "在线 API", Content = new ScrollViewer { Content = apiPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });

        // Tab 3 推理参数与内存
        var paramPanel = new StackPanel { Margin = new Thickness(10) };
        var settings = service.CurrentSettings;
        var ctxBox = DialogHelpers.MakeTextBox(settings.ContextLength.ToString(), 100);
        var tempBox = DialogHelpers.MakeTextBox(settings.Temperature.ToString("0.00"), 100);
        var maxBox = DialogHelpers.MakeTextBox(settings.MaxTokens.ToString(), 100);
        var gpuBox = DialogHelpers.MakeTextBox(settings.GpuLayers.ToString(), 100);
        var idleBox = DialogHelpers.MakeTextBox(settings.IdleTimeoutSeconds.ToString("0"), 100);
        var saveParams = DialogHelpers.MakePrimaryButton("保存参数", (_, _) =>
        {
            var s = service.CurrentSettings;
            if (int.TryParse(ctxBox.Text, out var ctx)) s.ContextLength = Math.Clamp(ctx, 1024, 32768);
            if (double.TryParse(tempBox.Text, out var temp)) s.Temperature = Math.Clamp(temp, 0, 1);
            if (int.TryParse(maxBox.Text, out var max)) s.MaxTokens = Math.Clamp(max, 64, 8192);
            if (int.TryParse(gpuBox.Text, out var gpu)) s.GpuLayers = Math.Max(0, gpu);
            if (double.TryParse(idleBox.Text, out var idle)) s.IdleTimeoutSeconds = Math.Clamp(idle, 10, 600);
            service.CurrentSettings = s;
            service.Restart();
            MessageBox.Show(win, "推理参数已保存，重新加载模型后生效。", "已保存");
        });
        var releaseBtn = DialogHelpers.MakeSecondaryButton("立即释放内存", (_, _) => { service.ReleaseMemory(); RefreshLocalList(); });
        paramPanel.Children.Add(DialogHelpers.MakeLabeledRow("上下文长度", ctxBox));
        paramPanel.Children.Add(DialogHelpers.MakeLabeledRow("温度", tempBox));
        paramPanel.Children.Add(DialogHelpers.MakeLabeledRow("最大输出 tokens", maxBox));
        paramPanel.Children.Add(DialogHelpers.MakeLabeledRow("GPU 层数", gpuBox));
        paramPanel.Children.Add(DialogHelpers.MakeLabeledRow("空闲自动释放（秒）", idleBox));
        paramPanel.Children.Add(saveParams);
        paramPanel.Children.Add(releaseBtn);
        paramPanel.Children.Add(new TextBlock { Text = "建议上下文 4096~8192；修改上下文/GPU 层数后会自动重启推理进程并重新加载模型。空闲超时后进程退出释放内存。", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 0) });
        tabs.Items.Add(new TabItem { Header = "推理参数", Content = new ScrollViewer { Content = paramPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });

        if (initialTab >= 0 && initialTab < tabs.Items.Count) tabs.SelectedIndex = initialTab;
        var closeBtn = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout("AI 设置",
            "本地模型（离线）与在线 API（OpenAI 兼容）管理；模型存于 " + AiPaths.LlmModels,
            tabs, [closeBtn], scrollableBody: false);
        win.ShowDialog();
    }
}
