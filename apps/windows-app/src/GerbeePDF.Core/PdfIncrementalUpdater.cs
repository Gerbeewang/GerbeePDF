// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace GerbeePDF.Core;

/// <summary>PDF 间接对象引用（N G R）。</summary>
public readonly record struct PdfIndirectRef(int Number, int Generation = 0);

/// <summary>
/// PDF 基础值模型（字典 / 数组 / 字符串 / 名称 / 数字 / 布尔 / null / 流 / 引用）。
/// </summary>
public sealed class PdfVal
{
    public enum ValKind { Null, Bool, Integer, Real, Name, String, HexString, Array, Dictionary, Stream, Ref }

    public ValKind Kind { get; private init; }
    public bool BoolValue { get; private init; }
    public long IntValue { get; private init; }
    public double RealValue { get; private init; }
    public string? StrValue { get; private init; }
    public byte[]? RawBytes { get; private init; }
    public List<PdfVal>? ArrayValue { get; private init; }
    public Dictionary<string, PdfVal>? DictValue { get; private init; }
    public byte[]? StreamData { get; private init; }
    public bool CompressStream { get; private init; }
    public PdfIndirectRef RefValue { get; private init; }

    public static readonly PdfVal Null = new() { Kind = ValKind.Null };
    public static PdfVal Bool(bool v) => new() { Kind = ValKind.Bool, BoolValue = v };
    public static PdfVal Int(long v) => new() { Kind = ValKind.Integer, IntValue = v };
    public static PdfVal Real(double v) => new() { Kind = ValKind.Real, RealValue = v };
    public static PdfVal Name(string v) => new() { Kind = ValKind.Name, StrValue = v };
    public static PdfVal Str(string v) => new() { Kind = ValKind.String, StrValue = v };
    public static PdfVal HexStr(byte[] raw) => new() { Kind = ValKind.HexString, RawBytes = raw };
    public static PdfVal Arr(IEnumerable<PdfVal> v) => new() { Kind = ValKind.Array, ArrayValue = v.ToList() };
    public static PdfVal Dict(Dictionary<string, PdfVal> v) => new() { Kind = ValKind.Dictionary, DictValue = v };
    public static PdfVal Stream(Dictionary<string, PdfVal> dict, byte[] data, bool compress) =>
        new() { Kind = ValKind.Stream, DictValue = dict, StreamData = data, CompressStream = compress };
    public static PdfVal Ref(int number, int gen = 0) => new() { Kind = ValKind.Ref, RefValue = new PdfIndirectRef(number, gen) };

    public Dictionary<string, PdfVal>? AsDict => Kind == ValKind.Dictionary || Kind == ValKind.Stream ? DictValue : null;
    public List<PdfVal>? AsArray => Kind == ValKind.Array ? ArrayValue : null;
    public string? AsName => Kind == ValKind.Name ? StrValue : null;
    public string? AsString => Kind == ValKind.String
        ? StrValue
        : (Kind == ValKind.HexString && RawBytes != null ? DecodePdfStringBytes(RawBytes) : null);
    public byte[]? AsRawBytes => Kind == ValKind.HexString
        ? RawBytes
        : (Kind == ValKind.String && StrValue != null ? Encoding.Latin1.GetBytes(StrValue) : null);
    public long? AsInt => Kind == ValKind.Integer ? IntValue : (Kind == ValKind.Real ? (long)Math.Round(RealValue) : null);
    public bool? AsBool => Kind == ValKind.Bool ? BoolValue : null;

    internal static string DecodePdfStringBytes(byte[] raw)
    {
        if (raw.Length >= 2 && raw[0] == 0xFE && raw[1] == 0xFF)
        {
            return Encoding.BigEndianUnicode.GetString(raw, 2, raw.Length - 2);
        }
        if (raw.Length >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF)
        {
            return Encoding.UTF8.GetString(raw, 3, raw.Length - 3);
        }
        return Encoding.Latin1.GetString(raw);
    }

    public PdfVal Resolve(IReadOnlyDictionary<PdfIndirectRef, PdfVal>? map)
    {
        var cur = this;
        if (map is null) return cur;
        for (int i = 0; i < 12 && cur.Kind == ValKind.Ref; i++)
        {
            if (map.TryGetValue(cur.RefValue, out var next)) cur = next;
            else break;
        }
        return cur;
    }
}

/// <summary>PDF 基础值与流序列化器（支持字节精确流 Length 和 UTF-16BE 中文编码）。</summary>
public static class PdfValueSerializer
{
    public static string Serialize(PdfVal value)
    {
        switch (value.Kind)
        {
            case PdfVal.ValKind.Null: return "null";
            case PdfVal.ValKind.Bool: return value.BoolValue ? "true" : "false";
            case PdfVal.ValKind.Integer: return value.IntValue.ToString(CultureInfo.InvariantCulture);
            case PdfVal.ValKind.Real:
            {
                var d = value.RealValue;
                if (!double.IsFinite(d)) return "0";
                if (Math.Abs(d - Math.Round(d)) < 1e-9 && Math.Abs(d) < 1e15)
                    return ((long)Math.Round(d)).ToString(CultureInfo.InvariantCulture);
                var s = d.ToString("0.#####", CultureInfo.InvariantCulture);
                return s == "-0" ? "0" : s;
            }
            case PdfVal.ValKind.Name: return "/" + EncodeName(value.StrValue ?? "");
            case PdfVal.ValKind.HexString:
                return "<" + Convert.ToHexString(value.RawBytes ?? Array.Empty<byte>()) + ">";
            case PdfVal.ValKind.String:
            {
                var text = value.StrValue ?? "";
                var nonAscii = text.Any(c => c > 126 || c < 32);
                if (nonAscii)
                {
                    var ms = new MemoryStream();
                    ms.WriteByte(0xFE); ms.WriteByte(0xFF);
                    var bytes = Encoding.BigEndianUnicode.GetBytes(text);
                    ms.Write(bytes, 0, bytes.Length);
                    return "<" + Convert.ToHexString(ms.ToArray()) + ">";
                }
                var esc = text.Replace("\\", "\\\\").Replace("(", "\\(").Replace(")", "\\)")
                    .Replace("\r", "\\r").Replace("\n", "\\n");
                return "(" + esc + ")";
            }
            case PdfVal.ValKind.Array:
                return "[" + string.Join(" ", (value.ArrayValue ?? new List<PdfVal>()).Select(Serialize)) + "]";
            case PdfVal.ValKind.Dictionary:
            {
                var sb = new StringBuilder("<<");
                foreach (var kv in value.DictValue!.OrderBy(kv => kv.Key, StringComparer.Ordinal))
                {
                    sb.Append(" /").Append(EncodeName(kv.Key)).Append(' ').Append(Serialize(kv.Value));
                }
                sb.Append(" >>");
                return sb.ToString();
            }
            case PdfVal.ValKind.Ref:
                return $"{value.RefValue.Number} {value.RefValue.Generation} R";
            case PdfVal.ValKind.Stream:
                // 二进制流由 SerializeObjectBytes 处理
                return "null";
            default: return "null";
        }
    }

