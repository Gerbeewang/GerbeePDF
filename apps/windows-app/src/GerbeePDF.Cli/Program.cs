// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using GerbeePDF.Core;
using GerbeePDF.Ocr;

namespace GerbeePDF.Cli;

internal static class Program
{
    private static int Main(string[] args)
    {
        if (args.Length == 0 || args[0] is "help" or "-h" or "--help")
        {
            PrintHelp();
            return 0;
        }

        var cmd = args[0].ToLowerInvariant();
        try
        {
            return cmd switch
            {
                "--version" or "-v" or "version" => PrintVersion(),
                "info" => RunInfo(args),
                "ocr-langs" => RunOcrLangs(),
                _ => UnknownCommand(args[0])
            };
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"ERROR: {ex.Message}");
            return 1;
        }
    }

    private static void PrintHelp()
    {
        Console.WriteLine($"GerbeePDF Windows CLI v{GerbeeAppInfo.Version}");
        Console.WriteLine("用法:");
        Console.WriteLine("  gerbeepdf-cli --version         显示版本号");
        Console.WriteLine("  gerbeepdf-cli info <file.pdf>   查看 PDF 基本信息（PDFium + PdfPig）");
        Console.WriteLine("  gerbeepdf-cli ocr-langs         列出系统已安装的离线 OCR 语言包");
    }

    private static int PrintVersion()
    {
        Console.WriteLine($"GerbeePDF {GerbeeAppInfo.Version} (Windows x64)");
        return 0;
    }

    private static int RunInfo(string[] args)
    {
        if (args.Length < 2)
        {
            Console.Error.WriteLine("用法: gerbeepdf-cli info <file.pdf>");
            return 2;
        }

        var result = PdfEngineFacade.InspectDocument(args[1]);
        Console.WriteLine($"File   : {result.FilePath}");
        Console.WriteLine($"Size   : {result.FileSizeBytes} bytes");
        Console.WriteLine($"Pages  : {result.PageCountByPdfium} (PDFium) / {result.PageCountByPdfPig} (PdfPig)");
        Console.WriteLine($"Title  : {result.Title ?? ""}");
        Console.WriteLine($"Author : {result.Author ?? ""}");
        return 0;
    }

    private static int RunOcrLangs()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count == 0)
        {
            Console.WriteLine("No Windows OCR language packs detected.");
            return 0;
        }

        foreach (var lang in langs)
        {
            Console.WriteLine($"{lang.LanguageTag}\t{lang.DisplayName}");
        }

        return 0;
    }

    private static int UnknownCommand(string command)
    {
        Console.Error.WriteLine($"未知命令: {command}");
        PrintHelp();
        return 2;
    }
}
