// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// #31 批量打印承接面板：添加多个 PDF/图片、添加整个文件夹、拖入文件/文件夹、查看每文件页数与合计页数、
/// 上移/下移/移除/清空、加密 PDF 密码解锁。确认后返回有序的 <see cref="BatchPrintPlan"/>，
/// 由主窗口后台静默合并到系统临时目录并弹出 Windows 系统打印对话框（不写入用户目录，不影响当前文档）。
/// </summary>
internal static class BatchPrintDialog
{
    private sealed class Row
    {
        public BatchPrintSource Source { get; set; }
        public Row(BatchPrintSource source) => Source = source;
    }

    public static BatchPrintPlan? Show(Window owner, IEnumerable<string>? initialFiles = null)
    {
        BatchPrintPlan? result = null;
        var win = DialogHelpers.CreateDialog(owner, "批量打印", 800, 640, resizable: true);

        var rows = new List<Row>();
        var pendingPaths = new List<(Row Row, string Path)>();
        Row? inspectingRow = null;
        var passwordUnlockingCount = 0;
        var showingInvalidNotice = false;
        var closed = false;
        Button startBtn = null!;

        // 列表区：直接在 StackPanel 中动态生成行，支持上下移动与移除；外层 Grid 用于空态提示与列表叠加
        var rowsPanel = new StackPanel();
        var scroll = new ScrollViewer
        {
            Content = rowsPanel,
            Height = 310,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Background = Brushes.White,
            AllowDrop = true
        };
        scroll.SetValue(Control.BorderBrushProperty, new SolidColorBrush(Color.FromRgb(205, 211, 220)));
        scroll.SetValue(Control.BorderThicknessProperty, new Thickness(1));

        var emptyHint = new TextBlock
        {
            Text = "把 PDF / 图片或整个文件夹拖到这里，或点击下方「添加文件…」「添加整个文件夹…」",
            Foreground = new SolidColorBrush(Color.FromRgb(140, 146, 158)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(20)
        };

        var summaryText = new TextBlock
        {
            FontSize = 14,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(22, 24, 28)),
            Margin = new Thickness(0, 6, 0, 0)
        };
        var noticeText = new TextBlock
        {
            FontSize = 12,
            Foreground = new SolidColorBrush(Color.FromRgb(100, 106, 118)),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 2, 0, 0)
        };
        var progressBar = new ProgressBar
        {
            Height = 8,
            Minimum = 0,
            Maximum = 100,
            Margin = new Thickness(0, 6, 0, 0),
            Visibility = Visibility.Collapsed
        };
        var progressText = new TextBlock
        {
            FontSize = 12,
            Foreground = new SolidColorBrush(Color.FromRgb(100, 106, 118)),
            Margin = new Thickness(0, 2, 0, 0),
            Visibility = Visibility.Collapsed
        };

        Button MakeRowButton(string glyph, string tip, RoutedEventHandler onClick)
        {
            var b = new Button
            {
                Content = glyph,
                Width = 24,
                Height = 24,
                Margin = new Thickness(2, 0, 0, 0),
                Padding = new Thickness(0),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                ToolTip = tip,
                Cursor = System.Windows.Input.Cursors.Hand
            };
            b.Click += onClick;
            return b;
        }

        int PendingCount()
        {
            return pendingPaths.Count + (inspectingRow is not null ? 1 : 0) + passwordUnlockingCount;
        }

        void UpdateSummary()
        {
            var plan = new BatchPrintPlan(rows.Select(r => r.Source).ToList());
            var remaining = PendingCount();
            var summary = plan.SummaryText;
            if (remaining > 0) summary += $"（正在读取页数… 剩 {remaining}）";
            summaryText.Text = summary;
            if (remaining > 0)
            {
                progressBar.Visibility = Visibility.Visible;
                progressText.Visibility = Visibility.Visible;
                var total = Math.Max(1, rows.Count);
                var done = Math.Max(0, rows.Count - remaining);
                progressBar.Value = done * 100.0 / total;
                progressText.Text = $"正在读取页数 {done}/{total}…";
            }
            else
            {
                progressBar.Visibility = Visibility.Collapsed;
                progressText.Visibility = Visibility.Collapsed;
            }
            var invalid = rows.Count(r => !r.Source.IsValid && !ReferenceEquals(r, inspectingRow) && pendingPaths.All(p => p.Row != r));
            if (invalid > 0)
            {
                showingInvalidNotice = true;
                noticeText.Foreground = new SolidColorBrush(Color.FromRgb(180, 100, 0));
                noticeText.Text = $"其中 {invalid} 个文件无法读取或已加密，不会参与打印（可点「输入密码…」解锁或移除）。";
            }
            else if (showingInvalidNotice)
            {
                showingInvalidNotice = false;
                noticeText.Text = "";
            }
            startBtn.IsEnabled = plan.CanPrint && remaining == 0;
            startBtn.Content = plan.CanPrint && remaining == 0 ? $"开始打印（{plan.TotalPages} 页）" : "开始打印";
        }