    public static byte[] SerializeObjectBytes(PdfVal value)
    {
        if (value.Kind != PdfVal.ValKind.Stream)
        {
            return Encoding.UTF8.GetBytes(Serialize(value));
        }
        var dict = new Dictionary<string, PdfVal>(value.DictValue ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
        var payload = value.StreamData ?? Array.Empty<byte>();
        if (value.CompressStream && !dict.ContainsKey("Filter"))
        {
            var compressed = DeflateZlib(payload);
            if (compressed is not null && compressed.Length > 0)
            {
                dict["Filter"] = PdfVal.Name("FlateDecode");
                payload = compressed;
            }
        }
        dict["Length"] = PdfVal.Int(payload.Length);
        var header = Encoding.UTF8.GetBytes(Serialize(PdfVal.Dict(dict)) + "\nstream\n");
        var footer = Encoding.ASCII.GetBytes("\nendstream");
        var outBytes = new byte[header.Length + payload.Length + footer.Length];
        Buffer.BlockCopy(header, 0, outBytes, 0, header.Length);
        Buffer.BlockCopy(payload, 0, outBytes, header.Length, payload.Length);
        Buffer.BlockCopy(footer, 0, outBytes, header.Length + payload.Length, footer.Length);
        return outBytes;
    }

    public static string EncodeName(string name)
    {
        var sb = new StringBuilder();
        foreach (var b in Encoding.UTF8.GetBytes(name))
        {
            var ch = (char)b;
            if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '+')
                sb.Append(ch);
            else
                sb.Append('#').Append(b.ToString("X2", CultureInfo.InvariantCulture));
        }
        return sb.ToString();
    }

    public static byte[]? DeflateZlib(byte[] data)
    {
        try
        {
            using var ms = new MemoryStream();
            using (var z = new ZLibStream(ms, CompressionLevel.Fastest, leaveOpen: true))
            {
                z.Write(data, 0, data.Length);
            }
            return ms.ToArray();
        }
        catch
        {
            return null;
        }
    }

    public static byte[]? InflateZlib(byte[] data)
    {
        try
        {
            using var input = new MemoryStream(data);
            using var z = new ZLibStream(input, CompressionMode.Decompress);
            using var output = new MemoryStream();
            z.CopyTo(output);
            return output.ToArray();
        }
        catch
        {
            // 有些流是裸 deflate（无 zlib 头）
            try
            {
                using var input = new MemoryStream(data);
                using var def = new DeflateStream(input, CompressionMode.Decompress);
                using var output = new MemoryStream();
                def.CopyTo(output);
                return output.ToArray();
            }
            catch
            {
                return null;
            }
        }
    }
}

/// <summary>PDF 字节词法解析器（兼容间接引用 /Length、十六进制名称、UTF-16 字符串、字典/数组/流）。</summary>
public sealed class PdfByteParser
{
    private readonly byte[] _bytes;
    private readonly Func<int, int?>? _resolveLengthObj;
    private readonly bool _skipStreamPayload;

    public PdfByteParser(byte[] bytes, int position = 0, Func<int, int?>? resolveLengthObj = null, bool skipStreamPayload = false)
    {
        _bytes = bytes;
        Position = position;
        _resolveLengthObj = resolveLengthObj;
        _skipStreamPayload = skipStreamPayload;
    }

    public int Position { get; set; }

    private static bool IsWhite(byte b) => b == 0x00 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20;
    private static bool IsDelimiter(byte b) => b == '(' || b == ')' || b == '<' || b == '>' || b == '[' || b == ']' || b == '{' || b == '}' || b == '/' || b == '%';

    public void SkipWhitespace()
    {
        while (Position < _bytes.Length)
        {
            if (IsWhite(_bytes[Position])) Position++;
            else if (_bytes[Position] == '%')
            {
                while (Position < _bytes.Length && _bytes[Position] != '\n' && _bytes[Position] != '\r') Position++;
            }
            else break;
        }
    }

    private bool MatchKeyword(string kw)
    {
        SkipWhitespace();
        var kb = Encoding.ASCII.GetBytes(kw);
        if (Position + kb.Length > _bytes.Length) return false;
        for (int i = 0; i < kb.Length; i++) if (_bytes[Position + i] != kb[i]) return false;
        var after = Position + kb.Length;
        if (after < _bytes.Length && !IsWhite(_bytes[after]) && !IsDelimiter(_bytes[after])) return false;
        Position = after;
        return true;
    }

    public PdfVal? ParseValue(int maxDepth = 32)
    {
        if (maxDepth <= 0) return null;
        SkipWhitespace();
        if (Position >= _bytes.Length) return null;
        var b = _bytes[Position];

        if (b >= '0' && b <= '9')
        {
            var save = Position;
            var n1 = ReadInteger();
            SkipWhitespace();
            if (Position < _bytes.Length && _bytes[Position] >= '0' && _bytes[Position] <= '9')
            {
                var n2 = ReadInteger();
                SkipWhitespace();
                if (MatchKeyword("R")) return PdfVal.Ref(n1, n2);
            }
            Position = save;
            return ReadNumber();
        }

        if (b == '/') return PdfVal.Name(ReadName());
        if (b == '(') return ReadLiteralString();
        if (b == '<')
        {
            if (Position + 1 < _bytes.Length && _bytes[Position + 1] == '<')
                return ReadDictionary(maxDepth - 1);
            return ReadHexString();
        }
        if (b == '[')
        {
            Position++;
            var items = new List<PdfVal>();
            while (true)
            {
                SkipWhitespace();
                if (Position >= _bytes.Length) break;
                if (_bytes[Position] == ']') { Position++; break; }
                var v = ParseValue(maxDepth - 1);
                if (v != null) items.Add(v);
                else Position++;
            }
            return PdfVal.Arr(items);
        }
        if (MatchKeyword("true")) return PdfVal.Bool(true);
        if (MatchKeyword("false")) return PdfVal.Bool(false);
        if (MatchKeyword("null")) return PdfVal.Null;
        if (b == '-' || b == '+' || b == '.') return ReadNumber();
        return null;
    }

