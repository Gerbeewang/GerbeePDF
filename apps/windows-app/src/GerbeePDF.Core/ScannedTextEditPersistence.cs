// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using System.Text.Json;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.Advanced;
using PdfSharp.Pdf.IO;

namespace GerbeePDF.Core;

/// <summary>双端扫描编辑协议：显示坐标 pt、每 UTF16 单元一框；只标记/替换自有隐藏流，视觉补丁和路径永不随隐藏流移除。</summary>
internal static class ScannedTextEditPersistence
{
    internal const string MetadataKey = "/GerbeeScanEditsV1";
    internal const string LayerKey = "/GerbeeScanLayerV1";
    private const string LegacyLayerKey = "/GerbeeScanTextLayerV1";

    // Windows 编辑/渲染沿用 PDFium 的可见 CropBox 显示坐标；协议始终为旋转后 MediaBox 显示坐标。
    internal readonly record struct PageGeometry(double MediaWidth, double MediaHeight, double CropWidth, double CropHeight,
        double CropOffsetX, double CropOffsetY, XMatrix CropToGraphics);

    // PDFsharp 的 page.CropBox getter 会把缺失键实例化成 [0 0 0 0]；GetRectangle(key, false)
    // 对已有 PdfArray 也会替换字典值。几何读取必须沿 Parent 只读解析，不能污染随后保存的页面。
    private static PdfItem? InheritedPageItem(PdfDictionary page, string key)
    {
        var visited = new HashSet<PdfDictionary>();
        PdfDictionary? current = page;
        for (int depth = 0; depth < 32 && current is not null && visited.Add(current); depth++)
        {
            var value = Resolve(current.Elements[key]);
            if (value is not null && value is not PdfNull) return value;
            current = Resolve(current.Elements["/Parent"]) as PdfDictionary;
        }
        return null;
    }

    private static PdfRectangle? PageBox(PdfItem? item)
    {
        item = Resolve(item);
        PdfRectangle? rect = item as PdfRectangle;
        if (item is PdfArray array && array.Elements.Count == 4)
        {
            try
            {
                rect = new PdfRectangle(new XPoint(array.Elements.GetReal(0), array.Elements.GetReal(1)),
                    new XPoint(array.Elements.GetReal(2), array.Elements.GetReal(3)));
            }
            catch (InvalidCastException) { return null; }
        }
        return rect is not null && double.IsFinite(rect.X1) && double.IsFinite(rect.Y1)
            && double.IsFinite(rect.X2) && double.IsFinite(rect.Y2) && rect.X2 > rect.X1 && rect.Y2 > rect.Y1
            ? rect : null;
    }

    private static PdfRectangle MediaBox(PdfPage page) => PageBox(InheritedPageItem(page, "/MediaBox"))
        ?? throw new PdfEngineException("页面缺少有效 MediaBox，无法安全定位扫描文字。");

    private static PdfRectangle? InvalidCropBoxReplacement(PdfPage page)
    {
        var item = InheritedPageItem(page, "/CropBox");
        if (item is null) return null;
        var media = MediaBox(page);
        var crop = PageBox(item);
        return crop is null || Math.Min(media.X2, crop.X2) <= Math.Max(media.X1, crop.X1)
            || Math.Min(media.Y2, crop.Y2) <= Math.Max(media.Y1, crop.Y1) ? media : null;
    }

    /// <summary>缺省 CropBox 保持缺省；仅修正会使严格阅读器裁成零页的显式无效框。</summary>
    internal static void RepairInvalidCropBox(PdfPage page)
    {
        if (InvalidCropBoxReplacement(page) is { } media) page.Elements["/CropBox"] = media;
    }

    /// <summary>仅畸形框需生成单页渲染副本，让擦字取样与保存后的有效范围一致；有效输入不重写。</summary>
    internal static byte[]? CropRepairRenderSource(PdfPage page)
    {
        if (InvalidCropBoxReplacement(page) is not { } media) return null;
        using var document = new PdfDocument();
        var renderPage = document.AddPage(page);
        renderPage.Elements["/CropBox"] = media;
        using var stream = new MemoryStream();
        document.Save(stream, closeStream: false);
        return stream.ToArray();
    }