        void RebuildRows()
        {
            rowsPanel.Children.Clear();
            emptyHint.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            if (rows.Count == 0)
            {
                return;
            }
            for (var i = 0; i < rows.Count; i++)
            {
                var row = rows[i];
                var idx = i;
                var source = row.Source;
                var grid = new Grid { Margin = new Thickness(8, 5, 8, 5) };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(52) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(72) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(138) });

                var icon = new TextBlock
                {
                    Text = source.IsImage ? "🖼" : "📄",
                    VerticalAlignment = VerticalAlignment.Center,
                    FontSize = 14
                };
                Grid.SetColumn(icon, 0);
                grid.Children.Add(icon);

                var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                info.Children.Add(new TextBlock
                {
                    Text = source.DisplayName,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    ToolTip = source.Path,
                    Foreground = new SolidColorBrush(Color.FromRgb(28, 30, 34))
                });
                if (!string.IsNullOrEmpty(source.ErrorMessage))
                {
                    var errRow = new StackPanel { Orientation = Orientation.Horizontal };
                    errRow.Children.Add(new TextBlock
                    {
                        Text = source.ErrorMessage,
                        FontSize = 11.5,
                        Foreground = Brushes.Crimson,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        MaxWidth = 340
                    });
                    if (source.NeedsPassword)
                    {
                        var pwBtn = new Button
                        {
                            Content = "输入密码…",
                            FontSize = 11,
                            Padding = new Thickness(6, 1, 6, 1),
                            Margin = new Thickness(8, 0, 0, 0),
                            Cursor = System.Windows.Input.Cursors.Hand
                        };
                        pwBtn.Click += (_, _) =>
                        {
                            var pw = CoreToolDialogs.ShowPasswordDialog(win, source.DisplayName, retryWrong: source.Password is not null);
                            if (pw is null) return;
                            passwordUnlockingCount++;
                            UpdateSummary();
                            var targetPath = source.Path;
                            Task.Run(() =>
                            {
                                var updated = BatchPrintPlan.InspectSource(targetPath, pw);
                                win.Dispatcher.BeginInvoke(() =>
                                {
                                    passwordUnlockingCount = Math.Max(0, passwordUnlockingCount - 1);
                                    if (closed) return;
                                    if (rows.Contains(row))
                                    {
                                        row.Source = updated.IsValid
                                            ? updated
                                            : updated with { Password = pw, NeedsPassword = true };
                                        RebuildRows();
                                    }
                                    UpdateSummary();
                                });
                            });
                        };
                        errRow.Children.Add(pwBtn);
                    }
                    info.Children.Add(errRow);
                }
                else if (source.PageCount == 0)
                {
                    info.Children.Add(new TextBlock
                    {
                        Text = "正在读取页数…",
                        FontSize = 11.5,
                        Foreground = Brushes.Gray
                    });
                }
                else
                {
                    info.Children.Add(new TextBlock
                    {
                        Text = source.IsImage ? "图片 · 1 页" : "PDF",
                        FontSize = 11.5,
                        Foreground = new SolidColorBrush(Color.FromRgb(140, 146, 158))
                    });
                }
                Grid.SetColumn(info, 1);
                grid.Children.Add(info);

                var pages = new TextBlock
                {
                    Text = source.IsValid ? $"{source.PageCount} 页" : "—",
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    FontWeight = source.IsValid ? FontWeights.Normal : FontWeights.SemiBold,
                    Foreground = source.IsValid
                        ? new SolidColorBrush(Color.FromRgb(70, 76, 88))
                        : Brushes.Crimson
                };
                Grid.SetColumn(pages, 2);
                grid.Children.Add(pages);

