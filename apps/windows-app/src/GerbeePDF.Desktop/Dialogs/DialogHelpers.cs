// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// 统一弹窗与控件构造辅助工具：确保全部工具对话框风格统一、留白舒适、支持滚动、绝不截断底部按钮。
/// </summary>
internal static class DialogHelpers
{
    public static Window CreateDialog(Window owner, string title, double width, double height, bool resizable = false)
    {
        var wa = SystemParameters.WorkArea;
        var hasWa = wa.Width > 0 && wa.Height > 0;
        var maxW = hasWa ? Math.Max(360, wa.Width * 0.94) : width;
        var maxH = hasWa ? Math.Max(300, wa.Height * 0.90) : height;
        var finalW = Math.Min(width, maxW);
        var finalH = Math.Min(height, maxH);
        var clamped = finalW < width || finalH < height;

        return new Window
        {
            Owner = owner,
            Title = title,
            Width = finalW,
            Height = finalH,
            MinWidth = Math.Min(finalW, 420),
            MinHeight = Math.Min(finalH, 280),
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ResizeMode = (resizable || clamped) ? ResizeMode.CanResize : ResizeMode.NoResize,
            Background = new SolidColorBrush(Color.FromRgb(248, 249, 251)),
            Foreground = new SolidColorBrush(Color.FromRgb(28, 30, 34)),
            FontFamily = new FontFamily("Microsoft YaHei UI, Segoe UI"),
            FontSize = 13,
            ShowInTaskbar = false
        };
    }

    public static Grid CreatePinnedDialogLayout(
        string heading,
        string? subtitle,
        UIElement bodyContent,
        IEnumerable<UIElement> footerButtons,
        bool scrollableBody = true)
    {
        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // Header
        var header = new StackPanel { Margin = new Thickness(22, 18, 22, 10) };
        header.Children.Add(new TextBlock
        {
            Text = heading,
            FontSize = 19,
            FontWeight = FontWeights.Bold,
            Foreground = new SolidColorBrush(Color.FromRgb(22, 24, 28))
        });
        if (!string.IsNullOrWhiteSpace(subtitle))
        {
            header.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 12.5,
                Foreground = new SolidColorBrush(Color.FromRgb(102, 108, 120)),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 0)
            });
        }
        Grid.SetRow(header, 0);
        root.Children.Add(header);

        // Body
        UIElement bodyHost;
        if (scrollableBody)
        {
            bodyHost = new ScrollViewer
            {
                Content = bodyContent,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Padding = new Thickness(22, 6, 22, 12)
            };
        }
        else
        {
            bodyHost = new Border { Child = bodyContent, Padding = new Thickness(22, 6, 22, 12) };
        }
        Grid.SetRow(bodyHost, 1);
        root.Children.Add(bodyHost);

        // Footer
        var footerBorder = new Border
        {
            BorderThickness = new Thickness(0, 1, 0, 0),
            BorderBrush = new SolidColorBrush(Color.FromRgb(226, 230, 236)),
            Background = Brushes.White,
            Padding = new Thickness(22, 12, 22, 12)
        };
        var footerPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right
        };
        foreach (var btn in footerButtons)
        {
            footerPanel.Children.Add(btn);
        }
        footerBorder.Child = footerPanel;
        Grid.SetRow(footerBorder, 2);
        root.Children.Add(footerBorder);

        return root;
    }

    public static Button MakePrimaryButton(string text, RoutedEventHandler onClick)
    {
        var b = new Button
        {
            Content = text,
            Padding = new Thickness(18, 7, 18, 7),
            Margin = new Thickness(8, 0, 0, 0),
            Background = new SolidColorBrush(Color.FromRgb(0, 103, 192)),
            Foreground = Brushes.White,
            BorderThickness = new Thickness(0),
            FontWeight = FontWeights.SemiBold,
            Cursor = System.Windows.Input.Cursors.Hand
        };
        b.Click += onClick;
        return b;
    }

    public static Button MakeSecondaryButton(string text, RoutedEventHandler onClick)
    {
        var b = new Button
        {
            Content = text,
            Padding = new Thickness(14, 7, 14, 7),
            Margin = new Thickness(8, 0, 0, 0),
            Background = Brushes.White,
            Foreground = new SolidColorBrush(Color.FromRgb(36, 40, 48)),
            BorderBrush = new SolidColorBrush(Color.FromRgb(205, 211, 220)),
            BorderThickness = new Thickness(1),
            Cursor = System.Windows.Input.Cursors.Hand
        };
        b.Click += onClick;
        return b;
    }

    public static Grid MakeLabeledRow(string label, UIElement control, double labelWidth = 110)
    {
        var g = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(labelWidth) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var tb = new TextBlock
        {
            Text = label,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = new SolidColorBrush(Color.FromRgb(55, 60, 70))
        };
        Grid.SetColumn(tb, 0);
        Grid.SetColumn(control, 1);
        g.Children.Add(tb);
        g.Children.Add(control);
        return g;
    }

    public static TextBox MakeTextBox(string initial = "", double? width = null)
    {
        var tb = new TextBox
        {
            Text = initial,
            Padding = new Thickness(8, 5, 8, 5),
            VerticalContentAlignment = VerticalAlignment.Center,
            Background = Brushes.White,
            BorderBrush = new SolidColorBrush(Color.FromRgb(200, 206, 216))
        };
        if (width.HasValue) tb.Width = width.Value;
        return tb;
    }

    public static ComboBox MakeScopeCombo(int currentPageIndex, int selectedCount, int totalPages)
    {
        var cb = new ComboBox { Padding = new Thickness(8, 5, 8, 5) };
        cb.Items.Add($"全部页面（共 {totalPages} 页）");
        cb.Items.Add($"仅当前页（第 {currentPageIndex + 1} 页）");
        if (selectedCount > 0)
        {
            cb.Items.Add($"选中页（共 {selectedCount} 页）");
        }
        cb.SelectedIndex = 0;
        return cb;
    }

    public static IReadOnlyList<int>? ResolveScope(ComboBox cb, int currentPageIndex, IReadOnlyList<int> selectedPages)
    {
        return cb.SelectedIndex switch
        {
            1 => [currentPageIndex],
            2 when selectedPages.Count > 0 => selectedPages,
            _ => null
        };
    }

    public static string? PickFolder(Window owner, string title, string? initialDir = null)
    {
        var dlg = new OpenFolderDialog
        {
            Title = title,
            Multiselect = false
        };
        if (!string.IsNullOrWhiteSpace(initialDir) && Directory.Exists(initialDir))
        {
            dlg.InitialDirectory = initialDir;
        }
        return dlg.ShowDialog(owner) == true ? dlg.FolderName : null;
    }

    public static string? PickSavePdf(Window owner, string title, string defaultFileName, string? initialDir = null)
    {
        var dlg = new SaveFileDialog
        {
            Title = title,
            Filter = "PDF 文件 (*.pdf)|*.pdf",
            DefaultExt = ".pdf",
            FileName = defaultFileName
        };
        if (!string.IsNullOrWhiteSpace(initialDir) && Directory.Exists(initialDir))
        {
            dlg.InitialDirectory = initialDir;
        }
        return dlg.ShowDialog(owner) == true ? dlg.FileName : null;
    }

    public static void RevealInExplorer(string path)
    {
        try
        {
            if (Directory.Exists(path))
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{path}\"") { UseShellExecute = true });
            }
            else if (File.Exists(path))
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true });
            }
        }
        catch { }
    }
}
