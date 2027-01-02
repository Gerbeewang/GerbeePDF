// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.Text;
using System.Windows.Media.Imaging;

namespace GerbeePDF.Core;

/// <summary>
/// PDF 富媒体核心服务（Windows，与 macOS PDFRichMediaService 字典结构完全一致，文件互通）：
/// - 纯增量更新写回，原页面内容、书签、批注、普通表单字段 100% 保留；
/// - 视频/声音：纯 ISO 32000-1 /Screen 批注（/A Rendition + /Type /Rendition /S /MR + /Type /MediaClip /S /MCD + /MediaPermissions /TF (TEMPALWAYS) + /MediaPlayParams /BE + /MediaScreenParams /BE + FileSpec /EF EmbeddedFile），
///   绝不在 /Screen 批注上混写仅属于 /Subtype /RichMedia 的 /RichMediaContent /RichMediaSettings；读取时仍完整兼容第三方 /RichMedia 与旧版文档；
/// - 3D：/Subtype /3D + /3DD（/Type /3D、/Subtype /U3D 或 /PRC）+ /3DA；
/// - 按钮：/Widget + /FT /Btn + /Ff 65536 pushbutton + 矢量外观流 + 动作（Rendition/URI/GoTo/Launch）；
/// - 坐标约定：RichMediaObjectInfo 的 X/Y/Width/Height 为「显示坐标 pt、左下角原点」（已应用 /Rotate 与 MediaBox 归一化）。
/// </summary>
public static class PdfRichMediaService
{
    /// 已移除 512MB 单文件硬上限；仅保留常量供兼容引用（long.MaxValue 表示不设人为体积上限）。
    public const long MaxEmbeddedFileBytes = long.MaxValue;