                var size = new TextBlock
                {
                    Text = source.FileSizeBytes > 0 ? FormatSize(source.FileSizeBytes) : "",
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    FontSize = 11.5,
                    Foreground = new SolidColorBrush(Color.FromRgb(140, 146, 158))
                };
                Grid.SetColumn(size, 3);
                grid.Children.Add(size);

                var actions = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Right
                };
                var up = MakeRowButton("↑", "上移", (_, _) =>
                {
                    if (idx > 0 && idx < rows.Count)
                    {
                        (rows[idx - 1], rows[idx]) = (rows[idx], rows[idx - 1]);
                        RebuildRows();
                        UpdateSummary();
                    }
                });
                up.IsEnabled = idx > 0;
                var down = MakeRowButton("↓", "下移", (_, _) =>
                {
                    if (idx >= 0 && idx < rows.Count - 1)
                    {
                        (rows[idx + 1], rows[idx]) = (rows[idx], rows[idx + 1]);
                        RebuildRows();
                        UpdateSummary();
                    }
                });
                down.IsEnabled = idx < rows.Count - 1;
                var del = MakeRowButton("✕", "移除", (_, _) =>
                {
                    if (idx >= 0 && idx < rows.Count)
                    {
                        var r = rows[idx];
                        rows.RemoveAt(idx);
                        pendingPaths.RemoveAll(p => p.Row == r);
                        RebuildRows();
                        UpdateSummary();
                    }
                });
                actions.Children.Add(up);
                actions.Children.Add(down);
                actions.Children.Add(del);
                Grid.SetColumn(actions, 4);
                grid.Children.Add(actions);

                rowsPanel.Children.Add(grid);
            }
        }

        static string FormatSize(long bytes)
        {
            if (bytes >= 1024 * 1024) return $"{bytes / 1024.0 / 1024.0:F1} MB";
            if (bytes >= 1024) return $"{bytes / 1024.0:F0} KB";
            return $"{bytes} B";
        }

        void Pump()
        {
            if (inspectingRow is not null) return;
            if (pendingPaths.Count == 0)
            {
                UpdateSummary();
                return;
            }
            var (row, path) = pendingPaths[0];
            pendingPaths.RemoveAt(0);
            inspectingRow = row;
            Task.Run(() =>
            {
                var source = BatchPrintPlan.InspectSource(path);
                win.Dispatcher.BeginInvoke(() =>
                {
                    inspectingRow = null;
                    if (closed) return;
                    if (rows.Contains(row))
                    {
                        row.Source = source;
                        RebuildRows();
                        UpdateSummary();
                    }
                    Pump();
                });
            });
        }

        void AddPaths(IEnumerable<string> paths)
        {
            var (files, skipped) = BatchPrintPlan.Collect(paths);
            var existing = new HashSet<string>(rows.Select(r => NormalizeKey(r.Source.Path)), StringComparer.OrdinalIgnoreCase);
            var duplicates = 0;
            var added = 0;
            foreach (var file in files)
            {
                var key = NormalizeKey(file);
                if (!existing.Add(key)) { duplicates++; continue; }
                var row = new Row(new BatchPrintSource(file, Path.GetFileName(file), OutputNaming.IsSupportedImage(file), 0, 0));
                rows.Add(row);
                pendingPaths.Add((row, file));
                added++;
            }
            var notes = new List<string>();
            if (skipped.Count > 0)
            {
                var preview = string.Join("、", skipped.Take(4));
                notes.Add($"已跳过 {skipped.Count} 个不支持的文件" + (skipped.Count > 4 ? $"（如 {preview} 等）" : $"（{preview}）"));
            }
            if (duplicates > 0) notes.Add($"已忽略 {duplicates} 个重复文件");
            if (added == 0 && skipped.Count == 0 && duplicates == 0)
            {
                notes.Add("没有可添加的文件（支持 PDF 与 JPG/PNG/BMP/TIFF/GIF/WebP 图片）");
            }
            noticeText.Foreground = new SolidColorBrush(Color.FromRgb(100, 106, 118));
            noticeText.Text = string.Join("；", notes);
            RebuildRows();
            UpdateSummary();
            Pump();
        }

        static string NormalizeKey(string path)
        {
            try { return Path.GetFullPath(path); }
            catch { return path; }
        }

        void PickFiles()
        {
            var dlg = new Microsoft.Win32.OpenFileDialog
            {
                Title = "选择要批量打印的 PDF 或图片",
                Filter = "PDF 与图片 (*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif)|*.pdf;*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif|PDF 文件 (*.pdf)|*.pdf|图片文件 (*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif)|*.jpg;*.jpeg;*.png;*.heic;*.heif;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.avif|所有文件 (*.*)|*.*",
                Multiselect = true
            };
            if (dlg.ShowDialog(win) == true) AddPaths(dlg.FileNames);
        }

        void PickFolder()
        {
            var folder = DialogHelpers.PickFolder(win, "选择包含要批量打印文件的文件夹");
            if (!string.IsNullOrEmpty(folder)) AddPaths([folder]);
        }

        void OnDragOver(object sender, DragEventArgs e)
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop))
            {
                e.Effects = DragDropEffects.Copy;
                e.Handled = true;
            }
        }

        void OnDrop(object sender, DragEventArgs e)
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] paths && paths.Length > 0)
            {
                e.Handled = true;
                AddPaths(paths);
            }
        }
        scroll.DragOver += OnDragOver;
        scroll.Drop += OnDrop;

        var btnBar = new WrapPanel { Margin = new Thickness(0, 8, 0, 4) };
        var addFilesBtn = DialogHelpers.MakeSecondaryButton("添加文件…", (_, _) => PickFiles());
        addFilesBtn.Margin = new Thickness(0, 0, 8, 4);
        var addFolderBtn = DialogHelpers.MakeSecondaryButton("添加整个文件夹…", (_, _) => PickFolder());
        addFolderBtn.Margin = new Thickness(0, 0, 8, 4);
        var clearBtn = DialogHelpers.MakeSecondaryButton("清空", (_, _) =>
        {
            rows.Clear();
            pendingPaths.Clear();
            noticeText.Text = "";
            RebuildRows();
            UpdateSummary();
        });
        clearBtn.Margin = new Thickness(0, 0, 8, 4);
        btnBar.Children.Add(addFilesBtn);
        btnBar.Children.Add(addFolderBtn);
        btnBar.Children.Add(clearBtn);

        var listHost = new Grid { Height = 310 };
        listHost.Children.Add(scroll);
        listHost.Children.Add(emptyHint);

        var body = new StackPanel();
        body.Children.Add(listHost);
        body.Children.Add(btnBar);
        body.Children.Add(summaryText);
        body.Children.Add(noticeText);
        body.Children.Add(progressBar);
        body.Children.Add(progressText);

        var cancel = DialogHelpers.MakeSecondaryButton("取消", (_, _) =>
        {
            win.Close();
        });
        startBtn = DialogHelpers.MakePrimaryButton("开始打印", (_, _) =>
        {
            var plan = new BatchPrintPlan(rows.Select(r => r.Source).ToList());
            if (!plan.CanPrint || PendingCount() > 0)
            {
                MessageBox.Show(win, "请先添加至少 1 个可打印的 PDF 或图片，并等待页数读取完成。", "批量打印",
                    MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            result = plan;
            win.DialogResult = true;
            win.Close();
        });
        startBtn.IsEnabled = false;

        win.AllowDrop = true;
        win.DragOver += OnDragOver;
        win.Drop += OnDrop;
        win.Closed += (_, _) =>
        {
            closed = true;
        };

        win.Content = DialogHelpers.CreatePinnedDialogLayout(
            "批量打印",
            "支持 PDF、JPG/PNG 等混合添加与整个文件夹；不限制文件数量与页数，确认后按顺序合并为单一打印任务，不保存新文件。",
            body,
            [cancel, startBtn]);

        RebuildRows();
        UpdateSummary();

        if (initialFiles is not null)
        {
            var list = initialFiles.Where(f => !string.IsNullOrWhiteSpace(f)).ToList();
            if (list.Count > 0) AddPaths(list);
        }

        win.ShowDialog();
        return result;
    }
}
