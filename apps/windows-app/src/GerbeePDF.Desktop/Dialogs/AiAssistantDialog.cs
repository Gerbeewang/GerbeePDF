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
            try
            {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GerbeePDF");
                Directory.CreateDirectory(dir);
                File.AppendAllText(Path.Combine(dir, "ai-error.log"), $"[{DateTime.Now:O}] {ex}{Environment.NewLine}");
            }
            catch { }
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
        docState.Title = PdfRenderService.GetDocumentSummary(pdfPath, password).Title
                         ?? Path.GetFileNameWithoutExtension(pdfPath);

        // 顶部：引擎切换 + 模型/API 选择
        var engineCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 150 };
        engineCombo.Items.Add("本地模型");
        engineCombo.Items.Add("在线 API");
        engineCombo.SelectedIndex = store.EnginePreference == "api" ? 1 : 0;

        var modelCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 260, Margin = new Thickness(8, 0, 0, 0) };
        var apiCombo = new ComboBox { Padding = new Thickness(8, 5, 8, 5), Width = 260, Margin = new Thickness(8, 0, 0, 0), Visibility = Visibility.Collapsed };
        var downloadLocalBtn = DialogHelpers.MakeSecondaryButton("下载本地模型…", (_, _) => ShowOnboardingOrSettings(win, 0));
        downloadLocalBtn.Margin = new Thickness(8, 0, 0, 0);
        var apiSettingsBtn = DialogHelpers.MakeSecondaryButton("配置在线 API…", (_, _) => ShowOnboardingOrSettings(win, 1));
        apiSettingsBtn.Margin = new Thickness(8, 0, 0, 0);
        var aiSettingsBtn = DialogHelpers.MakeSecondaryButton("AI 设置", (_, _) => ShowAiSettingsDialog(win));

        // RefreshEngineUi 的程序化赋值（Items.Clear + SelectedIndex）会触发 SelectionChanged，
        // 若不屏蔽则每次窗口激活都误调用 service.Restart() 杀掉已加载的模型（数 GB 需重新加载）。
        bool suppressComboEvents = false;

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
            var def = store.DefaultProvider;
            if (provs.Count > 0)
            {
                var idx = def is null ? 0 : provs.ToList().FindIndex(p => p.Id == def.Id);
                apiCombo.SelectedIndex = Math.Max(0, idx);
            }
            }
            finally { suppressComboEvents = false; }
        }
        engineCombo.SelectionChanged += (_, _) => { RefreshEngineUi(); };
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
                store.SetDefaultProvider(provs[apiCombo.SelectedIndex].Id);
        };

        // 功能页签
        var tabs = new TabControl { Margin = new Thickness(0, 8, 0, 0) };
        var qaPanel = new StackPanel();
        var summaryPanel = new StackPanel();
        var tocPanel = new StackPanel();
        tabs.Items.Add(new TabItem { Header = "AI 问答", Content = new ScrollViewer { Content = qaPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });
        tabs.Items.Add(new TabItem { Header = "长文档总结", Content = new ScrollViewer { Content = summaryPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });
        tabs.Items.Add(new TabItem { Header = "智能目录", Content = new ScrollViewer { Content = tocPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });

        // 文档文字状态条
        var docInfoText = new TextBlock { Text = "正在提取文档文字…", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) };
        var reExtractBtn = DialogHelpers.MakeSecondaryButton("重新提取文档文字", (_, _) => ExtractDocText(force: true));

        void ExtractDocText(bool force)
        {
            if (!force && docState.DocText is not null && docState.TextSourcePath == docState.PdfPath) return;
            docInfoText.Text = "正在提取文档文字（扫描页会自动 OCR）…";
            try
            {
                var extracted = AiDocumentTextExtractor.Extract(docState.PdfPath, docState.Password,
                    ocrPageProvider: (idx) =>
                    {
                        try
                        {
                            var results = WindowsOcrService.Recognize(docState.PdfPath, [idx], new OcrOptions(Dpi: 180), docState.Password);
                            return results.FirstOrDefault()?.Text ?? "";
                        }
                        catch { return null; }
                    });
                docState.DocText = extracted;
                docState.TextSourcePath = docState.PdfPath;
                var ocrNote = extracted.UsedOcr ? $" · 其中 {extracted.OcrPages.Count} 页自动 OCR" : "";
                var emptyNote = extracted.EmptyPages.Count > 0 ? $" · {extracted.EmptyPages.Count} 页无文字" : "";
                docInfoText.Text = $"已提取 {extracted.CharacterCount} 字 · {extracted.PageCount} 页{ocrNote}{emptyNote}";
            }
            catch (Exception ex)
            {
                docInfoText.Text = "提取文本失败：" + ex.Message;
            }
        }

        // AI 问答
        var qBox = DialogHelpers.MakeTextBox("");
        var qaOut = new TextBox { Height = 300, IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 6, 0, 0) };
        // 引用做成可点击按钮：jumpToPage 参数此前传入却从未调用，导致页码引用无法跳转（macOS 支持）。
        var citePanel = new StackPanel { Margin = new Thickness(0, 4, 0, 0) };
        var qaStatus = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 0) };
        // 取消能力（与 macOS「停止」按钮对齐）：整条链路都支持 CancellationToken，
        // 但此前 UI 从不传，长文档分块总结一旦跑偏只能强杀进程。
        CancellationTokenSource? qaCts = null;
        CancellationTokenSource? sumCts = null;
        Button? askBtn = null;
        askBtn = DialogHelpers.MakePrimaryButton("发送", async (_, _) =>
        {
            var q = qBox.Text.Trim();
            if (q.Length == 0) return;
            var pref = engineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            if (pref == AiPreference.Api && !EnsureApiReady(win)) return;
            ExtractDocText(force: false);
            if (docState.DocText is null) return;
            var providerId = SelectedProviderId(apiCombo, store);
            if (askBtn is not null) askBtn.IsEnabled = false;
            qaStatus.Text = pref == AiPreference.Local ? "正在加载本地模型并生成回答…" : "正在生成回答…";
            try
            {
                var errors = new List<string>();
                qaCts?.Cancel();
                qaCts?.Dispose();
                qaCts = new CancellationTokenSource();
                var ans = await AiDocumentSummarizer.AnswerDocumentAsync(
                    q, docState.DocText.FullText, docState.Title, pref, providerId,
                    onError: msg => errors.Add(msg), ct: qaCts.Token);
                var sb = new StringBuilder();
                sb.AppendLine($"问：{q}");
                sb.AppendLine($"[{AiEngineRouter.EngineDisplayName(AiDocumentSummarizer.ToEngineKindWin(ans.Engine))}]");
                sb.AppendLine(ans.Answer);
                var err = string.Join("；", errors.Distinct());
                if (err.Length > 0) sb.AppendLine("\n提示：" + err);
                if (qaOut.Text.Length > 0) qaOut.AppendText("\n\n" + new string('─', 40) + "\n\n");
                qaOut.AppendText(sb.ToString());
                qaOut.ScrollToEnd();

                // 出处引用：可点击跳转（与 macOS citationList 对齐）
                citePanel.Children.Clear();
                if (ans.Citations.Count > 0)
                {
                    citePanel.Children.Add(new TextBlock
                    {
                        Text = "出处引用（点击跳转）：",
                        Foreground = Brushes.DimGray,
                        FontSize = 12,
                        Margin = new Thickness(0, 0, 0, 2),
                    });
                    foreach (var c in ans.Citations)
                    {
                        var pageIdx = c.PageIndex;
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
        var stopBtn = DialogHelpers.MakeSecondaryButton("停止", (_, _) =>
        {
            // 取消在途推理（本地模型会终止 Helper 进程释放内存）。
            qaCts?.Cancel();
            sumCts?.Cancel();
            AiLocalLlmService.Shared.ReleaseMemory();
            qaStatus.Text = "已停止";
        });
        stopBtn.Margin = new Thickness(8, 0, 0, 0);
        var askRow = new StackPanel { Orientation = Orientation.Horizontal };
        askRow.Children.Add(askBtn);
        askRow.Children.Add(stopBtn);
        qaPanel.Children.Add(DialogHelpers.MakeLabeledRow("输入问题", qBox, 70));
        qaPanel.Children.Add(askRow);
        qaPanel.Children.Add(qaStatus);
        qaPanel.Children.Add(qaOut);
        qaPanel.Children.Add(citePanel);

        // 长文档总结
        var summaryOut = new TextBox { Height = 430, IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 6, 0, 0) };
        var summaryStatus = new TextBlock { Foreground = Brushes.DimGray, Margin = new Thickness(0, 4, 0, 0) };
        var lastSummary = new AiSummaryResult("", [], AiEngineKind.Extractive);
        Button? sumBtn = null;
        sumBtn = DialogHelpers.MakePrimaryButton("生成总结", async (_, _) =>
        {
            var pref = engineCombo.SelectedIndex == 1 ? AiPreference.Api : AiPreference.Local;
            if (pref == AiPreference.Api && !EnsureApiReady(win)) return;
            ExtractDocText(force: false);
            if (docState.DocText is null) return;
            var providerId = SelectedProviderId(apiCombo, store);
            if (sumBtn is not null) sumBtn.IsEnabled = false;
            var errors = new List<string>();
            sumCts?.Cancel();
            sumCts?.Dispose();
            sumCts = new CancellationTokenSource();
            try
            {
                var s = await AiDocumentSummarizer.SummarizeDocumentAsync(
                    docState.DocText.FullText, docState.Title, docState.DocText.PageCount, pref, providerId,
                    onError: msg => { errors.Add(msg); },
                    onProgress: msg => summaryStatus.Text = msg,
                    ct: sumCts.Token);
                lastSummary = s;
                var sb = new StringBuilder();
                sb.AppendLine(s.SummaryMarkdown);
                var err = string.Join("；", errors.Distinct());
                if (err.Length > 0) sb.AppendLine("\n提示：" + err);
                summaryOut.Text = sb.ToString();
            }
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
        docRow.Children.Add(reExtractBtn);
        docRow.Children.Add(docInfoText);
        docInfoText.Margin = new Thickness(10, 6, 0, 0);
        body.Children.Add(docRow);
        body.Children.Add(tabs);

        var closeBtn = DialogHelpers.MakeSecondaryButton("关闭", (_, _) => win.Close());
        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "AI 助手",
            "本地模型（离线）或在线 API（OpenAI 兼容）真正理解文档内容后总结/问答；图片扫描件自动 OCR。",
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
            win.Loaded += (_, _) => ShowOnboardingOrSettings(win, 0, onboardingOnly: true);
        }
        else
        {
            if (!store.OnboardingDone && hasEngine) store.OnboardingDone = true;
        }
        win.Loaded += (_, _) => ExtractDocText(force: false);
        win.Activated += (_, _) => RefreshEngineUi();
        win.ShowDialog();
    }

    private static Guid? SelectedProviderId(ComboBox apiCombo, AiProviderStore store)
    {
        var provs = store.Providers;
        if (apiCombo.SelectedIndex >= 0 && apiCombo.SelectedIndex < provs.Count)
            return provs[apiCombo.SelectedIndex].Id;
        return store.DefaultProvider?.Id;
    }

    /// <summary>首次启用在线 API 前弹窗确认（与 macOS 首次上传确认一致）。</summary>
    private static bool EnsureApiReady(Window owner)
    {
        var store = AiProviderStore.Shared;
        if (store.DefaultProvider is null)
        {
            MessageBox.Show(owner, "还没有 API 配置，请先点击「配置在线 API…」或「AI 设置」添加配置并填写 API Key。", "在线 API", MessageBoxButton.OK, MessageBoxImage.Information);
            return false;
        }
        if (store.IsReady(store.DefaultProvider) == false)
        {
            MessageBox.Show(owner, "在线 API 配置未就绪（请检查 Base URL、模型和 API Key）。", "在线 API", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
        if (!store.UploadConfirmed)
        {
            var r = MessageBox.Show(owner,
                "在线 API 默认关闭。开启后，AI 问答与长文档总结会把当前文档提取出的全部文字发送到您配置的外部服务（OpenAI 兼容端点）。不含原始 PDF 文件本身，也不含图片；扫描件会先在本机 OCR 成文字再上传。长文档会分块上传，单次最多约 2.8 万字符，合计可能包含整篇文档的全部文字。\n\nAPI Key 保存在本机加密存储中（主密钥由 Windows DPAPI 绑定当前登录用户），不会写入明文或仓库。如不同意上传，请保持关闭或改用本地模型；本地模型完全离线，不会上传任何内容。\n\n是否同意并启用在线 API？",
                "确认启用在线 API", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (r != MessageBoxResult.Yes) return false;
            store.UploadConfirmed = true;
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
        var importBtn = DialogHelpers.MakeSecondaryButton("导入 GGUF 模型文件…", (_, _) =>
        {
            var dlg = new OpenFileDialog { Filter = "GGUF 模型 (*.gguf)|*.gguf" };
            if (dlg.ShowDialog(win) != true) return;
            try
            {
                var m = registry.Import(dlg.FileName);
                RefreshLocalList();
                MessageBox.Show(win, $"已导入 {m.Name}", "导入成功");
            }
            catch (Exception ex) { MessageBox.Show(win, ex.Message, "导入失败", MessageBoxButton.OK, MessageBoxImage.Error); }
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
                // 进度条只创建一次并原地更新：修复前每 80KB 回调就新增一个 TextBlock，
                // 3GB 模型会产生约 3.8 万个控件，把 WPF 布局拖垮且内存持续上涨。
                var bar = new ProgressBar { Minimum = 0, Maximum = 100, Height = 6, Width = 120, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
                var note = new TextBlock { Foreground = Brushes.DimGray, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
                Grid.SetColumn(bar, 1); row.Children.Add(bar);
                Grid.SetColumn(note, 1); row.Children.Add(note);
                Button? dl = null;
                dl = DialogHelpers.MakeSecondaryButton("下载", async (_, _) =>
                {
                    if (dl is not null) dl.IsEnabled = false;
                    bar.Visibility = Visibility.Visible;
                    try
                    {
                        var ok = await AiModelDownloadManager.Shared.DownloadAsync(model, t =>
                            // BeginInvoke 异步封送，不阻塞下载线程（Invoke 是同步等待，会互相卡住）。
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
                        // async void 事件处理器必须自己 catch，否则未处理异常会直接杀掉整个应用。
                        MessageBox.Show(win, "下载出错：" + ex.Message, "下载失败",
                            MessageBoxButton.OK, MessageBoxImage.Error);
                    }
                    finally
                    {
                        if (dl is not null) dl.IsEnabled = true;
                        bar.Visibility = Visibility.Collapsed;
                    }
                });
                if (dl is not null) { Grid.SetColumn(dl, 1); row.Children.Add(dl); }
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
            var keyBox = new PasswordBox { Padding = new Thickness(6, 4, 6, 4) };
            if (existing is not null && store.HasApiKey(existing.Id)) keyBox.Password = store.GetApiKey(existing.Id);
            var noteText = new TextBlock { Text = preset?.Note ?? "", Foreground = Brushes.DimGray, TextWrapping = TextWrapping.Wrap };
            var suggestionList = new ListBox { Height = 80 };
            var suggestions = preset?.SuggestedModels ?? [];
            foreach (var s in suggestions) suggestionList.Items.Add(s);
            suggestionList.SelectionChanged += (_, _) =>
            {
                if (suggestionList.SelectedItem is string sm) modelBox.Text = sm;
            };
            var fetchBtn = DialogHelpers.MakeSecondaryButton("获取模型列表", async (_, _) =>
            {
                var temp = new AiApiProvider { Name = nameBox.Text.Trim(), BaseUrl = urlBox.Text.Trim(), ModelId = modelBox.Text.Trim() };
                var list = await AiEngineRouter.ListModelsAsync(temp, keyBox.Password);
                suggestionList.Items.Clear();
                foreach (var s in list) suggestionList.Items.Add(s);
                if (list.Count == 0) noteText.Text = "未能获取模型列表（该服务端可能不支持 /models 接口），请手动填写 Model ID。";
            });
            var testBtn = DialogHelpers.MakeSecondaryButton("测试连接", async (_, _) =>
            {
                var temp = new AiApiProvider { Name = nameBox.Text.Trim(), BaseUrl = urlBox.Text.Trim(), ModelId = modelBox.Text.Trim() };
                try
                {
                    var reply = await AiEngineRouter.CallOpenAiCompatibleAsync(temp, keyBox.Password, "你是连接测试助手。", "请只回复 OK。", 0, 16);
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
                store.UpsertProvider(p, keyBox.Password);
                // 不再强改引擎偏好：用户可能只是加一个备用配置，
                // 无条件切到 API 会把本地模型引擎悄悄换掉。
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
                store.EnginePreference = "api";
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
                var reply = await AiEngineRouter.CallOpenAiCompatibleAsync(p, store.GetApiKey(p.Id), "你是连接测试助手。", "请只回复 OK。", 0, 16);
                testResult.Text = "连接成功：" + (reply.Length > 60 ? reply[..60] : reply);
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