    internal static PageGeometry Geometry(PdfPage page)
    {
        var media = MediaBox(page);
        double ml = media.X1, mb = media.Y1, mr = media.X2, mt = media.Y2;
        var crop = PageBox(InheritedPageItem(page, "/CropBox")) ?? media;
        double cl = Math.Max(ml, crop.X1), cb = Math.Max(mb, crop.Y1);
        double cr = Math.Min(mr, crop.X2), ct = Math.Min(mt, crop.Y2);
        if (cr <= cl || ct <= cb) { cl = ml; cb = mb; cr = mr; ct = mt; }
        double mw = mr - ml, mh = mt - mb, cw = cr - cl, ch = ct - cb;
        return (((page.Rotate % 360) + 360) % 360) switch
        {
            90 => new(mh, mw, ch, cw, cb - mb, cl - ml, new XMatrix(0, -1, 1, 0, cl, page.Height.Point - cb)),
            180 => new(mw, mh, cw, ch, mr - cr, cb - mb, new XMatrix(-1, 0, 0, -1, cr, page.Height.Point - cb)),
            270 => new(mh, mw, ch, cw, mt - ct, mr - cr, new XMatrix(0, 1, -1, 0, cr, page.Height.Point - ct)),
            _ => new(mw, mh, cw, ch, cl - ml, mt - ct, new XMatrix(1, 0, 0, 1, cl, page.Height.Point - ct))
        };
    }

    private static PdfRectPt Translate(PdfRectPt rect, double dx, double dy) => rect with { X = rect.X + dx, Y = rect.Y + dy };

    internal static List<EditableTextBlock>? ReadBlocks(string path, int pageIndex, string? password)
    {
        using var doc = PdfDocumentOperations.OpenPdfSharp(path, PdfDocumentOpenMode.Import, password);
        if (pageIndex < 0 || pageIndex >= doc.PageCount) return null;
        var value = Resolve(doc.Pages[pageIndex].Elements[MetadataKey]);
        if (value is not PdfString jsonString) return null;
        try
        {
            string raw = jsonString.Value;
            string json = raw.Any(c => c > 255) ? raw : Encoding.UTF8.GetString(Encoding.Latin1.GetBytes(raw));
            using var parsed = JsonDocument.Parse(json);
            var root = parsed.RootElement;
            if (root.GetProperty("version").GetInt32() != 1
                || root.GetProperty("coordinateSpace").GetString() != "display-top-left-points")
                throw new FormatException("扫描元数据版本或坐标空间不受支持。");
            var geometry = Geometry(doc.Pages[pageIndex]);
            double width = Number(root, "pageWidth", geometry.MediaWidth), height = Number(root, "pageHeight", geometry.MediaHeight);
            bool mediaCoordinates = Math.Abs(width - geometry.MediaWidth) < 0.1 && Math.Abs(height - geometry.MediaHeight) < 0.1;
            // 兼容早期 Windows 曾写成 CropBox 尺寸的 V1；不得把新写出的同名坐标空间改为 CropBox。
            bool legacyCropCoordinates = Math.Abs(width - geometry.CropWidth) < 0.1 && Math.Abs(height - geometry.CropHeight) < 0.1;
            if (!mediaCoordinates && !legacyCropCoordinates) throw new FormatException("扫描元数据页面尺寸与 PDF 不匹配。");
            double dx = mediaCoordinates ? -geometry.CropOffsetX : 0, dy = mediaCoordinates ? -geometry.CropOffsetY : 0;
            var result = new List<EditableTextBlock>();
            foreach (var item in root.GetProperty("blocks").EnumerateArray())
            {
                string text = item.GetProperty("text").GetString() ?? string.Empty;
                var storedBounds = Rect(item.GetProperty("bounds"));
                var bounds = Translate(storedBounds, dx, dy);
                var charBounds = item.GetProperty("charBounds").EnumerateArray().Select(e => Translate(Rect(e), dx, dy)).ToArray();
                if (charBounds.Length != text.Length) throw new FormatException("扫描字符框与 UTF16 文字长度不匹配。");
                string family = item.GetProperty("fontFamily").GetString() ?? "Arial";
                bool bold = item.GetProperty("bold").GetBoolean(), italic = item.GetProperty("italic").GetBoolean();
                double size = Number(item, "fontSize", 14), spacing = Number(item, "spacing", 0);
                double[] color = Color(item, "color", [0, 0, 0, 1]);
                double[] background = Color(item, "backgroundColor", [1, 1, 1, 1]);
                var match = WindowsFontMatcher.Match(family, null, text) with { IsBold = bold, IsItalic = italic };
                result.Add(new EditableTextBlock
                {
                    Id = Guid.TryParse(item.GetProperty("id").GetString(), out var id) ? id : Guid.NewGuid(),
                    PageIndex = pageIndex,
                    OriginalText = text,
                    EditedText = text,
                    OriginalBoundsDisplay = bounds,
                    EditedBoundsDisplay = bounds,
                    OriginalPdfFontName = family,
                    FontMatch = match,
                    SelectedFamilyName = match.MatchedFamilyName,
                    OriginalFontSize = size,
                    FontSize = size,
                    IsBold = bold,
                    IsItalic = italic,
                    OriginalColorRgba = color,
                    ColorRgba = [.. color],
                    OriginalBackgroundColorRgba = background,
                    BackgroundColorRgba = [.. background],
                    IsScannedBlock = true,
                    OriginalBaselineYFromTop = Number(item, "baseline", storedBounds.Y + storedBounds.Height) + dy,
                    OriginalInkLeftX = Number(item, "inkLeft", storedBounds.X) + dx,
                    OriginalCharacterSpacing = spacing,
                    CharacterSpacing = spacing,
                    SkewAngleRadians = Number(item, "skew", 0),
                    OcrConfidence = item.TryGetProperty("confidence", out var confidence) && confidence.ValueKind == JsonValueKind.Number
                        ? confidence.GetDouble() : null,
                    BackgroundComplexity = Number(item, "backgroundComplexity", 0),
                    OcrCharBoundsDisplay = charBounds
                });
            }
            return result;
        }
        catch (Exception ex) when (ex is JsonException or FormatException or InvalidOperationException or KeyNotFoundException)
        {
            throw new PdfEngineException("扫描编辑元数据损坏，不能安全恢复字符位置。请从未编辑原件重新识别。" + ex.Message);
        }
    }