    private PdfVal? ReadNumber()
    {
        var start = Position;
        if (Position < _bytes.Length && (_bytes[Position] == '-' || _bytes[Position] == '+')) Position++;
        var hasDigit = false;
        var hasDot = false;
        while (Position < _bytes.Length)
        {
            var c = _bytes[Position];
            if (c >= '0' && c <= '9') { hasDigit = true; Position++; }
            else if (c == '.' && !hasDot) { hasDot = true; Position++; }
            else break;
        }
        if (!hasDigit) { Position = start; return null; }
        var s = Encoding.ASCII.GetString(_bytes, start, Position - start);
        if (hasDot && double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) return PdfVal.Real(d);
        if (long.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out var l)) return PdfVal.Int(l);
        return null;
    }

    private int ReadInteger()
    {
        var sign = 1;
        if (Position < _bytes.Length && _bytes[Position] == '-') { sign = -1; Position++; }
        if (Position < _bytes.Length && _bytes[Position] == '+') Position++;
        var n = 0;
        while (Position < _bytes.Length && _bytes[Position] >= '0' && _bytes[Position] <= '9')
        {
            n = n * 10 + (_bytes[Position] - '0');
            Position++;
        }
        return n * sign;
    }

    private string ReadName()
    {
        Position++; // '/'
        var outBytes = new List<byte>();
        while (Position < _bytes.Length)
        {
            var b = _bytes[Position];
            if (IsWhite(b) || IsDelimiter(b)) break;
            if (b == '#' && Position + 2 < _bytes.Length && TryHex(_bytes[Position + 1], out var hi) && TryHex(_bytes[Position + 2], out var lo))
            {
                outBytes.Add((byte)(hi * 16 + lo));
                Position += 3;
            }
            else
            {
                outBytes.Add(b);
                Position++;
            }
        }
        return Encoding.UTF8.GetString(outBytes.ToArray());
    }

    private static bool TryHex(byte b, out int val)
    {
        if (b >= '0' && b <= '9') { val = b - '0'; return true; }
        if (b >= 'A' && b <= 'F') { val = b - 'A' + 10; return true; }
        if (b >= 'a' && b <= 'f') { val = b - 'a' + 10; return true; }
        val = 0; return false;
    }

    private PdfVal ReadLiteralString()
    {
        Position++; // '('
        var depth = 1;
        var raw = new List<byte>();
        while (Position < _bytes.Length && depth > 0)
        {
            var b = _bytes[Position++];
            if (b == '\\')
            {
                if (Position >= _bytes.Length) break;
                var esc = _bytes[Position++];
                switch (esc)
                {
                    case (byte)'n': raw.Add(0x0A); break;
                    case (byte)'r': raw.Add(0x0D); break;
                    case (byte)'t': raw.Add(0x09); break;
                    case (byte)'b': raw.Add(0x08); break;
                    case (byte)'f': raw.Add(0x0C); break;
                    case (byte)'(': case (byte)')': case (byte)'\\': raw.Add(esc); break;
                    case 0x0D: if (Position < _bytes.Length && _bytes[Position] == 0x0A) Position++; break;
                    case 0x0A: break;
                    default:
                        if (esc >= '0' && esc <= '7')
                        {
                            var v = esc - '0';
                            for (int k = 0; k < 2; k++)
                            {
                                if (Position < _bytes.Length && _bytes[Position] >= '0' && _bytes[Position] <= '7')
                                {
                                    v = v * 8 + (_bytes[Position] - '0');
                                    Position++;
                                }
                            }
                            raw.Add((byte)(v & 0xFF));
                        }
                        else raw.Add(esc);
                        break;
                }
            }
            else if (b == '(') { depth++; raw.Add(b); }
            else if (b == ')') { depth--; if (depth > 0) raw.Add(b); }
            else raw.Add(b);
        }
        var rawBytes = raw.ToArray();
        var hasUtf16Bom = rawBytes.Length >= 2 && rawBytes[0] == 0xFE && rawBytes[1] == 0xFF;
        if (!hasUtf16Bom && rawBytes.Any(b => b > 0x7E || (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D)))
        {
            // 保留原始二进制字节（如二进制 /ID 字面量），防止重序列化时被错误转为 UTF-16BE <FEFF...>
            return PdfVal.HexStr(rawBytes);
        }
        return PdfVal.Str(PdfVal.DecodePdfStringBytes(rawBytes));
    }

    private PdfVal ReadHexString()
    {
        Position++; // '<'
        var nibbles = new List<byte>();
        while (Position < _bytes.Length && _bytes[Position] != '>')
        {
            if (TryHex(_bytes[Position], out var h)) nibbles.Add((byte)h);
            Position++;
        }
        if (Position < _bytes.Length) Position++;
        if (nibbles.Count % 2 == 1) nibbles.Add(0);
        var raw = new byte[nibbles.Count / 2];
        for (int i = 0; i < raw.Length; i++) raw[i] = (byte)(nibbles[i * 2] * 16 + nibbles[i * 2 + 1]);
        return PdfVal.HexStr(raw);
    }

    private PdfVal? ReadDictionary(int maxDepth)
    {
        Position += 2; // <<
        var dict = new Dictionary<string, PdfVal>(StringComparer.Ordinal);
        while (true)
        {
            SkipWhitespace();
            if (Position >= _bytes.Length) break;
            if (_bytes[Position] == '>' && Position + 1 < _bytes.Length && _bytes[Position + 1] == '>') { Position += 2; break; }
            if (_bytes[Position] != '/') { Position++; continue; }
            var keyVal = ParseValue(maxDepth - 1);
            var key = keyVal?.AsName;
            if (string.IsNullOrEmpty(key)) { Position++; continue; }
            var val = ParseValue(maxDepth - 1) ?? PdfVal.Null;
            dict[key] = val;
        }

        SkipWhitespace();
        if (MatchKeyword("stream"))
        {
            if (_skipStreamPayload)
            {
                return PdfVal.Stream(dict, Array.Empty<byte>(), compress: false);
            }
            if (Position < _bytes.Length && _bytes[Position] == 0x0D) Position++;
            if (Position < _bytes.Length && _bytes[Position] == 0x0A) Position++;
            var streamStart = Position;
            var streamEnd = Position;
            long? length = null;
            if (dict.TryGetValue("Length", out var lenVal))
            {
                if (lenVal.AsInt is long directLen) length = directLen;
                else if (lenVal.Kind == PdfVal.ValKind.Ref && _resolveLengthObj != null)
                    length = _resolveLengthObj(lenVal.RefValue.Number);
            }
            if (length is long len && len >= 0 && streamStart + len <= _bytes.Length)
            {
                streamEnd = (int)(streamStart + len);
                Position = streamEnd;
                SkipWhitespace();
                MatchKeyword("endstream");
            }
            else
            {
                // Length 缺失或非法：向后找 endstream，并剥离紧贴 endstream 前的一个行尾（\r\n / \n / \r）
                var marker = Encoding.ASCII.GetBytes("endstream");
                var idx = streamStart;
                var found = -1;
                while (idx + marker.Length <= _bytes.Length)
                {
                    if (_bytes[idx] == marker[0])
                    {
                        var ok = true;
                        for (int j = 1; j < marker.Length; j++) if (_bytes[idx + j] != marker[j]) { ok = false; break; }
                        if (ok) { found = idx; break; }
                    }
                    idx++;
                }
                if (found < 0)
                {
                    Position = _bytes.Length;
                    streamEnd = _bytes.Length;
                }
                else
                {
                    streamEnd = found;
                    if (streamEnd > streamStart && _bytes[streamEnd - 1] == 0x0A)
                    {
                        streamEnd--;
                        if (streamEnd > streamStart && _bytes[streamEnd - 1] == 0x0D) streamEnd--;
                    }
                    else if (streamEnd > streamStart && _bytes[streamEnd - 1] == 0x0D)
                    {
                        streamEnd--;
                    }
                    Position = found + marker.Length;
                }
            }
            var payload = new byte[Math.Max(0, streamEnd - streamStart)];
            if (payload.Length > 0) Buffer.BlockCopy(_bytes, streamStart, payload, 0, payload.Length);
            // 保持原始字节与 Filter/DecodeParms 不变（compress = false）
            return PdfVal.Stream(dict, payload, compress: false);
        }
        return PdfVal.Dict(dict);
    }
}

/// <summary>
/// 轻量 PDF 增量更新器（Windows 版，与 macOS PDFIncrementalUpdater 行为对齐）：
/// - 支持 classic xref、xref stream、/ObjStm 对象流、PNG/TIFF Predictor 以及 /Prev 链；
/// - 增量更新保留原文件全部原始字节、书签（Outlines）、批注、表单（AcroForm）与元数据；
/// - 原最新段为 xref stream 时增量段也写 xref stream（避免 PDF 阅读器混合格式兼容问题）。
/// </summary>
public sealed class PdfIncrementalUpdater
{
    private readonly byte[] _originalData;
    private readonly Dictionary<int, (int Offset, int Gen)> _objectOffsets = new();
    private readonly Dictionary<int, (int StmNum, int Index)> _objStmLocations = new();
    private readonly Dictionary<int, Dictionary<int, PdfVal>> _expandedObjectStreams = new();
    private readonly Dictionary<int, PdfVal> _modifiedObjects = new();
    private readonly Dictionary<int, PdfVal> _newObjects = new();
    private readonly HashSet<int> _resolvingLengthObjs = new();