    /// <summary>记录富媒体诊断日志到 %LOCALAPPDATA%\GerbeePDF\logs\richmedia.log（永不抛异常）。</summary>
    public static void LogDiagnostic(string message)
    {
        try
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GerbeePDF", "logs");
            Directory.CreateDirectory(dir);
            var file = Path.Combine(dir, "richmedia.log");
            var line = $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff}] {message}{Environment.NewLine}";
            File.AppendAllText(file, line, Encoding.UTF8);
        }
        catch { }
    }

    private static readonly HashSet<string> SafeMediaExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi", ".mpg", ".mpeg",
        ".mp3", ".wav", ".m4a", ".aac", ".ogg", ".flac", ".aiff",
        ".u3d", ".prc"
    };

    /// <summary>校验外部 URL 仅允许 http / https / mailto 协议，并输出标准 ASCII 编码 URL。</summary>
    public static bool IsSafeExternalUrl(string? raw, out string normalized)
    {
        normalized = string.Empty;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var trimmed = raw.Trim();
        if (trimmed.Any(char.IsControl)) return false;
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return false;
        var scheme = uri.Scheme.ToLowerInvariant();
        if (scheme is not ("http" or "https" or "mailto")) return false;
        if (scheme is "http" or "https" && string.IsNullOrWhiteSpace(uri.Host)) return false;
        if (scheme is "http" or "https" && uri.Host.Any(c => c > 127))
        {
            var idn = new IdnMapping();
            var ub = new UriBuilder(uri) { Host = idn.GetAscii(uri.IdnHost) };
            normalized = ub.Uri.AbsoluteUri;
        }
        else
        {
            normalized = uri.AbsoluteUri;
        }
        return true;
    }

    /// <summary>校验媒体扩展名是否在安全白名单内，防止落地执行 .exe/.bat/.cmd/.ps1 等危险扩展名。</summary>
    public static bool IsSafeMediaExtension(string? ext)
    {
        if (string.IsNullOrWhiteSpace(ext)) return false;
        var normalized = ext.Trim();
        if (!normalized.StartsWith('.')) normalized = "." + normalized;
        return SafeMediaExtensions.Contains(normalized);
    }

    /// <summary>仅清理位于临时播放目录 GerbeeRichMediaPlay 内的落地媒体文件。</summary>
    public static void CleanupPlaybackTempFile(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return;
        try
        {
            var tmpRoot = Path.GetFullPath(Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay"))
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
            var full = Path.GetFullPath(path);
            if (!full.StartsWith(tmpRoot, StringComparison.OrdinalIgnoreCase)) return;
            if (File.Exists(full)) File.Delete(full);
        }
        catch
        {
            // 文件可能仍被播放器占用，静默忽略
        }
    }

    public static bool IsSupportedVideoFile(string path)
    {
        var ext = Path.GetExtension(path).ToLowerInvariant();
        return new[] { ".mp4", ".m4v", ".mov", ".qt", ".avi", ".mkv", ".webm", ".mpg", ".mpeg", ".ogv" }.Contains(ext);
    }

    public static bool IsSupportedAudioFile(string path)
    {
        var ext = Path.GetExtension(path).ToLowerInvariant();
        return new[] { ".mp3", ".wav", ".m4a", ".aac", ".aiff", ".aif", ".caf", ".ogg", ".flac", ".wma" }.Contains(ext);
    }

    public static bool IsSupported3DFile(string path)
    {
        var ext = Path.GetExtension(path).ToLowerInvariant();
        return ext == ".u3d" || ext == ".prc";
    }

    public static string MimeTypeFor(string fileName, RichMediaKind kind)
    {
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        switch (kind)
        {
            case RichMediaKind.Video:
                return ext switch
                {
                    ".mp4" or ".m4v" => "video/mp4",
                    ".mov" or ".qt" => "video/quicktime",
                    ".webm" => "video/webm",
                    ".ogv" => "video/ogg",
                    ".mpg" or ".mpeg" => "video/mpeg",
                    ".avi" => "video/x-msvideo",
                    _ => "video/mp4"
                };
            case RichMediaKind.Sound:
                return ext switch
                {
                    ".mp3" => "audio/mpeg",
                    ".wav" => "audio/wav",
                    ".m4a" or ".aac" => "audio/mp4",
                    ".ogg" => "audio/ogg",
                    ".flac" => "audio/flac",
                    ".aiff" or ".aif" => "audio/aiff",
                    _ => "audio/wav"
                };
            case RichMediaKind.ThreeD:
                return ext == ".prc" ? "model/prc" : "model/u3d";
            default:
                return "application/octet-stream";
        }
    }

    // MARK: - 页面几何（MediaBox + Rotate，纯字典解析）

    private sealed record PageGeom(double MinX, double MinY, double W, double H, int Rotation)
    {
        public double DispW => (Rotation % 180 == 0) ? W : H;
        public double DispH => (Rotation % 180 == 0) ? H : W;

        // 显示左下原点坐标 -> PDF 未旋转用户空间坐标
        public (double X, double Y, double W, double H) DisplayToPdf(double x, double y, double w, double h)
        {
            var pts = new[]
            {
                MapDisp(x, y), MapDisp(x + w, y), MapDisp(x, y + h), MapDisp(x + w, y + h)
            };
            var xs = pts.Select(p => p.X).ToArray();
            var ys = pts.Select(p => p.Y).ToArray();
            return (xs.Min(), ys.Min(), xs.Max() - xs.Min(), ys.Max() - ys.Min());
        }

        // PDF 未旋转坐标点 -> 显示左下原点坐标点（已归一化原点到 (0,0)）
        private (double X, double Y) MapPdfToDisp(double px, double py)
        {
            return Rotation switch
            {
                90 => (py - MinY, (W + MinX) - px),
                180 => ((W + MinX) - px, (H + MinY) - py),
                270 => ((H + MinY) - py, px - MinX),
                _ => (px - MinX, py - MinY)
            };
        }

        private (double X, double Y) MapDisp(double dx, double dy)
        {
            return Rotation switch
            {
                90 => ((W + MinX) - dy, dx + MinY),
                180 => ((W + MinX) - dx, (H + MinY) - dy),
                270 => (dy + MinX, (H + MinY) - dx),
                _ => (dx + MinX, dy + MinY)
            };
        }

        public (double X, double Y, double W, double H) PdfToDisplay(double px1, double py1, double px2, double py2)
        {
            var pts = new[]
            {
                MapPdfToDisp(px1, py1), MapPdfToDisp(px2, py1), MapPdfToDisp(px1, py2), MapPdfToDisp(px2, py2)
            };
            var xs = pts.Select(p => p.X).ToArray();
            var ys = pts.Select(p => p.Y).ToArray();
            return (xs.Min(), ys.Min(), xs.Max() - xs.Min(), ys.Max() - ys.Min());
        }

        public static PageGeom FromPage(PdfIncrementalUpdater updater, PdfIndirectRef pageRef)
        {
            static (double MinX, double MinY, double MaxX, double MaxY)? ParseBox(List<PdfVal>? arr, PdfIncrementalUpdater up)
            {
                if (arr == null || arr.Count != 4) return null;
                var vals = arr.Select(v => ToDouble(v.Kind == PdfVal.ValKind.Ref ? (up.ResolvedObject(v.RefValue.Number) ?? v) : v)).ToArray();
                return (Math.Min(vals[0], vals[2]), Math.Min(vals[1], vals[3]), Math.Max(vals[0], vals[2]), Math.Max(vals[1], vals[3]));
            }

            var mb = ParseBox(updater.ResolvedArray(updater.InheritedPageValue(pageRef, "MediaBox")), updater);
            var cb = ParseBox(updater.ResolvedArray(updater.InheritedPageValue(pageRef, "CropBox")), updater);
            double minX = 0, minY = 0, w = 612, h = 792;
            if (mb.HasValue && cb.HasValue)
            {
                var ix0 = Math.Max(mb.Value.MinX, cb.Value.MinX);
                var iy0 = Math.Max(mb.Value.MinY, cb.Value.MinY);
                var ix1 = Math.Min(mb.Value.MaxX, cb.Value.MaxX);
                var iy1 = Math.Min(mb.Value.MaxY, cb.Value.MaxY);
                if (ix1 > ix0 && iy1 > iy0)
                {
                    minX = ix0; minY = iy0; w = ix1 - ix0; h = iy1 - iy0;
                }
                else
                {
                    minX = mb.Value.MinX; minY = mb.Value.MinY; w = mb.Value.MaxX - mb.Value.MinX; h = mb.Value.MaxY - mb.Value.MinY;
                }
            }
            else if (cb.HasValue)
            {
                minX = cb.Value.MinX; minY = cb.Value.MinY; w = cb.Value.MaxX - cb.Value.MinX; h = cb.Value.MaxY - cb.Value.MinY;
            }
            else if (mb.HasValue)
            {
                minX = mb.Value.MinX; minY = mb.Value.MinY; w = mb.Value.MaxX - mb.Value.MinX; h = mb.Value.MaxY - mb.Value.MinY;
            }

            var rotObj = updater.InheritedPageValue(pageRef, "Rotate");
            if (rotObj?.Kind == PdfVal.ValKind.Ref) rotObj = updater.ResolvedObject(rotObj.RefValue.Number);
            var rotVal = rotObj?.AsInt ?? 0;
            var rot = (((int)rotVal % 360) + 360) % 360;
            rot = (rot / 90) * 90;
            return new PageGeom(minX, minY, Math.Max(1, w), Math.Max(1, h), rot);
        }

        private static double ToDouble(PdfVal v) => v.AsInt.HasValue ? v.AsInt.Value : (v.Kind == PdfVal.ValKind.Real ? v.RealValue : 0);
    }

    private static string DecryptToTempPdf(string inputPath, string? password)
    {
        using var src = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfSharp.Pdf.IO.PdfDocumentOpenMode.Import, password ?? string.Empty);
        using var decrypted = new PdfSharp.Pdf.PdfDocument();
        for (int i = 0; i < src.PageCount; i++)
        {
            decrypted.AddPage(src.Pages[i]);
        }
        if (!string.IsNullOrEmpty(src.Info.Title)) decrypted.Info.Title = src.Info.Title;
        if (!string.IsNullOrEmpty(src.Info.Author)) decrypted.Info.Author = src.Info.Author;
        if (!string.IsNullOrEmpty(src.Info.Subject)) decrypted.Info.Subject = src.Info.Subject;
        if (!string.IsNullOrEmpty(src.Info.Keywords)) decrypted.Info.Keywords = src.Info.Keywords;
        var tempPath = Path.Combine(Path.GetTempPath(), $"gerbee-rm-dec-{Guid.NewGuid():N}.pdf");
        PdfDocumentOperations.SaveAtomically(decrypted, tempPath);
        return tempPath;
    }

    // MARK: - 读取富媒体对象

    public static List<RichMediaObjectInfo> ListObjects(string pdfPath, string? password = null)
    {
        if (PdfRenderService.CheckEncryptionStatus(pdfPath).IsEncrypted)
        {
            var tmpDec = DecryptToTempPdf(pdfPath, password);
            try
            {
                using var decUpdater = new PdfIncrementalUpdater(tmpDec);
                return ListObjects(decUpdater);
            }
            finally { try { File.Delete(tmpDec); } catch { } }
        }
        using var updater = new PdfIncrementalUpdater(pdfPath);
        return ListObjects(updater);
    }

    public static List<RichMediaObjectInfo> ListObjects(byte[] pdfBytes)
    {
        using var updater = new PdfIncrementalUpdater(pdfBytes);
        return ListObjects(updater);
    }

    private static List<RichMediaObjectInfo> ListObjects(PdfIncrementalUpdater updater)
    {
        var pageRefs = updater.PageReferences();
        var result = new List<RichMediaObjectInfo>();

        for (int pIdx = 0; pIdx < pageRefs.Count; pIdx++)
        {
            var geom = PageGeom.FromPage(updater, pageRefs[pIdx]);
            foreach (var (num, dict) in CollectRawAnnotDicts(updater, pageRefs[pIdx]))
            {
                if (TryParseObject(dict, num > 0 ? num : null, pIdx, geom, updater, pageRefs, out var info) && info != null)
                {
                    result.Add(info);
                }
            }
        }

        // 填充视频海报（从 /AP /N Form XObject 的 Im0 JPEG 提取）
        foreach (var item in result)
        {
            if (item.Kind == RichMediaKind.Video && item.PosterJpeg == null && item.AnnotationObjectNumber.HasValue)
            {
                item.PosterJpeg = TryExtractPosterJpeg(item.AnnotationObjectNumber.Value, updater);
            }
        }

        return result
            .OrderBy(x => x.PageIndex)
            .ThenByDescending(x => x.Y)
            .ThenBy(x => x.X)
            .ToList();
    }

    private static List<(int Num, Dictionary<string, PdfVal> Dict)> CollectRawAnnotDicts(PdfIncrementalUpdater updater, PdfIndirectRef pageRef)
    {
        var list = new List<(int, Dictionary<string, PdfVal>)>();
        var pageDict = updater.ResolvedObject(pageRef.Number)?.AsDict;
        if (pageDict == null) return list;
        var annots = updater.ResolvedArray(pageDict.GetValueOrDefault("Annots")) ?? new List<PdfVal>();
        foreach (var item in annots)
        {
            if (item.Kind == PdfVal.ValKind.Ref)
            {
                var d = updater.ResolvedObject(item.RefValue.Number)?.AsDict;
                if (d != null) list.Add((item.RefValue.Number, d));
            }
            else if (item.AsDict is { } d) list.Add((-1, d));
        }
        return list;
    }

    private static bool TryParseObject(Dictionary<string, PdfVal> dict, int? annotNum, int pageIndex, PageGeom geom,
        PdfIncrementalUpdater updater, List<PdfIndirectRef> pageRefs, out RichMediaObjectInfo? info)
    {
        info = null;
        var subtype = dict.GetValueOrDefault("Subtype")?.AsName ?? "";
        if (!new[] { "Screen", "RichMedia", "3D", "Sound", "Movie", "Widget", "FileAttachment" }.Contains(subtype)) return false;

        var rectArr = updater.ResolvedArray(dict.GetValueOrDefault("Rect"));
        double rx = 0, ry = 0, rw = 100, rh = 60;
        if (rectArr != null && rectArr.Count == 4)
        {
            var ns = rectArr.Select(v =>
            {
                var rv = v.Kind == PdfVal.ValKind.Ref ? (updater.ResolvedObject(v.RefValue.Number) ?? v) : v;
                return rv.AsInt.HasValue ? (double)rv.AsInt.Value : rv.RealValue;
            }).ToArray();
            var (dx, dy, dw, dh) = geom.PdfToDisplay(Math.Min(ns[0], ns[2]), Math.Min(ns[1], ns[3]), Math.Max(ns[0], ns[2]), Math.Max(ns[1], ns[3]));
            rx = dx; ry = dy; rw = dw; rh = dh;
        }

        var nm = dict.GetValueOrDefault("NM")?.AsString ?? (annotNum.HasValue ? $"annot-{annotNum.Value}" : Guid.NewGuid().ToString("N"));
        var rawT = dict.GetValueOrDefault("T")?.AsString ?? "";
        var mkDict = updater.ResolvedDict(dict.GetValueOrDefault("MK"));
        var caption = mkDict?.GetValueOrDefault("CA")?.AsString ?? rawT;

        info = new RichMediaObjectInfo
        {
            Id = nm,
            PageIndex = pageIndex,
            X = rx, Y = ry, Width = Math.Max(8, rw), Height = Math.Max(8, rh),
            AnnotationObjectNumber = annotNum
        };

        var customKind = dict.GetValueOrDefault("GerbeeKind")?.AsString;
        if (customKind != null)
        {
            if (customKind == "button") info.Kind = RichMediaKind.Button;
            else if (customKind == "video") info.Kind = RichMediaKind.Video;
            else if (customKind == "sound") info.Kind = RichMediaKind.Sound;
            else if (customKind == "3d") info.Kind = RichMediaKind.ThreeD;
            else info.Kind = RichMediaKind.Button;
        }
        else
        {
            info.Kind = subtype switch
            {
                "3D" => RichMediaKind.ThreeD,
                "Sound" => RichMediaKind.Sound,
                "RichMedia" => RichMediaKind.Video, // 后续按 mime 调整
                "Screen" or "Movie" => RichMediaKind.Video,
                "Widget" => RichMediaKind.Button,
                _ => RichMediaKind.FileAttachment
            };
        }

        if (info.Kind == RichMediaKind.Button)
        {
            if (subtype == "Widget")
            {
                var ff = dict.GetValueOrDefault("Ff")?.AsInt ?? 0;
                if ((ff & 65536) == 0) { info = null; return false; }
            }
            FillButtonAction(info, dict, updater, pageRefs);
            if (customKind != "button" && dict.GetValueOrDefault("GerbeeButton")?.AsBool != true && info.ButtonAction == RichMediaButtonAction.None && dict.ContainsKey("V"))
            {
                info = null;
                return false;
            }
            info.Title = string.IsNullOrEmpty(caption) ? (string.IsNullOrEmpty(rawT) ? "按钮" : rawT) : caption;
            if (string.IsNullOrEmpty(info.Title)) info.Title = "按钮";
            return true;
        }

        if (info.Kind == RichMediaKind.ThreeD || subtype == "3D")
        {
            info.Kind = RichMediaKind.ThreeD;
            var threeDD = dict.GetValueOrDefault("3DD");
            var streamRefNum = threeDD != null && threeDD.Kind == PdfVal.ValKind.Ref ? threeDD.RefValue.Number : (int?)null;
            info.MediaStreamObjectNumber = streamRefNum;
            var sd = streamRefNum.HasValue ? updater.Object(streamRefNum.Value)?.AsDict : null;
            var fmt = sd?.GetValueOrDefault("Subtype")?.AsName == "PRC" ? "prc" : "u3d";
            info.ModelFormat = dict.GetValueOrDefault("GerbeeModelFormat")?.AsString ?? fmt;
            info.MimeType = dict.GetValueOrDefault("GerbeeMIME")?.AsString ?? (info.ModelFormat == "prc" ? "model/prc" : "model/u3d");
            info.FileName = dict.GetValueOrDefault("GerbeeFileName")?.AsString ?? (dict.GetValueOrDefault("Contents")?.AsString != null && dict.GetValueOrDefault("Contents")?.AsString != "" ? dict.GetValueOrDefault("Contents")?.AsString! : $"model.{fmt}");
            info.Title = string.IsNullOrEmpty(rawT) ? info.FileName : rawT;
            info.FileSize = StreamLength(streamRefNum, updater);
            var threeDA = updater.ResolvedDict(dict.GetValueOrDefault("3DA"));
            info.AutoActivate = threeDA?.GetValueOrDefault("A")?.AsName == "PO";
            return true;
        }

        if (subtype == "Sound")
        {
            info.Kind = RichMediaKind.Sound;
            var sRef = dict.GetValueOrDefault("Sound");
            var sNum = sRef != null && sRef.Kind == PdfVal.ValKind.Ref ? sRef.RefValue.Number : (int?)null;
            info.MediaStreamObjectNumber = sNum;
            var sd = sNum.HasValue ? updater.Object(sNum.Value)?.AsDict : null;
            info.SoundSampleRate = sd?.GetValueOrDefault("R")?.AsInt is long sr ? (int)sr : 44100;
            info.SoundChannels = sd?.GetValueOrDefault("C")?.AsInt is long ch ? (int)ch : 1;
            info.SoundBitsPerSample = sd?.GetValueOrDefault("B")?.AsInt is long b ? (int)b : 8;
            info.SoundEncoding = sd?.GetValueOrDefault("E")?.AsName ?? "Raw";
            info.MimeType = "audio/wav";
            info.FileName = "sound.wav";
            info.Title = string.IsNullOrEmpty(rawT) ? "声音" : rawT;
            info.FileSize = StreamLength(sNum, updater);
            return true;
        }

        if (subtype == "FileAttachment")
        {
            info.Kind = RichMediaKind.FileAttachment;
            var fs = updater.ResolvedDict(dict.GetValueOrDefault("FS"));
            if (fs != null && TryGetEmbeddedInfo(fs, updater, out var sNum, out var fn, out var mime, out var sz))
            {
                info.MediaStreamObjectNumber = sNum;
                info.FileName = fn; info.MimeType = mime; info.FileSize = sz; info.Title = fn;
                return true;
            }
            info = null;
            return false;
        }

        // Screen / RichMedia：解析 Rendition 或 RichMediaContent
        if (TryExtractMediaInfo(dict, updater, out var msNum, out var mediaName, out var mediaMime, out var mediaSize))
        {
            if (customKind == "video") info.Kind = RichMediaKind.Video;
            else if (customKind == "sound") info.Kind = RichMediaKind.Sound;
            else info.Kind = mediaMime.StartsWith("audio/", StringComparison.OrdinalIgnoreCase) ? RichMediaKind.Sound : RichMediaKind.Video;

            info.MediaStreamObjectNumber = msNum;
            info.MimeType = mediaMime;
            info.FileSize = mediaSize;
            if (mediaName == "media.bin" || string.IsNullOrWhiteSpace(mediaName))
            {
                info.FileName = info.Kind == RichMediaKind.Sound ? "audio.mp3" : "video.mp4";
            }
            else info.FileName = dict.GetValueOrDefault("GerbeeFileName")?.AsString ?? mediaName;
            info.Title = string.IsNullOrEmpty(rawT) ? info.FileName : rawT;
            info.AutoActivate = dict.GetValueOrDefault("GerbeeAutoActivate")?.AsBool ?? false;
            return true;
        }

        info = null;
        return false;
    }

    private static void FillButtonAction(RichMediaObjectInfo info, Dictionary<string, PdfVal> dict, PdfIncrementalUpdater updater, List<PdfIndirectRef> pageRefs)
    {
        info.TargetMediaId = dict.GetValueOrDefault("GerbeeTargetMedia")?.AsString;
        info.TargetUrl = dict.GetValueOrDefault("GerbeeTargetURL")?.AsString ?? "";
        info.TargetPageIndex = dict.GetValueOrDefault("GerbeeTargetPage")?.AsInt is long tp ? (int)tp : 0;
        info.FillColorHex = dict.GetValueOrDefault("GerbeeFillColor")?.AsString ?? "#2563EB";

        if (dict.GetValueOrDefault("GerbeeButtonAction")?.AsString is { } tag &&
            Enum.TryParse<RichMediaButtonAction>(tag, ignoreCase: true, out var parsed))
        {
            info.ButtonAction = parsed;
            return;
        }

        var a = updater.ResolvedDict(dict.GetValueOrDefault("A"));
        if (a == null) { info.ButtonAction = RichMediaButtonAction.None; return; }
        switch (a.GetValueOrDefault("S")?.AsName)
        {
            case "URI":
                info.ButtonAction = RichMediaButtonAction.OpenUrl;
                info.TargetUrl = a.GetValueOrDefault("URI")?.AsString ?? "";
                break;
            case "GoTo":
                info.ButtonAction = RichMediaButtonAction.GoToPage;
                if (updater.ResolvedArray(a.GetValueOrDefault("D")) is { Count: > 0 } destArr &&
                    destArr[0].Kind == PdfVal.ValKind.Ref)
                {
                    var targetPageNum = destArr[0].RefValue.Number;
                    var idx = pageRefs.FindIndex(pr => pr.Number == targetPageNum);
                    if (idx >= 0) info.TargetPageIndex = idx;
                }
                break;
            case "Rendition":
            {
                var op = a.GetValueOrDefault("OP")?.AsInt ?? 0;
                info.ButtonAction = op == 1 ? RichMediaButtonAction.StopMedia : (op == 2 ? RichMediaButtonAction.PauseMedia : RichMediaButtonAction.PlayMedia);
                var an = updater.ResolvedDict(a.GetValueOrDefault("AN"));
                info.TargetMediaId = an?.GetValueOrDefault("NM")?.AsString;
                break;
            }
            case "RichMediaExecute":
                info.ButtonAction = RichMediaButtonAction.PlayMedia;
                info.TargetMediaId = updater.ResolvedDict(a.GetValueOrDefault("AN"))?.GetValueOrDefault("NM")?.AsString;
                break;
            case "Launch":
                info.ButtonAction = RichMediaButtonAction.OpenFile;
                break;
            default:
                info.ButtonAction = RichMediaButtonAction.None;
                break;
        }
    }

    private static long StreamLength(int? streamNum, PdfIncrementalUpdater updater)
    {
        if (!streamNum.HasValue) return 0;
        var sd = updater.Object(streamNum.Value)?.AsDict;
        if (sd == null) return 0;
        var sizeInParams = updater.ResolvedDict(sd.GetValueOrDefault("Params"))?.GetValueOrDefault("Size")?.AsInt;
        if (sizeInParams.HasValue) return sizeInParams.Value;
        return sd.GetValueOrDefault("Length")?.AsInt ?? 0;
    }

    private static string? NormalizeMime(string? raw) =>
        string.IsNullOrWhiteSpace(raw) ? null : raw.Replace("#2F", "/", StringComparison.OrdinalIgnoreCase);

    private static bool TryGetEmbeddedInfo(Dictionary<string, PdfVal> dict, PdfIncrementalUpdater updater,
        out int? streamNum, out string fileName, out string mime, out long size)
    {
        streamNum = null; fileName = "media.bin"; mime = "application/octet-stream"; size = 0;
        fileName = dict.GetValueOrDefault("UF")?.AsString ?? dict.GetValueOrDefault("F")?.AsString ?? "media.bin";
        var ef = updater.ResolvedDict(dict.GetValueOrDefault("EF"));
        if (ef != null)
        {
            var fVal = ef.GetValueOrDefault("F") ?? ef.GetValueOrDefault("UF");
            if (fVal is { Kind: PdfVal.ValKind.Ref })
            {
                streamNum = fVal.RefValue.Number;
                var sd = updater.Object(streamNum.Value)?.AsDict;
                mime = NormalizeMime(sd?.GetValueOrDefault("Subtype")?.AsName) ?? MimeTypeFor(fileName, RichMediaKind.Video);
                size = StreamLength(streamNum, updater);
                return true;
            }
        }
        if (dict.GetValueOrDefault("Type")?.AsName == "EmbeddedFile")
        {
            mime = NormalizeMime(dict.GetValueOrDefault("Subtype")?.AsName) ?? "application/octet-stream";
            size = dict.GetValueOrDefault("Length")?.AsInt ?? 0;
            return true;
        }
        return false;
    }

    private static bool TryExtractMediaInfo(Dictionary<string, PdfVal> dict, PdfIncrementalUpdater updater,
        out int? streamNum, out string fileName, out string mime, out long size)
    {
        streamNum = null; fileName = ""; mime = "application/octet-stream"; size = 0;

        var actions = new List<PdfVal>();
        if (dict.TryGetValue("A", out var av)) actions.Add(av);
        var aa = updater.ResolvedDict(dict.GetValueOrDefault("AA"));
        if (aa != null) actions.AddRange(aa.Values);

        foreach (var aVal in actions)
        {
            var act = updater.ResolvedDict(aVal);
            if (act == null || act.GetValueOrDefault("S")?.AsName != "Rendition") continue;
            if (TryFindRenditionAsset(act.GetValueOrDefault("R"), updater, 0, out streamNum, out var nm, out var mMime, out size))
            {
                fileName = string.IsNullOrEmpty(nm) ? "media.bin" : nm;
                mime = mMime;
                return true;
            }
        }

        var content = updater.ResolvedDict(dict.GetValueOrDefault("RichMediaContent"));
        var cfgs = content != null ? updater.ResolvedArray(content.GetValueOrDefault("Configurations")) : null;
        if (cfgs != null)
        {
            foreach (var cfgVal in cfgs)
            {
                var cfg = updater.ResolvedDict(cfgVal);
                if (cfg == null) continue;
                var insts = updater.ResolvedArray(cfg.GetValueOrDefault("Instances"));
                if (insts == null) continue;
                var cfgSub = cfg.GetValueOrDefault("Subtype")?.AsName;
                foreach (var instVal in insts)
                {
                    var inst = updater.ResolvedDict(instVal);
                    var asset = inst != null ? updater.ResolvedDict(inst.GetValueOrDefault("Asset")) : null;
                    if (asset != null && TryGetEmbeddedInfo(asset, updater, out streamNum, out fileName, out mime, out size))
                    {
                        if (mime == "application/octet-stream")
                        {
                            mime = cfgSub switch { "Video" => "video/mp4", "Sound" => "audio/mpeg", _ => mime };
                        }
                        return true;
                    }
                }
            }
        }
        return false;
    }

    private static bool TryFindRenditionAsset(PdfVal? rVal, PdfIncrementalUpdater updater, int depth,
        out int? streamNum, out string name, out string mime, out long size)
    {
        streamNum = null; name = ""; mime = ""; size = 0;
        if (rVal == null || depth >= 6) return false;
        var r = updater.ResolvedDict(rVal);
        if (r == null) return false;
        if (r.GetValueOrDefault("S")?.AsName == "SR")
        {
            foreach (var sub in updater.ResolvedArray(r.GetValueOrDefault("R")) ?? new List<PdfVal>())
            {
                if (TryFindRenditionAsset(sub, updater, depth + 1, out streamNum, out name, out mime, out size)) return true;
            }
            return false;
        }
        var clip = updater.ResolvedDict(r.GetValueOrDefault("C"));
        if (clip == null || clip.GetValueOrDefault("S")?.AsName != "MCD") return false;
        var dVal = clip.GetValueOrDefault("D");
        var ct = clip.GetValueOrDefault("CT")?.AsString;
        var dDict = updater.ResolvedDict(dVal);
        if (dDict != null)
        {
            if (dDict.GetValueOrDefault("Type")?.AsName == "EmbeddedFile")
            {
                name = clip.GetValueOrDefault("N")?.AsString ?? "media.bin";
                mime = ct ?? NormalizeMime(dDict.GetValueOrDefault("Subtype")?.AsName) ?? "video/mp4";
                size = dDict.GetValueOrDefault("Length")?.AsInt ?? 0;
                streamNum = dVal?.Kind == PdfVal.ValKind.Ref ? dVal.RefValue.Number : (int?)null;
                return true;
            }
            if (TryGetEmbeddedInfo(dDict, updater, out streamNum, out name, out mime, out size))
            {
                if (!string.IsNullOrEmpty(ct)) mime = ct;
                if (name == "media.bin" && clip.GetValueOrDefault("N")?.AsString is { } cn) name = cn;
                return true;
            }
        }
        return false;
    }

    private static byte[]? TryExtractPosterJpeg(int annotNum, PdfIncrementalUpdater updater)
    {
        var ann = updater.Object(annotNum)?.AsDict;
        var ap = updater.ResolvedDict(ann?.GetValueOrDefault("AP"));
        if (ap?.GetValueOrDefault("N") is not { } nVal) return null;
        var nStream = updater.ResolvedDict(nVal);
        if (nStream == null) return null;
        var res = updater.ResolvedDict(nStream.GetValueOrDefault("Resources"));
        var xo = res != null ? updater.ResolvedDict(res.GetValueOrDefault("XObject")) : null;
        if (xo?.GetValueOrDefault("Im0") is { Kind: PdfVal.ValKind.Ref } imRef)
        {
            var imObj = updater.Object(imRef.RefValue.Number);
            if (imObj?.Kind == PdfVal.ValKind.Stream && imObj.DictValue?.GetValueOrDefault("Filter")?.AsName == "DCTDecode")
                return imObj.StreamData;
        }
        return null;
    }

    // MARK: - 增量应用草稿

    public static List<RichMediaObjectInfo> ApplyDraft(RichMediaPageDraft draft, string inputPath, string outputPath, string? password = null)
    {
        var workingInput = inputPath;
        string? tempDecrypted = null;
        string? tmpOut = null;
        try
        {
            // 若源文件实际已加密（含仅所有者密码保护），先逐页复制到全新无密码 PDF 剥离 /Encrypt 再做增量更新
            if (PdfRenderService.CheckEncryptionStatus(inputPath).IsEncrypted)
            {
                tempDecrypted = DecryptToTempPdf(inputPath, password);
                workingInput = tempDecrypted;
            }

            using var updater = new PdfIncrementalUpdater(workingInput);
            var pageRefs = updater.PageReferences();
            var pageCount = pageRefs.Count;
            if (pageCount == 0) throw new InvalidOperationException("PDF 没有页面");

            var idToRef = new Dictionary<string, PdfIndirectRef>(StringComparer.Ordinal);
            var pendingSelfActions = new List<(int AnnotNum, int ActionNum)>();
            var pendingButtons = new List<(int AnnotNum, RichMediaObjectInfo Obj)>();
            var removedFileNames = new HashSet<string>(StringComparer.Ordinal);

            var targetPages = draft.ModifiedPageIndices.Where(p => p >= 0 && p < pageCount).OrderBy(x => x).ToList();
            foreach (var pIdx in targetPages)
            {
                var targetObjs = draft.ObjectsByPage.TryGetValue(pIdx, out var list) ? list : new List<RichMediaObjectInfo>();
                var targetIds = new HashSet<string>(targetObjs.Select(o => o.Id), StringComparer.Ordinal);
                var pageRef = pageRefs[pIdx];
                var geom = PageGeom.FromPage(updater, pageRef);

                var rawAnnots = CollectRawAnnotDicts(updater, pageRef);
                var removeRefs = new HashSet<PdfIndirectRef>();
                var removedWidgetRefs = new List<PdfIndirectRef>();
                var keptExistingIds = new HashSet<string>(StringComparer.Ordinal);

                foreach (var (num, dict) in rawAnnots)
                {
                    if (num <= 0 || !IsRichManagedAnnotation(dict)) continue;
                    var nm = dict.GetValueOrDefault("NM")?.AsString ?? $"annot-{num}";
                    if (!targetIds.Contains(nm))
                    {
                        if (TryGetAnnotationEmbeddedFileName(dict, updater) is { } removedFn && !string.IsNullOrWhiteSpace(removedFn))
                        {
                            removedFileNames.Add(removedFn);
                        }
                        removeRefs.Add(new PdfIndirectRef(num, 0));
                        if (dict.GetValueOrDefault("Subtype")?.AsName == "Widget") removedWidgetRefs.Add(new PdfIndirectRef(num, 0));
                        updater.SetObject(num, PdfVal.Null);
                    }
                    else
                    {
                        var obj = targetObjs.First(o => o.Id == nm);
                        keptExistingIds.Add(nm);
                        var (annDict, actionNum) = BuildAnnotationDict(obj, updater, pageRef, geom, new PdfIndirectRef(num, 0));
                        updater.SetObject(num, PdfVal.Dict(annDict));
                        if (actionNum.HasValue) pendingSelfActions.Add((num, actionNum.Value));
                        idToRef[nm] = new PdfIndirectRef(num, 0);
                        if (obj.Kind == RichMediaKind.Button) pendingButtons.Add((num, obj.Clone()));
                    }
                }

                var appendRefs = new List<PdfVal>();
                foreach (var obj in targetObjs.Where(o => !keptExistingIds.Contains(o.Id)))
                {
                    var newRef = updater.AddObject(PdfVal.Null);
                    var (annDict, actionNum) = BuildAnnotationDict(obj, updater, pageRef, geom, newRef);
                    updater.SetObject(newRef.Number, PdfVal.Dict(annDict));
                    if (actionNum.HasValue) pendingSelfActions.Add((newRef.Number, actionNum.Value));
                    idToRef[obj.Id] = newRef;
                    if (obj.Kind == RichMediaKind.Button)
                    {
                        pendingButtons.Add((newRef.Number, obj.Clone()));
                        RegisterInAcroFormFields(updater, newRef);
                    }
                    appendRefs.Add(PdfVal.Ref(newRef.Number));
                }

                if (appendRefs.Count > 0 || removeRefs.Count > 0)
                    updater.SetPageAnnotations(pageRef, removeRefs, appendRefs);
                foreach (var wRef in removedWidgetRefs) RemoveFromAcroFormFields(updater, wRef);
            }

            // 从其余页补充 idToRef
            for (int p = 0; p < pageRefs.Count; p++)
            {
                if (targetPages.Contains(p)) continue;
                foreach (var (num, dict) in CollectRawAnnotDicts(updater, pageRefs[p]))
                {
                    if (num > 0)
                    {
                        var nm = dict.GetValueOrDefault("NM")?.AsString ?? $"annot-{num}";
                        if (!idToRef.ContainsKey(nm)) idToRef[nm] = new PdfIndirectRef(num, 0);
                    }
                }
            }

            // 清理已删除媒体在 Catalog /Names -> /EmbeddedFiles 中不再被引用的条目
            if (removedFileNames.Count > 0)
            {
                var stillReferenced = new HashSet<string>(StringComparer.Ordinal);
                for (int p = 0; p < pageRefs.Count; p++)
                {
                    foreach (var (_, dict) in CollectRawAnnotDicts(updater, pageRefs[p]))
                    {
                        if (TryGetAnnotationEmbeddedFileName(dict, updater) is { } activeFn && !string.IsNullOrWhiteSpace(activeFn))
                        {
                            stillReferenced.Add(activeFn);
                        }
                    }
                }
                PruneUnreferencedEmbeddedFiles(updater, removedFileNames, stillReferenced);
            }

            foreach (var (annNum, actionNum) in pendingSelfActions)
            {
                var ad = new Dictionary<string, PdfVal>(updater.Object(actionNum)?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
                ad["AN"] = PdfVal.Ref(annNum);
                updater.SetObject(actionNum, PdfVal.Dict(ad));
            }

            foreach (var (btnNum, obj) in pendingButtons)
            {
                var d = new Dictionary<string, PdfVal>(updater.Object(btnNum)?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
                ApplyButtonAction(d, obj, idToRef, updater, pageRefs);
                updater.SetObject(btnNum, PdfVal.Dict(d));
            }

            var outDir = Path.GetDirectoryName(Path.GetFullPath(outputPath));
            if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);
            tmpOut = outputPath + ".tmp-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pdf";
            var writtenBytes = updater.WriteIncremental(tmpOut, "1.7");
            // 流式校验输出文件结构可被解析（无需把多 GB PDF 读入内存）
            using (var checkUp = new PdfIncrementalUpdater(tmpOut))
            {
                _ = checkUp.PageReferences();
            }
            File.Move(tmpOut, outputPath, overwrite: true);
            tmpOut = null;

            return ListObjects(outputPath, password: null);
        }
        finally
        {
            if (tmpOut != null && File.Exists(tmpOut)) { try { File.Delete(tmpOut); } catch { } }
            if (tempDecrypted != null) { try { File.Delete(tempDecrypted); } catch { } }
        }
    }

    private static string? TryGetAnnotationEmbeddedFileName(Dictionary<string, PdfVal> dict, PdfIncrementalUpdater updater)
    {
        if (dict.GetValueOrDefault("GerbeeFileName")?.AsString is { } gfn && !string.IsNullOrWhiteSpace(gfn))
            return gfn;
        if (TryExtractMediaInfo(dict, updater, out _, out var fn, out _, out _) && !string.IsNullOrWhiteSpace(fn))
            return fn;
        var fs = updater.ResolvedDict(dict.GetValueOrDefault("FS"));
        if (fs != null)
            return fs.GetValueOrDefault("UF")?.AsString ?? fs.GetValueOrDefault("F")?.AsString;
        return null;
    }

    private static bool IsRichManagedAnnotation(Dictionary<string, PdfVal> dict)
    {
        if (dict.ContainsKey("GerbeeKind") || dict.GetValueOrDefault("GerbeeButton")?.AsBool == true) return true;
        var st = dict.GetValueOrDefault("Subtype")?.AsName ?? "";
        return st is "Screen" or "RichMedia" or "3D" or "Movie" or "Sound";
    }

    private static void RemoveFromAcroFormFields(PdfIncrementalUpdater updater, PdfIndirectRef widgetRef)
    {
        var rawCat = updater.ResolvedObject(updater.RootRef.Number)?.AsDict;
        if (rawCat == null) return;
        var afVal = rawCat.GetValueOrDefault("AcroForm");
        if (afVal == null) return;
        var afDictRaw = updater.ResolvedDict(afVal);
        if (afDictRaw == null) return;

        var fieldsVal = afDictRaw.GetValueOrDefault("Fields");
        var resolvedFields = updater.ResolvedArray(fieldsVal);
        if (resolvedFields == null) return;
        var filtered = resolvedFields.Where(f => f.Kind != PdfVal.ValKind.Ref || f.RefValue.Number != widgetRef.Number).ToList();

        if (fieldsVal is { Kind: PdfVal.ValKind.Ref } fieldsRef)
        {
            updater.SetObject(fieldsRef.RefValue.Number, PdfVal.Arr(filtered));
            return;
        }

        var afCopy = new Dictionary<string, PdfVal>(afDictRaw, StringComparer.Ordinal)
        {
            ["Fields"] = PdfVal.Arr(filtered)
        };
        if (afVal.Kind == PdfVal.ValKind.Ref)
        {
            updater.SetObject(afVal.RefValue.Number, PdfVal.Dict(afCopy));
        }
        else
        {
            var catCopy = new Dictionary<string, PdfVal>(rawCat, StringComparer.Ordinal)
            {
                ["AcroForm"] = PdfVal.Dict(afCopy)
            };
            updater.SetObject(updater.RootRef.Number, PdfVal.Dict(catCopy));
        }
    }

    private static void RegisterInAcroFormFields(PdfIncrementalUpdater updater, PdfIndirectRef widgetRef)
    {
        var cat = new Dictionary<string, PdfVal>(updater.ResolvedObject(updater.RootRef.Number)?.AsDict ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
        var afVal = cat.GetValueOrDefault("AcroForm");
        var afDictRaw = updater.ResolvedDict(afVal);
        if (afDictRaw != null)
        {
            var fieldsVal = afDictRaw.GetValueOrDefault("Fields");
            var fields = (updater.ResolvedArray(fieldsVal) ?? new List<PdfVal>()).ToList();
            if (!fields.Any(f => f.Kind == PdfVal.ValKind.Ref && f.RefValue.Number == widgetRef.Number))
                fields.Add(PdfVal.Ref(widgetRef.Number));

            if (fieldsVal is { Kind: PdfVal.ValKind.Ref } fieldsRef)
            {
                updater.SetObject(fieldsRef.RefValue.Number, PdfVal.Arr(fields));
                return;
            }

            var afCopy = new Dictionary<string, PdfVal>(afDictRaw, StringComparer.Ordinal)
            {
                ["Fields"] = PdfVal.Arr(fields)
            };
            if (afVal is { Kind: PdfVal.ValKind.Ref } afRef)
            {
                updater.SetObject(afRef.RefValue.Number, PdfVal.Dict(afCopy));
            }
            else
            {
                cat["AcroForm"] = PdfVal.Dict(afCopy);
                updater.SetObject(updater.RootRef.Number, PdfVal.Dict(cat));
            }
            return;
        }

        var af = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Fields"] = PdfVal.Arr(new[] { PdfVal.Ref(widgetRef.Number) }),
            ["DR"] = PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["Font"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Helv"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["Type"] = PdfVal.Name("Font"),
                        ["Subtype"] = PdfVal.Name("Type1"),
                        ["BaseFont"] = PdfVal.Name("Helvetica")
                    })
                })
            }),
            ["DA"] = PdfVal.Str("0 g")
        };
        cat["AcroForm"] = PdfVal.Dict(af);
        updater.SetObject(updater.RootRef.Number, PdfVal.Dict(cat));
    }

    // MARK: - 构建批注字典

    private static (Dictionary<string, PdfVal> Dict, int? SelfActionNum) BuildAnnotationDict(
        RichMediaObjectInfo obj, PdfIncrementalUpdater updater, PdfIndirectRef pageRef, PageGeom geom, PdfIndirectRef annotRef)
    {
        var w = Math.Min(Math.Max(12, obj.Width), Math.Max(12, geom.DispW));
        var h = Math.Min(Math.Max(12, obj.Height), Math.Max(12, geom.DispH));
        var x = Math.Min(Math.Max(0, obj.X), Math.Max(0, geom.DispW - w));
        var y = Math.Min(Math.Max(0, obj.Y), Math.Max(0, geom.DispH - h));
        var (px, py, pw, ph) = geom.DisplayToPdf(x, y, w, h);

        var apRef = BuildAppearanceStreamRef(obj, w, h, geom.Rotation, updater);
        var d = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("Annot"),
            ["Rect"] = PdfVal.Arr(new[] { PdfVal.Real(px), PdfVal.Real(py), PdfVal.Real(px + pw), PdfVal.Real(py + ph) }),
            ["F"] = PdfVal.Int(4),
            ["Border"] = PdfVal.Arr(new[] { PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(0) }),
            ["NM"] = PdfVal.Str(obj.Id),
            ["P"] = PdfVal.Ref(pageRef.Number),
            ["AP"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["N"] = PdfVal.Ref(apRef.Number) })
        };
        int? selfActionNum = null;

        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            case RichMediaKind.Sound:
            {
                // 保留老式 /Subtype /Sound PCM 流（不将其错误转写为无 RIFF 头的 sound.wav）
                if (obj.Kind == RichMediaKind.Sound &&
                    string.IsNullOrEmpty(obj.SourceFilePath) &&
                    obj.SoundSampleRate.HasValue &&
                    obj.MediaStreamObjectNumber is int legacySoundNum &&
                    updater.Object(legacySoundNum) is { Kind: PdfVal.ValKind.Stream })
                {
                    var legacyTitle = string.IsNullOrEmpty(obj.Title) ? "声音" : obj.Title;
                    d["Subtype"] = PdfVal.Name("Sound");
                    d["Sound"] = PdfVal.Ref(legacySoundNum);
                    d["T"] = PdfVal.Str(legacyTitle);
                    break;
                }

                var fname = !string.IsNullOrEmpty(obj.FileName) ? obj.FileName : (obj.Kind == RichMediaKind.Sound ? "audio.mp3" : "video.mp4");
                var mime = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fname, obj.Kind) : obj.MimeType;
                var title = string.IsNullOrEmpty(obj.Title) ? Path.GetFileNameWithoutExtension(fname) : obj.Title;

                var (fsRef, _) = EnsureEmbeddedMediaFileSpec(obj, updater);
                var clipRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("MediaClip"),
                    ["S"] = PdfVal.Name("MCD"),
                    ["N"] = PdfVal.Str(title),
                    ["CT"] = PdfVal.Str(mime),
                    ["D"] = PdfVal.Ref(fsRef.Number),
                    // ISO 32000-1 Table 274/276：未声明 /P 时 /TF 默认为 (TEMPNEVER)，会阻止 Acrobat/WPS 提取临时文件播放
                    ["P"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["Type"] = PdfVal.Name("MediaPermissions"),
                        ["TF"] = PdfVal.Str("TEMPALWAYS")
                    }),
                    ["Alt"] = PdfVal.Arr(new[] { PdfVal.Str(""), PdfVal.Str(title) })
                }));
                // 使用 /BE（Best Effort）而非 /MH（Must Honour），避免严格阅读器因单一参数不支持而中断并弹窗报错
                var playParamsRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("MediaPlayParams"),
                    ["BE"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["V"] = PdfVal.Int(100),
                        ["C"] = PdfVal.Bool(true),
                        ["A"] = PdfVal.Bool(true)
                    })
                }));
                // ISO 32000-1 Table 280：/W 3 = 批注矩形内播放，/B = RGB 颜色数组，/O = 不透明度 1
                var bgColor = obj.Kind == RichMediaKind.Sound
                    ? new[] { PdfVal.Int(1), PdfVal.Int(1), PdfVal.Int(1) }
                    : new[] { PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(0) };
                var screenParamsRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("MediaScreenParams"),
                    ["BE"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["W"] = PdfVal.Int(3),
                        ["B"] = PdfVal.Arr(bgColor),
                        ["O"] = PdfVal.Int(1)
                    })
                }));
                var renditionRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Rendition"),
                    ["S"] = PdfVal.Name("MR"),
                    ["N"] = PdfVal.Str(title),
                    ["C"] = PdfVal.Ref(clipRef.Number),
                    ["P"] = PdfVal.Ref(playParamsRef.Number),
                    ["SP"] = PdfVal.Ref(screenParamsRef.Number)
                }));
                var actRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(0), ["R"] = PdfVal.Ref(renditionRef.Number)
                }));
                selfActionNum = actRef.Number;

                d["Subtype"] = PdfVal.Name("Screen");
                d["T"] = PdfVal.Str(title);
                d["Contents"] = PdfVal.Str(title);
                d["A"] = PdfVal.Ref(actRef.Number);
                if (obj.AutoActivate)
                {
                    d["AA"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["PV"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                        {
                            ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"),
                            ["OP"] = PdfVal.Int(0), ["R"] = PdfVal.Ref(renditionRef.Number),
                            ["AN"] = PdfVal.Ref(annotRef.Number)
                        }),
                        ["PI"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                        {
                            ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"),
                            ["OP"] = PdfVal.Int(1),
                            ["AN"] = PdfVal.Ref(annotRef.Number)
                        })
                    });
                }
                d["GerbeeKind"] = PdfVal.Str(obj.Kind == RichMediaKind.Sound ? "sound" : "video");
                d["GerbeeFileName"] = PdfVal.Str(fname);
                d["GerbeeMIME"] = PdfVal.Str(mime);
                d["GerbeeAutoActivate"] = PdfVal.Bool(obj.AutoActivate);
                break;
            }

            case RichMediaKind.ThreeD:
            {
                var streamRef = EnsureThreeDStream(obj, updater);
                var threeDARef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["A"] = PdfVal.Name(obj.AutoActivate ? "PO" : "XA"),
                    ["AIS"] = PdfVal.Name("I"), ["D"] = PdfVal.Name("PI"), ["DIS"] = PdfVal.Name("L"),
                    ["TB"] = PdfVal.Bool(true), ["NP"] = PdfVal.Bool(false)
                }));
                var fmt = (obj.ModelFormat ?? (obj.MimeType.Contains("prc") ? "prc" : "u3d")).ToLowerInvariant();
                var subFmt = fmt == "prc" ? "prc" : "u3d";
                d["Subtype"] = PdfVal.Name("3D");
                d["3DD"] = PdfVal.Ref(streamRef.Number);
                d["3DA"] = PdfVal.Ref(threeDARef.Number);
                d["3DV"] = PdfVal.Name("D");
                d["T"] = PdfVal.Str(string.IsNullOrEmpty(obj.Title) ? obj.FileName : obj.Title);
                d["Contents"] = PdfVal.Str(string.IsNullOrEmpty(obj.FileName) ? obj.Title : obj.FileName);
                d["GerbeeKind"] = PdfVal.Str("3d");
                d["GerbeeFileName"] = PdfVal.Str(string.IsNullOrEmpty(obj.FileName) ? $"model.{subFmt}" : obj.FileName);
                d["GerbeeMIME"] = PdfVal.Str(subFmt == "prc" ? "model/prc" : "model/u3d");
                d["GerbeeModelFormat"] = PdfVal.Str(subFmt);
                d["GerbeeAutoActivate"] = PdfVal.Bool(obj.AutoActivate);
                break;
            }

            case RichMediaKind.Button:
            {
                var (r, g, b) = PdfRichMediaAppearance.HexToRgb(obj.FillColorHex);
                var mk = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
                {
                    ["CA"] = PdfVal.Str(obj.Title),
                    ["BG"] = PdfVal.Arr(new[] { PdfVal.Real(r), PdfVal.Real(g), PdfVal.Real(b) })
                };
                if (geom.Rotation != 0) mk["R"] = PdfVal.Int(geom.Rotation);
                d["Subtype"] = PdfVal.Name("Widget");
                d["FT"] = PdfVal.Name("Btn");
                d["Ff"] = PdfVal.Int(65536);
                d["T"] = PdfVal.Str(obj.Title);
                d["TU"] = PdfVal.Str(obj.Title);
                d["MK"] = PdfVal.Dict(mk);
                d["DA"] = PdfVal.Str("0 0 0 rg");
                d["GerbeeButton"] = PdfVal.Bool(true);
                d["GerbeeKind"] = PdfVal.Str("button");
                d["GerbeeButtonAction"] = PdfVal.Str(ToActionTag(obj.ButtonAction));
                d["GerbeeFillColor"] = PdfVal.Str(obj.FillColorHex);
                if (!string.IsNullOrEmpty(obj.TargetMediaId)) d["GerbeeTargetMedia"] = PdfVal.Str(obj.TargetMediaId!);
                if (!string.IsNullOrEmpty(obj.TargetUrl)) d["GerbeeTargetURL"] = PdfVal.Str(obj.TargetUrl);
                d["GerbeeTargetPage"] = PdfVal.Int(obj.TargetPageIndex);
                RegisterInAcroFormFields(updater, annotRef);
                break;
            }

            case RichMediaKind.FileAttachment:
            {
                var (fsRef, _) = EnsureEmbeddedMediaFileSpec(obj, updater);
                d["Subtype"] = PdfVal.Name("FileAttachment");
                d["FS"] = PdfVal.Ref(fsRef.Number);
                d["Contents"] = PdfVal.Str(obj.FileName);
                d["Name"] = PdfVal.Name("PushPin");
                break;
            }
        }
        return (d, selfActionNum);
    }

    private static string ToActionTag(RichMediaButtonAction action)
    {
        // 与 macOS rawValue（小驼峰）一致，确保跨端互通
        return action switch
        {
            RichMediaButtonAction.None => "none",
            RichMediaButtonAction.PlayMedia => "playMedia",
            RichMediaButtonAction.PauseMedia => "pauseMedia",
            RichMediaButtonAction.StopMedia => "stopMedia",
            RichMediaButtonAction.OpenUrl => "openURL",
            RichMediaButtonAction.GoToPage => "goToPage",
            RichMediaButtonAction.OpenFile => "openFile",
            _ => "none"
        };
    }

    private static PdfIndirectRef BuildAppearanceStreamRef(RichMediaObjectInfo obj, double w, double h, int pageRotation, PdfIncrementalUpdater updater)
    {
        var resources = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["ProcSet"] = PdfVal.Arr(new[] { PdfVal.Name("PDF") })
        };
        byte[] content;
        switch (obj.Kind)
        {
            case RichMediaKind.Video:
            {
                var label = string.IsNullOrEmpty(obj.Title) ? Path.GetFileName(obj.FileName) : obj.Title;
                var (form, res, extras) = PdfRichMediaAppearance.VideoAppearance(obj.PosterJpeg, w, h, label);
                content = form;
                res.Remove("__HasIm0");
                if (extras.Count > 0)
                {
                    var xo = new Dictionary<string, PdfVal>();
                    foreach (var (name, stream) in extras)
                    {
                        var r = updater.AddObject(stream);
                        xo[name] = PdfVal.Ref(r.Number);
                    }
                    res["XObject"] = PdfVal.Dict(xo);
                    res["ProcSet"] = PdfVal.Arr(new[] { PdfVal.Name("PDF"), PdfVal.Name("ImageC") });
                }
                resources = res;
                break;
            }
            case RichMediaKind.Sound:
                content = Encoding.UTF8.GetBytes(PdfRichMediaAppearance.SoundContent(w, h, string.IsNullOrEmpty(obj.Title) ? "音频" : obj.Title));
                break;
            case RichMediaKind.ThreeD:
                content = Encoding.UTF8.GetBytes(PdfRichMediaAppearance.ThreeDContent(w, h, string.IsNullOrEmpty(obj.Title) ? Path.GetFileName(obj.FileName) : obj.Title));
                break;
            case RichMediaKind.Button:
                content = Encoding.UTF8.GetBytes(PdfRichMediaAppearance.ButtonCaption(w, h, string.IsNullOrEmpty(obj.Title) ? "按钮" : obj.Title, obj.FillColorHex));
                break;
            default:
                content = Encoding.UTF8.GetBytes(PdfRichMediaAppearance.SoundContent(w, h, "附件"));
                break;
        }

        var bw = Math.Max(1, w);
        var bh = Math.Max(1, h);
        // 页面存在 /Rotate 时，对直立显示坐标 (w, h) 的 Form XObject 应用反向旋转矩阵，使文字和图标在页面旋转后依然正向显示
        PdfVal[] matrix = pageRotation switch
        {
            90 => new[] { PdfVal.Int(0), PdfVal.Int(1), PdfVal.Int(-1), PdfVal.Int(0), PdfVal.Real(bh), PdfVal.Int(0) },
            180 => new[] { PdfVal.Int(-1), PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(-1), PdfVal.Real(bw), PdfVal.Real(bh) },
            270 => new[] { PdfVal.Int(0), PdfVal.Int(-1), PdfVal.Int(1), PdfVal.Int(0), PdfVal.Int(0), PdfVal.Real(bw) },
            _ => new[] { PdfVal.Int(1), PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(1), PdfVal.Int(0), PdfVal.Int(0) }
        };

        var dict = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("XObject"), ["Subtype"] = PdfVal.Name("Form"),
            ["BBox"] = PdfVal.Arr(new[] { PdfVal.Int(0), PdfVal.Int(0), PdfVal.Real(bw), PdfVal.Real(bh) }),
            ["Matrix"] = PdfVal.Arr(matrix),
            ["Resources"] = PdfVal.Dict(resources)
        };
        return updater.AddObject(PdfVal.Stream(dict, content, compress: true));
    }

    /// <summary>ISO 32000-1 Table 44：Filespec /F 必须是 PDFDocEncoding/ASCII 兼容文件名，Unicode 文件名写入 /UF。</summary>
    private static string AsciiSafeFilespecName(string name, int streamNumber, string mime, RichMediaKind kind)
    {
        bool isSafeAscii = !string.IsNullOrEmpty(name) &&
            name.All(c => c >= 0x20 && c <= 0x7E && c is not ('/' or '\\' or ':' or '*' or '?' or '"' or '<' or '>' or '|'));
        if (isSafeAscii) return name;
        var rawExt = Path.GetExtension(name).TrimStart('.').ToLowerInvariant();
        bool isSafeExt = !string.IsNullOrEmpty(rawExt) && rawExt.All(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z'));
        var ext = isSafeExt ? "." + rawExt : DefaultExtensionForMime(mime, kind);
        return $"media_{streamNumber}{ext}";
    }

    private static (PdfIndirectRef FilespecRef, int StreamNum) EnsureEmbeddedMediaFileSpec(RichMediaObjectInfo obj, PdfIncrementalUpdater updater)
    {
        // 若已有嵌入流且未更换本地源文件，直接复用旧流（支持 Stream / StreamSlice / FileStream）
        if (string.IsNullOrEmpty(obj.SourceFilePath) && obj.MediaStreamObjectNumber is int prev && updater.Object(prev) is { IsStream: true })
        {
            var fnamePrev = string.IsNullOrEmpty(obj.FileName) ? "media.bin" : obj.FileName;
            var mimePrev = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fnamePrev, obj.Kind) : obj.MimeType;
            var asciiPrev = AsciiSafeFilespecName(fnamePrev, prev, mimePrev, obj.Kind);
            var fsPrev = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
            {
                ["Type"] = PdfVal.Name("Filespec"), ["F"] = PdfVal.Str(asciiPrev), ["UF"] = PdfVal.Str(fnamePrev),
                ["Desc"] = PdfVal.Str("Embedded media via GerbeePDF"),
                ["EF"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F"] = PdfVal.Ref(prev), ["UF"] = PdfVal.Ref(prev) })
            }));
            RegisterEmbeddedFileInCatalogNames(updater, fnamePrev, fsPrev);
            return (fsPrev, prev);
        }

        // 新增本地大文件直接走 FileStream 流式写盘（零内存峰值，不设体积上限）
        if (!string.IsNullOrEmpty(obj.SourceFilePath))
        {
            var info = new FileInfo(obj.SourceFilePath!);
            if (!info.Exists) throw new FileNotFoundException("找不到待嵌入的媒体文件", obj.SourceFilePath);
            var fnameSrc = !string.IsNullOrEmpty(obj.FileName) ? obj.FileName : Path.GetFileName(obj.SourceFilePath!);
            var mimeSrc = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fnameSrc, obj.Kind) : obj.MimeType;
            var compressSrc = !new[] { ".mp4", ".mp3", ".m4a", ".aac", ".mov", ".m4v", ".webm", ".ogg", ".flac", ".avi", ".mkv", ".mpg", ".mpeg", ".ogv", ".jpg", ".jpeg" }.Contains(Path.GetExtension(fnameSrc).ToLowerInvariant());
            var sRefSrc = AddFileStreamObject(updater, mimeSrc, info.Length, obj.SourceFilePath!, compressSrc);
            var asciiSrc = AsciiSafeFilespecName(fnameSrc, sRefSrc.Number, mimeSrc, obj.Kind);
            var fsRefSrc = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
            {
                ["Type"] = PdfVal.Name("Filespec"),
                ["F"] = PdfVal.Str(asciiSrc), ["UF"] = PdfVal.Str(fnameSrc),
                ["Desc"] = PdfVal.Str("Embedded media via GerbeePDF"),
                ["EF"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F"] = PdfVal.Ref(sRefSrc.Number), ["UF"] = PdfVal.Ref(sRefSrc.Number) })
            }));
            RegisterEmbeddedFileInCatalogNames(updater, fnameSrc, fsRefSrc);
            return (fsRefSrc, sRefSrc.Number);
        }

        byte[] rawData;
        if (obj.MediaStreamObjectNumber is int sNum)
        {
            rawData = updater.DecodedStreamBytes(sNum) ?? throw new InvalidDataException("无法解码原有内嵌媒体流");
        }
        else
        {
            throw new InvalidDataException("缺少内嵌媒体数据");
        }

        var fname = !string.IsNullOrEmpty(obj.FileName) ? obj.FileName : "media.bin";
        var mime = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fname, obj.Kind) : obj.MimeType;
        var isCompressible = !new[] { ".mp4", ".mp3", ".m4a", ".aac", ".mov", ".m4v", ".webm", ".ogg", ".flac", ".avi", ".mkv", ".mpg", ".mpeg", ".ogv", ".jpg", ".jpeg" }.Contains(Path.GetExtension(fname).ToLowerInvariant());

        var sRef = updater.AddObject(PdfVal.Stream(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("EmbeddedFile"),
            ["Subtype"] = PdfVal.Name(mime),
            ["Params"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Size"] = PdfVal.Int(rawData.Length) })
        }, rawData, compress: isCompressible));

        var asciiName = AsciiSafeFilespecName(fname, sRef.Number, mime, obj.Kind);
        var fsRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("Filespec"),
            ["F"] = PdfVal.Str(asciiName), ["UF"] = PdfVal.Str(fname),
            ["Desc"] = PdfVal.Str("Embedded media via GerbeePDF"),
            ["EF"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F"] = PdfVal.Ref(sRef.Number), ["UF"] = PdfVal.Ref(sRef.Number) })
        }));
        RegisterEmbeddedFileInCatalogNames(updater, fname, fsRef);
        return (fsRef, sRef.Number);
    }

    private static PdfIndirectRef AddFileStreamObject(PdfIncrementalUpdater updater, string mime, long size, string filePath, bool compress) =>
        updater.AddObject(PdfVal.FileStream(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("EmbeddedFile"),
            ["Subtype"] = PdfVal.Name(mime),
            ["Params"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Size"] = PdfVal.Int(size) })
        }, filePath, compress));

    private static PdfIndirectRef EnsureThreeDStream(RichMediaObjectInfo obj, PdfIncrementalUpdater updater)
    {
        if (string.IsNullOrEmpty(obj.SourceFilePath) && obj.MediaStreamObjectNumber is int prev && updater.Object(prev) != null)
            return new PdfIndirectRef(prev, 0);

        var fmt = (obj.ModelFormat ?? (obj.MimeType.Contains("prc") ? "prc" : "u3d")).ToLowerInvariant();
        var dict = new Dictionary<string, PdfVal>
        {
            ["Type"] = PdfVal.Name("3D"), ["Subtype"] = PdfVal.Name(fmt == "prc" ? "PRC" : "U3D")
        };
        if (!string.IsNullOrEmpty(obj.SourceFilePath))
            return updater.AddObject(PdfVal.FileStream(dict, obj.SourceFilePath!, compress: true));

        if (obj.MediaStreamObjectNumber is int prevFallback)
        {
            var rawData = updater.DecodedStreamBytes(prevFallback) ?? Array.Empty<byte>();
            return updater.AddObject(PdfVal.Stream(dict, rawData, compress: true));
        }
        throw new InvalidDataException("缺少 3D 模型文件");
    }

    private static void CollectNameTreeEntries(
        Dictionary<string, PdfVal> nodeDict,
        PdfIncrementalUpdater updater,
        List<(string Key, PdfVal Val)> output,
        int depth = 0)
    {
        if (depth > 32) return;
        if (updater.ResolvedArray(nodeDict.GetValueOrDefault("Names")) is { } leafNames)
        {
            for (int i = 0; i + 1 < leafNames.Count; i += 2)
            {
                if (leafNames[i].AsString is { } k) output.Add((k, leafNames[i + 1]));
            }
        }
        if (updater.ResolvedArray(nodeDict.GetValueOrDefault("Kids")) is { } kids)
        {
            foreach (var kid in kids)
            {
                if (updater.ResolvedDict(kid) is { } kidDict)
                {
                    CollectNameTreeEntries(kidDict, updater, output, depth + 1);
                }
            }
        }
    }

    private static void WriteEmbeddedFilesNameTree(
        PdfIncrementalUpdater updater,
        Func<List<(string Key, PdfVal Val)>, List<(string Key, PdfVal Val)>> transform,
        bool createIfMissing)
    {
        var rawCat = updater.ResolvedObject(updater.RootRef.Number)?.AsDict;
        if (rawCat == null) return;
        var cat = new Dictionary<string, PdfVal>(rawCat, StringComparer.Ordinal);

        var namesVal = cat.GetValueOrDefault("Names");
        var namesDictRaw = updater.ResolvedDict(namesVal);
        if (namesDictRaw == null && !createIfMissing) return;
        var names = new Dictionary<string, PdfVal>(namesDictRaw ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);

        var efVal = names.GetValueOrDefault("EmbeddedFiles");
        var efDictRaw = updater.ResolvedDict(efVal);
        if (efDictRaw == null && !createIfMissing) return;
        var efTree = new Dictionary<string, PdfVal>(efDictRaw ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);

        var existingPairs = new List<(string Key, PdfVal Val)>();
        CollectNameTreeEntries(efTree, updater, existingPairs);
        var updatedPairs = transform(existingPairs)
            .OrderBy(p => p.Key, StringComparer.Ordinal)
            .ToList();

        var arr = new List<PdfVal>(updatedPairs.Count * 2);
        foreach (var (k, v) in updatedPairs)
        {
            arr.Add(PdfVal.Str(k));
            arr.Add(v);
        }

        efTree["Names"] = PdfVal.Arr(arr);
        efTree.Remove("Kids");
        efTree.Remove("Limits");

        if (efVal is { Kind: PdfVal.ValKind.Ref } efRef)
        {
            updater.SetObject(efRef.RefValue.Number, PdfVal.Dict(efTree));
            return;
        }

        names["EmbeddedFiles"] = PdfVal.Dict(efTree);
        if (namesVal is { Kind: PdfVal.ValKind.Ref } namesRef)
        {
            updater.SetObject(namesRef.RefValue.Number, PdfVal.Dict(names));
            return;
        }

        cat["Names"] = PdfVal.Dict(names);
        updater.SetObject(updater.RootRef.Number, PdfVal.Dict(cat));
    }

    private static void RegisterEmbeddedFileInCatalogNames(PdfIncrementalUpdater updater, string name, PdfIndirectRef filespecRef)
    {
        WriteEmbeddedFilesNameTree(updater, existing =>
        {
            var dict = new Dictionary<string, PdfVal>(StringComparer.Ordinal);
            foreach (var (k, v) in existing) dict[k] = v;
            dict[name] = PdfVal.Ref(filespecRef.Number);
            return dict.Select(kv => (kv.Key, kv.Value)).ToList();
        }, createIfMissing: true);
    }

    private static void PruneUnreferencedEmbeddedFiles(
        PdfIncrementalUpdater updater,
        HashSet<string> removedNames,
        HashSet<string> stillReferenced)
    {
        var toDrop = removedNames.Where(n => !stillReferenced.Contains(n)).ToHashSet(StringComparer.Ordinal);
        if (toDrop.Count == 0) return;
        WriteEmbeddedFilesNameTree(updater, existing =>
            existing.Where(p => !toDrop.Contains(p.Key)).ToList(),
            createIfMissing: false);
    }

    private static PdfVal? TryResolveFileSpecRef(Dictionary<string, PdfVal> annotDict, PdfIncrementalUpdater updater)
    {
        if (annotDict.TryGetValue("FS", out var directFs) && updater.ResolvedDict(directFs) != null)
            return directFs;

        var actions = new List<PdfVal>();
        if (annotDict.TryGetValue("A", out var av)) actions.Add(av);
        var aa = updater.ResolvedDict(annotDict.GetValueOrDefault("AA"));
        if (aa != null) actions.AddRange(aa.Values);

        PdfVal? FindRenditionFileSpec(PdfVal? rVal, int depth)
        {
            if (rVal == null || depth >= 6) return null;
            var r = updater.ResolvedDict(rVal);
            if (r == null) return null;
            if (r.GetValueOrDefault("S")?.AsName == "SR")
            {
                foreach (var sub in updater.ResolvedArray(r.GetValueOrDefault("R")) ?? new List<PdfVal>())
                {
                    var found = FindRenditionFileSpec(sub, depth + 1);
                    if (found != null) return found;
                }
                return null;
            }
            var clip = updater.ResolvedDict(r.GetValueOrDefault("C"));
            if (clip == null || clip.GetValueOrDefault("S")?.AsName != "MCD") return null;
            var dVal = clip.GetValueOrDefault("D");
            var dDict = updater.ResolvedDict(dVal);
            if (dDict != null && (dDict.GetValueOrDefault("Type")?.AsName == "Filespec" || dDict.ContainsKey("EF")))
                return dVal;
            return null;
        }

        foreach (var aVal in actions)
        {
            var act = updater.ResolvedDict(aVal);
            if (act == null || act.GetValueOrDefault("S")?.AsName != "Rendition") continue;
            var fs = FindRenditionFileSpec(act.GetValueOrDefault("R"), 0);
            if (fs != null) return fs;
        }

        var content = updater.ResolvedDict(annotDict.GetValueOrDefault("RichMediaContent"));
        var cfgs = content != null ? updater.ResolvedArray(content.GetValueOrDefault("Configurations")) : null;
        if (cfgs != null)
        {
            foreach (var cfgVal in cfgs)
            {
                var cfg = updater.ResolvedDict(cfgVal);
                var insts = cfg != null ? updater.ResolvedArray(cfg.GetValueOrDefault("Instances")) : null;
                if (insts == null) continue;
                foreach (var instVal in insts)
                {
                    var inst = updater.ResolvedDict(instVal);
                    var assetVal = inst?.GetValueOrDefault("Asset");
                    if (assetVal != null && updater.ResolvedDict(assetVal) != null) return assetVal;
                }
            }
        }
        return null;
    }

    private static void ApplyButtonAction(Dictionary<string, PdfVal> d, RichMediaObjectInfo obj,
        Dictionary<string, PdfIndirectRef> idToRef, PdfIncrementalUpdater updater, List<PdfIndirectRef> pageRefs)
    {
        // 统一解析 TargetMediaId 指向的批注引用
        PdfIndirectRef? ResolveTargetRef(bool preferFileAttachment = false)
        {
            if (!string.IsNullOrEmpty(obj.TargetMediaId) && idToRef.TryGetValue(obj.TargetMediaId!, out var r)) return r;
            if (preferFileAttachment)
            {
                foreach (var kv in idToRef)
                {
                    var ad = updater.Object(kv.Value.Number)?.AsDict;
                    if (ad?.GetValueOrDefault("Subtype")?.AsName == "FileAttachment") return kv.Value;
                }
            }
            foreach (var kv in idToRef)
            {
                var ad = updater.Object(kv.Value.Number)?.AsDict;
                var sub = ad?.GetValueOrDefault("Subtype")?.AsName;
                if (sub is "Screen" or "RichMedia" or "FileAttachment") return kv.Value;
            }
            return null;
        }

        switch (obj.ButtonAction)
        {
            case RichMediaButtonAction.None:
                d.Remove("A");
                break;
            case RichMediaButtonAction.OpenUrl:
            {
                var raw = (obj.TargetUrl ?? "").Trim();
                if (string.IsNullOrEmpty(raw))
                {
                    d.Remove("A");
                    break;
                }
                var candidate = (!raw.Contains(':') && !raw.Contains('\\') && !raw.Any(char.IsWhiteSpace))
                    ? "https://" + raw
                    : raw;
                if (!IsSafeExternalUrl(candidate, out var safeUrl))
                {
                    d.Remove("A");
                    break;
                }
                d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("URI"), ["URI"] = PdfVal.Str(safeUrl)
                })).Number);
                break;
            }
            case RichMediaButtonAction.GoToPage:
            {
                if (pageRefs.Count == 0) break;
                var idx = Math.Clamp(obj.TargetPageIndex, 0, pageRefs.Count - 1);
                d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("GoTo"),
                    ["D"] = PdfVal.Arr(new PdfVal[] { PdfVal.Ref(pageRefs[idx].Number), PdfVal.Name("XYZ"), PdfVal.Null, PdfVal.Null, PdfVal.Null })
                })).Number);
                break;
            }
            case RichMediaButtonAction.PlayMedia:
            case RichMediaButtonAction.PauseMedia:
            case RichMediaButtonAction.StopMedia:
            {
                var targetRef = ResolveTargetRef();
                if (!targetRef.HasValue) break;
                var tDict = updater.Object(targetRef.Value.Number)?.AsDict;
                var targetAction = tDict != null ? updater.ResolvedDict(tDict.GetValueOrDefault("A")) : null;
                var rVal = targetAction?.GetValueOrDefault("R");
                if (rVal != null)
                {
                    var op = obj.ButtonAction == RichMediaButtonAction.StopMedia ? 1 : (obj.ButtonAction == RichMediaButtonAction.PauseMedia ? 2 : 4);
                    var actDict = new Dictionary<string, PdfVal>
                    {
                        ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(op),
                        ["AN"] = PdfVal.Ref(targetRef.Value.Number)
                    };
                    if (op == 4) actDict["R"] = rVal;
                    d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(actDict)).Number);
                }
                break;
            }
            case RichMediaButtonAction.OpenFile:
            {
                var targetRef = ResolveTargetRef(preferFileAttachment: true);
                if (!targetRef.HasValue) break;
                var tDict = updater.Object(targetRef.Value.Number)?.AsDict;
                var fs = tDict != null ? TryResolveFileSpecRef(tDict, updater) : null;
                if (fs != null)
                {
                    d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Launch"), ["F"] = fs, ["NewWindow"] = PdfVal.Bool(true)
                    })).Number);
                }
                break;
            }
        }
    }

    // MARK: - 媒体提取

    public static string MaterializePlayableFile(RichMediaObjectInfo obj, string pdfPath, string? password = null)
    {
        if (!string.IsNullOrEmpty(obj.SourceFilePath) && File.Exists(obj.SourceFilePath)) return obj.SourceFilePath!;

        string? tempDecrypted = null;
        try
        {
            var workingPath = pdfPath;
            if (PdfRenderService.CheckEncryptionStatus(pdfPath).IsEncrypted)
            {
                tempDecrypted = DecryptToTempPdf(pdfPath, password);
                workingPath = tempDecrypted;
            }

            using var updater = new PdfIncrementalUpdater(workingPath);
            var tmpDir = Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay");
            Directory.CreateDirectory(tmpDir);

            // 若解密后对象号变化，或调用方未带 stream 号，按 ID 回查最新对象号
            var streamObjNum = obj.MediaStreamObjectNumber;
            if (tempDecrypted != null || !streamObjNum.HasValue || updater.Object(streamObjNum.Value) is not { IsStream: true })
            {
                var found = ListObjects(updater).FirstOrDefault(o => o.Id == obj.Id);
                if (found?.MediaStreamObjectNumber is int refreshedNum) streamObjNum = refreshedNum;
            }

            if (obj.Kind == RichMediaKind.Sound && obj.SoundSampleRate.HasValue && streamObjNum is int pcmNum)
            {
                var pcm = updater.DecodedStreamBytes(pcmNum);
                if (pcm != null)
                {
                    var wavOut = Path.Combine(tmpDir, $"{Guid.NewGuid():N}.wav");
                    File.WriteAllBytes(wavOut, WrapPcmInWav(pcm, obj.SoundSampleRate.Value, obj.SoundChannels ?? 1, obj.SoundBitsPerSample ?? 8, obj.SoundEncoding));
                    return wavOut;
                }
            }

            if (streamObjNum is int streamNum && updater.Object(streamNum) is { IsStream: true })
            {
                var rawLeaf = Path.GetFileName(string.IsNullOrEmpty(obj.FileName) ? "media" : obj.FileName);
                var clean = SanitizeFileName(string.IsNullOrEmpty(rawLeaf) ? "media" : rawLeaf);
                var ext = Path.GetExtension(clean);
                if (!IsSafeMediaExtension(ext)) ext = DefaultExtensionForMime(obj.MimeType, obj.Kind);
                var baseName = Path.GetFileNameWithoutExtension(clean).Trim('.', ' ');
                if (string.IsNullOrEmpty(baseName)) baseName = "media";
                if (baseName.Length > 64) baseName = baseName[..64];
                var fi = new FileInfo(workingPath);
                var streamLen = updater.StreamByteLength(streamNum) ?? obj.FileSize;
                var hashBytes = System.Security.Cryptography.SHA256.HashData(
                    Encoding.UTF8.GetBytes($"{fi.Name}|{fi.Length}|{fi.LastWriteTimeUtc.Ticks}|{streamNum}|{streamLen}|{obj.Id}"));
                var tag = Convert.ToHexString(hashBytes.AsSpan(0, 6)).ToLowerInvariant();
                var outPath = Path.Combine(tmpDir, $"{tag}_{baseName}{ext}");
                if (!File.Exists(outPath) || new FileInfo(outPath).Length == 0)
                {
                    var partPath = outPath + ".part-" + Guid.NewGuid().ToString("N")[..6];
                    try
                    {
                        using (var outFs = new FileStream(partPath, FileMode.Create, FileAccess.Write, FileShare.None, 65536))
                        {
                            if (!updater.CopyDecodedStreamTo(streamNum, outFs))
                                throw new InvalidDataException("无法解码或导出内嵌媒体流。");
                        }
                        File.Move(partPath, outPath, overwrite: true);
                    }
                    finally
                    {
                        if (File.Exists(partPath)) { try { File.Delete(partPath); } catch { } }
                    }
                }
                return outPath;
            }
            throw new FileNotFoundException("无法从 PDF 中提取该富媒体的嵌入文件（若尚未点应用修改，请先应用修改）。");
        }
        finally
        {
            if (tempDecrypted != null) { try { File.Delete(tempDecrypted); } catch { } }
        }
    }

    public static string MaterializeStreamByObjectNumber(int streamObjNumber, string extension, string pdfPath)
    {
        using var updater = new PdfIncrementalUpdater(pdfPath);
        var tmpDir = Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay");
        Directory.CreateDirectory(tmpDir);
        var safeExt = IsSafeMediaExtension(extension)
            ? (extension.Trim().StartsWith('.') ? extension.Trim() : "." + extension.Trim())
            : ".bin";
        var outPath = Path.Combine(tmpDir, $"stream_{streamObjNumber}_{Guid.NewGuid().ToString("N")[..6]}{safeExt}");
        using (var outFs = new FileStream(outPath, FileMode.Create, FileAccess.Write, FileShare.None, 65536))
        {
            if (!updater.CopyDecodedStreamTo(streamObjNumber, outFs))
                throw new InvalidDataException("无法解码指定流");
        }
        return outPath;
    }

    private static byte[] WrapPcmInWav(byte[] pcm, int sampleRate, int channels, int bits, string? encoding = null)
    {
        using var ms = new MemoryStream();
        void WStr(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        void W32(uint v) => ms.Write(BitConverter.GetBytes(v));
        void W16(ushort v) => ms.Write(BitConverter.GetBytes(v));

        var enc = string.IsNullOrWhiteSpace(encoding) ? "Raw" : encoding.Trim();
        ushort fmtTag = 1; // PCM
        var effectiveBits = bits;
        if (enc.Equals("muLaw", StringComparison.OrdinalIgnoreCase))
        {
            fmtTag = 7;
            effectiveBits = 8;
        }
        else if (enc.Equals("ALaw", StringComparison.OrdinalIgnoreCase))
        {
            fmtTag = 6;
            effectiveBits = 8;
        }

        var ch = Math.Max(1, channels);
        var sr = Math.Max(1, sampleRate);
        var blockAlign = (ushort)Math.Max(1, ch * effectiveBits / 8);
        WStr("RIFF"); W32((uint)(36 + pcm.Length)); WStr("WAVE");
        WStr("fmt "); W32(16); W16(fmtTag); W16((ushort)ch);
        W32((uint)sr); W32((uint)(sr * blockAlign)); W16(blockAlign); W16((ushort)effectiveBits);
        WStr("data"); W32((uint)pcm.Length);

        if (fmtTag != 1)
        {
            ms.Write(pcm, 0, pcm.Length);
        }
        else if (effectiveBits == 16)
        {
            var isUnsigned = enc.Equals("Raw", StringComparison.OrdinalIgnoreCase);
            for (int i = 0; i + 1 < pcm.Length; i += 2)
            {
                var hi = isUnsigned ? (byte)(pcm[i] ^ 0x80) : pcm[i];
                ms.WriteByte(pcm[i + 1]);
                ms.WriteByte(hi);
            }
            if (pcm.Length % 2 == 1) ms.WriteByte(pcm[^1]);
        }
        else if (effectiveBits == 8 && enc.Equals("Signed", StringComparison.OrdinalIgnoreCase))
        {
            for (int i = 0; i < pcm.Length; i++) ms.WriteByte((byte)(pcm[i] ^ 0x80));
        }
        else
        {
            ms.Write(pcm, 0, pcm.Length);
        }
        return ms.ToArray();
    }

    private static string SanitizeFileName(string s)
    {
        foreach (var c in Path.GetInvalidFileNameChars()) s = s.Replace(c, '_');
        return s;
    }

    private static string DefaultExtensionForMime(string mime, RichMediaKind kind) => mime.ToLowerInvariant() switch
    {
        "video/mp4" => ".mp4",
        "video/quicktime" => ".mov",
        "video/webm" => ".webm",
        "audio/mpeg" => ".mp3",
        "audio/wav" or "audio/x-wav" => ".wav",
        "audio/mp4" or "audio/aac" => ".m4a",
        "audio/ogg" => ".ogg",
        "audio/flac" => ".flac",
        "model/u3d" => ".u3d",
        "model/prc" => ".prc",
        _ => kind == RichMediaKind.ThreeD ? ".u3d" : (kind == RichMediaKind.Sound ? ".mp3" : ".mp4")
    };

    /// <summary>解析文件中所有带 RichMedia / Screen / 3D / Sound / 按钮的列表（供测试或快速查询）。</summary>
    public static bool HasEmbeddedRichMedia(string path)
    {
        try { return ListObjects(path).Count > 0; } catch { return false; }
    }
}