    internal static byte[]? ExistingMetadataBytes(PdfPage page)
    {
        if (Resolve(page.Elements[MetadataKey]) is not PdfString value) return null;
        return value.Value.Any(c => c > 255) ? Encoding.UTF8.GetBytes(value.Value) : Encoding.Latin1.GetBytes(value.Value);
    }

    internal static byte[] EncodePage(IReadOnlyList<EditableTextBlock> blocks, PdfPage page)
    {
        var geometry = Geometry(page);
        var entries = blocks.Where(b => b.IsScannedBlock && !b.IsNewBlock).Select(b =>
        {
            string text = b.IsDeleted ? string.Empty : b.EditedText;
            var boxes = b.IsDeleted ? Array.Empty<PdfRectPt>() : b.CurrentCharacterBoundsDisplay.ToArray();
            if (boxes.Length != text.Length) throw new PdfEngineException("扫描文字定位失败，无法写入可靠的可搜索文字层。");
            var bounds = b.EditedBoundsDisplay;
            double dx = bounds.X - b.OriginalBoundsDisplay.X, dy = bounds.Y - b.OriginalBoundsDisplay.Y;
            if (!b.PreservesScannedPixels && boxes.Length > 0)
            {
                double x = boxes.Min(r => r.X), y = boxes.Min(r => r.Y);
                bounds = new PdfRectPt(x, y, boxes.Max(r => r.X + r.Width) - x, boxes.Max(r => r.Y + r.Height) - y);
            }
            return new
            {
                id = b.Id.ToString(), text,
                bounds = ToArray(Translate(bounds, geometry.CropOffsetX, geometry.CropOffsetY)),
                charBounds = boxes.Select(r => ToArray(Translate(r, geometry.CropOffsetX, geometry.CropOffsetY))).ToArray(),
                baseline = b.OriginalBaselineYFromTop + dy + geometry.CropOffsetY,
                inkLeft = b.OriginalInkLeftX + dx + geometry.CropOffsetX,
                fontFamily = b.SelectedFamilyName,
                fontSize = b.FontSize,
                bold = b.IsBold, italic = b.IsItalic,
                spacing = b.CharacterSpacing, color = b.ColorRgba,
                skew = b.SkewAngleRadians, confidence = b.OcrConfidence,
                backgroundComplexity = b.BackgroundComplexity,
                backgroundColor = b.BackgroundColorRgba
            };
        }).ToArray();
        return JsonSerializer.SerializeToUtf8Bytes(new
        {
            version = 1, coordinateSpace = "display-top-left-points",
            pageWidth = geometry.MediaWidth, pageHeight = geometry.MediaHeight, blocks = entries
        });
    }

