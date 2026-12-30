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
/// - 视频/声音：/Screen 批注（/A Rendition + /MR + /MCD + FileSpec /EF EmbeddedFile）+ RichMediaContent；
/// - 3D：/Subtype /3D + /3DD（/Type /3D、/Subtype /U3D 或 /PRC）+ /3DA；
/// - 按钮：/Widget + /FT /Btn + /Ff 65536 pushbutton + 矢量外观流 + 动作（Rendition/URI/GoTo/Launch）；
/// - 坐标约定：RichMediaObjectInfo 的 X/Y/Width/Height 为「显示坐标 pt、左下角原点」（已应用 /Rotate 与 MediaBox 归一化）。
/// </summary>
public static class PdfRichMediaService
{
    public const long MaxEmbeddedFileBytes = 512L * 1024 * 1024;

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
            var mediaBox = updater.InheritedPageValue(pageRef, "MediaBox")?.AsArray
                ?? updater.InheritedPageValue(pageRef, "CropBox")?.AsArray;
            double minX = 0, minY = 0, w = 612, h = 792;
            if (mediaBox != null && mediaBox.Count == 4)
            {
                var vals = mediaBox.Select(ToDouble).ToArray();
                minX = Math.Min(vals[0], vals[2]); minY = Math.Min(vals[1], vals[3]);
                w = Math.Abs(vals[2] - vals[0]); h = Math.Abs(vals[3] - vals[1]);
            }
            var rotVal = updater.InheritedPageValue(pageRef, "Rotate")?.AsInt ?? 0;
            var rot = (((int)rotVal % 360) + 360) % 360;
            rot = (rot / 90) * 90;
            return new PageGeom(minX, minY, w, h, rot);
        }

        private static double ToDouble(PdfVal v) => v.AsInt.HasValue ? v.AsInt.Value : (v.Kind == PdfVal.ValKind.Real ? v.RealValue : 0);
    }

    // MARK: - 读取富媒体对象

    public static List<RichMediaObjectInfo> ListObjects(string pdfPath, string? password = null)
    {
        var data = File.ReadAllBytes(pdfPath);
        return ListObjects(data);
    }

    public static List<RichMediaObjectInfo> ListObjects(byte[] pdfBytes)
    {
        var updater = new PdfIncrementalUpdater(pdfBytes);
        var pageRefs = updater.PageReferences();
        var result = new List<RichMediaObjectInfo>();

        for (int pIdx = 0; pIdx < pageRefs.Count; pIdx++)
        {
            var geom = PageGeom.FromPage(updater, pageRefs[pIdx]);
            foreach (var (num, dict) in CollectRawAnnotDicts(updater, pageRefs[pIdx]))
            {
                if (TryParseObject(dict, num > 0 ? num : null, pIdx, geom, updater, out var info) && info != null)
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
                var d = updater.Object(item.RefValue.Number)?.AsDict;
                if (d != null) list.Add((item.RefValue.Number, d));
            }
            else if (item.AsDict is { } d) list.Add((-1, d));
        }
        return list;
    }

    private static bool TryParseObject(Dictionary<string, PdfVal> dict, int? annotNum, int pageIndex, PageGeom geom,
        PdfIncrementalUpdater updater, out RichMediaObjectInfo? info)
    {
        info = null;
        var subtype = dict.GetValueOrDefault("Subtype")?.AsName ?? "";
        if (!new[] { "Screen", "RichMedia", "3D", "Sound", "Movie", "Widget", "FileAttachment" }.Contains(subtype)) return false;

        var rectArr = dict.GetValueOrDefault("Rect")?.AsArray;
        double rx = 0, ry = 0, rw = 100, rh = 60;
        if (rectArr != null && rectArr.Count == 4)
        {
            var ns = rectArr.Select(v => v.AsInt.HasValue ? (double)v.AsInt.Value : v.RealValue).ToArray();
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
            FillButtonAction(info, dict, updater);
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
            info.SoundBitsPerSample = sd?.GetValueOrDefault("B")?.AsInt is long b ? (int)b : 16;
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

    private static void FillButtonAction(RichMediaObjectInfo info, Dictionary<string, PdfVal> dict, PdfIncrementalUpdater updater)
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
        try
        {
            // 若源文件有密码保护，PDFsharp Modify 模式写出一个无密码副本再做增量更新（避免加密对象与新增对象加密状态冲突）
            if (password != null && HasPasswordProtection(inputPath, password))
            {
                tempDecrypted = Path.Combine(Path.GetTempPath(), $"gerbee-rm-dec-{Guid.NewGuid():N}.pdf");
                using var doc = PdfDocumentOperations.OpenPdfSharp(inputPath, PdfSharp.Pdf.IO.PdfDocumentOpenMode.Modify, password);
                PdfDocumentOperations.SaveAtomically(doc, tempDecrypted);
                workingInput = tempDecrypted;
            }

            var updater = new PdfIncrementalUpdater(File.ReadAllBytes(workingInput));
            var pageRefs = updater.PageReferences();
            var pageCount = pageRefs.Count;
            if (pageCount == 0) throw new InvalidOperationException("PDF 没有页面");

            var idToRef = new Dictionary<string, PdfIndirectRef>(StringComparer.Ordinal);
            var pendingSelfActions = new List<(int AnnotNum, int ActionNum)>();
            var pendingButtons = new List<(int AnnotNum, RichMediaObjectInfo Obj)>();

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
                    var nm = dict.GetValueOrDefault("NM")?.AsString ?? "";
                    if (!targetIds.Contains(nm))
                    {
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
                    if (num > 0 && dict.GetValueOrDefault("NM")?.AsString is { } nm && !idToRef.ContainsKey(nm))
                        idToRef[nm] = new PdfIndirectRef(num, 0);
                }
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

            var tmpOut = outputPath + ".tmp-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pdf";
            updater.WriteIncremental(tmpOut, "1.7");
            // 校验可被 PDFsharp 或基本结构解析（无需 PDFium）
            _ = new PdfIncrementalUpdater(File.ReadAllBytes(tmpOut)).PageReferences();
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);
            File.Move(tmpOut, outputPath, overwrite: true);

            return ListObjects(File.ReadAllBytes(outputPath));
        }
        finally
        {
            if (tempDecrypted != null) { try { File.Delete(tempDecrypted); } catch { } }
        }
    }

    private static bool HasPasswordProtection(string path, string password)
    {
        try
        {
            using var doc = PdfDocumentOperations.OpenPdfSharp(path, PdfSharp.Pdf.IO.PdfDocumentOpenMode.Import, password);
            return true;
        }
        catch (PdfPasswordRequiredException) { throw; }
        catch (PdfWrongPasswordException) { throw; }
        catch (PdfSharp.Pdf.IO.PdfReaderException)
        {
            // 若实际未加密不会走到这里；若是权限密码错误则透传
            throw;
        }
        catch
        {
            return false;
        }
    }

    private static bool IsRichManagedAnnotation(Dictionary<string, PdfVal> dict)
    {
        if (dict.ContainsKey("GerbeeKind") || dict.GetValueOrDefault("GerbeeButton")?.AsBool == true) return true;
        var st = dict.GetValueOrDefault("Subtype")?.AsName ?? "";
        return st is "Screen" or "RichMedia" or "3D" or "Movie" or "Sound";
    }

    private static void RemoveFromAcroFormFields(PdfIncrementalUpdater updater, PdfIndirectRef widgetRef)
    {
        var cat = updater.Object(updater.RootRef.Number)?.AsDict;
        if (cat == null) return;
        if (cat.GetValueOrDefault("AcroForm") is { Kind: PdfVal.ValKind.Ref } ar)
        {
            if (updater.Object(ar.RefValue.Number)?.AsDict is { } af)
            {
                var fields = updater.ResolvedArray(af.GetValueOrDefault("Fields"))?.Where(f => f.Kind != PdfVal.ValKind.Ref || f.RefValue != widgetRef).ToList() ?? new List<PdfVal>();
                af["Fields"] = PdfVal.Arr(fields);
                updater.SetObject(ar.RefValue.Number, PdfVal.Dict(af));
            }
        }
        else if (cat.GetValueOrDefault("AcroForm")?.AsDict is { } af2)
        {
            var fields = updater.ResolvedArray(af2.GetValueOrDefault("Fields"))?.Where(f => f.Kind != PdfVal.ValKind.Ref || f.RefValue != widgetRef).ToList() ?? new List<PdfVal>();
            af2["Fields"] = PdfVal.Arr(fields);
            cat["AcroForm"] = PdfVal.Dict(af2);
            updater.SetObject(updater.RootRef.Number, PdfVal.Dict(cat));
        }
    }

    private static void RegisterInAcroFormFields(PdfIncrementalUpdater updater, PdfIndirectRef widgetRef)
    {
        var cat = new Dictionary<string, PdfVal>(updater.Object(updater.RootRef.Number)?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
        if (cat.GetValueOrDefault("AcroForm") is { Kind: PdfVal.ValKind.Ref } ar && updater.Object(ar.RefValue.Number)?.AsDict is { } afRef)
        {
            var fields = (updater.ResolvedArray(afRef.GetValueOrDefault("Fields")) ?? new List<PdfVal>()).ToList();
            if (!fields.Any(f => f.Kind == PdfVal.ValKind.Ref && f.RefValue == widgetRef)) fields.Add(PdfVal.Ref(widgetRef.Number));
            afRef["Fields"] = PdfVal.Arr(fields);
            updater.SetObject(ar.RefValue.Number, PdfVal.Dict(afRef));
            return;
        }
        var af = new Dictionary<string, PdfVal>(cat.GetValueOrDefault("AcroForm")?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
        var fArr = (updater.ResolvedArray(af.GetValueOrDefault("Fields")) ?? new List<PdfVal>()).ToList();
        if (!fArr.Any(f => f.Kind == PdfVal.ValKind.Ref && f.RefValue == widgetRef)) fArr.Add(PdfVal.Ref(widgetRef.Number));
        af["Fields"] = PdfVal.Arr(fArr);
        af.TryAdd("DR", PdfVal.Dict(new Dictionary<string, PdfVal>
        {
            ["Font"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Helv"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Type"] = PdfVal.Name("Font"), ["Subtype"] = PdfVal.Name("Type1"), ["BaseFont"] = PdfVal.Name("Helvetica") }) })
        }));
        af.TryAdd("DA", PdfVal.Str("0 g"));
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

        var apRef = BuildAppearanceStreamRef(obj, pw, ph, updater);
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
                var fname = !string.IsNullOrEmpty(obj.FileName) ? obj.FileName : (obj.Kind == RichMediaKind.Sound ? "audio.mp3" : "video.mp4");
                var mime = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fname, obj.Kind) : obj.MimeType;
                var title = string.IsNullOrEmpty(obj.Title) ? Path.GetFileNameWithoutExtension(fname) : obj.Title;

                var (fsRef, _) = EnsureEmbeddedMediaFileSpec(obj, updater);
                var clipRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["S"] = PdfVal.Name("MCD"), ["N"] = PdfVal.Str(title), ["CT"] = PdfVal.Str(mime), ["D"] = PdfVal.Ref(fsRef.Number)
                }));
                var renditionRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["S"] = PdfVal.Name("MR"), ["N"] = PdfVal.Str(title), ["C"] = PdfVal.Ref(clipRef.Number),
                    ["P"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["MH"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["V"] = PdfVal.Int(100) }) })
                }));
                var actRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(0), ["R"] = PdfVal.Ref(renditionRef.Number)
                }));
                selfActionNum = actRef.Number;

                d["Subtype"] = PdfVal.Name("Screen");
                d["T"] = PdfVal.Str(title);
                d["A"] = PdfVal.Ref(actRef.Number);
                if (obj.AutoActivate)
                {
                    d["AA"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["PV"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(0), ["R"] = PdfVal.Ref(renditionRef.Number) }),
                        ["PI"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(1), ["R"] = PdfVal.Ref(renditionRef.Number) })
                    });
                }
                d["RichMediaContent"] = PdfVal.Ref(BuildRichMediaContent(fsRef, obj.Kind == RichMediaKind.Sound ? "Sound" : "Video", obj.Kind == RichMediaKind.Sound ? "Sound" : "Video", updater).Number);
                d["RichMediaSettings"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Activation"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Condition"] = PdfVal.Name(obj.AutoActivate ? "PV" : "XA") }),
                    ["Deactivation"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Condition"] = PdfVal.Name("PI") })
                });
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
                d["Subtype"] = PdfVal.Name("Widget");
                d["FT"] = PdfVal.Name("Btn");
                d["Ff"] = PdfVal.Int(65536);
                d["T"] = PdfVal.Str(obj.Title);
                d["TU"] = PdfVal.Str(obj.Title);
                d["MK"] = PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["CA"] = PdfVal.Str(obj.Title),
                    ["BG"] = PdfVal.Arr(new[] { PdfVal.Real(r), PdfVal.Real(g), PdfVal.Real(b) })
                });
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

    private static PdfIndirectRef BuildAppearanceStreamRef(RichMediaObjectInfo obj, double w, double h, PdfIncrementalUpdater updater)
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

        var dict = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("XObject"), ["Subtype"] = PdfVal.Name("Form"),
            ["BBox"] = PdfVal.Arr(new[] { PdfVal.Int(0), PdfVal.Int(0), PdfVal.Real(Math.Max(1, w)), PdfVal.Real(Math.Max(1, h)) }),
            ["Matrix"] = PdfVal.Arr(new[] { PdfVal.Int(1), PdfVal.Int(0), PdfVal.Int(0), PdfVal.Int(1), PdfVal.Int(0), PdfVal.Int(0) }),
            ["Resources"] = PdfVal.Dict(resources)
        };
        return updater.AddObject(PdfVal.Stream(dict, content, compress: true));
    }

    private static PdfIndirectRef BuildRichMediaContent(PdfIndirectRef filespecRef, string instanceSubtype, string configSubtype, PdfIncrementalUpdater updater)
    {
        var instRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
        {
            ["Type"] = PdfVal.Name("RichMediaInstance"), ["Subtype"] = PdfVal.Name(instanceSubtype), ["Asset"] = PdfVal.Ref(filespecRef.Number)
        }));
        var cfgRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
        {
            ["Type"] = PdfVal.Name("RichMediaConfiguration"), ["Subtype"] = PdfVal.Name(configSubtype),
            ["Name"] = PdfVal.Str("Default"), ["Instances"] = PdfVal.Arr(new[] { PdfVal.Ref(instRef.Number) })
        }));
        return updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
        {
            ["Type"] = PdfVal.Name("RichMediaContent"),
            ["Configurations"] = PdfVal.Arr(new[] { PdfVal.Ref(cfgRef.Number) }),
            ["Assets"] = PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["Names"] = PdfVal.Arr(new[] { PdfVal.Str($"gerbee-asset-{filespecRef.Number}"), PdfVal.Ref(filespecRef.Number) })
            })
        }));
    }

    private static (PdfIndirectRef FilespecRef, int StreamNum) EnsureEmbeddedMediaFileSpec(RichMediaObjectInfo obj, PdfIncrementalUpdater updater)
    {
        // 若已有嵌入流且未更换本地源文件，直接复用旧流（移动/缩放绝不重复嵌入大视频！）
        if (string.IsNullOrEmpty(obj.SourceFilePath) && obj.MediaStreamObjectNumber is int prev && updater.Object(prev) is { Kind: PdfVal.ValKind.Stream } prevStream)
        {
            var fnamePrev = string.IsNullOrEmpty(obj.FileName) ? "media.bin" : obj.FileName;
            var fsPrev = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
            {
                ["Type"] = PdfVal.Name("Filespec"), ["F"] = PdfVal.Str(fnamePrev), ["UF"] = PdfVal.Str(fnamePrev),
                ["EF"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F"] = PdfVal.Ref(prev), ["UF"] = PdfVal.Ref(prev) })
            }));
            return (fsPrev, prev);
        }

        byte[] rawData;
        if (!string.IsNullOrEmpty(obj.SourceFilePath))
        {
            var info = new FileInfo(obj.SourceFilePath!);
            if (!info.Exists) throw new FileNotFoundException("找不到待嵌入的媒体文件", obj.SourceFilePath);
            if (info.Length > MaxEmbeddedFileBytes) throw new InvalidOperationException($"文件过大（{info.Length / 1024.0 / 1024.0:F1} MB），单文件上限为 512 MB。");
            rawData = File.ReadAllBytes(obj.SourceFilePath!);
        }
        else if (obj.MediaStreamObjectNumber is int sNum)
        {
            rawData = updater.DecodedStreamBytes(sNum) ?? throw new InvalidDataException("无法解码原有内嵌媒体流");
        }
        else
        {
            throw new InvalidDataException("缺少内嵌媒体数据");
        }

        var fname = !string.IsNullOrEmpty(obj.FileName) ? obj.FileName : (obj.SourceFilePath != null ? Path.GetFileName(obj.SourceFilePath!) : "media.bin");
        var mime = string.IsNullOrEmpty(obj.MimeType) ? MimeTypeFor(fname, obj.Kind) : obj.MimeType;
        var mimeName = mime.Replace("/", "#2F");
        var isCompressible = !new[] { ".mp4", ".mp3", ".m4a", ".aac", ".mov", ".m4v", ".webm", ".ogg", ".flac", ".jpg", ".jpeg" }.Contains(Path.GetExtension(fname).ToLowerInvariant());

        var sRef = updater.AddObject(PdfVal.Stream(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("EmbeddedFile"),
            ["Subtype"] = PdfVal.Name(mimeName),
            ["Params"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Size"] = PdfVal.Int(rawData.Length) })
        }, rawData, compress: isCompressible));

        var fsRef = updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Type"] = PdfVal.Name("Filespec"),
            ["F"] = PdfVal.Str(fname), ["UF"] = PdfVal.Str(fname),
            ["Desc"] = PdfVal.Str("Embedded media via GerbeePDF"),
            ["EF"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["F"] = PdfVal.Ref(sRef.Number), ["UF"] = PdfVal.Ref(sRef.Number) })
        }));
        RegisterEmbeddedFileInCatalogNames(updater, fname, fsRef);
        return (fsRef, sRef.Number);
    }

    private static PdfIndirectRef EnsureThreeDStream(RichMediaObjectInfo obj, PdfIncrementalUpdater updater)
    {
        if (string.IsNullOrEmpty(obj.SourceFilePath) && obj.MediaStreamObjectNumber is int prev && updater.Object(prev) != null)
            return new PdfIndirectRef(prev, 0);

        byte[] rawData;
        if (!string.IsNullOrEmpty(obj.SourceFilePath)) rawData = File.ReadAllBytes(obj.SourceFilePath!);
        else if (obj.MediaStreamObjectNumber is int prevFallback) rawData = updater.DecodedStreamBytes(prevFallback) ?? Array.Empty<byte>();
        else throw new InvalidDataException("缺少 3D 模型文件");

        var fmt = (obj.ModelFormat ?? (obj.MimeType.Contains("prc") ? "prc" : "u3d")).ToLowerInvariant();
        return updater.AddObject(PdfVal.Stream(new Dictionary<string, PdfVal>
        {
            ["Type"] = PdfVal.Name("3D"), ["Subtype"] = PdfVal.Name(fmt == "prc" ? "PRC" : "U3D")
        }, rawData, compress: true));
    }

    private static void RegisterEmbeddedFileInCatalogNames(PdfIncrementalUpdater updater, string name, PdfIndirectRef filespecRef)
    {
        var cat = new Dictionary<string, PdfVal>(updater.Object(updater.RootRef.Number)?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
        var names = new Dictionary<string, PdfVal>(cat.GetValueOrDefault("Names")?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
        var efTree = new Dictionary<string, PdfVal>(names.GetValueOrDefault("EmbeddedFiles")?.AsDict ?? new Dictionary<string, PdfVal>(), StringComparer.Ordinal);
        var dictPairs = new List<(string Key, PdfVal Val)>();
        var existing = efTree.GetValueOrDefault("Names")?.AsArray;
        if (existing != null)
        {
            for (int i = 0; i + 1 < existing.Count; i += 2)
            {
                if (existing[i].AsString is { } k && k != name) dictPairs.Add((k, existing[i + 1]));
            }
        }
        dictPairs.Add((name, PdfVal.Ref(filespecRef.Number)));
        dictPairs = dictPairs.OrderBy(p => p.Key, StringComparer.Ordinal).ToList();
        var arr = new List<PdfVal>();
        foreach (var (k, v) in dictPairs) { arr.Add(PdfVal.Str(k)); arr.Add(v); }
        efTree["Names"] = PdfVal.Arr(arr);
        efTree.Remove("Kids");
        names["EmbeddedFiles"] = PdfVal.Dict(efTree);
        cat["Names"] = PdfVal.Dict(names);
        updater.SetObject(updater.RootRef.Number, PdfVal.Dict(cat));
    }

    private static void ApplyButtonAction(Dictionary<string, PdfVal> d, RichMediaObjectInfo obj,
        Dictionary<string, PdfIndirectRef> idToRef, PdfIncrementalUpdater updater, List<PdfIndirectRef> pageRefs)
    {
        // 统一解析 TargetMediaId 指向的批注引用
        PdfIndirectRef? ResolveTargetRef()
        {
            if (!string.IsNullOrEmpty(obj.TargetMediaId) && idToRef.TryGetValue(obj.TargetMediaId!, out var r)) return r;
            // 自动选第一个媒体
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
                if (string.IsNullOrEmpty(raw)) break;
                if (!raw.Contains("://")) raw = "https://" + raw;
                d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                {
                    ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("URI"), ["URI"] = PdfVal.Str(raw)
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
                    d["A"] = PdfVal.Ref(updater.AddObject(PdfVal.Dict(new Dictionary<string, PdfVal>
                    {
                        ["Type"] = PdfVal.Name("Action"), ["S"] = PdfVal.Name("Rendition"), ["OP"] = PdfVal.Int(op),
                        ["R"] = rVal, ["AN"] = PdfVal.Ref(targetRef.Value.Number)
                    })).Number);
                }
                break;
            }
            case RichMediaButtonAction.OpenFile:
            {
                var targetRef = ResolveTargetRef();
                if (!targetRef.HasValue) break;
                var tDict = updater.Object(targetRef.Value.Number)?.AsDict;
                if (tDict?.GetValueOrDefault("FS") is { } fs)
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

        var updater = new PdfIncrementalUpdater(File.ReadAllBytes(pdfPath));
        var tmpDir = Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay");
        Directory.CreateDirectory(tmpDir);

        if (obj.Kind == RichMediaKind.Sound && obj.SoundSampleRate.HasValue && obj.MediaStreamObjectNumber is int pcmNum)
        {
            var pcm = updater.DecodedStreamBytes(pcmNum);
            if (pcm != null)
            {
                var wavOut = Path.Combine(tmpDir, $"{Guid.NewGuid():N}.wav");
                File.WriteAllBytes(wavOut, WrapPcmInWav(pcm, obj.SoundSampleRate.Value, obj.SoundChannels ?? 1, obj.SoundBitsPerSample ?? 16));
                return wavOut;
            }
        }

        if (obj.MediaStreamObjectNumber is int streamNum)
        {
            var bytes = updater.DecodedStreamBytes(streamNum);
            if (bytes != null)
            {
                var clean = SanitizeFileName(string.IsNullOrEmpty(obj.FileName) ? "media" : obj.FileName);
                var ext = Path.GetExtension(clean);
                if (string.IsNullOrEmpty(ext)) ext = DefaultExtensionForMime(obj.MimeType, obj.Kind);
                var baseName = Path.GetFileNameWithoutExtension(clean);
                var outPath = Path.Combine(tmpDir, $"{Guid.NewGuid().ToString("N")[..8]}_{baseName}{ext}");
                File.WriteAllBytes(outPath, bytes);
                return outPath;
            }
        }
        throw new FileNotFoundException("无法从 PDF 中提取该富媒体的嵌入文件（若尚未点应用修改，请先应用修改）。");
    }

    public static string MaterializeStreamByObjectNumber(int streamObjNumber, string extension, string pdfPath)
    {
        var updater = new PdfIncrementalUpdater(File.ReadAllBytes(pdfPath));
        var bytes = updater.DecodedStreamBytes(streamObjNumber) ?? throw new InvalidDataException("无法解码指定流");
        var tmpDir = Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay");
        Directory.CreateDirectory(tmpDir);
        var outPath = Path.Combine(tmpDir, $"stream_{streamObjNumber}_{Guid.NewGuid().ToString("N")[..6]}.{extension.TrimStart('.')}");
        File.WriteAllBytes(outPath, bytes);
        return outPath;
    }

    private static byte[] WrapPcmInWav(byte[] pcm, int sampleRate, int channels, int bits)
    {
        using var ms = new MemoryStream();
        void WStr(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        void W32(uint v) => ms.Write(BitConverter.GetBytes(v));
        void W16(ushort v) => ms.Write(BitConverter.GetBytes(v));
        var blockAlign = (ushort)Math.Max(1, channels * bits / 8);
        WStr("RIFF"); W32((uint)(36 + pcm.Length)); WStr("WAVE");
        WStr("fmt "); W32(16); W16(1); W16((ushort)channels);
        W32((uint)sampleRate); W32((uint)(sampleRate * blockAlign)); W16(blockAlign); W16((ushort)bits);
        WStr("data"); W32((uint)pcm.Length);
        if (bits == 16)
        {
            for (int i = 0; i + 1 < pcm.Length; i += 2) { ms.WriteByte(pcm[i + 1]); ms.WriteByte(pcm[i]); }
        }
        else ms.Write(pcm, 0, pcm.Length);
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