    public byte[] OriginalData => _originalData;
    public PdfIndirectRef RootRef { get; private set; }
    public PdfIndirectRef? InfoRef { get; private set; }
    public int Size { get; private set; }
    public int PrevXRefOffset { get; private set; }
    public bool LatestXRefIsStream { get; private set; }
    public Dictionary<string, PdfVal> TrailerExtras { get; } = new(StringComparer.Ordinal);

    private int _nextObjectNumber;

    
    public PdfIncrementalUpdater(byte[] pdfBytes)
    {
        _originalData = pdfBytes;
        if (pdfBytes.Length < 16 || Encoding.ASCII.GetString(pdfBytes, 0, Math.Min(1024, pdfBytes.Length)).IndexOf("%PDF-", StringComparison.Ordinal) < 0)
            throw new InvalidDataException("缺少 %PDF- 文件头");

        var sx = FindLastOccurrence(pdfBytes, "startxref"u8.ToArray());
        if (sx < 0) throw new InvalidDataException("未找到 startxref");
        var p = new PdfByteParser(pdfBytes, sx + 9);
        p.SkipWhitespace();
        var start = p.Position;
        while (p.Position < pdfBytes.Length && pdfBytes[p.Position] >= '0' && pdfBytes[p.Position] <= '9') p.Position++;
        var offNum = int.Parse(Encoding.ASCII.GetString(pdfBytes, start, p.Position - start), CultureInfo.InvariantCulture);

        var latestTrailer = new Dictionary<string, PdfVal>(StringComparer.Ordinal);
        LoadXRefChain(offNum, latestTrailer);

        if (!latestTrailer.TryGetValue("Root", out var rootVal) || rootVal is null)
            throw new InvalidDataException("未找到 /Root");
        var rootDict = ResolveObjectDict(rootVal);
        if (rootDict == null) throw new InvalidDataException("/Root 不是字典");
        if (rootDict.ContainsKey("Encrypt") || latestTrailer.ContainsKey("Encrypt"))
            throw new InvalidDataException("PDF 已加密，不支持增量写入（请先解密）");

        RootRef = rootVal.Kind == PdfVal.ValKind.Ref ? rootVal.RefValue : new PdfIndirectRef(FindCatalogObjectNumber(1));
        InfoRef = latestTrailer.TryGetValue("Info", out var infoV) && infoV.Kind == PdfVal.ValKind.Ref ? infoV.RefValue : null;
        foreach (var kv in latestTrailer) TrailerExtras[kv.Key] = kv.Value;
        var maxKnown = Math.Max(_objectOffsets.Keys.DefaultIfEmpty(1).Max(), _objStmLocations.Keys.DefaultIfEmpty(1).Max());
        var sizeVal = latestTrailer.TryGetValue("Size", out var szV) && szV.AsInt.HasValue ? (int)szV.AsInt.Value : maxKnown + 1;
        Size = Math.Max(sizeVal, maxKnown + 1);
        _nextObjectNumber = Size;
        // 补充 trailer 中 Prev 字段的精确值
    }

    // 内部计算最近的 Prev 起点（LoadXRefChain 设置）
    private int _latestXRefOffsetField;
    public int LatestXRefOffset => _latestXRefOffsetField;

    private PdfVal? ResolveValue(PdfVal? v)
    {
        if (v == null) return null;
        if (v.Kind == PdfVal.ValKind.Ref) return Object(v.RefValue.Number) ?? v;
        return v;
    }

    private Dictionary<string, PdfVal>? ResolveObjectDict(PdfVal? v) => ResolveValue(v)?.AsDict;

    private static int FindLastOccurrence(byte[] haystack, byte[] needle)
    {
        for (int i = haystack.Length - needle.Length; i >= 0; i--)
        {
            if (haystack[i] != needle[0]) continue;
            var ok = true;
            for (int j = 1; j < needle.Length; j++) if (haystack[i + j] != needle[j]) { ok = false; break; }
            if (ok) return i;
        }
        return -1;
    }

    private void LoadXRefChain(int startOffset, Dictionary<string, PdfVal> latestTrailer)
    {
        var visited = new HashSet<int>();
        var seenObjects = new HashSet<int>();
        int? current = startOffset;
        var firstSection = true;
        while (current is int off && off > 0 && off < _originalData.Length && !visited.Contains(off))
        {
            visited.Add(off);
            var p = new PdfByteParser(_originalData, off);
            p.SkipWhitespace();
            var isClassic = p.Position + 4 <= _originalData.Length &&
                _originalData[p.Position] == 'x' && _originalData[p.Position + 1] == 'r' &&
                _originalData[p.Position + 2] == 'e' && _originalData[p.Position + 3] == 'f';

            var directEntries = new Dictionary<int, (int Offset, int Gen)>();
            var objStmEntries = new Dictionary<int, (int StmNum, int Index)>();
            var freeEntries = new Dictionary<int, int>();
            Dictionary<string, PdfVal> trailerDict;
            if (isClassic)
            {
                trailerDict = ReadClassicXRefSection(p.Position, directEntries, freeEntries);
            }
            else
            {
                trailerDict = ReadXRefStreamSection(p.Position, directEntries, objStmEntries, freeEntries);
            }
            if (trailerDict.TryGetValue("XRefStm", out var xs) && xs.AsInt is long xso && xso > 0)
            {
                try
                {
                    var stmDirect = new Dictionary<int, (int Offset, int Gen)>();
                    var stmObjStm = new Dictionary<int, (int StmNum, int Index)>();
                    var stmFree = new Dictionary<int, int>();
                    ReadXRefStreamSection((int)xso, stmDirect, stmObjStm, stmFree);
                    // 混合 xref 模式：/XRefStm 只补充主段中缺失（非在用）的条目，不覆盖主段已有的在用条目
                    foreach (var kv in stmDirect)
                    {
                        if (!directEntries.ContainsKey(kv.Key) && !objStmEntries.ContainsKey(kv.Key))
                        {
                            directEntries[kv.Key] = kv.Value;
                            freeEntries.Remove(kv.Key);
                        }
                    }
                    foreach (var kv in stmObjStm)
                    {
                        if (!directEntries.ContainsKey(kv.Key) && !objStmEntries.ContainsKey(kv.Key))
                        {
                            objStmEntries[kv.Key] = kv.Value;
                            freeEntries.Remove(kv.Key);
                        }
                    }
                    foreach (var kv in stmFree)
                    {
                        if (!directEntries.ContainsKey(kv.Key) && !objStmEntries.ContainsKey(kv.Key) && !freeEntries.ContainsKey(kv.Key))
                        {
                            freeEntries[kv.Key] = kv.Value;
                        }
                    }
                }
                catch { }
            }

            if (firstSection)
            {
                foreach (var kv in trailerDict) latestTrailer[kv.Key] = kv.Value;
                PrevXRefOffset = off;
                _latestXRefOffsetField = off;
                LatestXRefIsStream = !isClassic;
                firstSection = false;
            }

            // 按新段优先记录 seenObjects（含 type 0/1/2），防止旧 /Prev 或 ObjStm 扫描复活已释放对象或覆盖 ObjStm 条目
            foreach (var kv in directEntries)
            {
                if (seenObjects.Add(kv.Key)) _objectOffsets[kv.Key] = kv.Value;
            }
            foreach (var kv in objStmEntries)
            {
                if (seenObjects.Add(kv.Key)) _objStmLocations[kv.Key] = kv.Value;
            }
            foreach (var kv in freeEntries)
            {
                if (seenObjects.Add(kv.Key)) _objectOffsets[kv.Key] = (0, kv.Value);
            }

            current = trailerDict.TryGetValue("Prev", out var pv) && pv.AsInt.HasValue ? (int)pv.AsInt.Value : (int?)null;
        }

        ExpandUnresolvedObjectStreams(seenObjects);
        if (!latestTrailer.ContainsKey("Root"))
        {
            foreach (var num in _objectOffsets.Keys.OrderBy(x => x).ToList())
            {
                if (Object(num)?.AsDict is { } d && d.TryGetValue("Type", out var t) && t.AsName == "Catalog")
                {
                    latestTrailer["Root"] = PdfVal.Ref(num);
                    break;
                }
            }
        }
    }