    /// <summary>PDFsharp 输出解密后的文档，再复用增量字典写入精确 UTF8 hex，避免 PdfString 的 PDFDocEncoding 转码。</summary>
    internal static void WriteMetadata(string path, IReadOnlyDictionary<int, byte[]> pages)
    {
        if (pages.Count == 0) return;
        string updatedPath = path + ".metadata-" + Guid.NewGuid().ToString("N") + ".pdf";
        try
        {
            // Windows 不允许用仍持有源文件句柄的 updater 原位替换；写另一 staging，释放所有读句柄后再移动。
            using (var updater = new PdfIncrementalUpdater(path))
            {
                var refs = updater.PageReferences();
                foreach (var (index, json) in pages)
                {
                    if (index < 0 || index >= refs.Count) throw new PdfEngineException("扫描编辑保存页码越界。");
                    updater.UpdateDictionary(refs[index], new Dictionary<string, PdfVal?>
                    {
                        [MetadataKey.TrimStart('/')] = PdfVal.HexStr(json)
                    });
                }
                updater.WriteIncremental(updatedPath);
            }
            File.Move(updatedPath, path, overwrite: true);
        }
        finally
        {
            try { if (File.Exists(updatedPath)) File.Delete(updatedPath); } catch { }
        }
    }

    internal static void RemoveOwnedHiddenStreams(PdfPage page)
    {
        for (int i = page.Contents.Elements.Count - 1; i >= 0; i--)
        {
            if (Resolve(page.Contents.Elements[i]) is not PdfDictionary dict) continue;
            if (dict.Elements.GetBoolean(LayerKey) || dict.Elements.GetBoolean(LegacyLayerKey))
                page.Contents.Elements.RemoveAt(i);
        }
    }

    /// <summary>只清空可证明全为 3 Tr 隐藏字的 BT；按 Do 递归 Form，复制被修改的流/资源，不污染共享它们的其它页面。</summary>
    internal static void RemoveLegacyHiddenText(PdfPage page)
    {
        var resources = CopyResources(Resolve(page.Elements["/Resources"]) as PdfDictionary, page.Owner);
        var sanitizer = new HiddenTextSanitizer(page.Owner, 0);
        bool changedResources = false;
        for (int i = 0; i < page.Contents.Elements.Count; i++)
        {
            if (Resolve(page.Contents.Elements[i]) is not PdfDictionary dict || dict.Stream is null) continue;
            var cleaned = sanitizer.Clean(dict, resources, new HashSet<PdfDictionary>(), ref changedResources);
            if (cleaned is null) continue;
            var copy = CopyStream(dict, cleaned);
            page.Owner.Internals.AddObject(copy);
            page.Contents.Elements[i] = copy.Reference!;
        }
        if (changedResources)
        {
            page.Owner.Internals.AddObject(resources);
            page.Elements["/Resources"] = resources.Reference!;
        }
    }

    private static PdfDictionary CopyResources(PdfDictionary? source, PdfDocument owner)
    {
        var copy = new PdfDictionary(owner);
        if (source is not null)
            foreach (string key in source.Elements.Keys) copy.Elements[key] = source.Elements[key];
        if (Resolve(copy.Elements["/XObject"]) is PdfDictionary xobjects)
        {
            var copiedXObjects = new PdfDictionary(owner);
            foreach (string key in xobjects.Elements.Keys) copiedXObjects.Elements[key] = xobjects.Elements[key];
            copy.Elements["/XObject"] = copiedXObjects;
        }
        return copy;
    }

