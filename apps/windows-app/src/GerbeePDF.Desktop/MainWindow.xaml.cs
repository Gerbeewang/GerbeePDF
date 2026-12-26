// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Diagnostics;
using System.Text;
using System.Windows;
using GerbeePDF.Core;
using GerbeePDF.Ocr;
using Microsoft.Win32;
using Wpf.Ui.Controls;

namespace GerbeePDF.Desktop;

public partial class MainWindow : FluentWindow
{
    public MainWindow()
    {
        InitializeComponent();
        LoadEnvironmentSummary();
    }

    private void LoadEnvironmentSummary()
    {
        var mode = GerbeeAppInfo.IsPortableMode() ? "便携版 (Portable)" : "安装版 (Installed)";
        VersionText.Text = $"版本 v{GerbeeAppInfo.Version} · Windows x64 · {mode}";

        var sb = new StringBuilder();
        sb.AppendLine($"App Version : v{GerbeeAppInfo.Version}");
        sb.AppendLine($"Run Mode    : {mode}");
        sb.AppendLine($"Base Dir    : {AppContext.BaseDirectory}");
        sb.AppendLine($"Donate QR   : {(GerbeeAppInfo.ResolveDonateAssetFile("donate-wechat.png") is not null ? "已就绪" : "未找到")}");

        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count > 0)
        {
            sb.AppendLine($"Windows OCR : 已安装 {langs.Count} 个语言包 ({string.Join(", ", langs.Select(l => l.LanguageTag))})");
        }
        else
        {
            sb.AppendLine("Windows OCR : 未检测到系统 OCR 语言包（可在 Windows 设置 → 时间和语言 → 语言 中安装）");
        }

        EnvironmentStatusText.Text = sb.ToString().TrimEnd();
    }

    private void OnOpenPdfClick(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = "选择 PDF 文件",
            Filter = "PDF 文件 (*.pdf)|*.pdf|所有文件 (*.*)|*.*"
        };

        if (dialog.ShowDialog(this) != true)
        {
            return;
        }

        try
        {
            var info = PdfEngineFacade.InspectDocument(dialog.FileName);
            InspectOutputText.Text =
                $"文件：{info.FilePath}\n" +
                $"体积：{info.FileSizeBytes:N0} 字节\n" +
                $"页数（PDFium）：{info.PageCountByPdfium}\n" +
                $"页数（PdfPig）：{info.PageCountByPdfPig}\n" +
                $"标题：{info.Title ?? "(无)"}\n" +
                $"作者：{info.Author ?? "(无)"}";
        }
        catch (Exception ex)
        {
            InspectOutputText.Text = $"读取失败：{ex.Message}";
        }
    }

    private void OnOpenReleasesClick(object sender, RoutedEventArgs e)
    {
        Process.Start(new ProcessStartInfo
        {
            FileName = GerbeeAppInfo.ReleasesUrl,
            UseShellExecute = true
        });
    }
}