    private Dictionary<string, PdfVal> ReadClassicXRefSection(
        int offset,
        Dictionary<int, (int Offset, int Gen)> directEntries,
        Dictionary<int, int> freeEntries)
    {
        var p = new PdfByteParser(_originalData, offset + 4);
        while (true)
        {
            p.SkipWhitespace();
            if (p.Position >= _originalData.Length) break;
            if (p.Position + 7 <= _originalData.Length && Encoding.ASCII.GetString(_originalData, p.Position, 7) == "trailer")
            {
                p.Position += 7;
                return p.ParseValue()?.AsDict ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal);
            }
            var firstVal = p.ParseValue()?.AsInt;
            var countVal = p.ParseValue()?.AsInt;
            if (!firstVal.HasValue || !countVal.HasValue || countVal.Value < 0)
                throw new InvalidDataException("xref 子段头非法");
            var firstObj = (int)firstVal.Value;
            var count = (int)countVal.Value;
            for (int i = 0; i < count; i++)
            {
                p.SkipWhitespace();
                var num = firstObj + i;
                var lineStart = p.Position;
                while (p.Position < _originalData.Length && _originalData[p.Position] != '\n' && _originalData[p.Position] != '\r') p.Position++;
                var line = Encoding.ASCII.GetString(_originalData, lineStart, p.Position - lineStart);
                var parts = line.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 3 && int.TryParse(parts[0], out var o) && int.TryParse(parts[1], out var g))
                {
                    if (parts[2].StartsWith("n"))
                    {
                        directEntries[num] = (o, g);
                        freeEntries.Remove(num);
                    }
                    else
                    {
                        freeEntries[num] = g;
                        directEntries.Remove(num);
                    }
                }
                if (p.Position < _originalData.Length && _originalData[p.Position] == 0x0D) p.Position++;
                if (p.Position < _originalData.Length && _originalData[p.Position] == 0x0A) p.Position++;
            }
        }
        throw new InvalidDataException("xref 未找到 trailer");
    }

    private Dictionary<string, PdfVal> ReadXRefStreamSection(
        int offset,
        Dictionary<int, (int Offset, int Gen)> directEntries,
        Dictionary<int, (int StmNum, int Index)> objStmEntries,
        Dictionary<int, int> freeEntries)
    {
        var obj = ParseIndirectObjectAt(offset);
        if (obj?.Kind != PdfVal.ValKind.Stream || obj.DictValue == null || obj.StreamData == null)
            throw new InvalidDataException("xref stream 对象解析失败");
        var dict = obj.DictValue;
        var decoded = DecodeStreamData(dict, obj.StreamData);
        if (decoded == null)
        {
            if (dict.ContainsKey("Filter")) throw new InvalidDataException("xref stream 解码失败（不支持或损坏的压缩过滤器）");
            decoded = obj.StreamData;
        }
        var b = decoded;
        var wArr = ResolvedArray(dict.GetValueOrDefault("W"))?.Select(x => (int)(ResolveValue(x)?.AsInt ?? 0)).ToList();
        if (wArr == null || wArr.Count < 3) throw new InvalidDataException("xref stream 缺少 /W");
        List<int> indexArr;
        if (ResolvedArray(dict.GetValueOrDefault("Index")) is { Count: > 0 } arr)
            indexArr = arr.Select(x => (int)(ResolveValue(x)?.AsInt ?? 0)).ToList();
        else
            indexArr = new List<int> { 0, ResolveValue(dict.GetValueOrDefault("Size"))?.AsInt is long sv ? (int)sv : 0 };

        var w0 = wArr[0]; var w1 = wArr[1]; var w2 = wArr[2];
        var pos = 0;
        int ReadField(int width, int defaultVal)
        {
            if (width <= 0) return defaultVal;
            if (pos + width > b.Length) { pos = b.Length; return 0; }
            var v = 0;
            for (int i = 0; i < width; i++) v = (v << 8) | b[pos + i];
            pos += width;
            return v;
        }

        var i = 0;
        while (i + 1 < indexArr.Count)
        {
            var startObj = indexArr[i];
            var count = indexArr[i + 1];
            i += 2;
            if (count < 0) break;
            for (int k = 0; k < count; k++)
            {
                var num = startObj + k;
                var type = ReadField(w0, 1);
                var f2 = ReadField(w1, 0);
                var f3 = ReadField(w2, 0);
                if (type == 0)
                {
                    freeEntries[num] = f3;
                    directEntries.Remove(num);
                    objStmEntries.Remove(num);
                }
                else if (type == 1)
                {
                    directEntries[num] = (f2, f3);
                    freeEntries.Remove(num);
                    objStmEntries.Remove(num);
                }
                else if (type == 2)
                {
                    objStmEntries[num] = (f2, f3);
                    freeEntries.Remove(num);
                    directEntries.Remove(num);
                }
            }
        }
        return dict;
    }

    private byte[]? DecodeStreamData(Dictionary<string, PdfVal> dict, byte[] rawData)
    {
        if (!dict.TryGetValue("Filter", out var rawFilter)) return rawData;
        var filter = ResolveValue(rawFilter);
        if (filter == null || filter.Kind == PdfVal.ValKind.Null) return rawData;
        var names = new List<string>();
        if (filter.AsName != null) names.Add(filter.AsName);
        else if (filter.AsArray != null)
        {
            foreach (var elem in filter.AsArray)
            {
                var name = ResolveValue(elem)?.AsName;
                if (!string.IsNullOrEmpty(name)) names.Add(name!);
            }
        }
        var cur = rawData;
        for (int idx = 0; idx < names.Count; idx++)
        {
            switch (names[idx])
            {
                case "FlateDecode":
                {
                    var inf = PdfValueSerializer.InflateZlib(cur);
                    if (inf == null) return null;
                    cur = inf;
                    if (TryGetPredictor(dict, idx, out var pred, out var bpp, out var rb)) cur = ApplyPredictorWithColumns(cur, pred, bpp, rb);
                    break;
                }
                case "ASCIIHexDecode":
                {
                    var outB = new List<byte>();
                    var nibs = new List<byte>();
                    foreach (var byteB in cur)
                    {
                        if (byteB == '>') break;
                        var ch = (char)byteB;
                        var s = ch.ToString();
                        if (byte.TryParse(s, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var bv)) nibs.Add(bv);
                    }
                    if (nibs.Count % 2 == 1) nibs.Add(0);
                    for (int i = 0; i + 1 < nibs.Count; i += 2) outB.Add((byte)(nibs[i] * 16 + nibs[i + 1]));
                    cur = outB.ToArray();
                    break;
                }
                case "ASCII85Decode":
                {
                    var outB = new List<byte>();
                    var group = new List<byte>();
                    foreach (var byteB in cur)
                    {
                        if (byteB == '~') break;
                        if (byteB <= 32) continue;
                        if (byteB == 'z' && group.Count == 0) { outB.AddRange(new byte[] { 0, 0, 0, 0 }); continue; }
                        if (byteB < '!' || byteB > 'u') continue;
                        group.Add((byte)(byteB - '!'));
                        if (group.Count == 5)
                        {
                            uint val = 0;
                            foreach (var g in group) val = val * 85 + g;
                            outB.Add((byte)((val >> 24) & 0xFF)); outB.Add((byte)((val >> 16) & 0xFF));
                            outB.Add((byte)((val >> 8) & 0xFF)); outB.Add((byte)(val & 0xFF));
                            group.Clear();
                        }
                    }
                    if (group.Count > 0)
                    {
                        var cnt = group.Count;
                        while (group.Count < 5) group.Add(84);
                        uint val = 0;
                        foreach (var g in group) val = val * 85 + g;
                        var full = new byte[] { (byte)((val >> 24) & 0xFF), (byte)((val >> 16) & 0xFF), (byte)((val >> 8) & 0xFF), (byte)(val & 0xFF) };
                        outB.AddRange(full.Take(cnt - 1));
                    }
                    cur = outB.ToArray();
                    break;
                }
                default:
                    return null;
            }
        }
        return cur;
    }

    private bool TryGetPredictor(Dictionary<string, PdfVal> dict, int filterIndex, out int predictor, out int bytesPerPixel, out int rowBytes)
    {
        predictor = 1; bytesPerPixel = 1; rowBytes = 0;
        if (!dict.TryGetValue("DecodeParms", out var rawDp)) return false;
        var dp = ResolveValue(rawDp);
        if (dp == null || dp.Kind == PdfVal.ValKind.Null) return false;
        Dictionary<string, PdfVal>? d = null;
        if (dp.AsDict != null) d = dp.AsDict;
        else if (dp.AsArray != null && dp.AsArray.Count > filterIndex) d = ResolvedDict(dp.AsArray[filterIndex]);
        if (d == null) return false;
        var predVal = ResolveValue(d.GetValueOrDefault("Predictor"))?.AsInt;
        if (!predVal.HasValue || predVal.Value <= 1) return false;
        predictor = (int)predVal.Value;
        var colors = Math.Max(1, (int)(ResolveValue(d.GetValueOrDefault("Colors"))?.AsInt ?? 1));
        var bpc = Math.Max(1, (int)(ResolveValue(d.GetValueOrDefault("BitsPerComponent"))?.AsInt ?? 8));
        var cols = Math.Max(1, (int)(ResolveValue(d.GetValueOrDefault("Columns"))?.AsInt ?? 1));
        bytesPerPixel = Math.Max(1, (colors * bpc + 7) / 8);
        rowBytes = (cols * colors * bpc + 7) / 8;
        return true;
    }

    private static byte[] ApplyPredictorWithColumns(byte[] data, int predictor, int bpp, int rowBytes)
    {
        var outB = new List<byte>(data.Length);
        var b = data;
        if (predictor >= 10)
        {
            var stride = rowBytes + 1;
            var i = 0;
            while (i + 1 < b.Length)
            {
                var end = Math.Min(b.Length, i + stride);
                if (end - i < 2) break;
                var filterType = (int)b[i];
                var row = b[(i + 1)..end].ToArray();
                i += stride;
                var prev = outB.Count >= rowBytes ? outB.Skip(outB.Count - rowBytes).Take(rowBytes).ToArray() : new byte[rowBytes];
                for (int j = 0; j < row.Length; j++)
                {
                    var left = j >= bpp ? row[j - bpp] : 0;
                    var up = prev.Length > j ? prev[j] : 0;
                    var upLeft = j >= bpp && prev.Length > j - bpp ? prev[j - bpp] : 0;
                    int sum = row[j];
                    switch (filterType)
                    {
                        case 0: break;
                        case 1: sum += left; break;
                        case 2: sum += up; break;
                        case 3: sum += (left + up) / 2; break;
                        case 4:
                        {
                            var p = left + up - upLeft;
                            var pa = Math.Abs(p - left); var pb = Math.Abs(p - up); var pc = Math.Abs(p - upLeft);
                            var pr = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft);
                            sum += pr;
                            break;
                        }
                    }
                    row[j] = (byte)(sum & 0xFF);
                }
                outB.AddRange(row);
            }
            return outB.ToArray();
        }
        if (predictor == 2)
        {
            var i = 0;
            while (i + rowBytes <= b.Length)
            {
                var row = b[(i)..(i + rowBytes)].ToArray();
                i += rowBytes;
                for (int j = bpp; j < row.Length; j++) row[j] = (byte)((row[j] + row[j - bpp]) & 0xFF);
                outB.AddRange(row);
            }
            if (b.Length > i) outB.AddRange(b[i..]);
            return outB.ToArray();
        }
        return data;
    }

    private Dictionary<int, PdfVal>? LoadObjectStream(int stmNum)
    {
        if (_expandedObjectStreams.TryGetValue(stmNum, out var cached)) return cached;
        if (RawDirectObject(stmNum) is not { Kind: PdfVal.ValKind.Stream, DictValue: { } dict, StreamData: { } data }) return null;
        var raw = DecodeStreamData(dict, data);
        if (raw == null) return null;
        if (!dict.TryGetValue("N", out var nv) || !nv.AsInt.HasValue || !dict.TryGetValue("First", out var fv) || !fv.AsInt.HasValue) return null;
        var n = (int)nv.AsInt.Value;
        var first = (int)fv.AsInt.Value;
        if (n <= 0 || first < 0 || first > raw.Length) return null;

        var header = Encoding.ASCII.GetString(raw, 0, first);
        var nums = header.Split(new[] { ' ', '\n', '\r', '\t' }, StringSplitOptions.RemoveEmptyEntries)
            .Select(s => int.TryParse(s, out var v) ? v : -1).Where(v => v >= 0).ToList();
        var result = new Dictionary<int, PdfVal>();
        if (nums.Count < n * 2) return null;
        for (int idx = 0; idx < n; idx++)
        {
            var objNum = nums[idx * 2];
            var start = first + nums[idx * 2 + 1];
            var end = idx + 1 < n ? first + nums[(idx + 1) * 2 + 1] : raw.Length;
            if (start < first || end < start || end > raw.Length) continue;
            var parser = new PdfByteParser(raw[(start)..end], 0, ResolveLengthFromRawObject);
            var val = parser.ParseValue();
            if (val != null) result[objNum] = val;
        }
        _expandedObjectStreams[stmNum] = result;
        return result;
    }

    private int? ResolveLengthFromRawObject(int objNum)
    {
        // 只读原始字节，不读增量缓存，并用 _resolvingLengthObjs 防止畸形 PDF 自引用递归
        if (!_resolvingLengthObjs.Add(objNum)) return null;
        try
        {
            if (_objectOffsets.TryGetValue(objNum, out var entry) && entry.Offset > 0)
            {
                var obj = ParseIndirectObjectAt(entry.Offset);
                if (obj?.AsInt is long l) return (int)l;
            }
            if (_objStmLocations.TryGetValue(objNum, out var loc))
            {
                var stm = LoadObjectStream(loc.StmNum);
                if (stm != null && stm.TryGetValue(objNum, out var val) && val.AsInt is long l2) return (int)l2;
            }
            return null;
        }
        finally
        {
            _resolvingLengthObjs.Remove(objNum);
        }
    }

    private void ExpandUnresolvedObjectStreams(HashSet<int> seenObjects)
    {
        var directEntries = _objectOffsets.Where(kv => kv.Value.Offset > 0).OrderBy(kv => kv.Key).ToList();
        foreach (var kv in directEntries)
        {
            var num = kv.Key;
            // 仅解析对象头与字典（不拷贝流载荷），避免把 500MB 视频/图像流拷入内存
            var headerObj = ParseIndirectObjectHeaderAt(kv.Value.Offset);
            if (headerObj is { Kind: PdfVal.ValKind.Stream, DictValue: { } dict } &&
                ((dict.TryGetValue("Type", out var t) && t.AsName == "ObjStm") ||
                 (dict.ContainsKey("First") && dict.ContainsKey("N"))))
            {
                var entries = LoadObjectStream(num);
                if (entries != null)
                {
                    foreach (var objNum in entries.Keys)
                    {
                        if (!seenObjects.Contains(objNum) && !_objectOffsets.ContainsKey(objNum) && !_objStmLocations.ContainsKey(objNum))
                        {
                            _objStmLocations[objNum] = (num, 0);
                            seenObjects.Add(objNum);
                        }
                    }
                }
            }
        }
    }

    private PdfVal? ParseIndirectObjectAt(int offset)
    {
        if (offset < 0 || offset >= _originalData.Length) return null;
        var p = new PdfByteParser(_originalData, offset, ResolveLengthFromRawObject);
        p.SkipWhitespace();
        if (p.ParseValue()?.AsInt == null) return null;
        if (p.ParseValue()?.AsInt == null) return null;
        p.SkipWhitespace();
        if (p.Position + 3 > _originalData.Length || _originalData[p.Position] != 'o' || _originalData[p.Position + 1] != 'b' || _originalData[p.Position + 2] != 'j') return null;
        p.Position += 3;
        return p.ParseValue();
    }

    private PdfVal? ParseIndirectObjectHeaderAt(int offset)
    {
        if (offset < 0 || offset >= _originalData.Length) return null;
        var p = new PdfByteParser(_originalData, offset, ResolveLengthFromRawObject, skipStreamPayload: true);
        p.SkipWhitespace();
        if (p.ParseValue()?.AsInt == null) return null;
        if (p.ParseValue()?.AsInt == null) return null;
        p.SkipWhitespace();
        if (p.Position + 3 > _originalData.Length || _originalData[p.Position] != 'o' || _originalData[p.Position + 1] != 'b' || _originalData[p.Position + 2] != 'j') return null;
        p.Position += 3;
        return p.ParseValue();
    }

    private PdfVal? RawDirectObject(int num)
    {
        if (!_objectOffsets.TryGetValue(num, out var entry) || entry.Offset <= 0) return null;
        return ParseIndirectObjectAt(entry.Offset);
    }

    public PdfVal? Object(int number)
    {
        if (_modifiedObjects.TryGetValue(number, out var mod)) return mod;
        if (_newObjects.TryGetValue(number, out var added)) return added;
        if (_objStmLocations.TryGetValue(number, out var loc)) return LoadObjectStream(loc.StmNum)?.GetValueOrDefault(number);
        return RawDirectObject(number);
    }

    public PdfVal? ResolvedObject(int number)
    {
        var cur = Object(number);
        for (int i = 0; i < 16 && cur is { Kind: PdfVal.ValKind.Ref }; i++)
        {
            cur = Object(cur.RefValue.Number);
        }
        return cur;
    }

    public byte[]? DecodedStreamBytes(int number)
    {
        var obj = Object(number);
        if (obj?.Kind != PdfVal.ValKind.Stream || obj.DictValue == null || obj.StreamData == null) return null;
        return DecodeStreamData(obj.DictValue, obj.StreamData) ?? obj.StreamData;
    }

    public Dictionary<string, PdfVal>? ResolvedDict(PdfVal? value)
    {
        if (value == null) return null;
        var v = value;
        for (int i = 0; i < 16 && v.Kind == PdfVal.ValKind.Ref; i++)
        {
            var next = Object(v.RefValue.Number);
            if (next == null) return null;
            v = next;
        }
        return v.AsDict;
    }

    public List<PdfVal>? ResolvedArray(PdfVal? value)
    {
        if (value == null) return null;
        var v = value;
        for (int i = 0; i < 16 && v.Kind == PdfVal.ValKind.Ref; i++)
        {
            var next = Object(v.RefValue.Number);
            if (next == null) return null;
            v = next;
        }
        return v.AsArray;
    }

    public List<PdfIndirectRef> PageReferences()
    {
        var result = new List<PdfIndirectRef>();
        var catalog = ResolvedObject(RootRef.Number)?.AsDict;
        if (catalog == null || !catalog.TryGetValue("Pages", out var pagesVal)) return result;

        void Walk(PdfVal node, int depth)
        {
            if (depth >= 64) return;
            if (node.Kind == PdfVal.ValKind.Ref)
            {
                var dict = ResolvedObject(node.RefValue.Number)?.AsDict;
                if (dict == null) return;
                var type = dict.TryGetValue("Type", out var tv) ? tv.AsName : null;
                if (type == "Pages" || dict.ContainsKey("Kids"))
                {
                    var kids = ResolvedArray(dict.GetValueOrDefault("Kids")) ?? new List<PdfVal>();
                    foreach (var kid in kids) Walk(kid, depth + 1);
                }
                else result.Add(node.RefValue);
            }
            else if (node.AsDict is { } d)
            {
                if (d.TryGetValue("Type", out var tv2) && tv2.AsName == "Pages")
                {
                    foreach (var kid in ResolvedArray(d.GetValueOrDefault("Kids")) ?? new List<PdfVal>()) Walk(kid, depth + 1);
                }
            }
        }
        Walk(pagesVal, 0);
        return result;
    }

    private int FindCatalogObjectNumber(int fallback)
    {
        foreach (var num in _objectOffsets.Keys.OrderBy(x => x).ToList())
        {
            if (Object(num)?.AsDict is { } d && d.TryGetValue("Type", out var t) && t.AsName == "Catalog") return num;
        }
        return fallback;
    }

    public PdfVal? InheritedPageValue(PdfIndirectRef pageRef, string key)
    {
        int? cur = pageRef.Number;
        for (int i = 0; i < 32 && cur.HasValue; i++)
        {
            var dict = ResolvedObject(cur.Value)?.AsDict;
            if (dict == null) return null;
            if (dict.TryGetValue(key, out var v)) return ResolveValue(v);
            cur = dict.TryGetValue("Parent", out var p) && p.Kind == PdfVal.ValKind.Ref ? p.RefValue.Number : null;
        }
        return null;
    }

    public PdfIndirectRef AddObject(PdfVal value)
    {
        var num = _nextObjectNumber++;
        _newObjects[num] = value;
        return new PdfIndirectRef(num, 0);
    }

    public void SetObject(int number, PdfVal value)
    {
        _modifiedObjects[number] = value;
    }

    public void UpdateDictionary(PdfIndirectRef reference, Dictionary<string, PdfVal?> updates)
    {
        var dict = new Dictionary<string, PdfVal>(ResolvedObject(reference.Number)?.AsDict ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
        foreach (var kv in updates)
        {
            if (kv.Value != null) dict[kv.Key] = kv.Value;
            else dict.Remove(kv.Key);
        }
        SetObject(reference.Number, PdfVal.Dict(dict));
    }

    public void SetPageAnnotations(PdfIndirectRef pageRef, HashSet<PdfIndirectRef>? remove = null, List<PdfVal>? append = null)
    {
        if (ResolvedObject(pageRef.Number)?.AsDict is not { } pageDict) return;
        var items = new List<PdfVal>();
        foreach (var item in ResolvedArray(pageDict.GetValueOrDefault("Annots")) ?? new List<PdfVal>())
        {
            if (item.Kind == PdfVal.ValKind.Ref)
            {
                if (remove == null || !remove.Contains(item.RefValue)) items.Add(item);
            }
            else items.Add(item);
        }
        if (append != null) items.AddRange(append);
        pageDict["Annots"] = PdfVal.Arr(items);
        SetObject(pageRef.Number, PdfVal.Dict(pageDict));
    }

    public byte[] WriteIncremental(string outputPath, string? newVersion = null)
    {
        using var ms = new MemoryStream();
        ms.Write(_originalData, 0, _originalData.Length);
        if (_originalData.Length == 0 || (_originalData[^1] != (byte)'\n' && _originalData[^1] != (byte)'\r'))
            ms.WriteByte((byte)'\n');

        var toWrite = new Dictionary<int, PdfVal>(_newObjects);
        foreach (var kv in _modifiedObjects) toWrite[kv.Key] = kv.Value;

        if (!string.IsNullOrWhiteSpace(newVersion))
        {
            var cat = new Dictionary<string, PdfVal>(ResolvedObject(RootRef.Number)?.AsDict ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
            cat["Version"] = PdfVal.Name(newVersion!);
            toWrite[RootRef.Number] = PdfVal.Dict(cat);
        }

        var allOffsets = new Dictionary<int, (int Offset, int Gen)>();
        foreach (var kv in toWrite.OrderBy(k => k.Key))
        {
            var gen = _objectOffsets.TryGetValue(kv.Key, out var origEntry) && origEntry.Offset > 0
                ? Math.Clamp(origEntry.Gen, 0, 65535)
                : 0;
            allOffsets[kv.Key] = ((int)ms.Position, gen);
            var header = Encoding.ASCII.GetBytes($"{kv.Key} {gen} obj\n");
            ms.Write(header, 0, header.Length);
            var body = PdfValueSerializer.SerializeObjectBytes(kv.Value);
            ms.Write(body, 0, body.Length);
            var footer = Encoding.ASCII.GetBytes("\nendobj\n");
            ms.Write(footer, 0, footer.Length);
        }

        var maxObjNum = Math.Max(_nextObjectNumber - 1, allOffsets.Keys.DefaultIfEmpty(0).Max());
        Size = Math.Max(Size, maxObjNum + 1);
        var prevXRef = PrevXRefOffset;
        var xrefOffset = (int)ms.Position;

        var trailerDict = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
        {
            ["Size"] = PdfVal.Int(Size),
            ["Root"] = PdfVal.Ref(RootRef.Number, RootRef.Generation),
            ["Prev"] = PdfVal.Int(prevXRef)
        };
        if (InfoRef.HasValue) trailerDict["Info"] = PdfVal.Ref(InfoRef.Value.Number, InfoRef.Value.Generation);
        if (TrailerExtras.TryGetValue("ID", out var idV)) trailerDict["ID"] = idV;

        if (LatestXRefIsStream)
        {
            var offsetsMap = new Dictionary<int, (int Offset, int Gen)>(allOffsets);
            var xobjNum = _nextObjectNumber++;
            offsetsMap[xobjNum] = (xrefOffset, 0);
            Size = Math.Max(Size, xobjNum + 1);
            trailerDict["Size"] = PdfVal.Int(Size);
            trailerDict["Type"] = PdfVal.Name("XRef");

            var idxArr = new List<PdfVal>();
            var pairs = new List<(int Num, int Offset, int Gen)>();
            var allN = offsetsMap.Keys.OrderBy(x => x).ToList();
            var i = 0;
            while (i < allN.Count)
            {
                var start = allN[i];
                var end = start;
                while (i + 1 < allN.Count && allN[i + 1] == end + 1) { i++; end = allN[i]; }
                idxArr.Add(PdfVal.Int(start));
                idxArr.Add(PdfVal.Int(end - start + 1));
                for (int n = start; n <= end; n++)
                {
                    var entry = offsetsMap[n];
                    pairs.Add((n, entry.Offset, entry.Gen));
                }
                i++;
            }
            using var ps = new MemoryStream();
            foreach (var (_, offVal, genVal) in pairs)
            {
                var off = (uint)offVal;
                var gen = (ushort)Math.Clamp(genVal, 0, 65535);
                ps.WriteByte(0x01);
                ps.WriteByte((byte)((off >> 24) & 0xFF));
                ps.WriteByte((byte)((off >> 16) & 0xFF));
                ps.WriteByte((byte)((off >> 8) & 0xFF));
                ps.WriteByte((byte)(off & 0xFF));
                ps.WriteByte((byte)((gen >> 8) & 0xFF));
                ps.WriteByte((byte)(gen & 0xFF));
            }
            trailerDict["Index"] = PdfVal.Arr(idxArr);
            trailerDict["W"] = PdfVal.Arr(new[] { PdfVal.Int(1), PdfVal.Int(4), PdfVal.Int(2) });

            WriteAscii(ms, $"{xobjNum} 0 obj\n");
            var sbytes = PdfValueSerializer.SerializeObjectBytes(PdfVal.Stream(trailerDict, ps.ToArray(), compress: true));
            ms.Write(sbytes, 0, sbytes.Length);
            WriteAscii(ms, $"\nendobj\nstartxref\n{xrefOffset}\n%%EOF\n");
        }
        else
        {
            var sb = new StringBuilder("xref\n");
            var nums = allOffsets.Keys.OrderBy(x => x).ToList();
            if (nums.Count > 0)
            {
                var i = 0;
                while (i < nums.Count)
                {
                    var start = nums[i];
                    var end = start;
                    while (i + 1 < nums.Count && nums[i + 1] == end + 1) { i++; end = nums[i]; }
                    sb.Append($"{start} {end - start + 1}\n");
                    for (int n = start; n <= end; n++)
                    {
                        var entry = allOffsets[n];
                        sb.Append($"{entry.Offset:D10} {entry.Gen:D5} n \n");
                    }
                    i++;
                }
            }
            WriteAscii(ms, sb.ToString());
            WriteAscii(ms, "trailer\n");
            WriteAscii(ms, PdfValueSerializer.Serialize(PdfVal.Dict(trailerDict)));
            WriteAscii(ms, $"\nstartxref\n{xrefOffset}\n%%EOF\n");
        }

        var result = ms.ToArray();
        var dir = Path.GetDirectoryName(Path.GetFullPath(outputPath));
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tmp = outputPath + ".gerbee-tmp-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pdf";
        try
        {
            File.WriteAllBytes(tmp, result);
            File.Move(tmp, outputPath, overwrite: true);
        }
        finally
        {
            if (File.Exists(tmp))
            {
                try { File.Delete(tmp); } catch { }
            }
        }
        return result;
    }

    private static void WriteAscii(Stream s, string text)
    {
        var bytes = Encoding.ASCII.GetBytes(text);
        s.Write(bytes, 0, bytes.Length);
    }
}