    private static PdfDictionary CopyStream(PdfDictionary source, byte[] bytes)
    {
        var copy = source.Clone();
        copy.Elements.Remove("/Filter");
        copy.Elements.Remove("/DecodeParms");
        copy.Stream.Value = bytes;
        return copy;
    }

    private sealed class HiddenTextSanitizer(PdfDocument owner, int inheritedMode)
    {
        private int _mode = inheritedMode;
        private readonly Stack<int> _states = new();

        internal byte[]? Clean(PdfDictionary stream, PdfDictionary resources, HashSet<PdfDictionary> activeForms, ref bool changedResources)
        {
            byte[] bytes;
            try { bytes = stream.Stream.UnfilteredValue; }
            catch { throw new PdfEngineException("无法解码旧扫描文字层，已停止保存以避免旧字残留。"); }
            var parser = new PdfByteParser(bytes);
            var operands = new List<(PdfVal Value, int Start, int End)>();
            var replacements = new List<(int Start, int End, byte[] Bytes)>();
            var currentText = new List<(int Start, int End, byte[] Bytes)>();
            bool inText = false, visibleInText = false;
            while (parser.Position < bytes.Length)
            {
                parser.SkipWhitespace();
                int start = (int)parser.Position;
                if (start >= bytes.Length) break;
                var value = parser.ParseValue();
                if (value is not null)
                {
                    operands.Add((value, start, (int)parser.Position));
                    continue;
                }
                parser.Position = start;
                while (parser.Position < bytes.Length && !IsDelimiter(bytes[(int)parser.Position])) parser.Position++;
                if (parser.Position == start)
                    throw new PdfEngineException("旧扫描文字层包含不能安全定位的操作符，请先从原件重新识别。");
                string op = Encoding.ASCII.GetString(bytes, start, (int)parser.Position - start);
                if (op is "BI" or "ID" or "EI")
                    throw new PdfEngineException("当前扫描页含内联图像，不能可靠隔离旧隐藏字层；请从无旧文字层的原件重新识别。");
                switch (op)
                {
                    case "q": _states.Push(_mode); break;
                    case "Q":
                        if (_states.Count == 0) throw new PdfEngineException("旧扫描页的图形状态不配对，无法安全清理隐藏字。");
                        _mode = _states.Pop(); break;
                    case "Tr":
                        if (operands.Count != 1 || operands[0].Value.AsInt is not long mode || mode < 0 || mode > 7)
                            throw new PdfEngineException("旧扫描文字渲染模式无效，无法安全清理隐藏字。");
                        _mode = (int)mode; break;
                    case "BT":
                        if (inText) throw new PdfEngineException("旧扫描页的文本对象嵌套无效。");
                        inText = true; visibleInText = false; currentText.Clear(); break;
                    case "Tj": case "TJ": case "'": case "\"":
                        if (_mode == 3 && inText)
                        {
                            if (operands.Count == 0) throw new PdfEngineException("无法定位旧扫描隐藏字的字符串参数。");
                            var operand = operands[^1];
                            if (operand.Value.Kind is not (PdfVal.ValKind.String or PdfVal.ValKind.HexString or PdfVal.ValKind.Array))
                                throw new PdfEngineException("旧扫描隐藏字使用了不支持的文字参数。");
                            currentText.Add((operand.Start, operand.End, bytes[operand.Start] == '[' ? "[]"u8.ToArray() : "<>"u8.ToArray()));
                        }
                        else if (inText) visibleInText = true;
                        break;
                    case "ET":
                        if (currentText.Count > 0 && visibleInText)
                            throw new PdfEngineException("旧扫描文字层把隐藏字与可见字混在同一文本对象中，不能安全清除。请从原件重新识别。");
                        replacements.AddRange(currentText); currentText.Clear(); inText = false; break;
                    case "Do":
                        if (operands.Count != 1 || operands[0].Value.AsName is not { } name)
                            throw new PdfEngineException("旧扫描页的 XObject 调用无效，无法安全清理隐藏字。");
                        var xobjects = Resolve(resources.Elements["/XObject"]) as PdfDictionary;
                        if (xobjects is null || Resolve(xobjects.Elements["/" + name]) is not PdfDictionary form
                            || form.Elements.GetName("/Subtype") != "/Form") break;
                        if (form.Elements.GetBoolean(LayerKey) || form.Elements.GetBoolean(LegacyLayerKey))
                        {
                            replacements.Add((operands[0].Start, (int)parser.Position, []));
                            break;
                        }
                        if (activeForms.Count >= 32 || !activeForms.Add(form))
                            throw new PdfEngineException("旧扫描文字层的嵌套 Form 循环或过深，已停止保存。");
                        var childResources = CopyResources(Resolve(form.Elements["/Resources"]) as PdfDictionary ?? resources, owner);
                        bool changedChildResources = false;
                        var child = new HiddenTextSanitizer(owner, _mode);
                        var cleaned = child.Clean(form, childResources, activeForms, ref changedChildResources);
                        activeForms.Remove(form);
                        if (cleaned is null) break;
                        var copy = CopyStream(form, cleaned);
                        if (changedChildResources) copy.Elements["/Resources"] = childResources;
                        owner.Internals.AddObject(copy);
                        string alias = "/GerbeeScanClean" + Guid.NewGuid().ToString("N");
                        xobjects.Elements[alias] = copy.Reference;
                        changedResources = true;
                        replacements.Add((operands[0].Start, operands[0].End, Encoding.ASCII.GetBytes(alias)));
                        break;
                }
                operands.Clear();
            }
            if (inText || currentText.Count > 0)
                throw new PdfEngineException("旧扫描文本对象跨内容流或没有完整结束，无法可靠隔离隐藏字，已停止保存。");
            if (replacements.Count == 0) return null;
            using var output = new MemoryStream();
            int cursor = 0;
            foreach (var (start, end, replacement) in replacements.OrderBy(r => r.Start))
            {
                output.Write(bytes, cursor, start - cursor);
                output.Write(replacement);
                cursor = end;
            }
            output.Write(bytes, cursor, bytes.Length - cursor);
            return output.ToArray();
        }
    }

    private static bool IsDelimiter(byte b) => b is 0 or 9 or 10 or 12 or 13 or 32
        or (byte)'(' or (byte)')' or (byte)'<' or (byte)'>' or (byte)'[' or (byte)']'
        or (byte)'{' or (byte)'}' or (byte)'/' or (byte)'%';

    internal static void MarkLastHiddenStream(PdfPage page, int oldCount)
    {
        if (page.Contents.Elements.Count <= oldCount)
            throw new PdfEngineException("扫描隐藏文字层未生成独立内容流。");
        for (int i = oldCount; i < page.Contents.Elements.Count; i++)
        {
            if (Resolve(page.Contents.Elements[i]) is PdfDictionary dict) dict.Elements.SetBoolean(LayerKey, true);
        }
    }

    private static PdfItem? Resolve(PdfItem? item) => item is PdfReference reference ? reference.Value : item;
    private static double[] ToArray(PdfRectPt r) => [r.X, r.Y, r.Width, r.Height];
    private static PdfRectPt Rect(JsonElement e)
    {
        var a = e.EnumerateArray().Select(v => v.GetDouble()).ToArray();
        if (a.Length != 4 || a.Any(v => !double.IsFinite(v)) || a[2] < 0 || a[3] <= 0)
            throw new FormatException("扫描矩形无效。");
        return new PdfRectPt(a[0], a[1], a[2], a[3]);
    }
    private static double Number(JsonElement e, string name, double fallback)
    {
        if (!e.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Number) return fallback;
        double n = value.GetDouble();
        if (!double.IsFinite(n)) throw new FormatException("扫描数值无效。");
        return n;
    }
    private static double[] Color(JsonElement e, string name, double[] fallback)
    {
        if (!e.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Array) return fallback;
        var a = value.EnumerateArray().Select(v => v.GetDouble()).ToArray();
        return a.Length == 4 && a.All(double.IsFinite) ? a : fallback;
    }
}
